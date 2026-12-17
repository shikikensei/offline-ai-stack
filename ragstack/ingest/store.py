"""Weaviate への登録（指示書5.1）。コレクションの作成と、文書単位の入れ替え。

- 接続先は ragstack/targets.py が解決した値（Target）を受け取る。ここでは設定を読まない。
- ベクトルは ingest の側で作って渡す（Weaviate のベクトル化モジュールは使わない）。
- 本文（text）のトークナイズは kagome_ja（日本語のキーワード検索のため。作成後は変えられない）。
"""

import weaviate
import weaviate.exceptions
from weaviate.classes.config import Configure, DataType, Property, Tokenization, VectorDistances
from weaviate.classes.data import DataObject
from weaviate.classes.query import Filter

from ..targets import Target

# 1回の呼び出しで登録するチャンクの数
INSERT_BATCH = 100

# 完全一致で扱うID類のプロパティ（絞り込み用。キーワード検索の対象にはしない）
_EXACT_PROPERTIES = ("chunk_id", "doc_id", "project_id", "title", "lang", "sha256")
_INT_PROPERTIES = ("page_start", "page_end")
_TEXT_PROPERTY = "text"


class StoreError(Exception):
    """登録できなかった。メッセージは、そのまま利用者に見せる。"""


def _value(enum_or_str) -> str:
    return getattr(enum_or_str, "value", enum_or_str)


def _properties() -> list[Property]:
    exact = [
        Property(name=name, data_type=DataType.TEXT, tokenization=Tokenization.FIELD,
                 index_filterable=True, index_searchable=False)
        for name in _EXACT_PROPERTIES
    ]
    ints = [Property(name=name, data_type=DataType.INT) for name in _INT_PROPERTIES]
    text = Property(name=_TEXT_PROPERTY, data_type=DataType.TEXT, tokenization=Tokenization.KAGOME_JA,
                    index_filterable=False, index_searchable=True)
    return [*exact, *ints, text]


def connect(target: Target) -> weaviate.WeaviateClient:
    """Target のインスタンスにつなぐ。使い終わったら close() する。"""
    where = f"{target.http_host}:{target.http_port}"
    try:
        client = weaviate.connect_to_custom(
            http_host=target.http_host,
            http_port=target.http_port,
            http_secure=target.http_secure,
            grpc_host=target.grpc_host,
            grpc_port=target.grpc_port,
            grpc_secure=target.grpc_secure,
            # 既定では、接続のたびに外部（PyPI）へクライアントの版を問い合わせる。
            # 外部に何も送らないために止める（指示書2章-5）。
            # 止めると接続時の疎通確認も行われなくなるので、下と ensure_collection で確かめる。
            skip_init_checks=True,
        )
    except weaviate.exceptions.WeaviateBaseError as e:
        raise StoreError(
            f"Weaviate（{where}）につなげなかった: {type(e).__name__}: {e}"
            "（podman compose up -d で起動しているか確かめる）") from None
    try:
        ready = client.is_ready()
    except weaviate.exceptions.WeaviateBaseError:
        ready = False
    if not ready:
        client.close()
        raise StoreError(f"Weaviate（{where}）が準備できていない（podman compose up -d で起動しているか確かめる）")
    return client


def ensure_collection(client: weaviate.WeaviateClient, name: str):
    """コレクションを用意して返す（無ければ作る）。戻り値は（コレクション, 新しく作ったか, いまの件数）。"""
    try:
        created = False
        if not client.collections.exists(name):
            client.collections.create(
                name,
                properties=_properties(),
                vector_config=Configure.Vectors.self_provided(
                    vector_index_config=Configure.VectorIndex.hnsw(
                        distance_metric=VectorDistances.COSINE),
                ),
            )
            created = True
        collection = client.collections.use(name)
        definition = {p.name: p for p in collection.config.get().properties}
        # 件数の問い合わせは gRPC の口を通る。gRPC のポートが違っていれば、ここで分かる
        count = collection.aggregate.over_all(total_count=True).total_count
    except weaviate.exceptions.WeaviateBaseError as e:
        raise StoreError(f"コレクション {name} を用意できなかった: {type(e).__name__}: {e}") from None

    # 既にあるコレクションが、このプログラムの想定どおりかを確かめる（トークナイズは後から変えられない）
    problems = []
    for prop_name in (*_EXACT_PROPERTIES, *_INT_PROPERTIES, _TEXT_PROPERTY):
        if prop_name not in definition:
            problems.append(f"{prop_name} が無い")
    for prop_name in _EXACT_PROPERTIES:
        if prop_name in definition and _value(definition[prop_name].tokenization) != Tokenization.FIELD.value:
            problems.append(f"{prop_name} のトークナイズが {Tokenization.FIELD.value} ではない")
    if _TEXT_PROPERTY in definition and (
            _value(definition[_TEXT_PROPERTY].tokenization) != Tokenization.KAGOME_JA.value):
        problems.append(f"{_TEXT_PROPERTY} のトークナイズが {Tokenization.KAGOME_JA.value} ではない")
    if problems:
        raise StoreError(
            f"コレクション {name} の定義が、このプログラムの想定と違う（{'、'.join(problems)}）。"
            "定義は後から変えられないので、コレクションを作り直す必要がある")
    return collection, created, count


def replace_document(collection, doc_id: str, items: list[tuple[str, dict, list[float]]]) -> tuple[int, int]:
    """1文書のチャンクを入れ替える。その doc_id の既存チャンクをすべて消してから、新しいチャンクを入れる。

    items は（チャンクのID, プロパティ, ベクトル）の並び。戻り値は（消した件数, 入れた件数）。
    同じ文書を何度登録しても、チャンクが重複しない（指示書5.1 の冪等性）。
    """
    by_doc = Filter.by_property("doc_id").equal(doc_id)
    try:
        removed = 0
        # 1回の呼び出しで消せる件数には上限があるので、無くなるまで繰り返す
        while True:
            result = collection.data.delete_many(where=by_doc)
            if result.failed:
                raise StoreError(f"{doc_id} の既存チャンクを {result.failed} 件消せなかった")
            if result.matches == 0:
                break
            if result.successful == 0:
                raise StoreError(f"{doc_id} の既存チャンクを消せなかった（該当 {result.matches} 件）")
            removed += result.successful

        objects = [DataObject(properties=properties, uuid=chunk_id, vector=vector)
                   for chunk_id, properties, vector in items]
        for i in range(0, len(objects), INSERT_BATCH):
            result = collection.data.insert_many(objects[i:i + INSERT_BATCH])
            if result.has_errors:
                first = next(iter(result.errors.values()))
                raise StoreError(
                    f"{doc_id} のチャンクを {len(result.errors)} 件登録できなかった: {first.message}")

        count = collection.aggregate.over_all(filters=by_doc, total_count=True).total_count
    except weaviate.exceptions.WeaviateBaseError as e:
        raise StoreError(f"{doc_id} を登録できなかった: {type(e).__name__}: {e}") from None
    if count != len(objects):
        raise StoreError(
            f"{doc_id} の登録後の件数が合わない（登録したのは {len(objects)} 件、入っているのは {count} 件）")
    return removed, len(objects)

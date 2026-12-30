"""検索（Weaviate のハイブリッド検索。指示書5.2）。

- 検索先（Target の並び）は ragstack/targets.py が解決したものを受け取る。ここでは設定を読まない。
- キーワード検索（BM25）の対象は本文（text）だけ。ベクトルは、質問を埋め込んだものを渡す
  （Weaviate のベクトル化モジュールは使わない）。
- alpha は、1 がベクトルだけ、0 がキーワードだけ。2つの結果の混ぜ方は Weaviate の既定に任せる。
- 接続は、検索のたびに開いて閉じる。
"""

from dataclasses import dataclass

import weaviate.exceptions
from weaviate.classes.query import Filter, MetadataQuery

from ..ingest import store
from ..targets import Target

# 取り出すプロパティ（登録時の名前。ragstack/ingest/store.py を参照）
_PROPERTIES = ["chunk_id", "doc_id", "project_id", "title", "lang", "page_start", "page_end", "text"]
_TEXT_PROPERTY = "text"
_PROJECT_PROPERTY = "project_id"


class SearchError(Exception):
    """検索できなかった。メッセージは、そのまま利用者に見せる。"""


@dataclass(frozen=True)
class Hit:
    """検索で拾ったチャンク1件。number は、LLM に渡すときの番号（1から。順位の順）。"""

    number: int
    chunk_id: str
    doc_id: str
    project_id: str
    title: str
    lang: str
    page_start: int
    page_end: int
    text: str
    score: float | None


def search(targets: list[Target], question: str, vector: list[float], *, top_k: int, alpha: float) -> list[Hit]:
    """検索先のプロジェクトに絞ってハイブリッド検索を行い、上位 top_k 件を返す。"""
    if not targets:
        return []
    # 検索先は、すべて同じインスタンス・同じコレクション（ragstack/targets.py が確かめている）
    first = targets[0]
    client = store.connect(first)
    try:
        collection = client.collections.use(first.collection)
        result = collection.query.hybrid(
            query=question,
            vector=vector,
            alpha=alpha,
            limit=top_k,
            query_properties=[_TEXT_PROPERTY],
            filters=Filter.by_property(_PROJECT_PROPERTY).contains_any([t.project_id for t in targets]),
            return_properties=_PROPERTIES,
            return_metadata=MetadataQuery(score=True),
        )
    except weaviate.exceptions.WeaviateBaseError as e:
        raise SearchError(
            f"コレクション {first.collection} を検索できなかった: {type(e).__name__}: {str(e)[:300]}") from None
    finally:
        client.close()

    hits = []
    for number, obj in enumerate(result.objects, 1):
        p = obj.properties
        try:
            hits.append(Hit(
                number=number,
                chunk_id=str(p["chunk_id"]), doc_id=str(p["doc_id"]), project_id=str(p["project_id"]),
                title=str(p["title"]), lang=str(p["lang"]),
                page_start=int(p["page_start"]), page_end=int(p["page_end"]),
                text=str(p["text"]),
                score=obj.metadata.score if obj.metadata is not None else None,
            ))
        except (KeyError, TypeError, ValueError):
            raise SearchError(
                f"コレクション {first.collection} のチャンクに、必要な項目がそろっていない"
                "（ingest load で登録し直す）") from None
    return hits

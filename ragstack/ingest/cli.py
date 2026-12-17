"""ingest のコマンド（指示書5.1）。抽出と登録を、別のコマンドに分けている。

  ingest extract [--doc <doc_id>]...
      題材の PDF からページ単位でテキストを取り出し、中間ファイルに保存する。
      manifest にある文書だけを処理し、SHA-256 が一致しない文書は拒否する。

  ingest load [--doc <doc_id>]... [--collection <名前>]
      中間ファイルからチャンクを作り、埋め込んで Weaviate に登録する。
      題材（PDF、manifest）は読まない。中間ファイルがあれば、何度でもやり直せる。

表示するのは文書のID と件数だけ（題材の本文は表示しない）。
すべて成功したら終了コード0、1つでも失敗・拒否があれば1。
"""

import argparse
import json
import sys
from pathlib import Path

from ..config import ConfigError, load_config, require
from ..targets import resolve_target, validate_collection_name
from . import chunk, embed, extract, manifest, store

# コンテナの中の置き場所（compose.yaml の ingest サービスのマウント先）
CORPUS_DIR = Path("/corpus")   # 題材（読むだけ）
WORK_DIR = Path("/work")       # 中間ファイル

# 中間ファイルの各行にある項目（指示書5.1）
PAGE_KEYS = ("doc_id", "project_id", "title", "version", "lang", "page_no", "text",
             "extractor", "extractor_version", "sha256")


class LoadError(Exception):
    """登録の準備ができなかった。メッセージは、そのまま利用者に見せる。"""


def _error(message: str) -> None:
    print(f"エラー: {message}", file=sys.stderr)


# ---- extract ----

def cmd_extract(args: argparse.Namespace) -> int:
    docs = manifest.load_manifest(CORPUS_DIR)
    if args.doc:
        known = {d.doc_id for d in docs}
        unknown = [doc_id for doc_id in args.doc if doc_id not in known]
        if unknown:
            raise manifest.ManifestError(f"manifest に無い doc_id が指定された: {', '.join(unknown)}")
        docs = [d for d in docs if d.doc_id in set(args.doc)]

    failed = 0
    for doc in docs:
        try:
            info = extract.extract_document(doc, CORPUS_DIR, WORK_DIR)
        except extract.ExtractError as e:
            failed += 1
            _error(f"{doc.doc_id}：{e}")
            continue
        print(f"抽出: {doc.doc_id} → {doc.project_id}/{doc.doc_id}/{extract.PAGES_NAME}"
              f"（{info['pages']} ページ、{info['chars']} 文字、テキストの無いページ {info['empty_pages']}）")
    print(f"結果: {len(docs) - failed} 文書を抽出した（失敗・拒否 {failed}）")
    return 1 if failed else 0


# ---- load ----

def _find_pages_files(work_dir: Path) -> dict[str, tuple[str, Path]]:
    """中間ファイルを探す。戻り値は doc_id →（project_id, パス）。"""
    found: dict[str, tuple[str, Path]] = {}
    for path in sorted(work_dir.glob(f"*/*/{extract.PAGES_NAME}")):
        project_id, doc_id = path.parent.parent.name, path.parent.name
        if not (manifest.is_safe_id(project_id) and manifest.is_safe_id(doc_id)):
            raise LoadError(f"中間ファイルの置き場所の名前を読めない: {project_id}/{doc_id}")
        if doc_id in found:
            raise LoadError(
                f"同じ doc_id の中間ファイルが2つある: {found[doc_id][0]}/{doc_id} と {project_id}/{doc_id}")
        found[doc_id] = (project_id, path)
    return found


def _read_pages(path: Path, project_id: str, doc_id: str) -> tuple[dict, list[tuple[int, str]]]:
    """中間ファイルを読む。戻り値は（文書の情報, [(ページ番号, テキスト), ...]）。"""
    where = f"{project_id}/{doc_id}/{extract.PAGES_NAME}"
    info: dict = {}
    pages: list[tuple[int, str]] = []
    try:
        with open(path, encoding="utf-8") as f:
            for number, line in enumerate(f, 1):
                try:
                    row = json.loads(line)
                except ValueError:
                    raise LoadError(f"{where} の {number} 行目が JSON ではない") from None
                if not isinstance(row, dict) or any(key not in row for key in PAGE_KEYS):
                    raise LoadError(f"{where} の {number} 行目に、項目がそろっていない")
                if row["doc_id"] != doc_id or row["project_id"] != project_id:
                    raise LoadError(f"{where} の {number} 行目の doc_id・project_id が、置き場所の名前と違う")
                if type(row["page_no"]) is not int or row["page_no"] != number:
                    raise LoadError(f"{where} の {number} 行目の page_no が、1からの連番になっていない")
                if not isinstance(row["text"], str):
                    raise LoadError(f"{where} の {number} 行目の text が文字列ではない")
                current = {key: row[key] for key in ("title", "lang", "sha256")}
                if any(not isinstance(v, str) or not v.strip() for v in current.values()):
                    raise LoadError(f"{where} の {number} 行目の title・lang・sha256 が空になっている")
                if info and current != info:
                    raise LoadError(f"{where} の {number} 行目の title・lang・sha256 が、前の行と違う")
                info = current
                pages.append((row["page_no"], row["text"]))
    except OSError as e:
        raise LoadError(f"{where} を読めなかった: {e}") from None
    if not pages:
        raise LoadError(f"{where} に行が無い")
    return info, pages


def cmd_load(args: argparse.Namespace) -> int:
    config = load_config()
    size = require(config, "chunk", "size", int)
    overlap = require(config, "chunk", "overlap", int)
    if size < 1 or not 0 <= overlap < size:
        raise ConfigError("config.yaml の chunk：size は1以上、overlap は0以上で size より小さい値にする")
    model = require(config, "embedding", "model", str)
    base_url = require(config, "ollama", "base_url", str)
    collection_name = validate_collection_name(args.collection) if args.collection else None

    found = _find_pages_files(WORK_DIR)
    if args.doc:
        missing = [doc_id for doc_id in args.doc if doc_id not in found]
        if missing:
            raise LoadError(f"中間ファイルが無い: {', '.join(missing)}（先に ingest extract を実行する）")
        found = {doc_id: found[doc_id] for doc_id in found if doc_id in set(args.doc)}
    if not found:
        raise LoadError("中間ファイルが1つも無い（先に ingest extract を実行する）")

    embedder = embed.Embedder(base_url, model)
    clients: dict = {}       # 接続先のインスタンス → クライアント（同じインスタンスなら使い回す）
    collections: dict = {}   # （インスタンス, コレクション名）→ コレクション
    done = 0
    try:
        for doc_id, (project_id, path) in found.items():
            try:
                # 接続先はプロジェクトから引く（ragstack/targets.py の1箇所だけで解決する）
                target = resolve_target(config, project_id, collection_name)
                if target.instance not in clients:
                    clients[target.instance] = store.connect(target)
                key = (target.instance, target.collection)
                if key not in collections:
                    collection, created, count = store.ensure_collection(
                        clients[target.instance], target.collection)
                    collections[key] = collection
                    print(f"登録先: {target.http_host}:{target.http_port} のコレクション {target.collection}"
                          f"（{'新しく作った' if created else f'既にある。いま {count} 件'}）")

                info, pages = _read_pages(path, project_id, doc_id)
                chunks = chunk.make_chunks(
                    pages, doc_id=doc_id, sha256=info["sha256"], size=size, overlap=overlap)
                if not chunks:
                    raise LoadError("テキストが無く、チャンクを1つも作れなかった")
                before = embedder.tokens
                # 時間のかかる埋め込みを先に済ませ、そのあとで既存チャンクとの入れ替えを行う
                vectors = embedder.embed([c.text for c in chunks])
                items = [
                    (c.chunk_id,
                     {"chunk_id": c.chunk_id, "doc_id": doc_id, "project_id": project_id,
                      "title": info["title"], "lang": info["lang"], "sha256": info["sha256"].lower(),
                      "page_start": c.page_start, "page_end": c.page_end, "text": c.text},
                     vector)
                    for c, vector in zip(chunks, vectors, strict=True)
                ]
                removed, inserted = store.replace_document(collections[key], doc_id, items)
            except (ConfigError, LoadError, embed.EmbedError, store.StoreError) as e:
                # 登録の失敗は、設定やサービスの状態が原因のことが多い。続けずに、ここで止める
                _error(f"{doc_id}：{e}")
                print(f"結果: {done} 文書を登録したところで止めた（残りの {len(found) - done} 文書は登録していない）",
                      file=sys.stderr)
                return 1
            done += 1
            spanning = sum(1 for c in chunks if c.page_start < c.page_end)
            print(f"登録: {doc_id}（{project_id}。{len(pages)} ページ → {inserted} チャンク、"
                  f"うちページをまたぐもの {spanning}。ベクトル {len(vectors[0])} 次元、"
                  f"埋め込んだトークン {embedder.tokens - before}。入れ替えで消した既存 {removed} 件）")
    finally:
        embedder.close()
        for client in clients.values():
            client.close()
    print(f"結果: {done} 文書を登録した")
    return 0


# ---- 入口 ----

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="ingest", description="取り込み（抽出と登録）")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("extract", help="PDF からテキストを取り出し、中間ファイルに保存する")
    p.add_argument("--doc", action="append", metavar="doc_id",
                   help="この文書だけを処理する（繰り返し指定できる。省くと manifest の全文書）")
    p.set_defaults(func=cmd_extract)

    p = sub.add_parser("load", help="中間ファイルからチャンクを作り、埋め込んで登録する")
    p.add_argument("--doc", action="append", metavar="doc_id",
                   help="この文書だけを処理する（繰り返し指定できる。省くと中間ファイルのある全文書）")
    p.add_argument("--collection", metavar="名前",
                   help="登録先のコレクションを替える（検証用。省くと本物のコレクション）")
    p.set_defaults(func=cmd_load)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except (ConfigError, manifest.ManifestError, LoadError, embed.EmbedError, store.StoreError) as e:
        _error(str(e))
        return 1

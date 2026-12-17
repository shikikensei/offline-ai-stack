"""題材の一覧（corpus/manifest.yaml）の読み込み（指示書7.3）。

ingest は、ここにある文書だけを処理する。題名・版・言語も、PDF のメタデータではなくこの一覧の値を使う。
"""

import re
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

import yaml

MANIFEST_NAME = "manifest.yaml"

# doc_id と project_id は、中間ファイルの置き場所（work/<project_id>/<doc_id>/）の名前に使う
_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
_SHA256 = re.compile(r"[0-9a-fA-F]{64}")
_REQUIRED = ("doc_id", "project_id", "title", "version", "lang", "pages", "sha256", "file")


class ManifestError(Exception):
    """manifest の誤り。メッセージは、そのまま利用者に見せる。"""


@dataclass(frozen=True)
class ManifestDoc:
    doc_id: str
    project_id: str
    title: str
    version: str
    lang: str
    pages: int    # PDF の総ページ数（人が確かめて書いた値）
    sha256: str   # manifest に書かれたとおりの値（比べるときは小文字にそろえる）
    file: str     # 題材の置き場所からの相対パス


def is_safe_id(value: str) -> bool:
    """ディレクトリ名に使ってよい形のIDかどうか。"""
    return isinstance(value, str) and bool(_ID.fullmatch(value))


def load_manifest(corpus_dir: Path) -> list[ManifestDoc]:
    """manifest を読み、文書の一覧を返す。形が違えば ManifestError。"""
    path = corpus_dir / MANIFEST_NAME
    try:
        with open(path, encoding="utf-8") as f:
            items = yaml.safe_load(f)
    except FileNotFoundError:
        raise ManifestError(f"題材の置き場所に {MANIFEST_NAME} が無い") from None
    except (OSError, yaml.YAMLError) as e:
        raise ManifestError(f"{MANIFEST_NAME} を読めなかった: {e}") from None
    if not isinstance(items, list) or not items:
        raise ManifestError(f"{MANIFEST_NAME} に文書が1件も無い")

    docs: list[ManifestDoc] = []
    seen: set[str] = set()
    for number, item in enumerate(items, 1):
        where = f"manifest の {number} 件目"
        if not isinstance(item, dict):
            raise ManifestError(f"{where}が、キーと値の並びになっていない")
        missing = [k for k in _REQUIRED if item.get(k) is None]
        if missing:
            raise ManifestError(f"{where}に項目が無い: {', '.join(missing)}")
        doc_id = str(item["doc_id"])
        where = f"manifest の {doc_id}"
        for key in ("doc_id", "project_id"):
            if not is_safe_id(str(item[key])):
                raise ManifestError(f"{where}：{key} に使えない文字がある（英数字と . _ - だけ）")
        if doc_id in seen:
            raise ManifestError(f"{where}：同じ doc_id が2回出てくる")
        seen.add(doc_id)
        pages = item["pages"]
        if isinstance(pages, bool) or not isinstance(pages, int) or pages < 1:
            raise ManifestError(f"{where}：pages が1以上の整数になっていない")
        sha256 = str(item["sha256"])
        if not _SHA256.fullmatch(sha256):
            raise ManifestError(f"{where}：sha256 が16進64桁になっていない（PDF を取得してから記入する）")
        file = str(item["file"])
        relative = PurePosixPath(file)
        if relative.is_absolute() or ".." in relative.parts or not relative.name:
            raise ManifestError(f"{where}：file は、題材の置き場所からの相対パスで書く")
        for key in ("title", "version", "lang"):
            if not str(item[key]).strip():
                raise ManifestError(f"{where}：{key} が空になっている")
        docs.append(ManifestDoc(
            doc_id=doc_id,
            project_id=str(item["project_id"]),
            title=str(item["title"]),
            version=str(item["version"]),
            lang=str(item["lang"]),
            pages=pages,
            sha256=sha256,
            file=file,
        ))
    return docs

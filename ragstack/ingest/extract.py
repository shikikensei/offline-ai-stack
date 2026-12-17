"""抽出（指示書5.1）。PDF からページ単位でテキストを取り出し、中間ファイルに保存する。

- 中間ファイルは work/<project_id>/<doc_id>/pages.jsonl（1行=1ページ）。
- SHA-256 が manifest と一致しない PDF は拒否する（中間ファイルを作らない）。
- 題名・版・言語は manifest の値を使う。PDF のメタデータは読まない（指示書11章）。
- 取り出したテキストには手を加えない。整える処理は登録（load）の側で行う（やり直しやすいため）。
"""

import hashlib
import json
import os
from pathlib import Path

import pypdfium2 as pdfium

from .manifest import ManifestDoc

EXTRACTOR = "pypdfium2"
PAGES_NAME = "pages.jsonl"


class ExtractError(Exception):
    """抽出できなかった・拒否した。メッセージは、そのまま利用者に見せる。"""


def extractor_version() -> str:
    """抽出器の版。テキストを実際に取り出すのは同梱の PDFium なので、その版も添える。"""
    return f"{pdfium.PYPDFIUM_INFO.version} (pdfium {pdfium.PDFIUM_INFO.version})"


def pages_path(work_dir: Path, project_id: str, doc_id: str) -> Path:
    return work_dir / project_id / doc_id / PAGES_NAME


def _page_texts(data: bytes) -> list[str]:
    """PDF の全ページのテキストを、ページ順に返す。テキストの無いページは空文字列。"""
    try:
        pdf = pdfium.PdfDocument(data)
    except pdfium.PdfiumError as e:
        raise ExtractError(f"PDF を開けなかった: {e}") from None
    try:
        texts = []
        for index in range(len(pdf)):
            page = pdf[index]
            try:
                textpage = page.get_textpage()
                try:
                    texts.append(textpage.get_text_bounded())
                finally:
                    textpage.close()
            finally:
                page.close()
        return texts
    except pdfium.PdfiumError as e:
        raise ExtractError(f"テキストを取り出せなかった: {e}") from None
    finally:
        pdf.close()


def extract_document(doc: ManifestDoc, corpus_dir: Path, work_dir: Path) -> dict:
    """manifest の1文書を抽出し、中間ファイルを書く。

    戻り値は表示用の件数（pages、empty_pages、chars）。
    PDF が無い、SHA-256 が合わない、ページ数が manifest と違うときは ExtractError（中間ファイルは作らない）。
    """
    pdf_path = corpus_dir / doc.file
    try:
        # 照合したバイト列そのものから抽出する（照合と抽出のあいだに差し替わらないように、1回だけ読む）
        data = pdf_path.read_bytes()
    except FileNotFoundError:
        raise ExtractError(f"PDF が無い（題材の置き場所の {doc.file} に置く）") from None
    except OSError as e:
        raise ExtractError(f"PDF を読めなかった: {e}") from None

    actual = hashlib.sha256(data).hexdigest()
    if actual != doc.sha256.lower():
        raise ExtractError(
            "SHA-256 が manifest と一致しないので拒否した"
            f"（manifest: {doc.sha256.lower()[:12]}…、置かれている PDF: {actual[:12]}…）")

    texts = _page_texts(data)
    if len(texts) != doc.pages:
        raise ExtractError(
            f"ページ数が manifest と違う（PDF は {len(texts)} ページ、manifest の pages は {doc.pages}）")

    version = extractor_version()
    out_path = pages_path(work_dir, doc.project_id, doc.doc_id)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    # 書きかけのファイルを残さないよう、別名で書き終えてから置き換える
    tmp_path = out_path.with_name(out_path.name + ".tmp")
    try:
        with open(tmp_path, "w", encoding="utf-8", newline="\n") as f:
            for page_no, text in enumerate(texts, 1):
                row = {
                    "doc_id": doc.doc_id,
                    "project_id": doc.project_id,
                    "title": doc.title,
                    "version": doc.version,
                    "lang": doc.lang,
                    "page_no": page_no,
                    "text": text,
                    "extractor": EXTRACTOR,
                    "extractor_version": version,
                    "sha256": doc.sha256,
                }
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
        os.replace(tmp_path, out_path)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise

    return {
        "pages": len(texts),
        "empty_pages": sum(1 for t in texts if not t.strip()),
        "chars": sum(len(t) for t in texts),
    }

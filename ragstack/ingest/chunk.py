"""チャンク化（指示書5.1）。固定長＋重なり。

- 同じ文書の全ページを連結してから切る（ページの境目で文が切れないように）。
- 各チャンクは、本文の最初と最後の文字が載っているページを page_start / page_end として持つ。
- サイズと重なりの単位は文字数。値は config.yaml の chunk.size と chunk.overlap。
"""

import uuid
from bisect import bisect_right
from collections.abc import Sequence
from dataclasses import dataclass

# ページとページのあいだに入れる文字（ページ内の行の区切りと同じ改行）
PAGE_SEPARATOR = "\n"

# チャンクのIDを作るときの名前空間（固定値。変えると全チャンクのIDが変わる）
_NAMESPACE = uuid.uuid5(uuid.NAMESPACE_URL, "urn:ragstack:chunk")


@dataclass(frozen=True)
class Chunk:
    chunk_id: str
    index: int        # 文書内の通し番号（0始まり）
    text: str
    page_start: int
    page_end: int


def normalize_page_text(text: str) -> str:
    """抽出したテキストを、登録の前に整える。意味を変えない最小限の2点だけ。"""
    # 改行を LF にそろえる（PDFium は行の区切りを CR+LF で返す）
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    # PDFium は、行末のハイフンを制御文字 U+0002 に置き換え、改行を詰めて返す。紙面どおりのハイフンに戻す
    return text.replace("\x02", "-")


def make_chunk_id(doc_id: str, sha256: str, size: int, overlap: int, index: int) -> str:
    """チャンクのID。同じ文書（SHA-256）を同じ設定で切れば、何度作っても同じ値になる。"""
    name = "\n".join([doc_id, sha256.lower(), str(size), str(overlap), str(index)])
    return str(uuid.uuid5(_NAMESPACE, name))


def make_chunks(pages: Sequence[tuple[int, str]], *, doc_id: str, sha256: str,
                size: int, overlap: int) -> list[Chunk]:
    """1文書のページ（ページ番号, テキスト）の並びから、チャンクを作る。"""
    if size < 1 or not 0 <= overlap < size:
        raise ValueError("size は1以上、overlap は0以上で size より小さい値にする")

    # 全ページを連結し、各ページが連結後のどこから始まるかを覚えておく
    parts: list[str] = []
    starts: list[int] = []
    page_nos: list[int] = []
    position = 0
    for page_no, text in pages:
        text = normalize_page_text(text)
        parts.append(text)
        starts.append(position)
        page_nos.append(page_no)
        position += len(text) + len(PAGE_SEPARATOR)
    full = PAGE_SEPARATOR.join(parts)

    def page_at(offset: int) -> int:
        return page_nos[bisect_right(starts, offset) - 1]

    chunks: list[Chunk] = []
    step = size - overlap
    start = 0
    while start < len(full):
        end = min(start + size, len(full))
        window = full[start:end]
        body = window.strip()
        if body:
            # ページは、前後の空白を除いた本文の、最初と最後の文字で決める
            first = start + (len(window) - len(window.lstrip()))
            last = first + len(body) - 1
            index = len(chunks)
            chunks.append(Chunk(
                chunk_id=make_chunk_id(doc_id, sha256, size, overlap, index),
                index=index,
                text=body,
                page_start=page_at(first),
                page_end=page_at(last),
            ))
        if end == len(full):
            break
        start += step
    return chunks

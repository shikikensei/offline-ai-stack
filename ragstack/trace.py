"""トレース（指示書5.3）。質問1件を1行の JSON にして、traces/YYYY-MM-DD.jsonl に残す。

- 書き出し先を決めて追記するのは、write_trace の1箇所だけ（指示書5.3）。ver1.1 でプロジェクト単位に分けるときは、
  write_trace と、読む側の _files だけを変える。
- 置き場は、コンテナの中の /traces（compose.yaml が、リポジトリの traces/ を渡す）。置き場を知っているのも、
  このファイルだけ。
- トレースには、質問、拾ったチャンク、プロンプト、回答、思考の本文が入る。ログには出さない。ここでは消さない。
- 読む側（find_trace、recent_traces）と、表示のコマンドも、ここに置く。ふだんは scripts/trace.sh から呼ぶ
  （rag-api のコンテナの中で動く）。
    python -m ragstack.trace show <trace_id>     その1件を表示する
    python -m ragstack.trace list [-n 件数]      新しい順の一覧
- 標準ライブラリだけを使う。
"""

import argparse
import datetime
import json
import os
import sys
import threading
import uuid
from pathlib import Path

TRACE_DIR = Path("/traces")
_SUFFIX = ".jsonl"
_QUESTION_HEAD = 30                # 一覧に出す、質問の先頭の字数
_write_lock = threading.Lock()     # 同時に終わった質問の行が、混ざらないようにする


class TraceError(Exception):
    """トレースを書けない、または読めない。メッセージは、そのまま利用者に見せる。"""


def new_trace_id() -> str:
    """質問ごとの ID（16進 32 桁）。"""
    return uuid.uuid4().hex


def now() -> datetime.datetime:
    """いまの時刻（時差つき）。時差は、コンテナの時刻の設定（compose.yaml の TZ）で決まる。"""
    return datetime.datetime.now().astimezone()


def check_writable() -> None:
    """置き場があって、書けることを確かめる（起動時に呼ぶ）。だめなら TraceError。"""
    if not TRACE_DIR.is_dir():
        raise TraceError(
            f"トレースの置き場 {TRACE_DIR} が無い（compose.yaml の rag-api に、traces のマウントがあるか確かめる）")
    if not os.access(TRACE_DIR, os.W_OK | os.X_OK):
        raise TraceError(f"トレースの置き場 {TRACE_DIR} に書き込めない（マウントが読み取り専用になっていないか確かめる）")


def _pages_of(hit) -> dict:
    return {"page_start": hit.page_start, "page_end": hit.page_end}


def make_record(*, trace_id: str, timestamp: datetime.datetime, user: str | None, question: str,
                hits: list, messages: list, answer: str, thinking: str, config: dict, latency_ms: dict,
                result: str, error: str | None, stream: bool, sources: list) -> dict:
    """トレース1件の中身を作る。項目の名前と並びを決めるのは、ここだけ（読む側の format_trace も、この形に合わせる）。

    前半の 10 項目が指示書5.3。後ろの4項目（result、error、stream、sources）は、ステップ4で足した。
    - timestamp：要求を受けた時刻（時差つき）
    - hits：拾ったチャンク（検索結果。順位の順）。sources：そのうち、回答に出典として付けたもの
    - messages：LLM に渡したメッセージの全文
    - answer：回答の本文（出典の行は含めない。出典は sources にある）。thinking：思考（無ければ空）
    - latency_ms：ミリ秒（embedding、search、generation、total）。検索までが済まなかったときの embedding と search、
      生成に入らなかったときの generation は null
    - result：成功／失敗／切断。error：失敗の理由（利用者に返した文。無ければ null）
    """
    return {
        "trace_id": trace_id,
        "timestamp": timestamp.isoformat(timespec="milliseconds"),
        "user": user,
        "question": question,
        "retrieved": [{
            "number": hit.number, "chunk_id": hit.chunk_id, "doc_id": hit.doc_id, "project_id": hit.project_id,
            "title": hit.title, "lang": hit.lang, **_pages_of(hit), "score": hit.score, "text": hit.text,
        } for hit in hits],
        "prompt": [{"role": message["role"], "content": message["content"]} for message in messages],
        "answer": answer,
        "thinking": thinking,
        "config": config,
        "latency_ms": latency_ms,
        "result": result,
        "error": error,
        "stream": stream,
        "sources": [{"number": hit.number, "doc_id": hit.doc_id, "title": hit.title, **_pages_of(hit)}
                    for hit in sources],
    }


def write_trace(record: dict) -> Path:
    """トレースを1件、1行で追記する。書き出し先を決めるのは、ここだけ。

    record は make_record で作ったもの。ファイルは、timestamp の日付ごとに分ける。
    """
    day = datetime.datetime.fromisoformat(record["timestamp"]).date().isoformat()
    path = TRACE_DIR / f"{day}{_SUFFIX}"
    line = json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n"
    # errors：LLM の出力に、UTF-8 で書けない文字（対になっていないサロゲート）が混ざっていても、行を失わない。
    # その文字は \uXXXX の形で書かれ、JSON として読み戻せる。
    data = memoryview(line.encode("utf-8", errors="backslashreplace"))
    with _write_lock:
        # buffering=0：ためずに、1行をそのまま追記する（ふつうは1回の書き込みで済む。残りがあれば続けて書く）
        with open(path, "ab", buffering=0) as f:
            while data:
                data = data[f.write(data):]
    return path


def _files() -> list[Path]:
    """トレースのファイルを、古い順に並べる（ファイル名が日付なので、名前の順）。"""
    if not TRACE_DIR.is_dir():
        raise TraceError(f"トレースの置き場 {TRACE_DIR} が無い")
    return sorted(path for path in TRACE_DIR.iterdir() if path.is_file() and path.name.endswith(_SUFFIX))


def _parse(raw: str) -> dict | None:
    try:
        record = json.loads(raw)
    except ValueError:
        return None
    return record if isinstance(record, dict) else None


def find_trace(trace_id: str) -> tuple[list[dict], int]:
    """trace_id のトレースを探す。戻り値は（見つけた行の並び, その trace_id を含むのに読めなかった行の数）。

    ふつうは1件。1件も無ければ空の並び。途中で切れた行などは、数えて飛ばす。
    """
    if not trace_id:
        return [], 0
    found, unreadable = [], 0
    for path in _files():
        with open(path, encoding="utf-8", errors="replace") as f:
            for raw in f:
                if trace_id not in raw:
                    continue
                record = _parse(raw)
                if record is None:
                    unreadable += 1
                elif record.get("trace_id") == trace_id:
                    found.append(record)
    return found, unreadable


def recent_traces(count: int) -> tuple[list[dict], int]:
    """新しい順に、最大 count 件のトレースを返す。戻り値は（行の並び, 読めなくて飛ばした行の数）。

    同じ日の中では、書かれた順（質問が終わった順）の逆になる。
    """
    records, unreadable = [], 0
    for path in reversed(_files()):
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = [raw for raw in f if raw.strip()]
        for raw in reversed(lines):
            record = _parse(raw)
            if record is None:
                unreadable += 1
                continue
            records.append(record)
            if len(records) >= count:
                return records, unreadable
    return records, unreadable


def _pages(item: dict) -> str:
    start, end = item.get("page_start"), item.get("page_end")
    return f"p.{start}" if start == end else f"p.{start}-{end}"


def _block(value) -> dict:
    return value if isinstance(value, dict) else {}


def _items(value) -> list[dict]:
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def format_trace(record: dict) -> str:
    """トレース1件を、人が読む形にする（質問 → 拾ったチャンク → プロンプト → 思考 → 回答 → 出典）。"""
    config, latency = _block(record.get("config")), _block(record.get("latency_ms"))

    def setting(section: str, key: str):
        return _block(config.get(section)).get(key, "-")

    def text(value) -> str:
        return value if isinstance(value, str) and value else "（無し）"

    out = [
        f"trace_id：{record.get('trace_id')}",
        f"時刻：{record.get('timestamp')}",
        f"利用者：{record.get('user') or '（無し）'}",
        f"結果：{record.get('result', '-')}（stream: {'true' if record.get('stream') else 'false'}）",
    ]
    if record.get("error"):
        out.append(f"エラー：{record['error']}")
    out.append(
        f"設定：LLM {setting('llm', 'model')}（文脈長 {setting('llm', 'context_length')}）"
        f"／埋め込み {setting('embedding', 'model')}"
        f"／top_k {setting('retrieval', 'top_k')}／hybrid_alpha {setting('retrieval', 'hybrid_alpha')}"
        f"／チャンク {setting('chunk', 'size')} 字・重なり {setting('chunk', 'overlap')} 字")
    out.append(
        f"所要時間：埋め込み {latency.get('embedding', '-')} ms／検索 {latency.get('search', '-')} ms"
        f"／生成 {latency.get('generation', '-')} ms／合計 {latency.get('total', '-')} ms")

    out += ["", "== 質問 ==", text(record.get("question")), ""]

    retrieved = _items(record.get("retrieved"))
    out.append(f"== 拾ったチャンク（{len(retrieved)} 件）==")
    for chunk in retrieved:
        score = chunk.get("score")
        score = f"{score:.4f}" if isinstance(score, (int, float)) and not isinstance(score, bool) else "-"
        out.append(f"[{chunk.get('number', '-')}] {chunk.get('title', '')} {_pages(chunk)}"
                   f"　chunk_id={chunk.get('chunk_id')}　doc_id={chunk.get('doc_id')}　score={score}")
        out += [text(chunk.get("text")), ""]
    if not retrieved:
        out.append("")

    out.append("== プロンプト ==")
    for message in _items(record.get("prompt")):
        out += [f"--- {message.get('role', '-')} ---", text(message.get("content")), ""]

    thinking = record.get("thinking") if isinstance(record.get("thinking"), str) else ""
    out += [f"== 思考（{len(thinking)} 字）==", text(thinking), ""]
    out += ["== 回答 ==", text(record.get("answer")), ""]

    sources = _items(record.get("sources"))
    out.append(f"== 出典（{len(sources)} 件）==")
    for source in sources:
        out.append(f"[{source.get('number', '-')}] {source.get('title', '')} {_pages(source)}（{source.get('doc_id')}）")
    return "\n".join(out) + "\n"


def format_row(record: dict) -> str:
    """一覧の1行（時刻、結果、trace_id、利用者、質問の先頭）。"""
    timestamp = str(record.get("timestamp") or "-")[:19].replace("T", " ")
    question = " ".join(str(record.get("question") or "").split())
    head = question[:_QUESTION_HEAD] + ("…" if len(question) > _QUESTION_HEAD else "")
    return (f"{timestamp}  {record.get('result') or '-'}  {record.get('trace_id')}"
            f"  利用者={record.get('user') or '-'}  {head}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="scripts/trace.sh", description="トレース（質問ごとの記録）を見る。")
    sub = parser.add_subparsers(dest="command", required=True)
    show = sub.add_parser(
        "show", help="trace_id の1件を表示する（質問 → 拾ったチャンク → プロンプト → 思考 → 回答 → 出典）")
    show.add_argument("trace_id", help="応答や一覧に出る trace_id（16進 32 桁）")
    listing = sub.add_parser("list", help="新しい順の一覧（時刻、結果、trace_id、利用者、質問の先頭）")
    listing.add_argument("-n", dest="count", type=int, default=20, metavar="件数", help="表示する件数（既定は 20）")
    args = parser.parse_args(argv)

    # 端末の文字コードで書けない文字があっても、途中で止まらないようにする
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(errors="backslashreplace")

    try:
        if args.command == "show":
            trace_id = args.trace_id.strip()
            found, unreadable = find_trace(trace_id)
            if unreadable:
                print(f"注意: この trace_id を含む行のうち、{unreadable} 行を読めなかった（途中で切れた行など）", file=sys.stderr)
            if not found:
                print(f"エラー: trace_id {trace_id} のトレースが見つからない（scripts/trace.sh list で一覧を見る）", file=sys.stderr)
                return 1
            if len(found) > 1:
                print(f"エラー: trace_id {trace_id} のトレースが {len(found)} 行ある（1件に決められない）", file=sys.stderr)
                return 1
            sys.stdout.write(format_trace(found[0]))
            return 0

        if args.count < 1:
            print("エラー: 件数（-n）は1以上にする", file=sys.stderr)
            return 1
        records, unreadable = recent_traces(args.count)
        for record in records:
            print(format_row(record))
        if not records:
            print("トレースは、まだ1件も無い", file=sys.stderr)
        if unreadable:
            print(f"注意: 読めない行を {unreadable} 行飛ばした（途中で切れた行など）", file=sys.stderr)
        return 0
    except TraceError as e:
        print(f"エラー: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

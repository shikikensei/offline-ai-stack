"""rag-api の入口（指示書5.2）。OpenAI 互換の受け口を2つだけ持つ。

  GET  /v1/models             モデルの一覧（config.yaml の api.model_id の1件だけ）
  POST /v1/chat/completions   質問応答（stream が true でも false でも）

- 呼び出し元（Open WebUI）の鍵は検査しない。内部ネットワークの中だけで待ち受ける（compose.yaml）。
- 受け取るのは JSON だけ（フォームは読まない）。
- 利用者のID は、Open WebUI が転送してくるヘッダ（X-OpenWebUI-User-Id）から受け取る。無ければ「無し」として扱う。
- 思考モードの出力は返さない。回答の本文と出典だけを返す（指示書4.3）。
- ログには、質問ごとに件数と所要時間を1行で出す。質問文、拾ったチャンク、回答は出さない。
- 時間のかかる処理（埋め込み、検索、生成）は、別のスレッドで動かす（標準ライブラリの asyncio.to_thread）。
  stream のときは、同期のジェネレータを StreamingResponse に渡す（Starlette が別のスレッドで1つずつ取り出す）。
"""

import asyncio
import json
import logging
import sys
import time
import uuid
from pathlib import Path

from starlette.applications import Starlette
from starlette.background import BackgroundTask
from starlette.exceptions import HTTPException
from starlette.requests import Request
from starlette.responses import JSONResponse, StreamingResponse
from starlette.routing import Route

from ..config import DEFAULT_PATH, ConfigError, load_config
from . import citations, llm
from .pipeline import Pipeline, PipelineError, Retrieved, empty_answer_message

USER_ID_HEADER = "x-openwebui-user-id"   # Open WebUI の ENABLE_FORWARD_USER_INFO_HEADERS で付くヘッダ

# stream で、思考の間（本文がまだ無い間）に、この秒数ごとに送る空の行（SSE のコメント。受け手は読み飛ばす）。
# 送るたびに、受け手が切断していないかが分かる。切断していれば、そこで生成をやめる。
KEEPALIVE_SECONDS = 1.0
KEEPALIVE_LINE = ": keep-alive\n\n"

log = logging.getLogger("ragstack.api")


def _setup_logging() -> None:
    if log.handlers:
        return
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("%(levelname)s:     rag-api %(message)s"))
    log.addHandler(handler)
    log.setLevel(logging.INFO)
    log.propagate = False


def _error(status: int, message: str, kind: str) -> JSONResponse:
    """OpenAI 形式のエラー。message は利用者に見せる文（日本語）。"""
    return JSONResponse({"error": {"message": message, "type": kind, "param": None, "code": None}},
                        status_code=status)


class BadRequest(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def _question(body: dict) -> str:
    """最後の user メッセージの本文を、質問として取り出す。"""
    messages = body.get("messages")
    if not isinstance(messages, list) or not messages:
        raise BadRequest("messages がありません")
    for message in reversed(messages):
        if not isinstance(message, dict) or message.get("role") != "user":
            continue
        content = message.get("content")
        if isinstance(content, str):
            text = content
        elif isinstance(content, list):
            # 部品に分かれた形（[{"type": "text", "text": "..."}]）。文字の部品だけをつなぐ
            text = "\n".join(part["text"] for part in content
                             if isinstance(part, dict) and part.get("type") == "text"
                             and isinstance(part.get("text"), str))
        else:
            text = ""
        if not text.strip():
            raise BadRequest("質問が空です")
        return text.strip()
    raise BadRequest("messages に、role が user のメッセージがありません")


def _completion(pipeline: Pipeline, completion_id: str, created: int, content: str, stats: dict) -> dict:
    prompt_tokens = stats.get("prompt_eval_count") if isinstance(stats.get("prompt_eval_count"), int) else 0
    completion_tokens = stats.get("eval_count") if isinstance(stats.get("eval_count"), int) else 0
    return {
        "id": completion_id,
        "object": "chat.completion",
        "created": created,
        "model": pipeline.model_id,
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": content},
            "finish_reason": "length" if stats.get("done_reason") == "length" else "stop",
        }],
        "usage": {"prompt_tokens": prompt_tokens, "completion_tokens": completion_tokens,
                  "total_tokens": prompt_tokens + completion_tokens},
    }


def _log_done(*, stream: bool, retrieved: Retrieved, started: float, generate_started: float,
              first_content: float | None, sources: int, answer_chars: int, thinking_chars: int, result: str) -> None:
    now = time.monotonic()
    log.info(
        "質問応答 stream=%s 結果=%s 検索=%d件 出典=%d件 埋め込み=%.2f秒 検索=%.2f秒 生成=%.2f秒 本文の最初まで=%s 合計=%.2f秒 思考=%d字 本文=%d字",
        "true" if stream else "false", result, len(retrieved.hits), sources,
        retrieved.embed_seconds, retrieved.search_seconds, now - generate_started,
        "-" if first_content is None else "%.2f秒" % (first_content - generate_started),
        now - started, thinking_chars, answer_chars)


class _StreamRun:
    """stream の応答1回分。events() が SSE の行を1つずつ作り、finish() が後始末（接続を閉じる、ログを1行出す）をする。

    finish() は、応答が終わったとき（受け手が途中で切断したときも）に Starlette から呼ばれる。
    受け手が切断すると、events() は途中の yield で止まったままになり、続きは実行されないので、
    後始末を events() の中だけに書くと、接続が閉じられず、ログも出ない（実機で確かめた）。
    """

    def __init__(self, pipeline: Pipeline, retrieved: Retrieved, chat: llm.ChatStream,
                 completion_id: str, created: int, started: float, generate_started: float):
        self._pipeline = pipeline
        self._retrieved = retrieved
        self._chat = chat
        self._completion_id = completion_id
        self._created = created
        self._started = started
        self._generate_started = generate_started
        self._parts: list[str] = []
        self._thinking_chars = 0
        self._sources = 0
        self._first_content: float | None = None
        self._result = "切断"   # 最後まで流せなかったとき（受け手が切断したとき）に残る値
        self._finished = False

    def _chunk(self, delta: dict, finish_reason: str | None = None) -> str:
        payload = {"id": self._completion_id, "object": "chat.completion.chunk", "created": self._created,
                   "model": self._pipeline.model_id,
                   "choices": [{"index": 0, "delta": delta, "finish_reason": finish_reason}]}
        return "data: " + json.dumps(payload, ensure_ascii=False) + "\n\n"

    @staticmethod
    def _error_event(message: str) -> str:
        payload = {"error": {"message": message, "type": "server_error", "param": None, "code": None}}
        return "data: " + json.dumps(payload, ensure_ascii=False) + "\n\n"

    def events(self):
        """SSE の行を1つずつ作る。本文は届いた順にそのまま流し、読み終えたら出典を1回で流す。思考は流さない。"""
        try:
            yield self._chunk({"role": "assistant", "content": ""})
            last_sent = time.monotonic()
            for kind, text in self._chat:
                now = time.monotonic()
                if kind == "content":
                    if not self._parts:
                        text = text.lstrip()   # 本文の先頭の空白と改行は落とす
                        if not text:
                            continue
                        self._first_content = now
                    self._parts.append(text)
                    yield self._chunk({"content": text})
                    last_sent = now
                else:
                    self._thinking_chars += len(text)
                    if now - last_sent >= KEEPALIVE_SECONDS:
                        yield KEEPALIVE_LINE
                        last_sent = now
            body = "".join(self._parts)
            if not body.strip():
                self._result = "本文なし"
                yield self._error_event(empty_answer_message(self._chat.stats))
            else:
                tail, self._sources = citations.sources_tail(body, self._retrieved.hits)
                if tail:
                    yield self._chunk({"content": tail})
                yield self._chunk({}, "length" if self._chat.stats.get("done_reason") == "length" else "stop")
                self._result = "成功"
            yield "data: [DONE]\n\n"
        except llm.LLMError as e:
            if self._finished:
                return   # 受け手が切断して、後始末で接続を閉じたあと。伝える相手がいない
            self._result = "失敗"
            log.warning("生成の途中で失敗した: %s", e)
            yield self._error_event(f"LLM の応答を最後まで受け取れませんでした: {e}")
            yield "data: [DONE]\n\n"
        finally:
            self.finish()

    def finish(self) -> None:
        """LLM との接続を閉じ、ログを1行出す。2回呼ばれても、2回目は何もしない。"""
        if self._finished:
            return
        self._finished = True
        self._chat.close()
        _log_done(stream=True, retrieved=self._retrieved, started=self._started,
                  generate_started=self._generate_started, first_content=self._first_content,
                  sources=self._sources, answer_chars=len("".join(self._parts)),
                  thinking_chars=self._thinking_chars, result=self._result)


async def models(request: Request) -> JSONResponse:
    pipeline: Pipeline = request.app.state.pipeline
    return JSONResponse({"object": "list", "data": [
        {"id": pipeline.model_id, "object": "model", "created": request.app.state.started, "owned_by": "rag-api"},
    ]})


async def chat_completions(request: Request):
    pipeline: Pipeline = request.app.state.pipeline
    started = time.monotonic()
    try:
        try:
            body = await request.json()
        except ValueError:
            raise BadRequest("要求の本文を JSON として読めません") from None
        if not isinstance(body, dict):
            raise BadRequest("要求の本文が、JSON のオブジェクトではありません")
        model = body.get("model")
        if model is not None and model != pipeline.model_id:
            raise BadRequest(f"モデル {model} はありません（使えるのは {pipeline.model_id}）", status=404)
        stream = body.get("stream", False)
        if not isinstance(stream, bool):
            raise BadRequest("stream は true か false で指定します")
        question = _question(body)
    except BadRequest as e:
        return _error(e.status, str(e), "invalid_request_error")

    user = request.headers.get(USER_ID_HEADER) or None
    completion_id = "chatcmpl-" + uuid.uuid4().hex
    created = int(time.time())

    try:
        retrieved = await asyncio.to_thread(pipeline.retrieve, question, user)
        generate_started = time.monotonic()
        if not stream:
            answer = await asyncio.to_thread(pipeline.answer, retrieved)
            _log_done(stream=False, retrieved=retrieved, started=started, generate_started=generate_started,
                      first_content=None, sources=answer.sources, answer_chars=answer.answer_chars,
                      thinking_chars=answer.thinking_chars, result="成功")
            return JSONResponse(_completion(pipeline, completion_id, created, answer.content, answer.stats))
        # stream でも、LLM がつながるところまでは先に済ませる（つながらなければ、HTTP のエラーで返せる）
        chat = await asyncio.to_thread(pipeline.open_answer, retrieved)
    except PipelineError as e:
        log.warning("質問応答 結果=失敗（HTTP %d）: %s", e.status, e)
        return _error(e.status, str(e), e.kind)

    run = _StreamRun(pipeline, retrieved, chat, completion_id, created, started, generate_started)
    return StreamingResponse(
        run.events(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache"},
        # 応答が終わったら（受け手が途中で切断したときも）後始末をする。接続を閉じると、Ollama は生成をやめる
        background=BackgroundTask(run.finish),
    )


async def http_error(request: Request, exc: HTTPException) -> JSONResponse:
    messages = {404: "その URL はありません", 405: "その URL では、このメソッドは使えません"}
    return _error(exc.status_code, messages.get(exc.status_code, str(exc.detail)), "invalid_request_error")


async def server_error(request: Request, exc: Exception) -> JSONResponse:
    return _error(500, "rag-api の中でエラーが起きました（podman logs rag-api で詳細を見てください）", "server_error")


def create_app(config_path: Path = DEFAULT_PATH) -> Starlette:
    """設定とプロンプトを読み、アプリケーションを作る。設定に誤りがあれば ConfigError。"""
    _setup_logging()
    pipeline = Pipeline(load_config(config_path), config_path.parent)
    app = Starlette(
        routes=[
            Route("/v1/models", models, methods=["GET"]),
            Route("/v1/chat/completions", chat_completions, methods=["POST"]),
        ],
        exception_handlers={HTTPException: http_error, 500: server_error},
    )
    app.state.pipeline = pipeline
    app.state.started = int(time.time())
    log.info("設定を読んだ（モデルの id: %s）", pipeline.model_id)
    return app


try:
    app = create_app()
except ConfigError as e:
    # 設定の誤りは、スタックトレースではなく1行で伝えて終わる（podman logs rag-api で読める）
    print(f"エラー: {e}", file=sys.stderr)
    sys.exit(1)

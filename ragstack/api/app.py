"""rag-api の入口（指示書5.2）。OpenAI 互換の受け口を2つだけ持つ。

  GET  /v1/models             モデルの一覧（config.yaml の api.model_id の1件だけ）
  POST /v1/chat/completions   質問応答（stream が true でも false でも）

- 呼び出し元（Open WebUI）の鍵は検査しない。内部ネットワークの中だけで待ち受ける（compose.yaml）。
- 受け取るのは JSON だけ（フォームは読まない）。
- 利用者のID は、Open WebUI が転送してくるヘッダ（X-OpenWebUI-User-Id）から受け取る。無ければ「無し」として扱う。
- 思考モードの出力は返さない。回答の本文と出典だけを返す（指示書4.3）。
- 質問として受け付けた要求は、終わり方（成功・失敗・切断）によらず、トレースに1行残す（指示書5.3。書き出し先を
  決めるのは ragstack/trace.py）。応答には trace_id を入れる。形の誤った要求（400・404）は残さない。
- ログには、質問ごとに trace_id、件数、所要時間を1行で出す。質問文、拾ったチャンク、回答は出さない（トレースにある）。
- 時間のかかる処理（埋め込み、検索、生成）は、別のスレッドで動かす（標準ライブラリの asyncio.to_thread）。
  stream のときは、同期のジェネレータを StreamingResponse に渡す（Starlette が別のスレッドで1つずつ取り出す）。
"""

import asyncio
import datetime
import json
import logging
import sys
import threading
import time
from pathlib import Path

from starlette.applications import Starlette
from starlette.background import BackgroundTask
from starlette.exceptions import HTTPException
from starlette.requests import Request
from starlette.responses import JSONResponse, StreamingResponse
from starlette.routing import Route

from .. import trace
from ..config import DEFAULT_PATH, ConfigError, load_config
from . import citations, llm
from .pipeline import Answer, Pipeline, PipelineError, Retrieved, empty_answer_message

USER_ID_HEADER = "x-openwebui-user-id"   # Open WebUI の ENABLE_FORWARD_USER_INFO_HEADERS で付くヘッダ

# stream で、思考の間（本文がまだ無い間）に、この秒数ごとに送る空の行（SSE のコメント。受け手は読み飛ばす）。
# 送るたびに、受け手が切断していないかが分かる。切断していれば、そこで生成をやめる。
KEEPALIVE_SECONDS = 1.0
KEEPALIVE_LINE = ": keep-alive\n\n"

INTERNAL_ERROR_MESSAGE = "rag-api の中でエラーが起きました（podman logs rag-api で詳細を見てください）"
CANCELLED_MESSAGE = "回答を返す前に、処理が取り消されました"

log = logging.getLogger("ragstack.api")


def _setup_logging() -> None:
    if log.handlers:
        return
    handler = logging.StreamHandler()
    handler.setFormatter(logging.Formatter("%(levelname)s:     rag-api %(message)s"))
    log.addHandler(handler)
    log.setLevel(logging.INFO)
    log.propagate = False


def _error(status: int, message: str, kind: str, trace_id: str | None = None) -> JSONResponse:
    """OpenAI 形式のエラー。message は利用者に見せる文（日本語）。

    質問として受け付けたあとの失敗には、trace_id を付ける（トレースに1行残っている）。
    """
    payload: dict = {"error": {"message": message, "type": kind, "param": None, "code": None}}
    if trace_id is not None:
        payload["trace_id"] = trace_id
    return JSONResponse(payload, status_code=status)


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


def _seconds(value: float | None) -> str:
    return "-" if value is None else "%.2f秒" % value


def _milliseconds(value: float | None) -> int | None:
    return None if value is None else round(value * 1000)


class _Run:
    """質問1件分（受け付けてから、応答が終わるまで）の記録。

    finish() が後始末（LLM との接続を閉じる、ログを1行出す、トレースを1行書く）をする。終わり方（成功・失敗・切断）に
    よらず、必ず1回だけ行う（何回呼ばれても、2回目からは何もしない）。
    - stream なし：応答を返す前に呼ぶ。
    - stream あり：[DONE] を送る前に呼ぶ（[DONE] が届いた時点で、トレースの行がある）。応答が終わったとき
      （受け手が途中で切断したときも）にも、Starlette から呼ばれる。受け手が切断すると、events() は途中の yield で
      止まったままになり、続きは実行されないので、後始末を events() の中だけに書くと、接続が閉じられず、
      ログもトレースも残らない（実機で確かめた）。
    """

    def __init__(self, pipeline: Pipeline, *, received: datetime.datetime, started: float,
                 user: str | None, question: str, stream: bool):
        self.trace_id = trace.new_trace_id()
        self._completion_id = "chatcmpl-" + self.trace_id
        self._created = int(time.time())
        self._pipeline = pipeline
        self._received = received            # 要求を受けた時刻（トレースの timestamp）
        self._started = started              # 同じ時点の、経過時間を測るための値
        self._user = user
        self._question = question
        self._stream = stream
        self._retrieved: Retrieved | None = None
        self._generate_started: float | None = None
        self._chat: llm.ChatStream | None = None
        self._parts: list[str] = []          # 回答の本文（出典を除く）
        self._thinking: list[str] = []       # 思考（利用者には返さない。トレースに残す）
        self._sources: list = []             # 出典にしたチャンク
        self._first_content: float | None = None
        self._result = "切断"                # 最後まで流せなかったとき（受け手が切断したとき）に残る値
        self._error: str | None = None
        self._finished = False
        self._lock = threading.Lock()

    # ---- 進み具合の記録 ----

    def searched(self, retrieved: Retrieved) -> None:
        """検索が済んだ。ここから先が「生成」の時間になる。"""
        self._retrieved = retrieved
        self._generate_started = time.monotonic()

    def opened(self, chat: llm.ChatStream) -> None:
        """LLM の応答の読み始めまで進んだ（stream の応答に使う）。"""
        self._chat = chat

    def answered(self, answer: Answer) -> None:
        """回答が最後までできた（stream なしの応答に使う）。"""
        self._parts = [answer.body]
        self._thinking = [answer.thinking]
        self._sources = answer.sources
        self._result = "成功"

    def failed(self, message: str, *, answer: str = "", thinking: str = "") -> None:
        """失敗した。message は利用者に返す文。answer と thinking は、そこまでに受け取った分（あれば）。"""
        self._result = "失敗"
        self._error = message
        if answer:
            self._parts = [answer]
        if thinking:
            self._thinking = [thinking]

    # ---- 応答の部品（どれにも trace_id を入れる）----

    def completion(self, content: str, stats: dict) -> dict:
        prompt_tokens = stats.get("prompt_eval_count") if isinstance(stats.get("prompt_eval_count"), int) else 0
        completion_tokens = stats.get("eval_count") if isinstance(stats.get("eval_count"), int) else 0
        return {
            "id": self._completion_id,
            "object": "chat.completion",
            "created": self._created,
            "model": self._pipeline.model_id,
            "trace_id": self.trace_id,
            "choices": [{
                "index": 0,
                "message": {"role": "assistant", "content": content},
                "finish_reason": "length" if stats.get("done_reason") == "length" else "stop",
            }],
            "usage": {"prompt_tokens": prompt_tokens, "completion_tokens": completion_tokens,
                      "total_tokens": prompt_tokens + completion_tokens},
        }

    def _chunk(self, delta: dict, finish_reason: str | None = None) -> str:
        payload = {"id": self._completion_id, "object": "chat.completion.chunk", "created": self._created,
                   "model": self._pipeline.model_id, "trace_id": self.trace_id,
                   "choices": [{"index": 0, "delta": delta, "finish_reason": finish_reason}]}
        return "data: " + json.dumps(payload, ensure_ascii=False) + "\n\n"

    def _error_event(self, message: str) -> str:
        payload = {"error": {"message": message, "type": "server_error", "param": None, "code": None},
                   "trace_id": self.trace_id}
        return "data: " + json.dumps(payload, ensure_ascii=False) + "\n\n"

    def events(self):
        """SSE の行を1つずつ作る。本文は届いた順にそのまま流し、読み終えたら出典を1回で流す。思考は流さない。"""
        chat, retrieved = self._chat, self._retrieved
        try:
            yield self._chunk({"role": "assistant", "content": ""})
            last_sent = time.monotonic()
            for kind, text in chat:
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
                    self._thinking.append(text)
                    if now - last_sent >= KEEPALIVE_SECONDS:
                        yield KEEPALIVE_LINE
                        last_sent = now
            body = "".join(self._parts)
            if not body.strip():
                message = empty_answer_message(chat.stats)
                self.failed(message)
                yield self._error_event(message)
            else:
                tail, self._sources = citations.sources_tail(body, retrieved.hits)
                if tail:
                    yield self._chunk({"content": tail})
                yield self._chunk({}, "length" if chat.stats.get("done_reason") == "length" else "stop")
                self._result = "成功"
            self.finish()   # [DONE] より前に、トレースを書く
            yield "data: [DONE]\n\n"
        except llm.LLMError as e:
            if self._finished:
                return   # 受け手が切断して、後始末で接続を閉じたあと。伝える相手がいない
            message = f"LLM の応答を最後まで受け取れませんでした: {e}"
            self.failed(message)
            yield self._error_event(message)
            self.finish()
            yield "data: [DONE]\n\n"
        except Exception:
            self.failed(INTERNAL_ERROR_MESSAGE)   # 想定していないエラー。記録してから、そのまま上げる
            raise
        finally:
            self.finish()

    # ---- 後始末 ----

    def finish(self) -> None:
        """LLM との接続を閉じ、ログを1行出し、トレースを1行書く。2回呼ばれても、2回目は何もしない。"""
        with self._lock:
            if self._finished:
                return
            self._finished = True
        if self._chat is not None:
            self._chat.close()
        now = time.monotonic()
        retrieved = self._retrieved
        answer, thinking = "".join(self._parts), "".join(self._thinking)
        generation = None if self._generate_started is None else now - self._generate_started
        first = (None if self._first_content is None or self._generate_started is None
                 else self._first_content - self._generate_started)

        log.log(
            logging.WARNING if self._result == "失敗" else logging.INFO,
            "質問応答 trace_id=%s stream=%s 結果=%s 検索=%s 出典=%d件 埋め込み=%s 検索=%s 生成=%s 本文の最初まで=%s"
            " 合計=%.2f秒 思考=%d字 本文=%d字%s",
            self.trace_id, "true" if self._stream else "false", self._result,
            "-" if retrieved is None else "%d件" % len(retrieved.hits), len(self._sources),
            _seconds(None if retrieved is None else retrieved.embed_seconds),
            _seconds(None if retrieved is None else retrieved.search_seconds),
            _seconds(generation), _seconds(first), now - self._started, len(thinking), len(answer),
            "" if self._error is None else " エラー=" + self._error)

        try:
            trace.write_trace(trace.make_record(
                trace_id=self.trace_id,
                timestamp=self._received,
                user=self._user,
                question=self._question,
                hits=[] if retrieved is None else retrieved.hits,
                messages=[] if retrieved is None else retrieved.messages,
                answer=answer,
                thinking=thinking,
                config=self._pipeline.runtime_config,
                latency_ms={
                    "embedding": _milliseconds(None if retrieved is None else retrieved.embed_seconds),
                    "search": _milliseconds(None if retrieved is None else retrieved.search_seconds),
                    "generation": _milliseconds(generation),
                    "total": _milliseconds(now - self._started),
                },
                result=self._result,
                error=self._error,
                stream=self._stream,
                sources=self._sources,
            ))
        except Exception as e:   # noqa: BLE001
            # トレースを書けなくても、回答は返す（置き場がいっぱい、など）。原因によらず、ログに1行出して続ける
            log.error("トレースを書けなかった trace_id=%s: %s: %s", self.trace_id, type(e).__name__, e)


async def models(request: Request) -> JSONResponse:
    pipeline: Pipeline = request.app.state.pipeline
    return JSONResponse({"object": "list", "data": [
        {"id": pipeline.model_id, "object": "model", "created": request.app.state.started, "owned_by": "rag-api"},
    ]})


async def chat_completions(request: Request):
    pipeline: Pipeline = request.app.state.pipeline
    received, started = trace.now(), time.monotonic()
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

    # ここから先は、質問として受け付けた要求。終わり方によらず、トレースに1行残す
    user = request.headers.get(USER_ID_HEADER) or None
    run = _Run(pipeline, received=received, started=started, user=user, question=question, stream=stream)
    request.state.trace_id = run.trace_id

    try:
        retrieved = await asyncio.to_thread(pipeline.retrieve, question, user)
        run.searched(retrieved)
        if not stream:
            answer = await asyncio.to_thread(pipeline.answer, retrieved)
            run.answered(answer)
            await asyncio.to_thread(run.finish)   # 応答を返す前に、トレースを書く
            return JSONResponse(run.completion(answer.content, answer.stats))
        # stream でも、LLM がつながるところまでは先に済ませる（つながらなければ、HTTP のエラーで返せる）
        run.opened(await asyncio.to_thread(pipeline.open_answer, retrieved))
    except PipelineError as e:
        run.failed(str(e), answer=e.answer, thinking=e.thinking)
        await asyncio.to_thread(run.finish)
        return _error(e.status, str(e), e.kind, run.trace_id)
    except BaseException as e:
        # 想定していないエラー、または処理の取り消し。記録してから、そのまま上げる
        run.failed(INTERNAL_ERROR_MESSAGE if isinstance(e, Exception) else CANCELLED_MESSAGE)
        run.finish()
        raise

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
    # 質問として受け付けたあとのエラーなら、trace_id が控えてある
    return _error(500, INTERNAL_ERROR_MESSAGE, "server_error", getattr(request.state, "trace_id", None))


def create_app(config_path: Path = DEFAULT_PATH) -> Starlette:
    """設定とプロンプトを読み、アプリケーションを作る。設定に誤りがあれば ConfigError。

    トレースの置き場に書けなければ trace.TraceError（書けないまま、質問を受け付けない）。
    """
    _setup_logging()
    pipeline = Pipeline(load_config(config_path), config_path.parent)
    trace.check_writable()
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
except (ConfigError, trace.TraceError) as e:
    # 設定の誤りと、トレースの置き場の誤りは、スタックトレースではなく1行で伝えて終わる（podman logs rag-api で読める）
    print(f"エラー: {e}", file=sys.stderr)
    sys.exit(1)

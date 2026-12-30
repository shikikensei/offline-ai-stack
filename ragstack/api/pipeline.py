"""質問応答の流れ（指示書5.2）。

  検索先の解決 → 質問を埋め込む → ハイブリッド検索 → プロンプト組立 → LLM で生成 → 出典を付ける

- 設定（config.yaml）とプロンプト（prompts/）は、起動時に1回だけ読む。変えたら rag-api を再起動する。
- Weaviate と Ollama には、質問のたびにつなぐ。つながらないときは、数秒おきに数回やり直してから諦める
  （起動順に依存しない。指示書4.2）。
- 会話の履歴は使わない。検索も回答も、最後の質問だけで行う（ver0 の制限）。
"""

import logging
import time
from dataclasses import dataclass
from pathlib import Path

from ..config import ConfigError, require
from ..ingest import embed, store
from ..targets import resolve_search_targets
from . import citations, llm, search
from . import prompts as prompt_files

ATTEMPTS = 3        # つながらないときに試す回数（最初の1回を含む）
RETRY_WAIT = 2.0    # やり直すまでに待つ秒数

log = logging.getLogger("ragstack.api")


class PipelineError(Exception):
    """質問に答えられなかった。メッセージは、そのまま利用者に見せる。status は HTTP ステータス。"""

    def __init__(self, message: str, *, status: int, kind: str):
        super().__init__(message)
        self.status = status
        self.kind = kind


@dataclass(frozen=True)
class Retrieved:
    """検索までの結果。hits は拾ったチャンク、messages は LLM に渡すメッセージ。"""

    hits: list
    messages: list
    embed_seconds: float
    search_seconds: float


@dataclass(frozen=True)
class Answer:
    """回答。content は本文に出典を付けたもの（思考は含まない）。"""

    content: str
    sources: int          # 出典の件数
    answer_chars: int     # 本文の字数（出典を除く）
    thinking_chars: int   # 思考の字数（中身は返さない）
    stats: dict           # Ollama の集計（done_reason、prompt_eval_count、eval_count など）


def _retry(what: str, func, retry_on: tuple):
    """func を呼ぶ。retry_on の例外が出たら、少し待ってやり直す。最後の回の例外は、そのまま上げる。"""
    for attempt in range(1, ATTEMPTS + 1):
        try:
            return func()
        except retry_on as e:
            if attempt == ATTEMPTS:
                raise
            log.warning("%sに失敗した（%d 回目。%.0f 秒待ってやり直す）: %s", what, attempt, RETRY_WAIT, e)
            time.sleep(RETRY_WAIT)


def _positive_int(config: dict, section: str, key: str) -> int:
    value = require(config, section, key, int)
    if value < 1:
        raise ConfigError(f"config.yaml の {section}.{key} は1以上にする")
    return value


class Pipeline:
    def __init__(self, config: dict, base_dir: Path):
        """config は config.yaml の中身、base_dir は config.yaml のあるディレクトリ（prompts/ の起点）。"""
        self._config = config
        self.model_id = require(config, "api", "model_id", str).strip()
        self._llm_model = require(config, "llm", "model", str).strip()
        self._context_length = _positive_int(config, "llm", "context_length")
        self._embedding_model = require(config, "embedding", "model", str).strip()
        self._ollama_url = require(config, "ollama", "base_url", str).strip()
        self._top_k = _positive_int(config, "retrieval", "top_k")
        alpha = (config.get("retrieval") or {}).get("hybrid_alpha")
        if isinstance(alpha, bool) or not isinstance(alpha, (int, float)) or not 0 <= alpha <= 1:
            raise ConfigError("config.yaml の retrieval.hybrid_alpha は 0 から 1 の数にする（1 がベクトルだけ、0 がキーワードだけ）")
        self._alpha = float(alpha)
        self._prompts = prompt_files.load_prompts(config, base_dir)
        # 台帳（projects）の誤りは、最初の質問を待たずに、起動時に見つける
        resolve_search_targets(config, None)

    def _embed(self, question: str) -> list[float]:
        embedder = embed.Embedder(self._ollama_url, self._embedding_model)
        try:
            return embedder.embed([question])[0]
        finally:
            embedder.close()

    def retrieve(self, question: str, user: str | None) -> Retrieved:
        """質問に関係するチャンクを拾い、LLM に渡すメッセージを組み立てる。"""
        try:
            # 検索先は「ユーザー → 所属プロジェクト → 接続先」の順に、ragstack/targets.py の1箇所で引く
            targets = resolve_search_targets(self._config, user)
        except ConfigError as e:
            raise PipelineError(f"設定に誤りがあります: {e}", status=500, kind="server_error") from None

        started = time.monotonic()
        try:
            vector = _retry("質問の埋め込み", lambda: self._embed(question), (embed.EmbedError,))
        except embed.EmbedError as e:
            raise PipelineError(f"質問を埋め込めませんでした: {e}", status=503, kind="service_unavailable") from None
        embedded = time.monotonic()
        try:
            hits = _retry(
                "検索",
                lambda: search.search(targets, question, vector, top_k=self._top_k, alpha=self._alpha),
                (store.StoreError, search.SearchError))
        except (store.StoreError, search.SearchError) as e:
            raise PipelineError(f"資料を検索できませんでした: {e}", status=503, kind="service_unavailable") from None
        searched = time.monotonic()

        return Retrieved(
            hits=hits,
            messages=prompt_files.build_messages(self._prompts, hits, question),
            embed_seconds=embedded - started,
            search_seconds=searched - embedded,
        )

    def open_answer(self, retrieved: Retrieved) -> llm.ChatStream:
        """LLM を呼び、応答の読み始めまで進める。戻り値は、使い終わったら close() する。"""
        try:
            return _retry(
                "LLM の呼び出し",
                lambda: llm.open_chat(self._ollama_url, self._llm_model, self._context_length, retrieved.messages),
                (llm.LLMUnavailable,))
        except llm.LLMUnavailable as e:
            raise PipelineError(f"LLM を呼び出せませんでした: {e}", status=503, kind="service_unavailable") from None
        except llm.LLMError as e:
            raise PipelineError(f"LLM がエラーを返しました: {e}", status=502, kind="server_error") from None

    def answer(self, retrieved: Retrieved) -> Answer:
        """LLM の応答を最後まで読み、本文に出典を付けて返す（stream なしの応答に使う）。"""
        stream = self.open_answer(retrieved)
        parts, thinking_chars = [], 0
        try:
            for kind, text in stream:
                if kind == "content":
                    parts.append(text)
                else:
                    thinking_chars += len(text)
        except llm.LLMError as e:
            raise PipelineError(f"LLM の応答を最後まで受け取れませんでした: {e}", status=502, kind="server_error") from None
        finally:
            stream.close()
        body = "".join(parts).strip()
        if not body:
            raise PipelineError(empty_answer_message(stream.stats), status=502, kind="server_error")
        tail, sources = citations.sources_tail(body, retrieved.hits)
        return Answer(content=body + tail, sources=sources, answer_chars=len(body),
                      thinking_chars=thinking_chars, stats=stream.stats)


def empty_answer_message(stats: dict) -> str:
    """LLM が本文を1字も返さなかったときに、利用者に見せる文。"""
    if stats.get("done_reason") == "length":
        return ("LLM が回答の本文を書く前に、出力の上限に達しました"
                "（config.yaml の llm.context_length を見直してください）")
    return "LLM が回答の本文を返しませんでした。もう一度質問してください"

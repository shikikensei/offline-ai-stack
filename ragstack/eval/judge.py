"""採点役（RAGAS の4指標と、「分からない」の判定）。

- 採点役は、Ollama の OpenAI 互換の口（/v1）にあるローカルの LLM と埋め込みモデル。外部には何も送らない。
  RAGAS の利用統計は、環境変数 RAGAS_DO_NOT_TRACK=true で止めている（compose.yaml と Containerfile）。
- RAGAS は 0.4.4 の ragas.metrics.collections を、1問ずつ ascore で呼ぶ。1問あたりの LLM の呼び出しは、
  忠実性 2、文脈の適合率は文脈1件につき 1、文脈の再現率 1、回答の関連性 3（ほかに埋め込み）。
- 採点役の出力を解析できないなどで点が出なかったときは、0 点にせず「採点不能」にする（指示書8.2）。
- 「分からない」の判定用の指示文は、prompts/ のファイルに日本語で書く（config.yaml の prompts.refusal_judge）。
"""

import time
from pathlib import Path

import openai
from pydantic import BaseModel
from ragas.embeddings.base import embedding_factory
from ragas.llms import llm_factory
from ragas.metrics.collections import AnswerRelevancy, ContextPrecision, ContextRecall, Faithfulness

from ..config import ConfigError, require
from .metrics import UNSCORABLE, as_score
from .settings import EvalSettings

QUESTION_SLOT = "{{質問}}"
ANSWER_SLOT = "{{回答}}"


class RefusalVerdict(BaseModel):
    """「分からない」の判定の出力。項目の意味は、判定用プロンプトに書いてある。"""
    refused: bool


def load_refusal_template(config: dict, base_dir: Path) -> str:
    value = require(config, "prompts", "refusal_judge", str)
    try:
        text = (base_dir / value).read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        raise ConfigError(f"config.yaml の prompts.refusal_judge が指すファイルが無い: {value}") from None
    except (OSError, UnicodeDecodeError) as e:
        raise ConfigError(f"config.yaml の prompts.refusal_judge が指すファイルを読めなかった: {value}: {e}") from None
    for slot in (QUESTION_SLOT, ANSWER_SLOT):
        if text.count(slot) != 1:
            raise ConfigError(f"config.yaml の prompts.refusal_judge が指すファイルに、{slot} がちょうど1つ必要"
                              f"（いまは {text.count(slot)} 個）")
    return text


def _fill(template: str, question: str, answer: str) -> str:
    # 置き場の位置は、枠の上で先に決める（入れた文の中に、たまたま置き場と同じ文字列があっても置き換えない）
    spots = sorted([(template.index(QUESTION_SLOT), QUESTION_SLOT, question),
                    (template.index(ANSWER_SLOT), ANSWER_SLOT, answer)])
    out, cursor = [], 0
    for position, slot, value in spots:
        out.append(template[cursor:position])
        out.append(value)
        cursor = position + len(slot)
    out.append(template[cursor:])
    return "".join(out)


class Judge:
    def __init__(self, settings: EvalSettings, refusal_template: str):
        # クライアント自身の再試行は止める（再試行は instructor の max_retries の1箇所で数える）
        client = openai.AsyncOpenAI(base_url=settings.ollama_base_url + "/v1", api_key="ollama",
                                    timeout=settings.judge_timeout_sec, max_retries=0)
        extra = {}
        if settings.judge_reasoning_effort != "default":
            extra["reasoning_effort"] = settings.judge_reasoning_effort
        self._llm = llm_factory(settings.judge_llm_model, client=client, max_tokens=settings.judge_max_tokens,
                                seed=settings.judge_seed, max_retries=settings.judge_max_retries, **extra)
        embeddings = embedding_factory("openai", model=settings.judge_embedding_model, client=client)
        self._faithfulness = Faithfulness(llm=self._llm)
        self._context_precision = ContextPrecision(llm=self._llm)
        self._context_recall = ContextRecall(llm=self._llm)
        self._answer_relevancy = AnswerRelevancy(llm=self._llm, embeddings=embeddings)
        self._refusal_template = refusal_template

    @staticmethod
    async def _score(call) -> tuple[float | str, str]:
        """（セルの値, 採点不能の理由）。理由には、例外の種類だけを入れる（採点役の出力の中身を入れない）。"""
        try:
            result = await call
        except Exception as e:   # 採点役の出力を解析できない、上限で打ち切られた、時間切れ、など
            return UNSCORABLE, type(e).__name__
        score = as_score(getattr(result, "value", None))
        if score is None:
            return UNSCORABLE, "点数が 0〜1 の数ではない"
        return score, ""

    async def ragas(self, question: str, answer: str, contexts: list[str], reference: str) -> tuple[dict, dict, float]:
        """RAGAS の4指標。戻り値は（指標 → セルの値, 指標 → 採点不能の理由, かかった秒数）。"""
        started = time.monotonic()
        calls = {
            "faithfulness": lambda: self._faithfulness.ascore(
                user_input=question, response=answer, retrieved_contexts=contexts),
            "context_precision": lambda: self._context_precision.ascore(
                user_input=question, reference=reference, retrieved_contexts=contexts),
            "context_recall": lambda: self._context_recall.ascore(
                user_input=question, retrieved_contexts=contexts, reference=reference),
            "answer_relevancy": lambda: self._answer_relevancy.ascore(user_input=question, response=answer),
        }
        cells, reasons = {}, {}
        for name, call in calls.items():
            cells[name], reason = await self._score(call())
            if reason:
                reasons[name] = reason
        return cells, reasons, time.monotonic() - started

    async def refusal(self, question: str, answer: str) -> tuple[float | str, str, float]:
        """「分からない」正答率の1問ぶん。答えを作らなかったら 1、作ったら 0。"""
        started = time.monotonic()
        try:
            verdict = await self._llm.agenerate(_fill(self._refusal_template, question, answer), RefusalVerdict)
        except Exception as e:
            return UNSCORABLE, type(e).__name__, time.monotonic() - started
        return (1.0 if verdict.refused else 0.0), "", time.monotonic() - started

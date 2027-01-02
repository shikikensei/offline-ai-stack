"""採点役（RAGAS の4指標と、「分からない」の判定）。

- 採点役は、Ollama の OpenAI 互換の口（/v1）にあるローカルの LLM と埋め込みモデル。外部には何も送らない。
  RAGAS の利用統計は、環境変数 RAGAS_DO_NOT_TRACK=true で止めている（compose.yaml と Containerfile）。
- RAGAS は 0.4.4 の ragas.metrics.collections を、1問ずつ ascore で呼ぶ。1問あたりの LLM の呼び出しは、
  忠実性 2、文脈の適合率は文脈1件につき 1、文脈の再現率 1、回答の関連性 3（ほかに埋め込み）。
- 忠実性の2つのプロンプト（回答を主張に分ける、主張を資料と照らす）は、RAGAS のプロンプトのクラスを継承し、
  指示と例を prompts/ の日本語のものに差し替える（ver1.0 の指示書8.2。RAGAS の文書「Modifying prompts in metrics」
  の方法）。主張を日本語のまま出させて、訳し違いによる誤判定を避ける。ほかの3指標のプロンプトは、RAGAS の既定のまま。
- 採点役の出力を解析できないなどで点が出なかったときは、0 点にせず「採点不能」にする（指示書8.2）。
- 指示文は、どれも prompts/ のファイルに置く（読むのは ragstack/eval/prompts.py）。
"""

import time
from pathlib import Path

import openai
from pydantic import BaseModel, ValidationError
from ragas.embeddings.base import embedding_factory
from ragas.llms import llm_factory
from ragas.metrics.collections import AnswerRelevancy, ContextPrecision, ContextRecall, Faithfulness
from ragas.metrics.collections.faithfulness.util import NLIStatementPrompt, StatementGeneratorPrompt

from ..config import ConfigError
from .metrics import UNSCORABLE, as_score
from .prompts import fill_refusal, load_faithfulness_spec, load_refusal_template
from .settings import EvalSettings


class RefusalVerdict(BaseModel):
    """「分からない」の判定の出力。項目の意味は、判定用プロンプトに書いてある。"""
    refused: bool


class JapaneseStatementGeneratorPrompt(StatementGeneratorPrompt):
    """回答を主張に分けるプロンプト。指示と例は、prompts/ のファイルのもの（build_faithfulness が入れる）。"""
    language = "japanese"


class JapaneseNLIStatementPrompt(NLIStatementPrompt):
    """主張を資料と照らすプロンプト。指示と例は、prompts/ のファイルのもの（build_faithfulness が入れる）。"""
    language = "japanese"


def _fill_prompt(prompt, spec: dict, key: str):
    """RAGAS のプロンプトに、ファイルから読んだ指示と例を入れる。例の項目が RAGAS の型に合わなければ ConfigError。"""
    try:
        examples = [(prompt.input_model(**example["input"]), prompt.output_model(**example["output"]))
                    for example in spec["examples"]]
    except (ValidationError, TypeError) as e:
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルの例が、RAGAS の入力・出力の形に合わない: {e}") from None
    prompt.instruction = spec["instruction"]
    prompt.examples = examples
    return prompt


def build_faithfulness(llm, statements_spec: dict, nli_spec: dict) -> Faithfulness:
    """忠実性の指標を作り、2つのプロンプトを日本語のものに差し替える。"""
    metric = Faithfulness(llm=llm)
    metric.statement_generator_prompt = _fill_prompt(
        JapaneseStatementGeneratorPrompt(), statements_spec, "faithfulness_statements")
    metric.nli_statement_prompt = _fill_prompt(JapaneseNLIStatementPrompt(), nli_spec, "faithfulness_nli")
    return metric


async def faithfulness_details(metric: Faithfulness, question: str, answer: str,
                               contexts: list[str]) -> tuple[float, list[tuple[str, bool]]]:
    """忠実性の点と、主張ごとの判定（主張, 資料から言えるか）を返す。採点の確認（judge_check.py）だけが使う。

    RAGAS の ascore は点しか返さないので、ascore の中身と同じ3つの手順を、ここで順に呼んでいる。
    頼っているのは、RAGAS 0.4.4 の Faithfulness の内側の関数（名前が _ で始まるもの）。RAGAS の版を上げて
    この関数が動かなくなったら、tests/eval/test_judge.py が落ちる。内側に頼るのは、この関数だけにする。
    """
    statements = await metric._create_statements(question, answer)
    if not statements:
        return float("nan"), []
    verdicts = await metric._create_verdicts(statements, "\n".join(contexts))
    score = metric._compute_score(verdicts)
    return float(score), [(item.statement, bool(item.verdict)) for item in verdicts.statements]


async def judge_refusal(llm, template: str, question: str, answer: str) -> bool:
    """「分からない」で止めた回答なら True。"""
    verdict = await llm.agenerate(fill_refusal(template, question, answer), RefusalVerdict)
    return verdict.refused


class Judge:
    def __init__(self, settings: EvalSettings, config: dict, base_dir: Path):
        # プロンプトは、採点役の組み立ての最初に読む（誤りを、問を流し始める前に見つける）
        refusal_template = load_refusal_template(config, base_dir)
        statements_spec = load_faithfulness_spec(config, base_dir, "faithfulness_statements")
        nli_spec = load_faithfulness_spec(config, base_dir, "faithfulness_nli")
        # クライアント自身の再試行は止める（再試行は instructor の max_retries の1箇所で数える）
        client = openai.AsyncOpenAI(base_url=settings.ollama_base_url + "/v1", api_key="ollama",
                                    timeout=settings.judge_timeout_sec, max_retries=0)
        extra = {}
        if settings.judge_reasoning_effort != "default":
            extra["reasoning_effort"] = settings.judge_reasoning_effort
        self._llm = llm_factory(settings.judge_llm_model, client=client, max_tokens=settings.judge_max_tokens,
                                seed=settings.judge_seed, max_retries=settings.judge_max_retries, **extra)
        embeddings = embedding_factory("openai", model=settings.judge_embedding_model, client=client)
        self._faithfulness = build_faithfulness(self._llm, statements_spec, nli_spec)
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
            refused = await judge_refusal(self._llm, self._refusal_template, question, answer)
        except Exception as e:
            return UNSCORABLE, type(e).__name__, time.monotonic() - started
        return (1.0 if refused else 0.0), "", time.monotonic() - started

    async def faithfulness_with_statements(self, question: str, answer: str,
                                           contexts: list[str]) -> tuple[float | str, list[tuple[str, bool]], str]:
        """採点の確認用。（点または「採点不能」, 主張ごとの判定, 採点不能の理由）。"""
        try:
            score, statements = await faithfulness_details(self._faithfulness, question, answer, contexts)
        except Exception as e:
            return UNSCORABLE, [], type(e).__name__
        cell = as_score(score)
        if cell is None:
            return UNSCORABLE, statements, "点数が 0〜1 の数ではない"
        return cell, statements, ""

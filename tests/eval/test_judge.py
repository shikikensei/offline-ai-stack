"""採点役（ragstack/eval/judge.py）のテスト。採点役の LLM は偽物で、Ollama は使わない。

偽物の LLM は、渡されたプロンプトを覚え、出力の型（response_model）ごとに決めておいた答えを返す。
RAGAS の Faithfulness を本物のまま動かすので、RAGAS の版を上げて内側の作りが変わったときに、ここが落ちる。
"""

import asyncio
import math
import unittest
from pathlib import Path

from ragas.llms.base import InstructorBaseRagasLLM
from ragas.metrics.collections.faithfulness.util import NLIStatementOutput, StatementGeneratorOutput

from ragstack.config import ConfigError, load_config
from ragstack.eval import judge
from ragstack.eval.prompts import load_faithfulness_spec

REPO = Path(__file__).resolve().parents[2]


class FakeLLM(InstructorBaseRagasLLM):
    def __init__(self, answers: dict):
        self.answers = answers      # 出力の型 → 返す値（例外を入れると、その例外を投げる）
        self.prompts = []           # 呼ばれた順の（出力の型, プロンプトの文）

    def generate(self, prompt, response_model):
        raise AssertionError("同期の generate は使わないはず")

    async def agenerate(self, prompt, response_model):
        self.prompts.append((response_model, prompt))
        answer = self.answers[response_model]
        if isinstance(answer, Exception):
            raise answer
        return answer


def _specs():
    config = load_config(REPO / "config.yaml")
    return (load_faithfulness_spec(config, REPO, "faithfulness_statements"),
            load_faithfulness_spec(config, REPO, "faithfulness_nli"))


def _verdicts(pairs):
    return NLIStatementOutput(statements=[{"statement": text, "reason": "理由", "verdict": verdict}
                                          for text, verdict in pairs])


class FaithfulnessPrompts(unittest.TestCase):
    def setUp(self):
        self.statements_spec, self.nli_spec = _specs()

    def test_metric_uses_the_japanese_prompts_from_files(self):
        llm = FakeLLM({StatementGeneratorOutput: StatementGeneratorOutput(statements=["主張A", "主張B"]),
                       NLIStatementOutput: _verdicts([("主張A", 1), ("主張B", 0)])})
        metric = judge.build_faithfulness(llm, self.statements_spec, self.nli_spec)
        result = asyncio.run(metric.ascore(user_input="質問", response="回答", retrieved_contexts=["資料1", "資料2"]))
        self.assertAlmostEqual(result.value, 0.5)
        self.assertEqual([model for model, _ in llm.prompts], [StatementGeneratorOutput, NLIStatementOutput])
        statement_prompt, nli_prompt = llm.prompts[0][1], llm.prompts[1][1]
        # 指示は、ファイルのものが入っている（RAGAS の既定の英語の指示ではない）
        self.assertIn(self.statements_spec["instruction"], statement_prompt)
        self.assertIn(self.nli_spec["instruction"], nli_prompt)
        # 例も、ファイルのものが入っている
        self.assertIn(self.statements_spec["examples"][0]["output"]["statements"][0], statement_prompt)
        self.assertIn(self.nli_spec["examples"][0]["output"]["statements"][0]["reason"], nli_prompt)
        # 入力が渡っている
        self.assertIn("回答", statement_prompt)
        self.assertIn("資料1", nli_prompt)
        self.assertIn("主張B", nli_prompt)

    def test_example_with_wrong_field_is_config_error(self):
        broken = {"instruction": "指示", "examples": [{"input": {"question": "q"}, "output": {"statements": ["s"]}}]}
        with self.assertRaises(ConfigError):   # input に answer が無い
            judge.build_faithfulness(FakeLLM({}), broken, self.nli_spec)

    def test_details_return_each_statement_with_verdict(self):
        llm = FakeLLM({StatementGeneratorOutput: StatementGeneratorOutput(statements=["主張A", "主張B", "主張C"]),
                       NLIStatementOutput: _verdicts([("主張A", 1), ("主張B", 0), ("主張C", 1)])})
        metric = judge.build_faithfulness(llm, self.statements_spec, self.nli_spec)
        score, statements = asyncio.run(judge.faithfulness_details(metric, "質問", "回答", ["資料"]))
        self.assertAlmostEqual(score, 2 / 3)
        self.assertEqual(statements, [("主張A", True), ("主張B", False), ("主張C", True)])

    def test_details_and_ascore_agree(self):
        answers = {StatementGeneratorOutput: StatementGeneratorOutput(statements=["主張A", "主張B"]),
                   NLIStatementOutput: _verdicts([("主張A", 1), ("主張B", 1)])}
        by_ascore = asyncio.run(judge.build_faithfulness(FakeLLM(answers), self.statements_spec, self.nli_spec).ascore(
            user_input="質問", response="回答", retrieved_contexts=["資料"]))
        by_details, _ = asyncio.run(judge.faithfulness_details(
            judge.build_faithfulness(FakeLLM(answers), self.statements_spec, self.nli_spec), "質問", "回答", ["資料"]))
        self.assertAlmostEqual(by_ascore.value, by_details)

    def test_details_without_statements_is_nan(self):
        llm = FakeLLM({StatementGeneratorOutput: StatementGeneratorOutput(statements=[])})
        metric = judge.build_faithfulness(llm, self.statements_spec, self.nli_spec)
        score, statements = asyncio.run(judge.faithfulness_details(metric, "質問", "回答", ["資料"]))
        self.assertTrue(math.isnan(score))
        self.assertEqual(statements, [])


class RefusalJudgement(unittest.TestCase):
    TEMPLATE = "判定してください。\n【質問】\n{{質問}}\n【回答】\n{{回答}}"

    def test_refused_true_and_false(self):
        for refused in (True, False):
            llm = FakeLLM({judge.RefusalVerdict: judge.RefusalVerdict(refused=refused)})
            self.assertIs(asyncio.run(judge.judge_refusal(llm, self.TEMPLATE, "いつですか", "分かりません")), refused)
            self.assertIn("【質問】\nいつですか\n【回答】\n分かりません", llm.prompts[0][1])

    def test_failure_propagates(self):
        llm = FakeLLM({judge.RefusalVerdict: ValueError("解析できない")})
        with self.assertRaises(ValueError):
            asyncio.run(judge.judge_refusal(llm, self.TEMPLATE, "質問", "回答"))


if __name__ == "__main__":
    unittest.main()

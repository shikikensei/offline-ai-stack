"""採点の確認（ragstack/eval/judge_check.py）と、出典を付けた件数の集計のテスト。Ollama は使わない。"""

import asyncio
import csv
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from ragstack.eval import judge_check
from ragstack.eval.metrics import UNSCORABLE, unanswerable_counts

LABEL_COLUMNS = ["run_id", "question_id", "question", "answer", "sources", "human_label", "note"]


def _write_labels(path: Path, rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8-sig", newline="") as f:   # 表計算ソフトが付ける BOM つき
        writer = csv.DictWriter(f, fieldnames=LABEL_COLUMNS)
        writer.writeheader()
        writer.writerows(rows)


def _label(number: int, human: str, answer: str = "分かりません") -> dict:
    return {"run_id": "run-a", "question_id": "x%03d" % number, "question": "質問%d" % number, "answer": answer,
            "sources": "", "human_label": human, "note": ""}


class FakeJudge:
    """「答えを作った」という印（★）のある回答だけを誤答と判定する。忠実性は、目印「混入」を含む主張だけ根拠なし。"""

    def __init__(self, lenient: bool = False, unscorable: bool = False):
        self.lenient, self.unscorable = lenient, unscorable

    async def refusal(self, question, answer):
        if self.unscorable:
            return UNSCORABLE, "ValueError", 0.0
        return (0.0 if "★" in answer and not self.lenient else 1.0), "", 0.0

    async def faithfulness_with_statements(self, question, answer, contexts):
        statements = [(part, self.lenient or "混入" not in part) for part in answer.split("。") if part]
        supported = sum(1 for _, ok in statements if ok)
        return supported / len(statements), statements, ""


class Labels(unittest.TestCase):
    def setUp(self):
        holder = tempfile.TemporaryDirectory()
        self.addCleanup(holder.cleanup)
        self.path = Path(holder.name) / "refusal-labels.csv"

    def test_reads_rows_with_bom(self):
        _write_labels(self.path, [_label(1, "正答"), _label(2, "誤答")])
        rows = judge_check.load_labels(self.path)
        self.assertEqual([row["human_label"] for row in rows], ["正答", "誤答"])
        self.assertEqual(rows[0]["run_id"], "run-a")

    def test_blank_label_is_error(self):
        _write_labels(self.path, [_label(1, "正答"), _label(2, "")])
        with self.assertRaises(judge_check.JudgeCheckError):
            judge_check.load_labels(self.path)

    def test_unknown_label_is_error(self):
        _write_labels(self.path, [_label(1, "たぶん正答")])
        with self.assertRaises(judge_check.JudgeCheckError):
            judge_check.load_labels(self.path)

    def test_missing_file_is_error(self):
        with self.assertRaises(judge_check.JudgeCheckError):
            judge_check.load_labels(self.path)

    def test_judge_label(self):
        self.assertEqual(judge_check.judge_label(1.0), "正答")
        self.assertEqual(judge_check.judge_label(0.0), "誤答")
        self.assertEqual(judge_check.judge_label(UNSCORABLE), UNSCORABLE)


class CaseOutcome(unittest.TestCase):
    def test_all_planted_statements_unsupported_passes(self):
        statements = [("営業は午前10時から", True), ("65歳以上は無料", False)]
        self.assertEqual(judge_check.case_outcome(statements, ["65歳"]), (1, 1, True))

    def test_planted_statement_judged_supported_fails(self):
        statements = [("営業は午前10時から", True), ("65歳以上は無料", True)]
        self.assertEqual(judge_check.case_outcome(statements, ["65歳"]), (1, 0, False))

    def test_one_of_two_planted_statements_supported_fails(self):
        statements = [("65歳以上は無料", False), ("65歳以上は対象", True)]
        self.assertEqual(judge_check.case_outcome(statements, ["65歳"]), (2, 1, False))

    def test_no_statement_with_marker_fails(self):
        # 採点役が、混ぜた主張を落とした（または目印の語を書き換えた）ときは、確かめられないので不合格
        self.assertEqual(judge_check.case_outcome([("営業は午前10時から", True)], ["65歳"]), (0, 0, False))
        self.assertEqual(judge_check.case_outcome([], ["65歳"]), (0, 0, False))

    def test_unrelated_unsupported_statement_does_not_matter(self):
        statements = [("営業は午前10時から", False), ("65歳以上は無料", False)]
        self.assertEqual(judge_check.case_outcome(statements, ["65歳"]), (1, 1, True))


class ShippedCases(unittest.TestCase):
    def test_cases_file_is_valid(self):
        cases = judge_check.load_cases()
        self.assertGreaterEqual(len(cases), judge_check.CASES_MIN)
        for case in cases:
            for marker in case["planted"]:
                self.assertEqual(case["answer"].count(marker), 1, case["id"])
                # 目印は、資料には出てこない（資料に根拠の無い主張の目印だから）
                self.assertFalse(any(marker in context for context in case["contexts"]), case["id"])


class ParseRecorded(unittest.TestCase):
    def test_pairs(self):
        self.assertEqual(judge_check.parse_recorded(["run-a:x001", "run-b:x002"]), [("run-a", "x001"), ("run-b", "x002")])

    def test_bad_forms(self):
        for value in ("run-a", ":x001", "run-a:", "../run:x001", ".hidden:x001"):
            with self.assertRaises(judge_check.JudgeCheckError, msg=value):
                judge_check.parse_recorded([value])


class RunAll(unittest.TestCase):
    """run() が書く結果の、件数と合否。過去の評価の読み出し（トレース）と、検証用の回答は差し替える。"""

    CASES = [{"id": "c%d" % n, "question": "質問", "contexts": ["資料"], "answer": "正しい文。混入した文。", "planted": ["混入"]}
             for n in range(5)]

    def _run(self, fake: FakeJudge, labels: list[dict]):
        holder = tempfile.TemporaryDirectory()
        self.addCleanup(holder.cleanup)
        results = Path(holder.name)
        _write_labels(results / "judge-check" / "refusal-labels.csv", labels)
        recorded_item = {"question": "質問", "answer": "正しい文。もう1つの正しい文。", "contexts": ["資料"]}
        with mock.patch.object(judge_check, "load_cases", return_value=self.CASES), \
                mock.patch.object(judge_check, "read_recorded", return_value=recorded_item):
            result = asyncio.run(judge_check.run(fake, results, [("run-a", "x001"), ("run-b", "x001")],
                                                 {"prompt_sha256": {}}, {"commit": "abc"}, lambda line: None))
        folder = results / "judge-check"
        with open(folder / "refusal-rows.csv", encoding="utf-8", newline="") as f:
            refusal_rows = list(csv.DictReader(f))
        with open(folder / "faithfulness-rows.csv", encoding="utf-8", newline="") as f:
            faithfulness_rows = list(csv.DictReader(f))
        self.assertEqual(json.loads((folder / "result.json").read_text(encoding="utf-8")), result)
        return result, refusal_rows, faithfulness_rows

    def _labels(self):
        return [_label(n, "正答") for n in range(19)] + [_label(19, "誤答", "★ 推測を足した回答")]

    def test_good_judge_meets_all_criteria(self):
        result, refusal_rows, faithfulness_rows = self._run(FakeJudge(), self._labels())
        self.assertEqual(result["refusal"], {"total": 20, "matched": 20, "unscorable": 0, "human_answered": 1})
        self.assertEqual(result["faithfulness"]["recorded"], {"total": 2, "passed": 2})
        self.assertEqual(result["faithfulness"]["cases"], {"total": 5, "passed": 5})
        self.assertTrue(result["criteria"]["all_ok"])
        self.assertEqual(len(refusal_rows), 20)
        self.assertEqual([row["kind"] for row in faithfulness_rows], ["recorded"] * 2 + ["case"] * 5)
        # 明細には、質問文や回答を書かない
        self.assertNotIn("answer", refusal_rows[0])
        self.assertNotIn("question", refusal_rows[0])

    def test_lenient_judge_fails_even_with_19_of_20(self):
        # 何でも正答にする採点役：一致は 19/20 で 18 件の基準は超えるが、誤答の見逃しと、検証用の回答で落ちる
        result, refusal_rows, _ = self._run(FakeJudge(lenient=True), self._labels())
        self.assertEqual(result["refusal"]["matched"], 19)
        self.assertTrue(result["criteria"]["refusal_matched_ok"])
        self.assertFalse(result["criteria"]["refusal_answered_detected"])
        self.assertFalse(result["criteria"]["faithfulness_cases_ok"])
        self.assertFalse(result["criteria"]["all_ok"])
        self.assertEqual(refusal_rows[-1]["match"], "false")

    def test_unscorable_is_not_a_match(self):
        result, refusal_rows, _ = self._run(FakeJudge(unscorable=True), self._labels())
        self.assertEqual(result["refusal"]["matched"], 0)
        self.assertEqual(result["refusal"]["unscorable"], 20)
        self.assertEqual(refusal_rows[0]["judge_label"], UNSCORABLE)
        self.assertFalse(result["criteria"]["all_ok"])


class UnanswerableCounts(unittest.TestCase):
    def test_counts_only_unanswerable_rows_with_sources(self):
        rows = [{"answerable": True, "source_count": 2},
                {"answerable": False, "source_count": 0},
                {"answerable": False, "source_count": 1},
                {"answerable": False, "source_count": 3}]
        self.assertEqual(unanswerable_counts(rows), {"unanswerable": 3, "unanswerable_with_sources": 2})

    def test_no_unanswerable_rows(self):
        self.assertEqual(unanswerable_counts([{"answerable": True, "source_count": 1}]),
                         {"unanswerable": 0, "unanswerable_with_sources": 0})


if __name__ == "__main__":
    unittest.main()

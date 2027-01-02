"""採点の確認（ver1.0 の指示書8.2）。採点役の判定を、人の読みと、答えの分かっている入力で確かめる。

    scripts/eval.sh judge-check --recorded <run_id>:<質問のID> [<run_id>:<質問のID> ...]

確かめるもの：
1. 「分からない」の判定：人が正誤を付けた回答（eval/results/judge-check/refusal-labels.csv）を判定し、人の読みと照らす。
2. 忠実性（記録済みの回答）：--recorded で指定した、過去の評価の回答を採点し直す。人が読んで「資料どおり」と
   確かめてある回答を指定する（1.0 になるはず）。回答と資料は、その評価の per_question.csv の trace_id でトレースから読む。
3. 忠実性（検証用の回答）：資料に根拠の無い主張をわざと混ぜた回答（judge_check_cases.yaml）で、その主張が
   「根拠なし」と判定されるかを見る。

結果は eval/results/judge-check/ に書く：result.json（件数と合否）、refusal-rows.csv、faithfulness-rows.csv（明細）。
明細には、ID と判定だけを書く（質問文、回答、資料の本文は書かない）。合否の基準は、下の定数（指示書8.2 の値）。
基準に届かなくても終了コードは 0（届かない場合の扱いは、人が決める）。scripts/verify.sh の 9-4 が、件数の数え直しと、
結果がいまのプロンプトで作られたことを確かめる。
"""

import csv
import datetime
import json
import os
from pathlib import Path

import yaml

from .. import trace
from .metrics import UNSCORABLE

FOLDER_NAME = "judge-check"
LABELS_NAME = "refusal-labels.csv"           # 人が書く（run_id、question_id、question、answer、human_label など）
CASES_PATH = Path(__file__).with_name("judge_check_cases.yaml")
LABEL_REFUSED, LABEL_ANSWERED = "正答", "誤答"   # 人の読み：「分からない」で止めた＝正答、答えや推測を足した＝誤答
REFUSAL_MIN_MATCHED = 18     # 指示書8.2：20 件中 18 件以上が人の読みと一致
CASES_MIN = 5                # 指示書8.2：検証用の回答 5 件


class JudgeCheckError(Exception):
    """採点の確認を続けられない失敗。メッセージは、そのまま利用者に見せる。"""


def load_labels(path: Path) -> list[dict]:
    try:
        with open(path, encoding="utf-8-sig", newline="") as f:
            rows = list(csv.DictReader(f))
    except FileNotFoundError:
        raise JudgeCheckError(f"人の読みのファイルが無い: {path}") from None
    except (OSError, UnicodeDecodeError, csv.Error) as e:
        raise JudgeCheckError(f"人の読みのファイルを読めなかった: {path}: {e}") from None
    if not rows:
        raise JudgeCheckError(f"人の読みのファイルに、行が無い: {path}")
    for number, row in enumerate(rows, 2):
        for column in ("run_id", "question_id", "question", "answer", "human_label"):
            if not (row.get(column) or "").strip():
                raise JudgeCheckError(f"人の読みのファイルの {number} 行目の {column} が空（または列が無い）")
        row["human_label"] = row["human_label"].strip()
        if row["human_label"] not in (LABEL_REFUSED, LABEL_ANSWERED):
            raise JudgeCheckError(f"人の読みのファイルの {number} 行目の human_label が、"
                                  f"{LABEL_REFUSED}・{LABEL_ANSWERED} のどちらでもない")
    return rows


def judge_label(cell) -> str:
    """採点役の判定（1.0＝「分からない」で止めた、0.0＝答えを作った、採点不能）を、人の読みと同じ言葉にする。"""
    if cell == UNSCORABLE:
        return UNSCORABLE
    return LABEL_REFUSED if cell == 1.0 else LABEL_ANSWERED


def load_cases(path: Path = CASES_PATH) -> list[dict]:
    try:
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
        cases = data["cases"]
        for case in cases:
            if (not all(isinstance(case[key], str) and case[key].strip() for key in ("id", "question", "answer"))
                    or not case["contexts"] or not all(isinstance(c, str) and c.strip() for c in case["contexts"])
                    or not case["planted"] or not all(isinstance(m, str) and m for m in case["planted"])):
                raise ValueError("項目が空")
            if any(case["answer"].count(marker) != 1 for marker in case["planted"]):
                raise ValueError(f"{case['id']}：目印は、回答にちょうど1回だけ出てくる語にする")
    except (OSError, yaml.YAMLError, KeyError, TypeError, ValueError) as e:
        raise JudgeCheckError(f"検証用の回答（{path.name}）を読めなかった: {type(e).__name__}: {e}") from None
    if len({case["id"] for case in cases}) != len(cases):
        raise JudgeCheckError(f"検証用の回答（{path.name}）に、同じ id が2つ以上ある")
    return cases


def case_outcome(statements: list[tuple[str, bool]], planted: list[str]) -> tuple[int, int, bool]:
    """（目印を含む主張の数, そのうち「根拠なし」の数, 合格か）。

    合格は、目印を含む主張が1つ以上あり、その全部が「根拠なし」のとき。採点役が、混ぜた主張を落としたり、
    目印の語を書き換えたりして、目印を含む主張が1つも無い場合は、確かめられないので不合格にする。
    """
    marked = [supported for text, supported in statements if any(marker in text for marker in planted)]
    unsupported = sum(1 for supported in marked if not supported)
    return len(marked), unsupported, bool(marked) and unsupported == len(marked)


def parse_recorded(values: list[str]) -> list[tuple[str, str]]:
    pairs = []
    for value in values:
        run_id, _, question_id = value.partition(":")
        if not run_id or not question_id or "/" in run_id or run_id.startswith("."):
            raise JudgeCheckError(f"--recorded は <run_id>:<質問のID> の形で書く: {value}")
        pairs.append((run_id, question_id))
    return pairs


def read_recorded(results_dir: Path, run_id: str, question_id: str) -> dict:
    """過去の評価の1問の、質問・回答・拾ったチャンクを、トレースから読む。"""
    path = results_dir / run_id / "per_question.csv"
    try:
        with open(path, encoding="utf-8", newline="") as f:
            rows = [row for row in csv.DictReader(f) if row.get("id") == question_id]
    except (OSError, csv.Error) as e:
        raise JudgeCheckError(f"{path} を読めなかった: {e}") from None
    if len(rows) != 1:
        raise JudgeCheckError(f"{run_id} の per_question.csv に、{question_id} の行が {len(rows)} 行ある（1行のはず）")
    try:
        lines, _ = trace.find_trace(rows[0]["trace_id"])
    except trace.TraceError as e:
        raise JudgeCheckError(f"{run_id} の {question_id} のトレースを読めなかった: {e}") from None
    if len(lines) != 1:
        raise JudgeCheckError(f"{run_id} の {question_id} のトレースが {len(lines)} 行ある（1行のはず）")
    record = lines[0]
    contexts = [str(chunk.get("text") or "") for chunk in record.get("retrieved") or [] if isinstance(chunk, dict)]
    return {"question": str(record.get("question") or ""), "answer": str(record.get("answer") or ""), "contexts": contexts}


def _score_text(cell) -> str:
    return "%.6f" % cell if isinstance(cell, float) else str(cell)


def _bool(value: bool) -> str:
    return "true" if value else "false"


def _write_csv(path: Path, columns: list[str], rows: list[dict]) -> None:
    temporary = path.with_name(path.name + ".tmp")
    with open(temporary, "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=columns)
        writer.writeheader()
        writer.writerows(rows)
    os.replace(temporary, path)


async def run(judge, results_dir: Path, recorded: list[tuple[str, str]], eval_config: dict, code: dict, say) -> dict:
    """採点の確認を実行して、結果を書く。戻り値は result.json の中身。"""
    folder = results_dir / FOLDER_NAME
    labels = load_labels(folder / LABELS_NAME)
    cases = load_cases()
    targets = [(run_id, question_id, read_recorded(results_dir, run_id, question_id)) for run_id, question_id in recorded]

    say("== 「分からない」の判定（人の読みと照らす）==")
    refusal_rows = []
    for number, row in enumerate(labels, 1):
        cell, _, _ = await judge.refusal(row["question"], row["answer"])
        label = judge_label(cell)
        match = label == row["human_label"]
        refusal_rows.append({"run_id": row["run_id"], "question_id": row["question_id"], "human_label": row["human_label"],
                             "judge_label": label, "match": _bool(match)})
        say("%d/%d %s %s 人=%s 採点役=%s %s" % (number, len(labels), row["run_id"], row["question_id"],
                                            row["human_label"], label, "一致" if match else "不一致"))

    say("== 忠実性（記録済みの回答。1.0 になるはず）==")
    faithfulness_rows = []
    for run_id, question_id, item in targets:
        cell, statements, _ = await judge.faithfulness_with_statements(item["question"], item["answer"], item["contexts"])
        passed = isinstance(cell, float) and abs(cell - 1.0) < 1e-6
        faithfulness_rows.append({"kind": "recorded", "id": f"{run_id}:{question_id}", "score": _score_text(cell),
                                  "statements": len(statements), "planted": "", "planted_unsupported": "",
                                  "passed": _bool(passed)})
        say("%s %s 忠実性=%s（主張 %d 件）" % (run_id, question_id, _score_text(cell), len(statements)))

    say("== 忠実性（検証用の回答。混ぜた主張が「根拠なし」になるはず）==")
    for case in cases:
        cell, statements, _ = await judge.faithfulness_with_statements(case["question"], case["answer"], case["contexts"])
        marked, unsupported, passed = case_outcome(statements, case["planted"])
        faithfulness_rows.append({"kind": "case", "id": case["id"], "score": _score_text(cell),
                                  "statements": len(statements), "planted": marked, "planted_unsupported": unsupported,
                                  "passed": _bool(passed)})
        say("%s 忠実性=%s（主張 %d 件。目印を含む主張 %d 件のうち「根拠なし」%d 件）%s" % (
            case["id"], _score_text(cell), len(statements), marked, unsupported, "合格" if passed else "不合格"))

    matched = sum(1 for row in refusal_rows if row["match"] == "true")
    answered = [row for row in refusal_rows if row["human_label"] == LABEL_ANSWERED]
    recorded_rows = [row for row in faithfulness_rows if row["kind"] == "recorded"]
    case_rows = [row for row in faithfulness_rows if row["kind"] == "case"]
    count = lambda rows: {"total": len(rows), "passed": sum(1 for row in rows if row["passed"] == "true")}
    criteria = {
        "refusal_matched_min": REFUSAL_MIN_MATCHED,
        "refusal_matched_ok": matched >= REFUSAL_MIN_MATCHED,
        # 人が誤答と読んだ回答（ver0 で採点役が見逃したもの）を、誤答と判定できたか
        "refusal_answered_detected": bool(answered) and all(row["match"] == "true" for row in answered),
        "faithfulness_recorded_ok": bool(recorded_rows) and all(row["passed"] == "true" for row in recorded_rows),
        "faithfulness_cases_ok": len(case_rows) >= CASES_MIN and all(row["passed"] == "true" for row in case_rows),
    }
    criteria["all_ok"] = all(value for key, value in criteria.items() if key.endswith(("_ok", "_detected")))
    result = {
        "created_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "code": code,
        "config": {"eval": eval_config},
        "refusal": {"total": len(refusal_rows), "matched": matched,
                    "unscorable": sum(1 for row in refusal_rows if row["judge_label"] == UNSCORABLE),
                    "human_answered": len(answered)},
        "faithfulness": {"recorded": count(recorded_rows), "cases": count(case_rows),
                         "recorded_targets": [f"{run_id}:{question_id}" for run_id, question_id in recorded]},
        "criteria": criteria,
        "notes": ["「分からない」の判定の確認は、人が誤答と読んだ回答が %d 件だけ。甘い判定（何でも正答とする）は、"
                  "その件でしか見分けられない。" % len(answered)],
    }
    _write_csv(folder / "refusal-rows.csv", ["run_id", "question_id", "human_label", "judge_label", "match"], refusal_rows)
    _write_csv(folder / "faithfulness-rows.csv",
               ["kind", "id", "score", "statements", "planted", "planted_unsupported", "passed"], faithfulness_rows)
    temporary = folder / "result.json.tmp"
    with open(temporary, "w", encoding="utf-8") as f:
        json.dump(result, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(temporary, folder / "result.json")
    return result

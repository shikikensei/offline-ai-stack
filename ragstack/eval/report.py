"""結果の書き出し（指示書8.2）。

- eval/results/<run_id>/scores.json（集計）と per_question.csv（1問ごと）。
- 書いている間は .running-<run_id>/ に置き、2つとも書き終えてから <run_id>/ に名前を変える。
  途中で止めた実行は .running-… のまま残り、結果として扱われない（名前が . で始まるものは、検証も前後比較も見ない）。
- 質問文、正解、回答、拾ったチャンクは書かない（ID、種類、タグ、trace_id、点数だけ。中身は trace_id で引ける）。
"""

import csv
import json
from pathlib import Path

from .metrics import METRICS

CSV_COLUMNS = (["id", "type", "tags", "answerable", "trace_id", "result"] + METRICS
               + ["config", "answer_sec", "judge_sec", "unscorable_reason", "source_count"])
RUNNING_PREFIX = ".running-"


def running_dir(results_dir: Path, run_id: str) -> Path:
    return results_dir / (RUNNING_PREFIX + run_id)


def _cell(value) -> str:
    return "%.6f" % value if isinstance(value, float) else str(value)


def write_results(results_dir: Path, run_id: str, scores: dict, rows: list[dict]) -> Path:
    work = running_dir(results_dir, run_id)
    config_text = json.dumps(scores["config"], ensure_ascii=False, sort_keys=True)
    with open(work / "per_question.csv", "w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=CSV_COLUMNS)
        writer.writeheader()
        for row in rows:
            line = {key: row[key] for key in ("id", "type", "trace_id", "result")}
            line["tags"] = ";".join(row["tags"])
            line["answerable"] = "true" if row["answerable"] else "false"
            for metric in METRICS:
                line[metric] = _cell(row[metric])
            line["config"] = config_text
            line["answer_sec"] = "%.1f" % row["answer_sec"]
            line["judge_sec"] = "%.1f" % row["judge_sec"]
            line["unscorable_reason"] = "; ".join(f"{k}: {v}" for k, v in row["reasons"].items())
            line["source_count"] = row["source_count"]   # 回答に付いた出典の数（トレースの sources）
            writer.writerow(line)
    with open(work / "scores.json", "w", encoding="utf-8") as f:
        json.dump(scores, f, ensure_ascii=False, indent=2)
        f.write("\n")
    final = results_dir / run_id
    work.rename(final)
    return final

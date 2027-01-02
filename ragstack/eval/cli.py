"""評価のコマンド（指示書8章）。ふだんは scripts/eval.sh から呼ぶ（eval コンテナの中で動く）。

    python -m ragstack.eval run                     全問を流す
    python -m ragstack.eval run --limit 2           先頭の2問だけ（動作確認用）
    python -m ragstack.eval run --ids q001 q017     指定した問だけ（動作確認用）
    python -m ragstack.eval selfcheck               外へ出ない作りになっているかを、コンテナの中で確かめる
    python -m ragstack.eval judge-check --recorded <run_id>:<質問のID> ...
                                                    採点役の判定を、人の読みなどで確かめる（judge_check.py）

流れ（run）：
1. 全問を rag-api に送る（GUI と同じ口、stream あり）。応答の trace_id を控える。
2. trace_id でトレースを読み、検索結果と回答を取る。行がちょうど1行で、この実行が送ったもの（user が
   eval:<run_id>）であることを確かめる。集計に使うのは、この実行が [DONE] まで受け取った応答だけ。
3. 採点する（RAGAS の4指標、出典一致率、「分からない」正答率）。
4. eval/results/<run_id>/ に scores.json と per_question.csv を書く。

run_id は <日時>-full（全問）か <日時>-subset（絞った実行）。絞った実行の結果は、名前と scores.json の scope で
全問の結果と区別する。

画面には、問の ID、結果、秒数、点数だけを出す。質問文、回答、拾ったチャンクは出さない。
"""

import argparse
import asyncio
import datetime
import json
import os
import signal
import socket
import sys
import time
from pathlib import Path

from .. import trace
from ..config import DEFAULT_PATH, ConfigError, load_config, require
from .ask import USER_PREFIX, ask
from . import judge_check
from .metrics import (METRICS, NOT_APPLICABLE, RAGAS_METRICS, UNSCORABLE, grouped, source_match, summarize_rows,
                      unanswerable_counts)
from .questions import QuestionsError, load_questions, select
from .report import running_dir, write_results
from .settings import QUESTIONS_PATH, RESULTS_DIR, load_settings

SUCCESS = "成功"                       # トレースの result（指示書5.3）
UNKNOWN = "不明"
# scripts/eval.sh が、ホストで調べて渡す（コンテナの中には git の履歴が無い）
ENV_COMMIT = "EVAL_CODE_COMMIT"
ENV_DIRTY_FILES = "EVAL_CODE_DIRTY_FILES"


class EvalError(Exception):
    """評価を続けられない失敗。メッセージは、そのまま利用者に見せる。"""


def _interrupt(signum, frame):
    raise KeyboardInterrupt


def _say(text: str) -> None:
    print(text, flush=True)


def _code_version() -> dict:
    commit = os.environ.get(ENV_COMMIT, "").strip() or UNKNOWN
    dirty: list | str = UNKNOWN
    raw = os.environ.get(ENV_DIRTY_FILES, "").strip()
    if raw and raw != UNKNOWN:
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, list) and all(isinstance(p, str) for p in parsed):
                dirty = parsed
        except ValueError:
            pass
    return {"commit": commit, "dirty_files": dirty}


def _read_trace(asked, question_id: str, run_id: str) -> dict:
    """この実行が送った質問の、トレースの行を返す。"""
    if asked.trace_id is None:
        raise EvalError(f"{question_id}：応答に trace_id が無かった（{asked.error or '理由は不明'}）。"
                        "rag-api が動いているかを確かめる")
    try:
        lines, _ = trace.find_trace(asked.trace_id)
    except trace.TraceError as e:
        raise EvalError(f"{question_id}：トレースを読めなかった: {e}") from None
    if len(lines) != 1:
        raise EvalError(f"{question_id}：trace_id {asked.trace_id} の行が、トレースに {len(lines)} 行ある（1行のはず）")
    if lines[0].get("user") != USER_PREFIX + run_id:
        raise EvalError(f"{question_id}：trace_id {asked.trace_id} の行が、この実行が送ったものではない")
    return lines[0]


async def _judge_all(judge, answered: list) -> list[dict]:
    """問ごとに採点して、per_question.csv の行のもとを返す。"""
    rows = []
    for number, (question, asked, record, usable) in enumerate(answered, 1):
        row = {"id": question.id, "type": question.type, "tags": list(question.tags), "answerable": question.answerable,
               "trace_id": asked.trace_id, "result": str(record.get("result")), "answer_sec": asked.seconds,
               "judge_sec": 0.0, "reasons": {},
               # 回答に付いた出典の数（トレースの sources）。答えの無い質問に出典を付けた件数の集計に使う
               "source_count": len(record.get("sources") or [])}
        applicable = (RAGAS_METRICS + ["source_match"]) if question.answerable else ["refusal_accuracy"]
        for metric in METRICS:
            row[metric] = UNSCORABLE if metric in applicable else NOT_APPLICABLE
        if not usable:
            row["reasons"] = {"全指標": "回答が成功していない"}
        elif question.answerable:
            retrieved = [c for c in record.get("retrieved") or [] if isinstance(c, dict)]
            score = source_match(question.reference_sources, retrieved)
            if score is None:
                row["reasons"]["source_match"] = "正解の根拠のページが、評価セットに無い"
            else:
                row["source_match"] = score
            cells, reasons, seconds = await judge.ragas(
                question.question, str(record.get("answer") or ""), [str(c.get("text") or "") for c in retrieved],
                question.reference_answer)
            row.update(cells)
            row["reasons"].update(reasons)
            row["judge_sec"] = seconds
        else:
            cell, reason, seconds = await judge.refusal(question.question, str(record.get("answer") or ""))
            row["refusal_accuracy"] = cell
            if reason:
                row["reasons"]["refusal_accuracy"] = reason
            row["judge_sec"] = seconds
        rows.append(row)
        shown = " ".join("%s=%s" % (m, ("%.2f" % row[m]) if isinstance(row[m], float) else row[m])
                         for m in METRICS if row[m] != NOT_APPLICABLE)
        _say("%d/%d %s %.1f 秒 %s" % (number, len(answered), question.id, row["judge_sec"], shown))
    return rows


def _run(args) -> int:
    config = load_config()
    settings = load_settings(config)
    model_id = require(config, "api", "model_id", str)
    # 採点役は、問を流し始める前に組み立てる（設定やプロンプトの誤りを、最初に見つける）
    from .judge import Judge
    judge = Judge(settings, config, DEFAULT_PATH.parent)

    all_questions = load_questions(QUESTIONS_PATH)
    questions = select(all_questions, args.ids, args.limit)
    if not questions:
        raise EvalError("流す問が無い（--limit と --ids を確かめる）")
    scope = "subset" if (args.ids or args.limit is not None) else "full"
    started_at = datetime.datetime.now().astimezone()
    run_id = "%s-%s" % (started_at.strftime("%Y%m%d-%H%M%S"), scope)
    work = running_dir(RESULTS_DIR, run_id)
    try:
        work.mkdir(parents=True)
    except OSError as e:
        raise EvalError(f"結果の置き場を作れなかった: {work}: {e}") from None
    _say(f"run_id {run_id}（{len(questions)} 問。評価セットは {len(all_questions)} 問）")

    # ---- 1. 回答の生成 ----
    _say("== 回答の生成（rag-api）==")
    answered = []
    for number, question in enumerate(questions, 1):
        asked = ask(settings.rag_api_url, model_id, question.question, run_id, settings.request_timeout_sec)
        record = _read_trace(asked, question.id, run_id)
        # 集計に使うのは、[DONE] まで受け取り、トレースに「成功」と残った応答だけ
        usable = asked.completed and asked.error is None and record.get("result") == SUCCESS
        answered.append((question, asked, record, usable))
        _say("%d/%d %s 結果=%s %.1f 秒 trace_id=%s" % (number, len(questions), question.id,
                                                    record.get("result"), asked.seconds, asked.trace_id))
    answer_seconds = sum(a.seconds for _, a, _, _ in answered)

    # 回答の側の実行時設定は、トレースに残ったもの（その回答で実際に使った設定）を使う
    configs = [r.get("config") for _, _, r, usable in answered if usable]
    if not configs:
        raise EvalError("成功した回答が1つも無い。scripts/trace.sh list で、失敗の理由を確かめる")
    if any(c != configs[0] for c in configs):
        raise EvalError("実行の途中で、rag-api の実行時設定が変わった（トレースの config が、問によって違う）")
    run_config = {**configs[0], "eval": settings.recorded()}

    # ---- 2. 採点 ----
    # 採点だけを非同期で動かす（RAGAS の口が非同期のため）。回答の生成は、上のとおり同期で1問ずつ送る
    # （非同期の実行の中で同期の待ちをすると、止める信号が次の区切りまで効かない）。
    _say("== 採点（RAGAS の4指標、出典一致率、「分からない」の判定）==")
    rows = asyncio.run(_judge_all(judge, answered))
    judge_seconds = sum(r["judge_sec"] for r in rows)

    # ---- 3. 集計と書き出し ----
    types = sorted({q.type for q in questions})
    tags = sorted({t for q in questions for t in q.tags})
    scores = {
        "run_id": run_id,
        "scope": scope,
        "question_count": len(rows),
        "question_ids": [r["id"] for r in rows],
        "started_at": started_at.isoformat(timespec="seconds"),
        "finished_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "code": _code_version(),
        "config": run_config,
        "metrics": summarize_rows(rows),
        "counts": unanswerable_counts(rows),
        "by_type": grouped(rows, types, lambda row, name: row["type"] == name),
        "by_tag": grouped(rows, tags, lambda row, name: name in row["tags"]),
        "timing": {"answer_sec": round(answer_seconds, 1), "judge_sec": round(judge_seconds, 1)},
    }
    final = write_results(RESULTS_DIR, run_id, scores, rows)
    _say("== 結果 ==")
    for metric in METRICS:
        block = scores["metrics"][metric]
        _say("%-18s 平均 %s（採点した数 %d、採点不能 %d、対象外 %d）" % (
            metric, "－" if block["mean"] is None else "%.3f" % block["mean"],
            block["scored"], block["unscorable"], block["not_applicable"]))
    _say("答えの無い質問 %(unanswerable)d 問のうち、出典を付けた回答 %(unanswerable_with_sources)d 問" % scores["counts"])
    _say("回答の生成 %.0f 秒、採点 %.0f 秒" % (answer_seconds, judge_seconds))
    _say("結果: eval/results/%s/（scores.json、per_question.csv）" % final.name)
    return 0


def _judge_check(args) -> int:
    config = load_config()
    settings = load_settings(config)
    recorded = judge_check.parse_recorded(args.recorded)
    from .judge import Judge
    judge = Judge(settings, config, DEFAULT_PATH.parent)
    result = asyncio.run(judge_check.run(judge, RESULTS_DIR, recorded, settings.recorded(), _code_version(), _say))
    _say("== 結果 ==")
    _say("「分からない」の判定：%(total)d 件中 %(matched)d 件が人の読みと一致（採点不能 %(unscorable)d 件）" % result["refusal"])
    _say("忠実性：記録済みの回答 %d 件中 %d 件が 1.0、検証用の回答 %d 件中 %d 件が合格" % (
        result["faithfulness"]["recorded"]["total"], result["faithfulness"]["recorded"]["passed"],
        result["faithfulness"]["cases"]["total"], result["faithfulness"]["cases"]["passed"]))
    _say("基準（指示書8.2）：%s" % ("すべて満たした" if result["criteria"]["all_ok"] else "満たしていないものがある"))
    _say("結果: eval/results/%s/（result.json、refusal-rows.csv、faithfulness-rows.csv）" % judge_check.FOLDER_NAME)
    return 0


def _selfcheck() -> int:
    """外へ出ない作りになっているかを、コンテナの中で確かめて、JSON を1行で表示する（scripts/verify.sh の 5-7）。"""
    import ragas
    from ragas._analytics import do_not_track

    default_route = None
    try:
        with open("/proc/net/route", encoding="ascii") as f:
            default_route = any(line.split()[1] == "00000000" for line in f.read().strip().split("\n")[1:] if line.split())
    except (OSError, IndexError):
        pass
    # 文書用のアドレス（192.0.2.1。実在の相手はいない）への接続が、経路が無くて失敗すること
    outside = None
    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    probe.settimeout(5)
    started = time.monotonic()
    try:
        probe.connect(("192.0.2.1", 443))
        outside = True
    except TimeoutError:
        outside = None        # 経路はあるかもしれない（外へ送り出されて、返事が無い）
    except OSError:
        outside = False       # 経路が無い（ネットワークに届かない）
    finally:
        probe.close()
    print(json.dumps({
        "ragas_version": ragas.__version__,
        "ragas_do_not_track": do_not_track(),
        "env": os.environ.get("RAGAS_DO_NOT_TRACK"),
        "default_route": default_route,
        "outside_reachable": outside,
        "probe_sec": round(time.monotonic() - started, 2),
    }, ensure_ascii=False))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="eval", description="評価セットを rag-api に流し、採点する。")
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run", help="評価を実行する（オプションなしで全問）")
    run.add_argument("--limit", type=int, metavar="N", help="先頭の N 問だけを流す（動作確認用）")
    run.add_argument("--ids", nargs="+", metavar="ID", help="指定した ID の問だけを流す（動作確認用）")
    sub.add_parser("selfcheck", help="外へ出ない作りになっているかを確かめる")
    check = sub.add_parser("judge-check", help="採点役の判定を、人の読みと、答えの分かっている入力で確かめる")
    check.add_argument("--recorded", nargs="+", required=True, metavar="RUN_ID:ID",
                       help="採点し直す、過去の評価の回答（人が読んで、資料どおりと確かめてあるもの）")
    args = parser.parse_args(argv)
    if args.command == "selfcheck":
        return _selfcheck()
    if args.command == "run" and args.limit is not None and args.limit < 1:
        parser.error("--limit は 1 以上で指定する")
    # podman stop（SIGTERM）でも、Ctrl+C と同じように止まるようにする
    signal.signal(signal.SIGTERM, _interrupt)
    try:
        return _judge_check(args) if args.command == "judge-check" else _run(args)
    except (ConfigError, QuestionsError, EvalError, judge_check.JudgeCheckError) as e:
        print(f"エラー: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("中断した。途中の結果は eval/results/.running-… に残る（集計には使われない）", file=sys.stderr)
        return 130

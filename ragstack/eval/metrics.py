"""自前の指標と集計（指示書8.2）。

セルの値は3種類：点数（0〜1 の数）、「採点不能」（採点しようとしたが点が出なかった）、「対象外」（その問には
当てはまらない指標）。採点不能は 0 点にしない。集計には、指標ごとに3種類の件数を出す。
"""

import math

UNSCORABLE = "採点不能"
NOT_APPLICABLE = "対象外"

RAGAS_METRICS = ["faithfulness", "context_precision", "context_recall", "answer_relevancy"]
OWN_METRICS = ["source_match", "refusal_accuracy"]
METRICS = RAGAS_METRICS + OWN_METRICS

DECIMALS = 6   # 点数は、この桁で丸めてから書き、集計する（per_question.csv から同じ値を計算し直せるように）


def as_score(value) -> float | None:
    """0〜1 の点数として扱える値なら、丸めて返す。扱えなければ None（採点不能にする）。"""
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    if not math.isfinite(number):
        return None
    if -1e-6 <= number < 0:      # 類似度の計算の誤差で、ごくわずかに外へ出たもの
        number = 0.0
    if 1 < number <= 1 + 1e-6:
        number = 1.0
    if not 0 <= number <= 1:
        return None
    return round(number, DECIMALS)


def source_match(reference_sources, retrieved) -> float | None:
    """出典一致率：正解の根拠のページ（doc_id とページ）のうち、検索結果に含まれていた割合。

    検索結果のチャンクは、ページの範囲（page_start〜page_end）を持つ。同じ文書で、範囲にそのページが入っていれば
    「含まれていた」と数える。
    """
    if not reference_sources:
        return None
    hit = 0
    for doc_id, page in reference_sources:
        for chunk in retrieved:
            try:
                if chunk.get("doc_id") == doc_id and int(chunk["page_start"]) <= page <= int(chunk["page_end"]):
                    hit += 1
                    break
            except (KeyError, TypeError, ValueError, AttributeError):
                continue
    return round(hit / len(reference_sources), DECIMALS)


def summarize(cells: list) -> dict:
    """1つの指標の、問ごとのセルを集計する。"""
    scored = [c for c in cells if isinstance(c, float)]
    return {
        "mean": round(sum(scored) / len(scored), DECIMALS) if scored else None,
        "scored": len(scored),
        "unscorable": sum(1 for c in cells if c == UNSCORABLE),
        "not_applicable": sum(1 for c in cells if c == NOT_APPLICABLE),
    }


def summarize_rows(rows: list[dict]) -> dict:
    return {metric: summarize([row[metric] for row in rows]) for metric in METRICS}


def grouped(rows: list[dict], names: list[str], member) -> dict:
    """種類別・タグ別の集計。member(row, name) が真の行を、その組に入れる。"""
    out = {}
    for name in names:
        part = [row for row in rows if member(row, name)]
        out[name] = {"question_count": len(part), **summarize_rows(part)}
    return out


def unanswerable_counts(rows: list[dict]) -> dict:
    """答えの無い質問の数と、そのうち回答に出典を付けた数（ver1.0 の指示書8.3）。

    出典の数は、トレースの sources から数えたもの（row["source_count"]）。採点役の判定に頼らない。
    「分からない」と答えるべき質問に出典が付いていれば、資料を根拠に何かを述べた見込みが高い。
    """
    unanswerable = [row for row in rows if not row["answerable"]]
    return {"unanswerable": len(unanswerable),
            "unanswerable_with_sources": sum(1 for row in unanswerable if row["source_count"] > 0)}

"""評価セット（eval/questions.jsonl）の読み込み。

質問文と正解は、ここで読んで採点に渡すだけ。コード、プロンプト、ログ、結果の集計には写さない
（結果に書くのは ID・種類・タグ）。
"""

import json
from dataclasses import dataclass
from pathlib import Path


class QuestionsError(Exception):
    """評価セットの誤り。メッセージは、そのまま利用者に見せる。"""


@dataclass(frozen=True)
class Question:
    id: str
    type: str
    answerable: bool
    question: str
    reference_answer: str
    reference_sources: tuple[tuple[str, int], ...]   # (doc_id, PDF の通しページ)
    tags: tuple[str, ...]


def load_questions(path: Path) -> list[Question]:
    try:
        lines = path.read_text(encoding="utf-8").split("\n")
    except FileNotFoundError:
        raise QuestionsError(f"評価セットが無い: {path}（eval/questions.jsonl を配置する）") from None
    except (OSError, UnicodeDecodeError) as e:
        raise QuestionsError(f"評価セットを読めなかった: {path}: {e}") from None
    questions = []
    for number, raw in enumerate(lines, 1):
        if not raw.strip():
            continue
        try:
            item = json.loads(raw)
            questions.append(Question(
                id=str(item["id"]),
                type=str(item["type"]),
                answerable=item["answerable"] is True,
                question=str(item["question"]),
                reference_answer=str(item.get("reference_answer") or ""),
                reference_sources=tuple((str(s["doc_id"]), int(s["page"])) for s in item.get("reference_sources") or []),
                tags=tuple(str(t) for t in item.get("tags") or []),
            ))
        except (ValueError, KeyError, TypeError) as e:
            raise QuestionsError(f"評価セットの {number} 行目を読めなかった: {type(e).__name__}: {e}") from None
    if not questions:
        raise QuestionsError(f"評価セットが空: {path}")
    ids = [q.id for q in questions]
    if len(set(ids)) != len(ids):
        raise QuestionsError("評価セットに、同じ id が2つ以上ある")
    return questions


def select(questions: list[Question], ids: list[str] | None, limit: int | None) -> list[Question]:
    """--ids と --limit で絞る。順番は評価セットの並びのまま。"""
    chosen = questions
    if ids:
        unknown = [i for i in ids if i not in {q.id for q in questions}]
        if unknown:
            raise QuestionsError("評価セットに無い id: %s" % ", ".join(unknown))
        chosen = [q for q in chosen if q.id in set(ids)]
    if limit is not None:
        chosen = chosen[:limit]
    return chosen

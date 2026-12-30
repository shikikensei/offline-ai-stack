"""LLM への指示文（プロンプト）の読み込みと組立（指示書5.2）。

指示文は prompts/ のファイルに日本語で書く。コードには書かない（scripts/verify.sh の 3-6 が確かめる）。
- prompts.system：システムプロンプト（回答の言語、根拠の示し方、「分からない」と答える条件）
- prompts.user：資料と質問を並べる枠。{{資料}} と {{質問}} が、検索結果と質問に置き換わる
"""

from dataclasses import dataclass
from pathlib import Path

from ..config import ConfigError, require

SOURCES_SLOT = "{{資料}}"
QUESTION_SLOT = "{{質問}}"


@dataclass(frozen=True)
class Prompts:
    system: str
    user_template: str


def _read(base_dir: Path, config: dict, key: str) -> str:
    value = require(config, "prompts", key, str)
    path = base_dir / value
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルが無い: {value}") from None
    except (OSError, UnicodeDecodeError) as e:
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルを読めなかった: {value}: {e}") from None
    if not text.strip():
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルが空になっている: {value}")
    return text.strip()


def load_prompts(config: dict, base_dir: Path) -> Prompts:
    """config.yaml の prompts が指すファイルを読む。base_dir は config.yaml のあるディレクトリ。"""
    system = _read(base_dir, config, "system")
    user_template = _read(base_dir, config, "user")
    for slot in (SOURCES_SLOT, QUESTION_SLOT):
        if user_template.count(slot) != 1:
            raise ConfigError(
                f"config.yaml の prompts.user が指すファイルに、{slot} がちょうど1つ必要（いまは {user_template.count(slot)} 個）")
    return Prompts(system=system, user_template=user_template)


def build_messages(prompts: Prompts, hits: list, question: str) -> list[dict]:
    """LLM に渡すメッセージ（システムプロンプトと、資料＋質問）を組み立てる。

    資料は、検索結果を「[番号] 文書名 ページ」の見出しと本文の形で、順位の順に並べる。
    """
    blocks = []
    for hit in hits:
        if hit.page_start == hit.page_end:
            pages = f"p.{hit.page_start}"
        else:
            pages = f"p.{hit.page_start}-{hit.page_end}"
        blocks.append(f"[{hit.number}] {hit.title} {pages}\n{hit.text.strip()}")
    # 置き場の位置は、枠（テンプレート）の上で先に決める。入れた資料や質問の中に、たまたま置き場と同じ文字列が
    # あっても、そこは置き換えない。
    template = prompts.user_template
    slots = sorted([
        (template.index(SOURCES_SLOT), SOURCES_SLOT, "\n\n".join(blocks)),
        (template.index(QUESTION_SLOT), QUESTION_SLOT, question),
    ])
    pieces, position = [], 0
    for index, slot, value in slots:
        pieces.append(template[position:index])
        pieces.append(value)
        position = index + len(slot)
    pieces.append(template[position:])
    user = "".join(pieces)
    return [
        {"role": "system", "content": prompts.system},
        {"role": "user", "content": user},
    ]

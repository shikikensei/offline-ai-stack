"""採点用のプロンプトの読み込み（ver1.0 の指示書8.2）。

採点役に渡す指示文は、コードに書かず、prompts/ のファイルに日本語で置く（config.yaml の prompts.* が指す）。
- refusal_judge：「分からない」の判定。文面に {{質問}} と {{回答}} の置き場が1つずつある。
- faithfulness_statements・faithfulness_nli：忠実性（RAGAS の Faithfulness）の2つのプロンプト。YAML で、
  instruction（指示）と examples（入力と出力の組）を持つ。RAGAS に渡す形にするのは ragstack/eval/judge.py。
3つのファイルの SHA-256 を、結果（scores.json の config.eval.prompt_sha256）に残す。採点の作りが同じ結果どうし
だけを比べられるようにするため。

標準ライブラリと PyYAML だけを使う（RAGAS を読み込まない）。
"""

import hashlib
from pathlib import Path

import yaml

from ..config import ConfigError, require

PROMPT_KEYS = ("faithfulness_statements", "faithfulness_nli", "refusal_judge")
QUESTION_SLOT = "{{質問}}"
ANSWER_SLOT = "{{回答}}"


def _read(config: dict, base_dir: Path, key: str) -> bytes:
    value = require(config, "prompts", key, str)
    try:
        return (base_dir / value).read_bytes()
    except FileNotFoundError:
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルが無い: {value}") from None
    except OSError as e:
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルを読めなかった: {value}: {e}") from None


def _text(config: dict, base_dir: Path, key: str) -> str:
    try:
        return _read(config, base_dir, key).decode("utf-8")
    except UnicodeDecodeError as e:
        raise ConfigError(f"config.yaml の prompts.{key} が指すファイルが UTF-8 ではない: {e}") from None


def prompt_hashes(config: dict, base_dir: Path) -> dict[str, str]:
    """採点用の3つのプロンプトの、ファイルの中身の SHA-256（キー → 16進 64 桁）。"""
    return {key: hashlib.sha256(_read(config, base_dir, key)).hexdigest() for key in PROMPT_KEYS}


def load_refusal_template(config: dict, base_dir: Path) -> str:
    text = _text(config, base_dir, "refusal_judge").strip()
    for slot in (QUESTION_SLOT, ANSWER_SLOT):
        if text.count(slot) != 1:
            raise ConfigError(f"config.yaml の prompts.refusal_judge が指すファイルに、{slot} がちょうど1つ必要"
                              f"（いまは {text.count(slot)} 個）")
    return text


def fill_refusal(template: str, question: str, answer: str) -> str:
    """判定用の文面の置き場に、質問と回答を入れる。"""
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


def load_faithfulness_spec(config: dict, base_dir: Path, key: str) -> dict:
    """忠実性のプロンプトの1つを読む。戻り値は {"instruction": 文字列, "examples": [{"input": dict, "output": dict}, ...]}。

    形だけを確かめる。項目の名前（question、statements など）が RAGAS の入力・出力の型に合うかは、
    ragstack/eval/judge.py が、RAGAS に渡すときに確かめる。
    """
    where = f"config.yaml の prompts.{key} が指すファイル"
    try:
        spec = yaml.safe_load(_text(config, base_dir, key))
    except yaml.YAMLError as e:
        raise ConfigError(f"{where}を、YAML として読めなかった: {e}") from None
    if not isinstance(spec, dict):
        raise ConfigError(f"{where}の形が違う（instruction と examples を持つ形で書く）")
    instruction, examples = spec.get("instruction"), spec.get("examples")
    if not isinstance(instruction, str) or not instruction.strip():
        raise ConfigError(f"{where}に、instruction（指示の文）が無い")
    if not isinstance(examples, list) or not examples:
        raise ConfigError(f"{where}に、examples（例）が1つも無い")
    for number, example in enumerate(examples, 1):
        if (not isinstance(example, dict) or not isinstance(example.get("input"), dict)
                or not isinstance(example.get("output"), dict)):
            raise ConfigError(f"{where}の例 {number} に、input と output が無い")
    return {"instruction": instruction.strip(), "examples": examples}

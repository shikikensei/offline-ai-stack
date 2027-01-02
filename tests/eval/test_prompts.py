"""採点用のプロンプトの読み込み（ragstack/eval/prompts.py）のテスト。Ollama は使わない。"""

import hashlib
import tempfile
import unittest
from pathlib import Path

from ragstack.config import ConfigError, load_config
from ragstack.eval import prompts

REPO = Path(__file__).resolve().parents[2]


def _folder(files: dict) -> tuple[tempfile.TemporaryDirectory, dict, Path]:
    """一時フォルダにファイルを置き、それを指す設定を返す。"""
    holder = tempfile.TemporaryDirectory()
    base = Path(holder.name)
    for name, text in files.items():
        (base / name).write_text(text, encoding="utf-8")
    return holder, {"prompts": {key: key + ".txt" for key in prompts.PROMPT_KEYS}}, base


class RealPromptFiles(unittest.TestCase):
    """リポジトリの config.yaml と prompts/ が、そのまま読めること。"""

    def setUp(self):
        self.config = load_config(REPO / "config.yaml")

    def test_refusal_template_has_both_slots(self):
        template = prompts.load_refusal_template(self.config, REPO)
        self.assertEqual(template.count(prompts.QUESTION_SLOT), 1)
        self.assertEqual(template.count(prompts.ANSWER_SLOT), 1)

    def test_faithfulness_specs_have_instruction_and_examples(self):
        for key in ("faithfulness_statements", "faithfulness_nli"):
            spec = prompts.load_faithfulness_spec(self.config, REPO, key)
            self.assertTrue(spec["instruction"])
            self.assertGreaterEqual(len(spec["examples"]), 1)

    def test_hashes_are_sha256_of_file_bytes(self):
        hashes = prompts.prompt_hashes(self.config, REPO)
        self.assertEqual(sorted(hashes), sorted(prompts.PROMPT_KEYS))
        for key, value in hashes.items():
            data = (REPO / self.config["prompts"][key]).read_bytes()
            self.assertEqual(value, hashlib.sha256(data).hexdigest())


class BrokenPromptFiles(unittest.TestCase):
    def _load_spec(self, text: str):
        holder, config, base = _folder({"faithfulness_nli.txt": text})
        self.addCleanup(holder.cleanup)
        return prompts.load_faithfulness_spec(config, base, "faithfulness_nli")

    def test_missing_file(self):
        holder, config, base = _folder({})
        self.addCleanup(holder.cleanup)
        with self.assertRaises(ConfigError):
            prompts.prompt_hashes(config, base)

    def test_missing_config_key(self):
        with self.assertRaises(ConfigError):
            prompts.prompt_hashes({"prompts": {}}, REPO)

    def test_refusal_template_without_answer_slot(self):
        holder, config, base = _folder({"refusal_judge.txt": "質問は {{質問}} です"})
        self.addCleanup(holder.cleanup)
        with self.assertRaises(ConfigError):
            prompts.load_refusal_template(config, base)

    def test_refusal_template_with_two_question_slots(self):
        holder, config, base = _folder({"refusal_judge.txt": "{{質問}} {{質問}} {{回答}}"})
        self.addCleanup(holder.cleanup)
        with self.assertRaises(ConfigError):
            prompts.load_refusal_template(config, base)

    def test_spec_without_instruction(self):
        with self.assertRaises(ConfigError):
            self._load_spec("examples:\n  - input: {a: 1}\n    output: {b: 2}\n")

    def test_spec_without_examples(self):
        with self.assertRaises(ConfigError):
            self._load_spec("instruction: 判定する\nexamples: []\n")

    def test_spec_example_without_output(self):
        with self.assertRaises(ConfigError):
            self._load_spec("instruction: 判定する\nexamples:\n  - input: {a: 1}\n")

    def test_spec_not_yaml(self):
        with self.assertRaises(ConfigError):
            self._load_spec("instruction: [閉じていない\n")

    def test_hash_changes_with_content(self):
        files = {key + ".txt": "中身" for key in prompts.PROMPT_KEYS}
        holder, config, base = _folder(files)
        self.addCleanup(holder.cleanup)
        before = prompts.prompt_hashes(config, base)
        (base / "refusal_judge.txt").write_text("中身を変えた", encoding="utf-8")
        after = prompts.prompt_hashes(config, base)
        self.assertNotEqual(before["refusal_judge"], after["refusal_judge"])
        self.assertEqual(before["faithfulness_nli"], after["faithfulness_nli"])


class FillRefusal(unittest.TestCase):
    def test_fills_both_slots(self):
        text = prompts.fill_refusal("Q={{質問}} / A={{回答}}", "いつですか", "分かりません")
        self.assertEqual(text, "Q=いつですか / A=分かりません")

    def test_slot_text_inside_values_is_not_replaced(self):
        # 質問の中に、たまたま回答の置き場と同じ文字列があっても、そこには回答を入れない
        text = prompts.fill_refusal("Q={{質問}} / A={{回答}}", "{{回答}} とは何ですか", "{{質問}}")
        self.assertEqual(text, "Q={{回答}} とは何ですか / A={{質問}}")


if __name__ == "__main__":
    unittest.main()

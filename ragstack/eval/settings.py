"""評価の設定（config.yaml の eval: と、コンテナの中の置き場）。

- 採点役のモデルは、回答に使うモデル（llm.model、embedding.model）とは別の項目で持つ。
  回答の側のモデルだけを差し替えたときに、採点役まで替わると、前後を比べられないため。
- 置き場は、コンテナの中の場所（compose.yaml の eval サービスのマウント先と合わせる）。
"""

from dataclasses import dataclass
from pathlib import Path

from ..config import DEFAULT_PATH, ConfigError, require
from .prompts import prompt_hashes

QUESTIONS_PATH = Path("/eval/questions.jsonl")
RESULTS_DIR = Path("/eval/results")

# reasoning_effort に書ける値（Ollama の OpenAI 互換の口。docs/api/openai-compatibility の reasoning_effort）。
# default は「要求に入れない」（モデルの既定のまま）という、このリポジトリの中だけの書き方。
REASONING_EFFORTS = ("default", "none", "low", "medium", "high")


@dataclass(frozen=True)
class EvalSettings:
    rag_api_url: str
    request_timeout_sec: int
    ollama_base_url: str
    judge_llm_model: str
    judge_embedding_model: str
    judge_reasoning_effort: str
    judge_max_tokens: int
    judge_seed: int
    judge_max_retries: int
    judge_timeout_sec: int
    prompt_sha256: dict   # 採点用の3つのプロンプトのファイルの SHA-256（ragstack/eval/prompts.py の PROMPT_KEYS）

    def recorded(self) -> dict:
        """scores.json の config.eval に残す値（採点の結果に効く設定）。"""
        return {
            "judge_llm_model": self.judge_llm_model,
            "judge_embedding_model": self.judge_embedding_model,
            "judge_reasoning_effort": self.judge_reasoning_effort,
            "judge_max_tokens": self.judge_max_tokens,
            "judge_seed": self.judge_seed,
            "judge_max_retries": self.judge_max_retries,
            "prompt_sha256": dict(self.prompt_sha256),
        }


def load_settings(config: dict, base_dir: Path = DEFAULT_PATH.parent) -> EvalSettings:
    effort = require(config, "eval", "judge_reasoning_effort", str)
    if effort not in REASONING_EFFORTS:
        raise ConfigError("config.yaml の eval.judge_reasoning_effort は、%s のどれかで書く" % "・".join(REASONING_EFFORTS))
    settings = EvalSettings(
        rag_api_url=require(config, "eval", "rag_api_url", str).rstrip("/"),
        request_timeout_sec=require(config, "eval", "request_timeout_sec", int),
        ollama_base_url=require(config, "ollama", "base_url", str).rstrip("/"),
        judge_llm_model=require(config, "eval", "judge_llm_model", str),
        judge_embedding_model=require(config, "eval", "judge_embedding_model", str),
        judge_reasoning_effort=effort,
        judge_max_tokens=require(config, "eval", "judge_max_tokens", int),
        judge_seed=require(config, "eval", "judge_seed", int),
        judge_max_retries=require(config, "eval", "judge_max_retries", int),
        judge_timeout_sec=require(config, "eval", "judge_timeout_sec", int),
        prompt_sha256=prompt_hashes(config, base_dir),
    )
    for name in ("request_timeout_sec", "judge_max_tokens", "judge_max_retries", "judge_timeout_sec"):
        if getattr(settings, name) < 1:
            raise ConfigError(f"config.yaml の eval.{name} は、1 以上で書く")
    return settings

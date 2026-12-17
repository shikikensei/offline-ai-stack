"""config.yaml の読み込み（指示書2章-3、6章）。

LLM、埋め込みモデル、検索パラメータ、接続先は、すべて config.yaml の値を使う。コードには書かない。
DB の接続先（projects の各項目）は、ここでは中身を解釈しない。読むのは ragstack/targets.py だけ（指示書2章-4）。
"""

from pathlib import Path

import yaml

# リポジトリでも、イメージの中（/app）でも、ragstack パッケージの隣に config.yaml がある。
DEFAULT_PATH = Path(__file__).resolve().parent.parent / "config.yaml"


class ConfigError(Exception):
    """設定の誤り。メッセージは、そのまま利用者に見せる。"""


def load_config(path: Path = DEFAULT_PATH) -> dict:
    """config.yaml を読んで dict で返す。読めなければ ConfigError。"""
    try:
        with open(path, encoding="utf-8") as f:
            config = yaml.safe_load(f)
    except FileNotFoundError:
        raise ConfigError(f"設定ファイルが無い: {path}") from None
    except (OSError, yaml.YAMLError) as e:
        raise ConfigError(f"設定ファイルを読めなかった: {path}: {e}") from None
    if not isinstance(config, dict):
        raise ConfigError(f"設定ファイルの形が違う（キーと値の並びになっていない）: {path}")
    return config


def require(config: dict, section: str, key: str, kind: type):
    """config[section][key] を、型を確かめて返す。無い・型が違うときは ConfigError。"""
    block = config.get(section)
    if not isinstance(block, dict) or key not in block:
        raise ConfigError(f"config.yaml に {section}.{key} が無い")
    value = block[key]
    # bool は int の一種として扱われるので、数値の項目に true/false が来たら誤りにする
    if isinstance(value, bool) and kind is not bool:
        raise ConfigError(f"config.yaml の {section}.{key} の型が違う（{kind.__name__} で書く）")
    if not isinstance(value, kind):
        raise ConfigError(f"config.yaml の {section}.{key} の型が違う（{kind.__name__} で書く）")
    if isinstance(value, str) and not value.strip():
        raise ConfigError(f"config.yaml の {section}.{key} が空になっている")
    return value

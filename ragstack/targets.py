"""検索先・登録先の解決（指示書2章-4）。

「プロジェクト → Weaviate の接続先」を引くのは、このファイルの resolve_target だけにする。
config.yaml の接続先（projects の weaviate_url と weaviate_grpc_port）を読むコードは、ここ以外に置かない
（scripts/verify.sh の 2-10 が確かめる）。

- ステップ3で「ユーザー → 所属プロジェクト」をここに足す。
- ver1.1 でプロジェクトごとに別のインスタンスへ分けるときも、変えるのは config.yaml の値だけにする。
"""

import re
from dataclasses import dataclass
from urllib.parse import urlsplit

from .config import ConfigError

# チャンクを入れるコレクションの名前。ver0 は1つで、プロジェクトの区分は project_id プロパティで持つ。
DEFAULT_COLLECTION = "Chunk"

# Weaviate のコレクション名の規則（先頭は大文字の英字、続きは英数字と _）
_COLLECTION_NAME = re.compile(r"[A-Z][_0-9A-Za-z]*")

_DEFAULT_PORTS = {"http": 80, "https": 443}


@dataclass(frozen=True)
class Target:
    """1つのプロジェクトのデータを置く場所（Weaviate のインスタンスとコレクション）。"""

    project_id: str
    http_host: str
    http_port: int
    http_secure: bool
    grpc_host: str
    grpc_port: int
    grpc_secure: bool
    collection: str

    @property
    def instance(self) -> tuple:
        """接続先のインスタンスを表す値。同じ値なら、同じ接続を使い回せる。"""
        return (self.http_host, self.http_port, self.http_secure,
                self.grpc_host, self.grpc_port, self.grpc_secure)


def validate_collection_name(name: str) -> str:
    """コレクション名が Weaviate の規則に合っていれば、そのまま返す。合わなければ ConfigError。"""
    if not isinstance(name, str) or not _COLLECTION_NAME.fullmatch(name):
        raise ConfigError(
            f"コレクション名が規則に合わない: {name!r}（先頭は大文字の英字、続きは英数字と _ だけ）")
    return name


def resolve_target(config: dict, project_id: str, collection: str | None = None) -> Target:
    """プロジェクトのIDから、データを置く場所を引く。

    collection を渡すと、既定（DEFAULT_COLLECTION）の代わりにそのコレクションを指す。
    検証で、本物とは別のコレクションに登録するために使う。
    """
    projects = config.get("projects")
    if not isinstance(projects, list) or not projects:
        raise ConfigError("config.yaml に projects（接続先の台帳）が無い")
    matched = [p for p in projects if isinstance(p, dict) and p.get("id") == project_id]
    if not matched:
        known = ", ".join(str(p.get("id")) for p in projects if isinstance(p, dict))
        raise ConfigError(f"config.yaml の projects に {project_id} が無い（あるのは: {known}）")
    if len(matched) > 1:
        raise ConfigError(f"config.yaml の projects に {project_id} が2つ以上ある")
    entry = matched[0]

    url = entry.get("weaviate_url")
    if not isinstance(url, str) or not url.strip():
        raise ConfigError(f"config.yaml の projects（{project_id}）に weaviate_url が無い")
    parts = urlsplit(url.strip())
    if parts.scheme not in _DEFAULT_PORTS or not parts.hostname:
        raise ConfigError(
            f"config.yaml の projects（{project_id}）の weaviate_url を読めない: {url}"
            "（http://ホスト名:ポート の形で書く）")
    try:
        http_port = parts.port or _DEFAULT_PORTS[parts.scheme]
    except ValueError:
        raise ConfigError(
            f"config.yaml の projects（{project_id}）の weaviate_url のポートを読めない: {url}") from None
    secure = parts.scheme == "https"

    grpc_port = entry.get("weaviate_grpc_port")
    if isinstance(grpc_port, bool) or not isinstance(grpc_port, int) or not 0 < grpc_port < 65536:
        raise ConfigError(
            f"config.yaml の projects（{project_id}）に weaviate_grpc_port（gRPC のポート番号）が無い")

    return Target(
        project_id=project_id,
        http_host=parts.hostname,
        http_port=http_port,
        http_secure=secure,
        grpc_host=parts.hostname,
        grpc_port=grpc_port,
        grpc_secure=secure,
        collection=validate_collection_name(collection if collection is not None else DEFAULT_COLLECTION),
    )

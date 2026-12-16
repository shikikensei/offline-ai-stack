# 全スクリプトが source する共通設定。単体では実行しない。
#
# PODMAN_COMPOSE_PROVIDER の値は、ここを唯一の出どころにする。
# ~/.bashrc は対話シェルでしか読まれないため、スクリプトからは必ずこのファイルを読む。
# （~/.bashrc 側の export は scripts/setup-host.sh が同じ値で追記する）

# podman compose の実体を podman-compose に固定する。
# 未設定だと、docker-compose が入っている環境ではそちらが優先される。
export PODMAN_COMPOSE_PROVIDER="${HOME}/.local/bin/podman-compose"

# 導入する podman-compose の版（setup-host.sh が参照する）
PODMAN_COMPOSE_VERSION="1.6.0"

# リポジトリのルート（このファイルは scripts/lib/ にある）
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${REPO_ROOT}"

# config.yaml から「節.キー」の値を1つ取り出す（2階層まで。行末のコメントは捨てる）。
# 例: cfg_get llm context_length  →  16384
cfg_get() {
  awk -v section="$1" -v key="$2" '
    /^[^ #][^:]*:/ { current = $1; sub(/:.*/, "", current) }
    current == section && $1 == key ":" {
      line = $0
      sub(/^[^:]*:[ ]*/, "", line)
      sub(/[ ]+#.*$/, "", line)
      gsub(/^["\047]|["\047]$/, "", line)
      print line
      exit
    }
  ' "${REPO_ROOT}/config.yaml"
}

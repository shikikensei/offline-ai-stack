#!/usr/bin/env bash
# ホストの準備（開発機で、1回だけ実行する）。
#
#   1. podman-compose 本体と依存を、ロックした版で導入する（apt 版は古いので使わない）
#      - 版とハッシュは tools/podman-compose/requirements.lock（scripts/lock.sh が作る）
#      - wheel を tools/podman-compose/wheels/ に取得する（PyPI への通信。ここだけ pip を使う）
#      - 導入は scripts/lib/install-podman-compose.py（pip も pipx も使わない。持ち込み先と同じ方法）
#   2. podman compose の実体を podman-compose に固定する設定を ~/.bashrc に追記する
#
# 前提：python3 と pip（`python3 -m pip`。取得にだけ使う）。ネットワーク接続が要る。
# 持ち込み先では、このスクリプトの代わりにバンドルの restore.sh を使う（wheel はバンドルに入っている）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

tools_dir="tools/podman-compose"
lock="${tools_dir}/requirements.lock"
wheels="${tools_dir}/wheels"

echo "== 1. podman-compose ${PODMAN_COMPOSE_VERSION} の導入 =="
if ! grep -qi "^podman-compose==${PODMAN_COMPOSE_VERSION} " "$lock"; then
  echo "${lock} の podman-compose の版が、scripts/lib/env.sh の PODMAN_COMPOSE_VERSION（${PODMAN_COMPOSE_VERSION}）と違う" >&2
  exit 1
fi
if python3 scripts/lib/install-podman-compose.py --wheels "$wheels" --lock "$lock" --verify-only >/dev/null 2>&1; then
  echo "wheel は取得済み: ${wheels}"
else
  echo "wheel を取得する（PyPI）: ${wheels}"
  rm -rf -- "$wheels"
  mkdir -p "$wheels"
  python3 -m pip download --require-hashes --no-deps --only-binary :all: --dest "$wheels" -r "$lock"
fi
python3 scripts/lib/install-podman-compose.py --wheels "$wheels" --lock "$lock"

echo
echo "== 2. ~/.bashrc への追記 =="
# 値は scripts/lib/env.sh と同じにする（${HOME} は展開せずに書く）
bashrc_line='export PODMAN_COMPOSE_PROVIDER="${HOME}/.local/bin/podman-compose"'
if grep -qF "${bashrc_line}" "${HOME}/.bashrc" 2>/dev/null; then
  echo "追記済み（何もしない）"
else
  echo "次の2行を ${HOME}/.bashrc の末尾に追記する:"
  echo "    # offline-ai-stack: podman compose の実体を podman-compose に固定する"
  echo "    ${bashrc_line}"
  {
    echo
    echo "# offline-ai-stack: podman compose の実体を podman-compose に固定する"
    echo "${bashrc_line}"
  } >> "${HOME}/.bashrc"
  echo "追記した。開いているシェルには 'source ~/.bashrc' で反映する。"
fi

echo
echo "== 3. 確認 =="
echo "PODMAN_COMPOSE_PROVIDER=${PODMAN_COMPOSE_PROVIDER}"
podman compose version

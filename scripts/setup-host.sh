#!/usr/bin/env bash
# ホストの準備（1回だけ実行する）。
#
#   1. podman-compose を版を指定して導入する（apt 版は古いので使わない）
#   2. podman compose の実体を podman-compose に固定する設定を ~/.bashrc に追記する
#
# 前提：pipx が入っていること。ネットワーク接続が要る（PyPI から取得する）。
# 持ち込み先では、このスクリプトの代わりに scripts/restore.sh を使う（ステップ8で作成）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

echo "== 1. podman-compose ${PODMAN_COMPOSE_VERSION} の導入 =="
if [ -x "${PODMAN_COMPOSE_PROVIDER}" ] \
  && "${PODMAN_COMPOSE_PROVIDER}" --version 2>/dev/null | grep -q "podman-compose version ${PODMAN_COMPOSE_VERSION}\$"; then
  echo "導入済み: ${PODMAN_COMPOSE_PROVIDER}"
else
  if ! command -v pipx >/dev/null 2>&1; then
    echo "pipx が見つからない。先に 'sudo apt install pipx' で導入すること。" >&2
    exit 1
  fi
  pipx install --force "podman-compose==${PODMAN_COMPOSE_VERSION}"
fi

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

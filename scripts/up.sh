#!/usr/bin/env bash
# 全サービスを起動する（podman compose up -d と同じ）。
#
# 対話シェルでは 'podman compose up -d' を直接実行してよい（~/.bashrc の設定が効く）。
# ~/.bashrc が読まれない環境（他のスクリプト、cron など）からは、このスクリプトを使う。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

exec podman compose up -d "$@"

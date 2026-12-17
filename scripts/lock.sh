#!/usr/bin/env bash
# 自作イメージのロックファイルを作り直す（開発機だけで使う。PyPI への通信が要る）。
#
#   scripts/lock.sh
#
# images/<名前>/requirements.in（コードが直接使うパッケージ）から、
# images/<名前>/requirements.lock（間接依存を含む全パッケージの版とハッシュ）を作る。
# 道具は uv（開発機に入れてあるもの。イメージには入れない）。
# Python の版とプラットフォームは、土台のイメージ（Containerfile の FROM）に合わせる。
# 作り直したら、増えた・変わったパッケージのライセンスを確かめること（指示書2章-6）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

PYTHON_VERSION="3.12"                     # images/*/Containerfile の FROM と同じ系列
PYTHON_PLATFORM="x86_64-manylinux_2_36"   # Debian bookworm（glibc 2.36）

if ! command -v uv >/dev/null; then
  echo "uv が見つからない（開発機に導入してから実行する）" >&2
  exit 1
fi

found=0
for in_file in images/*/requirements.in; do
  [ -f "$in_file" ] || continue
  found=1
  lock_file="${in_file%.in}.lock"
  echo "== ${in_file} → ${lock_file}"
  uv pip compile "$in_file" \
    --output-file "$lock_file" \
    --generate-hashes \
    --python-version "$PYTHON_VERSION" \
    --python-platform "$PYTHON_PLATFORM" \
    --custom-compile-command "scripts/lock.sh" \
    --quiet
  echo "   $(grep -cE '^[A-Za-z0-9_.-]+==' "$lock_file") パッケージ"
done

if [ "$found" -eq 0 ]; then
  echo "images/*/requirements.in が1つも無い" >&2
  exit 1
fi

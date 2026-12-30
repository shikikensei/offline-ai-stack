#!/usr/bin/env bash
# トレース（質問ごとの記録。traces/YYYY-MM-DD.jsonl）を見る。rag-api コンテナの中の表示のコマンドを呼ぶ薄い包み。
#
#   scripts/trace.sh list [-n 件数]      新しい順の一覧（時刻、結果、trace_id、利用者、質問の先頭）。既定は 20 件
#   scripts/trace.sh show <trace_id>     その1件を表示する（質問 → 拾ったチャンク → プロンプト → 思考 → 回答 → 出典）
#   scripts/trace.sh --help
#
# 前提：scripts/up.sh（または podman compose up -d）で rag-api が起動していること。
# 表示が長いときは、ページャに渡す（例：scripts/trace.sh show <trace_id> | less）。
# トレースには、質問、拾ったチャンク、回答の本文が入っている。表示した内容の扱いに気をつける。
# 終了コードは、コンテナの中のコマンドのものをそのまま返す（0 が成功。見つからないときは 1）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

container="rag-api"
if [ "$(podman inspect --type container --format '{{.State.Running}}' "$container" 2>/dev/null)" != "true" ]; then
  {
    echo "${container} のコンテナが起動していない。"
    echo "  scripts/up.sh（または podman compose up -d）で起動してから、もう一度実行する"
  } >&2
  exit 1
fi

exec podman exec "$container" python -m ragstack.trace "$@"

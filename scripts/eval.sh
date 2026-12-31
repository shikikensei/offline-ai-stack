#!/usr/bin/env bash
# 評価を実行する（eval コンテナを都度起動する薄い包み）。
#
#   scripts/eval.sh run                    全問を流して採点する（時間がかかる。README の「評価」を参照）
#   scripts/eval.sh run --limit 2          先頭の2問だけ（動作確認用）
#   scripts/eval.sh run --ids q001 q017    指定した ID の問だけ（動作確認用）
#   scripts/eval.sh selfcheck              外へ出ない作りになっているかを、コンテナの中で確かめる
#   scripts/eval.sh --help
#
# 結果は eval/results/<日時>-full/（全問）か eval/results/<日時>-subset/（絞った実行）にできる。
# 途中で止めた実行は eval/results/.running-…/ に残り、結果としては扱われない（消してよい）。
#
# 前提：
# - scripts/up.sh（または podman compose up -d）でサービスが起動していること（rag-api と ollama を使う）。
# - eval のイメージがあること。開発機では podman compose --profile batch build eval でビルドする。
#   持ち込み先ではバンドルから読み込む。イメージが無いと、ここで止まる
#   （無いまま進むと、podman compose がビルドを始め、外部へ取りに行こうとするため）。
#
# コードの版（scores.json に残す）は、ここで調べてコンテナに渡す（コンテナの中には git の履歴が無い）。
# - git の履歴があるとき：コミット ID と、未コミットの変更があるファイルの一覧
# - 無いとき（持ち込み先）：リポジトリ直下の COMMIT_ID（バンドルに添える、作成元のコミット ID の記録）を使い、
#   変更ファイルの一覧は「不明」とする
# 終了コードは、コンテナの中の eval のものをそのまま返す（0 が成功）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

image="$(awk '
  /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ { service = $1; sub(/:.*/, "", service) }
  service == "eval" && $1 == "image:" { print $2; exit }
' compose.yaml)"
if [ -z "$image" ]; then
  echo "compose.yaml から eval サービスの image: を読めなかった" >&2
  exit 1
fi
if ! podman image exists "$image"; then
  {
    echo "eval のイメージ（${image}）が無い。"
    echo "  開発機：podman compose --profile batch build eval でビルドする（外部への通信が要る）"
    echo "  持ち込み先：バンドルから読み込む"
  } >&2
  exit 1
fi

commit=""
dirty="不明"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  commit="$(git rev-parse HEAD 2>/dev/null || true)"
  # 未コミットの変更（追跡していない新しいファイルを含む。.gitignore で除いたものは入らない）を、JSON の配列にする
  dirty="$(git status --porcelain=v1 -z --untracked-files=all | python3 -c '
import json, sys
entries = sys.stdin.buffer.read().decode("utf-8", errors="replace").split("\0")
paths, skip = [], False
for entry in entries:
    if skip:            # 名前の変更のときは、元の名前が次の項目に入っている
        skip = False
        continue
    if len(entry) < 4:
        continue
    paths.append(entry[3:])
    skip = entry[0] in "RC"
print(json.dumps(sorted(paths), ensure_ascii=False))
')"
elif [ -f COMMIT_ID ]; then
  commit="$(head -n 1 COMMIT_ID | tr -d '[:space:]')"
fi

# マウント元が無いとコンテナを起動できないので、無ければ作る。
mkdir -p eval/results traces

# -T：端末を割り当てない（スクリプトや検証から呼べるように）。--rm：終わったらコンテナを消す。
exec podman compose --profile batch run --rm -T \
  -e "EVAL_CODE_COMMIT=${commit}" -e "EVAL_CODE_DIRTY_FILES=${dirty}" eval "$@"

#!/usr/bin/env bash
# 取り込みを実行する（ingest コンテナを都度起動する薄い包み）。
#
#   scripts/ingest.sh extract [--doc <doc_id>]...     PDF からテキストを取り出し、work/ に中間ファイルを作る
#   scripts/ingest.sh load [--doc <doc_id>]...        中間ファイルからチャンクを作り、埋め込んで登録する
#   scripts/ingest.sh --help
#
# 前提：
# - scripts/up.sh（または podman compose up -d）でサービスが起動していること（load は ollama と weaviate を使う）。
# - ingest のイメージがあること。開発機では podman compose --profile batch build ingest でビルドする。
#   持ち込み先ではバンドルから読み込む。イメージが無いと、ここで止まる
#   （無いまま進むと、podman compose がビルドを始め、外部へ取りに行こうとするため）。
#
# 題材と中間ファイルの置き場所は、環境変数で替えられる（検証で複製を使うため）。
#   CORPUS_DIR  題材（manifest.yaml と PDF）。既定はリポジトリの corpus/
#   WORK_DIR    中間ファイル。既定はリポジトリの work/
# 終了コードは、コンテナの中の ingest のものをそのまま返す（0 が成功）。

set -euo pipefail
caller_dir="$PWD"
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

# 相対パスは、呼び出した場所から見た絶対パスに直す。
# （compose.yaml のマウント元は、./ で始まらない相対パスだと名前つきボリュームと解釈されてしまう）
absolute() {
  case "$1" in
    /*) printf '%s' "$1" ;;
    *)  printf '%s/%s' "$caller_dir" "$1" ;;
  esac
}
export CORPUS_DIR WORK_DIR
CORPUS_DIR="$(absolute "${CORPUS_DIR:-${REPO_ROOT}/corpus}")"
WORK_DIR="$(absolute "${WORK_DIR:-${REPO_ROOT}/work}")"

image="$(awk '
  /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ { service = $1; sub(/:.*/, "", service) }
  service == "ingest" && $1 == "image:" { print $2; exit }
' compose.yaml)"
if [ -z "$image" ]; then
  echo "compose.yaml から ingest サービスの image: を読めなかった" >&2
  exit 1
fi
if ! podman image exists "$image"; then
  {
    echo "ingest のイメージ（${image}）が無い。"
    echo "  開発機：podman compose --profile batch build ingest でビルドする（外部への通信が要る）"
    echo "  持ち込み先：バンドルから読み込む"
  } >&2
  exit 1
fi

# マウント元が無いとコンテナを起動できないので、無ければ作る（load は題材が無くても動く）。
mkdir -p "$CORPUS_DIR" "$WORK_DIR"

# -T：端末を割り当てない（スクリプトや検証から呼べるように）。--rm：終わったらコンテナを消す。
exec podman compose --profile batch run --rm -T ingest "$@"

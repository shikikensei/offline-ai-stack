#!/usr/bin/env bash
# 部品・ライセンス一覧（components.md）を作る（指示書10章）。
#
#   scripts/make-components.sh                 リポジトリ直下の components.md を作り直す
#   scripts/make-components.sh --out <ファイル>  別の場所に書く
#
# 載せるもの：compose.yaml の全イメージ、自作イメージごとの Python パッケージ（リンク先の実行時ライブラリ、
# wheel に同梱のライブラリ、標準モジュールのリンク先も）、Ollama に取得済みのモデル、単体ツール。
# ライセンスを決められなかった部品は「要確認」、使ってよいライセンスの決まり（指示書2章-6）に合わない部品は
# 「不適合」として、件数を一覧の先頭に出し、警告を表示する。
#
# 終了コード：0＝要確認も不適合も無い／1＝どちらかがある（一覧は書く）／2＝作れなかった
#
# 前提：scripts/up.sh（または podman compose up -d）でサービスが起動していて、自作イメージがあること。
# 外部へは通信しない（自作イメージの中は、ネットワークなしのコンテナで調べる）。
# ライセンスの対応表は components-known.json（人が確かめたもの）。足し方は README の「部品・ライセンス一覧」。
#
# 検証用の引数（scripts/verify.sh が使う）：
#   --facts <JSON>   集める段を飛ばし、この事実から一覧を作る
#   --known <JSON>   対応表を差し替える
#   --dump-facts <ファイル>  集めた事実を書き出す

set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

out="components.md"
known="components-known.json"
extra=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --out)        [ "$#" -ge 2 ] || { echo "--out のあとに出力先が無い" >&2; exit 2; }; out="$2"; shift 2 ;;
    --known)      [ "$#" -ge 2 ] || { echo "--known のあとにファイルが無い" >&2; exit 2; }; known="$2"; shift 2 ;;
    --facts)      [ "$#" -ge 2 ] || { echo "--facts のあとにファイルが無い" >&2; exit 2; }; extra+=(--facts "$2"); shift 2 ;;
    --dump-facts) [ "$#" -ge 2 ] || { echo "--dump-facts のあとにファイルが無い" >&2; exit 2; }; extra+=(--dump-facts "$2"); shift 2 ;;
    *) echo "使い方: scripts/make-components.sh [--out <ファイル>]" >&2; exit 2 ;;
  esac
done

exec python3 scripts/lib/components.py --known "$known" --out "$out" "${extra[@]}"

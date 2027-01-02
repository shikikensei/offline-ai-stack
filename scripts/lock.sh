#!/usr/bin/env bash
# 自作イメージのロックファイルを作り直す（開発機だけで使う。PyPI への通信が要る）。
#
#   scripts/lock.sh                               全部を解決し直す
#   scripts/lock.sh --only tools/podman-compose   そのディレクトリのロックだけを作り直す（ほかのロックは動かさない）
#
# images/<名前>/requirements.in（コードが直接使うパッケージ）から、
# images/<名前>/requirements.lock（間接依存を含む全パッケージの版とハッシュ）を作る。
# 道具は uv（開発機に入れてあるもの。イメージには入れない）。
# Python の版とプラットフォームは、土台のイメージ（Containerfile の FROM）に合わせる。
#
# tools/<名前>/requirements.in（ホスト側の単体ツール。podman-compose）も、同じ決まりでロックする。
# こちらの Python の版とプラットフォームは、ホスト（Ubuntu 24.04）に合わせる。
#
# 版の選び方（docs/loop.md の8章「版の決まり」。経緯は docs/archive/progress-ver0.md の「人に決めてほしいこと」の表の8・9・14）：
# - 公開から2週間以上たった版のうち、一番新しいものを使う（出たばかりの版は、不具合や差し替えが見つかる前なので避ける）。
#   実行した時点の14日前を基準日時にして、それより後に公開された版を解決の対象から外す。
# - 勧告の修正版は例外で、公開から2週間未満でも使う（下の EXCEPTIONS）。
# - 実行のたびに、全イメージを解決し直す（既存のロックの版は引き継がない）。
#   同じ基準日時で解決するので、イメージの間で共有するパッケージは同じ版になる。
#   あるイメージのために実行しても、ほかのイメージのロックが変わりうる。変わったイメージは作り直して検証する。
# - requirements.in に版を直接書くパッケージは、実行する時点でこの決まりに合う最新の版を書く。
#
# 作り直したら、増えた・変わったパッケージについて、次を確かめて docs/progress.md に書くこと。
# - ライセンス（指示書2章-6）
# - 既知の勧告（PyPI・OSV・GitHub の全体データベースに加えて、各リポジトリが公開している勧告も読む）

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

PYTHON_VERSION="3.12"                     # images/*/Containerfile の FROM と同じ系列
PYTHON_PLATFORM="x86_64-manylinux_2_36"   # Debian bookworm（glibc 2.36）
HOST_PYTHON_VERSION="3.12"                # ホスト（Ubuntu 24.04）の python3。tools/ のロックに使う
HOST_PYTHON_PLATFORM="x86_64-manylinux_2_39"   # Ubuntu 24.04（glibc 2.39）
MIN_AGE_DAYS=14                           # 公開からこの日数がたった版だけを使う

only=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --only) [ "$#" -ge 2 ] || { echo "--only のあとにディレクトリが無い" >&2; exit 2; }; only="${2%/}"; shift 2 ;;
    *) echo "使い方: scripts/lock.sh [--only <ディレクトリ>]" >&2; exit 2 ;;
  esac
done
if [ -n "$only" ] && [ ! -f "${only}/requirements.in" ]; then
  echo "${only}/requirements.in が無い" >&2
  exit 2
fi

# 例外：決まりで選ばれる版が既知の勧告の対象で、修正版が公開から2週間たっていないもの（docs/loop.md 8章）。
# 1行に1件、「パッケージ名|この日時までに公開された版を使ってよい（UTC）|理由」の形で書く。
# 基準日時がこの日時を過ぎたら例外は要らない（そのときは使わずに知らせるので、行を消す）。
# 例外にした版は、勧告の番号と一緒に docs/progress.md に記録する。勧告の修正版ではないものを例外にするのは、人が決めてから。
EXCEPTIONS=(
  "starlette|2026-12-20T00:00:00Z|GHSA-r9ph-x68w-rx5r・GHSA-c375-xmjr-3hg8・GHSA-x93w-7jmp-whwp の修正版 1.11.2（2026-12-19 公開）を使う。2027-01-03 以降は要らない"
  "authlib|2026-12-22T00:00:00Z|GHSA-7wgf-r6fq-5h3c の修正版 1.10.0（2026-12-21 公開）を使う。2027-01-05 以降は要らない"
  "anyio|2026-12-30T00:00:00Z|GHSA-g36m-r6gw-cj73 の修正版 4.17.0（2026-12-29 公開。勧告の修正版の欄は空で、変更履歴とコードで確かめた）を使う。2027-01-13 以降は要らない"
  "httpx2|2026-12-29T00:00:00Z|GHSA-wwwj-544w-g5v6・GHSA-h5wf-h55x-73m2・GHSA-7px4-cqxm-cg2p の修正版 2.18.4（2026-12-28 公開）を使う。2027-01-12 以降は要らない"
  "httpcore2|2026-12-29T00:00:00Z|httpx2 と同じリポジトリで、同じ版にそろえる（httpx2 2.18.4 が求める）。2027-01-12 以降は要らない"
  "python-dotenv|2026-12-27T00:00:00Z|GHSA-3f4c-pq79-c39p の修正版 1.2.5（2026-12-26 公開）を使う。2027-01-10 以降は要らない"
)

if ! command -v uv >/dev/null; then
  echo "uv が見つからない（開発機に導入してから実行する）" >&2
  exit 1
fi

cutoff="$(date -u -d "${MIN_AGE_DAYS} days ago" +%Y-%m-%dT%H:%M:%SZ)"
cutoff_epoch="$(date -u -d "$cutoff" +%s)"
echo "基準日時: ${cutoff}（実行した時点の ${MIN_AGE_DAYS} 日前。これより後に公開された版は使わない）"

exception_args=()
expired=0
for line in "${EXCEPTIONS[@]}"; do
  IFS='|' read -r ex_name ex_until ex_reason <<<"$line"
  if [ -z "$ex_name" ] || [ -z "$ex_reason" ] || ! ex_epoch="$(date -u -d "$ex_until" +%s 2>/dev/null)"; then
    echo "例外の行を読めない: ${line}" >&2
    exit 1
  fi
  if [ "$cutoff_epoch" -ge "$ex_epoch" ]; then
    echo "注意：例外 ${ex_name}（${ex_until} まで）は、もう要らないので使わなかった。scripts/lock.sh の EXCEPTIONS からこの行を消す" >&2
    expired=$((expired + 1))
    continue
  fi
  echo "例外: ${ex_name} は ${ex_until} までに公開された版を使う（${ex_reason}）"
  exception_args+=(--exclude-newer-package "${ex_name}=${ex_until}")
done

found=0
lock_files=()
for in_file in images/*/requirements.in tools/*/requirements.in; do
  [ -f "$in_file" ] || continue
  [ -z "$only" ] || [ "$in_file" = "${only}/requirements.in" ] || continue
  found=1
  case "$in_file" in
    tools/*) py_version="$HOST_PYTHON_VERSION"; py_platform="$HOST_PYTHON_PLATFORM" ;;
    *)       py_version="$PYTHON_VERSION"; py_platform="$PYTHON_PLATFORM" ;;
  esac
  lock_file="${in_file%.in}.lock"
  echo "== ${in_file} → ${lock_file}"
  uv pip compile "$in_file" \
    --output-file "$lock_file" \
    --generate-hashes \
    --upgrade \
    --exclude-newer "$cutoff" \
    "${exception_args[@]}" \
    --python-version "$py_version" \
    --python-platform "$py_platform" \
    --custom-compile-command "scripts/lock.sh" \
    --quiet
  echo "   $(grep -cE '^[A-Za-z0-9_.-]+==' "$lock_file") パッケージ"
  lock_files+=("$lock_file")
done

if [ "$found" -eq 0 ]; then
  echo "requirements.in が1つも無い（images/*/、tools/*/）" >&2
  exit 1
fi

# イメージの間で共有するパッケージの版がそろっているかを見る（そろっていなければ知らせる。失敗にはしない）
mismatch="$(
  for lock_file in "${lock_files[@]}"; do
    sed -nE 's/^([A-Za-z0-9_.-]+)==([^ ]+).*/\1 \2/p' "$lock_file"
  done | sort -u \
    | awk '{ count[$1]++; versions[$1] = versions[$1] " " $2 } END { for (p in count) if (count[p] > 1) print "   " p ":" versions[p] }' \
    | sort
)"
if [ -n "$mismatch" ]; then
  echo "注意：イメージの間で版が違うパッケージがある" >&2
  echo "$mismatch" >&2
fi

if [ "$expired" -gt 0 ]; then
  echo "注意：要らなくなった例外が ${expired} 件残っている（上の注意を参照）" >&2
fi

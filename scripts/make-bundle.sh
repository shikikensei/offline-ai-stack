#!/usr/bin/env bash
# 持ち込み用のバンドルを作る（開発機で実行する。指示書9章）。外部へは通信しない。
#
#   scripts/make-bundle.sh             bundle/ を作る（既にあれば、作らずに止まる）
#   scripts/make-bundle.sh --replace   既にある bundle/ を、新しいものに置き換える
#
# バンドルの中身（約 23 GB）：
#   restore.sh                      復元のスクリプト（scripts/restore.sh と同じ）
#   SHA256SUMS                      全ファイルのハッシュ
#   COMMIT_ID                       作成元のコミット ID
#   components.md                   部品・ライセンス一覧
#   repo.tar                        リポジトリ（評価セットを除く。COMMIT_ID を添える）
#   images/<サービス>.tar            compose.yaml の全イメージ（podman save。docker-archive）
#   images/images.tsv               イメージの台帳（サービス、compose の指定、イメージ ID、ファイル）
#   models.tar                      Ollama のモデルの保存場所（models/）を丸ごと。中に相対リンクがあるので、tar にまとめる
#   tools/podman-compose/           podman-compose 本体と依存の wheel と、ロックファイル
#
# 入れないもの：題材の PDF、評価セット、中間ファイル、DB の中身、トレース、評価結果（別に運ぶ・持ち込み先で作る）。
#
# 作る前に確かめること（1つでも駄目なら、作らずに止まる）：
#   - 作業ツリーに、コミットしていない変更・管理外のファイルが無い（バンドルの中身を、コミット ID で言えるようにする）
#   - compose.override.yaml が無い（持ち込み先だけにあるファイル）
#   - 部品一覧を作り直しても、components.md と同じ。要確認・不適合が無い
#   - podman-compose の wheel が、ロックのハッシュと合う（無ければ scripts/setup-host.sh で取得する）
#   - compose.yaml の全イメージが、この機械にある
#   - ディスクの空きが、見積もりの 1.2 倍以上ある
#
# 前提：サービスが起動していること（部品一覧の作り直しに要る）。
# 終了コード：0＝作った／1＝作れなかった／2＝呼び方の誤り

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

replace=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --replace) replace=1; shift ;;
    *) echo "使い方: scripts/make-bundle.sh [--replace]" >&2; exit 2 ;;
  esac
done

die() { echo "エラー: $*" >&2; exit 1; }

out="bundle"
work="bundle.tmp"
tools_dir="tools/podman-compose"
EVAL_SET=(eval/questions.jsonl eval/questions-review.md)

# ---- 作る前に確かめる ----
echo "== 前提の確認"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "git の履歴が無い（バンドルは開発機で作る）"
dirty="$(git status --porcelain --untracked-files=all)"
[ -z "$dirty" ] || die "コミットしていない変更・管理外のファイルがある。コミットしてから実行する:
${dirty}"
commit="$(git rev-parse HEAD)"
[ ! -e compose.override.yaml ] || die "compose.override.yaml がある（持ち込み先だけにあるはずのファイル）"
if [ -e "$out" ] && [ "$replace" -eq 0 ]; then
  die "${out}/ が既にある。置き換えるなら --replace を付ける"
fi
[ ! -e "$work" ] || die "${work}/ が残っている（前回の作りかけ）。中を確かめて消してから実行する"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

rc=0
scripts/make-components.sh --out "${tmp}/components.md" >"${tmp}/components.log" 2>&1 || rc=$?
[ "$rc" -eq 0 ] || die "部品一覧に要確認か不適合がある（または作れなかった。終了コード ${rc}）:
$(tail -n 5 "${tmp}/components.log")"
cmp -s "${tmp}/components.md" components.md \
  || die "components.md が、いまの状態と違う。scripts/make-components.sh で作り直してコミットする"
echo "部品一覧：いまの状態と同じ。要確認・不適合なし"

python3 scripts/lib/install-podman-compose.py --wheels "${tools_dir}/wheels" --lock "${tools_dir}/requirements.lock" --verify-only \
  || die "podman-compose の wheel が、ロックと合わない（scripts/setup-host.sh で取得する）"

# compose.yaml の全サービスのイメージ（サービス名 <TAB> image: の値）
awk '
  /^services:[ ]*(#.*)?$/ { on = 1; next }
  /^[^ #]/ { on = 0 }
  !on { next }
  /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ { name = $1; sub(/:.*/, "", name); next }
  /^    image:/ && name != "" { v = $2; gsub(/["\047]/, "", v); print name "\t" v }
' compose.yaml >"${tmp}/images.in"
[ -s "${tmp}/images.in" ] || die "compose.yaml からイメージを1件も読めなかった"
n_services="$(awk '/^services:/ { on = 1; next } /^[^ #]/ { on = 0 } on && /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ { n++ } END { print n + 0 }' compose.yaml)"
[ "$n_services" -eq "$(wc -l <"${tmp}/images.in")" ] || die "compose.yaml に、image: の無いサービスがある"

need_kb=0
: >"${tmp}/images.tsv"
while IFS=$'\t' read -r svc ref; do
  name_tag="${ref%@*}"
  id="$(podman image inspect "$ref" --format '{{.Id}}' </dev/null 2>/dev/null | tail -n 1)" || id=""
  [ -n "$id" ] || die "${svc}：イメージがこの機械に無い（${ref}）"
  # 保存は「名称:タグ」で行う。それが、compose の指定（ダイジェストつき）と同じイメージを指していること
  id2="$(podman image inspect "$name_tag" --format '{{.Id}}' </dev/null 2>/dev/null | tail -n 1)" || id2=""
  [ "$id" = "$id2" ] || die "${svc}：${name_tag} が、compose の指定（${ref}）と別のイメージを指している"
  size="$(podman image inspect "$id" --format '{{.Size}}' </dev/null 2>/dev/null | tail -n 1)"
  need_kb=$((need_kb + size / 1024))
  printf '%s\t%s\t%s\timages/%s.tar\n' "$svc" "$ref" "$id" "$svc" >>"${tmp}/images.tsv"
done <"${tmp}/images.in"

[ -d models/blobs ] && [ -d models/manifests ] || die "models/ にモデルが無い"
# models/ には、Ollama が作る相対リンク（manifests-v2 → blobs）がある。外を指すリンクが無いことだけを見る
while IFS= read -r -d '' link; do
  target="$(readlink "$link")"
  case "$target" in
    /*) die "models/ に、絶対パスのリンクがある: ${link}" ;;
  esac
  resolved="$(realpath -m "$(dirname "$link")/${target}")"
  case "$resolved" in
    "${REPO_ROOT}/models/"*) ;;
    *) die "models/ に、models/ の外を指すリンクがある: ${link}" ;;
  esac
done < <(find models -type l -print0)
[ -z "$(find models ! -type f ! -type d ! -type l -print -quit)" ] || die "models/ に、通常のファイル・ディレクトリ・リンクでないものがある"
models_kb="$(du -sk models | awk '{ print $1 }')"
need_kb=$((need_kb + models_kb + 10240))
avail_kb="$(df -Pk . | awk 'NR == 2 { print $4 }')"
echo "見積もり：約 $((need_kb / 1024 / 1024)) GB（イメージ $(wc -l <"${tmp}/images.tsv") 個、モデル $((models_kb / 1024 / 1024)) GB）。空き：$((avail_kb / 1024 / 1024)) GB"
[ "$avail_kb" -ge $((need_kb * 12 / 10)) ] || die "ディスクの空きが足りない（見積もりの 1.2 倍が要る）"

# ---- 作る（作りかけは bundle.tmp/。最後に bundle/ に置き換える） ----
started="$(date +%s)"
mkdir -p "${work}/images" "${work}/${tools_dir}"

echo "== イメージを保存する"
while IFS=$'\t' read -r svc ref id file; do
  echo "-- ${svc}: ${ref%@*}"
  podman save --quiet --format docker-archive --output "${work}/${file}" "${ref%@*}" </dev/null
done <"${tmp}/images.tsv"
cp "${tmp}/images.tsv" "${work}/images/images.tsv"

echo "== モデルをまとめる（models.tar）"
tar --create --file "${work}/models.tar" --owner=0 --group=0 --numeric-owner models

echo "== podman-compose の wheel"
cp -a "${tools_dir}/wheels" "${work}/${tools_dir}/wheels"
cp "${tools_dir}/requirements.lock" "${work}/${tools_dir}/requirements.lock"

echo "== リポジトリ"
printf '%s\n' "$commit" >"${work}/COMMIT_ID"
exclude=()
for f in "${EVAL_SET[@]}"; do exclude+=(":(exclude)${f}"); done
git archive --format=tar --output "${work}/repo.tar" "$commit" -- . "${exclude[@]}"
# 作成元のコミット ID を、リポジトリの直下にも添える（git の履歴が無い持ち込み先で、scripts/eval.sh が読む）
tar --append --file "${work}/repo.tar" --owner=0 --group=0 --mode=0644 -C "$work" COMMIT_ID
cp components.md "${work}/components.md"
cp scripts/restore.sh "${work}/restore.sh"
chmod 755 "${work}/restore.sh"

echo "== SHA256SUMS"
[ -z "$(find "$work" ! -type f ! -type d -print -quit)" ] || die "バンドルに、通常のファイルでないものが入った"
( cd "$work" && find . -type f ! -path ./SHA256SUMS -print0 | LC_ALL=C sort -z | xargs -0 sha256sum >SHA256SUMS )

if [ -e "$out" ]; then
  rm -rf -- "$out"
fi
mv "$work" "$out"

echo
echo "作った: ${out}/（$(du -sh "$out" | awk '{ print $1 }')、$(wc -l <"${out}/SHA256SUMS") ファイル、$(( $(date +%s) - started )) 秒）"
echo "作成元のコミット: ${commit}"
du -sh "${out}/images" "${out}/models.tar" "${out}/repo.tar" "${out}/${tools_dir}" | sed 's/^/  /'
echo "確かめる: scripts/verify.sh step8"

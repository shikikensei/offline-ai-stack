#!/usr/bin/env bash
# バンドルから復元する（持ち込み先で実行する。外部へは通信しない）。
#
#   bash <バンドル>/restore.sh --dest <復元先>      復元する（例: --dest ~/offline-ai-stack）
#   bash <バンドル>/restore.sh --check-only         バンドルの中身を SHA256SUMS と照らすだけ（何も書かない）
#   scripts/restore.sh --bundle <バンドル> ...      リポジトリの中から呼ぶとき（バンドルの場所を渡す）
#
# やること（上から順。どこかで失敗したら、そこで止まる）：
#   1. バンドルの全ファイルを SHA256SUMS と照らす。1つでも違う・足りない・載っていないファイルがあれば、何も書かずに止まる
#   2. リポジトリ（repo.tar）を復元先に展開する。復元先が既にあって空でなければ、上書きせずに止まる
#   3. イメージを読み込み、イメージ ID を台帳（images/images.tsv）と照らす。
#      レジストリから取得したイメージは、保存・読み込みでダイジェストが引き継がれないので、
#      復元先に compose.override.yaml（タグだけで指す）を書く。compose.yaml は変えない
#   4. モデル（models.tar）を復元先の models/ に展開する
#   5. podman-compose を wheel から導入する（pip は使わない）
#   6. ~/.bashrc に、podman compose の実体を podman-compose に固定する1行を足す（既にあれば何もしない）
#
# 前提：podman、python3、sha256sum、tar（前提ソフトと、Ubuntu に最初から入っているもの）。
# このファイルは、バンドルの直下と、リポジトリの scripts/ の両方に同じものがある。
#
# 終了コード：0＝成功／1＝照合や復元の失敗／2＝呼び方の誤り

set -euo pipefail

usage() {
  {
    [ -n "${1:-}" ] && echo "$1"
    echo "使い方: bash restore.sh --dest <復元先> ／ bash restore.sh --check-only   （--bundle <バンドル> で場所を渡せる）"
  } >&2
  exit 2
}

bundle=""
dest=""
check_only=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --bundle)     [ "$#" -ge 2 ] || usage "--bundle のあとに場所が無い"; bundle="$2"; shift 2 ;;
    --dest)       [ "$#" -ge 2 ] || usage "--dest のあとに復元先が無い"; dest="$2"; shift 2 ;;
    --check-only) check_only=1; shift ;;
    *) usage "知らない引数: $1" ;;
  esac
done

if [ -z "$bundle" ]; then
  bundle="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  [ -f "${bundle}/SHA256SUMS" ] || usage "このファイルの隣に SHA256SUMS が無い。--bundle でバンドルの場所を渡す"
fi
[ -d "$bundle" ] || { echo "エラー: バンドルが無い: ${bundle}" >&2; exit 1; }
bundle="$(cd "$bundle" && pwd)"
[ "$check_only" -eq 1 ] || [ -n "$dest" ] || usage "--dest か --check-only のどちらかが要る"

die() { echo "エラー: $*" >&2; exit 1; }

for tool in sha256sum tar find sort python3; do
  command -v "$tool" >/dev/null 2>&1 || die "${tool} が見つからない"
done

# 照合に使う一時ファイルの置き場（終わったら、途中で止まっても消す）
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

# ---- 1. 照合 ----
check_bundle() {
  local sums="${bundle}/SHA256SUMS" rc
  [ -s "$sums" ] || die "SHA256SUMS が無い（または空）: ${sums}"

  # 載っているパス（バンドルの外を指すものは拒否する）
  if ! awk '
      length($1) != 64 || $1 ~ /[^0-9a-f]/ || substr($0, 65, 2) != "  " || length($0) < 67 { print "読めない行: " NR; bad = 1; next }
      {
        p = substr($0, 67); sub(/^\.\//, "", p)
        if (p ~ /^\// || p ~ /(^|\/)\.\.(\/|$)/) { print "バンドルの外を指すパス: " NR " 行目"; bad = 1; next }
        print p > out
      }
      END { exit bad }
    ' out="${tmp}/listed.raw" "$sums" >"${tmp}/awk.out" 2>&1; then
    die "SHA256SUMS を読めない（$(head -n 3 "${tmp}/awk.out" | tr '\n' ' ')）"
  fi
  LC_ALL=C sort "${tmp}/listed.raw" >"${tmp}/listed"
  [ -z "$(LC_ALL=C uniq -d "${tmp}/listed")" ] || die "SHA256SUMS に同じパスが2回ある"

  # 実際にあるもの（通常のファイルだけのはず）
  if [ -n "$(cd "$bundle" && find . ! -type f ! -type d -print -quit)" ]; then
    die "バンドルに、通常のファイルでもディレクトリでもないものがある（リンクなど）"
  fi
  ( cd "$bundle" && find . -type f ! -path ./SHA256SUMS -print | sed 's|^\./||' | LC_ALL=C sort ) >"${tmp}/actual"

  if ! diff "${tmp}/listed" "${tmp}/actual" >"${tmp}/diff"; then
    echo "エラー: バンドルの中身が SHA256SUMS の一覧と違う" >&2
    grep '^<' "${tmp}/diff" | head -n 5 | sed 's/^< /  無いファイル: /' >&2
    grep '^>' "${tmp}/diff" | head -n 5 | sed 's/^> /  載っていないファイル: /' >&2
    exit 1
  fi

  echo "照合中（全 $(wc -l <"${tmp}/listed") ファイル。大きいバンドルでは数分かかる）..."
  rc=0
  ( cd "$bundle" && sha256sum --check --quiet --strict SHA256SUMS ) >"${tmp}/sha.out" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "エラー: SHA256SUMS と一致しないファイルがある" >&2
    head -n 5 "${tmp}/sha.out" >&2
    exit 1
  fi
  echo "照合：すべて一致した"
}

check_bundle
[ "$check_only" -eq 0 ] || exit 0

# ---- 復元の前に確かめること（ここまで、何も書いていない） ----
command -v podman >/dev/null 2>&1 || die "podman が見つからない（前提ソフト）"
for f in repo.tar models.tar COMMIT_ID components.md images/images.tsv tools/podman-compose/requirements.lock; do
  [ -f "${bundle}/${f}" ] || die "バンドルに ${f} が無い"
done
[ -d "${bundle}/tools/podman-compose/wheels" ] || die "バンドルに tools/podman-compose/wheels/ が無い"
python3 - "${bundle}/tools/podman-compose" <<'PY' || die "この機械の python3 で使える wheel がバンドルに無い"
import os, sys
cp = "cp%d%d" % sys.version_info[:2]
names = os.listdir(os.path.join(sys.argv[1], "wheels"))
bad = [n for n in names if n.endswith(".whl") and "-py3-none-any" not in n and ("-%s-" % cp) not in n]
if bad:
    print("python3 は %d.%d。合わない wheel: %s" % (sys.version_info[0], sys.version_info[1], ", ".join(bad)), file=sys.stderr)
    sys.exit(1)
PY

case "$dest" in
  /*) ;;
  *) dest="$(pwd)/${dest}" ;;
esac
if [ -e "$dest" ]; then
  [ -d "$dest" ] || die "復元先がディレクトリではない: ${dest}"
  [ -z "$(ls -A "$dest")" ] || die "復元先が空ではない。上書きしない: ${dest}"
fi
case "${dest}/" in
  "${bundle}/"*) die "復元先がバンドルの中にある: ${dest}" ;;
esac

# ---- 2. リポジトリ ----
echo "== リポジトリを展開する: ${dest}"
mkdir -p "$dest"
tar -xf "${bundle}/repo.tar" -C "$dest"
[ -f "${dest}/compose.yaml" ] && [ -f "${dest}/scripts/lib/install-podman-compose.py" ] \
  || die "展開したリポジトリに、あるはずのファイルが無い"
echo "作成元のコミット: $(head -n 1 "${dest}/COMMIT_ID")"

# ---- 3. イメージ ----
echo "== イメージを読み込む"
override="${dest}/compose.override.yaml"
override_body=""
while IFS=$'\t' read -r svc ref image_id file; do
  case "$svc" in ''|'#'*) continue ;; esac
  [ -n "$ref" ] && [ -n "$image_id" ] && [ -n "$file" ] || die "台帳の行を読めない: ${svc}"
  name_tag="${ref%@*}"
  echo "-- ${svc}: ${name_tag}"
  podman load --quiet --input "${bundle}/${file}" </dev/null >/dev/null || die "${svc}：読み込みに失敗した（${file}）"
  got="$(podman image inspect "$name_tag" --format '{{.Id}}' </dev/null 2>/dev/null | tail -n 1)" || got=""
  [ "$got" = "$image_id" ] || die "${svc}：読み込んだイメージの ID が台帳と違う（台帳 ${image_id:0:12}、実際 ${got:0:12}）"
  if [ "$ref" != "$name_tag" ]; then
    override_body="${override_body}  ${svc}:
    image: ${name_tag}
"
  fi
done <"${bundle}/images/images.tsv"

if [ -n "$override_body" ]; then
  {
    echo "# restore.sh が書いたファイル（持ち込み先だけにある。リポジトリには入れない）。"
    echo "# compose.yaml は、レジストリから取得したイメージをタグとダイジェストで指す。保存・読み込みのあとは、"
    echo "# ダイジェストが引き継がれず、その指定では見つからない。ここで、タグだけの指定に置き換える。"
    echo "# 中身が同じであることは、restore.sh が、イメージ ID を台帳（バンドルの images/images.tsv）と照らして確かめた。"
    echo "services:"
    printf '%s' "$override_body"
  } >"$override"
  echo "書いた: ${override}"
fi

# ---- 4. モデル ----
echo "== モデルを展開する: ${dest}/models（大きいので、数分かかる）"
[ ! -e "${dest}/models" ] || die "復元先に models/ が既にある"
# models.tar の中が models/ の下だけであること（外へ展開させない）
if tar -tf "${bundle}/models.tar" | grep -qvE '^models(/|$)' || tar -tf "${bundle}/models.tar" | grep -qE '(^|/)\.\.(/|$)'; then
  die "models.tar に、models/ の外のパスがある"
fi
tar -xf "${bundle}/models.tar" -C "$dest"
[ -d "${dest}/models/blobs" ] || die "展開した models/ に blobs/ が無い"

# ---- 5. podman-compose ----
echo "== podman-compose を導入する"
python3 "${dest}/scripts/lib/install-podman-compose.py" \
  --wheels "${bundle}/tools/podman-compose/wheels" \
  --lock "${bundle}/tools/podman-compose/requirements.lock"

# ---- 6. ~/.bashrc ----
echo "== ~/.bashrc"
# 値は scripts/lib/env.sh と同じにする（${HOME} は展開せずに書く）。scripts/setup-host.sh と同じ行
bashrc_line='export PODMAN_COMPOSE_PROVIDER="${HOME}/.local/bin/podman-compose"'
if grep -qF "${bashrc_line}" "${HOME}/.bashrc" 2>/dev/null; then
  echo "追記済み（何もしない）"
else
  {
    echo
    echo "# offline-ai-stack: podman compose の実体を podman-compose に固定する"
    echo "${bashrc_line}"
  } >>"${HOME}/.bashrc"
  echo "追記した。開いているシェルには 'source ~/.bashrc' で反映する。"
fi

cat <<EOF

復元が終わった。続きは ${dest}/docs/持ち込み手順書.md のとおり：
  1. 題材の PDF を ${dest}/corpus/ に、評価セットを ${dest}/eval/ に置く（バンドルには入っていない）
  2. cd ${dest} && source ~/.bashrc && podman compose up -d
  3. scripts/ingest.sh extract && scripts/ingest.sh load
  4. scripts/eval.sh run
  5. scripts/verify.sh step1 step2 step3 step4 step5
EOF

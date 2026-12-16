#!/usr/bin/env bash
# 指示書13章の受け入れ条件を確かめ、検査1件につき1行で ○× を表示する。
#
#   scripts/verify.sh step1          ステップ1だけ
#   scripts/verify.sh step1 step2    複数のステップ
#   scripts/verify.sh all            実装済みの全ステップ
#
# どの呼び方でも、常時検査（13.3 の 0-1〜0-6）を最初に実行する。
# × が1件も無いときだけ終了コード0。× があれば1。呼び方の誤りは2。
# 前提：scripts/up.sh（または podman compose up -d）でサービスが起動していること。
# ホスト側で使う道具：bash、awk、grep、find、curl、python3、podman（git は 0-1・0-2 だけ）。

set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

IMPLEMENTED_STEPS=(step1)          # all で実行するステップ。ステップを実装したら足す
WEBUI_HOST_ADDR="127.0.0.1:3000"   # compose.yaml の open-webui の公開先
COMPOSE_PROJECT="$(awk '$1 == "name:" { print $2; exit }' compose.yaml)"

ok_count=0
ng_count=0
na_count=0

# 表示は1件1行。理由が複数行でも「、」でつないで1行にする。
one_line() { printf '%s' "$1" | tr -s '\n' '\n' | sed '/^[[:space:]]*$/d' | paste -sd '\t' - | sed 's/\t/、/g'; }

ok() { printf '○ %s %s\n' "$1" "$2"; ok_count=$((ok_count + 1)); }
ng() { printf '× %s %s：%s\n' "$1" "$2" "$(one_line "${3:-理由不明}")"; ng_count=$((ng_count + 1)); }
na() { printf -- '－ %s 対象外（%s）\n' "$1" "$2"; na_count=$((na_count + 1)); }

# 条件が成り立つまで最大 $1 秒待つ（起動直後に実行しても、立ち上がり待ちで × にしないため）
wait_for() {
  local limit="$1" waited=0
  shift
  until "$@"; do
    [ "$waited" -ge "$limit" ] && return 1
    sleep 2
    waited=$((waited + 2))
  done
}

# 内部ネットワーク上のURLに open-webui コンテナから GET し、HTTPステータスを表示する。
# （ollama と weaviate はホストにポートを公開していないので、ホストからは届かない）
http_status_internal() {
  podman exec open-webui python3 -c '
import sys, urllib.request, urllib.error
try:
    print(urllib.request.urlopen(sys.argv[1], timeout=10).status)
except urllib.error.HTTPError as e:
    print(e.code)
except Exception as e:
    print("error:", e)
' "$1" 2>&1
}

weaviate_ready() {
  [ "$(http_status_internal http://weaviate:8080/v1/.well-known/ready)" = "200" ]
}

webui_status_from_host() {
  curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${WEBUI_HOST_ADDR}/" 2>/dev/null
}

webui_responds() {
  [ "$(webui_status_from_host)" = "200" ]
}

# モデル名にタグが無ければ :latest を補う（ollama list / ollama ps の表示に合わせる）
with_tag() {
  case "$1" in
    *:*) printf '%s' "$1" ;;
    *)   printf '%s:latest' "$1" ;;
  esac
}

# compose.yaml の services: 直下のキー（サービス名）を1行に1つ表示する
compose_services() {
  awk '
    /^services:[ ]*(#.*)?$/ { on = 1; next }
    /^[^ #]/ { on = 0 }
    on && /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ { s = $1; sub(/:.*/, "", s); print s }
  ' compose.yaml
}

# 0-3、0-5、0-6 が調べるファイル（コード、依存の定義、ロックファイル、compose、スクリプト、プロンプト）を
# NUL 区切りで列挙する。文書（docs/、直下の *.md）、評価セット、題材、実行時のデータは除く。
# git を使わないので、持ち込み先でも同じ結果になる。
target_files() {
  find . \
    \( -path ./.git -o -path ./.claude -o -path ./docs -o -path ./eval -o -path ./corpus \
       -o -path ./work -o -path ./data -o -path ./traces -o -path ./models -o -path ./bundle \
       -o -name .venv -o -name __pycache__ \) -prune \
    -o -type f ! -regex '\./[^/]*\.md' -print0
}

has_git_history() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1
}

always() {
  local out paths bad m img n

  echo "== 常時検査（13.3） =="

  # 0-1 保護ファイルに未コミットの変更が無い
  if ! has_git_history; then
    na 0-1 "git の履歴が無い"
  else
    paths="$(python3 -c '
import json, re
deny = json.load(open(".claude/settings.json")).get("permissions", {}).get("deny", [])
for rule in deny:
    m = re.fullmatch(r"Edit\(/(.+)\)", rule)
    if m:
        print(m.group(1))
' 2>&1)" || paths=""
    if [ -z "$paths" ]; then
      ng 0-1 "保護ファイルに未コミットの変更が無い" ".claude/settings.json の deny から Edit(...) を1件も読めなかった"
    else
      n="$(printf '%s\n' "$paths" | wc -l)"
      # shellcheck disable=SC2086
      if ! out="$(printf '%s\n' "$paths" | tr '\n' '\0' | xargs -0 git status --porcelain -- 2>&1)"; then
        ng 0-1 "保護ファイルに未コミットの変更が無い" "git status が失敗した: ${out}"
      elif [ -n "$out" ]; then
        ng 0-1 "保護ファイルに未コミットの変更が無い" "$out"
      else
        ok 0-1 "保護ファイルに未コミットの変更が無い（${n} ファイル）"
      fi
    fi
  fi

  # 0-2 コミットしてはいけないものが git の管理下に無い
  if ! has_git_history; then
    na 0-2 "git の履歴が無い"
  else
    if ! out="$(git ls-files -- corpus work data traces eval/results models bundle ':(icase)*.pdf' ':(exclude)corpus/manifest.yaml' 2>&1)"; then
      ng 0-2 "題材・中間ファイル・DB・トレース・評価結果・モデル・バンドルが git の管理下に無い" "git ls-files が失敗した: ${out}"
    elif [ -n "$out" ]; then
      ng 0-2 "題材・中間ファイル・DB・トレース・評価結果・モデル・バンドルが git の管理下に無い" "$out"
    else
      ok 0-2 "題材・中間ファイル・DB・トレース・評価結果・モデル・バンドルが git の管理下に無い"
    fi
  fi

  # 0-3 禁止ライブラリが、コード、依存の定義、ロックファイルに無い
  #     パターンは、このファイル自身に掛からないよう分けて書く。
  local banned='py''mupdf|(import|from)[[:space:]]+fi''tz'
  out="$(target_files | xargs -0 -r grep -IliE -- "$banned" 2>/dev/null)"
  if [ -n "$out" ]; then
    ng 0-3 "禁止ライブラリがコード・依存の定義・ロックファイルに無い" "$out"
  else
    ok 0-3 "禁止ライブラリがコード・依存の定義・ロックファイルに無い"
  fi

  # 0-4 compose.yaml のイメージが、すべてタグとダイジェストで固定されている
  n=0
  bad=()
  while read -r img; do
    [ -z "$img" ] && continue
    n=$((n + 1))
    printf '%s' "$img" | grep -Eq '^[^@[:space:]]+:[A-Za-z0-9_][A-Za-z0-9_.-]*@sha256:[0-9a-f]{64}$' || bad+=("$img")
  done < <(awk '$1 == "image:" { print $2 }' compose.yaml)
  if [ "$n" -eq 0 ]; then
    ng 0-4 "compose.yaml のイメージがタグとダイジェストで固定されている" "image: の行を1件も読めなかった"
  elif [ "${#bad[@]}" -gt 0 ]; then
    ng 0-4 "compose.yaml のイメージがタグとダイジェストで固定されている" "$(printf '%s\n' "${bad[@]}")"
  else
    ok 0-4 "compose.yaml のイメージがタグとダイジェストで固定されている（${n} 件）"
  fi

  # 0-5 config.yaml のモデル名が、コード、compose、スクリプトに直書きされていない
  bad=()
  for m in "$(cfg_get llm model)" "$(cfg_get embedding model)"; do
    if [ -z "$m" ]; then
      bad+=("config.yaml からモデル名を読めなかった")
      continue
    fi
    out="$(target_files | xargs -0 -r grep -IlF -- "$m" 2>/dev/null | grep -vx './config.yaml')"
    [ -n "$out" ] && bad+=("${m} → $(one_line "$out")")
  done
  if [ "${#bad[@]}" -gt 0 ]; then
    ng 0-5 "config.yaml のモデル名がコード・compose・スクリプトに直書きされていない" "$(printf '%s\n' "${bad[@]}")"
  else
    ok 0-5 "config.yaml のモデル名がコード・compose・スクリプトに直書きされていない"
  fi

  # 0-6 評価セットの質問文が、コード、プロンプト、スクリプトに含まれていない
  #     質問文は実行時に読む（このファイルには写さない）。見つけたときは質問のIDとファイル名だけを表示する。
  out="$(target_files | python3 -c '
import json, re, sys

def squeeze(s):
    return re.sub(r"\s+", "", s)

try:
    questions = []
    with open(sys.argv[1], encoding="utf-8") as f:
        for line in f:
            if line.strip():
                d = json.loads(line)
                questions.append((d["id"], squeeze(d["question"])))
    if not questions or any(not q for _, q in questions):
        raise ValueError("質問文を読めなかった")
except Exception as e:
    print("error: %s: %s" % (sys.argv[1], e))
    sys.exit(2)

hits = []
for path in sys.stdin.buffer.read().split(b"\0"):
    if not path:
        continue
    try:
        with open(path, encoding="utf-8", errors="ignore") as f:
            text = squeeze(f.read())
    except OSError as e:
        print("error: %s: %s" % (path.decode(errors="replace"), e))
        sys.exit(2)
    for qid, q in questions:
        if q in text:
            hits.append("%s が %s にある" % (qid, path.decode(errors="replace")))
print("\n".join(hits) if hits else "none:%d" % len(questions))
sys.exit(1 if hits else 0)
' eval/questions.jsonl 2>&1)"
  case "$out" in
    none:*) ok 0-6 "評価セットの質問文がコード・プロンプト・スクリプトに含まれていない（${out#none:} 問）" ;;
    *)      ng 0-6 "評価セットの質問文がコード・プロンプト・スクリプトに含まれていない" "$out" ;;
  esac
}

step1() {
  local llm emb ctx out line s m c vram

  llm="$(with_tag "$(cfg_get llm model)")"
  emb="$(with_tag "$(cfg_get embedding model)")"
  ctx="$(cfg_get llm context_length)"

  echo "== ステップ1：骨組み（完了条件1） =="

  # 1-1 compose にある常駐サービスが、すべて起動している
  #     サービス名は compose.yaml から読む。1件も読めなければ ×。
  local services=() not_running=() states
  while read -r s; do
    [ -n "$s" ] && services+=("$s")
  done < <(compose_services)
  states="$(podman ps -a --filter "label=io.podman.compose.project=${COMPOSE_PROJECT}" \
    --format '{{index .Labels "io.podman.compose.service"}} {{.State}}' 2>/dev/null)"
  for s in "${services[@]}"; do
    printf '%s\n' "$states" | awk -v s="$s" '$1 == s && $2 == "running" { found = 1 } END { exit !found }' || not_running+=("$s")
  done
  if [ "${#services[@]}" -eq 0 ]; then
    ng 1-1 "compose にある常駐サービスがすべて起動している" "compose.yaml からサービスを1件も読めなかった"
  elif [ "${#not_running[@]}" -gt 0 ]; then
    ng 1-1 "compose にある常駐サービスがすべて起動している" "起動していない: ${not_running[*]}"
  else
    ok 1-1 "compose にある常駐サービスがすべて起動している（${services[*]}）"
  fi

  # 1-2 ollama コンテナ内でGPUが見える
  if out="$(podman exec ollama nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>&1)" && [ -n "$out" ]; then
    ok 1-2 "ollama コンテナ内でGPUが見える（$(one_line "$out")）"
  else
    ng 1-2 "ollama コンテナ内でGPUが見える" "$out"
  fi

  # 1-3 config.yaml の2モデルが取得済み
  out="$(podman exec ollama ollama list 2>&1)"
  local missing=()
  for m in "$llm" "$emb"; do
    printf '%s\n' "$out" | awk -v m="$m" '$1 == m { found = 1 } END { exit !found }' || missing+=("$m")
  done
  if [ "${#missing[@]}" -eq 0 ]; then
    ok 1-3 "config.yaml の2モデルが取得済み（${llm}、${emb}）"
  else
    ng 1-3 "config.yaml の2モデルが取得済み" "見つからない: ${missing[*]}"
  fi

  # 1-4 2モデルが同時にGPUに載り、LLMの文脈長が config.yaml の値になっている
  #     両方を読み込ませてから ollama ps を見る。両方が並んでいて、どちらも 100% GPU で、
  #     LLM の文脈長が config.yaml の値どおりであること。
  podman exec ollama ollama run "$llm" "" >/dev/null 2>&1
  podman exec ollama ollama run "$emb" "テスト" >/dev/null 2>&1
  out="$(podman exec ollama ollama ps 2>&1)"
  local problems=()
  for m in "$llm" "$emb"; do
    line="$(printf '%s\n' "$out" | awk -v m="$m" '$1 == m')"
    if [ -z "$line" ]; then
      problems+=("${m} が読み込まれていない")
    elif ! printf '%s' "$line" | grep -q '100% GPU'; then
      problems+=("${m} が 100% GPU ではない")
    fi
  done
  line="$(printf '%s\n' "$out" | awk -v m="$llm" '$1 == m')"
  if [ -n "$line" ] && ! printf '%s' "$line" | grep -Eq "GPU +${ctx} "; then
    problems+=("${llm} の文脈長が ${ctx} ではない")
  fi
  if [ "${#problems[@]}" -eq 0 ]; then
    vram="$(podman exec ollama nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>/dev/null | sed 's/, / \/ /')"
    ok 1-4 "2モデルが同時にGPUに載り、LLMの文脈長が config.yaml の値になっている（どちらも 100% GPU、文脈長 ${ctx}、VRAM使用量 $(one_line "$vram")）"
  else
    ng 1-4 "2モデルが同時にGPUに載り、LLMの文脈長が config.yaml の値になっている" "$(printf '%s\n' "${problems[@]}")"
  fi

  # 1-5 Weaviate が準備完了を返す（内部ネットワーク経由で確かめる）
  if wait_for 60 weaviate_ready; then
    ok 1-5 "Weaviate が準備完了を返す（/v1/.well-known/ready が 200）"
  else
    ng 1-5 "Weaviate が準備完了を返す" "$(http_status_internal http://weaviate:8080/v1/.well-known/ready)"
  fi

  # 1-6 ホストに公開されているポートが open-webui の 127.0.0.1 の1件だけで、ホストから応答がある
  #     compose に属する全コンテナの公開ポートを列挙し、想定の1件だけであることを見る。
  local published expected
  expected="open-webui: 8080/tcp -> ${WEBUI_HOST_ADDR}"
  published="$(
    podman ps -a --filter "label=io.podman.compose.project=${COMPOSE_PROJECT}" --format '{{.Names}}' 2>/dev/null \
      | sort \
      | while read -r c; do podman port "$c" 2>&1 | sed "s|^|${c}: |"; done
  )"
  problems=()
  if [ "$published" != "$expected" ]; then
    problems+=("公開ポートが想定と違う（想定: ${expected}）")
    problems+=("実際: ${published:-公開ポートなし}")
  fi
  if ! wait_for 60 webui_responds; then
    problems+=("ホストから http://${WEBUI_HOST_ADDR}/ に届かない（HTTP $(webui_status_from_host)）")
  fi
  if [ "${#problems[@]}" -eq 0 ]; then
    ok 1-6 "公開ポートは open-webui の ${WEBUI_HOST_ADDR} の1件だけで、ホストから応答がある"
  else
    ng 1-6 "公開ポートは open-webui の 127.0.0.1 の1件だけで、ホストから応答がある" "$(printf '%s\n' "${problems[@]}")"
  fi
}

usage() {
  {
    [ -n "${1:-}" ] && echo "$1"
    echo "使い方: scripts/verify.sh <ステップ>...   例: scripts/verify.sh step1 ／ scripts/verify.sh all"
    echo "実装済みのステップ: ${IMPLEMENTED_STEPS[*]}"
  } >&2
  exit 2
}

# 引数をすべて確かめてから実行する（未実装のステップを、黙って飛ばして成功扱いにしない）
[ "$#" -eq 0 ] && usage
steps=()
add_step() {
  local s
  for s in "${steps[@]}"; do [ "$s" = "$1" ] && return; done
  steps+=("$1")
}
for arg in "$@"; do
  if [ "$arg" = "all" ]; then
    for s in "${IMPLEMENTED_STEPS[@]}"; do add_step "$s"; done
    continue
  fi
  found=0
  for s in "${IMPLEMENTED_STEPS[@]}"; do [ "$s" = "$arg" ] && found=1; done
  [ "$found" -eq 1 ] || usage "「${arg}」は実装済みのステップではない"
  add_step "$arg"
done

always
for s in "${steps[@]}"; do
  echo
  "$s"
done

echo
echo "結果：○ ${ok_count}　× ${ng_count}　－ ${na_count}"
[ "$ng_count" -eq 0 ]

#!/usr/bin/env bash
# 完了条件を順に確かめ、項目ごとに ○× を表示する。
#
#   scripts/verify.sh step1    ステップ1（骨組み）の完了を判定する
#
# すべて ○ なら終了コード0、1つでも × なら終了コード1。
# 前提：scripts/up.sh（または podman compose up -d）でサービスが起動していること。

set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

SERVICES=(ollama weaviate open-webui)
WEBUI_HOST_ADDR="127.0.0.1:3000"   # compose.yaml の open-webui の公開先
COMPOSE_PROJECT="$(awk '$1 == "name:" { print $2; exit }' compose.yaml)"

fail_count=0

ok() { printf '○ %s\n' "$1"; }
ng() {
  printf '× %s\n' "$1"
  [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'
  fail_count=$((fail_count + 1))
}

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

step1() {
  local llm emb ctx out line s m c

  llm="$(with_tag "$(cfg_get llm model)")"
  emb="$(with_tag "$(cfg_get embedding model)")"
  ctx="$(cfg_get llm context_length)"

  echo "== ステップ1：骨組み（完了条件1） =="

  # 1. 全サービスの起動
  local not_running=()
  for s in "${SERVICES[@]}"; do
    [ "$(podman container inspect --format '{{.State.Status}}' "$s" 2>/dev/null)" = "running" ] || not_running+=("$s")
  done
  if [ "${#not_running[@]}" -eq 0 ]; then
    ok "1. 全サービスが起動している（${SERVICES[*]}）"
  else
    ng "1. 全サービスが起動している" "起動していない: ${not_running[*]}"
  fi

  # 2. ollama コンテナ内でGPUが見える
  if out="$(podman exec ollama nvidia-smi --query-gpu=name,memory.total --format=csv,noheader 2>&1)" && [ -n "$out" ]; then
    ok "2. ollama コンテナ内でGPUが見える（${out}）"
  else
    ng "2. ollama コンテナ内でGPUが見える" "$out"
  fi

  # 3. モデル2つが取得済み
  out="$(podman exec ollama ollama list 2>&1)"
  local missing=()
  for m in "$llm" "$emb"; do
    printf '%s\n' "$out" | awk -v m="$m" '$1 == m { found = 1 } END { exit !found }' || missing+=("$m")
  done
  if [ "${#missing[@]}" -eq 0 ]; then
    ok "3. モデルが取得済み（${llm}、${emb}）"
    printf '%s\n' "$out" | sed 's/^/    /'
  else
    ng "3. モデルが取得済み" "見つからない: ${missing[*]}"$'\n'"$out"
  fi

  # 4. 2つが同時にVRAMに載る
  #    両方を読み込ませてから ollama ps を見る。両方が並んでいて、どちらも 100% GPU で、
  #    LLM の文脈長が config.yaml の値どおりであること。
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
    ok "4. 2モデルが同時にVRAMに載る（どちらも 100% GPU、${llm} の文脈長 ${ctx}）"
    printf '%s\n' "$out" | sed 's/^/    /'
    podman exec ollama nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>/dev/null | sed 's/^/    VRAM使用量: /'
  else
    ng "4. 2モデルが同時にVRAMに載る" "$(printf '%s\n' "${problems[@]}")"$'\n'"$out"
  fi

  # 5. Weaviate の準備完了（内部ネットワーク経由で確かめる）
  if wait_for 60 weaviate_ready; then
    ok "5. Weaviate が準備完了（/v1/.well-known/ready が 200）"
  else
    ng "5. Weaviate が準備完了" "$(http_status_internal http://weaviate:8080/v1/.well-known/ready)"
  fi

  # 6. ホストに公開されているポートが open-webui の localhost だけ
  #    compose に属する全コンテナの公開ポートを列挙し、想定の1件だけであることを見る。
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
    ok "6. 公開ポートは open-webui の ${WEBUI_HOST_ADDR} だけで、ホストから応答がある"
  else
    ng "6. 公開ポートは open-webui の localhost だけ" "$(printf '%s\n' "${problems[@]}")"
  fi
}

case "${1:-}" in
  step1) step1 ;;
  *)
    echo "使い方: scripts/verify.sh step1" >&2
    exit 2
    ;;
esac

echo
if [ "$fail_count" -eq 0 ]; then
  echo "結果: すべて ○"
  exit 0
else
  echo "結果: × が ${fail_count} 件"
  exit 1
fi

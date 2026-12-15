#!/usr/bin/env bash
# config.yaml にある LLM と埋め込みモデルを取得し、./models に保存する。
#
# ネットワーク接続が要る（合計 約9GB）。外部へ出るのはこのスクリプトの間だけ。
#
# 仕組み：compose とは別の一時コンテナを起動して取得する。
#   - イメージは compose.yaml の ollama と同じもの（同じダイジェスト）
#   - ネットワークは podman の既定（外へ出られる）。内部専用の rag-internal には載せない
#   - 取得が終わるとコンテナは消える。compose 側の ollama は外に出ない
#
# 持ち込み先では使わない（./models はバンドルから復元する）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

llm="$(cfg_get llm model)"
emb="$(cfg_get embedding model)"
image="$(awk '$1 == "image:" && $2 ~ /ollama\/ollama/ { print $2; exit }' compose.yaml)"

if [ -z "$llm" ] || [ -z "$emb" ] || [ -z "$image" ]; then
  echo "config.yaml または compose.yaml から値を読めなかった（llm=${llm} emb=${emb} image=${image}）" >&2
  exit 1
fi

mkdir -p models

echo "イメージ: ${image}"
echo "取得するモデル: ${llm} ${emb}"
echo

podman run --rm \
  --name ollama-pull \
  -v "${REPO_ROOT}/models:/models" \
  -e OLLAMA_MODELS=/models \
  -e OLLAMA_HOST=127.0.0.1:11434 \
  --entrypoint /bin/sh \
  "${image}" -c '
    ollama serve >/tmp/serve.log 2>&1 &
    i=0
    until ollama list >/dev/null 2>&1; do
      i=$((i + 1))
      if [ "$i" -gt 60 ]; then echo "ollama serve が起動しない" >&2; cat /tmp/serve.log >&2; exit 1; fi
      sleep 1
    done
    for m in "$@"; do
      echo "== ${m} =="
      ollama pull "${m}" || exit 1
    done
    echo
    ollama list
  ' sh "${llm}" "${emb}"

echo
echo "取得完了。compose 側の ollama が起動していれば、次で見えることを確認できる:"
echo "  podman exec ollama ollama list"

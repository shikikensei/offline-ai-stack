#!/usr/bin/env bash
# 自作コードの単体テストを実行する（tests/ の下の全部。標準の unittest）。
#
#   scripts/test.sh                 全部
#   scripts/test.sh -k refusal      名前に refusal を含むテストだけ（引数は unittest にそのまま渡る）
#
# - eval のイメージの中で動かす（テストが使うライブラリは、イメージに入っているものだけ。部品は足さない）。
# - ネットワークなしで動かす。Ollama、Weaviate、rag-api は要らない（採点役の LLM は、テストの中の偽物）。
#   サービスが起動していなくても実行できる。
# - コードは、イメージの中の写しではなく、作業ツリーの ragstack/ を読み取り専用で渡す
#   （直したコードを、イメージを作り直さずに試せる）。何も書き込まない。
# 終了コードは unittest のもの（0 が成功）。

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

image="$(awk '
  /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ { service = $1; sub(/:.*/, "", service) }
  service == "eval" && $1 == "image:" { print $2; exit }
' compose.yaml)"
if [ -z "$image" ] || ! podman image exists "$image"; then
  echo "eval のイメージ（${image:-compose.yaml から読めなかった}）が無い。開発機では podman compose --profile batch build eval でビルドする" >&2
  exit 1
fi

exec podman run --rm --network none \
  -e PYTHONDONTWRITEBYTECODE=1 \
  -v "${REPO_ROOT}/ragstack:/app/ragstack:ro" \
  -v "${REPO_ROOT}/tests:/app/tests:ro" \
  -v "${REPO_ROOT}/prompts:/app/prompts:ro" \
  -v "${REPO_ROOT}/config.yaml:/app/config.yaml:ro" \
  --entrypoint python "$image" -m unittest discover -s tests -t . "$@"

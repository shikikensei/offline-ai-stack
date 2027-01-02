#!/usr/bin/env bash
# 指示書13章の受け入れ条件を確かめ、検査1件につき1行で ○× を表示する。
#
#   scripts/verify.sh step1          ステップ1だけ
#   scripts/verify.sh step1 step2    複数のステップ
#   scripts/verify.sh all            実装済みの全ステップ
#
# どの呼び方でも、常時検査（13.3 の 0-1〜0-6 と、足した 0-7、ver1.0 の指示書13.3 の 0-8・0-9）を最初に実行する。
# all は、DEFERRED_STEPS のステップを実行せず、検査ごとに「－ ステップ14で確かめる」と表示する（ver1.0 の指示書13.2）。
# × が1件も無いときだけ終了コード0。× があれば1。呼び方の誤りは2。
# 前提：scripts/up.sh（または podman compose up -d）でサービスが起動していること。
# ホスト側で使う道具：bash、awk、grep、sed、find、python3（標準ライブラリ）、podman と、
# cp・rm・mktemp などの基本コマンド（git は 0-1・0-2 だけ）。どれも前提ソフトか、Ubuntu に最初から入っているもの。
# Weaviate と rag-api への問い合わせは、open-webui コンテナの中の python3 から行う（ホストにポートを公開していないため）。

set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

IMPLEMENTED_STEPS=(step1 step2 step3 step4 step5 step6 step7 step8 step9)    # 実装済みのステップ。ステップを実装したら足す
# all から外しておくステップ（ver1.0 の指示書13.2）。ステップ8の検査は、バンドルの作成元のコミットが最新であることを
# 見るので、ver1.0 の最初のコミットで × になる。ステップ9〜13 の間は all から外し、ステップ14で戻す（この並びを空にする）。
# 名指し（scripts/verify.sh step8）なら、いままでどおり実行する。
DEFERRED_STEPS=(step8)
DEFERRED_STEP8_IDS=(8-1 8-2 8-3 8-4 8-5 8-6 8-7)
HOLDOUT_QUESTIONS="eval/questions-holdout.jsonl"   # 確認用の質問。Claude Code は読まない（検査は、スクリプトの中で照らすだけ）
PROGRESS_ARCHIVE="docs/archive/progress-ver0.md"   # ver0 の進捗メモの移動先（9-6）
WEBUI_HOST_ADDR="127.0.0.1:3000"   # compose.yaml の open-webui の公開先
COMPOSE_PROJECT="$(awk '$1 == "name:" { print $2; exit }' compose.yaml)"
WEAVIATE_INTERNAL_URL="http://weaviate:8080"   # 内部ネットワーク上の Weaviate
COLLECTION="Chunk"                 # 本物のコレクション（ragstack/targets.py と同じ名前）。検証は読むだけ
VERIFY_COLLECTION="VerifyChunk"    # 検証用のコレクション。検証が作り、終わったら消す
BM25_TEST_WORD="滑空"              # 2-9 で使う語。題材（b-hgv-001）の題名に含まれる一般的な語
RAG_API_INTERNAL_URL="http://rag-api:8000"     # 内部ネットワーク上の rag-api。open-webui の接続先は、これに /v1 を付けたもの
# 3-2〜3-4 で送る質問。評価セットからは取らず、題材を読んで別に作った（13.2。重なっていないことは 0-6 が確かめる）。
STEP3_QUESTION_JA="極超音速滑空体（HGV）と極超音速巡航ミサイル（HCM）は、推進の仕組みがどう違いますか。"   # 日本語の文書に答えがある
# 英語の文書にしか答えが無い質問。文書に出てくる表記（DOD、FY2025、FY2023）を入れてある。日本語だけの文面だと、
# 指示書6章の設定（top_k 5、hybrid_alpha 0.5）では、答えのある英語のチャンクが上位に入らない（指示書11章の落とし穴。
# 対処は ver1.0）。文面は 2026-12-31 に人の決定で替えた（docs/archive/progress-ver0.md の表の13）。判定は替えていない。
STEP3_QUESTION_EN="米国防総省（DOD）が FY2025 に極超音速兵器のために要求した予算額はいくらですか。FY2023 の額と比べて説明してください。"
STEP3_ATTEMPTS=3                   # LLM の出力に左右される検査（3-2〜3-4）を試す回数の上限（13.2）
# 4-1〜4-6 で送る質問は、STEP3_QUESTION_JA を使い回す（stream なし・ありで1回ずつ）。
STEP5_RUN_LIMIT=7200               # 5-1 の絞った eval run が、止まったままになった場合の歯止め（秒）。所要時間の合否には使わない
STEP4_ATTEMPTS=3                   # 回答が返らなかったとき（LLM の出力に左右される）に送り直す回数の上限（13.2）
# Open WebUI が利用者の ID を載せるヘッダ（v0.14.0 の既定の名前。env.py の FORWARD_USER_INFO_HEADER_USER_ID）
WEBUI_USER_ID_HEADER="X-OpenWebUI-User-Id"

ok_count=0
ng_count=0
na_count=0

# 検証が作る一時的なもの。終わったら（途中で止められても）片付ける。
VERIFY_TMP=""
STEP3_TMP=""      # ステップ3の応答の置き場（回答の本文が入る。表示はしない）
STEP4_TMP=""      # ステップ4の応答と、トレースの表示結果の置き場（同上）
STEP5_TMP=""      # ステップ5の、絞った eval run の出力などの置き場
STEP7_TMP=""      # ステップ7の、検証用に生成した一覧と、作りものの事実の置き場
STEP8_TMP=""      # ステップ8の、偽バンドルと、バンドルのハッシュの置き場
STEP9_TMP=""      # ステップ9の、絞った eval run の出力などの置き場
verify_collection_used=0

# 表示は1件1行。理由が複数行でも「、」でつないで1行にする。
one_line() { printf '%s' "$1" | tr -s '\n' '\n' | sed '/^[[:space:]]*$/d' | paste -sd '\t' - | sed 's/\t/、/g'; }

ok() { printf '○ %s %s\n' "$1" "$2"; ok_count=$((ok_count + 1)); }
ng() { printf '× %s %s：%s\n' "$1" "$2" "$(one_line "${3:-理由不明}")"; ng_count=$((ng_count + 1)); }
na() { printf -- '－ %s 対象外（%s）\n' "$1" "$2"; na_count=$((na_count + 1)); }

# コマンドを実行し、終了コード0なら ○（出力を補足として添える）、それ以外なら ×（出力を理由にする）
check_cmd() {
  local id="$1" title="$2" out
  shift 2
  if out="$("$@" 2>&1)"; then
    ok "$id" "${title}${out:+（$(one_line "$out")）}"
  else
    ng "$id" "$title" "${out:-理由不明}"
  fi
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
  [ "$(http_status_internal "${WEAVIATE_INTERNAL_URL}/v1/.well-known/ready")" = "200" ]
}

# ホストから open-webui の公開ポートに GET し、HTTPステータスを表示する。
# ホストの python3（標準ライブラリ）を使う。プロキシの環境変数があっても localhost へは直接つなぐ。
webui_status_from_host() {
  python3 -c '
import sys, urllib.request, urllib.error
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
try:
    print(opener.open(sys.argv[1], timeout=5).status)
except urllib.error.HTTPError as e:
    print(e.code)
except Exception as e:
    print("error:", e)
' "http://${WEBUI_HOST_ADDR}/" 2>&1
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

# compose.yaml の services: を読み、サービスごとに1行（タブ区切り）で表示する。
#   名前  build: の有無(1/0)  profiles: の有無(1/0)  image: の値(無ければ -)  ビルド定義のパス(読めなければ -)
compose_service_table() {
  awk '
    function unquote(s) { gsub(/["\047]/, "", s); return s }
    function flush(   def) {
      if (name == "") return
      def = "-"
      if (build && dockerfile != "") {
        def = (context == "" || context == ".") ? dockerfile : context "/" dockerfile
        sub(/^\.\//, "", def)
      }
      printf "%s\t%d\t%d\t%s\t%s\n", name, build, profiles, (image == "" ? "-" : image), def
      name = ""
    }
    /^services:[ ]*(#.*)?$/ { on = 1; next }
    /^[^ #]/ { flush(); on = 0 }
    !on { next }
    /^  [A-Za-z0-9_.-]+:[ ]*(#.*)?$/ {
      flush()
      name = $1; sub(/:.*/, "", name)
      build = 0; profiles = 0; image = ""; context = ""; dockerfile = ""; in_build = 0
      next
    }
    name == "" { next }
    /^    [A-Za-z0-9_.-]+:/ { in_build = 0 }
    /^    build:/ { build = 1; in_build = 1 }
    /^    profiles:/ { profiles = 1 }
    /^    image:/ { image = unquote($2) }
    in_build && /^      context:/ { context = unquote($2) }
    in_build && /^      dockerfile:/ { dockerfile = unquote($2) }
    END { flush() }
  ' compose.yaml
}

# compose.yaml の常駐サービスの名前を1行に1つ表示する。
# profiles: を持つサービス（ingest などの都度実行。podman compose up -d では起動しない）は常駐に数えない。
compose_services() {
  compose_service_table | awk -F '\t' '$3 == 0 { print $1 }'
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

# 自作イメージのビルド定義を1行に1つ表示する。
# compose.yaml の build: が指すファイルと、Containerfile・Dockerfile という名前のファイルの両方。
build_def_files() {
  {
    compose_service_table | awk -F '\t' '$2 == 1 && $5 != "-" { print "./" $5 }'
    target_files | tr '\0' '\n' | grep -iE '/(Containerfile|Dockerfile)[^/]*$|\.(containerfile|dockerfile)$'
  } | sort -u
}

# ビルド定義1つの FROM を、1件につき1行で表示する。レジストリから取得するイメージはその名前を、
# 取得しないもの（前の段の名前を指す FROM、scratch）は - を表示する。
# --platform= などのオプションと AS <名前> は読み飛ばす。
from_refs() {
  awk '
    toupper($1) == "FROM" {
      i = 2
      while (i <= NF && $i ~ /^--/) i++
      ref = $i
      shown = ref
      if ((tolower(ref) in stages) || ref == "scratch" || ref == "") shown = "-"
      print shown
      if (toupper($(i + 1)) == "AS" && $(i + 2) != "") stages[tolower($(i + 2))] = 1
    }
  ' "$1"
}

has_git_history() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1
}

# ---- Weaviate への問い合わせ（open-webui コンテナの python3 で実行する。標準ライブラリだけ） ----
#   schema <名前>            1行目に HTTP ステータス、2行目以降にコレクションの定義（JSON）
#   objects <名前>           全オブジェクトを1行に1件の JSON で表示（REST の一覧。カーソルで最後まで読む）
#   count <名前>             オブジェクトの件数
#   bm25 <名前> <語> <プロパティ>   BM25 だけの検索（GraphQL）。1行目に HTTP ステータス、2行目以降に応答
#   drop-verify <名前>       検証用のコレクションを消す（Verify で始まる名前だけ。無ければ何もしない）
WEAVIATE_PY="$(cat <<'PY'
import json, sys, urllib.error, urllib.parse, urllib.request

BASE = sys.argv[1]


def call(method, path, body=None):
    data = None if body is None else json.dumps(body).encode("utf-8")
    req = urllib.request.Request(BASE + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, r.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", errors="replace")


def objects(name):
    after = None
    while True:
        q = {"class": name, "limit": "100"}
        if after:
            q["after"] = after
        status, text = call("GET", "/v1/objects?" + urllib.parse.urlencode(q))
        if status != 200:
            raise RuntimeError("GET /v1/objects?class=%s が HTTP %s を返した" % (name, status))
        page = json.loads(text).get("objects")
        if not isinstance(page, list):
            raise RuntimeError("GET /v1/objects の応答に objects が無い")
        if not page:
            return
        for o in page:
            yield o
        after = page[-1]["id"]


def main():
    cmd, args = sys.argv[2], sys.argv[3:]
    if cmd == "schema":
        status, text = call("GET", "/v1/schema/" + urllib.parse.quote(args[0]))
        print(status)
        print(text)
    elif cmd == "objects":
        for o in objects(args[0]):
            print(json.dumps({"id": o.get("id"), "properties": o.get("properties")}, ensure_ascii=False))
    elif cmd == "count":
        print(sum(1 for _ in objects(args[0])))
    elif cmd == "bm25":
        query = "{ Get { %s( bm25: { query: %s, properties: [%s] } ) { doc_id lang _additional { score } } } }" % (
            args[0], json.dumps(args[1], ensure_ascii=False), json.dumps(args[2]))
        status, text = call("POST", "/v1/graphql", {"query": query})
        print(status)
        print(text)
    elif cmd == "drop-verify":
        name = args[0]
        if not name.startswith("Verify"):
            raise RuntimeError("検証用（Verify で始まる名前）ではないコレクションは消さない: %s" % name)
        path = "/v1/schema/" + urllib.parse.quote(name)
        status, _ = call("GET", path)
        if status == 404:
            print("absent")
        elif status == 200:
            status, text = call("DELETE", path)
            if status != 200:
                raise RuntimeError("DELETE %s が HTTP %s を返した: %s" % (path, status, text[:200]))
            print("dropped")
        else:
            raise RuntimeError("GET %s が HTTP %s を返した" % (path, status))
    else:
        raise RuntimeError("知らないコマンド: %s" % cmd)


try:
    main()
except Exception as e:
    print("error: %s" % e)
    sys.exit(2)
PY
)"

weaviate_q() {
  podman exec open-webui python3 -c "$WEAVIATE_PY" "$WEAVIATE_INTERNAL_URL" "$@" 2>&1
}

# 検証用のコレクションを消す（あれば）。名前は引数で受け取らない（本物のコレクションを消す経路を作らない）。
drop_verify_collection() {
  if [ "$VERIFY_COLLECTION" = "$COLLECTION" ]; then
    echo "検証用のコレクション名が本物と同じになっている"
    return 1
  fi
  weaviate_q drop-verify "$VERIFY_COLLECTION"
}

cleanup() {
  [ "$verify_collection_used" -eq 1 ] && drop_verify_collection >/dev/null 2>&1
  [ -n "$VERIFY_TMP" ] && [ -d "$VERIFY_TMP" ] && rm -rf -- "$VERIFY_TMP"
  [ -n "$STEP3_TMP" ] && [ -d "$STEP3_TMP" ] && rm -rf -- "$STEP3_TMP"
  [ -n "$STEP4_TMP" ] && [ -d "$STEP4_TMP" ] && rm -rf -- "$STEP4_TMP"
  step5_remove_subset
  [ -n "$STEP5_TMP" ] && [ -d "$STEP5_TMP" ] && rm -rf -- "$STEP5_TMP"
  [ -n "$STEP7_TMP" ] && [ -d "$STEP7_TMP" ] && rm -rf -- "$STEP7_TMP"
  [ -n "$STEP8_TMP" ] && [ -d "$STEP8_TMP" ] && rm -rf -- "$STEP8_TMP"
  step9_remove_subset
  [ -n "$STEP9_TMP" ] && [ -d "$STEP9_TMP" ] && rm -rf -- "$STEP9_TMP"
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# ---- ステップ2の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
# 題材の本文やチャンクの本文は表示しない（文書のID、件数、行番号だけ）。
STEP2_PY="$(cat <<'PY'
import hashlib, json, os, subprocess, sys

MANIFEST = "corpus/manifest.yaml"
MANIFEST_KEYS = ["doc_id", "project_id", "title", "version", "lang", "pages", "sha256", "file"]
# 指示書 5.1 の中間ファイルの項目
PAGE_KEYS = ["doc_id", "project_id", "title", "version", "lang", "page_no", "text",
             "extractor", "extractor_version", "sha256"]
# 指示書 5.1 のチャンクのメタデータ
CHUNK_KEYS = ["chunk_id", "doc_id", "project_id", "title", "lang", "page_start", "page_end", "text"]


class Fail(Exception):
    pass


def load_manifest():
    try:
        import yaml
    except ImportError:
        yaml = None
    if yaml is not None:
        with open(MANIFEST, encoding="utf-8") as f:
            docs = yaml.safe_load(f)
    else:
        # ホストに PyYAML が無いときは、open-webui コンテナの python3 に読ませる
        with open(MANIFEST, "rb") as f:
            p = subprocess.run(
                ["podman", "exec", "-i", "open-webui", "python3", "-c",
                 "import json, sys, yaml; json.dump(yaml.safe_load(sys.stdin.buffer.read()), sys.stdout)"],
                stdin=f, capture_output=True)
        if p.returncode != 0:
            raise Fail("manifest を読めなかった（ホストに PyYAML が無く、open-webui コンテナでも読めなかった）")
        docs = json.loads(p.stdout)
    if not isinstance(docs, list) or not docs:
        raise Fail("manifest に文書が1件も無い")
    for d in docs:
        missing = [k for k in MANIFEST_KEYS if not isinstance(d, dict) or k not in d]
        if missing:
            raise Fail("manifest の文書に項目が無い: %s" % ", ".join(missing))
    return docs


def pages_path(d):
    return os.path.join("work", str(d["project_id"]), str(d["doc_id"]), "pages.jsonl")


def read_status_json(path):
    with open(path, encoding="utf-8") as f:
        first = f.readline().strip()
        rest = f.read()
    if not first.isdigit():
        raise Fail("Weaviate に問い合わせられなかった: %s" % (first + " " + rest.strip())[:300])
    try:
        body = json.loads(rest) if rest.strip() else None
    except ValueError:
        body = None
    return int(first), body


def read_schema(path, name):
    status, body = read_status_json(path)
    if status == 404:
        raise Fail("コレクション %s が無い（ingest load がまだ実行されていない）" % name)
    if status != 200 or not isinstance(body, dict):
        raise Fail("コレクション %s の定義を読めなかった（HTTP %s）" % (name, status))
    return body


def read_objects(path):
    objs = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            if not line.startswith("{"):
                raise Fail("登録済みのチャンクを読めなかった: %s" % line[:300])
            objs.append(json.loads(line))
    return objs


def is_int(v):
    if isinstance(v, bool):
        return False
    return isinstance(v, int) or (isinstance(v, float) and v.is_integer())


# 2-1
def cmd_pdfs():
    docs = load_manifest()
    problems = []
    for d in docs:
        path = os.path.join("corpus", str(d["file"]))
        if not os.path.isfile(path):
            problems.append("%s：PDF が無い（%s に置く）" % (d["doc_id"], path))
            continue
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for block in iter(lambda: f.read(1 << 20), b""):
                h.update(block)
        if h.hexdigest() != str(d["sha256"]).lower():
            problems.append("%s：%s の SHA-256 が manifest と違う" % (d["doc_id"], path))
    return problems, "%d 文書" % len(docs)


# 2-2
def cmd_pages_count():
    docs = load_manifest()
    problems = []
    total = 0
    for d in docs:
        path = pages_path(d)
        if not os.path.isfile(path):
            problems.append("%s：%s が無い" % (d["doc_id"], path))
            continue
        with open(path, encoding="utf-8") as f:
            n = sum(1 for _ in f)
        if n != d["pages"]:
            problems.append("%s：%d 行（manifest の pages は %s）" % (d["doc_id"], n, d["pages"]))
        total += n
    return problems, "%d 文書、計 %d ページ" % (len(docs), total)


# 2-3
def cmd_pages_fields():
    docs = load_manifest()
    problems = []
    for d in docs:
        path = pages_path(d)
        if not os.path.isfile(path):
            problems.append("%s：%s が無い" % (d["doc_id"], path))
            continue
        found = None
        n = 0
        with open(path, encoding="utf-8") as f:
            for n, line in enumerate(f, 1):
                try:
                    row = json.loads(line)
                except ValueError:
                    found = "%d 行目が JSON ではない" % n
                    break
                if not isinstance(row, dict):
                    found = "%d 行目が JSON のオブジェクトではない" % n
                    break
                missing = [k for k in PAGE_KEYS if k not in row]
                if missing:
                    found = "%d 行目に項目が無い: %s" % (n, ", ".join(missing))
                    break
                differ = [k for k in ("doc_id", "project_id", "title", "version", "lang", "sha256")
                          if row[k] != str(d[k])]
                if differ:
                    found = "%d 行目が manifest と違う: %s" % (n, ", ".join(differ))
                    break
                if type(row["page_no"]) is not int or row["page_no"] != n:
                    found = "%d 行目の page_no が1からの連番になっていない" % n
                    break
                if not isinstance(row["text"], str):
                    found = "%d 行目の text が文字列ではない" % n
                    break
                empty = [k for k in ("extractor", "extractor_version")
                         if not (isinstance(row[k], str) and row[k].strip())]
                if empty:
                    found = "%d 行目が空: %s" % (n, ", ".join(empty))
                    break
        if found is None and n == 0:
            found = "行が無い"
        if found:
            problems.append("%s：%s" % (d["doc_id"], found))
    return problems, "%d 文書、各行に %d 項目" % (len(docs), len(PAGE_KEYS))


# 2-7
def cmd_doc_ids(schema_path, objects_path, name):
    read_schema(schema_path, name)
    objs = read_objects(objects_path)
    expected = {str(d["doc_id"]) for d in load_manifest()}
    actual = {str((o.get("properties") or {}).get("doc_id")) for o in objs}
    problems = []
    if not objs:
        problems.append("登録されたチャンクが無い")
    if actual - expected:
        problems.append("登録にあって manifest に無い: %s" % ", ".join(sorted(actual - expected)))
    if expected - actual:
        problems.append("manifest にあって登録に無い: %s" % ", ".join(sorted(expected - actual)))
    return problems, ", ".join(sorted(actual))


# 2-8
def cmd_chunks(schema_path, objects_path, name):
    schema = read_schema(schema_path, name)
    objs = read_objects(objects_path)
    names = {p.get("name") for p in schema.get("properties") or []}
    problems = []
    missing = [k for k in CHUNK_KEYS if k not in names]
    if missing:
        problems.append("コレクションにプロパティが無い: %s" % ", ".join(missing))
    if not objs:
        problems.append("登録されたチャンクが無い")
    incomplete = bad_pages = spanning = 0
    for o in objs:
        props = o.get("properties") or {}
        values = [props.get(k) for k in CHUNK_KEYS]
        if any(v is None or (isinstance(v, str) and not v.strip()) for v in values):
            incomplete += 1
            continue
        start, end = props["page_start"], props["page_end"]
        if not (is_int(start) and is_int(end) and 1 <= start <= end):
            bad_pages += 1
            continue
        if start < end:
            spanning += 1
    if incomplete:
        problems.append("メタデータが欠けているチャンクが %d 件" % incomplete)
    if bad_pages:
        problems.append("page_start・page_end がおかしいチャンクが %d 件" % bad_pages)
    if objs and spanning == 0:
        problems.append("ページをまたぐチャンク（page_start < page_end）が無い")
    return problems, "%d チャンク、うちページをまたぐもの %d 件" % (len(objs), spanning)


# 2-9
def cmd_bm25(schema_path, result_path, name, word):
    schema = read_schema(schema_path, name)
    tokenization = None
    for p in schema.get("properties") or []:
        if p.get("name") == "text":
            tokenization = p.get("tokenization")
    problems = []
    if tokenization != "kagome_ja":
        problems.append("text の tokenization が kagome_ja ではない（%s）" % tokenization)
    status, body = read_status_json(result_path)
    if status != 200 or not isinstance(body, dict):
        raise Fail("キーワード検索に失敗した（HTTP %s）" % status)
    if body.get("errors"):
        raise Fail("キーワード検索がエラーを返した: %s" % json.dumps(body["errors"], ensure_ascii=False)[:300])
    hits = ((body.get("data") or {}).get("Get") or {}).get(name) or []
    ja = [h for h in hits if h.get("lang") == "ja"]
    if not ja:
        problems.append("「%s」のキーワード検索で、日本語文書のチャンクが返らなかった（返ったのは %d 件）" % (word, len(hits)))
    return problems, "tokenization は kagome_ja、「%s」で %d 件、うち日本語文書 %d 件" % (word, len(hits), len(ja))


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "smallest":
            # ページ数がいちばん少ない文書（検証用の複製に使う）
            d = min(load_manifest(), key=lambda d: int(d["pages"]))
            print("\t".join([str(d["doc_id"]), str(d["project_id"]), str(d["file"])]))
            return 0
        if cmd == "titles":
            # 文書ごとの題名・言語・ページ数（ステップ3で、出典の文書名とページを照らすのに使う）
            print(json.dumps([{"doc_id": str(d["doc_id"]), "title": str(d["title"]), "lang": str(d["lang"]),
                               "pages": int(d["pages"])} for d in load_manifest()], ensure_ascii=False))
            return 0
        table = {"pdfs": cmd_pdfs, "pages-count": cmd_pages_count, "pages-fields": cmd_pages_fields,
                 "doc-ids": cmd_doc_ids, "chunks": cmd_chunks, "bm25": cmd_bm25}
        problems, detail = table[cmd](*args)
    except Fail as e:
        print(e)
        return 1
    except Exception as e:
        print("検査を実行できなかった: %s: %s" % (type(e).__name__, e))
        return 1
    if problems:
        print("\n".join(problems))
        return 1
    print(detail)
    return 0


sys.exit(main())
PY
)"

# ---- rag-api への問い合わせ（open-webui コンテナの python3 で実行する。標準ライブラリだけ） ----
# 結果は JSON 1つで表示する（status、content_type、body、events、error、elapsed）。
#   get <URL>                         GET する
#   chat <URL> <モデル> <0|1> <質問> [<ヘッダ名> <値>]...
#                                     OpenAI 互換の形で質問を1つ POST する（1 なら stream: true）。
#                                     stream のときは、届いた行を、届いた時刻（送ってからの秒）つきで events に入れる。
#                                     ヘッダ名と値の組を続けると、そのヘッダを付けて送る
#   env <名前>...                     コンテナの環境変数の値（無ければ null）
#   env-set <名前>...                 コンテナの環境変数が、空でない値で設定されているか（true / false。値は出さない）
RAGAPI_PY="$(cat <<'PY'
import json, os, sys, time, urllib.error, urllib.request

TIMEOUT = 180   # 1回の要求を待つ上限（秒）

# プロキシの環境変数があっても、内部ネットワークへは直接つなぐ
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def emit(started, status=None, content_type="", body="", events=None, error=None):
    print(json.dumps({"status": status, "content_type": content_type, "body": body, "events": events or [],
                      "error": error, "elapsed": round(time.monotonic() - started, 3)}))


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "env":
        print(json.dumps({name: os.environ.get(name) for name in args}))
        return
    if cmd == "env-set":
        print(json.dumps({name: bool((os.environ.get(name) or "").strip()) for name in args}))
        return
    stream = False
    if cmd == "get":
        req = urllib.request.Request(args[0], method="GET")
    elif cmd == "chat":
        stream = args[2] == "1"
        payload = {"model": args[1], "messages": [{"role": "user", "content": args[3]}], "stream": stream}
        headers = {"Content-Type": "application/json"}
        headers.update(zip(args[4::2], args[5::2]))
        req = urllib.request.Request(args[0], data=json.dumps(payload).encode("utf-8"), method="POST",
                                     headers=headers)
    else:
        raise RuntimeError("知らないコマンド: %s" % cmd)
    started = time.monotonic()
    try:
        with opener.open(req, timeout=TIMEOUT) as r:
            status, content_type = r.status, r.headers.get("Content-Type", "")
            if not stream:
                emit(started, status, content_type, r.read().decode("utf-8", errors="replace"))
                return
            events = []
            try:
                for raw in r:
                    events.append([round(time.monotonic() - started, 4),
                                   raw.decode("utf-8", errors="replace").rstrip("\r\n")])
            except Exception as e:
                emit(started, status, content_type, "", events, "応答が途中で切れた: %s: %s" % (type(e).__name__, e))
                return
            emit(started, status, content_type, "", events)
    except urllib.error.HTTPError as e:
        emit(started, e.code, e.headers.get("Content-Type", ""), e.read().decode("utf-8", errors="replace"))
    except Exception as e:
        emit(started, error="%s: %s" % (type(e).__name__, e))


main()
PY
)"

# rag-api に問い合わせ、結果（JSON）を $1 に書く。標準エラーは $1.err に書く。
ragapi_q() {
  local rec="$1"
  shift
  podman exec open-webui python3 -c "$RAGAPI_PY" "$@" >"$rec" 2>"${rec}.err" </dev/null
}

ragapi_ready() {
  [ "$(http_status_internal "${RAG_API_INTERNAL_URL}/v1/models")" = "200" ]
}

# ---- ステップ3の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
# 回答の本文は表示しない（字数、件数、文書のID、ページ、所要時間だけ）。
#   models <結果>                        GET /v1/models の結果に、id を持つモデルが1件以上ある
#   model-id <結果>                      その先頭のモデルの id を表示する
#   answer <結果> <題名の一覧> <言語>     stream なしの回答：本文が日本語で、末尾に出典が付いている
#   stream <結果> <題名の一覧> <言語>     stream ありの回答：分割して届き、つなげた本文が answer と同じ条件を満たす
#   webui-env <環境変数> <接続先>         open-webui の接続先が1件だけで、Ollama への直接接続が無効になっている
#   prompt <パス>                        システムプロンプトのファイルがあり、その本文がほかのファイルに無い
#                                        （照らす相手のファイルは、標準入力から NUL 区切りで受け取る）
# <言語> は、出典に含まれていなければならない文書の言語（manifest の lang）。問わないときは -。
STEP3_PY="$(cat <<'PY'
import json, os, re, sys

# stream で、本文の最初の断片と最後の断片が届いた時刻の差の下限（秒）。これより短ければ、まとめて送られている。
# 生成の速さに左右されないよう、小さくしてある（実測：130字の本文で、断片 72 個が 0.33 秒かけて届く。
# まとめて送られた場合は、1ミリ秒以内に全部が届く）。
MIN_SPREAD = 0.005
MIN_LINE = 15       # prompt で照らす行の長さの下限（空白を除いた字数）
MIN_LINES = 3       # prompt で、照らせる行がこれより少なければ「確かめられない」とする
OPENAI_DEFAULT = "https://api.openai.com/v1"   # Open WebUI が、接続先が空のときに使う値

SOURCE_PREFIX = "出典："
# 出典の行。「出典：[番号] <文書名> p.12」または「出典：[番号] <文書名> p.12-13」（[番号] は無くてもよい）
SOURCE_LINE = re.compile(r"^出典：(?:\[\d+\] )?(.+) p\.(\d+)(?:-(\d+))?$")
# 行頭の Markdown の記号（箇条書き、番号、見出し、引用）。コードに写すと落ちやすいので、prompt で照らす前に取り除く
MARKER = re.compile(r"^\s*(?:[-*+>]|#{1,6}|\d+[.)])\s+")


class Fail(Exception):
    pass


def load_record(path):
    try:
        with open(path, encoding="utf-8") as f:
            rec = json.load(f)
        if not isinstance(rec, dict):
            raise ValueError("JSON のオブジェクトではない")
    except (OSError, ValueError):
        err = ""
        try:
            with open(path + ".err", encoding="utf-8", errors="replace") as f:
                err = f.read().strip()
        except OSError:
            pass
        raise Fail("要求を送れなかった（open-webui コンテナの python3 を実行できなかった）: %s" % (err[:300] or "出力が無い"))
    if rec.get("error"):
        raise Fail("要求が失敗した: %s" % str(rec["error"])[:300])
    return rec


def http_error(rec):
    """HTTP ステータスと、OpenAI 形式のエラーの文言（あれば）。"""
    message = ""
    try:
        message = str(json.loads(rec.get("body") or "")["error"]["message"])
    except Exception:
        pass
    return "HTTP %s%s" % (rec.get("status"), "（%s）" % message[:200] if message else "")


def model_ids(rec):
    if rec.get("status") != 200:
        raise Fail("GET /v1/models が %s を返した" % http_error(rec))
    try:
        data = json.loads(rec.get("body") or "").get("data")
    except (ValueError, AttributeError):
        raise Fail("GET /v1/models の応答を JSON として読めない")
    ids = []
    if isinstance(data, list):
        ids = [m["id"] for m in data if isinstance(m, dict) and isinstance(m.get("id"), str) and m["id"].strip()]
    if not ids:
        raise Fail("GET /v1/models の応答に、id を持つモデルが1件も無い")
    return ids


def load_titles(path):
    try:
        with open(path, encoding="utf-8") as f:
            docs = json.load(f)
    except (OSError, ValueError) as e:
        raise Fail("manifest の題名の一覧を読めなかった: %s" % e)
    if not isinstance(docs, list) or not docs:
        raise Fail("manifest の題名の一覧が空になっている")
    return docs


def judge_text(text, docs, need_lang):
    """回答（本文＋出典）を調べる。戻り値は（問題の一覧, 補足）。回答の本文は返さない。"""
    lines = [line.rstrip("\r") for line in text.rstrip().split("\n")]
    cut = len(lines)
    while cut > 0 and lines[cut - 1].startswith(SOURCE_PREFIX):
        cut -= 1
    body, sources = "\n".join(lines[:cut]), lines[cut:]
    problems = []

    # 日本語かどうか：ひらがなが10字以上あり、かな・漢字が英字より少なくないこと
    hira = len(re.findall("[\u3041-\u3096]", body))
    kata = len(re.findall("[\u30a1-\u30fa\u30fc]", body))
    kanji = len(re.findall("[\u3005\u3400-\u4dbf\u4e00-\u9fff]", body))
    latin = len(re.findall("[A-Za-z]", body))
    ja = hira + kata + kanji
    if hira < 10 or ja < latin:
        problems.append("本文が日本語になっていない（ひらがな %d 字、かな・漢字の合計 %d 字、英字 %d 字）" % (hira, ja, latin))

    # 出典：末尾の「出典：」の行すべてについて、文書名が manifest にあり、ページがその文書の範囲にあること
    by_title = {}
    for d in docs:
        by_title.setdefault(d["title"], []).append(d)
    shown, langs = [], set()
    if not sources:
        problems.append("末尾に出典の行（「出典：」で始まる行）が無い")
    for line in sources:
        m = SOURCE_LINE.match(line)
        if not m:
            problems.append("出典の行が「出典：<文書名> p.<ページ>」の形になっていない")
            continue
        start, end = int(m.group(2)), int(m.group(3) or m.group(2))
        candidates = by_title.get(m.group(1))
        if not candidates:
            problems.append("出典の文書名が、manifest のどの title とも一致しない")
            continue
        fit = [d for d in candidates if 1 <= start <= end <= d["pages"]]
        if not fit:
            problems.append("出典のページ（p.%d〜%d）が、文書 %s の範囲（1〜%d ページ）に無い"
                            % (start, end, candidates[0]["doc_id"], candidates[0]["pages"]))
            continue
        langs.update(d["lang"] for d in fit)
        shown.append("%s p.%s" % (fit[0]["doc_id"], start if start == end else "%d-%d" % (start, end)))
    if need_lang != "-" and need_lang not in langs:
        problems.append("出典に、言語が %s の文書が無い" % need_lang)
    return problems, "かな・漢字 %d 字、英字 %d 字、出典 %d 件（%s）" % (ja, latin, len(shown), "、".join(shown))


def cmd_models(rec_path):
    ids = model_ids(load_record(rec_path))
    return [], "モデル %d 件：%s" % (len(ids), "、".join(ids))


def cmd_answer(rec_path, titles_path, need_lang):
    rec = load_record(rec_path)
    if rec.get("status") != 200:
        raise Fail("POST /v1/chat/completions が %s を返した" % http_error(rec))
    try:
        content = json.loads(rec.get("body") or "")["choices"][0]["message"]["content"]
    except Exception:
        raise Fail("応答に choices[0].message.content が無い")
    if not isinstance(content, str):
        raise Fail("応答の choices[0].message.content が文字列ではない")
    problems, detail = judge_text(content, load_titles(titles_path), need_lang)
    return problems, "%s、%.0f 秒" % (detail, rec.get("elapsed") or 0)


def cmd_stream(rec_path, titles_path, need_lang):
    rec = load_record(rec_path)
    if rec.get("status") != 200:
        raise Fail("POST /v1/chat/completions が %s を返した" % http_error(rec))
    problems = []
    content_type = str(rec.get("content_type") or "")
    if content_type.split(";")[0].strip().lower() != "text/event-stream":
        problems.append("Content-Type が text/event-stream ではない（%s）" % (content_type[:60] or "無し"))
    datas = [(e[0], e[1][5:].strip()) for e in rec.get("events") or []
             if isinstance(e, list) and len(e) == 2 and isinstance(e[1], str) and e[1].startswith("data:")]
    if not datas:
        problems.append("data: で始まる行が1つも届かなかった")
    elif datas[-1][1] != "[DONE]":
        problems.append("最後の data: が [DONE] ではない")
    parts, times, unreadable = [], [], 0
    for i, (t, payload) in enumerate(datas):
        if payload == "[DONE]":
            if i != len(datas) - 1:
                problems.append("[DONE] のあとにも data: が続いている")
            continue
        try:
            choices = json.loads(payload).get("choices")
            piece = (choices[0].get("delta") or {}).get("content") if choices else None
        except Exception:
            unreadable += 1
            continue
        if isinstance(piece, str) and piece:
            parts.append(piece)
            times.append(t)
    if unreadable:
        problems.append("中身（choices[0].delta）を読めない data: が %d 個ある" % unreadable)
    if len(parts) < 2:
        problems.append("本文つきの data: が %d 個しか無い（分割されていない）" % len(parts))
    elif times[-1] - times[0] < MIN_SPREAD:
        problems.append("本文つきの data: %d 個が、同時に届いた（最初から最後まで %.4f 秒。まとめて送られている）"
                        % (len(parts), times[-1] - times[0]))
    text_problems, detail = judge_text("".join(parts), load_titles(titles_path), need_lang)
    timing = "本文つきの data: %d 個" % len(parts)
    if times:
        timing += "、最初の本文まで %.1f 秒、そこから最後まで %.2f 秒" % (times[0], times[-1] - times[0])
    return problems + text_problems, "%s、%s" % (timing, detail)


def cmd_webui_env(env_path, expected):
    try:
        with open(env_path, encoding="utf-8") as f:
            env = json.load(f)
        if not isinstance(env, dict):
            raise ValueError("JSON のオブジェクトではない")
    except (OSError, ValueError) as e:
        raise Fail("open-webui コンテナの環境変数を読めなかった: %s" % e)

    def text(name):
        return env[name] if isinstance(env.get(name), str) else ""

    def enabled(name):
        # Open WebUI v0.14.0 の読み方：os.getenv(名前, 'True').lower() == 'true'（未設定は有効）
        return (env[name] if isinstance(env.get(name), str) else "True").lower() == "true"

    # 接続先の決まり方も Open WebUI v0.14.0（config.py）に合わせる：
    # OPENAI_API_BASE_URLS（; 区切り）があればそれ、無ければ OPENAI_API_BASE_URL（空なら OpenAI の本家）
    single = text("OPENAI_API_BASE_URL")
    single = OPENAI_DEFAULT if single == "" else (single[:-1] if single.endswith("/") else single)
    urls = [u.strip() if u != "" else OPENAI_DEFAULT for u in (text("OPENAI_API_BASE_URLS") or single).split(";")]

    problems = []
    if not enabled("ENABLE_OPENAI_API"):
        problems.append("OpenAI 互換の接続（ENABLE_OPENAI_API）が有効になっていない")
    if urls != [expected]:
        problems.append("接続先が %s の1件だけになっていない（実際：%s）" % (expected, "、".join(urls)))
    if enabled("ENABLE_OLLAMA_API"):
        problems.append("Ollama への直接接続（ENABLE_OLLAMA_API）が無効になっていない")
    if enabled("ENABLE_PERSISTENT_CONFIG"):
        problems.append("ENABLE_PERSISTENT_CONFIG が無効になっていない（画面で足した接続先が、再起動のあとも残る）")
    return problems, "接続先は %s の1件、Ollama への直接接続は無効、ENABLE_PERSISTENT_CONFIG は無効" % expected


def squeeze(s):
    return re.sub(r"\s+", "", s)


def cmd_prompt(value):
    if not value:
        raise Fail("config.yaml に prompts.system が無い")
    path = os.path.normpath(value)
    if os.path.isabs(path) or not path.startswith("prompts" + os.sep):
        raise Fail("prompts.system（%s）が prompts/ の下を指していない" % value)
    if not os.path.isfile(path):
        raise Fail("prompts.system が指すファイル（%s）が無い" % value)
    with open(path, encoding="utf-8") as f:
        text = f.read()
    if not text.strip():
        raise Fail("prompts.system が指すファイル（%s）が空になっている" % value)
    lines = [(n, squeeze(MARKER.sub("", line))) for n, line in enumerate(text.split("\n"), 1)]
    lines = [(n, s) for n, s in lines if len(s) >= MIN_LINE]
    if len(lines) < MIN_LINES:
        raise Fail("%s に、照らせる長さの行（空白を除いて %d 字以上）が %d 行しか無く、重複を確かめられない"
                   % (value, MIN_LINE, len(lines)))
    own = os.path.realpath(path)
    hits, scanned = [], 0
    for raw in sys.stdin.buffer.read().split(b"\0"):
        if not raw:
            continue
        other = os.fsdecode(raw)
        if os.path.realpath(other) == own:
            continue
        with open(other, encoding="utf-8", errors="ignore") as f:
            content = squeeze(f.read())
        scanned += 1
        found = [str(n) for n, s in lines if s in content]
        if found:
            hits.append("%s に、%s の %s 行目と同じ文がある" % (other, value, "・".join(found)))
    if scanned == 0:
        raise Fail("照らす相手のファイルを1つも受け取れなかった")
    return hits, "%s の %d 行を、ほかの %d ファイルと照らした" % (value, len(lines), scanned)


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "model-id":
            print(model_ids(load_record(args[0]))[0])
            return 0
        table = {"models": cmd_models, "answer": cmd_answer, "stream": cmd_stream,
                 "webui-env": cmd_webui_env, "prompt": cmd_prompt}
        problems, detail = table[cmd](*args)
    except Fail as e:
        print(e)
        return 1
    except Exception as e:
        print("検査を実行できなかった: %s: %s" % (type(e).__name__, e))
        return 1
    if problems:
        print("\n".join(dict.fromkeys(problems)))
        return 1
    print(detail)
    return 0


sys.exit(main())
PY
)"

# LLM の出力に左右される検査（13.2）。同じ質問を最大 STEP3_ATTEMPTS 回まで送り、何回目で通ったかを表示する。
#   $1 ID  $2 確かめたこと  $3 判定の種類（answer：stream なし／stream：stream あり）  $4 質問
#   $5 出典に含まれていなければならない文書の言語（問わないときは -）  $6 モデルの id
#   $7 試す前提が欠けているときの理由（空でなければ、何も送らずに × にする）
step3_ask() {
  local id="$1" title="$2" kind="$3" question="$4" need_lang="$5" model_id="$6" not_ready="$7"
  local i rec out stream=0 reasons=()
  if [ -n "$not_ready" ]; then
    ng "$id" "$title" "$not_ready"
    return
  fi
  [ "$kind" = "stream" ] && stream=1
  for i in $(seq 1 "$STEP3_ATTEMPTS"); do
    rec="${STEP3_TMP}/${id}-${i}.json"
    ragapi_q "$rec" chat "${RAG_API_INTERNAL_URL}/v1/chat/completions" "$model_id" "$stream" "$question"
    if out="$(python3 -c "$STEP3_PY" "$kind" "$rec" "${STEP3_TMP}/titles.json" "$need_lang" 2>&1)"; then
      ok "$id" "${title}（${i} 回目で通った。$(one_line "$out")）"
      return
    fi
    reasons+=("${i} 回目：$(one_line "$out")")
  done
  ng "$id" "$title" "$(printf '%s\n' "${STEP3_ATTEMPTS} 回試して通らなかった" "${reasons[@]}")"
}

# ---- ステップ4の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
# 質問、拾ったチャンク、プロンプト、回答の中身は表示しない（ID、件数、字数、ファイル名だけ）。
# <置き場> は、検証が送った要求と、その応答を置いたディレクトリ（STEP4_TMP）。要求は2つ（nostream、stream）。
#   meta <置き場> <名前> <利用者の値> <送る前の時刻> <受け取った後の時刻> <0|1> <何回目> <ヘッダ名> <質問>
#                                  送った要求の控えを書く（時刻は UNIX 時刻の秒）
#   answered <置き場> <名前>        その要求に、回答が最後まで返っていれば終了コード0（送り直すかどうかを決める）
#   ids <置き場>                    「名前 trace_id」を1行ずつ（得られなければ -）。最後に「missing <存在しない trace_id>」
#   4-1 <置き場>                    応答に trace_id がある（stream なし・あり）
#   4-2 <置き場>                    その trace_id の行が、traces/ にちょうど1行ある
#   4-3 <置き場> <prompts.system>   その行に 5.3 の表の全項目（14 個）がそろい、登録内容・送った質問・返った回答と一致する
#   4-4 <置き場> <ヘッダ名>         ヘッダに付けた値が user に記録されている。open-webui が、そのヘッダを送る設定になっている
#   4-5 <置き場> <LLM名> <埋め込みモデル名> <top_k> <チャンクの size> <overlap>
#                                  config が、config.yaml の値と一致する
#   4-6 <置き場>                    表示のコマンドの出力に、その1件の中身がある。存在しない trace_id では失敗する
STEP4_PY="$(cat <<'PY'
import datetime, json, os, re, sys, uuid

TRACES_DIR = "traces"   # トレースの置き場（ホスト側。compose.yaml が rag-api に渡している）
# 指示書 5.3 の表の全項目（14 個。result・error・stream・sources は、2026-12-31 に表へ入った）
TRACE_KEYS = ["trace_id", "timestamp", "user", "question", "retrieved", "prompt", "answer", "thinking",
              "config", "latency_ms", "result", "error", "stream", "sources"]
TRACE_RESULTS = ("成功", "失敗", "切断")   # result が取る値（指示書 5.3）
# 指示書 13.4 の 4-3 が挙げる、retrieved の各要素の項目（スコアは score、本文は text）
CHUNK_KEYS = ["chunk_id", "doc_id", "page_start", "page_end", "score", "text"]
LATENCY_KEYS = ["embedding", "search", "generation", "total"]
SOURCE_KEYS = ["number", "doc_id", "title", "page_start", "page_end"]
TRACE_ID = re.compile(r"[0-9a-f]{32}")
UTC_OFFSET_HOURS = 9        # timestamp の時差（日本時間。docs/archive/progress-ver0.md の表の15）
CLOCK_SLACK = 2.0           # timestamp を、要求の前後の時刻と比べるときの余裕（秒）
MIN_GENERATION_MS = 100     # latency_ms の生成の下限。単位を秒で書いていれば、これより小さくなる
ELAPSED_SLACK_MS = 200      # latency_ms の合計を、呼び出し側で測った時間と比べるときの余裕
SOURCE_PREFIX = "出典："
REQUESTS = (("nostream", "stream なし"), ("stream", "stream あり"))


class Fail(Exception):
    pass


def is_int(v):
    if isinstance(v, bool):
        return False
    return isinstance(v, int) or (isinstance(v, float) and v.is_integer())


def is_number(v):
    return not isinstance(v, bool) and isinstance(v, (int, float))


def squeeze(s):
    return re.sub(r"\s+", "", s)


def load_json(path, what):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        raise Fail("%sを読めなかった: %s" % (what, e))


def load_request(tmp, name):
    """検証が送った要求1件。戻り値は（控え, 応答の記録）。"""
    meta_path = os.path.join(tmp, name + ".meta.json")
    if not os.path.isfile(meta_path):
        raise Fail("要求を送っていない")
    meta = load_json(meta_path, "要求の控え")
    rec_path = os.path.join(tmp, name + ".json")
    try:
        with open(rec_path, encoding="utf-8") as f:
            rec = json.load(f)
        if not isinstance(rec, dict):
            raise ValueError("JSON のオブジェクトではない")
    except (OSError, ValueError):
        err = ""
        try:
            with open(rec_path + ".err", encoding="utf-8", errors="replace") as f:
                err = f.read().strip()
        except OSError:
            pass
        raise Fail("要求を送れなかった（open-webui コンテナの python3 を実行できなかった）: %s" % (err[:300] or "出力が無い"))
    return meta, rec


def read_response(meta, rec):
    """応答から trace_id と本文を取り出す。

    戻り値は dict。answer_problems は「回答が最後まで返っていない」理由、id_problems は trace_id についての問題。
    trace_id は、読み取れたときだけ入る（16進 32 桁で、stream では全部の data: で同じ値）。
    """
    out = {"answer_problems": [], "id_problems": [], "trace_id": None, "content": None, "data_count": 0}
    if rec.get("error"):
        out["answer_problems"].append("要求が失敗した: %s" % str(rec["error"])[:200])
        return out
    if rec.get("status") != 200:
        message = ""
        try:
            message = str(json.loads(rec.get("body") or "")["error"]["message"])
        except Exception:
            pass
        out["answer_problems"].append("HTTP %s が返った%s" % (rec.get("status"), "（%s）" % message[:200] if message else ""))
        return out

    def take_id(value):
        if not (isinstance(value, str) and TRACE_ID.fullmatch(value)):
            out["id_problems"].append("trace_id が、16進 32 桁の文字列ではない")
            return None
        return value

    if not meta["stream"]:
        try:
            body = json.loads(rec.get("body") or "")
            if not isinstance(body, dict):
                raise ValueError
        except ValueError:
            out["answer_problems"].append("応答を JSON のオブジェクトとして読めない")
            return out
        try:
            content = body["choices"][0]["message"]["content"]
        except Exception:
            content = None
        if isinstance(content, str) and content.strip():
            out["content"] = content
        else:
            out["answer_problems"].append("応答に、回答の本文（choices[0].message.content）が無い")
        if "trace_id" not in body:
            out["id_problems"].append("応答の最上位に trace_id が無い")
        else:
            out["trace_id"] = take_id(body["trace_id"])
        return out

    datas = [e[1][5:].strip() for e in rec.get("events") or []
             if isinstance(e, list) and len(e) == 2 and isinstance(e[1], str) and e[1].startswith("data:")]
    if not datas:
        out["answer_problems"].append("data: で始まる行が1つも届かなかった")
        return out
    if datas[-1] != "[DONE]":
        out["answer_problems"].append("最後の data: が [DONE] ではない")
    ids, parts, missing, unreadable, errors = [], [], 0, 0, 0
    for payload in datas:
        if payload == "[DONE]":
            continue
        out["data_count"] += 1
        try:
            data = json.loads(payload)
            if not isinstance(data, dict):
                raise ValueError
        except ValueError:
            unreadable += 1
            continue
        if "trace_id" in data:
            ids.append(data["trace_id"])
        else:
            missing += 1
        if "error" in data:
            errors += 1
            continue
        try:
            piece = (data["choices"][0].get("delta") or {}).get("content")
        except Exception:
            piece = None
        if isinstance(piece, str):
            parts.append(piece)
    if unreadable:
        out["answer_problems"].append("JSON として読めない data: が %d 個ある" % unreadable)
    if errors:
        out["answer_problems"].append("エラーを伝える data: が %d 個ある（回答が最後まで届いていない）" % errors)
    if "".join(parts).strip():
        out["content"] = "".join(parts)
    else:
        out["answer_problems"].append("本文つきの data: が1つも無い")
    if missing:
        out["id_problems"].append("trace_id の無い data: が %d 個ある（%d 個のうち）" % (missing, out["data_count"]))
    if ids:
        if any(i != ids[0] for i in ids):
            out["id_problems"].append("data: の trace_id が、1つの値にそろっていない")
        else:
            out["trace_id"] = take_id(ids[0])
    return out


def scan_traces():
    """traces/ の *.jsonl の全行。（ファイル名, 行番号, 行, 読めたときの dict）の並び。"""
    if not os.path.isdir(TRACES_DIR):
        raise Fail("%s/ が無い（トレースが1件も書かれていない）" % TRACES_DIR)
    rows = []
    for name in sorted(os.listdir(TRACES_DIR)):
        if not name.endswith(".jsonl"):
            continue
        with open(os.path.join(TRACES_DIR, name), encoding="utf-8", errors="replace") as f:
            for n, raw in enumerate(f, 1):
                if not raw.strip():
                    continue
                try:
                    parsed = json.loads(raw)
                    if not isinstance(parsed, dict):
                        parsed = None
                except ValueError:
                    parsed = None
                rows.append((name, n, raw, parsed))
    return rows


def trace_of(tmp, name, rows):
    """その要求のトレースの行。ちょうど1行に決まらなければ Fail（理由に、先に見るべき検査の ID を添える）。"""
    meta, rec = load_request(tmp, name)
    resp = read_response(meta, rec)
    trace_id = resp["trace_id"]
    if trace_id is None:
        raise Fail("応答から trace_id を得られなかった（4-1）")
    hits = [row for row in rows if trace_id in row[2]]
    if len(hits) != 1:
        raise Fail("trace_id %s を含む行が、%s/ に %d 行ある（4-2）" % (trace_id, TRACES_DIR, len(hits)))
    fname, n, _, line = hits[0]
    if line is None:
        raise Fail("trace_id %s の行（%s の %d 行目）を、JSON のオブジェクトとして読めない（4-2）" % (trace_id, fname, n))
    if line.get("trace_id") != trace_id:
        raise Fail("%s の %d 行目は、trace_id の項目が応答の trace_id と違う（4-2）" % (fname, n))
    return meta, rec, resp, line, fname, n


def parse_timestamp(value):
    """時差つきの ISO 8601 の時刻。読めなければ None。"""
    if not isinstance(value, str):
        return None
    try:
        ts = datetime.datetime.fromisoformat(value)
    except ValueError:
        return None
    return ts if ts.utcoffset() is not None else None


def each_request(tmp, check):
    """2つの要求のそれぞれに check(控え, 応答の記録, 応答から読んだもの, 行, ファイル名, 行番号) を当てる。
    check は（問題の一覧, 補足）を返す。戻り値は（問題の一覧, 補足の一覧）。"""
    try:
        rows = scan_traces()
    except Fail as e:
        return [str(e)], []
    problems, details = [], []
    for name, label in REQUESTS:
        try:
            found, detail = check(*trace_of(tmp, name, rows))
        except Fail as e:
            problems.append("%s：%s" % (label, e))
            continue
        problems += ["%s：%s" % (label, p) for p in found]
        if detail:
            details.append("%s：%s" % (label, detail))
    return problems, details


# 4-1
def cmd_4_1(tmp):
    problems, details, ids = [], [], []
    for name, label in REQUESTS:
        try:
            meta, rec = load_request(tmp, name)
        except Fail as e:
            problems.append("%s：%s" % (label, e))
            continue
        resp = read_response(meta, rec)
        if resp["answer_problems"]:
            problems.append("%s：%d 回送ったが、回答が返らなかった（%s）"
                            % (label, meta["attempt"], "、".join(resp["answer_problems"])))
        problems += ["%s：%s" % (label, p) for p in resp["id_problems"]]
        if resp["trace_id"]:
            ids.append(resp["trace_id"])
            extra = "、data: %d 個すべてに同じ値" % resp["data_count"] if meta["stream"] else ""
            details.append("%s：%s（%d 回目で回答が返った%s）" % (label, resp["trace_id"], meta["attempt"], extra))
    if len(ids) == 2 and ids[0] == ids[1]:
        problems.append("2つの要求の trace_id が同じ値になっている（要求ごとに別の値でなければならない）")
    return problems, "、".join(details)


# 4-2
def cmd_4_2(tmp):
    rows = scan_traces()
    problems, details = [], []
    for name, label in REQUESTS:
        try:
            meta, rec, resp, line, fname, n = trace_of(tmp, name, rows)
        except Fail as e:
            problems.append("%s：%s" % (label, e))
            continue
        # 1要求1行：この要求だけに付けた利用者の値を持つ行も、ちょうど1行で、同じ行であること
        same_user = [(row[0], row[1]) for row in rows if row[3] is not None and row[3].get("user") == meta["user"]]
        if len(same_user) != 1:
            problems.append("%s：この要求だけに付けた利用者の値を持つ行が %d 行ある（1要求につき1行でなければならない）"
                            % (label, len(same_user)))
        elif same_user[0] != (fname, n):
            problems.append("%s：この要求だけに付けた利用者の値を持つ行が、trace_id の行と別の行になっている" % label)
        # ファイル名（YYYY-MM-DD.jsonl）の日付が、その行の timestamp の日付であること
        ts = parse_timestamp(line.get("timestamp"))
        if ts is None:
            problems.append("%s：timestamp を、時差つきの時刻（ISO 8601）として読めない" % label)
        elif fname != ts.strftime("%Y-%m-%d") + ".jsonl":
            problems.append("%s：行が %s にある（timestamp の日付は %s）" % (label, fname, ts.strftime("%Y-%m-%d")))
        details.append("%s は %s の %d 行目" % (label, fname, n))
    return problems, "%s（%s/ の全 %d 行から探した）" % ("、".join(details), TRACES_DIR, len(rows))


def load_objects(path):
    """Weaviate の登録内容。chunk_id → プロパティ。"""
    objects = {}
    try:
        with open(path, encoding="utf-8") as f:
            for raw in f:
                raw = raw.strip()
                if not raw:
                    continue
                if not raw.startswith("{"):
                    raise Fail("登録済みのチャンクを読めなかった: %s" % raw[:300])
                props = json.loads(raw).get("properties") or {}
                objects[props.get("chunk_id")] = props
    except (OSError, ValueError) as e:
        raise Fail("登録済みのチャンクを読めなかった: %s" % e)
    if not objects:
        raise Fail("登録済みのチャンクが1件も無い（ingest load がまだ実行されていない）")
    return objects


def split_sources(text):
    """本文と、末尾の出典の行（「出典：」で始まる行）に分ける。"""
    lines = [line.rstrip("\r") for line in text.rstrip().split("\n")]
    cut = len(lines)
    while cut > 0 and lines[cut - 1].startswith(SOURCE_PREFIX):
        cut -= 1
    return "\n".join(lines[:cut]).strip(), lines[cut:]


def check_chunks(retrieved, objects):
    """retrieved の各要素を調べる。戻り値は（問題の一覧, 本文の一覧）。"""
    problems, texts, seen = [], [], set()
    for i, chunk in enumerate(retrieved, 1):
        if not isinstance(chunk, dict):
            problems.append("retrieved の %d 件目が、オブジェクトではない" % i)
            continue
        lack = [k for k in CHUNK_KEYS if k not in chunk]
        if lack:
            problems.append("retrieved の %d 件目に項目が無い: %s" % (i, ", ".join(lack)))
            continue
        bad = []
        if not (isinstance(chunk["chunk_id"], str) and chunk["chunk_id"].strip()):
            bad.append("chunk_id")
        if not (isinstance(chunk["doc_id"], str) and chunk["doc_id"].strip()):
            bad.append("doc_id")
        if not (is_int(chunk["page_start"]) and is_int(chunk["page_end"])
                and 1 <= chunk["page_start"] <= chunk["page_end"]):
            bad.append("page_start・page_end")
        if not is_number(chunk["score"]):
            bad.append("score（数値ではない）")
        if not (isinstance(chunk["text"], str) and chunk["text"].strip()):
            bad.append("text（空）")
        if bad:
            problems.append("retrieved の %d 件目の値がおかしい: %s" % (i, ", ".join(bad)))
            continue
        if chunk["chunk_id"] in seen:
            problems.append("retrieved に、同じ chunk_id が2回ある（%s）" % chunk["chunk_id"])
        seen.add(chunk["chunk_id"])
        texts.append(chunk["text"])
        props = objects.get(chunk["chunk_id"])
        if props is None:
            problems.append("retrieved の %d 件目（%s）が、Weaviate の登録に無い" % (i, chunk["chunk_id"]))
            continue
        differ = [k for k in ("doc_id", "page_start", "page_end", "text") if props.get(k) != chunk[k]]
        if differ:
            problems.append("retrieved の %d 件目（%s）が、Weaviate の登録と違う: %s"
                            % (i, chunk["chunk_id"], ", ".join(differ)))
    return problems, texts


def check_answer(content, line, retrieved):
    """応答で返った本文が、answer に、sources から作った出典の行を付けたものと同じであること。"""
    problems = []
    answer, sources = line.get("answer"), line.get("sources")
    if not (isinstance(answer, str) and answer.strip()):
        return ["answer が空になっている"]
    if split_sources(answer)[1]:
        problems.append("answer に、出典の行が入っている（answer は回答の本文だけにする）")
    body, source_lines = split_sources(content)
    if answer.strip() != body:
        problems.append("answer が、応答で返った本文（出典の行を除いたもの）と違う")
    if not isinstance(sources, list):
        return problems + ["sources が配列ではない"]
    expected = []
    for i, source in enumerate(sources, 1):
        if not isinstance(source, dict) or any(k not in source for k in SOURCE_KEYS):
            problems.append("sources の %d 件目に項目が無い（%s）" % (i, ", ".join(SOURCE_KEYS)))
            continue
        if not (is_int(source["number"]) and is_int(source["page_start"]) and is_int(source["page_end"])
                and isinstance(source["title"], str)):
            problems.append("sources の %d 件目の値がおかしい" % i)
            continue
        start, end = int(source["page_start"]), int(source["page_end"])
        pages = "p.%d" % start if start == end else "p.%d-%d" % (start, end)
        expected.append("%s[%d] %s %s" % (SOURCE_PREFIX, int(source["number"]), source["title"], pages))
        # 出典は、拾ったチャンクのどれか（番号の順に並んだ retrieved の、その番号のもの）を指していること
        number = int(source["number"])
        chunk = retrieved[number - 1] if 1 <= number <= len(retrieved) and isinstance(retrieved[number - 1], dict) else None
        if chunk is None:
            problems.append("sources の %d 件目の番号（%d）に当たるチャンクが、retrieved に無い" % (i, number))
        elif any(chunk.get(k) != source[k] for k in ("doc_id", "page_start", "page_end")):
            problems.append("sources の %d 件目が、retrieved の %d 件目と違う文書・ページを指している" % (i, number))
    if len(expected) == len(sources) and expected != source_lines:
        problems.append("応答の末尾の出典の行（%d 行）が、sources（%d 件）から作ったものと違う"
                        % (len(source_lines), len(sources)))
    return problems


# 4-3
def cmd_4_3(tmp, prompt_path):
    objects = load_objects(os.path.join(tmp, "objects.jsonl"))
    if not prompt_path:
        raise Fail("config.yaml から prompts.system を読めなかった")
    try:
        with open(prompt_path, encoding="utf-8") as f:
            system_text = f.read().strip()
    except OSError as e:
        raise Fail("prompts.system が指すファイルを読めなかった: %s" % e)

    def check(meta, rec, resp, line, fname, n):
        problems = []
        missing = [k for k in TRACE_KEYS if k not in line]
        if missing:
            problems.append("5.3 の項目が無い: %s" % ", ".join(missing))
        if line.get("question") != meta["question"]:
            problems.append("question が、送った質問と違う")

        ts = parse_timestamp(line.get("timestamp"))
        if ts is None:
            problems.append("timestamp を、時差つきの時刻（ISO 8601）として読めない")
        else:
            if ts.utcoffset() != datetime.timedelta(hours=UTC_OFFSET_HOURS):
                problems.append("timestamp の時差が +%02d:00 ではない（%s）" % (UTC_OFFSET_HOURS, ts.strftime("%z")))
            if not meta["before"] - CLOCK_SLACK <= ts.timestamp() <= meta["after"] + CLOCK_SLACK:
                problems.append("timestamp が、要求を送ってから応答を受け取るまでの間に無い（送る前から %.1f 秒）"
                                % (ts.timestamp() - meta["before"]))

        retrieved = line.get("retrieved")
        if not isinstance(retrieved, list) or not retrieved:
            problems.append("retrieved が、1件以上の配列になっていない")
            retrieved = []
        found, texts = check_chunks(retrieved, objects)
        problems += found

        prompt, system, user = line.get("prompt"), None, None
        for message in prompt if isinstance(prompt, list) else []:
            if isinstance(message, dict) and isinstance(message.get("content"), str):
                if message.get("role") == "system" and system is None:
                    system = message["content"]
                elif message.get("role") == "user":
                    user = message["content"]
        if system is None or user is None:
            problems.append("prompt が、system と user のメッセージ（role と content）の配列になっていない")
        else:
            if system.strip() != system_text:
                problems.append("prompt の system が、%s の内容と違う" % prompt_path)
            if meta["question"] not in user:
                problems.append("prompt の user に、質問が入っていない")
            lacking = sum(1 for text in texts if text.strip() not in user)
            if lacking:
                problems.append("prompt の user に、拾ったチャンクの本文が入っていない（%d 件）" % lacking)

        if resp["content"] is None:
            problems.append("応答に回答の本文が無く、answer と照らせない（4-1）")
        else:
            problems += check_answer(resp["content"], line, retrieved)

        thinking = line.get("thinking")
        if not isinstance(thinking, str):
            problems.append("thinking が文字列ではない（思考が無いときは、空の文字列にする）")
        elif thinking.strip() and isinstance(line.get("answer"), str) and thinking.strip() in line["answer"]:
            problems.append("thinking の中身が、answer に混ざっている")

        latency = line.get("latency_ms")
        if not isinstance(latency, dict) or any(not is_number(latency.get(k)) or latency[k] < 0 for k in LATENCY_KEYS):
            problems.append("latency_ms に、0 以上の数値の項目（%s）がそろっていない" % ", ".join(LATENCY_KEYS))
        else:
            if latency["generation"] < MIN_GENERATION_MS:
                problems.append("latency_ms の generation が %s（ミリ秒で書く。%d 未満にはならないはず）"
                                % (latency["generation"], MIN_GENERATION_MS))
            if latency["total"] < latency["generation"]:
                problems.append("latency_ms の total が、generation より小さい")
            elapsed_ms = float(rec.get("elapsed") or 0) * 1000
            if latency["total"] > elapsed_ms + ELAPSED_SLACK_MS:
                problems.append("latency_ms の total（%s）が、呼び出し側で測った時間（%.0f ミリ秒）より長い"
                                % (latency["total"], elapsed_ms))

        # 5.3 の表のうち、result・error・stream・sources（sources の中身は、上の check_answer が見ている）
        if not isinstance(line.get("stream"), bool):
            problems.append("stream が真偽値ではない")
        elif line["stream"] is not meta["stream"]:
            problems.append("stream が、要求の値（%s）と違う" % ("true" if meta["stream"] else "false"))
        if line.get("result") not in TRACE_RESULTS:
            problems.append("result が、%s のどれでもない（%s）" % ("・".join(TRACE_RESULTS), str(line.get("result"))[:20]))
        elif line["result"] != "成功":
            problems.append("result が「成功」ではない（%s）。回答が返った要求なのに" % line["result"])
        if "error" in line and line["error"] is not None:
            problems.append("error が null ではない（成功した要求では、null にする）")

        detail = "チャンク %d 件、プロンプト %d 字、回答 %d 字、思考 %d 字、出典 %d 件" % (
            len(retrieved), len(system or "") + len(user or ""),
            len(line["answer"]) if isinstance(line.get("answer"), str) else 0,
            len(thinking) if isinstance(thinking, str) else 0,
            len(line["sources"]) if isinstance(line.get("sources"), list) else 0)
        return problems, detail

    problems, details = each_request(tmp, check)
    return problems, "5.3 の %d 項目がそろっている。%s" % (len(TRACE_KEYS), "、".join(details))


# 4-4
def cmd_4_4(tmp, header):
    problems = []
    # open-webui が、このヘッダに利用者の ID を載せて送る設定になっていること（Open WebUI v0.14.0 の env.py、
    # utils/headers.py の読み方に合わせる）。値を読むのは2つだけで、鍵（JWT_SECRET）は設定の有無だけを見る。
    env = load_json(os.path.join(tmp, "webui-env.json"), "open-webui コンテナの環境変数")
    env_set = load_json(os.path.join(tmp, "webui-env-set.json"), "open-webui コンテナの環境変数")
    if not isinstance(env, dict) or not isinstance(env_set, dict):
        raise Fail("open-webui コンテナの環境変数を読めなかった")
    enabled = env.get("ENABLE_FORWARD_USER_INFO_HEADERS")
    if (enabled if isinstance(enabled, str) else "False").lower() != "true":
        problems.append("open-webui の ENABLE_FORWARD_USER_INFO_HEADERS が true になっていない（利用者のヘッダが送られない）")
    renamed = env.get("FORWARD_USER_INFO_HEADER_USER_ID")
    if isinstance(renamed, str) and renamed.lower() != header.lower():
        problems.append("open-webui が利用者の ID を載せるヘッダの名前が、%s から変えられている"
                        "（FORWARD_USER_INFO_HEADER_USER_ID）" % header)
    if env_set.get("FORWARD_USER_INFO_HEADER_JWT_SECRET"):
        problems.append("open-webui が、利用者の情報を JWT にまとめて送る設定になっている"
                        "（FORWARD_USER_INFO_HEADER_JWT_SECRET。%s は送られない）" % header)

    users = []

    def check(meta, rec, resp, line, fname, n):
        found = []
        if meta.get("header") != header:
            found.append("検証が、ヘッダ %s を付けずに送っている" % header)
        if line.get("user") != meta["user"]:
            found.append("user が、ヘッダ %s に付けた値と違う" % header)
        else:
            users.append(line["user"])
        return found, ""

    found, _ = each_request(tmp, check)
    problems += found
    if len(users) == 2 and users[0] == users[1]:
        problems.append("2つの要求に、同じ利用者の値を付けている（検証の誤り）")
    return problems, ("ヘッダ %s に付けた値が user に記録されている（2つの要求で別の値）。open-webui は、"
                      "ENABLE_FORWARD_USER_INFO_HEADERS が有効で、ヘッダ名の変更と JWT 化は無い" % header)


# 4-5
def cmd_4_5(tmp, llm, emb, top_k, size, overlap):
    names = {"llm.model": llm, "embedding.model": emb}
    numbers = {"retrieval.top_k": top_k, "chunk.size": size, "chunk.overlap": overlap}
    unreadable = [k for k, v in names.items() if not v] + [k for k, v in numbers.items() if not re.fullmatch(r"\d+", v)]
    if unreadable:
        raise Fail("config.yaml から値を読めなかった: %s" % ", ".join(unreadable))
    numbers = {k: int(v) for k, v in numbers.items()}
    registered = len(load_objects(os.path.join(tmp, "objects.jsonl")))

    def check(meta, rec, resp, line, fname, n):
        config = line.get("config")
        if not isinstance(config, dict):
            return ["config がオブジェクトではない"], ""
        found = []

        def value(path):
            section, key = path.split(".")
            block = config.get(section)
            return block.get(key) if isinstance(block, dict) else None

        for path, expected in names.items():
            if value(path) != expected:
                found.append("config の %s が、config.yaml の値（%s）と違う" % (path, expected))
        for path, expected in numbers.items():
            if not (is_int(value(path)) and value(path) == expected):
                found.append("config の %s が、config.yaml の値（%d）と違う" % (path, expected))
        # 拾った件数が top_k どおりであること（登録が top_k 件以上あるとき）。top_k が実際に使われたことの裏づけ
        retrieved = line.get("retrieved")
        count = len(retrieved) if isinstance(retrieved, list) else 0
        if registered >= numbers["retrieval.top_k"] and count != numbers["retrieval.top_k"]:
            found.append("retrieved が %d 件で、top_k（%d）と違う" % (count, numbers["retrieval.top_k"]))
        return found, ""

    problems, _ = each_request(tmp, check)
    return problems, "LLM %s、埋め込み %s、top_k %d（拾ったチャンクも同じ件数）、チャンク %d／重なり %d。config.yaml と一致" % (
        llm, emb, numbers["retrieval.top_k"], numbers["chunk.size"], numbers["chunk.overlap"])


def read_show(tmp, name):
    """表示のコマンドの結果。戻り値は（終了コード, 標準出力, 標準エラー）。"""
    base = os.path.join(tmp, "show-" + name)
    try:
        with open(base + ".code", encoding="utf-8") as f:
            code = int(f.read().strip())
        with open(base + ".txt", encoding="utf-8", errors="replace") as f:
            out = f.read()
        with open(base + ".err", encoding="utf-8", errors="replace") as f:
            err = f.read()
    except (OSError, ValueError):
        raise Fail("表示のコマンドを実行していない")
    return code, out, err


# 4-6
def cmd_4_6(tmp):
    answers, sizes = [], []

    def check(meta, rec, resp, line, fname, n):
        code, out, err = read_show(tmp, meta["name"])
        if code != 0:
            return ["表示のコマンドが終了コード %d で終わった: %s" % (code, " ".join(err.split())[:200] or "出力が無い")], ""
        flat = squeeze(out)

        def shown(text):
            return isinstance(text, str) and bool(squeeze(text)) and squeeze(text) in flat

        lack = []
        if resp["trace_id"] not in out:
            lack.append("trace_id")
        if not shown(meta["question"]):
            lack.append("質問")
        retrieved = line.get("retrieved") if isinstance(line.get("retrieved"), list) else []
        chunks = [c for c in retrieved if isinstance(c, dict)]
        if not chunks:
            lack.append("拾ったチャンク（行に1件も無い）")
        no_id = sum(1 for c in chunks if not (isinstance(c.get("chunk_id"), str) and c["chunk_id"] in out))
        no_text = sum(1 for c in chunks if not shown(c.get("text")))
        if no_id:
            lack.append("拾ったチャンクの chunk_id（%d 件）" % no_id)
        if no_text:
            lack.append("拾ったチャンクの本文（%d 件）" % no_text)
        prompt = line.get("prompt") if isinstance(line.get("prompt"), list) else []
        contents = [m.get("content") for m in prompt if isinstance(m, dict)]
        if not contents or not all(shown(c) for c in contents):
            lack.append("プロンプト")
        if not shown(line.get("answer")):
            lack.append("回答")
        else:
            answers.append(squeeze(line["answer"]))
        sizes.append("%d 行" % len(out.splitlines()))
        if lack:
            return ["表示のコマンドの出力に無い: %s" % "、".join(lack)], ""
        return [], ""

    problems, _ = each_request(tmp, check)
    # 存在しない trace_id を渡したときは、失敗で終わり、回答を表示しないこと
    try:
        code, out, err = read_show(tmp, "missing")
        if code == 0:
            problems.append("存在しない trace_id を渡しても、終了コード0で終わる")
        if any(a in squeeze(out) for a in answers):
            problems.append("存在しない trace_id を渡したのに、回答が表示された")
        missing_detail = "存在しない trace_id では終了コード %d" % code
    except Fail as e:
        problems.append("存在しない trace_id：%s" % e)
        missing_detail = ""
    return problems, "2件とも、trace_id・質問・拾ったチャンク・プロンプト・回答が表示された（%s）。%s" % (
        "、".join(sizes), missing_detail)


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "meta":
            tmp, name, user, before, after, stream, attempt, header = args[:8]
            with open(os.path.join(tmp, name + ".meta.json"), "w", encoding="utf-8") as f:
                json.dump({"name": name, "user": user, "before": float(before), "after": float(after),
                           "stream": stream == "1", "attempt": int(attempt), "header": header,
                           "question": args[8]}, f, ensure_ascii=False)
            return 0
        if cmd == "answered":
            meta, rec = load_request(args[0], args[1])
            return 1 if read_response(meta, rec)["answer_problems"] else 0
        if cmd == "ids":
            known = []
            for name, _ in REQUESTS:
                try:
                    trace_id = read_response(*load_request(args[0], name))["trace_id"]
                except Fail:
                    trace_id = None
                known.append(trace_id)
                print(name, trace_id or "-")
            missing = uuid.uuid4().hex
            while missing in known:
                missing = uuid.uuid4().hex
            print("missing", missing)
            return 0
        table = {"4-1": cmd_4_1, "4-2": cmd_4_2, "4-3": cmd_4_3, "4-4": cmd_4_4, "4-5": cmd_4_5, "4-6": cmd_4_6}
        problems, detail = table[cmd](*args)
    except Fail as e:
        print(e)
        return 1
    except Exception as e:
        print("検査を実行できなかった: %s: %s" % (type(e).__name__, e))
        return 1
    if problems:
        print("\n".join(dict.fromkeys(problems)))
        return 1
    print(detail)
    return 0


sys.exit(main())
PY
)"

# ステップ4の検査を1件実行して、○× を表示する。
#   $1 ID  $2 確かめたこと  $3 以降は STEP4_PY に渡す引数（置き場のあと）
step4_check() {
  local id="$1" title="$2" out
  shift 2
  if out="$(python3 -c "$STEP4_PY" "$id" "$STEP4_TMP" "$@" 2>&1)"; then
    ok "$id" "${title}（$(one_line "$out")）"
  else
    ng "$id" "$title" "$out"
  fi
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

  # 0-4 レジストリから取得するイメージが、すべてタグとダイジェストで固定されている
  #     対象は、compose.yaml の既製サービス（build: の無いもの）の image: と、自作イメージのビルド定義の FROM。
  #     自作サービスの image:（ビルドして付ける名前）は対象外。その代わり、ビルド定義を読めること自体を確かめる。
  local pinned='^[^@[:space:]]+:[A-Za-z0-9_][A-Za-z0-9_.-]*@sha256:[0-9a-f]{64}$'
  local svc has_build has_profiles def f ref n_image=0 n_build=0 n_from=0 n_in_file
  bad=()
  while IFS=$'\t' read -r svc has_build has_profiles img def; do
    [ -z "$svc" ] && continue
    if [ "$has_build" = "1" ]; then
      n_build=$((n_build + 1))
      if [ "$def" = "-" ]; then
        bad+=("compose.yaml の ${svc}：build: からビルド定義（context: と dockerfile:）を読めなかった")
      elif [ ! -f "$def" ]; then
        bad+=("compose.yaml の ${svc}：ビルド定義 ${def} が無い")
      fi
      continue
    fi
    n_image=$((n_image + 1))
    if [ "$img" = "-" ]; then
      bad+=("compose.yaml の ${svc}：image: が無い")
    elif ! printf '%s' "$img" | grep -Eq "$pinned"; then
      bad+=("compose.yaml の ${svc}：${img}")
    fi
  done < <(compose_service_table)
  while read -r f; do
    [ -f "$f" ] || continue
    n_in_file=0
    while read -r ref; do
      [ -z "$ref" ] && continue
      n_in_file=$((n_in_file + 1))
      [ "$ref" = "-" ] && continue
      n_from=$((n_from + 1))
      printf '%s' "$ref" | grep -Eq "$pinned" || bad+=("${f} の FROM：${ref}")
    done < <(from_refs "$f")
    [ "$n_in_file" -eq 0 ] && bad+=("${f}：FROM を1件も読めなかった")
  done < <(build_def_files)
  [ "$n_image" -eq 0 ] && bad+=("compose.yaml から既製サービスの image: を1件も読めなかった")
  [ "$n_build" -gt 0 ] && [ "$n_from" -eq 0 ] && bad+=("自作イメージがあるのに、ビルド定義の FROM を1件も読めなかった")
  if [ "${#bad[@]}" -gt 0 ]; then
    ng 0-4 "レジストリから取得するイメージがタグとダイジェストで固定されている" "$(printf '%s\n' "${bad[@]}")"
  else
    ok 0-4 "レジストリから取得するイメージがタグとダイジェストで固定されている（compose.yaml の image: ${n_image} 件、ビルド定義の FROM ${n_from} 件）"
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

  # 0-6 評価セットの質問文（開発用と確認用）が、コード、プロンプト、スクリプト、対訳表に含まれていない
  #     質問文は実行時に読む（このファイルには写さない）。見つけたときは質問のIDとファイル名だけを表示する。
  #     確認用（eval/questions-holdout.jsonl）は、置かれていれば照らす。置かれているかどうかは 10-2 が見る。
  #     対訳表（config/glossary.yaml など）とテスト（tests/）は、target_files の対象に入っている。
  local t06="評価セットの質問文（開発用・確認用）がコード・プロンプト・スクリプト・対訳表に含まれていない"
  out="$(target_files | python3 -c '
import json, os, re, sys

def squeeze(s):
    return re.sub(r"\s+", "", s)

questions, notes = [], []
for label, path, required in (("開発用", sys.argv[1], True), ("確認用", sys.argv[2], False)):
    if not required and not os.path.exists(path):
        notes.append("%s：未配置" % label)
        continue
    try:
        part = []
        with open(path, encoding="utf-8") as f:
            for line in f:
                if line.strip():
                    d = json.loads(line)
                    part.append((d["id"], squeeze(d["question"])))
        if not part or any(not q for _, q in part):
            raise ValueError("質問文を読めなかった")
    except Exception as e:
        print("error: %s: %s" % (path, type(e).__name__))
        sys.exit(2)
    questions += part
    notes.append("%s %d 問" % (label, len(part)))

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
print("\n".join(hits) if hits else "none:" + "、".join(notes))
sys.exit(1 if hits else 0)
' eval/questions.jsonl "$HOLDOUT_QUESTIONS" 2>&1)"
  case "$out" in
    none:*) ok 0-6 "${t06}（${out#none:}）" ;;
    *)      ng 0-6 "$t06" "$out" ;;
  esac

  # 0-7 Weaviate に、企業向けの機能（Weaviate License）のライセンスキーが設定されていない（docs/archive/progress-ver0.md の表の32）
  #     Weaviate 1.41.3 のリポジトリは、wl/ の外が BSD-3-Clause、wl/ の中が Weaviate License。wl/ の機能は、
  #     ライセンスキーがあるときだけ有効になる（公式ドキュメント deploy/enterprise）。キーの設定と、企業向けの機能を
  #     有効にする環境変数が、compose にも、動いているコンテナにも無いことと、/v1/meta が Community Edition と
  #     答えることを確かめる。環境変数は名前だけを読む（値は読まない）。
  local wv_names="LICENSE_KEY LICENSE_KEY_FILE SELF_RECOVERY_ENABLED BACKUP_DEDUPE_ENABLED NAMESPACES_ENABLED AUTHENTICATION_DB_USERS_ENABLED"
  local wv_title="Weaviate にライセンスキーと企業向けの機能の設定が無い（Community Edition）" n edition
  bad=()
  for n in $wv_names; do
    grep -Eq "^[[:space:]]*(-[[:space:]]*)?[\"']?${n}[\"']?[[:space:]]*[:=]" compose.yaml && bad+=("compose.yaml に ${n} がある")
  done
  grep -Eq '^[[:space:]]*env_file:' compose.yaml && bad+=("compose.yaml に env_file がある（環境変数を外のファイルから渡す書き方。中身を確かめられない）")
  if out="$(podman inspect weaviate --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null)" && [ -n "$out" ]; then
    for n in $wv_names; do
      printf '%s\n' "$out" | cut -d= -f1 | grep -qx "$n" && bad+=("動いている weaviate コンテナに ${n} がある")
    done
  else
    bad+=("weaviate コンテナの設定を読めなかった（podman compose up -d で起動しているか確かめる）")
  fi
  edition="$(podman exec open-webui python3 -c '
import json, sys, urllib.request
try:
    d = json.load(urllib.request.urlopen(sys.argv[1] + "/v1/meta", timeout=10))
    lic = d.get("license")
    print("edition:%s" % lic.get("edition") if isinstance(lic, dict) else "license の項目が無い")
except Exception as e:
    print("error: %s" % e)
' "$WEAVIATE_INTERNAL_URL" 2>&1)"
  [ "$edition" = "edition:community" ] || bad+=("/v1/meta の license.edition が community ではない（${edition}）")
  if [ "${#bad[@]}" -gt 0 ]; then
    ng 0-7 "$wv_title" "$(printf '%s\n' "${bad[@]}")"
  else
    ok 0-7 "${wv_title}（/v1/meta の license.edition が community）"
  fi

  # 0-8 確認用の質問のファイルに、Claude Code の読み取りと編集を拒否する設定がある（ver1.0 の指示書13.3）
  check_cmd 0-8 "確認用の質問のファイルに、Claude Code の読み取りと編集を拒否する設定がある" python3 -c '
import json, sys
path = "/" + sys.argv[1]
try:
    deny = json.load(open(".claude/settings.json", encoding="utf-8")).get("permissions", {}).get("deny", [])
except (OSError, ValueError) as e:
    print(".claude/settings.json を読めなかった: %s" % e)
    sys.exit(1)
missing = [tool for tool in ("Read", "Edit") if "%s(%s)" % (tool, path) not in deny]
if missing:
    print(".claude/settings.json の deny に無い: %s" % "、".join("%s(%s)" % (tool, path) for tool in missing))
    sys.exit(1)
print("Read と Edit の両方")
' "$HOLDOUT_QUESTIONS"

  # 0-9 確認用の質問を流した結果が、ステップ13の前に無い（ver1.0 の指示書13.3。ステップ13を実装したら対象外）
  #     確認用のファイルからは ID だけを読む。結果（途中の置き場を含む）の per_question.csv と scores.json に、
  #     その ID が出てこないこと。表示するのは、結果のディレクトリ名と件数だけ。
  local t09="確認用の質問を流した結果が、ステップ13の前に無い"
  if printf '%s\n' "${IMPLEMENTED_STEPS[@]}" | grep -qx step13; then
    na 0-9 "ステップ13が実装済み"
  else
    check_cmd 0-9 "$t09" python3 -c '
import csv, json, os, sys
holdout, results = sys.argv[1], "eval/results"
if not os.path.exists(holdout):
    print("確認用：未配置")
    sys.exit(0)
try:
    ids = set()
    with open(holdout, encoding="utf-8") as f:
        for line in f:
            if line.strip():
                ids.add(str(json.loads(line)["id"]))
    if not ids:
        raise ValueError("空")
except Exception as e:
    print("確認用の質問の ID を読めなかった: %s" % type(e).__name__)
    sys.exit(1)
hits, seen = [], 0
for name in sorted(os.listdir(results)) if os.path.isdir(results) else []:
    found = set()
    for base, _, files in os.walk(os.path.join(results, name)):
        for fn in files:
            path = os.path.join(base, fn)
            try:
                if fn.endswith(".csv"):
                    with open(path, encoding="utf-8-sig", newline="") as f:
                        for row in csv.DictReader(f):
                            found |= ids & {row.get("id"), row.get("question_id")}
                elif fn.endswith(".json"):
                    with open(path, encoding="utf-8") as f:
                        data = json.load(f)
                    listed = data.get("question_ids") if isinstance(data, dict) else None
                    found |= ids & set(map(str, listed or []))
            except (OSError, ValueError, csv.Error):
                continue
    seen += 1
    if found:
        hits.append("%s（%d 問）" % (name, len(found)))
if hits:
    print("確認用の質問の ID が、結果に出てくる: %s" % "、".join(hits))
    sys.exit(1)
print("確認用 %d 問の ID は、結果の %d ディレクトリのどれにも無い" % (len(ids), seen))
' "$HOLDOUT_QUESTIONS"
  fi
}

step1() {
  local llm emb ctx out line s m c vram

  llm="$(with_tag "$(cfg_get llm model)")"
  emb="$(with_tag "$(cfg_get embedding model)")"
  ctx="$(cfg_get llm context_length)"

  echo "== ステップ1：骨組み（完了条件1） =="

  # 1-1 compose にある常駐サービスが、すべて起動している
  #     サービス名は compose.yaml から読む。都度実行のサービス（profiles: を持つもの）は数えない。
  #     常駐サービスを1件も読めなければ ×。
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
    ng 1-1 "compose にある常駐サービスがすべて起動している" "compose.yaml から常駐サービスを1件も読めなかった"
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
    ng 1-5 "Weaviate が準備完了を返す" "$(http_status_internal "${WEAVIATE_INTERNAL_URL}/v1/.well-known/ready")"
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
    problems+=("ホストから http://${WEBUI_HOST_ADDR}/ に届かない（応答: $(webui_status_from_host)）")
  fi
  if [ "${#problems[@]}" -eq 0 ]; then
    ok 1-6 "公開ポートは open-webui の ${WEBUI_HOST_ADDR} の1件だけで、ホストから応答がある"
  else
    ng 1-6 "公開ポートは open-webui の 127.0.0.1 の1件だけで、ホストから応答がある" "$(printf '%s\n' "${problems[@]}")"
  fi
}

step2() {
  local out rc rc2 t n1 n2 image src
  local small small_id="" small_project="" small_file="" not_ready=""
  local problems=()

  echo "== ステップ2：取り込み =="

  VERIFY_TMP="$(mktemp -d)"

  # 2-1 manifest の全文書について、PDFが置かれており、SHA-256 が manifest と一致する
  check_cmd 2-1 "manifest の全文書のPDFが置かれており、SHA-256 が manifest と一致する" \
    python3 -c "$STEP2_PY" pdfs

  # 2-2 ingest extract で文書ごとに pages.jsonl ができ、行数が manifest の pages と一致する
  check_cmd 2-2 "文書ごとに work/<project_id>/<doc_id>/pages.jsonl があり、行数が manifest の pages と一致する" \
    python3 -c "$STEP2_PY" pages-count

  # 2-3 中間ファイルの各行に 5.1 の項目がそろい、manifest の値と一致し、page_no が1からの連番になっている
  check_cmd 2-3 "中間ファイルの各行に 5.1 の項目がそろい、manifest の値と一致し、page_no が1からの連番になっている" \
    python3 -c "$STEP2_PY" pages-fields

  # 2-4〜2-6 は ingest を実際に動かす。本物の corpus/・work/・コレクションには書き込まない。
  # 検証用の複製には、manifest でページ数がいちばん少ない文書を使う。
  # イメージが無いまま動かすとビルド（外部への通信）が始まるので、先に有無を見る。
  if small="$(python3 -c "$STEP2_PY" smallest 2>&1)"; then
    IFS=$'\t' read -r small_id small_project small_file <<<"$small"
  fi
  image="$(compose_service_table | awk -F '\t' '$1 == "ingest" { print $4 }')"
  if [ -z "$small_id" ] || [ -z "$small_project" ] || [ -z "$small_file" ]; then
    not_ready="manifest から文書を読めなかった: ${small}"
  elif [ ! -x scripts/ingest.sh ]; then
    not_ready="scripts/ingest.sh が無い"
  elif [ -z "$image" ] || [ "$image" = "-" ]; then
    not_ready="compose.yaml に ingest サービス（image: つき）が無い"
  elif ! podman image exists "$image"; then
    not_ready="ingest のイメージ（${image}）が無い。開発機ではビルドし、持ち込み先ではバンドルから読み込む"
  fi

  # 2-4 SHA-256 が manifest と一致しないPDFを、ingest extract が拒否する（検証用の複製で確かめる）
  #     ①改変していない複製は抽出できる（対照）。②同じ複製の末尾に1バイト足すと拒否される。
  #     ①が無いと、ingest がそもそも動かないときにも「拒否した」と読めてしまう。
  local title24="SHA-256 が manifest と一致しないPDFを ingest extract が拒否する"
  if [ -n "$not_ready" ]; then
    ng 2-4 "$title24" "$not_ready"
  elif [ ! -f "corpus/${small_file}" ]; then
    ng 2-4 "$title24" "複製の元になる corpus/${small_file} が無い"
  else
    t="${VERIFY_TMP}/2-4"
    mkdir -p "${t}/corpus/$(dirname "$small_file")" "${t}/work"
    cp corpus/manifest.yaml "${t}/corpus/manifest.yaml"
    cp "corpus/${small_file}" "${t}/corpus/${small_file}"
    problems=()
    CORPUS_DIR="${t}/corpus" WORK_DIR="${t}/work" scripts/ingest.sh extract --doc "$small_id" >"${t}/log1" 2>&1 </dev/null
    rc=$?
    if [ "$rc" -ne 0 ] || [ ! -s "${t}/work/${small_project}/${small_id}/pages.jsonl" ]; then
      problems+=("対照（改変していない複製）の抽出に失敗した（終了コード ${rc}）")
      problems+=("$(tail -n 3 "${t}/log1")")
    else
      rm -rf "${t}/work"
      mkdir -p "${t}/work"
      printf 'x' >>"${t}/corpus/${small_file}"
      CORPUS_DIR="${t}/corpus" WORK_DIR="${t}/work" scripts/ingest.sh extract --doc "$small_id" >"${t}/log2" 2>&1 </dev/null
      rc=$?
      [ "$rc" -eq 0 ] && problems+=("改変したPDFなのに、終了コードが 0 だった")
      [ -e "${t}/work/${small_project}/${small_id}/pages.jsonl" ] && problems+=("改変したPDFから pages.jsonl が作られた")
    fi
    if [ "${#problems[@]}" -eq 0 ]; then
      ok 2-4 "${title24}（${small_id} の複製：そのままなら抽出でき、末尾に1バイト足すと終了コード ${rc} で拒否）"
    else
      ng 2-4 "$title24" "$(printf '%s\n' "${problems[@]}")"
    fi
  fi

  # 2-5 ingest load が、corpus/ を読めない状態でも成功する（中間ファイルだけで登録できる）
  # 2-6 ingest load を2回続けて実行しても、登録件数が変わらない
  #     どちらも検証用のコレクションで確かめる。小さい1文書の中間ファイルだけを複製して登録し、終わったら消す。
  local title25="ingest load が、corpus/ を読めない状態でも成功する（中間ファイルだけで登録できる）"
  local title26="ingest load を2回続けて実行しても、登録件数が変わらない"
  src="work/${small_project}/${small_id}/pages.jsonl"
  if [ -n "$not_ready" ]; then
    ng 2-5 "$title25" "$not_ready"
    ng 2-6 "$title26" "$not_ready"
  elif [ ! -f "$src" ]; then
    ng 2-5 "$title25" "複製の元になる中間ファイル ${src} が無い"
    ng 2-6 "$title26" "複製の元になる中間ファイル ${src} が無い"
  elif ! out="$(drop_verify_collection)"; then
    ng 2-5 "$title25" "検証用のコレクション（${VERIFY_COLLECTION}）を用意できなかった: ${out}"
    ng 2-6 "$title26" "検証用のコレクション（${VERIFY_COLLECTION}）を用意できなかった: ${out}"
  else
    t="${VERIFY_TMP}/2-5"
    mkdir -p "${t}/corpus-empty" "${t}/work/${small_project}/${small_id}"
    cp "$src" "${t}/work/${small_project}/${small_id}/pages.jsonl"
    verify_collection_used=1
    CORPUS_DIR="${t}/corpus-empty" WORK_DIR="${t}/work" scripts/ingest.sh load --collection "$VERIFY_COLLECTION" >"${t}/log1" 2>&1 </dev/null
    rc=$?
    n1="$(weaviate_q count "$VERIFY_COLLECTION")"
    if [ "$rc" -eq 0 ] && printf '%s' "$n1" | grep -Eq '^[1-9][0-9]*$'; then
      ok 2-5 "${title25}（corpus/ を空にして、検証用のコレクションに ${small_id} だけを登録。${n1} 件）"
      CORPUS_DIR="${t}/corpus-empty" WORK_DIR="${t}/work" scripts/ingest.sh load --collection "$VERIFY_COLLECTION" >"${t}/log2" 2>&1 </dev/null
      rc2=$?
      n2="$(weaviate_q count "$VERIFY_COLLECTION")"
      if [ "$rc2" -eq 0 ] && [ "$n1" = "$n2" ]; then
        ok 2-6 "${title26}（検証用のコレクションで、1回目 ${n1} 件、2回目 ${n2} 件）"
      else
        ng 2-6 "$title26" "$(printf '%s\n' "2回目の終了コード ${rc2}、1回目 ${n1} 件、2回目 ${n2} 件" "$(tail -n 3 "${t}/log2")")"
      fi
    else
      ng 2-5 "$title25" "$(printf '%s\n' "終了コード ${rc}、検証用のコレクションの件数 ${n1}" "$(tail -n 3 "${t}/log1")")"
      ng 2-6 "$title26" "1回目の登録（2-5）が失敗したので、比べられない"
    fi
    if out="$(drop_verify_collection)"; then
      verify_collection_used=0
    else
      echo "注意：検証用のコレクション（${VERIFY_COLLECTION}）を消せなかった: $(one_line "$out")" >&2
    fi
  fi

  # 2-7〜2-9 は本物のコレクションを読むだけ（書き込まない）
  weaviate_q schema "$COLLECTION" >"${VERIFY_TMP}/schema"
  weaviate_q objects "$COLLECTION" >"${VERIFY_TMP}/objects"
  weaviate_q bm25 "$COLLECTION" "$BM25_TEST_WORD" text >"${VERIFY_TMP}/bm25"

  # 2-7 登録された文書の doc_id の集合が、manifest と一致する
  check_cmd 2-7 "登録された文書の doc_id の集合が manifest と一致する" \
    python3 -c "$STEP2_PY" doc-ids "${VERIFY_TMP}/schema" "${VERIFY_TMP}/objects" "$COLLECTION"

  # 2-8 登録されたチャンクに 5.1 のメタデータがそろい、ページをまたぐチャンクが1件以上ある
  check_cmd 2-8 "登録されたチャンクに 5.1 のメタデータがそろい、ページをまたぐチャンクが1件以上ある" \
    python3 -c "$STEP2_PY" chunks "${VERIFY_TMP}/schema" "${VERIFY_TMP}/objects" "$COLLECTION"

  # 2-9 日本語のキーワードだけの検索（ベクトルを使わない）で、日本語文書のチャンクが返る（kagome_ja が効いている）
  check_cmd 2-9 "日本語のキーワードだけの検索で、日本語文書のチャンクが返る" \
    python3 -c "$STEP2_PY" bm25 "${VERIFY_TMP}/schema" "${VERIFY_TMP}/bm25" "$COLLECTION" "$BM25_TEST_WORD"

  # 2-10 Weaviate の接続先（config.yaml の weaviate_url）を読むコードが1箇所だけである（原則4）
  #      設定のキー名を含むファイルが、config.yaml とこのファイルを除いて、ちょうど1つであること。
  out="$(target_files | xargs -0 -r grep -IlF -- 'weaviate_url' 2>/dev/null | grep -vxF -e './config.yaml' -e './scripts/verify.sh' | sort)"
  if [ -z "$out" ]; then
    ng 2-10 "Weaviate の接続先（weaviate_url）を読むコードが1箇所だけである" "weaviate_url を読むコードが見つからない"
  elif [ "$(printf '%s\n' "$out" | wc -l)" -ne 1 ]; then
    ng 2-10 "Weaviate の接続先（weaviate_url）を読むコードが1箇所だけである" "複数のファイルにある: $(one_line "$out")"
  else
    ok 2-10 "Weaviate の接続先（weaviate_url）を読むコードが1箇所だけである（${out}）"
  fi
}

step3() {
  local out out2 rec state title model_id="" not_ready="" env_file expected_url prompt_path

  echo "== ステップ3：質問応答（完了条件2） =="

  STEP3_TMP="$(mktemp -d)"

  # 3-1 rag-api が起動しており、GET /v1/models がモデルを1件以上返す
  #     起動直後に実行しても × にしないよう、応答が返るまで少し待つ。
  title="rag-api が起動しており、GET /v1/models がモデルを1件以上返す"
  rec="${STEP3_TMP}/3-1.json"
  state="$(podman ps -a --filter "label=io.podman.compose.project=${COMPOSE_PROJECT}" \
    --format '{{index .Labels "io.podman.compose.service"}} {{.State}}' 2>/dev/null \
    | awk '$1 == "rag-api" { print $2; exit }')"
  if [ "$state" != "running" ]; then
    ng 3-1 "$title" "rag-api のコンテナが起動していない（状態：${state:-コンテナが無い}）"
    not_ready="rag-api が起動していない（3-1）"
  else
    wait_for 60 ragapi_ready
    ragapi_q "$rec" get "${RAG_API_INTERNAL_URL}/v1/models"
    if out="$(python3 -c "$STEP3_PY" models "$rec" 2>&1)"; then
      ok 3-1 "${title}（$(one_line "$out")）"
      model_id="$(python3 -c "$STEP3_PY" model-id "$rec" 2>/dev/null)"
    else
      ng 3-1 "$title" "$out"
      not_ready="GET /v1/models からモデルの id を得られなかった（3-1）"
    fi
  fi

  # 3-2〜3-4 は、出典の文書名とページを manifest と照らす。題名・言語・ページ数の一覧を先に作る。
  if [ -z "$not_ready" ] && ! python3 -c "$STEP2_PY" titles >"${STEP3_TMP}/titles.json" 2>"${STEP3_TMP}/titles.err"; then
    not_ready="manifest から題名の一覧を作れなかった: $(one_line "$(cat "${STEP3_TMP}/titles.json" "${STEP3_TMP}/titles.err" 2>/dev/null)")"
  fi

  # 3-2 stream: false で日本語の質問をすると、日本語の回答が返り、末尾に出典（文書名とページ）が付く
  step3_ask 3-2 "stream: false で日本語の質問をすると、日本語の回答が返り、末尾に出典（文書名とページ）が付く" \
    answer "$STEP3_QUESTION_JA" - "$model_id" "$not_ready"

  # 3-3 同じ質問を stream: true で送ると、分割された応答が届き、つなげた本文の末尾に出典が付く
  step3_ask 3-3 "同じ質問を stream: true で送ると、分割された応答が届き、つなげた本文の末尾に出典が付く" \
    stream "$STEP3_QUESTION_JA" - "$model_id" "$not_ready"

  # 3-4 答えが英語の文書にしか無い質問でも、回答が日本語で返る
  #     「分かりません」だけの回答では通さない。出典に英語の文書（manifest の lang が en）があることまで確かめる。
  step3_ask 3-4 "答えが英語の文書にしか無い質問でも、回答が日本語で返る（出典に英語の文書がある）" \
    answer "$STEP3_QUESTION_EN" en "$model_id" "$not_ready"

  # 3-5 open-webui コンテナから rag-api の /v1/models に届く。接続先は rag-api だけで、Ollama への直接接続は無効
  #     設定は、open-webui コンテナの中から見える環境変数で確かめる（ENABLE_PERSISTENT_CONFIG が無効なら、これが実際の設定になる）。
  title="open-webui コンテナから rag-api の /v1/models に届く。接続先は rag-api だけで、Ollama への直接接続は無効になっている"
  expected_url="${RAG_API_INTERNAL_URL}/v1"
  env_file="${STEP3_TMP}/webui-env.json"
  rec="${STEP3_TMP}/3-5.json"
  ragapi_q "$env_file" env OPENAI_API_BASE_URL OPENAI_API_BASE_URLS ENABLE_OPENAI_API ENABLE_OLLAMA_API ENABLE_PERSISTENT_CONFIG
  if ! out="$(python3 -c "$STEP3_PY" webui-env "$env_file" "$expected_url" 2>&1)"; then
    ng 3-5 "$title" "$out"
  else
    # 接続先が想定どおりと分かってから送る（想定と違う接続先には、何も送らない）
    ragapi_q "$rec" get "${expected_url}/models"
    if out2="$(python3 -c "$STEP3_PY" models "$rec" 2>&1)"; then
      ok 3-5 "${title}（$(one_line "$out")、$(one_line "$out2")）"
    else
      ng 3-5 "$title" "open-webui コンテナから ${expected_url}/models に届かない: ${out2}"
    fi
  fi

  # 3-6 config.yaml の prompts.system が指すファイルがあり、その本文がコードに重複して書かれていない
  #     プロンプトの各行（行頭の箇条書きなどの記号と空白を除いて15字以上）が、ほかのコード・スクリプト・compose・プロンプトに出てこないこと。
  title="config.yaml の prompts.system が指すファイルがあり、その本文がコードに重複して書かれていない"
  prompt_path="$(cfg_get prompts system)"
  if out="$(target_files | python3 -c "$STEP3_PY" prompt "$prompt_path" 2>&1)"; then
    ok 3-6 "${title}（$(one_line "$out")）"
  else
    ng 3-6 "$title" "$out"
  fi
}

step4() {
  local state name stream i rec user before after tid model_id="" not_ready="" run_id title
  local t1 t2 t3 t4 t5 t6

  echo "== ステップ4：トレース（完了条件3） =="

  STEP4_TMP="$(mktemp -d)"

  t1="回答の応答に trace_id が含まれる（stream なし・あり）"
  t2="その trace_id の行が、traces/ にちょうど1行ある"
  t3="その行に 5.3 の表の全項目がそろい、retrieved の各要素に chunk_id・doc_id・ページ・スコア・本文がある（登録内容、送った質問、返った回答と一致する）"
  t4="Open WebUI が転送する利用者のヘッダを付けて送ると、その値が user に記録される"
  t5="config に、その回答で使った LLM名・埋め込みモデル名・top-k・チャンク設定が入っている"
  t6="trace_id を渡すと、その1件（拾ったチャンク、プロンプト、回答）を表示するコマンドがある"

  # 前提：rag-api が起動していて、モデルの id が分かること（確かめるのは 3-1。ここでは、送れるかどうかだけを見る）
  state="$(podman ps -a --filter "label=io.podman.compose.project=${COMPOSE_PROJECT}" \
    --format '{{index .Labels "io.podman.compose.service"}} {{.State}}' 2>/dev/null \
    | awk '$1 == "rag-api" { print $2; exit }')"
  if [ "$state" != "running" ]; then
    not_ready="rag-api のコンテナが起動していない（状態：${state:-コンテナが無い}）"
  else
    wait_for 60 ragapi_ready
    ragapi_q "${STEP4_TMP}/models.json" get "${RAG_API_INTERNAL_URL}/v1/models"
    model_id="$(python3 -c "$STEP3_PY" model-id "${STEP4_TMP}/models.json" 2>/dev/null)" || model_id=""
    [ -z "$model_id" ] && not_ready="GET /v1/models からモデルの id を得られなかった"
  fi
  if [ -n "$not_ready" ]; then
    # 質問を送れないので、6件とも確かめられない。飛ばさずに × にする
    ng 4-1 "$t1" "$not_ready"
    ng 4-2 "$t2" "$not_ready"
    ng 4-3 "$t3" "$not_ready"
    ng 4-4 "$t4" "$not_ready"
    ng 4-5 "$t5" "$not_ready"
    ng 4-6 "$t6" "$not_ready"
    return
  fi

  # 質問を、stream なし・ありで1回ずつ送る。要求ごとに、その要求だけの利用者の値をヘッダに付ける
  # （トレースの行を、trace_id とは別の手がかりでも1行に決められる。4-2、4-4）。
  # 回答が返らなかったとき（LLM が本文を返さなかった、など）は、利用者の値を変えて送り直す。
  # トレースは消さない。ここで送った質問も、記録として残る（13.2）。
  run_id="verify-step4-$(date +%s)-$$"
  for name in nostream stream; do
    stream=0
    [ "$name" = "stream" ] && stream=1
    rec="${STEP4_TMP}/${name}.json"
    for i in $(seq 1 "$STEP4_ATTEMPTS"); do
      user="${run_id}-${name}-${i}"
      before="$(date +%s.%N)"
      ragapi_q "$rec" chat "${RAG_API_INTERNAL_URL}/v1/chat/completions" "$model_id" "$stream" "$STEP3_QUESTION_JA" \
        "$WEBUI_USER_ID_HEADER" "$user"
      after="$(date +%s.%N)"
      python3 -c "$STEP4_PY" meta "$STEP4_TMP" "$name" "$user" "$before" "$after" "$stream" "$i" \
        "$WEBUI_USER_ID_HEADER" "$STEP3_QUESTION_JA"
      python3 -c "$STEP4_PY" answered "$STEP4_TMP" "$name" >/dev/null 2>&1 && break
    done
  done

  # 照らす相手：Weaviate の登録内容（4-3、4-5）と、open-webui の設定（4-4）
  weaviate_q objects "$COLLECTION" >"${STEP4_TMP}/objects.jsonl"
  ragapi_q "${STEP4_TMP}/webui-env.json" env ENABLE_FORWARD_USER_INFO_HEADERS FORWARD_USER_INFO_HEADER_USER_ID
  ragapi_q "${STEP4_TMP}/webui-env-set.json" env-set FORWARD_USER_INFO_HEADER_JWT_SECRET

  # 4-1 回答の応答に trace_id が含まれる（stream の true / false 両方）
  #     stream なしは JSON の最上位、stream ありは data: の JSON のすべてに、同じ値があること。
  step4_check 4-1 "$t1"

  # 4-2 その trace_id の行が、traces/ にちょうど1行ある
  #     ホストの traces/*.jsonl を全部読む。行ができるのを待つことはしない（応答が終わった時点で、行があること）。
  step4_check 4-2 "$t2"

  # 4-3 その行に 5.3 の項目がそろっている。retrieved の各要素に chunk_id、doc_id、page_start、page_end、スコア、本文がある
  #     項目があるだけでなく、中身が、Weaviate の登録内容、送った質問、プロンプトのファイル、返った回答と合っていること。
  step4_check 4-3 "$t3" "$(cfg_get prompts system)"

  # 4-4 Open WebUI が転送する利用者のヘッダを付けて送ると、その値が user に記録される
  #     open-webui が、そのヘッダを実際に送る設定になっていることも、コンテナの環境変数で確かめる。
  step4_check 4-4 "$t4" "$WEBUI_USER_ID_HEADER"

  # 4-5 config に、その回答で実際に使った LLM名、埋め込みモデル名、top-k、チャンク設定が入っている
  step4_check 4-5 "$t5" "$(cfg_get llm model)" "$(cfg_get embedding model)" "$(cfg_get retrieval top_k)" \
    "$(cfg_get chunk size)" "$(cfg_get chunk overlap)"

  # 4-6 trace_id を渡すと、その1件（拾ったチャンク、プロンプト、回答）を表示するコマンドがある
  #     出力は置き場に取り、表示しない。存在しない trace_id を渡したときに、失敗で終わることも確かめる。
  if [ ! -x scripts/trace.sh ]; then
    ng 4-6 "$t6" "scripts/trace.sh が無い（または、実行できない）"
  else
    while read -r name tid; do
      [ -z "$name" ] && continue
      [ "$tid" = "-" ] && continue
      scripts/trace.sh show "$tid" >"${STEP4_TMP}/show-${name}.txt" 2>"${STEP4_TMP}/show-${name}.err" </dev/null
      echo "$?" >"${STEP4_TMP}/show-${name}.code"
    done < <(python3 -c "$STEP4_PY" ids "$STEP4_TMP" 2>/dev/null)
    step4_check 4-6 "$t6"
  fi
}

# ---- ステップ5の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
# 評価セットの質問文・正解、回答、拾ったチャンクの中身は表示しない（ID、件数、点数、ファイル名だけ）。
# 結果の形（ragstack/eval/report.py が書く）：
#   eval/results/<run_id>/scores.json       集計。scope は full（全問）か subset（絞った実行）
#   eval/results/<run_id>/per_question.csv  1問1行。指標の欄は、点数（0〜1）か「採点不能」か「対象外」
#   途中の実行は eval/results/.running-<run_id>/ にあり、ここでは見ない（名前が . で始まるものは結果に数えない）。
#   pick-ids                        絞った実行に使う ID を2つ表示する（答えのある質問と、無い質問の、それぞれ先頭）
#   list                            eval/results/ にあるディレクトリ名を1行ずつ（. で始まるものも含む）
#   full                            全問の完了済みの結果のうち、最新のものの run_id を表示する（無ければ終了コード1）
#   5-1 <終了コード> <出力の控え> <ID> <ID> <実行の前の list の控え>
#   5-2〜5-6 <run_id>
#   5-7 <selfcheck の出力の控え>      compose.yaml の eval サービスの定義と、コンテナの中での確かめの結果
STEP5_PY="$(cat <<'PY'
import csv, json, math, os, re, sys

QUESTIONS = "eval/questions.jsonl"
RESULTS = "eval/results"
TRACES_DIR = "traces"
RAGAS_METRICS = ["faithfulness", "context_precision", "context_recall", "answer_relevancy"]
OWN_METRICS = ["source_match", "refusal_accuracy"]
METRICS = RAGAS_METRICS + OWN_METRICS
COUNT_KEYS = ["scored", "unscorable", "not_applicable"]
UNSCORABLE, NOT_APPLICABLE = "採点不能", "対象外"
CSV_COLUMNS = ["id", "type", "tags", "answerable", "trace_id", "result"] + METRICS + ["config"]
USER_PREFIX = "eval:"
TRACE_ID = re.compile(r"[0-9a-f]{32}")
RUN_ID = re.compile(r"[0-9]{8}-[0-9]{6}-(full|subset)")
TOLERANCE = 1e-6


class Fail(Exception):
    pass


def is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def load_questions():
    rows = []
    try:
        with open(QUESTIONS, encoding="utf-8") as f:
            for raw in f:
                if raw.strip():
                    rows.append(json.loads(raw))
    except (OSError, ValueError) as e:
        raise Fail("評価セット（%s）を読めなかった: %s（人が配置する）" % (QUESTIONS, e))
    if not rows:
        raise Fail("評価セット（%s）が空" % QUESTIONS)
    return rows


def result_dirs(include_hidden=False):
    try:
        names = sorted(os.listdir(RESULTS))
    except OSError:
        return []
    return [n for n in names if os.path.isdir(os.path.join(RESULTS, n)) and (include_hidden or not n.startswith("."))]


def load_scores(run_id):
    path = os.path.join(RESULTS, run_id, "scores.json")
    try:
        with open(path, encoding="utf-8") as f:
            scores = json.load(f)
    except (OSError, ValueError) as e:
        raise Fail("%s を読めなかった: %s" % (path, e))
    if not isinstance(scores, dict):
        raise Fail("%s が、JSON のオブジェクトではない" % path)
    return scores


def load_rows(run_id):
    path = os.path.join(RESULTS, run_id, "per_question.csv")
    try:
        with open(path, encoding="utf-8", newline="") as f:
            reader = csv.DictReader(f)
            rows = list(reader)
            columns = reader.fieldnames or []
    except (OSError, csv.Error) as e:
        raise Fail("%s を読めなかった: %s" % (path, e))
    missing = [c for c in CSV_COLUMNS if c not in columns]
    if missing:
        raise Fail("%s に列が無い: %s" % (path, ", ".join(missing)))
    return rows


def find_full():
    """全問の完了済みの結果のうち、最新のもの（名前が日時で始まるので、名前の順で最後）。"""
    found = []
    for name in result_dirs():
        try:
            scores = load_scores(name)
        except Fail:
            continue
        if scores.get("scope") == "full" and scores.get("run_id") == name:
            found.append(name)
    return found[-1] if found else None


def cell(value):
    """per_question.csv の指標の欄を（種類, 値）にする。種類は scored・unscorable・not_applicable・bad。"""
    if value == UNSCORABLE:
        return "unscorable", None
    if value == NOT_APPLICABLE:
        return "not_applicable", None
    try:
        number = float(value)
    except (TypeError, ValueError):
        return "bad", None
    if not math.isfinite(number) or not 0 <= number <= 1:
        return "bad", None
    return "scored", number


def summarize(rows, metric):
    out = {"scored": 0, "unscorable": 0, "not_applicable": 0}
    total = 0.0
    for row in rows:
        kind, number = cell(row.get(metric))
        if kind == "bad":
            raise Fail("per_question.csv の %s の %s が、0〜1 の数でも「%s」「%s」でもない"
                       % (row.get("id"), metric, UNSCORABLE, NOT_APPLICABLE))
        out[kind] += 1
        if kind == "scored":
            total += number
    out["mean"] = total / out["scored"] if out["scored"] else None
    return out


def check_block(where, block, expected, problems):
    """scores.json の1指標ぶん（mean と3つの件数）を、per_question.csv から計算し直した値と照らす。"""
    if not isinstance(block, dict):
        problems.append("%s が無い" % where)
        return
    for key in COUNT_KEYS:
        if block.get(key) != expected[key] or isinstance(block.get(key), bool):
            problems.append("%s の %s（%s）が、per_question.csv から数えた値（%d）と違う"
                            % (where, key, block.get(key), expected[key]))
    mean = block.get("mean", "無い")
    if expected["mean"] is None:
        if mean is not None:
            problems.append("%s の mean が null ではない（採点した問が無いのに）" % where)
    elif not is_number(mean) or not 0 <= mean <= 1:
        problems.append("%s の mean が、0〜1 の数ではない" % where)
    elif abs(mean - expected["mean"]) > TOLERANCE:
        problems.append("%s の mean（%.4f）が、per_question.csv から計算した値（%.4f）と違う"
                        % (where, mean, expected["mean"]))


def tags_of(row):
    return [t for t in (row.get("tags") or "").split(";") if t]


def scan_traces(wanted):
    """traces/ の全行から、wanted の trace_id の行を集める。戻り値は trace_id → 行の並び。"""
    found = {t: [] for t in wanted}
    try:
        names = sorted(n for n in os.listdir(TRACES_DIR) if n.endswith(".jsonl"))
    except OSError as e:
        raise Fail("トレースの置き場（%s）を読めなかった: %s" % (TRACES_DIR, e))
    for name in names:
        with open(os.path.join(TRACES_DIR, name), encoding="utf-8", errors="replace") as f:
            for raw in f:
                try:
                    line = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(line, dict) and line.get("trace_id") in found:
                    found[line["trace_id"]].append(line)
    return found


def cmd_5_1(code, out_path, id_a, id_b, before_path):
    problems = []
    if code != "0":
        try:
            with open(out_path, encoding="utf-8", errors="replace") as f:
                tail = " ／ ".join(l.strip() for l in f.read().strip().split("\n")[-3:])
        except OSError:
            tail = ""
        raise Fail("絞った eval run が完走しなかった（終了コード %s）: %s" % (code, tail[:400]))
    with open(before_path, encoding="utf-8") as f:
        before = set(f.read().split())
    new = [n for n in result_dirs() if n not in before]
    if len(new) != 1:
        raise Fail("絞った実行の結果のディレクトリが、ちょうど1つ増えていない（増えたのは %d）" % len(new))
    run_id = new[0]
    if not RUN_ID.fullmatch(run_id) or not run_id.endswith("-subset"):
        problems.append("結果のディレクトリ名（%s）が、<日時>-subset の形ではない" % run_id)
    scores, rows = load_scores(run_id), load_rows(run_id)
    if scores.get("scope") != "subset":
        problems.append("scores.json の scope が subset ではない（%s）" % scores.get("scope"))
    if scores.get("run_id") != run_id:
        problems.append("scores.json の run_id が、ディレクトリ名と違う")
    if scores.get("question_count") != 2:
        problems.append("scores.json の question_count が 2 ではない（%s）" % scores.get("question_count"))
    if sorted(r.get("id") for r in rows) != sorted([id_a, id_b]):
        problems.append("per_question.csv の ID が、指定した2問と違う（%d 行）" % len(rows))
    if find_full() == run_id:
        problems.append("絞った実行の結果が、全問の結果として拾われる")
    left = [n for n in result_dirs(True) if n.startswith(".running-") and n not in before]
    if left:
        problems.append("完走したのに、途中の置き場が残っている（%s）" % ", ".join(left))
    return problems, "%s に scores.json（scope: subset、2 問）と per_question.csv（2 行）。全問の結果とは、scope とディレクトリ名で区別される" % run_id


def cmd_5_2(run_id):
    questions, rows = load_questions(), load_rows(run_id)
    problems = []
    if len(rows) != len(questions):
        problems.append("per_question.csv が %d 行で、評価セットの %d 問と違う" % (len(rows), len(questions)))
    ids, want = [r.get("id") for r in rows], [q.get("id") for q in questions]
    if sorted(ids) != sorted(want):
        problems.append("per_question.csv の ID の集合が、評価セットと違う（足りない %d、余分 %d）"
                        % (len(set(want) - set(ids)), len(set(ids) - set(want))))
    if len(set(ids)) != len(ids):
        problems.append("per_question.csv に、同じ ID が2行以上ある")
    return problems, "%s の per_question.csv が %d 行で、評価セットの %d 問と ID が一致" % (run_id, len(rows), len(questions))


def cmd_5_3(run_id):
    questions = {q.get("id"): q for q in load_questions()}
    rows = load_rows(run_id)
    problems = []
    bad = [r.get("id") for r in rows if not TRACE_ID.fullmatch(r.get("trace_id") or "")]
    if bad:
        problems.append("trace_id が無い（または形が違う）行がある: %s" % ", ".join(map(str, bad[:5])))
    ids = [r["trace_id"] for r in rows if TRACE_ID.fullmatch(r.get("trace_id") or "")]
    if len(set(ids)) != len(ids):
        problems.append("同じ trace_id が、2問以上に書かれている")
    traces = scan_traces(set(ids))
    for row in rows:
        lines = traces.get(row.get("trace_id"))
        if lines is None:
            continue
        if len(lines) != 1:
            problems.append("%s の trace_id の行が、traces/ に %d 行ある（1行のはず）" % (row.get("id"), len(lines)))
            continue
        line = lines[0]
        if line.get("user") != USER_PREFIX + run_id:
            problems.append("%s のトレースの user が %s%s ではない" % (row.get("id"), USER_PREFIX, run_id))
        question = questions.get(row.get("id"), {}).get("question")
        if question is None or line.get("question") != question:
            problems.append("%s のトレースの question が、評価セットの質問と違う" % row.get("id"))
        if line.get("result") != row.get("result"):
            problems.append("%s の result（%s）が、トレース（%s）と違う" % (row.get("id"), row.get("result"), line.get("result")))
    return problems, "%d 行すべての trace_id が traces/ に1行ずつあり、user が %s%s、質問が評価セットと一致" % (len(rows), USER_PREFIX, run_id)


def cmd_5_4(run_id):
    scores, rows = load_scores(run_id), load_rows(run_id)
    questions = load_questions()
    problems = []
    metrics = scores.get("metrics")
    if not isinstance(metrics, dict):
        raise Fail("scores.json に metrics が無い")
    for metric in METRICS:
        check_block("metrics.%s" % metric, metrics.get(metric), summarize(rows, metric), problems)
    types = sorted({q.get("type") for q in questions})
    tags = sorted({t for q in questions for t in q.get("tags") or []})
    for key, names, pick in (("by_type", types, lambda r, n: r.get("type") == n),
                             ("by_tag", tags, lambda r, n: n in tags_of(r))):
        group = scores.get(key)
        if not isinstance(group, dict):
            problems.append("scores.json に %s が無い" % key)
            continue
        for name in names:
            part = [r for r in rows if pick(r, name)]
            block = group.get(name)
            if not isinstance(block, dict):
                problems.append("%s に %s が無い" % (key, name))
                continue
            if block.get("question_count") != len(part):
                problems.append("%s.%s の question_count（%s）が、%d ではない" % (key, name, block.get("question_count"), len(part)))
            for metric in METRICS:
                check_block("%s.%s.%s" % (key, name, metric), block.get(metric), summarize(part, metric), problems)
    shown = "、".join("%s %s" % (m, "－" if metrics[m].get("mean") is None else "%.2f" % metrics[m]["mean"])
                     for m in METRICS if isinstance(metrics.get(m), dict))
    return problems, "RAGAS の4指標・出典一致率・「分からない」正答率（%s）と、種類別 %d 種・タグ別 %d 種の集計があり、per_question.csv から計算し直した値と合う" % (shown, len(types), len(tags))


def cmd_5_5(run_id):
    scores, rows = load_scores(run_id), load_rows(run_id)
    metrics = scores.get("metrics") if isinstance(scores.get("metrics"), dict) else {}
    problems, shown = [], []
    for metric in METRICS:
        block = metrics.get(metric)
        if not isinstance(block, dict) or any(not isinstance(block.get(k), int) or isinstance(block.get(k), bool)
                                              or block[k] < 0 for k in COUNT_KEYS):
            problems.append("metrics.%s に、件数（%s）がそろっていない" % (metric, ", ".join(COUNT_KEYS)))
            continue
        if sum(block[k] for k in COUNT_KEYS) != len(rows):
            problems.append("metrics.%s の件数の合計が、問数（%d）と違う" % (metric, len(rows)))
        if block["scored"] == 0:
            problems.append("metrics.%s は、採点できた問が 1 つも無い（採点不能 %d、対象外 %d）"
                            % (metric, block["unscorable"], block["not_applicable"]))
        if block != {**block, **{k: summarize(rows, metric)[k] for k in COUNT_KEYS}}:
            problems.append("metrics.%s の件数が、per_question.csv と違う" % metric)
        shown.append("%s %d/%d/%d" % (metric, block["scored"], block["unscorable"], block["not_applicable"]))
    return problems, "指標ごとの件数（採点した数/採点不能/対象外）：%s。全問が採点不能の指標は無い" % "、".join(shown)


def cmd_5_6(run_id):
    scores, rows = load_scores(run_id), load_rows(run_id)
    problems = []
    config = scores.get("config")
    if not isinstance(config, dict):
        raise Fail("scores.json に config（実行時設定）が無い")
    for section, key in (("llm", "model"), ("llm", "context_length"), ("embedding", "model"), ("retrieval", "top_k"),
                         ("retrieval", "hybrid_alpha"), ("chunk", "size"), ("chunk", "overlap"),
                         ("eval", "judge_llm_model"), ("eval", "judge_embedding_model"),
                         ("eval", "judge_reasoning_effort")):   # 採点役の思考の扱い（点数の出方に効く）
        if not isinstance(config.get(section), dict) or config[section].get(key) in (None, ""):
            problems.append("config に %s.%s が無い" % (section, key))
    # 回答の側の設定は、トレースに残った値（その回答で実際に使った設定）と同じであること
    ids = [r["trace_id"] for r in rows if TRACE_ID.fullmatch(r.get("trace_id") or "")]
    answering = {k: v for k, v in config.items() if k != "eval"}
    differ = 0
    for lines in scan_traces(set(ids)).values():
        if len(lines) == 1 and lines[0].get("config") != answering:
            differ += 1
    if differ:
        problems.append("config（eval を除く）が、トレースの config と違う（%d 問）" % differ)
    for row in rows:
        try:
            if json.loads(row.get("config") or "") != config:
                problems.append("per_question.csv の %s の config が、scores.json と違う" % row.get("id"))
                break
        except ValueError:
            problems.append("per_question.csv の %s の config を、JSON として読めない" % row.get("id"))
            break
    code = scores.get("code")
    if not isinstance(code, dict):
        raise Fail("scores.json に code（コードの版）が無い")
    commit, dirty = code.get("commit"), code.get("dirty_files")
    if not (isinstance(commit, str) and re.fullmatch(r"[0-9a-f]{40}", commit)):
        problems.append("code.commit が、コミット ID（16進 40 桁）ではない")
    if not (dirty == "不明" or (isinstance(dirty, list) and all(isinstance(p, str) and p for p in dirty))):
        problems.append("code.dirty_files が、ファイルの一覧でも「不明」でもない")
    if scores.get("question_count") != len(rows) or isinstance(scores.get("question_count"), bool):
        problems.append("question_count（%s）が、per_question.csv の行数（%d）と違う" % (scores.get("question_count"), len(rows)))
    detail = "実行時設定（LLM %s、埋め込み %s、top_k %s、採点役 %s）、コミット %s、未コミットの変更 %s、問数 %s" % (
        (config.get("llm") or {}).get("model"), (config.get("embedding") or {}).get("model"),
        (config.get("retrieval") or {}).get("top_k"),
        "%s・思考 %s" % ((config.get("eval") or {}).get("judge_llm_model"), (config.get("eval") or {}).get("judge_reasoning_effort")),
        str(commit)[:7], "不明" if dirty == "不明" else "%d 件" % len(dirty or []), scores.get("question_count"))
    print("commit %s" % commit, file=sys.stderr)
    return problems, detail


def compose_eval():
    """compose.yaml の eval サービスの定義から、ネットワーク、ポートの有無、環境変数を読む（字下げで読む）。"""
    with open("compose.yaml", encoding="utf-8") as f:
        lines = f.read().split("\n")
    block, on = [], False
    for line in lines:
        if re.match(r"^  eval:\s*(#.*)?$", line):
            on = True
            continue
        if on and re.match(r"^ {0,2}\S", line) and not line.strip().startswith("#"):
            break
        if on:
            block.append(line)
    if not block:
        raise Fail("compose.yaml に eval サービスが無い")
    keys, current = {}, None
    for line in block:
        m = re.match(r"^    ([A-Za-z_]+):\s*(.*)$", line)
        if m:
            current = m.group(1)
            keys[current] = [m.group(2).split(" #")[0].strip()] if m.group(2).split(" #")[0].strip() else []
        elif current and line.strip() and not line.strip().startswith("#"):
            keys[current].append(line.split(" #")[0].strip())
    return keys


def cmd_5_7(check_path):
    keys = compose_eval()
    problems = []
    networks = [n.lstrip("- ").strip() for n in keys.get("networks", [])]
    if networks != ["rag-internal"]:
        problems.append("compose.yaml の eval の networks が rag-internal だけではない（%s）" % ", ".join(networks))
    for key in ("ports", "network_mode", "extra_hosts", "dns"):
        if key in keys:
            problems.append("compose.yaml の eval に %s がある" % key)
    env = {}
    for item in keys.get("environment", []):
        name, _, value = item.lstrip("- ").partition(":" if ":" in item and "=" not in item.split(":")[0] else "=")
        env[name.strip()] = value.strip().strip("\"'")
    if env.get("RAGAS_DO_NOT_TRACK") != "true":
        problems.append("compose.yaml の eval の RAGAS_DO_NOT_TRACK が true ではない（%s）" % env.get("RAGAS_DO_NOT_TRACK"))
    with open("compose.yaml", encoding="utf-8") as f:
        text = f.read()
    if not re.search(r"^networks:\n(?:.*\n)*?  rag-internal:\n(?:    .*\n)*?    internal: true", text, re.M):
        problems.append("compose.yaml の rag-internal が、内部専用（internal: true）になっていない")
    try:
        with open(check_path, encoding="utf-8") as f:
            check = json.loads(f.read().strip().split("\n")[-1])
    except (OSError, ValueError, IndexError) as e:
        raise Fail("eval のコンテナの中での確かめ（scripts/eval.sh selfcheck）の結果を読めなかった: %s" % e)
    if check.get("ragas_do_not_track") is not True:
        problems.append("eval のコンテナの中で、ragas が利用統計を「送る」と判定している")
    if check.get("env") != "true":
        problems.append("eval のコンテナの環境変数 RAGAS_DO_NOT_TRACK が true ではない")
    if check.get("default_route") is not False:
        problems.append("eval のコンテナに、外へ出る経路（デフォルト経路）がある")
    if check.get("outside_reachable") is not False:
        problems.append("eval のコンテナから、外部のアドレスに接続できる")
    return problems, "eval のネットワークは rag-internal（内部専用）だけで、ポートの公開は無い。RAGAS_DO_NOT_TRACK は true で、コンテナの中の ragas（%s）も「送らない」と判定。コンテナに外へ出る経路が無い" % check.get("ragas_version")


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "pick-ids":
            questions = load_questions()
            yes = [q["id"] for q in questions if q.get("answerable") is True]
            no = [q["id"] for q in questions if q.get("answerable") is False]
            if not yes or not no:
                raise Fail("評価セットに、答えのある質問と無い質問の両方が無い")
            print(yes[0], no[0])
            return 0
        if cmd == "list":
            print("\n".join(result_dirs(True)))
            return 0
        if cmd == "full":
            run_id = find_full()
            if run_id is None:
                raise Fail("全問を流した結果が eval/results/ に無い（scripts/eval.sh run で全問の評価を実行する。時間がかかるので、検証の外で行う）")
            print(run_id)
            return 0
        table = {"5-1": cmd_5_1, "5-2": cmd_5_2, "5-3": cmd_5_3, "5-4": cmd_5_4, "5-5": cmd_5_5, "5-6": cmd_5_6,
                 "5-7": cmd_5_7}
        problems, detail = table[cmd](*args)
    except Fail as e:
        print(e)
        return 1
    except Exception as e:
        print("検査を実行できなかった: %s: %s" % (type(e).__name__, e))
        return 1
    if problems:
        print("\n".join(list(dict.fromkeys(problems))[:8]))
        return 1
    print(detail)
    return 0


sys.exit(main())
PY
)"

# ステップ5の検査を1件実行して、○× を表示する。
#   $1 ID  $2 確かめたこと  $3 以降は STEP5_PY に渡す引数
step5_check() {
  local id="$1" title="$2" out
  shift 2
  if out="$(python3 -c "$STEP5_PY" "$id" "$@" 2>/dev/null)"; then
    ok "$id" "${title}（$(one_line "$out")）"
  else
    ng "$id" "$title" "$out"
  fi
}

# 検証が作った、絞った実行の結果を消す（13.2）。消すのは、実行の前には無かった、名前が -subset で終わるものだけ。
# 全問の結果と、検証より前からあるものには触れない。トレースは消さない。
step5_remove_subset() {
  local name
  [ -n "$STEP5_TMP" ] && [ -f "${STEP5_TMP}/before.txt" ] || return 0
  while read -r name; do
    [ -z "$name" ] && continue
    grep -qxF -- "$name" "${STEP5_TMP}/before.txt" && continue
    case "$name" in
      *-subset) [ -d "eval/results/${name}" ] && rm -rf -- "eval/results/${name}" ;;
    esac
  done < <(python3 -c "$STEP5_PY" list 2>/dev/null)
  return 0
}

step5() {
  local t1 t2 t3 t4 t5 t6 t7 t8 ids id_a id_b code full out commit prompt_path
  echo "== ステップ5：評価（完了条件4） =="

  STEP5_TMP="$(mktemp -d)"

  t1="問数を絞った eval run が完走し、その結果が全問の結果と区別されている"
  t2="全問を流した結果が eval/results/ にあり、per_question.csv の行数が評価セットの問数と一致する"
  t3="その per_question.csv の各行に trace_id があり、すべてトレースに存在する（rag-api の経路を通っている）"
  t4="scores.json に、RAGAS の4指標、出典一致率、「分からない」正答率、種類別・タグ別の集計がある"
  t5="scores.json に指標ごとの採点不能の件数があり、全問が採点不能の指標が無い"
  t6="scores.json に、実行時設定、コードの版、未コミットの変更ファイルの一覧、流した問数がある"
  t7="eval が内部ネットワークだけに接続しており、RAGAS の利用統計の送信が無効になっている"
  t8="「分からない」の判定用プロンプトが prompts/ にある"

  # 5-1 問数を絞った eval run が完走し、その結果が全問の結果と区別されている
  #     答えのある質問と無い質問を1問ずつ流す（RAGAS の採点と「分からない」の判定の両方を通る）。ID は評価セットから
  #     読む（質問文は読まない・写さない）。LLM を十数回呼ぶ。GPU の状態で所要時間が大きく変わるので、秒数では
  #     落とさず、完走したかで判定する（STEP5_RUN_LIMIT は、止まったままになった場合の歯止め）。
  #     作った結果は消す。送った質問のトレースは残る（user が eval:<run_id> の行）。
  if [ ! -x scripts/eval.sh ]; then
    ng 5-1 "$t1" "scripts/eval.sh が無い（または、実行できない）"
  elif ! ids="$(python3 -c "$STEP5_PY" pick-ids 2>&1)"; then
    ng 5-1 "$t1" "$ids"
  else
    read -r id_a id_b <<<"$ids"
    python3 -c "$STEP5_PY" list >"${STEP5_TMP}/before.txt" 2>/dev/null
    timeout "$STEP5_RUN_LIMIT" scripts/eval.sh run --ids "$id_a" "$id_b" >"${STEP5_TMP}/run.out" 2>&1 </dev/null
    code="$?"
    step5_check 5-1 "$t1" "$code" "${STEP5_TMP}/run.out" "$id_a" "$id_b" "${STEP5_TMP}/before.txt"
    step5_remove_subset
  fi

  # 5-2〜5-6 は、全問を流した結果（検証の外で実行したもの）を調べる。完了済みで、scope が full の最新のもの。
  if ! full="$(python3 -c "$STEP5_PY" full 2>&1)"; then
    ng 5-2 "$t2" "$full"
    ng 5-3 "$t3" "$full"
    ng 5-4 "$t4" "$full"
    ng 5-5 "$t5" "$full"
    ng 5-6 "$t6" "$full"
  else
    # 5-2 全問を流した結果が eval/results/ にあり、per_question.csv の行数が評価セットの問数と一致する
    step5_check 5-2 "$t2" "$full"
    # 5-3 各行に trace_id があり、すべてトレースに存在する。その行が、この実行が送った質問のものであること
    #     （user が eval:<run_id>、質問が評価セットの同じ ID のもの）も照らす。
    step5_check 5-3 "$t3" "$full"
    # 5-4 RAGAS の4指標、出典一致率、「分からない」正答率、種類別・タグ別の集計。per_question.csv から計算し直して照らす。
    step5_check 5-4 "$t4" "$full"
    # 5-5 指標ごとの採点不能の件数があり、全問が採点不能の指標が無い（採点した数が 0 の指標が無い）
    step5_check 5-5 "$t5" "$full"
    # 5-6 実行時設定、コードの版、未コミットの変更ファイルの一覧、流した問数
    #     git の履歴があれば、コミット ID が実在することも確かめる。
    if out="$(python3 -c "$STEP5_PY" 5-6 "$full" 2>"${STEP5_TMP}/commit.txt")"; then
      commit="$(awk '$1 == "commit" { print $2; exit }' "${STEP5_TMP}/commit.txt")"
      if has_git_history && ! git cat-file -e "${commit}^{commit}" 2>/dev/null; then
        ng 5-6 "$t6" "code.commit（${commit}）が、このリポジトリの履歴に無い"
      else
        ok 5-6 "${t6}（$(one_line "$out")）"
      fi
    else
      ng 5-6 "$t6" "$out"
    fi
  fi

  # 5-7 eval が内部ネットワークだけに接続しており、RAGAS の利用統計の送信が無効になっている
  #     compose.yaml の定義に加えて、eval のコンテナを実際に起動し、その中で確かめる
  #     （ragas 自身の判定、デフォルト経路の有無、文書用のアドレス 192.0.2.1 への接続が経路なしで失敗すること）。
  if [ ! -x scripts/eval.sh ]; then
    ng 5-7 "$t7" "scripts/eval.sh が無い（または、実行できない）"
  else
    timeout 300 scripts/eval.sh selfcheck >"${STEP5_TMP}/selfcheck.out" 2>"${STEP5_TMP}/selfcheck.err" </dev/null
    step5_check 5-7 "$t7" "${STEP5_TMP}/selfcheck.out"
  fi

  # 5-8 「分からない」の判定用プロンプトが prompts/ にある
  #     config.yaml の prompts.refusal_judge が指すファイルが prompts/ の下にあり、本文がコードに重複していないこと（3-6 と同じ照らし方）。
  prompt_path="$(cfg_get prompts refusal_judge)"
  case "$prompt_path" in
    prompts/*)
      if out="$(target_files | python3 -c "$STEP3_PY" prompt "$prompt_path" 2>&1)"; then
        ok 5-8 "${t8}（$(one_line "$out")）"
      else
        ng 5-8 "$t8" "$out"
      fi ;;
    "") ng 5-8 "$t8" "config.yaml に prompts.refusal_judge が無い" ;;
    *)  ng 5-8 "$t8" "config.yaml の prompts.refusal_judge（${prompt_path}）が、prompts/ の下を指していない" ;;
  esac
}

# ---- ステップ6の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
# 調べるのは、検証の外で流した全問の結果（eval/results/<run_id>/）。結果・モデル・登録済みのデータは読むだけ。
#   select <既定の config.yaml の控え>   同じコードの版の3つ組（既定、LLM だけ差し替え、埋め込みだけ差し替え）を探し、
#                                       run_id を「既定 LLM 埋め込み」の順に1行で表示する（6-2）
#   6-1 <既定> <LLM> <埋め込み> <ollama list の控え>
#   6-2 <既定の config.yaml の控え>      select と同じ判定をして、補足を表示する
#   6-3 <既定> <LLM> <埋め込み>
#   6-4 <既定> <LLM> <埋め込み>
STEP6_PY="$(cat <<'PY'
import csv, datetime, glob, json, os, re, sys

QUESTIONS = "eval/questions.jsonl"
RESULTS = "eval/results"
WORK = "work"
PAGES_NAME = "pages.jsonl"
DOC_PREFIXES = ("docs/",)      # 「未コミットの変更ファイル」から除く文書（指示書13.4 の 6-3）
DOC_FILES = ("README.md",)
CONFIG_FILE = "config.yaml"
UNKNOWN = "不明"
KINDS = ("既定", "LLM だけ差し替え", "埋め込みだけ差し替え")


class Fail(Exception):
    pass


def config_value(path, section, key):
    """config.yaml の「節.キー」の値（scripts/lib/env.sh の cfg_get と同じ読み方。2階層まで）。"""
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().split("\n")
    except OSError as e:
        raise Fail("既定の config.yaml を読めなかった: %s" % e)
    current = None
    for line in lines:
        m = re.match(r"([^ #][^:]*):", line)
        if m:
            current = m.group(1)
            continue
        m = re.match(r"\s+%s:[ ]*(.*)$" % re.escape(key), line)
        if current == section and m:
            value = re.sub(r"[ ]+#.*$", "", m.group(1)).strip()
            value = re.sub(r"^[\"']|[\"']$", "", value)
            if value:
                return value
    raise Fail("既定の config.yaml に %s.%s が無い" % (section, key))


def question_ids():
    """いまの評価セットの ID の集合。"""
    try:
        with open(QUESTIONS, encoding="utf-8") as f:
            ids = {str(json.loads(raw)["id"]) for raw in f if raw.strip()}
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise Fail("評価セット（%s）を読めなかった: %s（人が配置する）" % (QUESTIONS, type(e).__name__))
    if not ids:
        raise Fail("評価セット（%s）が空" % QUESTIONS)
    return ids


def load_scores(run_id):
    path = os.path.join(RESULTS, run_id, "scores.json")
    try:
        with open(path, encoding="utf-8") as f:
            scores = json.load(f)
    except (OSError, ValueError) as e:
        raise Fail("%s を読めなかった: %s" % (path, e))
    if not isinstance(scores, dict):
        raise Fail("%s が、JSON のオブジェクトではない" % path)
    return scores


def models(scores):
    """（LLM, 埋め込みモデル）。読めなければ None。"""
    config = scores.get("config")
    try:
        llm, emb = config["llm"]["model"], config["embedding"]["model"]
    except (KeyError, TypeError):
        return None
    if not all(isinstance(v, str) and v for v in (llm, emb)):
        return None
    return llm, emb


def full_results():
    """完了済みの全問の結果を、古い順に（run_id, scores）で返す。途中の実行（. で始まる）と絞った実行は入れない。"""
    try:
        names = sorted(os.listdir(RESULTS))
    except OSError:
        return []
    found = []
    for name in names:
        if name.startswith(".") or not os.path.isdir(os.path.join(RESULTS, name)):
            continue
        try:
            scores = load_scores(name)
        except Fail:
            continue
        if scores.get("scope") == "full" and scores.get("run_id") == name:
            found.append((name, scores))
    return found


def commit_of(scores):
    code = scores.get("code")
    commit = code.get("commit") if isinstance(code, dict) else None
    return commit if isinstance(commit, str) and commit and commit != UNKNOWN else None


def select(default_config):
    """同じコードの版の3つ組を探す。戻り値は（[既定, LLM, 埋め込み] の run_id, 補足）。無ければ Fail。"""
    default = (config_value(default_config, "llm", "model"), config_value(default_config, "embedding", "model"))
    results = full_results()
    if not results:
        raise Fail("全問を流した結果が eval/results/ に無い（既定・LLM だけ差し替え・埋め込みだけ差し替えの3つの構成で、"
                   "scripts/eval.sh run を実行する。時間がかかるので、検証の外で行う）")
    groups = {}     # コミット → 種類 → その種類でいちばん新しい run_id
    newest = {}     # コミット → そのコミットでいちばん新しい run_id
    for run_id, scores in results:
        commit, pair = commit_of(scores), models(scores)
        if commit is None or pair is None:
            continue
        newest[commit] = run_id
        if pair == default:
            kind = KINDS[0]
        elif pair[0] != default[0] and pair[1] == default[1]:
            kind = KINDS[1]
        elif pair[0] == default[0] and pair[1] != default[1]:
            kind = KINDS[2]
        else:
            continue   # 2つを同時に替えた構成は、どれにも数えない
        groups.setdefault(commit, {})[kind] = run_id
    for commit in sorted(newest, key=lambda c: newest[c], reverse=True):
        kinds = groups.get(commit, {})
        if all(k in kinds for k in KINDS):
            return [kinds[k] for k in KINDS], commit
    if not newest:
        raise Fail("全問の結果に、コードの版（code.commit）と実行時設定のモデル名を読めるものが無い")
    latest = max(newest, key=lambda c: newest[c])
    have = groups.get(latest, {})
    missing = [k for k in KINDS if k not in have]
    raise Fail("同じコードの版で全問を流した結果が、3つそろっていない。いちばん新しい結果のコードの版（%s）で足りないもの：%s"
               "（既定は %s と %s。あるもの：%s）"
               % (latest[:7], "、".join(missing), default[0], default[1],
                  "、".join("%s＝%s" % (k, v) for k, v in have.items()) or "無し"))


def without(config, section, key):
    """config から、節.キー の1項目だけを除いた写し。"""
    copy = json.loads(json.dumps(config))
    if isinstance(copy.get(section), dict):
        copy[section].pop(key, None)
    return copy


def cmd_6_2(default_config):
    run_ids, commit = select(default_config)
    loaded = [load_scores(r) for r in run_ids]
    # 問の照らし方（2027-01-02 に人の承認で替えた。ver1.0 の指示書13.2）：ver1.0 で評価セットに問が足されても、
    # ver0 の3つの結果を確かめ続けられるように、「いまの評価セットと同じ問数」ではなく、次の3つを見る。
    # ①3つの結果の ID の集合が互いに同じ、②各結果の問数・行数がその集合と合う、③その ID が全部いまの評価セットにある。
    current = question_ids()
    problems, id_sets = [], []
    for kind, run_id, scores in zip(KINDS, run_ids, loaded):
        path = os.path.join(RESULTS, run_id, "per_question.csv")
        try:
            with open(path, encoding="utf-8", newline="") as f:
                ids = [row.get("id") for row in csv.DictReader(f)]
        except (OSError, csv.Error) as e:
            problems.append("%s を読めなかった: %s" % (path, e))
            id_sets.append(None)
            continue
        id_sets.append(set(ids))
        if len(set(ids)) != len(ids) or not ids or any(not i for i in ids):
            problems.append("%s（%s）の per_question.csv に、同じ ID の行か、ID の無い行がある" % (kind, run_id))
        if scores.get("question_count") != len(ids) or isinstance(scores.get("question_count"), bool):
            problems.append("%s（%s）の問数（%s）が、per_question.csv の行数（%d）と違う" % (kind, run_id, scores.get("question_count"), len(ids)))
        listed = scores.get("question_ids")
        if not isinstance(listed, list) or set(map(str, listed)) != set(ids):
            problems.append("%s（%s）の scores.json の question_ids が、per_question.csv の ID と違う" % (kind, run_id))
        gone = set(ids) - current
        if gone:
            problems.append("%s（%s）に、いまの評価セットに無い ID が %d 個ある" % (kind, run_id, len(gone)))
    for kind, run_id, ids in list(zip(KINDS, run_ids, id_sets))[1:]:
        if ids is not None and id_sets[0] is not None and ids != id_sets[0]:
            problems.append("%s（%s）の ID の集合が、既定（%s）と違う" % (kind, run_id, run_ids[0]))
    want = len(id_sets[0]) if id_sets[0] is not None else 0
    base = loaded[0].get("config")
    judge = base.get("eval") if isinstance(base, dict) else None
    if not isinstance(judge, dict) or not judge:
        problems.append("既定（%s）の config に、採点役の設定（eval）が無い" % run_ids[0])
    for kind, run_id, scores, (section, key) in zip(KINDS[1:], run_ids[1:], loaded[1:],
                                                    (("llm", "model"), ("embedding", "model"))):
        config = scores.get("config")
        if not isinstance(config, dict):
            problems.append("%s（%s）に config が無い" % (kind, run_id))
            continue
        if config.get("eval") != judge:
            problems.append("%s（%s）の採点役の設定（config.eval）が、既定の結果と違う（採点役が違う結果どうしは比べられない）" % (kind, run_id))
        if without(config, section, key) != without(base, section, key):
            problems.append("%s（%s）の実行時設定が、%s.%s のほかにも既定の結果と違う" % (kind, run_id, section, key))
    shown = "、".join("%s＝%s（%s、%s）" % (kind, run_id, *models(scores))
                     for kind, run_id, scores in zip(KINDS, run_ids, loaded))
    return problems, "コードの版 %s で、全問（%d 問。ID は3つとも同じで、いまの評価セットにある）の結果が3つ：%s。採点役の設定は3つとも同じ" % (commit[:7], want, shown)


def cmd_6_1(run_a, run_b, run_c, list_path):
    try:
        with open(list_path, encoding="utf-8") as f:
            names = {line.split()[0] for line in f.read().split("\n")[1:] if line.split()}
    except OSError as e:
        raise Fail("ollama list の出力を読めなかった: %s" % e)
    if not names:
        raise Fail("ollama list にモデルが1つも無い（ollama が起動しているか確かめる）")
    wanted = (("LLM", models(load_scores(run_b))[0]), ("埋め込みモデル", models(load_scores(run_c))[1]))
    problems = []
    for label, model in wanted:
        if model not in names and model + ":latest" not in names:
            problems.append("差し替え先の%s（%s）が、ollama list に無い" % (label, model))
    return problems, "差し替え先の LLM（%s）と埋め込みモデル（%s）が、ollama list にある" % (wanted[0][1], wanted[1][1])


def is_doc(path):
    return path in DOC_FILES or any(path.startswith(prefix) for prefix in DOC_PREFIXES)


def cmd_6_3(run_a, run_b, run_c):
    problems = []
    for kind, run_id, want in zip(KINDS, (run_a, run_b, run_c), ([], [CONFIG_FILE], [CONFIG_FILE])):
        code = load_scores(run_id).get("code")
        dirty = code.get("dirty_files") if isinstance(code, dict) else None
        if not isinstance(dirty, list) or any(not isinstance(p, str) for p in dirty):
            problems.append("%s（%s）の「未コミットの変更ファイル」が一覧ではない（%s）。git の履歴がある環境で流した結果が要る"
                            % (kind, run_id, json.dumps(dirty, ensure_ascii=False)))
            continue
        rest = sorted(p for p in dirty if not is_doc(p))
        if rest != want:
            problems.append("%s（%s）の「未コミットの変更ファイル」から文書を除くと、%s が残る（%s のはず）"
                            % (kind, run_id, "、".join(rest) or "何も無い状態", "、".join(want) or "何も無い"))
    return problems, "文書（docs/、README.md）を除くと、既定では何も残らず、差し替えた2つでは %s だけが残る" % CONFIG_FILE


def cmd_6_4(run_a, run_b, run_c):
    # 見る範囲（2027-01-02 に人の承認で替えた。ver1.0 の指示書13.2）：3つの実行の間（最初の開始〜最後の終了）に
    # 書き換えられた中間ファイルが無いこと。前は「最初の実行より前であること」を見ていたが、それだと、あとで題材を
    # 足しただけで × になる。ねらいは「差し替えの最中に、抽出をやり直していない」こと。
    moments = []
    for run_id in (run_a, run_b, run_c):
        scores = load_scores(run_id)
        pair = []
        for key in ("started_at", "finished_at"):
            try:
                moment = datetime.datetime.fromisoformat(scores.get(key))
            except (TypeError, ValueError):
                raise Fail("%s の %s を、日時として読めない" % (run_id, key))
            if moment.tzinfo is None:
                raise Fail("%s の %s に、時差が付いていない" % (run_id, key))
            pair.append(moment.timestamp())
        if pair[1] < pair[0]:
            raise Fail("%s の finished_at が、started_at より前" % run_id)
        moments.append((pair[0], pair[1], run_id))
    first, _, first_id = min(moments)
    last, last_id = max((end, run_id) for _, end, run_id in moments)
    paths = sorted(glob.glob(os.path.join(WORK, "*", "*", PAGES_NAME)))
    if not paths:
        raise Fail("中間ファイル（%s/<project_id>/<doc_id>/%s）が1つも無い" % (WORK, PAGES_NAME))
    problems = []
    for path in paths:
        if first <= os.path.getmtime(path) <= last:
            problems.append("%s が、3つの実行の間（%s の開始〜%s の終了）に書き換えられている（抽出をやり直している）"
                            % (path, first_id, last_id))
    before = sum(1 for p in paths if os.path.getmtime(p) < first)
    return problems, "中間ファイル %d 個のうち、3つの実行の間（%s の開始〜%s の終了）に書き換えられたものは無い（それより前 %d、後 %d）" % (
        len(paths), first_id, last_id, before, len(paths) - before)


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "select":
            run_ids, _ = select(*args)
            print(" ".join(run_ids))
            return 0
        table = {"6-1": cmd_6_1, "6-2": cmd_6_2, "6-3": cmd_6_3, "6-4": cmd_6_4}
        problems, detail = table[cmd](*args)
    except Fail as e:
        print(e)
        return 1
    except Exception as e:
        print("検査を実行できなかった: %s: %s" % (type(e).__name__, e))
        return 1
    if problems:
        print("\n".join(list(dict.fromkeys(problems))[:8]))
        return 1
    print(detail)
    return 0


sys.exit(main())
PY
)"

# ステップ6の検査を1件実行して、○× を表示する。
#   $1 ID  $2 確かめたこと  $3 以降は STEP6_PY に渡す引数
step6_check() {
  local id="$1" title="$2" out
  shift 2
  if out="$(python3 -c "$STEP6_PY" "$id" "$@" 2>/dev/null)"; then
    ok "$id" "${title}（$(one_line "$out")）"
  else
    ng "$id" "$title" "$out"
  fi
}

step6() {
  local t1 t2 t3 t4 t5 tmp default_config triple run_a run_b run_c
  echo "== ステップ6：差し替え確認（完了条件5） =="

  t1="差し替え先の LLM と埋め込みモデルが取得済み"
  t2="同じコードの版で全問を流した結果が3つある（既定、LLM だけ差し替え、埋め込みだけ差し替え）。実行時設定が、その構成のモデル名になっている"
  t3="3つの結果の「未コミットの変更ファイル」から文書を除くと、既定では何も残らず、差し替えた2つでは config.yaml だけが残る"
  t4="埋め込みモデルを差し替えた前後で、中間ファイル（pages.jsonl）が作り直されていない"
  t5="config.yaml に未コミットの変更が無い（既定に戻してある）"

  tmp="$(mktemp -d)"

  # 既定の構成のモデル名は、コミット済みの config.yaml から読む（作業中の config.yaml が差し替えたままでも、取り違えない）。
  # git の履歴が無い環境では、いまの config.yaml を読む。
  default_config="${tmp}/config.default.yaml"
  if ! has_git_history || ! git show HEAD:config.yaml >"$default_config" 2>/dev/null; then
    cp config.yaml "$default_config"
  fi

  # 6-2 同じコードの版で全問を流した結果が3つある。3つは、検証の外で流したもの（時間がかかるため）。
  #     既定＝2つのモデル名が既定と同じ。LLM だけ＝llm.model だけが違う。埋め込みだけ＝embedding.model だけが違う。
  #     問の ID が3つとも同じで、いまの評価セットにあること、採点役の設定が3つとも同じこと、差し替えた2つは、その1項目のほかの実行時設定が
  #     既定の結果と同じことも確かめる。6-1・6-3・6-4 は、ここで選んだ3つを調べる。
  if ! triple="$(python3 -c "$STEP6_PY" select "$default_config" 2>&1)"; then
    ng 6-1 "$t1" "$triple"
    ng 6-2 "$t2" "$triple"
    ng 6-3 "$t3" "$triple"
    ng 6-4 "$t4" "$triple"
  else
    read -r run_a run_b run_c <<<"$triple"
    # 6-1 差し替え先の LLM と埋め込みモデルが取得済み（名前は、選んだ結果の実行時設定から読む）
    if podman exec ollama ollama list >"${tmp}/ollama-list.txt" 2>/dev/null; then
      step6_check 6-1 "$t1" "$run_a" "$run_b" "$run_c" "${tmp}/ollama-list.txt"
    else
      ng 6-1 "$t1" "ollama コンテナで ollama list を実行できなかった（podman compose up -d で起動しているか確かめる）"
    fi
    step6_check 6-2 "$t2" "$default_config"
    # 6-3 未コミットの変更ファイルから文書（docs/、README.md）を除く。「不明」（git の履歴が無い環境で流した結果）は ×
    step6_check 6-3 "$t3" "$run_a" "$run_b" "$run_c"
    # 6-4 中間ファイルの更新時刻が、3つの実行の間（最初の開始〜最後の終了）に入っていない（抽出をやり直していない）
    step6_check 6-4 "$t4" "$run_a" "$run_b" "$run_c"
  fi

  # 6-5 config.yaml に未コミットの変更が無い（ステージ済みの変更も含む）
  if ! has_git_history; then
    ng 6-5 "$t5" "git の履歴が無いので、確かめられない"
  elif git diff --quiet HEAD -- config.yaml 2>/dev/null; then
    ok 6-5 "$t5"
  else
    ng 6-5 "$t5" "config.yaml が、コミット済みの内容と違う（git diff -- config.yaml で確かめ、既定に戻す。埋め込みモデルを戻したときは scripts/ingest.sh load もやり直す）"
  fi

  rm -rf -- "$tmp"
}

# ステップ7の検査の本体（ホストの python3、標準ライブラリだけ）。
#   check <ID> <一覧> ...        一覧（components.md）の中身を調べる
#   fake <7-6|7-7> <作業用の場所>  作りものの事実から一覧を作らせて、警告と「要確認」の数え方を調べる
# 成功なら説明を1行表示して終了コード0。失敗なら理由を表示して1。
STEP7_PY="$(cat <<'PY'
import copy, json, os, re, subprocess, sys

EMPTY = ("", "（空）", "－", "-")


def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def fail(*lines):
    print("\n".join(lines))
    sys.exit(1)


def parse(path):
    """一覧を読む。戻り値は (先頭の件数 {名前: 数}, {見出し: [行(欄の名前 → 値)]})"""
    counts, sections, heading, header = {}, {}, "", None
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            m = re.match(r"^- (要確認|不適合)：(\d+) 件$", line)
            if m and not heading:
                counts[m.group(1)] = int(m.group(2))
            m = re.match(r"^#{2,3} (.+)$", line)
            if m:
                heading, header = m.group(1).strip(), None
                sections.setdefault(heading, [])
                continue
            if line.startswith("|"):
                cells = [c.strip() for c in line.strip().strip("|").split("|")]
                if header is None:
                    header = cells
                elif all(re.fullmatch(r"-+", c) for c in cells):
                    continue
                elif len(cells) != len(header):
                    fail("表の欄の数が合わない行がある（%s）: %s" % (heading, line[:80]))
                else:
                    sections[heading].append(dict(zip(header, cells)))
            elif line.strip() == "":
                header = None
    return counts, sections


def need(row, cols, what, problems):
    """行の、指定した欄が空でないこと。ライセンスの欄は「要確認」でも空ではない（数えるのは 7-9）"""
    for c in cols:
        if c not in row:
            problems.append("%s：欄「%s」が無い" % (what, c))
        elif row[c] in EMPTY:
            problems.append("%s：欄「%s」が空" % (what, c))


def split_ref(ref):
    digest = ""
    if "@" in ref:
        ref, digest = ref.split("@", 1)
    name, tag = ref, ""
    if ":" in ref.rsplit("/", 1)[-1]:
        name, tag = ref.rsplit(":", 1)
    return name, tag, digest


def services(table_file):
    out = []
    with open(table_file, encoding="utf-8") as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) == 5:
                out.append({"service": p[0], "built": p[1] == "1", "image": p[3], "def": p[4]})
    if not out:
        fail("compose.yaml からサービスを1件も読めなかった")
    return out


def lock_entries(path):
    out = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^([A-Za-z0-9_.-]+)==([^\s\\;]+)", line)
            if m:
                out.append((m.group(1), m.group(2)))
    return out


def check(cid, md, args):
    counts, sec = parse(md)
    problems = []
    if cid == "7-2":
        rows = {r.get("サービス"): r for r in sec.get("コンテナイメージ", [])}
        svcs = services(args[0])
        for s in svcs:
            r = rows.get(s["service"])
            if r is None:
                problems.append("%s が載っていない" % s["service"])
                continue
            need(r, ["名称", "タグ", "ダイジェスト", "ライセンス", "判定"], s["service"], problems)
            name, tag, digest = split_ref(s["image"])
            if r.get("名称") != name or r.get("タグ") != tag:
                problems.append("%s：名称かタグが compose.yaml と違う" % s["service"])
            if s["built"]:
                if not re.match(r"^[0-9a-f]{64}（", r.get("ダイジェスト", "")):
                    problems.append("%s：自作イメージのイメージ ID が載っていない" % s["service"])
            elif not digest or r.get("ダイジェスト") != digest:
                problems.append("%s：ダイジェストが compose.yaml と違う" % s["service"])
        if len(rows) != len(svcs):
            problems.append("載っているイメージの数（%d）が、compose.yaml のサービスの数（%d）と違う" % (len(rows), len(svcs)))
        if problems:
            fail(*problems)
        print("%d 件" % len(svcs))
    elif cid == "7-3":
        total = []
        built = [s for s in services(args[0]) if s["built"]]
        if not built:
            fail("自作イメージが1つも無い")
        for s in built:
            lock = os.path.join(os.path.dirname(s["def"]), "requirements.lock")
            if s["def"] == "-" or not os.path.exists(lock):
                problems.append("%s：ロックファイルが見つからない" % s["service"])
                continue
            entries = lock_entries(lock)
            if not entries:
                problems.append("%s：ロックファイルからパッケージを1件も読めなかった" % s["service"])
            rows = {norm(r.get("名称", "")): r for r in sec.get("Python パッケージ：%s" % s["service"], [])}
            for name, version in entries:
                r = rows.get(norm(name))
                if r is None:
                    problems.append("%s：%s が載っていない" % (s["service"], name))
                    continue
                need(r, ["名称", "版", "ライセンス", "判定"], "%s の %s" % (s["service"], name), problems)
                if r.get("版") != version:
                    problems.append("%s：%s の版が、ロック（%s）と違う" % (s["service"], name, version))
            total.append("%s %d 件" % (s["service"], len(entries)))
        if problems:
            fail(*problems[:12])
        print("、".join(total))
    elif cid == "7-4":
        models = []
        with open(args[0], encoding="utf-8") as f:
            for line in f.read().splitlines()[1:]:
                p = line.split()
                if len(p) >= 4:
                    models.append((p[0], p[1], "%s %s" % (p[2], p[3])))
        if not models:
            fail("ollama list から、取得済みのモデルを1件も読めなかった")
        rows = {r.get("名称"): r for r in sec.get("モデル", [])}
        for name, mid, size in models:
            r = rows.get(name)
            if r is None:
                problems.append("%s が載っていない" % name)
                continue
            need(r, ["名称", "版（ID）", "ライセンス", "ファイルサイズ", "判定"], name, problems)
            if r.get("版（ID）") != mid or r.get("ファイルサイズ") != size:
                problems.append("%s：ID かサイズが、ollama list と違う" % name)
        if len(rows) != len(models):
            problems.append("載っているモデルの数（%d）が、取得済みの数（%d）と違う" % (len(rows), len(models)))
        if problems:
            fail(*problems)
        print("%d 件" % len(models))
    elif cid == "7-5":
        rows = {norm(r.get("名称", "")): r for r in sec.get("単体ツール", [])}
        r = rows.get("podman-compose")
        if r is None:
            fail("podman-compose が載っていない")
        need(r, ["名称", "版", "ライセンス", "判定"], "podman-compose", problems)
        if r.get("版") != args[0]:
            problems.append("podman-compose の版（%s）が、導入する版（%s）と違う" % (r.get("版"), args[0]))
        for name, row in rows.items():
            need(row, ["名称", "版", "ライセンス", "判定"], name, problems)
        if problems:
            fail(*problems)
        print("%d 件。podman-compose %s は %s" % (len(rows), r["版"], r["ライセンス"]))
    elif cid == "7-9":
        for k in ("要確認", "不適合"):
            if k not in counts:
                problems.append("一覧の先頭に「%s」の件数が無い" % k)
            elif counts[k] != 0:
                problems.append("%s が %d 件ある" % (k, counts[k]))
        marked, unjudged, unjudged_wrong = 0, 0, 0
        for heading, rows in sec.items():
            for r in rows:
                for col, value in r.items():
                    if value == "（空）":
                        problems.append("%s に、空の欄がある（%s）" % (heading, col))
                    # 「Python 本体と標準モジュールのリンク先」の表だけは、ライセンスを判定していない（docs/archive/progress-ver0.md の表の37）。
                    # この表の判定の欄は「判定していない」で始まること（「可」や、ほかの言葉は通さない）。ほかの表は「可」だけ。
                    want = "判定していない" if heading.startswith("Python 本体と標準モジュールのリンク先：") else "可"
                    if col == "判定" and not value.startswith(want):
                        if want == "可":
                            marked += 1
                        else:
                            unjudged_wrong += 1
                    elif col == "判定" and want != "可":
                        unjudged += 1
                    if col.startswith("ライセンス") and value == "要確認":
                        marked += 1
        if marked:
            problems.append("判定が「可」でない行が %d 行ある" % marked)
        if unjudged_wrong:
            problems.append("ライセンスを判定していない表（標準モジュールのリンク先）に、判定の欄が「判定していない」でない行が %d 行ある" % unjudged_wrong)
        if not any(sec.values()):
            problems.append("一覧に行が1つも無い")
        if problems:
            fail(*problems[:12])
        print("載っている行は %d。うち、ライセンスを判定していない表（標準モジュールのリンク先）の行は %d" % (sum(len(r) for r in sec.values()), unjudged))
    elif cid == "7-10":
        built = [s for s in services(args[0]) if s["built"]]
        notes = []
        for s in built:
            linked = sec.get("リンク先の実行時ライブラリ：%s" % s["service"])
            bundled = sec.get("同梱ライブラリ：%s" % s["service"])
            if linked is None or bundled is None:
                problems.append("%s：リンク先か同梱ライブラリの節が無い" % s["service"])
                continue
            if not linked:
                problems.append("%s：リンク先が1件も載っていない（コンパイル済みのパッケージは、少なくとも libc にリンクする）" % s["service"])
            for r in linked:
                need(r, ["Debian パッケージ", "版", "ライブラリ", "ライセンス", "判定"], "%s のリンク先" % s["service"], problems)
            for r in bundled:
                need(r, ["置き場", "名称", "ファイル", "ライセンス", "判定"], "%s の同梱ライブラリ" % s["service"], problems)
            lock = os.path.join(os.path.dirname(s["def"]), "requirements.lock")
            names = {norm(n) for n, _ in lock_entries(lock)} if os.path.exists(lock) else set()
            if "certifi" in names:
                rows = [r for r in sec.get("Python パッケージ：%s" % s["service"], []) if norm(r.get("名称", "")) == "certifi"]
                if not rows or "MPL-2.0" not in rows[0].get("ライセンス", "") or "無改変で使用" not in rows[0].get("判定", ""):
                    problems.append("%s：certifi の行に、MPL-2.0 と「無改変で使用」が無い" % s["service"])
            notes.append("%s：リンク先 %d、同梱 %d" % (s["service"], len(linked), len(bundled)))
        if problems:
            fail(*problems[:12])
        print("、".join(notes))
    else:
        fail("知らない検査: %s" % cid)


# ---- 作りものの事実で、警告と「要確認」の数え方を調べる

def base_facts(known):
    img = known["images"][0]
    base = known["images"][-1]
    return {
        "images": [
            {"service": "svc-a", "name": img["name"], "tag": img["tag"], "built": False, "digest": "sha256:" + "1" * 64, "image_id": "2" * 64},
            {"service": "svc-b", "name": "localhost/test/own", "tag": "t0", "built": True, "image_id": "3" * 64,
             "base": {"name": base["name"], "tag": base["tag"], "digest": "sha256:" + "4" * 64},
             "lock_file": "images/test/requirements.lock", "lock": [{"name": "pkg-ok", "version": "1.0"}],
             "probe": {"python": "3.12.0", "os": "Debian 12", "missing": [], "stdlib": [],
                       "packages": [{"name": "pkg-ok", "version": "1.0", "expression": "MIT", "license": "", "classifiers": []}],
                       "linked": [{"package": "libc6", "version": "1", "files": ["libc.so.6"], "users": ["pkg-ok"]}],
                       "bundled": []}},
        ],
        "models": [{"name": "model-ok:latest", "id": "aaaaaaaaaaaa", "size": "1.0 GB",
                    "license_head": ["MIT License", "Permission is hereby granted, free of charge, to any person"],
                    "license_tail": ["OUT OF OR IN CONNECTION WITH", "SOFTWARE."], "license_lines": 17}],
        "tools": [{"name": "tool-ok", "version": "1.0", "expression": "GPL-2.0-only", "license": "", "classifiers": [], "role": "検証用"}],
    }


def pkg(name, **kw):
    d = {"name": name, "version": "1.0", "expression": "", "license": "", "classifiers": []}
    d.update(kw)
    return d


def generate(tmp, label, facts, known_path):
    facts_path = os.path.join(tmp, "facts-%s.json" % label)
    out_path = os.path.join(tmp, "out-%s.md" % label)
    with open(facts_path, "w", encoding="utf-8") as f:
        json.dump(facts, f, ensure_ascii=False)
    r = subprocess.run(["scripts/make-components.sh", "--facts", facts_path, "--known", known_path, "--out", out_path],
                       capture_output=True, text=True)
    if not os.path.exists(out_path):
        fail("作りものの事実（%s）から一覧を作れなかった（終了コード %d）: %s" % (label, r.returncode, (r.stderr or r.stdout).strip()[:300]))
    counts, sec = parse(out_path)
    with open(out_path, encoding="utf-8") as f:
        text = f.read()
    return r, counts, sec, text


def no_blank(label, sec, problems):
    """ライセンスと判定の欄が空の行が無い"""
    for heading, rows in sec.items():
        for r in rows:
            for col, value in r.items():
                if (col.startswith("ライセンス") or col == "判定") and value in EMPTY:
                    problems.append("%s：%s に、欄「%s」が空の行がある" % (label, heading, col))


def fake(cid, tmp):
    with open("components-known.json", encoding="utf-8") as f:
        known = json.load(f)
    # 検証用の対応表：本物に、検証用の行を足したもの（本物のファイルは書き換えない）
    known["debian"]["packages"]["libtest-gpl"] = {"license": "GPL-3+", "expression": "GPL-3.0-or-later"}
    known["python"].append({"name": "pkg-pinned", "version": "2.0", "license": "MIT", "source": "検証用"})
    known["models"].append({"name": "model-table:latest", "id": "bbbbbbbbbbbb", "license": "Apache-2.0", "source": "検証用"})
    known["tools"].append({"name": "tool-table", "version": "1.0", "license": "Apache-2.0", "source": "検証用"})
    known_path = os.path.join(tmp, "known.json")
    with open(known_path, "w", encoding="utf-8") as f:
        json.dump(known, f, ensure_ascii=False)

    problems = []
    # まず、混ぜものの無い入力：警告が出ず、どちらも 0 件で、終了コード 0
    r, counts, sec, text = generate(tmp, "clean", base_facts(known), known_path)
    if r.returncode != 0 or counts.get("要確認") != 0 or counts.get("不適合") != 0 or "警告" in r.stderr:
        fail("混ぜものの無い入力で、警告か件数が出た（終了コード %d、要確認 %s、不適合 %s）: %s" % (
            r.returncode, counts.get("要確認"), counts.get("不適合"), r.stderr.strip()[:300]))
    no_blank("混ぜものの無い入力", sec, problems)

    def add_pkg(f, p):
        f["images"][1]["probe"]["packages"].append(p)
        f["images"][1]["lock"].append({"name": p["name"], "version": p["version"]})

    if cid == "7-6":
        # (名前, 入れ方, 不適合になるはずか)
        cases = [
            ("bad-gpl", lambda f: add_pkg(f, pkg("bad-gpl", expression="GPL-3.0-only")), True),
            ("bad-agpl", lambda f: add_pkg(f, pkg("bad-agpl", expression="AGPL-3.0-or-later")), True),
            ("bad-gpl-text", lambda f: add_pkg(f, pkg("bad-gpl-text", license="GPL-2.0-only")), True),
            ("bad-lgpl", lambda f: add_pkg(f, pkg("bad-lgpl", expression="LGPL-3.0-only")), True),
            ("bad-nc", lambda f: add_pkg(f, pkg("bad-nc", expression="CC-BY-NC-4.0")), True),
            ("bad-and", lambda f: add_pkg(f, pkg("bad-and", expression="MIT AND GPL-3.0-only")), True),
            ("libtest-gpl", lambda f: f["images"][1]["probe"]["linked"].append(
                {"package": "libtest-gpl", "version": "1", "files": ["libtestgpl.so.1"], "users": ["pkg-ok"]}), True),
            ("bad-model:latest", lambda f: f["models"].append(
                {"name": "bad-model:latest", "id": "cccccccccccc", "size": "1.0 GB", "license_head": []}), True),
            # 合うもの：選べる式（どちらかが可）、無改変の MPL-2.0、例外つきの GPL へのリンク
            ("fine-or", lambda f: add_pkg(f, pkg("fine-or", expression="GPL-3.0-only OR MIT")), False),
            ("fine-mpl", lambda f: add_pkg(f, pkg("fine-mpl", expression="MPL-2.0")), False),
            ("libgcc-s1", lambda f: f["images"][1]["probe"]["linked"].append(
                {"package": "libgcc-s1", "version": "1", "files": ["libgcc_s.so.1"], "users": ["pkg-ok"]}), False),
        ]
        known["models"].append({"name": "bad-model:latest", "id": "cccccccccccc", "license": "CC-BY-NC-4.0", "source": "検証用"})
        with open(known_path, "w", encoding="utf-8") as f:
            json.dump(known, f, ensure_ascii=False)
        facts = base_facts(known)
        for _, mutate, _ in cases:
            mutate(facts)
        r, counts, sec, text = generate(tmp, "bad", facts, known_path)
        expected = [n for n, _, bad in cases if bad]
        warned = [l for l in r.stderr.splitlines() if l.startswith("警告") and "不適合" in l]
        if counts.get("不適合") != len(expected):
            problems.append("不適合の件数が %s（合わないものを %d 件混ぜた）" % (counts.get("不適合"), len(expected)))
        if counts.get("要確認") != 0:
            problems.append("ライセンスの分かっている入力なのに、要確認が %s 件" % counts.get("要確認"))
        for n in expected:
            if not any(n in l for l in warned):
                problems.append("%s について、警告が出ていない" % n)
        for n, _, bad in cases:
            if not bad and any(n in l for l in r.stderr.splitlines() if l.startswith("警告")):
                problems.append("決まりに合う %s に、警告が出た" % n)
        if r.returncode != 1:
            problems.append("合わないものがあるのに、終了コードが %d（1 のはず）" % r.returncode)
        if "## 不適合の部品" not in text.split("## コンテナイメージ")[0]:
            problems.append("不適合の部品の一覧が、先頭に無い")
        no_blank("合わないものを混ぜた入力", sec, problems)
        if problems:
            fail(*problems[:12])
        print("合わないもの %d 件に警告、合うもの %d 件には警告なし。混ぜない入力では警告なし" % (len(expected), len(cases) - len(expected)))
        return

    # 7-7：取り方ごとに「取れない」場合を作る。1つずつ入れて、1件ずつ「要確認」に数えられること
    def image_unknown(f):
        f["images"][0]["name"] = "example.invalid/none/unknown"

    def image_tag(f):
        f["images"][0]["tag"] = "0.0.0-other"

    def image_nodigest(f):
        f["images"][0]["digest"] = ""

    def base_unknown(f):
        f["images"][1]["base"]["tag"] = "0.0.0-other"

    cases = [
        ("イメージが対応表に無い", image_unknown),
        ("イメージのタグが、確かめたものと違う", image_tag),
        ("イメージのダイジェストが無い", image_nodigest),
        ("土台のイメージのタグが、確かめたものと違う", base_unknown),
        ("license の層が空で、対応表に無いモデル", lambda f: f["models"].append({"name": "model-x:latest", "id": "dddddddddddd", "size": "1 GB", "license_head": []})),
        ("license の層が空で、対応表と ID が違うモデル", lambda f: f["models"].append({"name": "model-table:latest", "id": "eeeeeeeeeeee", "size": "1 GB", "license_head": []})),
        ("license の層を見分けられないモデル", lambda f: f["models"].append({"name": "model-y:latest", "id": "ffffffffffff", "size": "1 GB", "license_head": ["Some Custom Terms", "You may not"], "license_tail": ["x"], "license_lines": 40})),
        ("license の層に、別の文書が続いているモデル", lambda f: f["models"].append({"name": "model-z:latest", "id": "999999999999", "size": "1 GB", "license_head": ["MIT License", "Permission is hereby granted, free of charge, to any person"], "license_tail": ["Additional Use Restrictions", "You may not"], "license_lines": 60})),
        ("メタデータが3通りとも無いパッケージ", lambda f: add_pkg(f, pkg("pkg-none"))),
        ("式が読めないパッケージ", lambda f: add_pkg(f, pkg("pkg-broken", expression="MIT AND"))),
        ("式に、区分の表に無い名前があるパッケージ", lambda f: add_pkg(f, pkg("pkg-unknown-id", expression="MIT AND Foo-1.0"))),
        ("License の文字列が表に無いパッケージ", lambda f: add_pkg(f, pkg("pkg-text", license="Custom License"))),
        ("License が複数行（本文）のパッケージ", lambda f: add_pkg(f, pkg("pkg-fulltext", license="MIT License\n\nPermission is hereby granted"))),
        ("分類子が表に無いパッケージ", lambda f: add_pkg(f, pkg("pkg-classifier", classifiers=["License :: OSI Approved :: BSD License"]))),
        ("対応表の版と違うパッケージ", lambda f: add_pkg(f, pkg("pkg-pinned", version="2.1"))),
        ("ロックと版が違うパッケージ", lambda f: f["images"][1]["probe"]["packages"].append(pkg("pkg-drift", version="1.1", expression="MIT")) or f["images"][1]["lock"].append({"name": "pkg-drift", "version": "1.0"})),
        ("ロックにあるが、イメージに無いパッケージ", lambda f: f["images"][1]["lock"].append({"name": "pkg-missing", "version": "1.0"})),
        ("対応表に無いリンク先", lambda f: f["images"][1]["probe"]["linked"].append({"package": "libunknown1", "version": "1", "files": ["libunknown.so.1"], "users": ["pkg-ok"]})),
        ("解決できないリンク先", lambda f: f["images"][1]["probe"]["missing"].append("pkg-ok/x.so → libgone.so.1")),
        ("対応表に無い同梱ライブラリ", lambda f: f["images"][1]["probe"]["bundled"].append({"owner": "pkg_ok.libs", "file": "libmystery-1234.so.1"})),
        ("メタデータが無く、対応表にも無いツール", lambda f: f["tools"].append({"name": "tool-x", "version": "1.0", "expression": "", "license": "", "classifiers": [], "role": "検証用"})),
        ("メタデータが無く、対応表の版と違うツール", lambda f: f["tools"].append({"name": "tool-table", "version": "9.9", "expression": "", "license": "", "classifiers": [], "role": "検証用"})),
    ]
    # 対応表から取れる場合は、数えられないこと（取れるものまで「要確認」にしていない）
    fine = base_facts(known)
    add_pkg(fine, pkg("pkg-pinned", version="2.0"))
    fine["models"].append({"name": "model-table:latest", "id": "bbbbbbbbbbbb", "size": "1 GB", "license_head": []})
    fine["tools"].append({"name": "tool-table", "version": "1.0", "expression": "", "license": "", "classifiers": [], "role": "検証用"})
    r, counts, sec, text = generate(tmp, "fine", fine, known_path)
    if r.returncode != 0 or counts.get("要確認") != 0:
        problems.append("対応表から取れる入力で、要確認が %s 件（終了コード %d）" % (counts.get("要確認"), r.returncode))

    for i, (label, mutate) in enumerate(cases):
        facts = base_facts(known)
        mutate(facts)
        r, counts, sec, text = generate(tmp, "c%d" % i, facts, known_path)
        head = text.split("## コンテナイメージ")[0]
        if counts.get("要確認") != 1:
            problems.append("%s：要確認の件数が %s（1 のはず）" % (label, counts.get("要確認")))
        elif "## 要確認の部品" not in head or len(re.findall(r"^- .+：.+（.+）$", head.split("## 要確認の部品")[1], re.M)) != 1:
            problems.append("%s：先頭の「要確認の部品」に、1件が載っていない" % label)
        if counts.get("不適合") != 0:
            problems.append("%s：不適合に数えられた（%s 件）" % (label, counts.get("不適合")))
        if r.returncode != 1:
            problems.append("%s：終了コードが %d（1 のはず）" % (label, r.returncode))
        if not any(l.startswith("警告") and "要確認" in l for l in r.stderr.splitlines()):
            problems.append("%s：警告が出ていない" % label)
        no_blank(label, sec, problems)

    # 全部を一度に入れても、件数が合う
    facts = base_facts(known)
    combined = [c for c in cases if c[1] not in (image_unknown, image_tag)]   # 同じイメージの名称とタグを変える2つは、同時に入れられない
    for _, mutate in combined:
        mutate(facts)
    image_unknown(facts)
    r, counts, sec, text = generate(tmp, "all", facts, known_path)
    if counts.get("要確認") != len(combined) + 1:
        problems.append("まとめて入れたとき：要確認の件数が %s（%d のはず）" % (counts.get("要確認"), len(combined) + 1))
    no_blank("まとめて入れたとき", sec, problems)
    if problems:
        fail(*problems[:12])
    print("取れない場合 %d 通りが、どれも1件ずつ「要確認」に数えられ、先頭に出る。ライセンスの欄が空の行は無い" % len(cases))


try:
    if sys.argv[1] == "check":
        check(sys.argv[2], sys.argv[3], sys.argv[4:])
    elif sys.argv[1] == "fake":
        fake(sys.argv[2], sys.argv[3])
    else:
        fail("使い方の誤り")
except SystemExit:
    raise
except Exception as e:
    fail("検査の途中で失敗した: %s: %s" % (type(e).__name__, e))
PY
)"

step7_check() {
  local id="$1" title="$2" out
  shift 2
  if out="$(python3 -c "$STEP7_PY" "$@" 2>&1)"; then
    ok "$id" "${title}（$(one_line "$out")）"
  else
    ng "$id" "$title" "$out"
  fi
}

step7() {
  local tmp out rc1 rc2 t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 md
  echo "== ステップ7：一覧生成（完了条件7） =="

  t1="scripts/make-components.sh が components.md を生成する（リポジトリの components.md と同じ内容）"
  t2="compose.yaml の全イメージが、名称・タグ・ダイジェスト・ライセンスつきで載っている"
  t3="自作イメージごとに、ロックファイルの全パッケージが、名称・版・ライセンスつきで載っている"
  t4="取得済みの全モデルが、名称・版（ID）・ライセンス・ファイルサイズつきで載っている"
  t5="単体ツール（podman-compose など）が、名称・版・ライセンスつきで載っている"
  t6="2章-6の条件に合わないライセンスを混ぜた検証用の入力で、警告が出る"
  t7="ライセンスを判定できなかった部品が「要確認」として数えられ、件数が一覧の先頭に出る"
  t8="同じ状態で2回生成して、内容が変わらない"
  t9="リポジトリの components.md に、要確認と不適合が無い（ライセンスを取れなかった部品が無い）"
  t10="自作イメージごとに、リンク先の実行時ライブラリと同梱ライブラリが、ライセンスつきで載っている。MPL-2.0 の部品に「無改変で使用」とある"

  tmp="$(mktemp -d)"
  STEP7_TMP="$tmp"
  md="${tmp}/components.md"

  if [ ! -x scripts/make-components.sh ]; then
    for out in "7-1 $t1" "7-2 $t2" "7-3 $t3" "7-4 $t4" "7-5 $t5" "7-6 $t6" "7-7 $t7" "7-8 $t8" "7-9 $t9" "7-10 $t10"; do
      ng "${out%% *}" "${out#* }" "scripts/make-components.sh が無い（または実行できない）"
    done
    rm -rf -- "$tmp"; STEP7_TMP=""
    return
  fi

  # 7-1 検証用の出力先に生成する（リポジトリの components.md は書き換えない）。終了コード 2 は「作れなかった」。
  #     できたものが、リポジトリの components.md と同じ内容であること（古い一覧が残っていない）。
  out="$(scripts/make-components.sh --out "$md" 2>&1)"; rc1=$?
  if [ "$rc1" -ge 2 ] || [ ! -s "$md" ]; then
    ng 7-1 "$t1" "生成できなかった（終了コード ${rc1}）: $(printf '%s\n' "$out" | tail -n 3)"
  elif [ ! -f components.md ]; then
    ng 7-1 "$t1" "生成はできたが、リポジトリに components.md が無い（scripts/make-components.sh を実行する）"
  elif ! cmp -s "$md" components.md; then
    ng 7-1 "$t1" "生成はできたが、リポジトリの components.md と内容が違う（scripts/make-components.sh を実行して作り直す）"
  else
    ok 7-1 "${t1}（$(wc -l <"$md") 行）"
  fi

  if [ ! -s "$md" ]; then
    for out in "7-2 $t2" "7-3 $t3" "7-4 $t4" "7-5 $t5"; do
      ng "${out%% *}" "${out#* }" "一覧を生成できなかったので、確かめられない"
    done
  else
    compose_service_table >"${tmp}/services.tsv"
    # 7-2〜7-5 は、いま生成したもの（＝7-1 が通れば、リポジトリのものと同じ）を調べる
    step7_check 7-2 "$t2" check 7-2 "$md" "${tmp}/services.tsv"
    step7_check 7-3 "$t3" check 7-3 "$md" "${tmp}/services.tsv"
    if podman exec ollama ollama list >"${tmp}/ollama-list.txt" 2>/dev/null; then
      step7_check 7-4 "$t4" check 7-4 "$md" "${tmp}/ollama-list.txt"
    else
      ng 7-4 "$t4" "ollama コンテナで ollama list を実行できなかった"
    fi
    step7_check 7-5 "$t5" check 7-5 "$md" "$PODMAN_COMPOSE_VERSION"
  fi

  # 7-6・7-7 作りものの事実（--facts）と、検証用の行を足した対応表（--known）で、一覧を作らせる。
  #          本物のイメージ・モデル・対応表は使わず、書き換えない。
  step7_check 7-6 "$t6" fake 7-6 "$tmp"
  step7_check 7-7 "$t7" fake 7-7 "$tmp"

  # 7-8 もう1回生成して、1回目と同じ内容であること
  if [ ! -s "$md" ]; then
    ng 7-8 "$t8" "1回目を生成できなかった"
  else
    out="$(scripts/make-components.sh --out "${tmp}/components-2.md" 2>&1)"; rc2=$?
    if [ "$rc2" -ge 2 ] || [ ! -s "${tmp}/components-2.md" ]; then
      ng 7-8 "$t8" "2回目を生成できなかった（終了コード ${rc2}）"
    elif cmp -s "$md" "${tmp}/components-2.md" && [ "$rc1" -eq "$rc2" ]; then
      ok 7-8 "$t8"
    else
      ng 7-8 "$t8" "1回目と2回目で内容が違う: $(diff "$md" "${tmp}/components-2.md" | grep -c '^[<>]') 行"
    fi
  fi

  # 7-9・7-10 は、指示書の 7-1〜7-8 に足した検査（docs/archive/progress-ver0.md の表の33）。リポジトリの components.md を調べる。
  if [ ! -f components.md ]; then
    ng 7-9 "$t9" "リポジトリに components.md が無い"
    ng 7-10 "$t10" "リポジトリに components.md が無い"
  else
    compose_service_table >"${tmp}/services.tsv"
    step7_check 7-9 "$t9" check 7-9 components.md
    step7_check 7-10 "$t10" check 7-10 components.md "${tmp}/services.tsv"
  fi

  rm -rf -- "$tmp"; STEP7_TMP=""
}

# ---- ステップ8の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
#   hash <バンドル> <出力JSON>                      バンドルの全ファイルの SHA-256 を1回だけ計算して書く（8-3・8-4 が読む）
#   check 8-1 <バンドル>
#   check 8-2 <バンドル> <サービスの表> <モデル名の一覧>
#   check 8-3 <バンドル> <hash の出力>
#   check 8-4 <バンドル> <hash の出力>
#   check 8-6 <手順書>
#   check 8-7 <手順書> <進捗メモ> <既知の制限>
# 環境変数 STEP8_NO_PODMAN=1 のときは、開発機のイメージとの照合を飛ばす（作りものの入力で判定を確かめるときだけ使う）。
STEP8_PY="$(cat <<'PY'
import hashlib, json, os, re, subprocess, sys, tarfile

EVAL_SET = ("eval/questions.jsonl", "eval/questions-review.md")
MANIFEST = "corpus/manifest.yaml"
TOOLS_DIR = "tools/podman-compose"
DOTENV_MIN = (1, 2, 5)   # 勧告 GHSA-3f4c-pq79-c39p の修正版（docs/archive/progress-ver0.md の表の35）

def fail(msg):
    print(msg)
    sys.exit(1)

def git(*args, binary=False):
    r = subprocess.run(["git"] + list(args), capture_output=True)
    if r.returncode != 0:
        raise RuntimeError("git %s が失敗した: %s" % (" ".join(args), r.stderr.decode("utf-8", "replace").strip()))
    return r.stdout if binary else r.stdout.decode("utf-8")

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def bundle_files(bundle):
    """バンドルの中の全部の項目。戻り値は（通常のファイルの相対パス、通常のファイルでもディレクトリでもないもの）"""
    files, odd = [], []
    for root, dirs, names in os.walk(bundle):
        for d in dirs:
            if os.path.islink(os.path.join(root, d)):
                odd.append(os.path.relpath(os.path.join(root, d), bundle))
        for n in names:
            p = os.path.join(root, n)
            rel = os.path.relpath(p, bundle)
            if os.path.islink(p) or not os.path.isfile(p):
                odd.append(rel)
            else:
                files.append(rel)
    return sorted(files), sorted(odd)

def read_commit_id(bundle):
    p = os.path.join(bundle, "COMMIT_ID")
    if not os.path.isfile(p):
        fail("バンドルに COMMIT_ID が無い")
    c = open(p, encoding="utf-8").read().strip()
    if not re.fullmatch(r"[0-9a-f]{40}", c):
        fail("COMMIT_ID の中身がコミット ID（40 桁）ではない")
    return c

def git_blob_id(data):
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()

def tree_at(commit):
    """コミットの全ファイル。パス → (モード, blob の ID)"""
    out = {}
    for rec in git("ls-tree", "-r", "-z", commit).split("\0"):
        if not rec:
            continue
        meta, path = rec.split("\t", 1)
        mode, typ, oid = meta.split()
        out[path] = (mode, oid)
    return out

def parse_lock(path):
    """ロックファイル → [(名前, 版, {ハッシュ})]"""
    entries, cur = [], None
    for raw in open(path, encoding="utf-8"):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"^([A-Za-z0-9_.-]+)==([^\s\\;]+)", line)
        if m:
            cur = (m.group(1), m.group(2), set())
            entries.append(cur)
        for h in re.findall(r"--hash=sha256:([0-9a-f]{64})", line):
            if cur is None:
                fail("ロックファイルを読めない（ハッシュの前にパッケージの行が無い）")
            cur[2].add(h)
    return entries

def norm(name):
    return re.sub(r"[-_.]+", "_", name).lower()

def version_tuple(v):
    return tuple(int(x) for x in re.findall(r"\d+", v)[:3])

def check_8_1(bundle):
    if not os.path.isdir(bundle):
        fail("%s/ が無い（scripts/make-bundle.sh を実行する）" % bundle)
    commit = read_commit_id(bundle)
    try:
        git("rev-parse", "--is-inside-work-tree")
    except Exception:
        fail("git の履歴が無いので、バンドルの作成元を確かめられない")
    if subprocess.run(["git", "cat-file", "-e", commit + "^{commit}"], capture_output=True).returncode != 0:
        fail("COMMIT_ID のコミット %s が、このリポジトリに無い" % commit[:12])
    if subprocess.run(["git", "merge-base", "--is-ancestor", commit, "HEAD"], capture_output=True).returncode != 0:
        fail("COMMIT_ID のコミット %s が、HEAD の祖先ではない（バンドルを作り直す）" % commit[:12])
    allowed = {"docs/progress.md"}
    changed = set(x for x in git("diff", "--name-only", "-z", commit, "HEAD").split("\0") if x)
    dirty = set()
    for rec in git("status", "--porcelain", "-z", "--untracked-files=all").split("\0"):
        if rec:
            dirty.add(rec[3:])
    bad = sorted((changed | dirty) - allowed)
    if bad:
        fail("バンドルを作ったあとに変わったファイルがある（scripts/make-bundle.sh で作り直す）: %s" % ", ".join(bad[:8]))
    print("作成元のコミット %s。そのあとに変わったのは docs/progress.md だけ" % commit[:12])

def check_8_2(bundle, services_tsv, models_txt):
    problems, notes = [], []
    commit = read_commit_id(bundle)
    files, odd = bundle_files(bundle)
    if odd:
        problems.append("通常のファイルでないものがある: %s" % ", ".join(odd[:5]))
    tree = tree_at(commit)

    # イメージ
    rows = {}
    tsv = os.path.join(bundle, "images", "images.tsv")
    if not os.path.isfile(tsv):
        problems.append("images/images.tsv（イメージの台帳）が無い")
    else:
        for line in open(tsv, encoding="utf-8"):
            if line.startswith("#") or not line.strip():
                continue
            cols = line.rstrip("\n").split("\t")
            if len(cols) != 4:
                problems.append("台帳の行の項目が 4 つでない")
                continue
            rows[cols[0]] = {"ref": cols[1], "id": cols[2], "file": cols[3]}
    want = []
    for line in open(services_tsv, encoding="utf-8"):
        c = line.rstrip("\n").split("\t")
        if len(c) >= 4 and c[3] != "-":
            want.append((c[0], c[3]))
    if not want:
        problems.append("compose.yaml からイメージを1件も読めなかった")
    for svc, ref in want:
        row = rows.get(svc)
        if row is None:
            problems.append("%s：台帳に行が無い" % svc)
            continue
        if row["ref"] != ref:
            problems.append("%s：台帳の名称・タグ・ダイジェストが compose.yaml と違う" % svc)
        if not re.fullmatch(r"[0-9a-f]{64}", row["id"]):
            problems.append("%s：台帳のイメージ ID が 64 桁でない" % svc)
        name_tag = ref.split("@", 1)[0]
        if ":" not in name_tag.rsplit("/", 1)[-1]:
            problems.append("%s：タグが無い" % svc)
        path = os.path.join(bundle, row["file"])
        if os.path.dirname(row["file"]) != "images" or not os.path.isfile(path) or os.path.getsize(path) == 0:
            problems.append("%s：保存ファイル %s が無い（または空）" % (svc, row["file"]))
            continue
        try:
            with tarfile.open(path) as tf:
                mf = json.load(tf.extractfile("manifest.json"))
            ids = [re.sub(r"\.json$", "", os.path.basename(m.get("Config", ""))).replace("sha256:", "") for m in mf]
            tags = [t for m in mf for t in (m.get("RepoTags") or [])]
            if row["id"] not in ids:
                problems.append("%s：保存ファイルの中のイメージ ID が台帳と違う" % svc)
            if name_tag not in tags:
                problems.append("%s：保存ファイルに %s の名前が無い" % (svc, name_tag))
        except Exception as e:
            problems.append("%s：保存ファイルを読めない（%s）" % (svc, type(e).__name__))
        if os.environ.get("STEP8_NO_PODMAN") != "1":
            r = subprocess.run(["podman", "image", "inspect", ref, "--format", "{{.Id}}"], capture_output=True, text=True)
            if r.returncode != 0:
                problems.append("%s：開発機に %s のイメージが無い" % (svc, ref))
            elif r.stdout.strip().splitlines()[-1] != row["id"]:
                problems.append("%s：台帳のイメージ ID が、いまのイメージと違う（バンドルを作り直す）" % svc)
    extra = sorted(set(rows) - set(s for s, _ in want))
    if extra:
        problems.append("台帳に、compose.yaml に無いサービスがある: %s" % ", ".join(extra))
    notes.append("イメージ %d" % len(want))

    # モデル（models.tar の中を読む。Ollama の保存場所には相対リンクがあるので、tar にまとめてある）
    names = [x.strip() for x in open(models_txt, encoding="utf-8") if x.strip()]
    if not names:
        problems.append("取得済みのモデルを1件も読めなかった")
    blobs = 0
    mtar = os.path.join(bundle, "models.tar")
    if not os.path.isfile(mtar):
        problems.append("models.tar が無い")
    else:
        with tarfile.open(mtar) as tf:
            members = {}
            for ti in tf:
                name = ti.name[2:] if ti.name.startswith("./") else ti.name
                if not (name == "models" or name.startswith("models/")) or ".." in name.split("/"):
                    problems.append("models.tar に、models/ の外のパスがある: %s" % name)
                if ti.issym():
                    target = os.path.normpath(os.path.join(os.path.dirname(name), ti.linkname))
                    if ti.linkname.startswith("/") or not target.startswith("models/"):
                        problems.append("models.tar に、models/ の外を指すリンクがある: %s" % name)
                elif not (ti.isfile() or ti.isdir()):
                    problems.append("models.tar に、通常のファイル・ディレクトリ・リンクでないものがある: %s" % name)
                members[name] = ti
            for name in names:
                model, _, tag = name.partition(":")
                mpath = "models/manifests/registry.ollama.ai/library/%s/%s" % (model, tag or "latest")
                ti = members.get(mpath)
                if ti is None or not ti.isfile():
                    problems.append("モデル %s：manifest が無い" % name)
                    continue
                try:
                    m = json.load(tf.extractfile(ti))
                    layers = [m["config"]] + list(m["layers"])
                except Exception as e:
                    problems.append("モデル %s：manifest を読めない（%s）" % (name, type(e).__name__))
                    continue
                for layer in layers:
                    b = members.get("models/blobs/" + layer["digest"].replace(":", "-"))
                    if b is None or not b.isfile():
                        problems.append("モデル %s：blob %s が無い" % (name, layer["digest"][7:19]))
                    elif b.size != layer["size"]:
                        problems.append("モデル %s：blob %s の大きさが manifest と違う" % (name, layer["digest"][7:19]))
                    else:
                        blobs += 1
    notes.append("モデル %d（blob %d）" % (len(names), blobs))

    # podman-compose 本体と依存
    lock = os.path.join(bundle, TOOLS_DIR, "requirements.lock")
    wdir = os.path.join(bundle, TOOLS_DIR, "wheels")
    if not os.path.isfile(lock):
        problems.append("%s/requirements.lock が無い" % TOOLS_DIR)
    else:
        rel = TOOLS_DIR + "/requirements.lock"
        if rel not in tree or git_blob_id(open(lock, "rb").read()) != tree[rel][1]:
            problems.append("バンドルのロックが、リポジトリの %s と違う" % rel)
        entries = parse_lock(lock)
        wheels = sorted(os.listdir(wdir)) if os.path.isdir(wdir) else []
        used = set()
        lock_names = set(norm(n) for n, _, _ in entries)
        for need in ("podman_compose", "python_dotenv", "pyyaml"):
            if need not in lock_names:
                problems.append("ロックに %s が無い" % need)
        for name, ver, hashes in entries:
            if not hashes:
                problems.append("%s：ロックにハッシュが無い" % name)
            prefix = "%s-%s-" % (norm(name), ver)
            hit = [w for w in wheels if w.endswith(".whl") and norm(w.split("-")[0]) + "-" + w.split("-")[1] + "-" == prefix]
            good = [w for w in hit if sha256_file(os.path.join(wdir, w)) in hashes]
            if not good:
                problems.append("%s %s：ロックのハッシュに合う wheel が無い" % (name, ver))
            used.update(good)
            if norm(name) == "python_dotenv" and version_tuple(ver) < DOTENV_MIN:
                problems.append("python-dotenv が %s（1.2.5 以上にする。勧告 GHSA-3f4c-pq79-c39p）" % ver)
        stray = sorted(set(wheels) - used)
        if stray:
            problems.append("ロックに無いファイルが wheels にある: %s" % ", ".join(stray[:5]))
        notes.append("wheel %d（%s）" % (len(used), "、".join("%s %s" % (n, v) for n, v, _ in entries)))

    # リポジトリ
    rpath = os.path.join(bundle, "repo.tar")
    if not os.path.isfile(rpath):
        problems.append("repo.tar が無い")
    else:
        expect = dict((p, v) for p, v in tree.items() if p not in EVAL_SET)
        seen = {}
        inner_commit = None
        with tarfile.open(rpath) as tf:
            for ti in tf:
                name = ti.name[2:] if ti.name.startswith("./") else ti.name
                if ti.isdir() or ti.type == tarfile.XGLTYPE:
                    continue
                if not ti.isfile():
                    problems.append("repo.tar に通常のファイルでないものがある: %s" % name)
                    continue
                data = tf.extractfile(ti).read()
                if name == "COMMIT_ID":
                    inner_commit = data.decode("utf-8", "replace").strip()
                    continue
                seen[name] = (git_blob_id(data), ti.mode)
        missing = sorted(set(expect) - set(seen))
        surplus = sorted(set(seen) - set(expect))
        differ = sorted(p for p in expect if p in seen and seen[p][0] != expect[p][1])
        noexec = sorted(p for p in expect if p in seen and expect[p][0] == "100755" and not seen[p][1] & 0o100)
        if missing:
            problems.append("repo.tar に無いファイルがある: %s" % ", ".join(missing[:5]))
        if surplus:
            problems.append("repo.tar に、作成元のコミットに無いファイルがある: %s" % ", ".join(surplus[:5]))
        if differ:
            problems.append("repo.tar の中身が、作成元のコミットと違う: %s" % ", ".join(differ[:5]))
        if noexec:
            problems.append("repo.tar で実行権限が落ちている: %s" % ", ".join(noexec[:5]))
        if inner_commit != commit:
            problems.append("repo.tar の中の COMMIT_ID が、バンドルの COMMIT_ID と違う（または無い）")
        notes.append("リポジトリ %d ファイル" % len(seen))

    # 直下のファイル
    for top, rel in (("components.md", "components.md"), ("restore.sh", "scripts/restore.sh")):
        p = os.path.join(bundle, top)
        if not os.path.isfile(p):
            problems.append("%s が無い" % top)
        elif rel not in tree or git_blob_id(open(p, "rb").read()) != tree[rel][1]:
            problems.append("バンドルの %s が、作成元のコミットの %s と違う" % (top, rel))
    s = os.path.join(bundle, "SHA256SUMS")
    if not os.path.isfile(s) or os.path.getsize(s) == 0:
        problems.append("SHA256SUMS が無い（または空）")

    if problems:
        fail("；".join(problems[:10]) + ("（ほか %d 件）" % (len(problems) - 10) if len(problems) > 10 else ""))
    print("、".join(notes) + "、COMMIT_ID、components.md、restore.sh、SHA256SUMS")

def do_hash(bundle, out):
    files, odd = bundle_files(bundle)
    result = {"odd": odd, "files": {}}
    for rel in files:
        result["files"][rel] = sha256_file(os.path.join(bundle, rel))
    json.dump(result, open(out, "w", encoding="utf-8"))

def read_sums(bundle):
    listed = {}
    p = os.path.join(bundle, "SHA256SUMS")
    if not os.path.isfile(p):
        fail("SHA256SUMS が無い")
    for n, line in enumerate(open(p, encoding="utf-8"), 1):
        line = line.rstrip("\n")
        m = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
        if not m:
            fail("SHA256SUMS の %d 行目を読めない" % n)
        rel = m.group(2)
        rel = rel[2:] if rel.startswith("./") else rel
        if rel.startswith("/") or ".." in rel.split("/"):
            fail("SHA256SUMS の %d 行目のパスが、バンドルの外を指している" % n)
        if rel in listed:
            fail("SHA256SUMS に同じパスが2回ある（%d 行目）" % n)
        listed[rel] = m.group(1)
    return listed

def check_8_3(bundle, hashes_json):
    got = json.load(open(hashes_json, encoding="utf-8"))
    listed = read_sums(bundle)
    actual = dict(got["files"])
    actual.pop("SHA256SUMS", None)
    problems = []
    if got["odd"]:
        problems.append("通常のファイルでないものがある: %s" % ", ".join(got["odd"][:5]))
    missing = sorted(set(listed) - set(actual))
    unlisted = sorted(set(actual) - set(listed))
    differ = sorted(p for p in listed if p in actual and listed[p] != actual[p])
    if not listed:
        problems.append("SHA256SUMS が空")
    if missing:
        problems.append("SHA256SUMS にあるのに無いファイル %d 件: %s" % (len(missing), ", ".join(missing[:5])))
    if unlisted:
        problems.append("SHA256SUMS に載っていないファイル %d 件: %s" % (len(unlisted), ", ".join(unlisted[:5])))
    if differ:
        problems.append("ハッシュが一致しないファイル %d 件: %s" % (len(differ), ", ".join(differ[:5])))
    if problems:
        fail("；".join(problems))
    total = sum(os.path.getsize(os.path.join(bundle, p)) for p in actual)
    print("%d ファイル、計 %.1f GB" % (len(actual), total / 1e9))

FORBIDDEN_DIRS = (("work",), ("data",), ("traces",), ("eval", "results"))

def forbidden_name(rel):
    parts = rel.split("/")
    base = parts[-1].lower()
    if base.endswith(".pdf"):
        return "PDF"
    if re.match(r"questions.*\.(jsonl|md)$", base) or rel in EVAL_SET:
        return "評価セット"
    for d in FORBIDDEN_DIRS:
        for i in range(len(parts) - len(d)):
            if tuple(parts[i:i + len(d)]) == d:
                return "/".join(d) + "/ の中身"
    return None

def check_8_4(bundle, hashes_json):
    got = json.load(open(hashes_json, encoding="utf-8"))
    banned = {}
    if os.path.isfile(MANIFEST):
        for h in re.findall(r"^\s*sha256:\s*[\"']?([0-9a-f]{64})", open(MANIFEST, encoding="utf-8").read(), re.M):
            banned[h] = "題材（manifest の SHA-256 と同じ中身）"
    if not banned:
        fail("manifest から題材の SHA-256 を1件も読めなかった")
    n_eval = 0
    for p in EVAL_SET:
        if os.path.isfile(p):
            banned[sha256_file(p)] = "評価セット（%s と同じ中身）" % p
            n_eval += 1
    problems = []
    checked = 0
    for rel, h in got["files"].items():
        checked += 1
        # バンドルの models/ は Ollama のモデル。名前の検査では、バンドル直下の区分（images、models、tools）を除いて見る
        why = forbidden_name(rel)
        if why:
            problems.append("%s：%s" % (rel, why))
        if h in banned:
            problems.append("%s：%s" % (rel, banned[h]))
    rpath = os.path.join(bundle, "repo.tar")
    inner = 0
    if os.path.isfile(rpath):
        with tarfile.open(rpath) as tf:
            for ti in tf:
                if not ti.isfile():
                    continue
                inner += 1
                name = ti.name[2:] if ti.name.startswith("./") else ti.name
                why = forbidden_name(name)
                if why:
                    problems.append("repo.tar の %s：%s" % (name, why))
                h = hashlib.sha256(tf.extractfile(ti).read()).hexdigest()
                if h in banned:
                    problems.append("repo.tar の %s：%s" % (name, banned[h]))
    else:
        problems.append("repo.tar が無い")
    if problems:
        fail("；".join(problems[:8]) + ("（ほか %d 件）" % (len(problems) - 8) if len(problems) > 8 else ""))
    print("バンドルの %d ファイルと repo.tar の中の %d ファイルを、名前と中身のハッシュ（題材 %d、評価セット %d）で調べた"
          % (checked, inner, len(banned) - n_eval, n_eval))

def sections(text):
    """見出し（# の並び）ごとに、(見出し, 次の同じ深さ以上の見出しまでの本文) を返す"""
    lines = text.split("\n")
    heads, fenced = [], False
    for i, l in enumerate(lines):
        if l.lstrip().startswith("```"):
            fenced = not fenced      # コードの枠の中の「# ...」は、見出しではない
            continue
        m = None if fenced else re.match(r"^(#{1,6})\s+(.*)", l)
        if m:
            heads.append((i, len(m.group(1)), m.group(2).strip()))
    out = []
    for k, (i, depth, title) in enumerate(heads):
        end = len(lines)
        for j, d, _ in heads[k + 1:]:
            if d <= depth:
                end = j
                break
        out.append((title, "\n".join(lines[i + 1:end])))
    return out

def check_8_6(manual):
    if not os.path.isfile(manual):
        fail("%s が無い" % manual)
    secs = sections(open(manual, encoding="utf-8").read())
    problems = []
    v = [b for t, b in secs if "復元の検証" in t]
    if not v:
        problems.append("見出しに「復元の検証」のある項が無い")
    else:
        body = v[0]
        order = [("新しい WSL ディストリ", r"新しい\s*WSL\s*ディストリ"), ("ネットワークを切る", r"ネットワークを切"),
                 ("restore.sh", r"restore\.sh"), ("題材", r"題材"), ("評価セット", r"評価セット"),
                 ("podman compose up -d", r"podman compose up -d"), ("ingest.sh extract", r"scripts/ingest\.sh extract"),
                 ("ingest.sh load", r"scripts/ingest\.sh load"), ("eval.sh run", r"scripts/eval\.sh run"),
                 ("verify.sh step1〜5", r"scripts/verify\.sh step1 step2 step3 step4 step5")]
        pos = 0
        for label, pat in order:
            m = re.compile(pat).search(body, pos)
            if not m:
                problems.append("「復元の検証」の項に、この順では「%s」が出てこない" % label)
                break
            pos = m.end()
    w = [b for t, b in secs if "丸ごと" in t and "WSL" in t]
    if not w:
        problems.append("見出しに「WSL」と「丸ごと」のある項が無い")
    else:
        for need in ("wsl --export", "wsl --import"):
            if need not in w[0]:
                problems.append("WSL ディストリを丸ごと持ち込む項に「%s」が無い" % need)
    if problems:
        fail("；".join(problems))
    print("「復元の検証」の項に 10 の手順が順に出ている。WSL ディストリを丸ごと持ち込む項がある")

def check_8_7(manual, progress, limits, *more_progress):
    # 「手順書に書く項目」の表は、進捗メモと、ver0 の進捗メモの移動先（9-6。あれば）の両方から読む。
    for p in (manual, progress, limits):
        if not os.path.isfile(p):
            fail("%s が無い" % p)
    items, found_section = [], False
    for p in (progress,) + tuple(x for x in more_progress if os.path.isfile(x)):
        m = re.search(r"^## 手順書に書く項目\n(.*?)(?=^## |^---$|\Z)", open(p, encoding="utf-8").read(), re.S | re.M)
        if not m:
            continue
        found_section = True
        for line in m.group(1).split("\n"):
            c = [x.strip() for x in line.strip().strip("|").split("|")]
            if line.startswith("|") and len(c) >= 2 and c[0] not in ("項目", "") and not set(c[0]) <= set("-: "):
                items.append(c[0])
    if not found_section:
        fail("進捗メモに「手順書に書く項目」の節が無い")
    if len(items) < 20:
        fail("進捗メモの「手順書に書く項目」の表から読めた行が %d 件しか無い" % len(items))
    mtext = open(manual, encoding="utf-8").read()
    missing = [i for i in items if i not in mtext]
    problems = []
    if missing:
        problems.append("手順書に無い項目 %d 件: %s" % (len(missing), "、".join(missing[:6])))
    if not any("未確認" in t for t, _ in sections(mtext)):
        problems.append("手順書に、見出しに「未確認」のある節が無い")
    lsecs = [(t, b) for t, b in sections(open(limits, encoding="utf-8").read()) if "持ち込み" in t]
    if not lsecs:
        problems.append("既知の制限に、見出しに「持ち込み」のある章が無い")
    elif "未確認" not in lsecs[0][0] + lsecs[0][1] or "9.3" not in lsecs[0][1]:
        problems.append("既知の制限の持ち込みの章に、未確認の事項（指示書 9.3 の復元の検証）の記述が無い")
    if problems:
        fail("；".join(problems))
    print("「手順書に書く項目」の %d 行が手順書にある。未確認の事項の節が、手順書と既知の制限にある" % len(items))

try:
    if sys.argv[1] == "hash":
        do_hash(sys.argv[2], sys.argv[3])
    elif sys.argv[1] == "check":
        which = sys.argv[2]
        a = sys.argv[3:]
        {"8-1": check_8_1, "8-2": check_8_2, "8-3": check_8_3, "8-4": check_8_4,
         "8-6": check_8_6, "8-7": check_8_7}[which](*a)
    else:
        fail("使い方の誤り")
except SystemExit:
    raise
except Exception as e:
    fail("検査の途中で失敗した: %s: %s" % (type(e).__name__, e))
PY
)"

step8_check() {
  local id="$1" title="$2" out
  shift 2
  if out="$(python3 -c "$STEP8_PY" check "$id" "$@" 2>&1)"; then
    ok "$id" "${title}（$(one_line "$out")）"
  else
    ng "$id" "$title" "$out"
  fi
}

# 8-5 の偽バンドルを作る（数 KB）。中身は意味のない文字列。
step8_fake_bundle() {
  local dir="$1"
  mkdir -p "${dir}/images" "${dir}/models/blobs"
  printf 'fake image\n' >"${dir}/images/a.tar"
  printf 'fake blob 0123456789\n' >"${dir}/models/blobs/sha256-0000"
  printf 'fake repo\n' >"${dir}/repo.tar"
  printf '%040d\n' 0 >"${dir}/COMMIT_ID"
  ( cd "$dir" && find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum >SHA256SUMS )
}

step8() {
  local tmp out rc t1 t2 t3 t4 t5 t6 t7 b case_name bad dest secs
  echo "== ステップ8：持ち込み（完了条件6） =="

  t1="scripts/make-bundle.sh が bundle/ を作る（いまのリポジトリから作ったもの）"
  t2="バンドルに 9.1 の中身がそろっている"
  t3="バンドルの全ファイルが SHA256SUMS と一致する"
  t4="バンドルに、題材PDF・評価セット・中間ファイル・DBの中身・トレース・評価結果が入っていない"
  t5="scripts/restore.sh が、中身を1つ壊したバンドルを拒否する"
  t6="docs/持ち込み手順書.md に、9.3 の手順の項と、設定済みのWSLディストリを丸ごと持ち込む手順の項がある"
  t7="手順書に「手順書に書く項目」がすべて入っている。まっさらな環境で未確認の事項が、手順書と既知の制限に書いてある"

  tmp="$(mktemp -d)"
  STEP8_TMP="$tmp"

  # 8-1〜8-4 は、検証の外で作ったバンドル（bundle/）を調べる（13.2）
  if [ ! -x scripts/make-bundle.sh ]; then
    ng 8-1 "$t1" "scripts/make-bundle.sh が無い（または実行できない）"
  elif ! has_git_history; then
    ng 8-1 "$t1" "git の履歴が無いので、バンドルの作成元を確かめられない"
  else
    step8_check 8-1 "$t1" bundle
  fi
  if [ ! -d bundle ] || [ ! -f bundle/COMMIT_ID ]; then
    ng 8-2 "$t2" "bundle/ が無い（scripts/make-bundle.sh を実行する）"
    ng 8-3 "$t3" "bundle/ が無い"
    ng 8-4 "$t4" "bundle/ が無い"
  else
    if ! has_git_history; then
      ng 8-2 "$t2" "git の履歴が無いので、リポジトリの中身と照らせない"
    elif ! out="$(podman exec ollama ollama list 2>&1)"; then
      ng 8-2 "$t2" "ollama list が失敗した: ${out}"
    else
      printf '%s\n' "$out" | awk 'NR > 1 && $1 != "" { print $1 }' >"${tmp}/models.txt"
      compose_service_table >"${tmp}/services.tsv"
      step8_check 8-2 "$t2" bundle "${tmp}/services.tsv" "${tmp}/models.txt"
    fi
    secs="$(date +%s)"
    if ! out="$(python3 -c "$STEP8_PY" hash bundle "${tmp}/hashes.json" 2>&1)"; then
      ng 8-3 "$t3" "ハッシュを計算できなかった: ${out}"
      ng 8-4 "$t4" "ハッシュを計算できなかった"
    else
      secs="$(( $(date +%s) - secs ))"
      step8_check 8-3 "${t3}（計算に ${secs} 秒）" bundle "${tmp}/hashes.json"
      step8_check 8-4 "$t4" bundle "${tmp}/hashes.json"
    fi
  fi

  # 8-5 検証用の小さな偽バンドルで確かめる。本物のバンドルと復元先には触れない
  if [ ! -x scripts/restore.sh ]; then
    ng 8-5 "$t5" "scripts/restore.sh が無い（または実行できない）"
  else
    bad=""
    b="${tmp}/fake-ok"; step8_fake_bundle "$b"
    out="$(scripts/restore.sh --bundle "$b" --check-only 2>&1)"; rc=$?
    [ "$rc" -eq 0 ] || bad="${bad}壊していない偽バンドルを拒否した（終了コード ${rc}）: $(one_line "$out")；"
    for case_name in 1バイト変えた 1ファイル消した SHA256SUMSに無いファイルを足した; do
      b="${tmp}/fake-${case_name}"; step8_fake_bundle "$b"
      case "$case_name" in
        1バイト変えた) printf 'fake blob 0123456780\n' >"${b}/models/blobs/sha256-0000" ;;
        1ファイル消した) rm -f -- "${b}/images/a.tar" ;;
        SHA256SUMSに無いファイルを足した) printf 'extra\n' >"${b}/models/extra.bin" ;;
      esac
      out="$(scripts/restore.sh --bundle "$b" --check-only 2>&1)"; rc=$?
      [ "$rc" -ne 0 ] || bad="${bad}${case_name}偽バンドルを、--check-only が通した；"
      dest="${tmp}/dest-${case_name}"
      out="$(HOME="${tmp}/home" scripts/restore.sh --bundle "$b" --dest "$dest" 2>&1)"; rc=$?
      [ "$rc" -ne 0 ] || bad="${bad}${case_name}偽バンドルで、復元が終了コード 0 で終わった；"
      [ ! -e "$dest" ] || bad="${bad}${case_name}偽バンドルで、復元先が作られた；"
      [ ! -e "${tmp}/home" ] || bad="${bad}${case_name}偽バンドルで、ホームに何かが書かれた；"
    done
    if [ -z "$bad" ]; then
      ok 8-5 "${t5}（壊していない偽バンドルは通し、1バイト変えた・1ファイル消した・載っていないファイルを足した、の3通りを拒否。復元先は作られない）"
    else
      ng 8-5 "$t5" "$bad"
    fi
  fi

  step8_check 8-6 "$t6" "docs/持ち込み手順書.md"
  step8_check 8-7 "$t7" "docs/持ち込み手順書.md" docs/progress.md "docs/既知の制限.md" "$PROGRESS_ARCHIVE"

  rm -rf -- "$tmp"; STEP8_TMP=""
}

# ---- ステップ9の検査のうち、ホストの python3（標準ライブラリ）で行うもの ----
# 成功したら補足を1行表示して終了コード0。失敗したら理由を表示して終了コード1。
# 質問文、回答、題材の本文は表示しない（ID、件数、ファイル名だけ）。
#   9-1 <サービス名> <ロックファイル> <イメージの中で調べた結果（JSON）>
#   9-2 <scripts/lock.sh>
#   new-subset <実行前の一覧>            実行のあとに増えた、絞った実行の run_id を表示する
#   9-3 <run_id> <キー=プロンプトのファイル>...
#   9-4 <採点の確認の置き場> <キー=プロンプトのファイル>...
#   9-5 <run_id>
#   9-6 <進捗メモ> <ver0 の進捗メモの移動先>   （標準入力：調べるファイルの一覧。NUL 区切り）
#   9-7 <scripts/test.sh の出力> <終了コード> <テストの置き場>
STEP9_PY="$(cat <<'PY'
import csv, datetime, glob, hashlib, json, os, re, sys

RESULTS = "eval/results"
TRACES_DIR = "traces"
UNSCORABLE = "採点不能"
PROMPT_KEYS = ("faithfulness_statements", "faithfulness_nli", "refusal_judge")
LAST_MOVED_ROW = 38        # ver0 の「人に決めてほしいこと」の表のうち、移動先に移した最後の番号（39 は未決で残す）
LABELS = {"正答": True, "誤答": False}   # 人の読み → 「分からない」で止めたか


class Fail(Exception):
    pass


def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def sha256_of(path):
    try:
        with open(path, "rb") as f:
            return hashlib.sha256(f.read()).hexdigest()
    except OSError as e:
        raise Fail("%s を読めなかった: %s" % (path, e))


def prompt_hashes(pairs):
    out = {}
    for pair in pairs:
        key, _, path = pair.partition("=")
        if not path:
            raise Fail("config.yaml に prompts.%s が無い" % key)
        out[key] = sha256_of(path)
    if sorted(out) != sorted(PROMPT_KEYS):
        raise Fail("プロンプトのキーが3つそろっていない")
    return out


def check_hashes(where, recorded, pairs, problems):
    want = prompt_hashes(pairs)
    if not isinstance(recorded, dict):
        problems.append("%s に、プロンプトのハッシュ（prompt_sha256）が無い" % where)
        return
    for key in PROMPT_KEYS:
        if recorded.get(key) != want[key]:
            problems.append("%s の prompt_sha256.%s が、いまのファイルの SHA-256 と違う（または無い）" % (where, key))


def load_json(path):
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError) as e:
        raise Fail("%s を読めなかった: %s" % (path, e))
    if not isinstance(data, dict):
        raise Fail("%s が、JSON のオブジェクトではない" % path)
    return data


def load_csv(path, columns):
    try:
        with open(path, encoding="utf-8-sig", newline="") as f:
            reader = csv.DictReader(f)
            rows = list(reader)
            have = reader.fieldnames or []
    except (OSError, csv.Error) as e:
        raise Fail("%s を読めなかった: %s" % (path, e))
    missing = [c for c in columns if c not in have]
    if missing:
        raise Fail("%s に列が無い: %s" % (path, ", ".join(missing)))
    return rows


def cmd_9_1(service, lock_path, probe_path):
    try:
        with open(lock_path, encoding="utf-8") as f:
            locked = {norm(m.group(1)): m.group(2) for m in re.finditer(r"^([A-Za-z0-9_.-]+)==([^\s\\;]+)", f.read(), re.M)}
    except OSError as e:
        raise Fail("%s を読めなかった: %s" % (lock_path, e))
    if not locked:
        raise Fail("%s から、パッケージを1つも読めなかった" % lock_path)
    try:
        with open(probe_path, encoding="utf-8") as f:
            probe = json.loads(f.read().strip().split("\n")[-1])
        inside = {norm(name): version for name, version in probe["packages"]}
    except (OSError, ValueError, KeyError, IndexError, TypeError) as e:
        raise Fail("%s のイメージの中を調べた結果を読めなかった: %s" % (service, type(e).__name__))
    problems = []
    missing = sorted(set(locked) - set(inside))
    extra = sorted(set(inside) - set(locked))
    differ = sorted(n for n in set(locked) & set(inside) if locked[n] != inside[n])
    if missing:
        problems.append("%s：ロックにあって、イメージに無い: %s" % (service, "、".join(missing[:6])))
    if extra:
        problems.append("%s：イメージにあって、ロックに無い: %s" % (service, "、".join(extra[:6])))
    if differ:
        problems.append("%s：版がロックと違う: %s" % (service, "、".join("%s（ロック %s、イメージ %s）" % (n, locked[n], inside[n]) for n in differ[:6])))
    if probe.get("pip_importable") is not False:
        problems.append("%s：イメージの中で pip を import できる" % service)
    for key, label in (("pip_files", "pip のファイル"), ("bundled_wheels", "ensurepip に同梱の wheel")):
        if not isinstance(probe.get(key), list):
            problems.append("%s：%s の有無を調べられなかった" % (service, label))
        elif probe[key]:
            problems.append("%s：%s が残っている: %s" % (service, label, "、".join(probe[key][:4])))
    return problems, "%s %d 件" % (service, len(locked))


def cmd_9_2(lock_sh):
    try:
        with open(lock_sh, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        raise Fail("%s を読めなかった: %s" % (lock_sh, e))
    days = re.search(r"^MIN_AGE_DAYS=(\d+)", text, re.M)
    block = re.search(r"^EXCEPTIONS=\(\n(.*?)^\)", text, re.S | re.M)
    if not days or not block:
        raise Fail("%s から、MIN_AGE_DAYS か EXCEPTIONS を読めなかった" % lock_sh)
    cutoff = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=int(days.group(1)))
    problems, count = [], 0
    for line in block.group(1).split("\n"):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        m = re.fullmatch(r'"([^|"]+)\|([^|"]+)\|([^"]+)"', line)
        if not m:
            raise Fail("%s の EXCEPTIONS の行を読めない: %s" % (lock_sh, line[:40]))
        count += 1
        try:
            until = datetime.datetime.strptime(m.group(2), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
        except ValueError:
            raise Fail("%s の EXCEPTIONS の日時を読めない: %s" % (lock_sh, m.group(2)))
        if cutoff >= until:      # scripts/lock.sh が「もう要らない」と知らせるのと同じ条件
            problems.append("%s の例外 %s（%s まで）は、期限を過ぎている（この行を消す。ロックは変わらない）" % (lock_sh, m.group(1), m.group(2)))
    return problems, "例外 %d 行は、どれも期限の内" % count


def cmd_new_subset(before_path):
    with open(before_path, encoding="utf-8") as f:
        before = set(f.read().split())
    new = [n for n in sorted(os.listdir(RESULTS)) if n not in before and not n.startswith(".")
           and os.path.isdir(os.path.join(RESULTS, n))]
    if len(new) != 1 or not new[0].endswith("-subset"):
        raise Fail("絞った実行の結果のディレクトリが、ちょうど1つ増えていない（増えたのは %d）" % len(new))
    print(new[0])


def cmd_9_3(run_id, *pairs):
    scores = load_json(os.path.join(RESULTS, run_id, "scores.json"))
    problems = []
    config = scores.get("config") if isinstance(scores.get("config"), dict) else {}
    recorded = (config.get("eval") or {}).get("prompt_sha256") if isinstance(config.get("eval"), dict) else None
    check_hashes("scores.json の config.eval", recorded, pairs, problems)
    return problems, "絞った実行（%s）の scores.json に、3つのプロンプトの SHA-256 が残り、いまのファイルと一致" % run_id


def scan_traces(wanted):
    found = {t: [] for t in wanted}
    try:
        names = sorted(n for n in os.listdir(TRACES_DIR) if n.endswith(".jsonl"))
    except OSError as e:
        raise Fail("トレースの置き場（%s）を読めなかった: %s" % (TRACES_DIR, e))
    for name in names:
        with open(os.path.join(TRACES_DIR, name), encoding="utf-8", errors="replace") as f:
            for raw in f:
                try:
                    line = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(line, dict) and line.get("trace_id") in found:
                    found[line["trace_id"]].append(line)
    return found


def cmd_9_5(run_id):
    scores = load_json(os.path.join(RESULTS, run_id, "scores.json"))
    rows = load_csv(os.path.join(RESULTS, run_id, "per_question.csv"), ["id", "answerable", "trace_id", "source_count"])
    problems = []
    counts = scores.get("counts")
    if not isinstance(counts, dict):
        raise Fail("scores.json に counts（件数）が無い")
    try:
        numbers = {r["id"]: int(r["source_count"]) for r in rows}
    except ValueError:
        raise Fail("per_question.csv の source_count に、整数でない値がある")
    if any(n < 0 for n in numbers.values()):
        problems.append("per_question.csv の source_count に、負の値がある")
    unanswerable = [r for r in rows if r.get("answerable") == "false"]
    if not unanswerable:
        raise Fail("絞った実行に、答えの無い質問が入っていない")
    for key, want in (("unanswerable", len(unanswerable)),
                      ("unanswerable_with_sources", sum(1 for r in unanswerable if numbers[r["id"]] > 0))):
        if counts.get(key) != want or isinstance(counts.get(key), bool):
            problems.append("scores.json の counts.%s（%s）が、per_question.csv から数えた値（%d）と違う" % (key, counts.get(key), want))
    traces = scan_traces({r["trace_id"] for r in rows})
    for r in rows:
        lines = traces.get(r["trace_id"]) or []
        if len(lines) != 1:
            problems.append("%s の trace_id の行が、traces/ に %d 行ある（1行のはず）" % (r["id"], len(lines)))
        elif not isinstance(lines[0].get("sources"), list) or len(lines[0]["sources"]) != numbers[r["id"]]:
            problems.append("%s の source_count（%d）が、トレースの sources の数と違う" % (r["id"], numbers[r["id"]]))
    return problems, "答えの無い質問 %d 問のうち、出典を付けたのは %s 問（per_question.csv とトレースから数え直した値と一致）" % (
        len(unanswerable), counts.get("unanswerable_with_sources"))


def cmd_9_4(folder, *pairs):
    result = load_json(os.path.join(folder, "result.json"))
    problems = []
    config = result.get("config") if isinstance(result.get("config"), dict) else {}
    recorded = (config.get("eval") or {}).get("prompt_sha256") if isinstance(config.get("eval"), dict) else None
    check_hashes("result.json の config.eval", recorded, pairs, problems)
    if problems:
        problems.append("プロンプトを変えたあとは、scripts/eval.sh judge-check を実行し直す")

    # 「分からない」の判定：人の読み（refusal-labels.csv）と、判定の明細（refusal-rows.csv）
    labels = load_csv(os.path.join(folder, "refusal-labels.csv"), ["run_id", "question_id", "human_label"])
    rows = load_csv(os.path.join(folder, "refusal-rows.csv"), ["run_id", "question_id", "human_label", "judge_label", "match"])
    want = sorted((r["run_id"], r["question_id"], r["human_label"].strip()) for r in labels)
    if any(label not in LABELS for _, _, label in want):
        problems.append("refusal-labels.csv の human_label に、正答・誤答のどちらでもない値（または空欄）がある")
    if sorted((r["run_id"], r["question_id"], r["human_label"]) for r in rows) != want:
        problems.append("refusal-rows.csv の行（実行・質問・人の読み）が、refusal-labels.csv と違う")
    matched = unscorable = 0
    for r in rows:
        if r["judge_label"] == UNSCORABLE:
            unscorable += 1
            agree = False
        elif r["judge_label"] in LABELS:
            agree = r["judge_label"] == r["human_label"]
        else:
            problems.append("refusal-rows.csv の judge_label に、正答・誤答・採点不能のどれでもない値がある")
            continue
        matched += agree
        if r["match"] != ("true" if agree else "false"):
            problems.append("refusal-rows.csv の %s %s の match が、2つの欄の比較と違う" % (r["run_id"], r["question_id"]))
    block = result.get("refusal")
    if not isinstance(block, dict):
        problems.append("result.json に refusal が無い")
    else:
        for key, value in (("total", len(rows)), ("matched", matched), ("unscorable", unscorable)):
            if block.get(key) != value or isinstance(block.get(key), bool):
                problems.append("result.json の refusal.%s（%s）が、明細から数えた値（%d）と違う" % (key, block.get(key), value))

    # 忠実性：記録済みの回答（recorded）と、検証用の回答（case）
    frows = load_csv(os.path.join(folder, "faithfulness-rows.csv"), ["kind", "id", "score", "planted", "planted_unsupported", "passed"])
    recorded_rows = [r for r in frows if r["kind"] == "recorded"]
    case_rows = [r for r in frows if r["kind"] == "case"]
    if len(recorded_rows) + len(case_rows) != len(frows):
        problems.append("faithfulness-rows.csv の kind に、recorded・case のどちらでもない値がある")
    if len(recorded_rows) < 2:
        problems.append("faithfulness-rows.csv に、記録済みの回答（recorded）が %d 行しか無い（2回ぶんが要る）" % len(recorded_rows))
    if len(case_rows) < 5:
        problems.append("faithfulness-rows.csv に、検証用の回答（case）が %d 行しか無い（5 件が要る）" % len(case_rows))
    for r in frows:
        if r["score"] != UNSCORABLE:
            try:
                if not 0 <= float(r["score"]) <= 1:
                    raise ValueError
            except ValueError:
                problems.append("faithfulness-rows.csv の %s の score が、0〜1 の数でも「%s」でもない" % (r["id"], UNSCORABLE))
        if r["passed"] not in ("true", "false"):
            problems.append("faithfulness-rows.csv の %s の passed が、true・false のどちらでもない" % r["id"])
    for r in case_rows:
        try:
            planted, unsupported = int(r["planted"]), int(r["planted_unsupported"])
        except ValueError:
            problems.append("faithfulness-rows.csv の %s の planted の欄が、整数ではない" % r["id"])
            continue
        if (r["passed"] == "true") != (planted > 0 and planted == unsupported):
            problems.append("faithfulness-rows.csv の %s の passed が、planted の欄と合わない" % r["id"])
    for r in recorded_rows:
        if (r["passed"] == "true") != (r["score"] != UNSCORABLE and abs(float(r["score"]) - 1.0) < 1e-6):
            problems.append("faithfulness-rows.csv の %s の passed が、score と合わない（1.0 のときだけ true）" % r["id"])
    block = result.get("faithfulness")
    if not isinstance(block, dict):
        problems.append("result.json に faithfulness が無い")
    else:
        for key, part in (("recorded", recorded_rows), ("cases", case_rows)):
            sub = block.get(key)
            want_pair = {"total": len(part), "passed": sum(1 for r in part if r["passed"] == "true")}
            if not isinstance(sub, dict) or any(sub.get(k) != v or isinstance(sub.get(k), bool) for k, v in want_pair.items()):
                problems.append("result.json の faithfulness.%s の件数が、明細から数えた値（%d 件中 %d 件）と違う"
                                % (key, want_pair["total"], want_pair["passed"]))
    code = result.get("code")
    if not isinstance(code, dict) or not code.get("commit"):
        problems.append("result.json に code.commit が無い")
    passed = lambda part: sum(1 for r in part if r["passed"] == "true")
    return problems, "「分からない」の判定：%d 件中 %d 件が人の読みと一致（採点不能 %d）。忠実性：記録済みの回答 %d 件中 %d 件が 1.0、検証用の回答 %d 件中 %d 件で、混ぜた主張がすべて「根拠なし」。プロンプトは、いまのファイルと同じ" % (
        len(rows), matched, unscorable, len(recorded_rows), passed(recorded_rows), len(case_rows), passed(case_rows))


def cmd_9_6(progress, archive):
    problems = []
    try:
        with open(archive, encoding="utf-8") as f:
            old = f.read()
    except OSError:
        raise Fail("%s が無い（ver0 の記録の移動先）" % archive)
    try:
        with open(progress, encoding="utf-8") as f:
            new = f.read()
    except OSError as e:
        raise Fail("%s を読めなかった: %s" % (progress, e))
    missing = [n for n in range(1, 9) if not re.search(r"^### ステップ%d\s*$" % n, old, re.M)]
    if missing:
        problems.append("%s に、ステップの記録の見出しが無い: %s" % (archive, "、".join(map(str, missing))))
    if not re.search(r"^## 人に決めてほしいこと", old, re.M) or not re.search(r"^\| %d \|" % LAST_MOVED_ROW, old, re.M):
        problems.append("%s に、ver0 の「人に決めてほしいこと」の表（%d まで）が無い" % (archive, LAST_MOVED_ROW))
    heads = re.findall(r"^## (.+?)\s*$", new, re.M)
    for word in ("いまの状態", "人に決めてほしいこと", "手順書に書く項目", "申し送り", "記録"):
        if not any(h.startswith(word) for h in heads):
            problems.append("%s に、見出し「## %s」が無い" % (progress, word))
    left = sorted(set(re.findall(r"^### ステップ([1-8])\s*$", new, re.M)))
    if left:
        problems.append("%s に、ver0 のステップの記録の節が残っている: %s" % (progress, "、".join(left)))
    moved_rows = [m for m in re.findall(r"^\| (\d+) \| \d{4}-\d{2}-\d{2} \|", new, re.M) if int(m) <= LAST_MOVED_ROW]
    if moved_rows:
        problems.append("%s の表に、移したはずの行（%d 以下）が残っている: %s" % (progress, LAST_MOVED_ROW, "、".join(moved_rows[:8])))
    # 移した表（1〜LAST_MOVED_ROW）を、進捗メモの名前で指す記述が残っていないこと
    stale, scanned = [], 0
    for raw in sys.stdin.buffer.read().split(b"\0"):
        if not raw:
            continue
        path = os.fsdecode(raw)
        try:
            with open(path, encoding="utf-8", errors="ignore") as f:
                lines = f.read().split("\n")
        except OSError:
            continue
        scanned += 1
        for number, line in enumerate(lines, 1):
            for m in re.finditer(r"docs/progress\.md[^。\n]*?表の ?(\d+)", line):
                if int(m.group(1)) <= LAST_MOVED_ROW:
                    stale.append("%s の %d 行目" % (path, number))
    if scanned == 0:
        raise Fail("調べるファイルを1つも受け取れなかった")
    if stale:
        problems.append("移した表を docs/progress.md の名前で指す記述が %d か所ある: %s" % (len(stale), "、".join(stale[:6])))
    return problems, "%s に ver0 のステップ1〜8の記録と表（1〜%d）がある。%s は %d 行で、ver0 の記録の節が無い。古い置き場を指す記述は、%d ファイルのどこにも無い" % (
        archive, LAST_MOVED_ROW, progress, new.count("\n"), scanned)


def cmd_9_7(out_path, code, tests_dir):
    try:
        with open(out_path, encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError as e:
        raise Fail("scripts/test.sh の出力を読めなかった: %s" % e)
    tail = " ／ ".join(l.strip() for l in text.strip().split("\n")[-3:])[:300]
    if code != "0":
        raise Fail("scripts/test.sh が終了コード %s で終わった: %s" % (code, tail))
    ran = re.findall(r"^Ran (\d+) tests? in", text, re.M)
    if not ran or int(ran[-1]) < 1 or not re.search(r"^OK\b", text, re.M):
        raise Fail("scripts/test.sh の出力から、通ったテストの数を読めなかった: %s" % tail)
    files = sorted(glob.glob(os.path.join(tests_dir, "**", "test_*.py"), recursive=True))
    targets = []
    for path in files:
        with open(path, encoding="utf-8") as f:
            body = f.read()
        if re.search(r"ragstack\.eval\.(judge|judge_check)\b|from ragstack\.eval import .*\bjudge", body):
            targets.append(path)
    problems = []
    if not targets:
        problems.append("%s の下に、採点のコード（ragstack.eval.judge、judge_check）を対象にしたテストが無い" % tests_dir)
    return problems, "テスト %s 件が通った（テストのファイル %d 個。採点のコードを対象にしたものは %d 個）" % (ran[-1], len(files), len(targets))


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "new-subset":
            cmd_new_subset(*args)
            return 0
        table = {"9-1": cmd_9_1, "9-2": cmd_9_2, "9-3": cmd_9_3, "9-4": cmd_9_4, "9-5": cmd_9_5, "9-6": cmd_9_6,
                 "9-7": cmd_9_7}
        problems, detail = table[cmd](*args)
    except Fail as e:
        print(e)
        return 1
    except Exception as e:
        print("検査を実行できなかった: %s: %s" % (type(e).__name__, e))
        return 1
    if problems:
        print("\n".join(list(dict.fromkeys(problems))[:8]))
        return 1
    print(detail)
    return 0


sys.exit(main())
PY
)"

# 検証（9-3・9-5）が作った、絞った実行の結果を消す。消すのは、実行の前には無かった、名前が -subset で終わるものだけ。
step9_remove_subset() {
  local name
  [ -n "$STEP9_TMP" ] && [ -f "${STEP9_TMP}/before.txt" ] || return 0
  for name in eval/results/*-subset; do
    [ -d "$name" ] || continue
    grep -qxF -- "${name##*/}" "${STEP9_TMP}/before.txt" && continue
    rm -rf -- "$name"
  done
  return 0
}

step9() {
  local t1 t2 t3 t4 t5 t6 t7 out rc svc has_build has_profiles img def lock bad notes n key path pairs=() ids id_a id_b run_id
  local running_image image_id
  echo "== ステップ9：版の更新と採点の直し（完了条件1） =="

  STEP9_TMP="$(mktemp -d)"

  t1="3つの自作イメージが新しいロックと一致し、イメージの中に pip が無い"
  t2="期限を過ぎた例外が scripts/lock.sh に無い。components.md の要確認と不適合が0件"
  t3="忠実性の2つのプロンプトと「分からない」の判定のプロンプトが prompts/ にあり、scores.json の設定に、使ったプロンプトのハッシュが残る"
  t4="採点の確認用の入力（8.2）を採点した結果のファイルがあり、一致した件数が載っている"
  t5="scores.json に、答えの無い質問に出典を付けた件数（8.3）がある"
  t6="ver0 の記録が ${PROGRESS_ARCHIVE} に移され、docs/progress.md に「いまの状態」、未決の事項、有効な申し送りだけが残っている。検査が読む箇所の移動先も直っている"
  t7="直した採点のコードに単体テストがあり、コンテナの中で1コマンドで通る"

  # 9-1 自作イメージ（compose.yaml の build: つきのサービス）ごとに、ネットワークなしのコンテナの中で、入っている
  #     パッケージの一覧を出し、ロックファイルと過不足なく一致することを見る。pip は、本体（モジュール、実行ファイル）も、
  #     Python に同梱の wheel（ensurepip/_bundled/）も無いこと。動いている rag-api が、いまのイメージから作られていること。
  bad=""; notes=""; n=0
  while IFS=$'\t' read -r svc has_build has_profiles img def; do
    [ "$has_build" = "1" ] || continue
    n=$((n + 1))
    lock="$(dirname "$def")/requirements.lock"
    if ! podman image exists "$img" 2>/dev/null; then
      bad="${bad}${svc} のイメージ（${img}）が無い"$'\n'
      continue
    fi
    podman run --rm --network none --entrypoint python "$img" -c '
import glob, importlib.metadata as md, importlib.util, json, os, sysconfig
stdlib = sysconfig.get_paths()["stdlib"]
places = {os.path.dirname(p) for p in (sysconfig.get_paths()["scripts"], "/usr/local/bin/x", "/usr/bin/x")}
print(json.dumps({
    "packages": sorted([d.metadata["Name"], d.version] for d in md.distributions()),
    "pip_importable": importlib.util.find_spec("pip") is not None,
    "pip_files": sorted(p for place in places for p in glob.glob(os.path.join(place, "pip*"))),
    "bundled_wheels": sorted(glob.glob(os.path.join(stdlib, "ensurepip", "_bundled", "*.whl"))),
}))' >"${STEP9_TMP}/probe-${svc}.json" 2>/dev/null </dev/null
    if out="$(python3 -c "$STEP9_PY" 9-1 "$svc" "$lock" "${STEP9_TMP}/probe-${svc}.json" 2>&1)"; then
      notes="${notes}${notes:+、}${out}"
    else
      bad="${bad}${out}"$'\n'
    fi
    if [ "$has_profiles" = "0" ]; then
      running_image="$(podman inspect "$svc" --format '{{.Image}}' 2>/dev/null)"
      image_id="$(podman image inspect "$img" --format '{{.Id}}' 2>/dev/null)"
      if [ -z "$running_image" ] || [ "$running_image" != "$image_id" ]; then
        bad="${bad}動いている ${svc} のコンテナが、いまのイメージ（${image_id:0:12}）から作られていない（${running_image:0:12}）。podman compose up -d --force-recreate ${svc} で作り直す"$'\n'
      fi
    fi
  done < <(compose_service_table)
  if [ "$n" -ne 3 ]; then
    ng 9-1 "$t1" "compose.yaml の自作イメージが ${n} 個（3つのはず）"
  elif [ -n "$bad" ]; then
    ng 9-1 "$t1" "$bad"
  else
    ok 9-1 "${t1}（${notes}。pip の本体と、同梱の wheel は、どのイメージにも無い。動いている rag-api は、いまのイメージ）"
  fi

  # 9-2 期限を過ぎた例外が scripts/lock.sh に無い（判定は scripts/lock.sh と同じ：いまの MIN_AGE_DAYS 日前が、例外の日時以降）。
  #     日がたつと × になる。そのときは行を消す（その版は、例外なしで選ばれるようになっているので、ロックは変わらない）。
  #     components.md は 7-9 と同じ読み方で、要確認と不適合が無いこと。pip の行が無いこと。
  bad=""; notes=""
  if out="$(python3 -c "$STEP9_PY" 9-2 scripts/lock.sh 2>&1)"; then notes="$out"; else bad="${out}"$'\n'; fi
  if [ ! -f components.md ]; then
    bad="${bad}リポジトリに components.md が無い"$'\n'
  else
    if out="$(python3 -c "$STEP7_PY" check 7-9 components.md 2>&1)"; then
      notes="${notes}、components.md：${out}"
    else
      bad="${bad}components.md：${out}"$'\n'
    fi
    if grep -Eq '^\| *pip *\|' components.md; then
      bad="${bad}components.md に pip の行がある（イメージから消したあとに、scripts/make-components.sh で作り直す）"$'\n'
    fi
  fi
  if [ -n "$bad" ]; then ng 9-2 "$t2" "$bad"; else ok 9-2 "${t2}（${notes}。pip の行は無い）"; fi

  # 9-3 3つのプロンプトが prompts/ の下にあり、本文がコードに重複していない（3-6・5-8 と同じ照らし方）。
  #     答えのある質問と無い質問を1問ずつ流し（5-1 と同じ選び方）、その scores.json に、プロンプトのハッシュが残ること。
  # 9-5 同じ実行の scores.json に、答えの無い質問に出典を付けた件数があること。作った結果は消す。
  bad=""
  for key in faithfulness_statements faithfulness_nli refusal_judge; do
    path="$(cfg_get prompts "$key")"
    pairs+=("${key}=${path}")
    case "$path" in
      prompts/*)
        out="$(target_files | python3 -c "$STEP3_PY" prompt "$path" 2>&1)" || bad="${bad}prompts.${key}：${out}"$'\n' ;;
      "") bad="${bad}config.yaml に prompts.${key} が無い"$'\n' ;;
      *)  bad="${bad}config.yaml の prompts.${key}（${path}）が、prompts/ の下を指していない"$'\n' ;;
    esac
  done
  run_id=""
  if [ -n "$bad" ]; then
    ng 9-3 "$t3" "$bad"
    ng 9-5 "$t5" "プロンプトがそろっていないので、絞った実行をしていない"
  elif [ ! -x scripts/eval.sh ] || ! ids="$(python3 -c "$STEP5_PY" pick-ids 2>&1)"; then
    ng 9-3 "$t3" "絞った実行を始められなかった: ${ids:-scripts/eval.sh が無い}"
    ng 9-5 "$t5" "絞った実行を始められなかった"
  else
    read -r id_a id_b <<<"$ids"
    python3 -c "$STEP5_PY" list >"${STEP9_TMP}/before.txt" 2>/dev/null
    timeout "$STEP5_RUN_LIMIT" scripts/eval.sh run --ids "$id_a" "$id_b" >"${STEP9_TMP}/run.out" 2>&1 </dev/null
    rc="$?"
    if [ "$rc" -ne 0 ] || ! run_id="$(python3 -c "$STEP9_PY" new-subset "${STEP9_TMP}/before.txt" 2>&1)"; then
      out="絞った eval run が完走しなかった（終了コード ${rc}）: $(tail -n 3 "${STEP9_TMP}/run.out" | cut -c1-300)${run_id:+ ／ ${run_id}}"
      ng 9-3 "$t3" "$out"
      ng 9-5 "$t5" "$out"
    else
      check_cmd 9-3 "$t3" python3 -c "$STEP9_PY" 9-3 "$run_id" "${pairs[@]}"
      check_cmd 9-5 "$t5" python3 -c "$STEP9_PY" 9-5 "$run_id"
    fi
    step9_remove_subset
  fi

  # 9-4 採点の確認（scripts/eval.sh judge-check。検証の外で実行する）の結果。件数を明細から数え直し、使ったプロンプトが
  #     いまのファイルと同じことを見る。合否の数値（18 件以上、など）は検査にしない（ver1.0 の指示書8.2：直しは2周まで。
  #     届かなければ、記録して進む。この採点で進めるかは、人が決める）。
  check_cmd 9-4 "$t4" python3 -c "$STEP9_PY" 9-4 eval/results/judge-check "${pairs[@]}"

  # 9-6 進捗メモの整理。移した表（1〜38）を、進捗メモの名前で指す記述が、コード・スクリプト・設定と、
  #     文書（README、既知の制限、手順書、部品一覧）に残っていないこと。8-7 の判定が、新しい置き場で通ること。
  if out="$({ target_files; printf '%s\0' ./README.md ./components.md ./docs/既知の制限.md ./docs/持ち込み手順書.md; } \
      | python3 -c "$STEP9_PY" 9-6 docs/progress.md "$PROGRESS_ARCHIVE" 2>&1)"; then
    if bad="$(python3 -c "$STEP8_PY" check 8-7 "docs/持ち込み手順書.md" docs/progress.md "docs/既知の制限.md" "$PROGRESS_ARCHIVE" 2>&1)"; then
      ok 9-6 "${t6}（$(one_line "$out")。8-7 の判定：$(one_line "$bad")）"
    else
      ng 9-6 "$t6" "8-7 の判定が、新しい置き場で通らない: ${bad}"
    fi
  else
    ng 9-6 "$t6" "$out"
  fi

  # 9-7 単体テスト（scripts/test.sh。eval のイメージの中で、ネットワークなしで動く）
  if [ ! -x scripts/test.sh ]; then
    ng 9-7 "$t7" "scripts/test.sh が無い（または実行できない）"
  else
    timeout 600 scripts/test.sh >"${STEP9_TMP}/test.out" 2>&1 </dev/null
    rc="$?"
    check_cmd 9-7 "$t7" python3 -c "$STEP9_PY" 9-7 "${STEP9_TMP}/test.out" "$rc" tests
  fi

  rm -rf -- "$STEP9_TMP"; STEP9_TMP=""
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
deferred=()
for arg in "$@"; do
  if [ "$arg" = "all" ]; then
    for s in "${IMPLEMENTED_STEPS[@]}"; do
      if printf '%s\n' "${DEFERRED_STEPS[@]}" | grep -qx "$s"; then
        deferred+=("$s")
      else
        add_step "$s"
      fi
    done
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
# all から外してあるステップ（名指しされていれば、上で実行済み）
for s in "${deferred[@]}"; do
  printf '%s\n' "${steps[@]}" | grep -qx "$s" && continue
  echo
  case "$s" in
    step8)
      echo "== ステップ8：持ち込み（完了条件6） =="
      for id in "${DEFERRED_STEP8_IDS[@]}"; do
        printf -- '－ %s ステップ14で確かめる\n' "$id"
        na_count=$((na_count + 1))
      done ;;
  esac
done

echo
echo "結果：○ ${ok_count}　× ${ng_count}　－ ${na_count}"
[ "$ng_count" -eq 0 ]

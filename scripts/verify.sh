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
# ホスト側で使う道具：bash、awk、grep、sed、find、python3（標準ライブラリ）、podman と、
# cp・rm・mktemp などの基本コマンド（git は 0-1・0-2 だけ）。どれも前提ソフトか、Ubuntu に最初から入っているもの。
# Weaviate と rag-api への問い合わせは、open-webui コンテナの中の python3 から行う（ホストにポートを公開していないため）。

set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

IMPLEMENTED_STEPS=(step1 step2 step3)    # all で実行するステップ。ステップを実装したら足す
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
# 対処は ver1.0）。文面は 2026-12-31 に人の決定で替えた（docs/progress.md の表の13）。判定は替えていない。
STEP3_QUESTION_EN="米国防総省（DOD）が FY2025 に極超音速兵器のために要求した予算額はいくらですか。FY2023 の額と比べて説明してください。"
STEP3_ATTEMPTS=3                   # LLM の出力に左右される検査（3-2〜3-4）を試す回数の上限（13.2）

ok_count=0
ng_count=0
na_count=0

# 検証が作る一時的なもの。終わったら（途中で止められても）片付ける。
VERIFY_TMP=""
STEP3_TMP=""      # ステップ3の応答の置き場（回答の本文が入る。表示はしない）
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
#   chat <URL> <モデル> <0|1> <質問>   OpenAI 互換の形で質問を1つ POST する（1 なら stream: true）。
#                                     stream のときは、届いた行を、届いた時刻（送ってからの秒）つきで events に入れる
#   env <名前>...                     コンテナの環境変数の値（無ければ null）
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
    stream = False
    if cmd == "get":
        req = urllib.request.Request(args[0], method="GET")
    elif cmd == "chat":
        stream = args[2] == "1"
        payload = {"model": args[1], "messages": [{"role": "user", "content": args[3]}], "stream": stream}
        req = urllib.request.Request(args[0], data=json.dumps(payload).encode("utf-8"), method="POST",
                                     headers={"Content-Type": "application/json"})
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

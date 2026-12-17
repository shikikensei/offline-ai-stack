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
# Weaviate への問い合わせは、open-webui コンテナの中の python3 から行う（ホストにポートを公開していないため）。

set -u
source "$(dirname "${BASH_SOURCE[0]}")/lib/env.sh"

IMPLEMENTED_STEPS=(step1 step2)    # all で実行するステップ。ステップを実装したら足す
WEBUI_HOST_ADDR="127.0.0.1:3000"   # compose.yaml の open-webui の公開先
COMPOSE_PROJECT="$(awk '$1 == "name:" { print $2; exit }' compose.yaml)"
WEAVIATE_INTERNAL_URL="http://weaviate:8080"   # 内部ネットワーク上の Weaviate
COLLECTION="Chunk"                 # 本物のコレクション（ragstack/targets.py と同じ名前）。検証は読むだけ
VERIFY_COLLECTION="VerifyChunk"    # 検証用のコレクション。検証が作り、終わったら消す
BM25_TEST_WORD="滑空"              # 2-9 で使う語。題材（b-hgv-001）の題名に含まれる一般的な語

ok_count=0
ng_count=0
na_count=0

# 検証が作る一時的なもの。終わったら（途中で止められても）片付ける。
VERIFY_TMP=""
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

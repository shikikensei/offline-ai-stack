#!/usr/bin/env python3
# 部品・ライセンス一覧（components.md）を作る本体。scripts/make-components.sh から呼ぶ。
# ホストの python3（標準ライブラリだけ）で動く。外部へは通信しない。
#
#   components.py --known <対応表> --out <出力先> [--facts <事実の JSON>] [--dump-facts <書き出し先>]
#
# --facts を付けると、集める段（podman を呼ぶ）を飛ばして、その JSON から一覧を作る（検証用）。
# 終了コード：0＝「要確認」も「不適合」も無い／1＝どちらかがある（一覧は書く）／2＝集められなかった・使い方の誤り
#
# ライセンスの決め方（取れなければ「要確認」。空欄は作らない）：
#   イメージ      対応表（名称とタグの両方が合うもの）
#   パッケージ    ① License-Expression → ② License の文字列（1行で、式として読めるか、読み替えの表にあるもの）
#                 → ③ 分類子（読み替えの表にあるもの）→ ④ 対応表の個別の行（名称と版が合うもの）
#   モデル        license の層の書き出し（Apache-2.0、MIT）。空・見分けられないときは、対応表（名称と ID が合うもの）
#   ツール        導入済みのメタデータの License-Expression。無ければ対応表（名称と版が合うもの）
#   リンク先・同梱ライブラリ  対応表
import argparse
import json
import os
import re
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PROBE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "components-probe.py")

OK, CHECK, BAD = "可", "要確認", "不適合"


class CollectError(Exception):
    pass


# ---------------------------------------------------------------- ライセンスの式

TOKEN = re.compile(r"\s*(\(|\)|[A-Za-z0-9][A-Za-z0-9.+-]*)")


def parse_expression(text):
    """SPDX の式を読む。戻り値は ("id", 名前) ／ ("and", [..]) ／ ("or", [..])。読めなければ ValueError"""
    tokens, pos = [], 0
    text = text.strip()
    if not text:
        raise ValueError("空")
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            raise ValueError("読めない文字: %r" % text[pos:pos + 10])
        tokens.append(m.group(1))
        pos = m.end()
    idx = [0]

    def peek():
        return tokens[idx[0]] if idx[0] < len(tokens) else None

    def take():
        t = peek()
        idx[0] += 1
        return t

    def is_word(t):
        return t is not None and t not in ("(", ")") and t.upper() not in ("AND", "OR", "WITH")

    def atom():
        t = take()
        if t == "(":
            node = either()
            if take() != ")":
                raise ValueError("括弧が閉じていない")
            return node
        if not is_word(t):
            raise ValueError("ライセンスの名前が要る位置に %r" % t)
        if peek() is not None and peek().upper() == "WITH":
            take()
            exc = take()
            if not is_word(exc):
                raise ValueError("WITH のあとに例外の名前が無い")
            return ("id", "%s WITH %s" % (t, exc))
        return ("id", t)

    def both():
        items = [atom()]
        while peek() is not None and peek().upper() == "AND":
            take()
            items.append(atom())
        return items[0] if len(items) == 1 else ("and", items)

    def either():
        items = [both()]
        while peek() is not None and peek().upper() == "OR":
            take()
            items.append(both())
        return items[0] if len(items) == 1 else ("or", items)

    node = either()
    if idx[0] != len(tokens):
        raise ValueError("式の終わりに余分な語: %r" % peek())
    return node


def expression_ids(node):
    if node[0] == "id":
        return [node[1]]
    out = []
    for child in node[1]:
        out.extend(expression_ids(child))
    return out


# 部品の種類ごとの、区分の扱い（指示書2章-6）。値は (判定, 添える言葉)
RULES = {
    # 自作コードが import するパッケージ
    "python": {
        "permissive": (OK, ""),
        "unmodified": (OK, "無改変で使用"),
        "runtime": (BAD, "import するライブラリには使えない区分"),
        "copyleft": (BAD, "GPL・AGPL は不可"),
        "noncommercial": (BAD, "非商用限定は不可"),
        "custom": (CHECK, "独自ライセンス"),
    },
    # パッケージの共有ライブラリのリンク先、wheel に同梱の実行時ライブラリ
    "runtime": {
        "permissive": (OK, ""),
        "unmodified": (OK, "無改変で使用"),
        "runtime": (OK, "無改変で使用（実行時ライブラリ）"),
        "copyleft": (BAD, "例外条項の無い GPL・AGPL へのリンクは不可"),
        "noncommercial": (BAD, "非商用限定は不可"),
        "custom": (CHECK, "独自ライセンス"),
    },
    # 単体のツール・コンテナとして使うだけのもの
    "standalone": {
        "permissive": (OK, ""),
        "unmodified": (OK, ""),
        "runtime": (OK, ""),
        "copyleft": (OK, "単体のツール・コンテナとして使うだけ"),
        "noncommercial": (BAD, "非商用限定は不可"),
        "custom": (OK, "独自ライセンス。条件は右の欄"),
    },
    # モデル（重み）
    "model": {
        "permissive": (OK, ""),
        "unmodified": (CHECK, "モデルでの扱いを決めていない区分"),
        "runtime": (CHECK, "モデルでの扱いを決めていない区分"),
        "copyleft": (CHECK, "モデルでの扱いを決めていない区分"),
        "noncommercial": (BAD, "非商用限定は不可"),
        "custom": (OK, "独自ライセンス。条件は右の欄"),
    },
}


def judge(text, kind, known, conditions=""):
    """ライセンスの式を、部品の種類に当てて判定する。戻り値は (判定, 理由や添える言葉)"""
    try:
        node = parse_expression(text)
    except ValueError as e:
        return CHECK, "ライセンスの式が読めない（%s）" % e
    table, rules = known["licenses"], RULES[kind]

    def walk(n):
        if n[0] == "id":
            cls = table.get(n[1])
            if cls is None:
                return CHECK, ["区分の表に無い名前: %s" % n[1]]
            if cls not in rules:
                return CHECK, ["区分の表の値が読めない: %s" % cls]
            verdict, word = rules[cls]
            if cls == "custom" and verdict == OK and not conditions.strip():
                return CHECK, ["独自ライセンスなのに、条件が書かれていない: %s" % n[1]]
            if verdict == OK:
                return OK, [word] if word else []
            return verdict, ["%s: %s" % (word, n[1])]
        results = [walk(c) for c in n[1]]
        verdicts = [r[0] for r in results]
        if n[0] == "or":
            # どれか1つを選べる。可のものがあれば、それを選ぶ
            for v, words in results:
                if v == OK:
                    return OK, words
            for v, words in results:
                if v == CHECK:
                    return CHECK, words
            return BAD, [w for _, words in results for w in words]
        # and：全部に従う
        if BAD in verdicts:
            return BAD, [w for v, words in results if v == BAD for w in words]
        if CHECK in verdicts:
            return CHECK, [w for v, words in results if v == CHECK for w in words]
        words = []
        for _, ws in results:
            for w in ws:
                if w not in words:
                    words.append(w)
        return OK, words

    verdict, words = walk(node)
    return verdict, "、".join(words)


# ---------------------------------------------------------------- 集める段

def run(cmd, stdin=None, check=True):
    try:
        r = subprocess.run(cmd, input=stdin, capture_output=True, text=True)
    except OSError as e:
        raise CollectError("%s を実行できない: %s" % (cmd[0], e))
    if check and r.returncode != 0:
        raise CollectError("%s が失敗した（終了コード %d）: %s" % (" ".join(cmd[:4]), r.returncode, r.stderr.strip()[:300]))
    return r


def unquote(s):
    return s.strip().strip("\"'")


def compose_services(path):
    """compose.yaml の services を読む。[{service, image, build, dockerfile}]（書かれている順）"""
    services, cur, on, in_build = [], None, False, False
    with open(path, encoding="utf-8") as f:
        for line in f:
            if re.match(r"^services:\s*(#.*)?$", line):
                on = True
                continue
            if re.match(r"^[^ #\n]", line):
                on = False
            if not on:
                continue
            m = re.match(r"^  ([A-Za-z0-9_.-]+):\s*(#.*)?$", line)
            if m:
                cur = {"service": m.group(1), "image": "", "build": False, "context": "", "dockerfile": ""}
                services.append(cur)
                in_build = False
                continue
            if cur is None:
                continue
            m = re.match(r"^    ([A-Za-z0-9_.-]+):\s*(.*)$", line)
            if m:
                in_build = m.group(1) == "build"
                if in_build:
                    cur["build"] = True
                if m.group(1) == "image":
                    cur["image"] = unquote(m.group(2).split(" #")[0])
                continue
            m = re.match(r"^      (context|dockerfile):\s*(.*)$", line)
            if m and in_build:
                cur[m.group(1)] = unquote(m.group(2).split(" #")[0])
    return services


def split_ref(ref):
    """イメージの参照を (名称, タグ, ダイジェスト) に分ける"""
    digest = ""
    if "@" in ref:
        ref, digest = ref.split("@", 1)
    name, tag = ref, ""
    last = ref.rsplit("/", 1)[-1]
    if ":" in last:
        name, tag = ref.rsplit(":", 1)
    return name, tag, digest


def base_image(containerfile):
    """ビルド定義の最後の FROM（レジストリから取得するもの）"""
    ref, stages = "", set()
    with open(containerfile, encoding="utf-8") as f:
        for line in f:
            parts = line.split()
            if not parts or parts[0].upper() != "FROM":
                continue
            i = 1
            while i < len(parts) and parts[i].startswith("--"):
                i += 1
            if i >= len(parts):
                continue
            if parts[i].lower() not in stages and parts[i] != "scratch":
                ref = parts[i]
            if len(parts) > i + 2 and parts[i + 1].upper() == "AS":
                stages.add(parts[i + 2].lower())
    return ref


def lock_entries(path):
    out = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^([A-Za-z0-9_.-]+)==([^\s\\;]+)", line)
            if m:
                out.append({"name": m.group(1), "version": m.group(2)})
    return out


def image_id(ref):
    r = run(["podman", "image", "inspect", ref, "--format", "{{.Id}}"], check=False)
    return r.stdout.strip() if r.returncode == 0 else ""


def collect():
    facts = {"images": [], "models": [], "tools": []}
    with open(PROBE, encoding="utf-8") as f:
        probe_source = f.read()

    services = compose_services(os.path.join(REPO, "compose.yaml"))
    if not services:
        raise CollectError("compose.yaml からサービスを1件も読めなかった")
    for s in services:
        name, tag, digest = split_ref(s["image"])
        entry = {"service": s["service"], "name": name, "tag": tag, "built": s["build"],
                 "image_id": image_id(s["image"]) if s["image"] else ""}
        if not s["build"]:
            entry["digest"] = digest
        else:
            if not entry["image_id"]:
                raise CollectError("自作イメージ %s が無い（podman compose build で作る。持ち込み先ではバンドルから読み込む）" % s["image"])
            context = s["context"] or "."
            dockerfile = os.path.normpath(os.path.join(REPO, context, s["dockerfile"] or "Containerfile"))
            bname, btag, bdigest = split_ref(base_image(dockerfile))
            entry["base"] = {"name": bname, "tag": btag, "digest": bdigest}
            lock = os.path.join(os.path.dirname(dockerfile), "requirements.lock")
            entry["lock_file"] = os.path.relpath(lock, REPO)
            entry["lock"] = lock_entries(lock) if os.path.exists(lock) else []
            r = run(["podman", "run", "--rm", "-i", "--network", "none", "--entrypoint", "python3", s["image"], "-"],
                    stdin=probe_source)
            try:
                entry["probe"] = json.loads(r.stdout)
            except ValueError:
                raise CollectError("イメージ %s の中の調べの出力が読めない" % s["image"])
        facts["images"].append(entry)

    # モデル：ollama list（名称、ID、サイズ）と、ollama show --license（license の層）
    r = run(["podman", "exec", "ollama", "ollama", "list"])
    for line in r.stdout.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 4:
            continue
        lic = run(["podman", "exec", "ollama", "ollama", "show", "--license", parts[0]], check=False)
        lines = [l.strip() for l in lic.stdout.splitlines() if l.strip()] if lic.returncode == 0 else []
        facts["models"].append({"name": parts[0], "id": parts[1], "size": "%s %s" % (parts[2], parts[3]),
                                "license_head": lines[:8], "license_tail": lines[-2:], "license_lines": len(lines)})

    # 単体ツール：podman-compose（本体と依存。導入先の Python のメタデータから）と、podman
    provider = os.environ.get("PODMAN_COMPOSE_PROVIDER", "")
    if not provider or not os.path.exists(provider):
        raise CollectError("podman-compose が見つからない（PODMAN_COMPOSE_PROVIDER=%s）" % provider)
    with open(provider, encoding="utf-8", errors="replace") as f:
        shebang = f.readline().strip()
    if not shebang.startswith("#!"):
        raise CollectError("podman-compose の1行目から Python の場所を読めない")
    snippet = (
        "import importlib.metadata as m, json\n"
        "print(json.dumps([{'name': d.metadata['Name'], 'version': d.version,"
        " 'expression': (d.metadata.get('License-Expression') or '').strip(),"
        " 'license': (d.metadata.get('License') or '').strip(),"
        " 'classifiers': sorted(c for c in (d.metadata.get_all('Classifier') or []) if c.startswith('License ::'))}"
        " for d in m.distributions()]))\n")
    r = run([shebang[2:].strip().split()[0], "-c", snippet])
    for d in sorted(json.loads(r.stdout), key=lambda x: x["name"].lower()):
        if d["name"].lower() == "pip":
            continue
        d["role"] = "podman-compose 本体" if d["name"].lower() == "podman-compose" else "podman-compose の依存"
        facts["tools"].append(d)
    r = run(["podman", "--version"])
    m = re.search(r"(\d+\.\d+\.\d+\S*)", r.stdout)
    facts["tools"].append({"name": "podman", "version": m.group(1) if m else "", "expression": "", "license": "",
                           "classifiers": [], "role": "前提ソフト"})
    return facts


# ---------------------------------------------------------------- 一覧を組み立てる段

def norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def cell(text):
    text = str(text).replace("\n", " ").replace("|", "｜").strip()
    return text if text else "（空）"


class Report:
    def __init__(self):
        self.lines = []
        self.check = []   # 要確認の部品（先頭に出す）
        self.bad = []     # 不適合の部品
        self.counts = {}

    def verdict(self, where, name, verdict, reason):
        """判定の欄の文字列を作り、要確認・不適合を数える"""
        if verdict == OK:
            return OK + ("（%s）" % reason if reason else "")
        entry = "%s：%s（%s）" % (where, name, reason or "理由なし")
        (self.check if verdict == CHECK else self.bad).append(entry)
        return "%s（%s）" % (verdict, reason or "理由なし")

    def table(self, header, rows):
        self.lines.append("| " + " | ".join(header) + " |")
        self.lines.append("|" + "---|" * len(header))
        for row in rows:
            self.lines.append("| " + " | ".join(cell(c) for c in row) + " |")
        self.lines.append("")


def find(entries, **keys):
    for e in entries:
        if all(str(e.get(k, "")) == str(v) for k, v in keys.items()):
            return e
    return None


def find_name(entries, key, name):
    return [e for e in entries if norm(str(e.get(key, ""))) == norm(name)]


def image_license(rep, where, name, tag, known):
    """イメージのライセンスを対応表から引く。戻り値は (ライセンス, 条件, 判定の欄)"""
    same = [e for e in known.get("images", []) if e.get("name") == name]
    if not same:
        return CHECK, "", rep.verdict(where, name, CHECK, "対応表に無いイメージ")
    e = find(same, tag=tag)
    if e is None:
        tags = "、".join(x.get("tag", "") for x in same)
        return CHECK, "", rep.verdict(where, "%s:%s" % (name, tag), CHECK, "対応表のタグ（%s）と違う。このタグのライセンスを確かめていない" % tags)
    lic = (e.get("license") or "").strip()
    if not lic:
        return CHECK, "", rep.verdict(where, name, CHECK, "対応表のライセンスの欄が空")
    v, reason = judge(lic, "standalone", known, e.get("conditions", ""))
    shown = lic + ("（%s）" % e["license_note"] if e.get("license_note") else "")
    return shown, e.get("conditions", ""), rep.verdict(where, "%s:%s" % (name, tag), v, reason)


def package_license(pkg, known):
    """パッケージのメタデータからライセンスの式を決める。戻り値は (式, 出どころ, 取れなかった理由)"""
    table = known.get("licenses", {})
    aliases = known.get("aliases", {})
    tried = []
    expr = (pkg.get("expression") or "").strip()
    if expr:
        return expr, "License-Expression", ""   # 式が読めない・名前が表に無い場合は、判定の段で「要確認」になる
    text = (pkg.get("license") or "").strip()
    if text:
        if "\n" in text:
            tried.append("License の欄が複数行（本文）")
        else:
            alias = aliases.get("license", {}).get(text)
            if alias:
                return alias, "License の欄「%s」" % text, ""
            try:
                ids = expression_ids(parse_expression(text))
                if all(i in table for i in ids):
                    return text, "License の欄", ""
            except ValueError:
                pass
            tried.append("License の欄「%s」が読み替えの表に無い" % text[:60])
    classifiers = pkg.get("classifiers") or []
    if classifiers:
        mapped = [aliases.get("classifier", {}).get(c) for c in classifiers]
        if len(classifiers) == 1 and mapped[0]:
            return mapped[0], "分類子", ""
        tried.append("分類子（%s）が読み替えの表に無い" % "、".join(c.split(" :: ")[-1] for c in classifiers))
    if not tried:
        tried.append("ライセンスのメタデータが無い")
    same = find_name(known.get("python", []), "name", pkg["name"])
    if same:
        e = find(same, version=pkg["version"])
        if e is None:
            tried.append("対応表の版（%s）と違う" % "、".join(x.get("version", "") for x in same))
        elif not (e.get("license") or "").strip():
            tried.append("対応表のライセンスの欄が空")
        else:
            return e["license"].strip(), "対応表（%s）" % e.get("source", "出どころの記載なし"), ""
    else:
        tried.append("対応表にも無い")
    return "", "", "。".join(tried)


def model_license(m):
    """license の層が、Apache-2.0 か MIT の本文だけでできているかを見分ける。見分けられなければ空文字。
    書き出し・末尾・行数（空行を除く）の3つが合うものだけを認める（別の文書が続いている層を、取り違えないため）。"""
    head, tail, lines = m.get("license_head") or [], m.get("license_tail") or [], m.get("license_lines") or 0
    text = " ".join(head)
    last = tail[-1] if tail else ""
    if (head and head[0] == "Apache License" and re.search(r"Version 2\.0, January 2004", text)
            and last in ("END OF TERMS AND CONDITIONS", "limitations under the License.") and 100 <= lines <= 180):
        return "Apache-2.0"
    if (head and head[0] == "MIT License" and "Permission is hereby granted, free of charge" in text
            and last == "SOFTWARE." and 10 <= lines <= 20):
        return "MIT"
    return ""


def render(facts, known):
    rep = Report()
    L = rep.lines

    # ---- コンテナイメージ
    image_rows, built = [], []
    for im in facts.get("images", []):
        where = "イメージ"
        if im.get("built"):
            built.append(im)
            base = im.get("base") or {}
            lic, cond, verdict = image_license(rep, "土台のイメージ", base.get("name", ""), base.get("tag", ""), known)
            if not im.get("image_id"):
                verdict = rep.verdict(where, im["name"], CHECK, "イメージ ID が取れない")
            image_rows.append([
                im["service"], im["name"], im.get("tag", ""), "%s（自作イメージのため、イメージ ID）" % im.get("image_id", "") if im.get("image_id") else "",
                "自作（このリポジトリのコード。ライセンスは付けていない）。土台は %s:%s@%s（%s）" % (
                    base.get("name", ""), base.get("tag", ""), base.get("digest", ""), lic),
                verdict, cond or "中のパッケージは下の表"])
        else:
            lic, cond, verdict = image_license(rep, where, im["name"], im.get("tag", ""), known)
            if not im.get("digest"):
                verdict = rep.verdict(where, im["name"], CHECK, "ダイジェストが固定されていない")
            elif not im.get("image_id"):
                verdict = rep.verdict(where, im["name"], CHECK, "このイメージが手元に無い")
            image_rows.append([im["service"], im["name"], im.get("tag", ""), im.get("digest", ""), lic, verdict, cond or "－"])
    rep.counts["コンテナイメージ"] = len(image_rows)

    # ---- Python パッケージ（自作イメージごと）
    package_sections = []
    for im in built:
        probe = im.get("probe") or {}
        where = "Python パッケージ（%s）" % im["service"]
        rows, seen = [], set()
        lock = {norm(e["name"]): e["version"] for e in im.get("lock", [])}
        for pkg in probe.get("packages", []):
            key = norm(pkg["name"])
            seen.add(key)
            expr, source, why = package_license(pkg, known)
            if expr:
                v, reason = judge(expr, "python", known)
            else:
                v, reason = CHECK, why
            if key in lock:
                origin = "ロック"
                if lock[key] != pkg["version"]:
                    v, reason = CHECK, "ロックの版（%s）と違う" % lock[key]
            else:
                origin = "ロックに無い（土台のイメージのもの）"
            note = (known.get("package_notes") or {}).get(norm(pkg["name"]))
            if note:
                origin += "。" + note
            rows.append([pkg["name"], pkg["version"], expr or CHECK, rep.verdict(where, "%s %s" % (pkg["name"], pkg["version"]), v, reason),
                         source or "取れなかった", origin])
        for key, version in sorted(lock.items()):
            if key not in seen:
                rows.append([key, version, CHECK, rep.verdict(where, "%s %s" % (key, version), CHECK, "ロックにあるが、イメージの中に無い"), "取れなかった", "ロック"])
        rows.sort(key=lambda r: norm(r[0]))

        deb = known.get("debian", {}).get("packages", {})
        linked_rows = []
        for l in probe.get("linked", []):
            e = deb.get(l["package"])
            wh = "リンク先（%s）" % im["service"]
            if e is None or not e.get("expression"):
                lic, verdict = (e or {}).get("license", CHECK), rep.verdict(wh, l["package"], CHECK, "対応表に、判定できる形のライセンスが無い")
            else:
                v, reason = judge(e["expression"], "runtime", known)
                lic, verdict = e["license"], rep.verdict(wh, l["package"], v, reason)
            linked_rows.append([l["package"], l.get("version", ""), "、".join(l.get("files", [])), lic, verdict, "、".join(l.get("users", []))])
        for m in probe.get("missing", []):
            linked_rows.append([m, CHECK, "解決できない", CHECK, rep.verdict("リンク先（%s）" % im["service"], m, CHECK, "解決できないリンク先"), "解決できない"])

        bundled_rows, groups = [], {}
        for b in probe.get("bundled", []):
            e = None
            for cand in known.get("bundled", {}).get("libraries", []):
                if cand.get("owner") == b["owner"] and b["file"].startswith(cand.get("prefix", "\0")):
                    if e is None or len(cand["prefix"]) > len(e["prefix"]):
                        e = cand
            gkey = (b["owner"], e["prefix"] if e else b["file"])
            groups.setdefault(gkey, {"entry": e, "files": []})["files"].append(b["file"])
        for (owner, _), g in sorted(groups.items()):
            e, wh = g["entry"], "同梱ライブラリ（%s）" % im["service"]
            files = "、".join(sorted(g["files"]))
            if e is None:
                bundled_rows.append([owner, CHECK, files, CHECK, rep.verdict(wh, "%s/%s" % (owner, g["files"][0]), CHECK, "対応表に無い同梱ライブラリ"), "取れなかった"])
            else:
                v, reason = judge(e.get("license", ""), "runtime", known)
                bundled_rows.append([owner, e.get("name", ""), files, e.get("license", ""), rep.verdict(wh, "%s/%s" % (owner, e.get("name", "")), v, reason), e.get("source", "")])

        stdlib_rows = []
        for s in probe.get("stdlib", []):
            if s["package"].startswith("?/usr/local/"):
                continue   # Python 本体のライブラリ（土台のイメージの行に含まれる）
            e = deb.get(s["package"])
            wh = "標準モジュールのリンク先（%s）" % im["service"]
            if e is None or not (e.get("license") or "").strip():
                lic, verdict = CHECK, rep.verdict(wh, s["package"], CHECK, "対応表に無い")
            else:
                lic = e["license"]
                # この表は、ライセンスを判定していない（copyright の表記を写すだけ。docs/archive/progress-ver0.md の表の37）
                verdict = "判定していない（" + ("自作コードから import しない標準モジュールのリンク先" if e.get("no_import") else "土台のイメージの中身") + "）"
            mods = s.get("modules", [])
            shown = "、".join(mods) if len(mods) <= 6 else "%s ほか（%d 個）" % ("、".join(mods[:3]), len(mods))
            stdlib_rows.append([s["package"], s.get("version", ""), lic, verdict, shown])
        package_sections.append((im, probe, rows, linked_rows, bundled_rows, stdlib_rows))
        rep.counts["Python パッケージ（%s）" % im["service"]] = len(rows)
        rep.counts["リンク先（%s）" % im["service"]] = len(linked_rows)
        rep.counts["同梱ライブラリ（%s）" % im["service"]] = len(bundled_rows)

    # ---- モデル
    model_rows = []
    for m in sorted(facts.get("models", []), key=lambda x: x["name"]):
        where, cond = "モデル", ""
        lic = model_license(m)
        source = "license の層"
        if not lic:
            state = "license の層が空" if not m.get("license_head") else "license の層の書き出しを見分けられない"
            same = [e for e in known.get("models", []) if e.get("name") == m["name"]]
            e = find(same, id=m.get("id", ""))
            if e is None or not (e.get("license") or "").strip():
                why = state + ("。対応表の ID（%s）と違う" % "、".join(x.get("id", "") for x in same) if same else "。対応表にも無い")
                model_rows.append([m["name"], m.get("id", ""), CHECK, m.get("size", ""), rep.verdict(where, m["name"], CHECK, why), "取れなかった"])
                continue
            lic, cond, source = e["license"].strip(), e.get("conditions", ""), "対応表（%s）" % e.get("source", "出どころの記載なし")
        v, reason = judge(lic, "model", known, cond)
        if not m.get("id") or not m.get("size"):
            v, reason = CHECK, "ID かサイズが取れない"
        model_rows.append([m["name"], m.get("id", ""), lic, m.get("size", ""), rep.verdict(where, m["name"], v, reason), source + ("。" + cond if cond else "")])
    rep.counts["モデル"] = len(model_rows)

    # ---- 単体ツール
    tool_rows = []
    for t in facts.get("tools", []):
        where, cond = "ツール", ""
        expr, source, why = package_license(dict(t, name="\0"), known)   # 対応表は、下でツールの欄から引く
        if not expr:
            same = find_name(known.get("tools", []), "name", t["name"])
            e = find(same, version=t.get("version", ""))
            if e is None or not (e.get("license") or "").strip():
                why = "ライセンスのメタデータが無く、" + ("対応表の版（%s）と違う" % "、".join(x.get("version", "") for x in same) if same else "対応表にも無い")
                tool_rows.append([t["name"], t.get("version", ""), CHECK, rep.verdict(where, t["name"], CHECK, why), t.get("role", ""), "取れなかった"])
                continue
            expr, cond, source = e["license"].strip(), e.get("conditions", ""), "対応表（%s）" % e.get("source", "出どころの記載なし")
        v, reason = judge(expr, "standalone", known, cond)
        if not t.get("version"):
            v, reason = CHECK, "版が取れない"
        tool_rows.append([t["name"], t.get("version", ""), expr, rep.verdict(where, t["name"], v, reason), t.get("role", ""), source])
    rep.counts["単体ツール"] = len(tool_rows)

    # ---- 書き出し（先頭に件数）
    out = ["# 部品・ライセンス一覧", "",
           "`scripts/make-components.sh` が作る。手で直さない（直すのは、人が確かめた対応表 `components-known.json`）。",
           "",
           "- 要確認：%d 件" % len(rep.check),
           "- 不適合：%d 件" % len(rep.bad),
           "- 載せた部品：" + "、".join("%s %d" % (k, v) for k, v in rep.counts.items()),
           "",
           "「要確認」は、ライセンスを決められなかった部品（対応表に無い、版が違う、メタデータが読めない）。"
           "「不適合」は、使ってよいライセンスの決まり（`docs/ver0-spec.md` の2章-6）に合わない部品。どちらも 0 件でなければ、持ち込む前に直す。",
           ""]
    if rep.check:
        out += ["## 要確認の部品", ""] + ["- " + cell(x) for x in rep.check] + [""]
    if rep.bad:
        out += ["## 不適合の部品", ""] + ["- " + cell(x) for x in rep.bad] + [""]

    L += ["## コンテナイメージ", "",
          "`compose.yaml` の全サービス。ライセンスは、イメージのラベルではなく、人が確かめた対応表による。", ""]
    rep.table(["サービス", "名称", "タグ", "ダイジェスト", "ライセンス", "判定", "条件・備考"], image_rows)

    for im, probe, rows, linked_rows, bundled_rows, stdlib_rows in package_sections:
        L += ["## Python パッケージ：%s" % im["service"], "",
              "イメージ `%s:%s` に導入されているもの（%s、Python %s）。ロックは `%s`（%d 件）。" % (
                  im["name"], im.get("tag", ""), probe.get("os", "OS 不明"), probe.get("python", "不明"),
                  im.get("lock_file", "不明"), len(im.get("lock", []))), ""]
        rep.table(["名称", "版", "ライセンス", "判定", "ライセンスの出どころ", "由来"], rows)
        L += ["### リンク先の実行時ライブラリ：%s" % im["service"], "",
              "パッケージの共有ライブラリが動的にリンクしている、土台のイメージのライブラリ（`ldd`）。", ""]
        if linked_rows:
            rep.table(["Debian パッケージ", "版", "ライブラリ", "ライセンス", "判定", "リンクしているパッケージ"], linked_rows)
        else:
            L += ["無い。", ""]
        L += ["### 同梱ライブラリ：%s" % im["service"], "",
              "wheel に同梱された共有ライブラリ（Python の拡張モジュールを除く）。", ""]
        if bundled_rows:
            rep.table(["置き場", "名称", "ファイル", "ライセンス", "判定", "ライセンスの出どころ"], bundled_rows)
        else:
            L += ["無い。", ""]
        L += ["### Python 本体と標準モジュールのリンク先：%s" % im["service"], "",
              "土台のイメージの中身。**この表は、ライセンスを判定していない**（決まりに合うかを見ていない）。"
              "ライセンスの欄は、Debian のパッケージの copyright の表記を写しただけで、個別には読んでいないものもある。"
              "要確認・不適合の件数にも数えていない（`docs/既知の制限.md` の6章）。"
              "「自作コードから import しない」と書いたものは、標準モジュール `readline`・`dbm`・`nis` のリンク先"
              "（import しないことは、検査では確かめていない）。", ""]
        if stdlib_rows:
            rep.table(["Debian パッケージ", "版", "ライセンス（copyright の表記）", "判定", "リンクしているモジュール"], stdlib_rows)
        else:
            L += ["調べられなかった。", ""]

    L += ["## モデル", "", "Ollama に取得済みのもの（`ollama list`）。版は ID。", ""]
    if model_rows:
        rep.table(["名称", "版（ID）", "ライセンス", "ファイルサイズ", "判定", "ライセンスの出どころ・条件"], model_rows)
    else:
        L += ["無い。", ""]
    L += ["## 単体ツール", "", "コンテナの外で使うもの。", ""]
    rep.table(["名称", "版", "ライセンス", "判定", "役目", "ライセンスの出どころ"], tool_rows)

    # 件数は、表を作り終えてから確定する（上の先頭の行を作り直す）
    out[4] = "- 要確認：%d 件" % len(rep.check)
    out[5] = "- 不適合：%d 件" % len(rep.bad)
    return "\n".join(out + L).rstrip("\n") + "\n", rep


def main():
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--known", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--facts")
    ap.add_argument("--dump-facts")
    args = ap.parse_args()
    try:
        with open(args.known, encoding="utf-8") as f:
            known = json.load(f)
        if args.facts:
            with open(args.facts, encoding="utf-8") as f:
                facts = json.load(f)
        else:
            facts = collect()
        if args.dump_facts:
            with open(args.dump_facts, "w", encoding="utf-8") as f:
                json.dump(facts, f, ensure_ascii=False, indent=1, sort_keys=True)
        text, rep = render(facts, known)
    except CollectError as e:
        print("components.md を作れなかった: %s" % e, file=sys.stderr)
        return 2
    except (OSError, ValueError) as e:
        print("components.md を作れなかった: %s" % e, file=sys.stderr)
        return 2
    with open(args.out, "w", encoding="utf-8") as f:
        f.write(text)
    for x in rep.bad:
        print("警告：不適合（指示書2章-6 に合わないライセンス）：%s" % x, file=sys.stderr)
    for x in rep.check:
        print("警告：要確認（ライセンスを決められなかった）：%s" % x, file=sys.stderr)
    print("%s を書いた（要確認 %d 件、不適合 %d 件）" % (args.out, len(rep.check), len(rep.bad)), file=sys.stderr)
    return 1 if (rep.check or rep.bad) else 0


if __name__ == "__main__":
    sys.exit(main())

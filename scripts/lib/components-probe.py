# 自作イメージの中で実行する調べ（scripts/make-components.sh が、ネットワークなしのコンテナに標準入力で渡す）。
# 標準ライブラリだけを使う。結果は JSON で標準出力に書く。何も書き換えない。
#
#   packages  導入済みの Python パッケージ（名称、版、ライセンスのメタデータ3通り）
#   linked    パッケージの共有ライブラリが、土台のイメージのどの Debian パッケージにリンクしているか（ldd）
#   bundled   wheel に同梱された共有ライブラリ（Python の拡張モジュールではない .so）
#   stdlib    Python 本体と標準モジュールがリンクしている Debian パッケージ（ldd）
#   missing   解決できなかったリンク先
import glob
import importlib.metadata
import json
import os
import platform
import re
import subprocess
import sys
import sysconfig

SITE = sysconfig.get_paths()["purelib"]
EXT_SUFFIXES = (".abi3.so",)
EXT_PATTERN = re.compile(r"\.cpython-\d+[a-z]*-[A-Za-z0-9_]+-linux-[a-z]+\.so$")


def run(*cmd):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True)
    except OSError:
        return 1, ""
    return r.returncode, r.stdout


def is_elf(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) == b"\x7fELF"
    except OSError:
        return False


def is_extension(name):
    return name.endswith(EXT_SUFFIXES) or bool(EXT_PATTERN.search(name))


def ldd(path):
    """(解決できたリンク先の実体パスの並び, 解決できなかった名前の並び)"""
    code, out = run("ldd", path)
    found, missing = [], []
    for line in out.splitlines():
        parts = line.split()
        if "=>" not in parts:
            continue
        i = parts.index("=>")
        target = parts[i + 1] if len(parts) > i + 1 else ""
        if target == "not":
            missing.append(parts[0])
        elif target.startswith("/"):
            found.append(os.path.realpath(target))
    return found, missing


_owner_cache = {}


def debian_owner(path):
    """共有ライブラリのパス → (Debian パッケージ名, 版)。分からなければ (None, None)"""
    if path in _owner_cache:
        return _owner_cache[path]
    candidates = [path]
    # /lib と /usr/lib のどちらで登録されているか分からない（usrmerge）
    candidates.append(path[4:] if path.startswith("/usr/") else "/usr" + path)
    result = (None, None)
    for c in candidates:
        code, out = run("dpkg", "-S", c)
        if code == 0 and out.strip():
            name = out.split(":")[0].strip()
            code, ver = run("dpkg-query", "-W", "-f", "${Version}", name)
            result = (name, ver.strip() if code == 0 else "")
            break
    _owner_cache[path] = result
    return result


def packages():
    rows = []
    for d in importlib.metadata.distributions():
        md = d.metadata
        rows.append({
            "name": md["Name"],
            "version": d.version,
            "expression": (md.get("License-Expression") or "").strip(),
            "license": (md.get("License") or "").strip(),
            "classifiers": sorted(c for c in (md.get_all("Classifier") or []) if c.startswith("License ::")),
        })
    return sorted(rows, key=lambda r: r["name"].lower())


def shared_objects():
    out = []
    for path in sorted(glob.glob(SITE + "/**/*.so*", recursive=True)):
        if os.path.islink(path) or not os.path.isfile(path) or not is_elf(path):
            continue
        out.append(path)
    return out


def main():
    linked, bundled, missing = {}, [], set()
    for so in shared_objects():
        rel = os.path.relpath(so, SITE)
        top = rel.split(os.sep)[0]
        if not is_extension(os.path.basename(so)):
            bundled.append({"owner": top, "file": os.path.basename(so)})
        found, miss = ldd(so)
        for m in miss:
            missing.add("%s → %s" % (rel, m))
        for target in found:
            if target.startswith(SITE + os.sep):
                continue
            name, ver = debian_owner(target)
            key = name or ("?" + target)
            e = linked.setdefault(key, {"package": key, "version": ver or "", "files": set(), "users": set()})
            e["files"].add(os.path.basename(target))
            e["users"].add(top)

    stdlib = {}
    dynload = os.path.join(sysconfig.get_paths()["stdlib"], "lib-dynload")
    targets = [(os.path.basename(p).split(".")[0], p) for p in sorted(glob.glob(dynload + "/*.so"))]
    targets.append(("python 本体", os.path.realpath(sys.executable)))
    for module, path in targets:
        found, miss = ldd(path)
        for target in found:
            name, ver = debian_owner(target)
            key = name or ("?" + target)
            e = stdlib.setdefault(key, {"package": key, "version": ver or "", "modules": set()})
            e["modules"].add(module)
        # 標準モジュールの解決できないリンク先（例：_tkinter）は、読み込めないだけなので、数えない

    def os_release():
        try:
            with open("/etc/debian_version", encoding="utf-8") as f:
                return "Debian " + f.read().strip()
        except OSError:
            return ""

    print(json.dumps({
        "python": platform.python_version(),
        "os": os_release(),
        "packages": packages(),
        "linked": [dict(v, files=sorted(v["files"]), users=sorted(v["users"])) for _, v in sorted(linked.items())],
        "bundled": sorted(bundled, key=lambda b: (b["owner"], b["file"])),
        "stdlib": [dict(v, modules=sorted(v["modules"])) for _, v in sorted(stdlib.items())],
        "missing": sorted(missing),
    }, ensure_ascii=False))


main()

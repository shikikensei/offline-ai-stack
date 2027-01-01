#!/usr/bin/env python3
"""podman-compose 本体と依存を、wheel から導入する（開発機と持ち込み先で共通）。

使うのは python3 の標準ライブラリだけ。pip も pipx も使わず、外部へは通信しない。

  python3 scripts/lib/install-podman-compose.py --wheels <wheel の置き場> --lock <ロックファイル>
  python3 scripts/lib/install-podman-compose.py --wheels ... --lock ... --verify-only   照合だけ（何も書かない）

やること：
  1. ロックファイルの全パッケージについて、ハッシュの合う wheel があることを確かめる。
     ロックに無いファイルが置き場にあれば、止まる。
  2. 専用の環境（venv。pip なし）を作り直す。場所は ~/.local/share/offline-ai-stack/podman-compose
  3. wheel を、その環境の site-packages に展開する（wheel は zip。展開が導入に当たる）。
  4. 起動用のスクリプト（環境の bin/podman-compose）を書き、~/.local/bin/podman-compose から張る。
     ~/.local/bin/podman-compose は scripts/lib/env.sh の PODMAN_COMPOSE_PROVIDER と同じ場所。

~/.local/bin/podman-compose に、この導入器が作ったものではないファイルがあるときは、上書きせずに止まる
（pipx で入れたものなら、先に `pipx uninstall podman-compose` を実行する）。

終了コード：0＝成功／1＝照合や導入の失敗／2＝呼び方の誤り
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys
import venv
import zipfile


def fail(msg):
    print("エラー: " + msg, file=sys.stderr)
    sys.exit(1)


def norm(name):
    return re.sub(r"[-_.]+", "_", name).lower()


def parse_lock(path):
    """ロックファイル → [(名前, 版, {sha256})]"""
    entries, cur = [], None
    with open(path, encoding="utf-8") as f:
        for raw in f:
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
    if not entries:
        fail("ロックファイルにパッケージが1つも無い: %s" % path)
    for name, ver, hashes in entries:
        if not hashes:
            fail("ロックファイルの %s %s にハッシュが無い" % (name, ver))
    return entries


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def tag_ok(filename):
    """wheel のファイル名のタグが、この python3 とこの機械（Linux x86_64）で使えるか"""
    parts = filename[:-4].split("-")
    if len(parts) < 5:
        return False
    py, abi, plat = parts[-3], parts[-2], parts[-1]
    cp = "cp%d%d" % sys.version_info[:2]
    if py.split(".") and "py3" in py.split(".") and abi == "none" and plat == "any":
        return True
    if cp in py.split(".") and abi in (cp, "abi3", "none"):
        return any(p.endswith("x86_64") and ("manylinux" in p or p.startswith("linux")) for p in plat.split(".")) \
            and os.uname().machine == "x86_64"
    return False


def match_wheels(wheel_dir, entries):
    """ロックの各行に、ハッシュの合う wheel を1つずつ対応させる"""
    if not os.path.isdir(wheel_dir):
        fail("wheel の置き場が無い: %s" % wheel_dir)
    files = sorted(os.listdir(wheel_dir))
    chosen, used = [], set()
    for name, ver, hashes in entries:
        prefix = "%s-%s-" % (norm(name), ver)
        hit = []
        for fn in files:
            if not fn.endswith(".whl"):
                continue
            p = fn.split("-")
            if len(p) >= 5 and norm(p[0]) + "-" + p[1] + "-" == prefix:
                hit.append(fn)
        good = [fn for fn in hit if sha256_file(os.path.join(wheel_dir, fn)) in hashes]
        if not good:
            if hit:
                fail("%s %s：wheel はあるが、ハッシュがロックと合わない（%s）" % (name, ver, ", ".join(hit)))
            fail("%s %s：wheel が無い（%s）" % (name, ver, wheel_dir))
        usable = [fn for fn in good if tag_ok(fn)]
        if not usable:
            fail("%s %s：この python3（%d.%d）とこの機械で使える wheel が無い（あるのは %s）"
                 % (name, ver, sys.version_info[0], sys.version_info[1], ", ".join(good)))
        if len(usable) > 1:
            fail("%s %s：使える wheel が複数ある（%s）。1つにする" % (name, ver, ", ".join(usable)))
        chosen.append((name, ver, usable[0]))
        used.update(good)
    stray = [fn for fn in files if fn not in used]
    if stray:
        fail("wheel の置き場に、ロックに無いファイルがある: %s" % ", ".join(stray))
    return chosen


def console_script(site, name):
    """dist-info の entry_points.txt から、console_scripts の name の行き先（モジュール, 関数）を読む"""
    for d in sorted(os.listdir(site)):
        ep = os.path.join(site, d, "entry_points.txt")
        if not d.endswith(".dist-info") or not os.path.isfile(ep):
            continue
        section = None
        for raw in open(ep, encoding="utf-8"):
            line = raw.strip()
            m = re.fullmatch(r"\[(.+)\]", line)
            if m:
                section = m.group(1)
                continue
            if section == "console_scripts" and "=" in line:
                key, target = [x.strip() for x in line.split("=", 1)]
                if key == name:
                    mod, _, func = target.partition(":")
                    if re.fullmatch(r"[A-Za-z0-9_.]+", mod) and re.fullmatch(r"[A-Za-z0-9_.]+", func):
                        return mod, func
    fail("wheel の中に、コマンド %s の定義（console_scripts）が無い" % name)


def main():
    home = os.path.expanduser("~")
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--wheels", required=True)
    ap.add_argument("--lock", required=True)
    ap.add_argument("--prefix", default=os.path.join(home, ".local", "share", "offline-ai-stack", "podman-compose"))
    ap.add_argument("--bin", default=os.path.join(home, ".local", "bin", "podman-compose"))
    ap.add_argument("--verify-only", action="store_true")
    args = ap.parse_args()

    if sys.version_info < (3, 9):
        fail("python3 が古い（%d.%d）" % sys.version_info[:2])
    entries = parse_lock(args.lock)
    chosen = match_wheels(args.wheels, entries)
    for name, ver, fn in chosen:
        print("照合: %s %s（%s）" % (name, ver, fn))
    if args.verify_only:
        return

    prefix = os.path.abspath(args.prefix)
    link = os.path.abspath(args.bin)
    launcher = os.path.join(prefix, "bin", "podman-compose")
    marker = os.path.join(prefix, ".offline-ai-stack")

    # 上書きしてよいものだけを上書きする
    if os.path.lexists(link):
        if not (os.path.islink(link) and os.path.abspath(os.path.join(os.path.dirname(link), os.readlink(link))) == launcher):
            fail("%s に、この導入器が作ったものではないファイルがある。上書きしない。\n"
                 "  pipx で入れたものなら、先に `pipx uninstall podman-compose` を実行する" % link)
    if os.path.exists(prefix) and not os.path.isfile(marker):
        fail("%s に、この導入器が作ったものではないディレクトリがある。上書きしない" % prefix)

    # 専用の環境（pip なし）を作り直す
    venv.EnvBuilder(with_pip=False, clear=True, symlinks=True).create(prefix)
    open(marker, "w", encoding="utf-8").write("scripts/lib/install-podman-compose.py が作った環境。手で変えない\n")
    py = os.path.join(prefix, "bin", "python3")
    site = subprocess.run(
        [py, "-c", "import sysconfig; print(sysconfig.get_paths()['purelib'])"],
        capture_output=True, text=True, check=True).stdout.strip()
    if not os.path.abspath(site).startswith(prefix + os.sep):
        fail("環境の site-packages の場所が、環境の外を指している: %s" % site)
    os.makedirs(site, exist_ok=True)

    for name, ver, fn in chosen:
        with zipfile.ZipFile(os.path.join(args.wheels, fn)) as z:
            for member in z.namelist():
                if member.startswith("/") or ".." in member.split("/"):
                    fail("%s：wheel の中に、外を指すパスがある" % fn)
                if re.match(r"^[^/]+\.data/", member):
                    fail("%s：wheel に .data ディレクトリがある（この導入器は扱えない）" % fn)
            z.extractall(site)

    mod, func = console_script(site, "podman-compose")
    with open(launcher, "w", encoding="utf-8") as f:
        f.write("#!%s\n" % py)
        f.write("# scripts/lib/install-podman-compose.py が書いた起動用のスクリプト\n")
        f.write("import sys\nfrom %s import %s\nsys.exit(%s())\n" % (mod, func, func))
    os.chmod(launcher, 0o755)

    os.makedirs(os.path.dirname(link), exist_ok=True)
    if os.path.lexists(link):
        os.remove(link)
    os.symlink(launcher, link)

    r = subprocess.run([link, "--version"], capture_output=True, text=True)
    if r.returncode != 0:
        fail("導入した podman-compose が動かない: %s" % (r.stderr.strip() or r.stdout.strip()))
    print("導入した: %s → %s" % (link, launcher))
    for line in r.stdout.splitlines():
        if "podman-compose" in line:
            print(line.strip())


if __name__ == "__main__":
    main()

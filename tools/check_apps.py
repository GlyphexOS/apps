#!/usr/bin/env python3
"""Check the apps in src/ the way a reviewer would begin.

    python3 tools/check_apps.py                  every app
    python3 tools/check_apps.py src/chess        only this one
    python3 tools/check_apps.py --base origin/main
                                                 also: an app whose files changed since
                                                 then needs a new version

Needs nothing but Python 3. If luac 5.4 and msgfmt are installed, Lua files and
translations are checked too. The same script runs on every pull request.
"""
import argparse
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PERMISSIONS = {"none", "files", "books", "network", "notifications", "background", "alarms", "clipboard", "settings",
               "packages", "power", "system"}
CATEGORIES = {"Reading", "Faith", "Internet", "Tools", "Games", "Writing", "Drawing", "Pictures"}
GENERATED = ("apps/", "icons/", "changelogs/", "index.ini")
MAX_FILE = 8 * 1024 * 1024

problems, notes = [], []


def bad(app, text):
    problems.append(f"{app}: {text}")


def note(app, text):
    notes.append(f"{app}: {text}")


def manifest(path):
    m = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and line[0] not in "#;[" and "=" in line:
            k, v = line.split("=", 1)
            m[k.strip()] = v.strip()
    return m


def newest_entry(path):
    """(version, date, has text) of the first entry of a CHANGELOG.md"""
    version = date = None
    text = False
    for line in path.read_text(encoding="utf-8").splitlines():
        m = re.match(r"##\s+(\d+\.\d+\.\d+)\s+\((\d{4}-\d\d-\d\d)\)\s*$", line)
        if m:
            if version:
                break
            version, date = m.groups()
        elif line.startswith("## ") and not version:
            return line[3:], None, False
        elif version and re.match(r"- \S", line):
            text = True
    return version, date, text


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True)


def check(d, base):
    app = d.name
    if not (d / "manifest.ini").is_file():
        return bad(app, "no manifest.ini")
    m = manifest(d / "manifest.ini")
    for key in ("id", "name", "version", "author", "description", "api", "entry", "icon", "permissions", "category", "min_system"):
        if not m.get(key):
            bad(app, f"manifest.ini has no '{key}'")
    if not re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9_-]+){2,}", m.get("id", "")):
        bad(app, "id must look like org.example.myapp (small letters, at least three parts)")
    if not re.fullmatch(r"\d+\.\d+\.\d+", m.get("version", "")):
        bad(app, "version must look like 1.0.0")
    if m.get("type", "app") not in ("app", "files"):
        bad(app, "only apps belong here (type = app)")
    if m.get("category") and m["category"] not in CATEGORIES:
        bad(app, f"category must be one of: {', '.join(sorted(CATEGORIES))}")
    for p in re.split(r"[,\s]+", m.get("permissions", "")):
        if p and p not in PERMISSIONS:
            bad(app, f"unknown permission '{p}'")
    if len(m.get("description", "")) > 500:
        bad(app, "the description is longer than 500 characters")
    if m.get("changes"):
        bad(app, "leave 'changes' out of manifest.ini: it comes from CHANGELOG.md")

    icon = d / m.get("icon", "icon.png")
    if not icon.is_file():
        bad(app, "no icon.png")
    else:
        b = icon.read_bytes()[:26]
        if b[:8] != b"\x89PNG\r\n\x1a\n":
            bad(app, "the icon is not a PNG")
        elif struct.unpack(">II", b[16:24]) != (192, 192):
            bad(app, "the icon must be 192 x 192 pixels")

    log = d / "CHANGELOG.md"
    if not log.is_file():
        bad(app, "no CHANGELOG.md")
    else:
        v, date, text = newest_entry(log)
        if not date:
            bad(app, "CHANGELOG.md must begin with an entry like '## 1.0.0 (2026-01-31)'")
        elif v != m.get("version"):
            bad(app, f"version {m.get('version')} in manifest.ini, but the newest entry of CHANGELOG.md is {v}")
        elif not text:
            bad(app, f"the entry for {v} in CHANGELOG.md says nothing ('- What changed.')")

    for f in sorted(p for p in d.rglob("*") if p.is_file()):
        rel = f.relative_to(d).as_posix()
        if f.suffix in (".so", ".gxa", ".o", ".exe", ".dll"):
            if git("ls-files", "--error-unmatch", str(f)).returncode == 0:
                bad(app, f"{rel}: built files do not belong in the repository (native/ holds the C source)")
        elif f.stat().st_size > MAX_FILE:
            bad(app, f"{rel}: larger than 8 MB: let the app download it when the user asks for it")
    if (d / "lib").is_dir() and not (d / "native").is_dir():
        bad(app, "lib/ without native/: the source of native libraries must be here")

    luac = shutil.which("luac5.4") or shutil.which("luac")
    if luac and "5.4" in subprocess.run([luac, "-v"], capture_output=True, text=True).stdout:
        for f in sorted(d.rglob("*.lua")):
            r = subprocess.run([luac, "-p", str(f)], capture_output=True, text=True)
            if r.returncode:
                bad(app, r.stderr.strip())
    for f in sorted(d.rglob("*.lua")):
        src = f.read_text(encoding="utf-8", errors="replace")
        for what, why in ((r"\bloadstring\s*\(|\bload\s*\(\s*(?:body|data|text|answer|res)", "runs code it was given at run time"),):
            if re.search(what, src):
                note(app, f"{f.relative_to(d)}: {why}; a reviewer will look at it")
        if re.search(r"\btr\(\s*\"", src) is None and re.search(r"title\s*=\s*\"[A-Z]", src):
            note(app, f"{f.relative_to(d)}: texts the user sees should be wrapped in tr(\"...\")")

    for f in sorted((d / "locale").glob("*.po")) if (d / "locale").is_dir() else []:
        if shutil.which("msgfmt"):
            r = subprocess.run(["msgfmt", "-o", "/dev/null", str(f)], capture_output=True, text=True)
            if r.returncode:
                bad(app, r.stderr.strip())
        check_po(app, f)

    if base:
        changed = [x for x in git("diff", "--name-only", f"{base}...HEAD", "--", str(d.relative_to(ROOT))).stdout.split("\n") if x]
        changed = [x for x in changed if not x.endswith((".md", ".pot"))]
        old = git("show", f"{base}:{d.relative_to(ROOT).as_posix()}/manifest.ini")
        if changed and old.returncode == 0:
            was = re.search(r"^version\s*=\s*(\S+)", old.stdout, re.M)
            if was and tuple(map(int, m.get("version", "0").split("."))) <= tuple(map(int, was[1].split("."))):
                bad(app, f"its files changed, but the version is still {was[1]}: readers only see newer versions")


def check_po(app, path):
    """The same %s and %d in a text and its translation."""
    entry, key = {}, None
    import ast

    def done():
        ident = entry.get("msgid")
        for k, v in entry.items():
            if not ident or not k.startswith("msgstr") or not v:
                continue
            want = sorted(re.findall(r"%(?:\d+\$)?(?:\.\d+|0\d)?([a-z%])", ident))
            plural = sorted(re.findall(r"%(?:\d+\$)?(?:\.\d+|0\d)?([a-z%])", entry.get("msgid_plural", ident)))
            got = sorted(re.findall(r"%(?:\d+\$)?(?:\.\d+|0\d)?([a-z%])", v))
            if got not in (want, plural) and not ("msgid_plural" in entry and len(got) < len(plural)):
                bad(app, f"{path.name}: {ident!r} and its translation {v!r} have different placeholders")

    for line in path.read_text(encoding="utf-8").splitlines() + [""]:
        if not line.strip():
            done()
            entry, key = {}, None
        elif not line.startswith("#"):
            m = re.match(r'(msgid_plural|msgid|msgstr(?:\[\d\])?) (".*")$', line)
            if m:
                key = m[1]
                entry[key] = ast.literal_eval(m[2])
            elif line.startswith('"') and key:
                entry[key] += ast.literal_eval(line)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("apps", nargs="*")
    ap.add_argument("--base", help="compare with this commit (origin/main)")
    a = ap.parse_args()
    dirs = [Path(x).resolve() for x in a.apps] or sorted(d for d in (ROOT / "src").iterdir() if d.is_dir())
    for d in dirs:
        check(d, a.base)
    ids = {}
    for d in sorted((ROOT / "src").iterdir()):
        if (d / "manifest.ini").is_file():
            i = manifest(d / "manifest.ini").get("id")
            if i in ids:
                bad(d.name, f"the id {i} is already used by {ids[i]}")
            ids[i] = d.name
    if a.base:
        touched = [x for x in git("diff", "--name-only", f"{a.base}...HEAD").stdout.split("\n") if x.startswith(GENERATED)]
        if touched:
            bad("catalogue", "apps/, icons/, changelogs/ and index.ini are generated when a change is merged: leave them out")
    for n in notes:
        print("note:", n)
    for p in problems:
        print("PROBLEM:", p)
    print(f"{len(dirs)} app{'s' if len(dirs) != 1 else ''} checked, {len(problems)} problem{'s' if len(problems) != 1 else ''}")
    sys.exit(bool(problems))


if __name__ == "__main__":
    main()

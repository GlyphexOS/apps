#!/usr/bin/env python3
"""Make src/sefarim/toc.tsv, the list of the texts of sefaria.org.

    curl -o index.json https://www.sefaria.org/api/index/
    tools/mksefariatoc.py index.json

Lines: depth, "c" (category) or "t" (text), English name, Hebrew name,
short description of categories. Commentaries on a text are marked "d".
"""
import json, os, sys

out = ["# depth\tkind\tname\tHebrew\tabout   (tools/mksefariatoc.py)"]
n = 0


def clean(s):
    return " ".join((s or "").replace("\t", " ").split())


def walk(nodes, depth):
    global n
    for c in nodes:
        if "contents" in c:
            out.append(f"{depth}\tc\t{clean(c['category'])}\t{clean(c.get('heCategory'))}\t{clean(c.get('enShortDesc'))}".rstrip("\t"))
            walk(c["contents"], depth + 1)
        elif "title" in c:
            n += 1
            kind = "d" if c.get("dependence") else "t"
            out.append(f"{depth}\t{kind}\t{clean(c['title'])}\t{clean(c.get('heTitle'))}")


walk(json.load(open(sys.argv[1], encoding="utf-8")), 0)
p = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "sefarim", "toc.tsv")
open(p, "w", encoding="utf-8").write("\n".join(out) + "\n")
print(n, "texts,", os.path.getsize(p) // 1024, "KB")

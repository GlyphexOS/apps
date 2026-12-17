#!/usr/bin/env python3
"""Make the data files of the Quran app (src/quran/*.tsv, quran.txt).

    tools/mkquran.py SOURCES

SOURCES holds: tanzil.txt (the Uthmani text of tanzil.net, plain, copied as it
is with its notice: it must not be changed), info.json, ed.json
(github.com/fawazahmed0/quran-api: info.json, editions.json), ted.json
(github.com/spa5k/tafsir_api: tafsir/editions.json), hed.json, hi.json
(github.com/fawazahmed0/hadith-api: editions.json, info.json), adhkar.json
(github.com/Seen-Arabic/Morning-And-Evening-Adhkar-DB, MIT: en.json) and
cities15000.txt (geonames.org, CC BY).
"""
import json, os, sys

SRC = sys.argv[1]
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "quran")


def load(n):
    return json.load(open(f"{SRC}/{n}", encoding="utf-8"))


def put(name, lines):
    p = f"{OUT}/{name}"
    open(p, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print(f"{name}: {len(lines)} lines, {os.path.getsize(p) // 1024} KB")


def c(s):
    return " ".join(str(s).replace("\t", " ").split())


info = load("info.json")
text = open(f"{SRC}/tanzil.txt", encoding="utf-8").read()
assert len([l for l in text.split("\n")[:6236] if l]) == 6236
open(f"{OUT}/quran.txt", "w", encoding="utf-8").write(text)
put("surahs.tsv", ["\t".join([str(s["chapter"]), c(s["name"]), c(s["arabicname"]), c(s["englishname"]), s["revelation"][:2], str(len(s["verses"]))])
                   for s in info["chapters"]])
parts = []
for kind, key in (("page", "pages"), ("juz", "juzs"), ("quarter", "maqras"), ("manzil", "manzils"), ("ruku", "rukus")):
    parts.append(kind + "\t" + " ".join(f"{r['start']['chapter']}:{r['start']['verse']}" for r in info[key]["references"]))
parts.append("sajda\t" + " ".join(f"{r['chapter']}:{r['verse']}" for r in info["sajdas"]["references"]))
put("parts.tsv", parts)

LATIN = {"ara-quran-la": "Transliteration", "ara-quranphoneticst-la": "Phonetic transliteration"}
NON_MUSLIM = "The Author is of non-muslim faith"
rows = []
for x in load("ed.json").values():
    n = x["name"]
    if x["language"] == "Arabic":
        if n in LATIN:
            rows.append((("0"), n, "Transliteration", LATIN[n], "ltr", ""))
        elif n in ("ara-jalaladdinalmah", "ara-kingfahadquranc"):
            rows.append(("1", n, "Arabic", c(x["author"]), "rtl", ""))
        continue
    if n.endswith("-la") or "-la" in n[-5:]:
        continue
    rows.append(("1", n, c(x["language"]), c(x["author"]), x["direction"], "academic" if NON_MUSLIM in x["comments"] else ""))
rows.sort(key=lambda r: (r[0], r[2], r[3]))
put("editions.tsv", ["\t".join(r[1:]).rstrip("\t") for r in rows])
put("tafsirs.tsv", ["\t".join([x["slug"], c(x["language_name"]).capitalize(), c(x["name"]), c(x["author_name"])])
                    for x in sorted(load("ted.json"), key=lambda x: (x["language_name"].lower(), x["name"]))])

hi, hl = load("hi.json"), []
for key, col in load("hed.json").items():
    secs = hi.get(key, {}).get("metadata", {}).get("sections", {})
    hl.append("\t".join(["#", key, c(col["name"]), " ".join(x["name"].split("-")[0] for x in col["collection"] if not x["name"][-1].isdigit())]))
    det = hi.get(key, {}).get("metadata", {}).get("section_details", {})
    for k, v in secs.items():
        d = det.get(k, {})
        if d.get("hadithnumber_last"):
            hl.append("\t".join([k, c(v) or c(col["name"]), str(d["hadithnumber_first"]), str(d["hadithnumber_last"])]))
put("hadith.tsv", hl)
put("adhkar.tsv", ["\t".join([str(a["type"]), str(a["count"]), c(a["content"]), c(a["translation"]), c(a["transliteration"]), c(a["source"])]) for a in load("adhkar.json")])

cities = []
for line in open(f"{SRC}/cities15000.txt", encoding="utf-8"):
    f = line.rstrip("\n").split("\t")
    pop = int(f[14] or 0)
    if pop >= 200000 or f[7] == "PPLC":
        cities.append((f[1], f[8], float(f[4]), float(f[5]), f[17], pop))
cities.sort(key=lambda r: r[0])
put("cities.tsv", [f"{n}\t{cc}\t{la:.3f}\t{lo:.3f}\t{z}" for n, cc, la, lo, z, _ in cities])

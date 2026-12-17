#!/usr/bin/env python3
"""Make the extra scripture packs of the Bible app (data/scriptures/*.zip).

    tools/mkscriptures.py SOURCES

SOURCES is a folder with
    lds/   https://github.com/bcbooks/scriptures-json  (public domain)
    dc/    https://github.com/scrollmapper/bible_databases_deuterocanonical
    eb/    eng-kjv.zip and eng-web.zip from https://ebible.org/Scriptures/ (*_vpl.zip)

Only texts whose English translation is old enough to be in the public domain
are packed (Charles, Wake, Conybeare, Platt, Kohler, James, ...). Each pack is a
zip with one "<id>_vpl.txt" ("1EN 1:1 text" lines, like eBible's files), and
src/bible/scriptures.tsv lists the packs:
    id, title, section, bytes, books ("1EN:108 2EN:68 ..."), where it is from
"""
import io, json, os, re, sys, zipfile

SRC = sys.argv[1]
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

LDS = {"1 Nephi": "1NE", "2 Nephi": "2NE", "Jacob": "JCB", "Enos": "ENS", "Jarom": "JRM", "Omni": "OMN",
       "Words of Mormon": "WOM", "Mosiah": "MSH", "Alma": "ALM", "Helaman": "HEL", "3 Nephi": "3NE", "4 Nephi": "4NE",
       "Mormon": "MRM", "Ether": "ETH", "Moroni": "MRN", "D&C": "DNC", "Moses": "MOS", "Abraham": "ABR",
       "Joseph Smith—Matthew": "JSM", "Joseph Smith—History": "JSH", "Articles of Faith": "AOF"}
OLD = [("1EN", "1-enoch"), ("2EN", "2-enoch"), ("JUB", "book-of-jubilees"), ("JSR", "book-of-jasher"),
       ("1AD", "1-adam-and-eve"), ("2AD", "2-adam-and-eve"), ("TAB", "testament-of-abraham"), ("JNA", "joseph-and-asenath"),
       ("TRE", "testament-of-reuben"), ("TSI", "testament-of-simeon"), ("TLE", "testament-of-levi"), ("TJU", "testament-of-judah"),
       ("TIS", "testament-of-issachar"), ("TZE", "testament-of-zebulun"), ("TDA", "testament-of-dan"), ("TNA", "testament-of-naphtali"),
       ("TGA", "testament-of-gad"), ("TAS", "testament-of-asher"), ("TJO", "testament-of-joseph"), ("TBE", "testament-of-benjamin"),
       ("ASM", "assumption-of-moses"), ("TJB", "testament-of-job"), ("TSO", "testament-of-solomon"), ("PSO", "psalms-of-solomon"),
       ("ODS", "odes-of-solomon"), ("2BA", "2-baruch"), ("3BA", "3-baruch"), ("ASI", "ascension-of-isaiah"), ("AHI", "wisdom-of-ahikar")]
EARLY = [("BRN", "epistle-of-barnabas"), ("1HE", "1-hermas"), ("2HE", "2-hermas"), ("3HE", "3-hermas"),
         ("NIC", "gospel-of-nicodemus"), ("APE", "apocalypse-of-peter"), ("REC", "history-of-the-rechabites")]
DC = ["TOB", "JDT", "ESG", "WIS", "SIR", "BAR", "PRA", "SUS", "BEL", "1MA", "2MA", "3MA", "4MA", "1ES", "4ES", "PRM", "PSX", "DNG"]


def clean(t):
    t = re.sub(r"\s+", " ", t.replace("[ ]", " ")).strip()
    return re.sub(r"\s+([,.;:!?])", r"\1", t)


def lds(name, keep):
    out = []
    for v in json.load(open(f"{SRC}/lds/flat/{name}-flat.json", encoding="utf-8"))["verses"]:
        book, cv = v["reference"].rsplit(" ", 1)
        if LDS[book] in keep:
            out.append((LDS[book], cv, clean(v["text"])))
    return out


def old(books):
    out = []
    for code, slug in books:
        for ch in json.load(open(f"{SRC}/dc/sources/en/{slug}/{slug}.json", encoding="utf-8"))["books"][0]["chapters"]:
            for v in ch["verses"]:
                t = clean(v["text"])
                if not t:
                    continue
                c, n = int(v["chapter"]), int(v["verse"])
                if c == 0:                              # a prologue: in front of chapter 1
                    c, n = 1, 0
                out.append((code, f"{c}:{n}", t))
    return out


def ebible(name):
    z = zipfile.ZipFile(f"{SRC}/eb/{name}.zip")
    out = []
    for line in z.read(f"{name}_vpl.txt").decode("utf-8-sig").splitlines():
        f = line.split(" ", 2)
        if len(f) == 3 and f[0] in DC:
            out.append((f[0], f[1], f[2].strip()))
    return out


FIX = {"PRA": "S3Y", "4ES": "2ES", "PRM": "MAN", "PSX": "PS2", "DNG": "DAG"}
BCB = "the bcbooks scriptures-json project"
SCR = "Scrollmapper's extrabiblical texts"
PACKS = [
    ("x-apocrypha-kjv", "Apocrypha (King James Version)", "D", ebible("eng-kjv"), "eBible.org"),
    ("x-apocrypha-web", "Apocrypha (World English Bible)", "D", ebible("eng-web"), "eBible.org"),
    ("x-ancient", "Enoch, Jubilees, Jasher and other ancient books", "P", old(OLD), SCR + " (Charles, Platt, Conybeare and others)"),
    ("x-early", "Early Christian writings", "E", old(EARLY), SCR + " (Wake, James and others)"),
    ("x-mormon", "Book of Mormon", "L", lds("book-of-mormon", set(LDS.values())), BCB),
    ("x-doctrine", "Doctrine and Covenants", "L", lds("doctrine-and-covenants", set(LDS.values())), BCB),
    ("x-pearl", "Pearl of Great Price", "L", lds("pearl-of-great-price", set(LDS.values())), BCB),
]

os.makedirs(f"{ROOT}/data/scriptures", exist_ok=True)
rows = ["# id\ttitle\tsection\tbytes\tbooks\tfrom   (tools/mkscriptures.py)"]
for pid, title, section, verses, src in PACKS:
    books, text = {}, io.StringIO()
    for code, cv, t in verses:
        c = int(cv.split(":")[0])
        k = FIX.get(code, code)
        books[k] = max(books.get(k, 0), c)
        text.write(f"{k} {cv} {t}\n")
    path = f"{ROOT}/data/scriptures/{pid}.zip"
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        z.writestr(zipfile.ZipInfo(f"{pid}_vpl.txt", (2026, 1, 1, 0, 0, 0)), text.getvalue().encode(), zipfile.ZIP_DEFLATED, 9)
    rows.append("\t".join([pid, title, section, str(os.path.getsize(path)), " ".join(f"{k}:{n}" for k, n in books.items()), src]))
    print(f"{pid:18} {len(verses):6} verses {os.path.getsize(path) // 1024:5} KB  {len(books)} books")
open(f"{ROOT}/src/bible/scriptures.tsv", "w", encoding="utf-8").write("\n".join(rows) + "\n")

#!/usr/bin/env python3
"""Make the word lists of Word Trail (src/wordtrail/words/<lang>.txt).

    tools/mkwords.py FOLDER

FOLDER holds, for every language: <lang>.txt, the 50,000 most frequent words of
hermitdave/FrequencyWords (OpenSubtitles 2018, CC BY-SA 4.0), <dict>.dic/.aff
from LibreOffice/dictionaries (only to check the spelling), and bad_<lang>.txt
from LDNOOBW (words to leave out). Needs hunspell.

A list has the words of three to eight letters, the most frequent first. Letters
are folded the way word games of the language do it (French E for É); a word that
only exists as a name is left out.
"""
import os, subprocess, sys, unicodedata

SRC = os.path.abspath(sys.argv[1])
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "src", "wordtrail", "words")
LANGS = {"en": ("en_US", ""), "de": ("de_DE_frami", "äöü"), "es": ("es_ES", "ñ"), "fr": ("fr_FR", ""), "it": ("it_IT", ""), "pt": ("pt_PT", ""),
         "nl": ("nl_NL", ""), "pl": ("pl_PL", "ąćęłńóśźż")}


def fold(w, keep):
    out = []
    for c in w:
        if c in keep or c < "\x7f":
            out.append(c)
        elif c == "œ":
            out.append("oe")
        else:
            out.append("".join(x for x in unicodedata.normalize("NFD", c) if not unicodedata.combining(x)))
    return "".join(out)


def wrong(words, d):
    r = subprocess.run(["hunspell", "-d", f"./{d}", "-i", "utf-8", "-l"], input="\n".join(words) + "\n", capture_output=True, text=True, cwd=SRC)
    return set(r.stdout.split("\n"))


raw = {}
for l in LANGS:
    raw[l] = [(x.split()[0], int(x.split()[1])) for x in open(f"{SRC}/{l}.txt", encoding="utf-8") if len(x.split()) == 2]
spread = {}
for l in LANGS:
    for w, _ in raw[l][:25000]:
        spread[w] = spread.get(w, 0) + 1

# what the spelling lists let through and nobody wants to look for
EXTRA = {"en": "nazi nazis rape raped rapes rapist slave slaves slut whore porn kill killer killed suicide heroin cocaine incest damn crap piss hell bastard".split(),
         "de": "nazi nazis mord hure nutte porno sex".split(), "es": "nazi nazis".split(), "fr": "nazi nazis viol".split(), "it": "nazi nazisti stupro".split(), "pt": "nazi nazis".split(), "nl": "nazi nazis".split(), "pl": "nazi".split()}
for l, (d, keep) in LANGS.items():
    words = [w for w, n in raw[l] if 3 <= len(w) <= 8 and w.isalpha() and n >= 12 and "ß" not in w]
    bad = wrong(words, d)
    if l == "de":                                                       # nouns are written with a capital
        caps = [w.capitalize() for w in words if w in bad]
        bad_caps = wrong(caps, d)
        bad = {w for w in bad if w.capitalize() in bad_caps or spread.get(w, 0) >= 4}
    dirty = {x.strip().lower() for x in open(f"{SRC}/bad_{l}.txt", encoding="utf-8")} | set(EXTRA[l])
    vowels = set("aeiouyäöüąęó")
    seen, out = set(), []
    for w in words:
        if w in bad or w in dirty or any(len(b) > 3 and b in w for b in dirty if b.isalpha()):
            continue
        f = fold(w, keep)
        if not 3 <= len(f) <= 8 or f in seen or not set(f) & vowels or not all(c.isalpha() for c in f):
            continue
        seen.add(f)
        out.append(f)
    out = out[:14000]
    open(f"{OUT}/{l}.txt", "w", encoding="utf-8").write("\n".join(out) + "\n")
    print(l, len(out), "words,", [w for w in out if len(w) == 6][:8], os.path.getsize(f"{OUT}/{l}.txt") // 1024, "KB")

# Bible for GlyphexOS

Read and study the Bible. Lua for the screens, `lib/biblecore.so` (`native/`)
for downloading, importing, searching and the study data.

| File | |
|---|---|
| `main.lua` | home (continue, verse of the day, today's plan readings), plans, highlights / bookmarks / notes, settings |
| `reader.lua` | the reader, laid out like Lectern: the page on the whole screen (`ui.set_fullscreen`), a title line and Lectern's status bar, page turns by the system's tap zones (Settings > Reading), the menu in the middle (Back, tools, chapter slider, previous / next chapter); paragraphs or verse per line, italics for added words, words of Jesus in bold, Strong's words, highlights, parallel columns; hold a verse for its actions |
| `study.lua` | navigator, references ("jn 3:16"), search with a per-book hit chart, compare, cross references, Strong's entries and every use of a word, chapter word lists |
| `library.lua` | the catalogue (`catalog.tsv`, refreshable), downloads, study tools |
| `core.lua`, `store.lua` | books, references, plans, verse of the day; what is kept on the card |
| `native/bible.c` | imports eBible VPL and USFM zips, the openbible.info cross references and Open Scriptures' Strong's dictionaries; fast search |

Sources (all downloaded by the app, nothing bundled but the list):

- **Bibles**: the public-domain translations of eBible.org (117 in the
  bundled list: KJV, KJV with Strong's numbers, WEB, ASV, BSB, Darby,
  Douay-Rheims, Geneva 1599, Young's, Luther 1912, Chinese Union, Arabic Van
  Dyck, Byzantine Greek NT, ...). `tools/mkbiblecatalog.py` rebuilds the
  list from eBible's `translations.csv`.
- **Strong's dictionaries**: Open Scriptures (CC BY-SA), from Strong's 1890
  Greek and 1894 Hebrew dictionaries.
- **Cross references**: openbible.info (CC BY), drawn mostly from the
  public-domain Treasury of Scripture Knowledge.

Not done: right-to-left layout for whole Hebrew/Arabic Bibles (single Hebrew
words in Strong's entries are shown right to left), commentaries, audio.

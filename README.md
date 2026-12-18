# GlyphexOS apps

The apps for [GlyphexOS](https://github.com/GlyphexOS/GlyphexOS), the operating
system for the Kobo Clara HD, and the catalogue its App Store reads. The system
itself only brings a home screen, a reading app, the App Store and the setup.
Everything else is here, and you install what you want from the App Store.

**Made with AI.** Like the system, most of this was written with Claude by
Anthropic, and largely for personal use: these are the apps I wanted on my own
reader. If you have a problem with AI, simply don't use them. The details are in
[AI.md](AI.md).

## What there is

| | |
|---|---|
| **Reading** | Bible, Quran, Sefarim (the Jewish library of Sefaria), Catalogs (Project Gutenberg, Standard Ebooks, calibre and other OPDS servers), Manga Downloads, Hardcover, AniList, Dictionary |
| **Internet** | Browser, Matrix (encrypted chat), Feeds, Downloads |
| **Tools** | Files, Notes, Calendar, Clock, Text Editor, Sketchpad, Gallery, Greyscale, Clipboard, KDE Connect, System Monitor |
| **Games** | Chess, Go, Reversi, Checkers, Gomoku, Sudoku, Word Trail, 2048, Minesweeper, Hangman, Snake |

Texts, translations, book catalogues and manga sites belong to others. The apps
load them from the places named in each app, and what you may do with them
depends on their licences and on where you live.

## Where things are

| | |
|---|---|
| `src/<app>/` | the source of each app: `manifest.ini`, Lua, icon, `native/` for C, `locale/` for translations |
| `data/` | texts that apps load when you ask for them (public domain scriptures) |
| `third_party/` | QuickJS and nanosvg (zlib licence, SVG pictures) for the Browser, libolm for Matrix |
| `tools/` | scripts that make lists and data files |
| `docs/` | making and publishing apps; how the Browser and the manga sources work |
| `index.ini`, `apps/`, `icons/`, `changelogs/` | what readers download. Generated, don't edit |

## Building

You need GlyphexOS next to this folder (`../GlyphexOS`, with `make` run there
once) and `arm-none-eabi-gcc`.

```bash
make            # the native parts and all packages, in build/packages
make repo       # the catalogue: index.ini, apps/, icons/, changelogs/
python3 tools/check_apps.py    # what the check of a pull request looks at
```

To try an app without a reader, use the simulator of GlyphexOS
([docs/sdk/simulator.md](https://github.com/GlyphexOS/GlyphexOS/blob/main/docs/sdk/simulator.md)).

## Taking part

| | |
|---|---|
| **[Making an app](docs/making-an-app.md)** | from `tools/new_app.py` to your app running on a reader |
| **[Contributing](CONTRIBUTING.md)** | pull requests for new apps, changes and translations |
| **[Your own repository](docs/your-own-repository.md)** | publish apps without asking anyone; people add it in the App Store |
| **[Policies](POLICIES.md)** | what belongs in here and what does not |
| **[AI](AI.md)** | what was made with it, and the rules if you use it |

What changed in an app is in its `CHANGELOG.md`, and on its page in the App Store.

The apps are under the GNU GPL v3; `third_party/` has its own licences.

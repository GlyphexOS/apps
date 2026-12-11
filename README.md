# GlyphexOS apps

The apps of [GlyphexOS](https://github.com/GlyphexOS/GlyphexOS), the operating
system for the Kobo Clara HD, and the official App Store catalogue. GlyphexOS
itself only contains its home manager (Atrium), its reading manager (Lectern),
the App Store and the first-start setup: everything else is here, and readers
install it from the App Store.

| Folder | |
|---|---|
| `src/<app>/` | the sources of each app: `manifest.ini`, Lua, icon, `native/` C code |
| `third_party/` | QuickJS (Browser), libolm (Matrix) |
| `tools/` | `js2c.py` (the Browser's JavaScript prelude), `mkbiblecatalog.py` (the Bible list) |
| `docs/` | the Browser and its web engine |
| `index.ini`, `apps/`, `icons/` | **the catalogue devices read** (generated, committed) |

Readers read `https://raw.githubusercontent.com/GlyphexOS/apps/main/index.ini`
and download the packages from `apps/`.

## Building

Needs a GlyphexOS checkout next to this one (`../GlyphexOS`, built with
`make` there) and the `arm-none-eabi` toolchain:

```bash
make            # native libraries (src/<app>/lib/*.so), checked against the kernel's exports; build/packages/*.gxa
make repo       # regenerate the catalogue: index.ini, apps/, icons/
```

Apps' native libraries link against the GlyphexOS kernel at load time
(docs/sdk/native.md there): `make check` verifies that every symbol a
library needs is exported by the kernel (`build/gen/ksyms.c`).

## Publishing an app version

1. Change the app in `src/<app>`, bump `version` in its `manifest.ini` and
   describe the change in `changes =` (shown on the app's page and in the
   "updated" notification). If it needs a newer GlyphexOS, raise `api` and
   set `min_system`.
2. `make repo`, commit, push. Readers see it at their next update check.

In the GlyphexOS repository, `tools/publish.sh` does this together with a
system release.

## Your own apps

Anyone can host a catalogue (docs/sdk/app-repositories.md in GlyphexOS):
readers add it in the App Store under Sources. To get an app into this one,
open a pull request with its source in `src/`.

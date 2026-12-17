# Making an app

From nothing to an app in the store. You need a PC with Linux (or WSL), Python 3,
a C compiler and Git. You do not need a Kobo to begin: the simulator runs the same
code as the reader.

## 1. Get the two repositories

They have to sit next to each other.

```bash
git clone https://github.com/GlyphexOS/GlyphexOS
git clone https://github.com/GlyphexOS/apps GlyphexOS-apps
```

If you want to open a pull request later, fork `GlyphexOS/apps` first and clone your fork.

## 2. Build the simulator, once

```bash
cd GlyphexOS
make sim
python3 tools/sim/mksysroot.py build/sim/sysroot
```

The [simulator guide](https://glyphexos.github.io/docs/simulator/) lists the packages it needs.

## 3. Make the app

```bash
cd ../GlyphexOS-apps
python3 tools/new_app.py "Tide Table" --id org.example.tides --author "Your Name"
```

This writes `src/tides` with a small app that already works. The id never changes
later: use a domain you own, or `io.github.<your name>.<app>`.

## 4. Look at it

Write down what to do in a text file, one command per line, and run it:

```bash
cat > /tmp/try.txt <<'END'
wait 500
shot first
tap 536 740
wait 200
shot tapped
END
python3 ../GlyphexOS/tools/gxpack.py src/tides build/tides.gxa
mkdir -p /tmp/shots
../GlyphexOS/build/sim/gxsim "$PWD/../GlyphexOS/build/sim/sysroot" "$PWD/build/tides.gxa" /tmp/try.txt /tmp/shots
```

`/tmp/shots/first.pgm` and `tapped.pgm` are the screens. Coordinates are pixels of
the whole screen, 1072 x 1448, the top bar included. Mistakes in your Lua code are
printed with the line they are in.

## 5. Try it on the reader

Copy `tides.gxa` into the `Apps` folder of your home folder, over USB or FTP. Open
*Apps* on the home screen and it is there. What it logs is in `/var/log/latest.log`.

## 6. Make it good

- **Think in E Ink.** Every redraw is visible. Redraw the part that changed
  (`view:redraw("text")`), not the screen. Use `"fast"` only for pure black and white.
  Nothing may move by itself.
- **Draw below the top bar.** It has Back, the clock, light and battery. Your first
  screen has `back = false`; only screens you opened inside the app get an arrow.
- **Wrap every text in `tr("…")`.** Whole sentences, no glued pieces
  ([translations](https://glyphexos.github.io/docs/translations/)). You do not have to
  translate it yourself: we do that for apps in this repository.
- **Save when told.** `on_pause` and `on_quit` give you about two seconds.
- **Offline is normal.** Say what is missing instead of showing an empty screen.

The [toolkit](https://glyphexos.github.io/docs/ui-toolkit/) and the
[Lua API](https://glyphexos.github.io/docs/lua-api/) have everything there is.
Reading `src/sudoku` (a game), `src/feeds` (network and lists) or `src/notes`
(files) is the quickest way to see how things are done.

## 7. Publish it

You have two ways, and both are fine:

- **In this repository**, so that everybody finds it in the App Store:
  [CONTRIBUTING.md](../CONTRIBUTING.md).
- **In a repository of your own**, without asking anyone:
  [your-own-repository.md](your-own-repository.md).

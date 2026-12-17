#!/usr/bin/env python3
"""Make the folder for a new app, ready to run.

    python3 tools/new_app.py "Tide Table" --id org.example.tides --author "Your Name"
    python3 tools/new_app.py "Tide Table" --id org.example.tides --out ~/my-apps

Writes manifest.ini, main.lua (a small working app), an icon to replace and
CHANGELOG.md. Without --out the folder goes into src/ of this repository.
"""
import argparse
import datetime
import re
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

MAIN = '''--[[
{name} - {description}
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H

-- what the app remembers: one number in its own data folder
local count = tonumber(gx.fs.read("count.txt") or "") or 0

local home = ui.View{{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }}
-- back = false: this is the first screen, Back in the top bar closes the app
home:add(ui.Header{{ title = "{name}", back = false, actions = {{
  {{ icon = "info", fn = function()
      ui.dialog{{ title = "{name}", text = tr("Say here what your app does."), buttons = {{ {{ label = tr("Close") }} }} }}
    end }} }} }})

local label = home:add(ui.Label{{ x = 40, y = 420, w = W - 80, h = 80, align = "center", font = ui.font(40, true), text = "" }})
local function update() label.text = trn("Tapped %d time", "Tapped %d times", count) end
update()

local button = home:add(ui.Button{{ x = (W - 420) // 2, y = 580, w = 420, h = 110, style = "filled", label = tr("Tap me") }})
function button:on_tap()
  count = count + 1
  update()
  label:redraw("text")                      -- only the label, without a flash
end

ui.run{{
  root = home,
  on_pause = function() gx.fs.write("count.txt", tostring(count)) end,
  on_quit = function() gx.fs.write("count.txt", tostring(count)) end,
}}
'''


def icon(path):
    """A 192 x 192 placeholder: a black rounded square with a white ring."""
    n, rows = 192, []
    for y in range(n):
        row = bytearray([0])
        for x in range(n):
            dx, dy = max(36 - x, x - (n - 37), 0), max(36 - y, y - (n - 37), 0)
            inside = 8 <= x < n - 8 and 8 <= y < n - 8 and max(dx - 0, 0) ** 2 + max(dy - 0, 0) ** 2 <= 28 ** 2
            r = ((x - 95.5) ** 2 + (y - 95.5) ** 2) ** 0.5
            row += bytes((255, 255) if inside and 34 <= r <= 50 else (0, 255) if inside else (0, 0))
        rows.append(bytes(row))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 4, 0, 0, 0)) +
                     chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name")
    ap.add_argument("--id", required=True, help="unique, small letters: org.example.myapp")
    ap.add_argument("--author", default="Your Name")
    ap.add_argument("--category", default="Tools", help="Reading, Internet, Tools, Games, Writing, Drawing, Pictures, Faith")
    ap.add_argument("--description", default="One sentence that says what the app does.")
    ap.add_argument("--out", help="the folder to make it in (default: src/ of this repository)")
    a = ap.parse_args()
    if not re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9_-]+){2,}", a.id):
        sys.exit("the id must have at least three parts in small letters, like org.example.myapp")
    d = Path(a.out).expanduser() if a.out else ROOT / "src"
    d = d / a.id.rsplit(".", 1)[1]
    if d.exists():
        sys.exit(f"{d} exists already")
    d.mkdir(parents=True)
    (d / "manifest.ini").write_text(f"""# {a.name}
[package]
id = {a.id}
name = {a.name}
type = app
version = 1.0.0
api = 8
entry = main.lua
icon = icon.png
author = {a.author}
description = {a.description}
permissions = none
category = {a.category}
min_system = 0.13.0
""", encoding="utf-8")
    (d / "main.lua").write_text(MAIN.format(name=a.name, description=a.description), encoding="utf-8")
    (d / "CHANGELOG.md").write_text(f"# Changelog\n\n## 1.0.0 ({datetime.date.today()})\n\n- First version.\n", encoding="utf-8")
    icon(d / "icon.png")
    print(f"made {d}\nNext: docs/making-an-app.md")


if __name__ == "__main__":
    main()

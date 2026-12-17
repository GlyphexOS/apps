--[[
Sefarim - the Jewish library on GlyphexOS, from Sefaria.org.

  Library    Tanakh, Mishnah, Talmud, Midrash, Halakhah, Kabbalah, Liturgy,
             Jewish Thought, Chasidut, Musar, Responsa … (6,600 texts)
  Today      the daily learning: weekly portion, Daf Yomi, Daily Mishnah, …
  Reading    original with the translation, vowels and cantillation, commentaries
             and everything else that quotes a passage, dictionaries, notes
  Offline    what was read stays on the reader; whole books can be saved
]]

local ui = require("ui")
local flow = require("flow")
local store = require("store")
local R = require("reader")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40
local HE = gx.i18n.code == "he"

-- ---------------------------------------------------------------- the library

local function browse(node)
  local items = {}
  for _, n in ipairs(node.items) do
    items[#items + 1] = { title = HE and n.he or n.name, sub = n.kind == "c" and (n.about ~= "" and n.about or nil) or (HE and n.name or n.he),
      right = n.kind == "c" and "›" or store.state.saved[n.name] and tr("saved") or nil, bold = n.kind == "c", fn = function()
        if n.kind == "c" then browse(n) else R.book(n.name) end end }
  end
  ui.list_screen{ title = HE and node.he or (node.parent and node.name or tr("Library")), subtitle = node.parent and node.parent.parent and node.parent.name or nil,
    items = items, item_h = 112 }
end

-- ---------------------------------------------------------------- finding

local function search_text(q)
  local results, total, from = {}, 0, 0
  local scr
  local function items()
    local out = {}
    for _, r in ipairs(results) do
      out[#out + 1] = { title = r.ref, html = r.text, fn = function() R.open(r.ref) end }
    end
    if #results < total then out[#out + 1] = { title = tr("More results…"), more = true, fn = function() scr.load() end } end
    return out
  end
  scr = ui.list_screen{ title = "“" .. q .. "”", subtitle = tr("Searching…"), items = {}, item_h = 190, empty = tr("Searching…"),
    draw_item = function(it, x, y, w, h)
      S.fill(x, y, w, h, ui.WHITE)
      local f = ui.font(24, true)
      S.text_ellipsis(x + M, y + 14, it.title, f, w - 2 * M)
      if it.html then
        local fn, fb = gx.font.get(26, false, "Noto Serif"), gx.font.get(26, true, "Noto Serif")
        if it.html:find("[\xD6\xD7]") then fn, fb = R.hebrew(30), R.hebrew(30) end
        it.lines = it.lines or flow.layout({ { runs = flow.inline(it.html, { font = fn, bold = fb }), leading = 1.15 } }, w - 2 * M)
        local last = 0
        for i, l in ipairs(it.lines) do if l.y + l.h <= h - 60 then last = i end end
        flow.draw(it.lines, { first = 1, last = last, y = 0 }, x + M, y + 50)
      end
      S.fill(x + M, y + h - 1, w - 2 * M, 1, ui.LIGHT)
    end }
  function scr.load()
    store.search(q, from, function(list, n)
      if not list then
        scr.header.subtitle = tr("Not found")
        ui.toast(tostring(n), 3000)
        return
      end
      total = n
      from = from + #list
      for _, r in ipairs(list) do results[#results + 1] = r end
      scr.header.subtitle = trn("%d result", "%d results", total)
      scr:set_items(items())
      if ui.app.root == scr then scr:redraw("text") end
    end)
  end
  scr.load()
end

local function find()
  ui.ask_text{ title = tr("Search"), placeholder = tr("Genesis 1:3, Berakhot 2a, Rashi, or any words"), done_label = tr("Search"), allow_empty = false, on_done = function(q)
    store.find(q, function(ref, sug, err, is_book)
      if err then ui.toast(trf("Not loaded: %s", err), 3000) return end
      store.toc()
      local items = { { title = trf("Search the texts for “%s”", q), icon = "search", fn = function() search_text(q) end } }
      if ref then table.insert(items, 1, { title = ref, icon = "book", bold = true, fn = function() if is_book and store.by_title[ref] then R.book(ref) else R.open(ref) end end }) end
      for _, s in ipairs(sug) do
        if s.ref ~= ref then items[#items + 1] = { title = s.title, sub = store.by_title[s.ref] and store.by_title[s.ref].he, fn = function()
          if store.by_title[s.ref] then R.book(s.ref) else R.open(s.ref) end end } end
      end
      ui.list_screen{ title = q, items = items, item_h = 104 }
    end)
  end }
end

-- ---------------------------------------------------------------- marks, history, settings

local function marks()
  local items = {}
  for _, m in ipairs(store.state.marks) do
    items[#items + 1] = { title = m.ref, sub = m.kind == "note" and m.text:gsub("\n", " ") or m.quote, icon = m.kind == "note" and "note" or "bookmark", fn = function() R.open(m.ref) end }
  end
  ui.list_screen{ title = tr("Bookmarks and notes"), items = items, item_h = 116, empty = tr("Hold a passage while reading to bookmark it or write a note.") }
end

local function history()
  local items = {}
  for _, h in ipairs(store.state.history) do items[#items + 1] = { title = h.ref, fn = function() R.open(h.ref, { page = h.page }) end } end
  ui.list_screen{ title = tr("History"), items = items, item_h = 96, empty = tr("Nothing read yet.") }
end

local function saved()
  local scr
  local function items()
    local names, out = {}, {}
    for n in pairs(store.state.saved) do names[#names + 1] = n end
    table.sort(names)
    for _, n in ipairs(names) do out[#out + 1] = { title = n, sub = trn("%d part", "%d parts", store.state.saved[n].n or 0), fn = function() R.book(n) end } end
    out[#out + 1] = { title = tr("Delete the texts kept on the reader"), sub = tr("Bookmarks and notes stay"), icon = "trash", fn = function()
      ui.confirm{ title = tr("Delete the texts?"), text = tr("They are loaded again when you open them."), ok = tr("Delete"), danger = true, on_ok = function()
        for _, f in ipairs(gx.fs.list("texts") or {}) do gx.fs.remove("texts/" .. f.name) end
        store.state.saved = {}
        store.save()
        scr:set_items(items()); scr:redraw("text")
      end } end }
    return out
  end
  scr = ui.list_screen{ title = tr("On this reader"), items = items(), item_h = 110 }
end

local function settings()
  local items = {
    { title = tr("Text"), sub = tr("Original and translation, size, vowels, language"), icon = "text", fn = function() R.text_settings() end },
    { title = tr("On this reader"), sub = tr("Books saved for reading without Wi-Fi"), icon = "download", fn = saved },
    { title = tr("About"), icon = "info", fn = function()
      ui.dialog{ title = tr("Sefarim"), text = tr("The texts, translations and connections come from Sefaria.org, a non-profit library of Jewish texts. Each text carries its own licence, shown at its end.\n\nHebrew font: Noto Serif Hebrew (SIL Open Font License)."), buttons = { { label = tr("OK") } } } end },
  }
  ui.list_screen{ title = tr("Settings"), items = items, item_h = 116 }
end

-- ---------------------------------------------------------------- home

local home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
home:add(ui.Header{ title = tr("Sefarim"), back = false, actions = { { icon = "search", fn = find }, { icon = "settings", fn = settings } } })
local today, today_err

local Home = ui.class(ui.View)
function Home:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  self.zones = {}
  local y = self.y + 24
  local fl, fb, f = ui.font(20, true), ui.font(34, true), ui.font(24)
  local last = store.state.history[1]
  if last then
    S.rrect(M, y, W - 2 * M, 130, 24, ui.BLACK)
    S.text(M + 30, y + 20, tr("CONTINUE READING"), fl, ui.LIGHT)
    S.text_ellipsis(M + 30, y + 54, last.ref, fb, W - 2 * M - 60, ui.WHITE)
    self.zones[#self.zones + 1] = { x = 0, w = W, y = y, h = 130, fn = function() R.open(last.ref, { page = last.page }) end }
    y = y + 154
  end
  -- the daily learning
  S.text(M, y, tr("TODAY'S LEARNING"), fl, ui.DARK)
  y = y + 38
  local list = today or {}
  if #list == 0 then
    S.text_wrap(M, y + 10, today_err and (gx.net.online() and today_err or tr("Switch on Wi-Fi to see the weekly portion, Daf Yomi and more.")) or tr("Loading…"), f, W - 2 * M, 2, 4, ui.DARK)
    y = y + 90
  else
    local cols, cw, ch = 2, (W - 2 * M - 20) // 2, 104
    local n = math.min(#list, last and 8 or 10)
    for i = 1, n do
      local it = list[i]
      local cx, cy = M + ((i - 1) % cols) * (cw + 20), y + ((i - 1) // cols) * (ch + 14)
      S.rrect_outline(cx, cy, cw, ch, 18, 2, ui.BLACK)
      S.text_ellipsis(cx + 20, cy + 16, it.title, ui.font(20), cw - 40, ui.DARK)
      S.text_ellipsis(cx + 20, cy + 48, it.value, ui.font(28, true), cw - 40)
      self.zones[#self.zones + 1] = { x = cx, w = cw, y = cy, h = ch, fn = function() R.open(it.ref) end }
    end
    y = y + math.ceil(n / cols) * (ch + 14) + 14
  end
  -- the shelves
  S.text(M, y, tr("LIBRARY"), fl, ui.DARK)
  y = y + 38
  local cats = store.toc().items
  local cols, cw, ch = 3, (W - 2 * M - 32) // 3, 84
  local rows = math.min(math.ceil(#cats / cols), (self.y + self.h - y - 110) // (ch + 12))
  for i = 1, math.min(#cats, rows * cols) do
    local c = cats[i]
    local cx, cy = M + ((i - 1) % cols) * (cw + 16), y + ((i - 1) // cols) * (ch + 12)
    S.rrect_outline(cx, cy, cw, ch, 16, 2, ui.BLACK)
    local ft = ui.font(24, true)
    local t = HE and c.he or tr(c.name)
    S.text_ellipsis(cx + math.max(12, (cw - ft:width(t)) // 2), cy + (ch - ft:height()) // 2, t, ft, cw - 24)
    self.zones[#self.zones + 1] = { x = cx, w = cw, y = cy, h = ch, fn = function() browse(c) end }
  end
  -- bottom row
  local by = self.y + self.h - 96
  local bt = { { tr("All texts"), function() browse(store.toc()) end }, { tr("Bookmarks"), marks }, { tr("History"), history } }
  local bw = (W - 2 * M - 32) // 3
  for i, b in ipairs(bt) do
    local bx = M + (i - 1) * (bw + 16)
    S.rrect(bx, by, bw, 76, 38, ui.BLACK)
    local ft = ui.font(26, true)
    S.text(bx + (bw - ft:width(b[1])) // 2, by + (76 - ft:height()) // 2, b[1], ft, ui.WHITE)
    self.zones[#self.zones + 1] = { x = bx, w = bw, y = by, h = 76, fn = b[2] }
  end
end
function Home:on_tap(x, y)
  for _, z in ipairs(self.zones or {}) do if x >= z.x and x < z.x + z.w and y >= z.y and y < z.y + z.h then z.fn() return end end
end
home:add(Home{ x = 0, y = 112, w = W, h = H - 112 })

local function load_today()
  store.calendar(function(items, err)
    today, today_err = items, err or (not items and "?" or nil)
    if ui.screen_depth() == 0 and not ui.paused then home:redraw("text") end
  end)
end

if gx.package.arg and gx.package.arg:match("^ref ") then R.open(gx.package.arg:sub(5)) end
ui.set_root(home)
load_today()
ui.run{
  on_resume = function(ev)
    local a = ev.result and ev.result:match("^launch:ref (.+)$")
    if a then R.open(a) end
    if not today then load_today() end
  end,
  on_wifi = function() if not today and gx.net.online() then load_today() end end,
  on_quit = function() store.save() end,
  on_pause = function() store.save() end,
}

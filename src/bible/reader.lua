--[[
Bible: the reader. One chapter at a time, laid out in pages.

  - verse numbers, paragraphs (¶) or one verse per line
  - KJV's added words in italics, the words of Jesus in bold (when the text
    marks them), Strong's numbers behind the words (tap a word)
  - highlights (four styles), bookmarks and notes shown in the text
  - a second translation side by side (parallel)
  - tap a verse for: highlight, bookmark, note, compare, cross references
  - swipe or tap the edges to turn pages; the chapter after follows on
  - a reading plan's day can be read straight through (R.open_plan)
]]

local ui = require("ui")
local store = require("store")
local C = require("core")
local S = gx.screen
local W, H = ui.W, ui.H

local R = {}
local TOP, BOT = 104, 78

-- ---------------------------------------------------------------- fonts

local fonts = {}
local function font(kind, size)
  size = size or store.cfg.size
  local fam = store.cfg.serif and tr("Noto Serif") or tr("Noto Sans")
  local k = kind .. size .. fam
  if not fonts[k] then
    if kind == "it" then fonts[k] = gx.font.get(size, false, fam, true)
    elseif kind == "b" then fonts[k] = gx.font.get(size, true, fam, false)
    elseif kind == "num" then fonts[k] = gx.font.get(math.max(16, size * 6 // 10), true, "sans")
    else fonts[k] = gx.font.get(size, false, fam, false) end
  end
  return fonts[k]
end
R.font = font

-- ---------------------------------------------------------------- tokens

--[[ a verse -> { para = bool, words = { {t, kind = nil|"it"|"b", s = "G3056,G..."} } } ]]
local function tokens(text)
  local out = { words = {} }
  local added, jesus = false, false
  local i, n = 1, #text
  local cur, cur_kind = {}, nil
  local attach = false               -- right after "]" or "{...}": punctuation joins the word before
  local function push()
    if #cur > 0 then
      local w = table.concat(cur)
      out.words[#out.words + 1] = { t = w, kind = cur_kind }
      cur = {}
    end
  end
  while i <= n do
    local c = text:sub(i, i)
    if c == "\3" then jesus = true; i = i + 1
    elseif c == "\4" then jesus = false; i = i + 1
    elseif c == "[" then push(); added = true; attach = false; i = i + 1
    elseif c == "]" then push(); added = false; attach = true; i = i + 1
    elseif c == "{" then
      local e = text:find("}", i, true) or n
      local s = text:sub(i + 1, e - 1)
      push()
      local last = out.words[#out.words]
      if last then last.s = s end
      attach = true
      i = e + 1
    elseif text:sub(i, i + 1) == "¶" then
      if #out.words == 0 and #cur == 0 then out.para = true end
      i = i + 2
    elseif c == " " then push(); attach = false; i = i + 1
    elseif attach and #cur == 0 and c:match("[%p]") and out.words[#out.words] then
      local last = out.words[#out.words]
      last.t = last.t .. c
      i = i + 1
    else
      attach = false
      if #cur == 0 then
        cur_kind = added and "it" or (jesus and "b") or nil
      end
      cur[#cur + 1] = c
      i = i + 1
    end
  end
  push()
  return out
end
R.tokens = tokens

-- ---------------------------------------------------------------- layout

--[[ lays verses out in a column of width w: returns lines { {runs, y, verse}, ... } and their height.
     run = { x, t, f, v, s, kind } ]]
local function layout_column(verses, w, opts)
  local size = store.cfg.size
  local lh = font("r"):height() + store.cfg.spacing
  local lines = {}
  local line = { runs = {} }
  local x = 0
  local fnum = font("num")
  local sp = font("r"):width(" ")
  local function newline(gap)
    if #line.runs > 0 or gap then
      lines[#lines + 1] = line
      line = { runs = {}, gap = gap }
    end
    x = 0
  end
  for vi, vs in ipairs(verses) do
    local tk = vs.tok
    local verse_line = opts.verse_lines or store.cfg.layout == "verse"
    if vi == 1 then
      -- nothing
    elseif verse_line then newline()
    elseif tk.para then newline(true) end
    if store.cfg.verse_numbers or verse_line then
      local nt = tostring(vs.v)
      if x > 0 then x = x + 4 end
      -- the number stays with the verse's first word
      local first = tk.words[1]
      local need = fnum:width(nt) + 6 + (first and font(first.kind == "it" and "it" or "r"):width(first.t) or 0)
      if x > 0 and x + need > w then newline() end
      line.runs[#line.runs + 1] = { x = x, t = nt, f = fnum, v = vs.v, num = true }
      line.verse = line.verse or vs.v
      x = x + fnum:width(nt) + 6
    end
    for _, wd in ipairs(tk.words) do
      local f = wd.kind == "it" and store.cfg.added ~= "plain" and font("it")
             or (wd.kind == "b" and store.cfg.jesus == "bold" and font("b")) or font("r")
      local tw = f:width(wd.t)
      if x + tw > w and x > 0 then newline() end
      line.runs[#line.runs + 1] = { x = x, t = wd.t, f = f, v = vs.v, s = wd.s, kind = wd.kind }
      line.verse = line.verse or vs.v
      x = x + tw + sp
    end
  end
  newline()
  local y = 0
  for _, l in ipairs(lines) do
    if l.gap then y = y + lh // 2 end
    l.y = y
    y = y + lh
  end
  return lines, y, lh
end

-- ---------------------------------------------------------------- the reader screen

local function verse_marks(code, ch)
  local m = {}
  for _, mk in ipairs(store.marks) do
    local c2, h2, v2 = C.split_key(mk.ref)
    if c2 == code and h2 == ch and v2 then
      m[v2] = m[v2] or {}
      m[v2][mk.kind] = mk
    end
  end
  return m
end

local Study                               -- study.lua (cross references, Strong's, compare), set by main

function R.set_study(s) Study = s end

-- The page looks like Lectern's: the text on the whole screen, a small line
-- above it (book and chapter) and a thin status bar under it (pages left in
-- the chapter, page and progress, clock and battery). Tap the sides to turn
-- pages (Settings > Reading > tap zones, like books), the middle for the menu
-- (Back, tools, a chapter slider, previous / next chapter); hold a verse for
-- its actions.
local HEAD_H, FOOT_H, STATUS_H = 60, 54, 40

local function tap_zones() return (gx.settings and gx.settings.get("reading.tap_zones")) or "sides" end

-- position of a chapter in the whole Bible (0..1), for the status bar
local function bible_progress(code, ch)
  local before, total, found = 0, 0, false
  for _, bk in ipairs(C.part(C.part_of(code))) do
    if bk.code == code then found = true; before = total + ch - 1 end
    total = total + bk.chapters
  end
  if not found or total == 0 then return nil end
  return before / total
end

-- a battery like Lectern's status bar draws it
local function draw_battery(x, cy, f, fg, bg)
  local bat = gx.power.battery() or { percent = 0 }
  local w, h, t = math.floor(f:height() * 1.5), math.floor(f:height() * 0.72), 2
  S.fill(x, cy - h // 2, w, h, bg)
  S.rect(x, cy - h // 2, w - 4, h, t, fg)
  S.fill(x + w - 4, cy - h // 4, 4, h // 2, fg)
  local inner = w - 4 - 2 * (t + 1)
  S.fill(x + t + 1, cy - h // 2 + t + 1, math.max(0, inner * (bat.percent or 0) // 100), h - 2 * (t + 1), fg)
  if bat.charging then S.fill(x + w // 2 - 4, cy - h // 2 - 4, 6, 4, fg) end
  return w
end

function R.open(code, ch, verse, opts)
  opts = opts or {}
  local b, tid = C.source(code)
  if not b then ui.toast(tr("Download a Bible first")) return end
  if not C.have(code) then
    ui.toast(trf("%s is not in the texts you have: see Library", C.book_name(code)), 3000)
    return
  end
  local W, H = ui.SCREEN_W or ui.W, ui.SCREEN_H or ui.H
  local st = { code = code, ch = ch, page = 1, pages = {}, plan = opts.plan, sel = nil }
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE, fullscreen = true }
  local view

  local M = store.cfg.margins
  local text_h = H - HEAD_H - FOOT_H - 24

  local function build()
    b, tid = C.source(st.code)
    M = store.cfg.margins
    local vs = b:chapter(st.code, st.ch)
    if #vs == 0 then
      -- this book or chapter is not in this translation
      st.pages = { { lines = {}, empty = true } }
      st.marks = {}
      return
    end
    for _, v in ipairs(vs) do v.tok = tokens(v.text) end
    st.marks = verse_marks(st.code, st.ch)
    st.pages = {}
    local par_id = store.cfg.parallel_on and store.cfg.parallel ~= "" and store.cfg.parallel ~= tid and store.cfg.parallel or nil
    local pb = par_id and C.bible(par_id)
    if pb then
      -- two columns, verse by verse
      local cw = (W - 2 * M - 30) // 2
      local pv = {}
      for _, v in ipairs(pb:chapter(st.code, st.ch)) do pv[v.v] = v end
      local rows = {}
      for _, v in ipairs(vs) do
        local l1, h1 = layout_column({ v }, cw, { verse_lines = true })
        local other = pv[v.v]
        local l2, h2 = {}, 0
        if other then other.tok = tokens(other.text); l2, h2 = layout_column({ other }, cw, { verse_lines = true }) end
        rows[#rows + 1] = { v = v.v, left = l1, right = l2, h = math.max(h1, h2) + 10 }
      end
      local page, y = { rows = {} }, 0
      for _, r in ipairs(rows) do
        if y + r.h > text_h and #page.rows > 0 then st.pages[#st.pages + 1] = page; page, y = { rows = {} }, 0 end
        r.y = y
        page.rows[#page.rows + 1] = r
        y = y + r.h
      end
      st.pages[#st.pages + 1] = page
      st.parallel = par_id
      st.cw = cw
    else
      st.parallel = nil
      local lines, _, lh = layout_column(vs, W - 2 * M, {})
      local page, y0 = { lines = {} }, nil
      for _, l in ipairs(lines) do
        if y0 == nil then y0 = l.y end
        if l.y - y0 + lh > text_h and #page.lines > 0 then
          st.pages[#st.pages + 1] = page
          page = { lines = {} }
          y0 = l.y
        end
        l.py = l.y - y0
        page.lines[#page.lines + 1] = l
      end
      st.pages[#st.pages + 1] = page
    end
    st.page = math.min(st.page, #st.pages)
  end

  local function page_of_verse(v)
    for i, p in ipairs(st.pages) do
      for _, l in ipairs(p.lines or {}) do for _, r in ipairs(l.runs) do if r.v == v then return i end end end
      for _, r in ipairs(p.rows or {}) do if r.v == v then return i end end
    end
    return 1
  end

  local function chapter_title()
    return C.book_name(st.code) .. " " .. st.ch .. (st.parallel and ("  ·  " .. C.short(tid) .. " | " .. C.short(st.parallel)) or "")
  end

  -- ---- the chrome: a line above the text and the status bar under it
  local function draw_head()
    local f = ui.font(20)
    S.fill(0, 0, W, HEAD_H - 8, ui.WHITE)
    local t = chapter_title()
    if st.plan then t = trf("Day %d  ·  %s", st.plan.day, t) end
    S.text_ellipsis((W - math.min(f:width(t), W - 2 * M)) // 2, 10 + (f:height() + 12 - f:height()) // 2, t, f, W - 2 * M, ui.DARK)
  end
  local function draw_status()
    local f = ui.font(20)
    local y = H - STATUS_H - 6
    S.fill(0, y, W, STATUS_H + 6, ui.WHITE)
    local cy = y + STATUS_H // 2
    local x0 = math.max(24, M)
    local x1 = W - x0
    -- left: pages left in the chapter (Lectern's default)
    local left = #st.pages - st.page
    local lt = left == 0 and tr("Last page in chapter") or left == 1 and tr("1 page left in chapter") or (trf("%s pages left in chapter", left))
    if st.plan then lt = trf("Reading %d of %d today", st.plan.i, #st.plan.list) end
    -- middle: page in the chapter and how far into the Bible
    local pr = bible_progress(st.code, st.ch)
    local mt = string.format("%d / %d", st.page, #st.pages) .. (pr and string.format("  ·  %d%%", math.floor(pr * 100 + 0.5)) or "")
    -- right: clock and battery
    local clock = gx.time.clock()
    local cwid = f:width(clock)
    local bw = math.floor(f:height() * 1.5)
    local rw = cwid + 14 + bw
    S.text(x1 - rw, cy - f:height() // 2, clock, f, ui.DARK)
    draw_battery(x1 - bw, cy, f, ui.DARK, ui.WHITE)
    local mw = f:width(mt)
    local mx = (W - mw) // 2
    S.text(mx, cy - f:height() // 2, mt, f, ui.DARK)
    S.text_ellipsis(x0, cy - f:height() // 2, lt, f, mx - 24 - x0, ui.DARK)
  end
  R.status_tick = function()
    if ui.app.root ~= scr or ui.top_overlay() then return end
    draw_status()
    ui.request_refresh("text")
  end

  -- the text
  local Text = ui.class(ui.View)
  function Text:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    draw_head()
    draw_status()
    local p = st.pages[st.page]
    local y0 = HEAD_H + 12
    if p.empty then
      S.text_wrap(M, y0 + 80, trf("%s %s is not in this translation. Tap the middle of the page and choose another one.", C.book_name(st.code), st.ch), ui.font(30), W - 2 * M, 4, 6, ui.DARK)
      return
    end
    local function draw_line(l, x0, y, cw)
      local lh = font("r"):height() + store.cfg.spacing
      for _, r in ipairs(l.runs) do
        local mk = st.marks[r.v]
        local hl = mk and mk.highlight
        local rw = r.f:width(r.t)
        if hl and not r.num then
          local style = hl.style or 1
          if style == 1 then S.fill(x0 + r.x - 3, y - 2, rw + 10, lh - 2, 0xD8)
          elseif style == 2 then S.fill(x0 + r.x - 3, y - 2, rw + 10, lh - 2, 0xB8)
          elseif style == 3 then S.fill(x0 + r.x, y + r.f:height() + 1, rw + 6, 3, ui.BLACK)
          else for dx = 0, rw, 10 do S.fill(x0 + r.x + dx, y + r.f:height() + 1, 6, 3, ui.BLACK) end end
        end
        if st.sel == r.v and not r.num then S.fill(x0 + r.x, y + r.f:height() + 4, rw + 4, 2, ui.DARK) end
        if r.num then
          S.text(x0 + r.x, y, r.t, r.f, ui.DARK)
          if mk and mk.bookmark then S.fill(x0 + r.x - 12, y + 2, 6, r.f:height(), ui.BLACK) end
          if mk and mk.note then
            local fnum = r.f
            S.circle(x0 + r.x + fnum:width(r.t) + 4, y + 4, 5, ui.BLACK)
          end
        else
          S.text(x0 + r.x, y, r.t, r.f, ui.BLACK)
          if r.s and store.cfg.strongs and store.cfg.strongs_marks then S.fill(x0 + r.x, y + r.f:height() + 2, rw, 1, ui.MID) end
        end
      end
    end
    if p.rows then
      local cw = st.cw
      S.fill(M + cw + 14, y0, 1, text_h, ui.LIGHT)
      for _, row in ipairs(p.rows) do
        for _, l in ipairs(row.left) do draw_line(l, M, y0 + row.y + l.y, cw) end
        for _, l in ipairs(row.right) do draw_line(l, M + cw + 30, y0 + row.y + l.y, cw) end
      end
    else
      for _, l in ipairs(p.lines) do draw_line(l, M, y0 + l.py, W - 2 * M) end
    end
  end

  -- what is at a point: run (with verse), and which column
  function Text:hit(x, y)
    local p = st.pages[st.page]
    local y0 = HEAD_H + 12
    local lh = font("r"):height() + store.cfg.spacing
    local function in_line(l, x0, ly)
      if y < ly - 4 or y >= ly + lh then return nil end
      local best
      for _, r in ipairs(l.runs) do
        if x >= x0 + r.x - 8 and x < x0 + r.x + r.f:width(r.t) + 8 then return r end
        if x0 + r.x <= x then best = r end
      end
      return best
    end
    if p.rows then
      for _, row in ipairs(p.rows) do
        local col, x0 = (x < M + st.cw + 15) and row.left or row.right, (x < M + st.cw + 15) and M or (M + st.cw + 30)
        for _, l in ipairs(col) do local r = in_line(l, x0, y0 + row.y + l.y); if r then return r, x0 ~= M end end
        if y >= y0 + row.y and y < y0 + row.y + row.h then return { v = row.v } end
      end
    else
      for _, l in ipairs(p.lines or {}) do local r = in_line(l, M, y0 + l.py); if r then return r end end
    end
  end

  local function after_verse_menu()
    st.sel = nil
    st.marks = verse_marks(st.code, st.ch)
    if ui.app.root == scr then scr:redraw("text") end      -- not over a screen the menu opened
  end

  -- taps: like Lectern (the setting reading.tap_zones), the middle opens the menu
  function Text:on_tap(x, y)
    local zones = tap_zones()
    local dir
    if zones == "bottom" then
      if y < H * 0.15 and x > W * 0.25 and x < W * 0.75 then dir = 0 else dir = x < W / 2 and -1 or 1 end
    elseif zones == "swipe" then
      dir = 0
    else
      if x < W * 0.3 then dir = -1 elseif x > W * 0.7 then dir = 1 else dir = 0 end
      if y > H * 0.88 and dir == 0 then dir = 1 end            -- bottom middle also turns forward
    end
    if dir == 0 then R.menu_open(st) else R.flip(dir) end
  end
  -- hold a verse: highlight, bookmark, note, Strong's, compare, cross references
  function Text:on_long_press(x, y)
    local r, right = self:hit(x, y)
    if not r then return end
    st.sel = r.v
    self:draw(); ui.request_refresh("fast")
    R.verse_menu(st, r.v, { x = x - 60, y = y - 10, w = 120, h = 40 }, after_verse_menu,
                 r.s and store.cfg.strongs and Study and not right and r or nil)
  end
  function Text:on_swipe(dir)
    if dir == "left" or dir == "up" then R.flip(1) elseif dir == "right" or dir == "down" then R.flip(-1) end
  end

  local function chapter_read()
    -- a plan day: the next chapter of the day, or the day is done
    if st.plan then
      local pl = st.plan
      if pl.i < #pl.list then
        pl.i = pl.i + 1
        st.code, st.ch, st.page = pl.list[pl.i][1], pl.list[pl.i][2], 1
        return true
      end
      local ps = store.plans[pl.id]
      if ps then ps.done[pl.day] = true; store.save_plans() end
      ui.toast(trf("Day %s done", pl.day), 2500)
      st.plan = nil
      return false
    end
    local c2, h2 = C.step(st.code, st.ch, 1)
    if not c2 then ui.toast(tr("The last chapter")) return false end
    st.code, st.ch, st.page = c2, h2, 1
    return true
  end

  -- page turns redraw like a book page (the system decides when to flash)
  local turns = 0
  local function show(kind)
    turns = turns + 1
    scr:redraw(kind or "text")
  end

  function R.flip(d)
    local before = st.code .. " " .. st.ch
    if d > 0 then
      if st.page < #st.pages then st.page = st.page + 1
      elseif chapter_read() then build()
      else return end
    else
      if st.page > 1 then st.page = st.page - 1
      else
        if st.plan then return end
        local c2, h2 = C.step(st.code, st.ch, -1)
        if not c2 then return end
        st.code, st.ch = c2, h2
        build()
        st.page = #st.pages
      end
    end
    if st.code .. " " .. st.ch ~= before then store.visit(st.code .. " " .. st.ch, tid) end
    show("text")
  end

  function R.goto_chapter(c2, h2, page)
    st.code, st.ch, st.page = c2, h2, 1
    build()
    if page == "last" then st.page = #st.pages end
    store.visit(st.code .. " " .. st.ch, tid)
    show("full")
  end

  view = scr:add(Text{ x = 0, y = 0, w = W, h = H })
  st.redraw = function() build(); scr:redraw("full") end
  R.save_position = function()
    if store.cfg.last_page ~= st.page or store.cfg.last ~= st.code .. " " .. st.ch then
      store.cfg.last = st.code .. " " .. st.ch
      store.cfg.last_page = st.page
      store.save_cfg()
    end
  end
  st.close = function() R.save_position(); R.status_tick = nil; R.save_position = nil; ui.pop_screen() end
  st.title = chapter_title
  st.bible = function() return b, tid end
  build()
  if verse then st.page = page_of_verse(verse); st.sel = verse
  elseif opts.page then st.page = math.max(1, math.min(#st.pages, tonumber(opts.page) or 1)) end
  store.visit(st.code .. " " .. st.ch, tid)
  ui.push_screen(scr)
  if verse then ui.after(1500, function() st.sel = nil; if ui.app.root == scr then view:redraw("fast") end end) end
end

-- ---------------------------------------------------------------- the menu (tap the middle of the page)

function R.menu_open(st)
  local W, H = ui.SCREEN_W or ui.W, ui.SCREEN_H or ui.H
  local TOP1, TOP2, BOT = 104, 112, 270
  local TOP = TOP1 + TOP2
  local ov = { x = 0, y = 0, w = W, h = H, kind = "popover" }
  local ft, fs = ui.font(30, true), ui.font(24)
  local b, tid = st.bible()
  local nch = C.chapters(st.code)
  local slider_label
  local views = {}
  local function rebuild() st.redraw(); ui.close_overlay(ov) end
  -- row 1: Back · title · clock, notifications, Wi-Fi, light, battery
  local BACK_W = 150
  local back = ui.Button{ x = 20, y = 14, w = BACK_W, h = TOP1 - 28, label = tr("Back"), icon = ui.icon("back", 30),
                          style = "filled", font = ui.font(28, true) }
  back.on_tap = function() ui.close_overlay(ov); st.close() end
  local status = ui.StatusCluster{ x = W // 2 + 20, y = 4, w = W // 2 - 20 - 20, h = TOP1 - 8,
                                   items = { "clock", "bell", "wifi", "light", "battery" },
                                   system = true }       -- the items the user chose (GlyphexOS 0.11)
  -- row 2: tools
  local tools = {}
  local function tool(label, icon, fn) tools[#tools + 1] = { label = label, icon = icon, fn = fn } end
  tool(tr("Books"), "contents", function()
    ui.close_overlay(ov)
    if Study then Study.navigator(function(c2, h2) R.goto_chapter(c2, h2) end) end
  end)
  tool(tr("Search"), "search", function() ui.close_overlay(ov); if Study then Study.search() end end)
  local ref1 = C.ref_key(st.code, st.ch, 1)
  local bm = store.mark_of(ref1, "bookmark")
  tool(bm and tr("Marked") or tr("Mark"), bm and "bookmark" or "bookmark_outline", function()
    if bm then store.remove_mark(ref1, "bookmark") else store.set_mark(ref1, "bookmark", 1) end
    ui.toast(bm and tr("Bookmark removed") or tr("Chapter bookmarked"))
    rebuild()
  end)
  tool(tr("Text"), "text", function()
    ui.close_overlay(ov)
    R.text_settings(function() R.reset_fonts(); st.redraw() end)
  end)
  tool(C.short(tid), "book", function()
    ui.close_overlay(ov)
    R.choose_translation(function() st.redraw() end)
  end)
  tool(tr("More"), "more", function(btn) R.menu(st, function() st.redraw() end, { x = btn.x, y = btn.y, w = btn.w, h = btn.h }) end)
  local tw = (W - 48 - (#tools - 1) * 12) // #tools
  for i, t in ipairs(tools) do
    local btn = ui.Button{ x = 24 + (i - 1) * (tw + 12), y = TOP1 + 8, w = tw, h = TOP2 - 22, label = t.label,
                           icon = ui.icon(t.icon, 34), font = ui.font(24, true), radius = 14 }
    btn.on_tap = function() t.fn(btn) end
    views[#views + 1] = btn
  end
  views[#views + 1] = status
  views[#views + 1] = back
  local function bottom_text()
    if slider_label then return slider_label end
    return trf("Page %d of %d", st.page, #st.pages)
  end
  function ov.draw()
    S.fill(0, 0, W, TOP, ui.WHITE)
    S.fill(0, TOP1, W, 1, ui.LIGHT)
    S.fill(0, TOP - 3, W, 3, ui.BLACK)
    local tx = 20 + BACK_W + 24
    S.text_ellipsis(tx, (TOP1 - ft:height()) // 2, C.book_name(st.code) .. " " .. st.ch, ft, status.x - tx - 16)
    S.fill(0, H - BOT, W, BOT, ui.WHITE)
    S.fill(0, H - BOT, W, 3, ui.BLACK)
    local label = st.plan and trf("Day %d  ·  reading %d of %d", st.plan.day, st.plan.i, #st.plan.list)
                  or (trf("%s  ·  chapter %s of %s", C.book_name(st.code), st.ch, nch))
    S.text_ellipsis(40, H - BOT + 24, label, fs, W - 80 - 300, ui.DARK)
    local bt = bottom_text()
    S.text(W - 40 - ft:width(bt), H - BOT + 22, bt, ft)
    for _, v in ipairs(ov.views) do v:draw() end
  end
  -- a slider over the chapters of this book
  local sl = ui.Slider{ x = 24, y = H - BOT + 70, w = W - 48, min = 1, max = math.max(2, nch), value = math.max(1, st.ch) }
  sl.on_preview = function(_, v)
    slider_label = C.book_name(st.code) .. " " .. v
    ov.draw(); ui.request_refresh("fast")
  end
  sl.on_change = function(_, v)
    slider_label = nil
    if v ~= st.ch and v <= nch then
      ui.close_overlay(ov)
      R.goto_chapter(st.code, v)
    else
      ov.draw(); ui.request_refresh("text")
    end
  end
  if nch > 1 and not st.plan then views[#views + 1] = sl end
  -- previous / next chapter
  local bw = (W - 48 - 24) // 2
  local prevb = ui.Button{ x = 24, y = H - 112, w = bw, h = 88, label = tr("‹ Previous chapter"), style = "outline" }
  local nextb = ui.Button{ x = 24 + bw + 24, y = H - 112, w = bw, h = 88, label = tr("Next chapter ›"), style = "outline" }
  prevb.on_tap = function()
    local c2, h2 = C.step(st.code, st.ch, -1)
    if not c2 then ui.toast(tr("This is the first chapter")) return end
    ui.close_overlay(ov)
    R.goto_chapter(c2, h2)
  end
  nextb.on_tap = function()
    local c2, h2 = C.step(st.code, st.ch, 1)
    if not c2 then ui.toast(tr("This is the last chapter")) return end
    ui.close_overlay(ov)
    R.goto_chapter(c2, h2)
  end
  views[#views + 1] = prevb
  views[#views + 1] = nextb
  ov.views = views
  -- a tap on the page (between the bars) closes the menu
  function ov.on_tap(x, y) return not (y > TOP and y < H - BOT) end
  ui.open_overlay(ov)
  ui.request_refresh("text")
end

function R.reset_fonts() fonts = {} end

--- read a plan's day straight through
function R.open_plan(id, day)
  local list = C.plan_days(id)[day]
  if not list or #list == 0 then return end
  R.open(list[1][1], list[1][2], nil, { plan = { id = id, day = day, list = list, i = 1 } })
end

-- ---------------------------------------------------------------- verse actions

local HL_NAMES = { tr("Light"), tr("Dark"), tr("Underline"), tr("Dashed") }

function R.verse_menu(st, v, anchor, done, strongs_run)
  local ref = C.ref_key(st.code, st.ch, v)
  local hl = store.mark_of(ref, "highlight")
  local bm = store.mark_of(ref, "bookmark")
  local note = store.mark_of(ref, "note")
  local items = {
    { label = hl and tr("Highlight: change or remove") or tr("Highlight"), fn = function()
      local opts = {}
      for i, n in ipairs(HL_NAMES) do opts[#opts + 1] = { label = n, fn = function() store.set_mark(ref, "highlight", i); done() end } end
      if hl then opts[#opts + 1] = { label = tr("Remove the highlight"), fn = function() store.remove_mark(ref, "highlight"); done() end } end
      ui.menu{ title = trf("Highlight %s", C.ref_text(st.code, st.ch, v)), anchor = anchor, items = opts }
    end },
    { label = bm and tr("Remove bookmark") or tr("Bookmark"), fn = function()
      if bm then store.remove_mark(ref, "bookmark") else store.set_mark(ref, "bookmark", 1) end
      ui.toast(bm and tr("Bookmark removed") or tr("Bookmarked"))
      done()
    end },
    { label = note and tr("Edit note") or tr("Add a note"), fn = function()
      ui.edit_text{ title = trf("Note on %s", C.ref_text(st.code, st.ch, v)), text = note and note.note or "",
        hint = C.plain(C.verses(st.code, st.ch, v) or ""), done_label = tr("Save"),
        on_done = function(t)
          if t:match("^%s*$") then store.remove_mark(ref, "note") else store.set_mark(ref, "note", 1, t) end
          done()
        end, on_cancel = done }
    end },
    { label = tr("Compare translations"), fn = function() if Study then Study.compare(st.code, st.ch, v) end; done() end },
    { label = tr("Cross references"), fn = function() if Study then Study.xrefs(st.code, st.ch, v) end; done() end },
  }
  if strongs_run and Study then
    table.insert(items, 1, { label = trf("Strong's: %s", strongs_run.t:gsub("[%p]+$", "")), fn = function()
      Study.strongs_popup(strongs_run, anchor); done() end })
  end
  if Study then
    items[#items + 1] = { label = tr("Words of this chapter"), fn = function() Study.words(st.code, st.ch); done() end }
  end
  local ov = ui.menu{ title = C.ref_text(st.code, st.ch, v), anchor = anchor, items = items }
  if ov then
    local prev = ov.on_close
    ov.on_close = function() if prev then prev() end end
  end
end

-- ---------------------------------------------------------------- settings and choices

function R.choose_translation(after)
  local opts = {}
  for _, b in ipairs(store.installed) do
    if not C.is_pack(b.id) then opts[#opts + 1] = { id = b.id, label = b.title, sub = b.language .. "  ·  " .. C.short(b.id) } end
  end
  if #opts == 0 then ui.toast(tr("No Bible downloaded yet")) return end
  ui.choose{ title = tr("Translation"), options = opts, selected = store.cfg.translation, on_choose = function(id)
    store.cfg.translation = id
    store.save_cfg()
    if after then after() end
  end }
end

function R.text_settings(after)
  local scr
  local function items()
    local c = store.cfg
    return {
      { title = tr("Text size"), right = tostring(c.size), fn = function()
        local opts = {}
        for _, n in ipairs({ 22, 26, 30, 34, 38, 44, 52 }) do opts[#opts + 1] = { id = n, label = n .. (n == 30 and tr("  (normal)") or "") } end
        ui.choose{ title = tr("Text size"), options = opts, selected = c.size, on_choose = function(id) c.size = id; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end }
      end },
      { title = tr("Line spacing"), right = tostring(c.spacing), fn = function()
        local opts = {}
        for _, n in ipairs({ 4, 8, 10, 14, 20 }) do opts[#opts + 1] = { id = n, label = tostring(n) } end
        ui.choose{ title = tr("Line spacing"), options = opts, selected = c.spacing, on_choose = function(id) c.spacing = id; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end }
      end },
      { title = tr("Margins"), right = tostring(c.margins), fn = function()
        local opts = {}
        for _, n in ipairs({ 24, 44, 70, 100 }) do opts[#opts + 1] = { id = n, label = tostring(n) } end
        ui.choose{ title = tr("Margins"), options = opts, selected = c.margins, on_choose = function(id) c.margins = id; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end }
      end },
      { title = tr("Serif font"), check = c.serif, fn = function() c.serif = not c.serif; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Layout"), right = c.layout == "verse" and tr("A verse per line") or tr("Paragraphs"), fn = function()
        c.layout = c.layout == "verse" and "paragraph" or "verse"; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Verse numbers"), check = c.verse_numbers, fn = function() c.verse_numbers = not c.verse_numbers; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Added words in italics"), sub = tr("Words the translators added (KJV and others)"), check = c.added ~= "plain",
        fn = function() c.added = c.added == "plain" and "italic" or "plain"; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Words of Jesus in bold"), sub = tr("Where the translation marks them"), check = c.jesus == "bold",
        fn = function() c.jesus = c.jesus == "bold" and "plain" or "bold"; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Strong's numbers: tap a word"), sub = tr("In translations that have them (KJV+)"), check = c.strongs,
        fn = function() c.strongs = not c.strongs; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Show which words have Strong's"), sub = tr("A thin line under them"), check = c.strongs_marks == true,
        fn = function() c.strongs_marks = not c.strongs_marks; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end },
      { title = tr("Parallel translation"), sub = c.parallel ~= "" and (C.short(c.parallel) .. (c.parallel_on and tr("  ·  on") or tr("  ·  off"))) or tr("None"),
        fn = function()
          local opts = { { id = "", label = tr("None") } }
          for _, b in ipairs(store.installed) do if b.id ~= c.translation then opts[#opts + 1] = { id = b.id, label = b.title, sub = b.language } end end
          ui.choose{ title = tr("Side by side with"), options = opts, selected = c.parallel_on and c.parallel or "", on_choose = function(id)
            c.parallel = id; c.parallel_on = id ~= ""; store.save_cfg(); scr:set_items(items()); scr:redraw("text") end }
        end },
    }
  end
  scr = ui.list_screen{ title = tr("Text"), items = items(), item_h = 110, on_back = function() ui.pop_screen(); if after then after() end end }
end

function R.menu(st, after, anchor)
  ui.menu{ anchor = anchor or { x = W - 120, y = 20, w = 90, h = 70 }, items = {
    { label = tr("Go to a reference…"), fn = function()
      ui.ask_text{ title = tr("Go to"), placeholder = tr("John 3:16, Ps 23, 1 Cor 13…"), done_label = tr("Go"), allow_empty = false,
        on_done = function(t)
          local code, ch, v = C.parse_ref(t)
          if not code then ui.toast(tr("Not a reference I know")) return end
          ui.pop_screen()
          R.open(code, ch, v)
        end }
    end },
    { label = st.parallel and tr("Parallel: off") or tr("Parallel: on"), fn = function()
      if store.cfg.parallel == "" then ui.toast(tr("Choose a parallel translation in Text")) return end
      store.cfg.parallel_on = not store.cfg.parallel_on
      store.save_cfg()
      after()
    end },
    { label = tr("Bookmark this chapter"), fn = function()
      store.set_mark(C.ref_key(st.code, st.ch, 1), "bookmark", 1)
      ui.toast(tr("Bookmarked"))
      after()
    end },
    { label = tr("Cross references of this chapter"), fn = function() if Study then Study.chapter_xrefs(st.code, st.ch) end end },
    { label = tr("Search this book"), fn = function() if Study then Study.search(nil, { [st.code] = true }) end end },
  } }
end

return R

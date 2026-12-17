--[[
Sefarim: the reader. A section (a chapter, a page of Talmud, a prayer) with
the Hebrew or Aramaic text, the translation, or both; tap a passage for its
commentaries, the dictionary, a bookmark or a note.
]]

local ui = require("ui")
local flow = require("flow")
local store = require("store")

local R = {}
local hebrew_fonts = {}
local function hebrew(px)
  if not hebrew_fonts[px] then
    hebrew_fonts[px] = gx.font.load(gx.package.read("NotoSerifHebrew.ttf"), px, { data = true }) or ui.font(px)
  end
  return hebrew_fonts[px]
end
R.hebrew = hebrew

--- Hebrew without cantillation marks, or without any points
local function points(s, how)
  if how == "all" then return s end
  local out = {}
  for _, cp in utf8.codes(s, true) do
    local mark = (cp >= 0x0591 and cp <= 0x05AF) or cp == 0x05BD or cp == 0x05BF or cp == 0x05C0
    local vowel = (cp >= 0x05B0 and cp <= 0x05BC) or cp == 0x05C1 or cp == 0x05C2 or cp == 0x05C4 or cp == 0x05C5 or cp == 0x05C7
    if not (mark or (how == "none" and vowel)) then out[#out + 1] = utf8.char(cp) end
  end
  return table.concat(out)
end

local function credit(c)
  if not c then return nil end
  return (c.title or "") .. (c.license and c.license ~= "" and c.license ~= "unknown" and ("  ·  " .. c.license) or "")
end

--- the blocks of a section
local function blocks_of(t)
  local st = store.state
  local size = st.size
  local out = {}
  local he_font = hebrew(math.floor(size * 1.15))
  local tr_font, tr_bold = gx.font.get(size, false, "Noto Serif"), gx.font.get(size, true, "Noto Serif")
  local tr_it, tiny = gx.font.get(size, false, "Noto Serif", true), gx.font.get(math.floor(size * 0.62), false, "Noto Sans")
  local num = gx.font.get(math.floor(size * 0.62), true, "Noto Sans")
  local show = st.show
  out[#out + 1] = { text = t.he_ref and show ~= "tr" and t.he_ref or t.ref, font = show ~= "tr" and hebrew(math.floor(size * 1.4)) or gx.font.get(math.floor(size * 1.3), true, "Noto Serif"),
                    align = "center", after = size // 2, keep = true }
  local both = show == "both"
  for _, s in ipairs(t.segs) do
    local he, en = show ~= "tr" and s.he ~= "", show ~= "he" and s.tr ~= ""
    -- a passage that is missing in the language chosen is shown in the other one
    if not he and not en then he, en = s.he ~= "", s.tr ~= "" end
    local marked = store.mark(s.ref, "note") and " ✎" or store.mark(s.ref, "bookmark") and " ★" or ""
    if he then
      local runs = flow.inline(points(s.he, st.vowels), { font = he_font, small = hebrew(math.floor(size * 0.7)) })
      table.insert(runs, 1, { text = s.n .. marked .. " ", font = num, gray = ui.DARK, data = s })
      for _, r in ipairs(runs) do r.data = s end
      out[#out + 1] = { runs = runs, rtl = true, after = (both and en) and size // 4 or size // 2, leading = st.vowels == "all" and 1.45 or 1.3, data = s }
    end
    if en then
      local runs = flow.inline(s.tr, { font = tr_font, bold = tr_bold, italic = tr_it, small = tiny, raise = -size // 4 })
      if not he then table.insert(runs, 1, { text = s.n .. marked .. " ", font = num, gray = ui.DARK }) end
      for _, r in ipairs(runs) do r.data = s; r.link = nil end
      out[#out + 1] = { runs = runs, after = size * 2 // 3, leading = 1.3, data = s }
    end
  end
  local f = ui.font(20)
  out[#out + 1] = { rule = true, before = size // 2, after = 12 }
  if show ~= "tr" and t.he_credit then out[#out + 1] = { text = credit(t.he_credit), font = f, gray = ui.DARK } end
  if show ~= "he" and t.tr_credit then out[#out + 1] = { text = credit(t.tr_credit), font = f, gray = ui.DARK } end
  out[#out + 1] = { text = tr("From Sefaria.org"), font = f, gray = ui.DARK }
  return out
end

local function plain(s) return flow.plain(s or "") end

-- ---------------------------------------------------------------- what a passage offers

function R.links(ref)
  ui.toast(tr("Looking up the commentaries…"), 1500)
  store.links(ref, function(cats, err)
    if not cats then ui.toast(trf("Not loaded: %s", err or "?"), 3000) return end
    if #cats == 0 then ui.toast(tr("Nothing is linked to this passage."), 2500) return end
    local items = {}
    local he = gx.i18n.code == "he"
    for _, c in ipairs(cats) do
      local names = {}
      for i = 1, math.min(8, #c.items) do names[i] = he and c.items[i].he or c.items[i].title end
      items[#items + 1] = { title = tr(c.name), sub = table.concat(names, ", "), right = tostring(#c.items), bold = true, fn = function()
        local l = {}
        for _, it in ipairs(c.items) do
          l[#l + 1] = { title = he and it.he or it.title, sub = #it.refs == 1 and it.refs[1] or trf("%d places", #it.refs), fn = function()
            if #it.refs == 1 then R.open(it.refs[1]) return end
            local rl = {}
            for _, r in ipairs(it.refs) do rl[#rl + 1] = { title = r, fn = function() R.open(r) end } end
            ui.list_screen{ title = it.title, items = rl, item_h = 96 }
          end }
        end
        ui.list_screen{ title = tr(c.name), subtitle = ref, items = l, item_h = 110 }
      end }
    end
    ui.list_screen{ title = tr("Commentaries and connections"), subtitle = ref, items = items, item_h = 120 }
  end)
end

function R.word(w)
  ui.toast(trf("Looking up %s…", w), 1500)
  store.word(w, function(list, err)
    if not list then ui.toast(trf("Not loaded: %s", err or "?"), 3000) return end
    if #list == 0 then ui.toast(trf("No entry for %s", w), 2500) return end
    local blocks = {}
    for _, e in ipairs(list) do
      blocks[#blocks + 1] = { text = e.word, font = hebrew(46), keep = true, before = 20, align = "left", rtl = false }
      blocks[#blocks + 1] = { text = e.dict .. (type(e.latin) == "string" and ("  ·  " .. e.latin) or ""), font = ui.font(22), gray = ui.DARK, after = 10, keep = true }
      for _, b in ipairs(flow.html(e.html, { size = 28, family = "Noto Serif" })) do blocks[#blocks + 1] = b end
      blocks[#blocks + 1] = { rule = true, before = 14, after = 14 }
    end
    flow.screen{ title = w, subtitle = tr("Dictionaries of Sefaria"), blocks = blocks }
  end)
end

local function choose_word(s)
  local items, seen = {}, {}
  for w in points(plain(s.he), "none"):gsub("[\xD6][\xBE]", " "):gmatch("%S+") do
    w = w:gsub("\xD7\x83", ""):gsub("[%p]+$", "")
    if #w > 2 and not seen[w] then seen[w] = true; items[#items + 1] = { title = w, fn = function() R.word(w) end } end
  end
  ui.list_screen{ title = tr("Which word?"), items = items, item_h = 90,
    draw_item = function(it, x, y, w, h)
      ui.gx = nil
      gx.screen.fill(x, y, w, h, ui.WHITE)
      local f = hebrew(40)
      gx.screen.text(x + w - 40 - f:width(it.title), y + (h - f:height()) // 2, it.title, f)
      gx.screen.fill(x + 40, y + h - 1, w - 80, 1, ui.LIGHT)
    end }
end

local function seg_menu(s, changed)
  local bm, note = store.mark(s.ref, "bookmark"), store.mark(s.ref, "note")
  local quote = plain(s.tr ~= "" and s.tr or s.he):sub(1, 240)
  local items = {
    { label = tr("Commentaries and connections"), fn = function() R.links(s.ref) end },
    { label = bm and tr("Remove bookmark") or tr("Bookmark"), fn = function() store.set_mark(s.ref, "bookmark", not bm and "" or nil, quote); changed() end },
    { label = note and tr("Edit note") or tr("Add a note"), fn = function()
      ui.edit_text{ title = s.ref, text = note and note.text or "", hint = quote, done_label = tr("Save"), on_done = function(t)
        store.set_mark(s.ref, "note", t:match("%S") and t or nil, quote); changed() end }
    end },
    { label = tr("Copy"), fn = function()
      gx.clipboard.set((s.he ~= "" and (plain(s.he) .. "\n") or "") .. (s.tr ~= "" and (plain(s.tr) .. "\n") or "") .. "(" .. s.ref .. ")")
      ui.toast(tr("Copied")) end },
  }
  if s.he ~= "" then table.insert(items, 2, { label = tr("Look up a word"), fn = function() choose_word(s) end }) end
  ui.menu{ title = s.ref, items = items }
end

-- ---------------------------------------------------------------- settings

function R.text_settings(after)
  local st = store.state
  local scr
  local items
  local function set(k, v) st[k] = v; store.save(); scr:set_items(items()); scr:redraw("text") end
  local SHOW = { both = tr("Original and translation"), he = tr("Original only"), tr = tr("Translation only") }
  local VOWELS = { all = tr("Vowels and cantillation marks"), vowels = tr("Vowels"), none = tr("Letters only") }
  local names = { en = "English", fr = "Français", de = "Deutsch", es = "Español", ru = "Русский", it = "Italiano", pt = "Português", pl = "Polski", fa = "فارسی", yi = "ייִדיש", ar = "العربية" }
  items = function()
    return {
      { title = tr("Show"), right = SHOW[st.show], fn = function()
        ui.choose{ title = tr("Show"), options = { { id = "both", label = SHOW.both }, { id = "he", label = SHOW.he }, { id = "tr", label = SHOW.tr } }, selected = st.show,
          on_choose = function(id) set("show", id) end } end },
      { title = tr("Text size"), right = tostring(st.size), fn = function()
        local o = {}
        for _, n in ipairs({ 24, 28, 32, 36, 42, 50 }) do o[#o + 1] = { id = n, label = tostring(n) } end
        ui.choose{ title = tr("Text size"), options = o, selected = st.size, on_choose = function(id) set("size", id) end } end },
      { title = tr("Hebrew points"), right = VOWELS[st.vowels], fn = function()
        ui.choose{ title = tr("Hebrew points"), options = { { id = "all", label = VOWELS.all }, { id = "vowels", label = VOWELS.vowels }, { id = "none", label = VOWELS.none } },
          selected = st.vowels, on_choose = function(id) set("vowels", id) end } end },
      { title = tr("Translation language"), sub = tr("English is used where a text has no translation in it"), right = names[st.lang], fn = function()
        local o = {}
        for _, c in ipairs({ "en", "fr", "de", "es", "ru", "it", "pt", "pl", "fa", "yi", "ar" }) do o[#o + 1] = { id = c, label = names[c] } end
        ui.choose{ title = tr("Translation language"), options = o, selected = st.lang, on_choose = function(id) set("lang", id) end } end },
    }
  end
  scr = ui.list_screen{ title = tr("Text"), items = items(), item_h = 116, on_back = function() ui.pop_screen(); if after then after() end end }
end

-- ---------------------------------------------------------------- reading

local function wait_screen(ref)
  local scr = ui.View{ x = 0, y = 0, w = ui.W, h = ui.H, bg = ui.WHITE }
  scr:add(ui.Header{ title = ref })
  scr:add(ui.Label{ x = 60, y = 300, w = ui.W - 120, h = 200, lines = 4, text = tr("Loading…"), font = ui.font(30), gray = ui.DARK, align = "center" })
  ui.push_screen(scr)
  return scr
end

function R.open(ref, opts)
  opts = opts or {}
  local wait
  local sync = true
  local function show(t, err)
    if wait then
      if ui.app.root ~= wait then return end                -- the reader went back meanwhile
      ui.pop_screen()
    end
    if not t then
      ui.dialog{ title = ref, text = trf("This text could not be loaded: %s", err or "?") .. (gx.net.online() and "" or ("\n\n" .. tr("Wi-Fi is off. Texts you have read before, or saved, open without it."))),
        buttons = { { label = tr("OK") } } }
      return
    end
    local r
    local cur = t
    local function title() return gx.i18n.code == "he" and cur.he_ref or cur.ref end
    local function again() r:set(title(), blocks_of(cur), "keep") end
    local function go(to, page)
      if not to then ui.toast(page == "end" and tr("This is the beginning") or tr("This is the end"), 2000) return end
      if not store.have(to) then ui.toast(tr("Loading…"), 1200) end
      store.text(to, function(x, e)
        if not x then ui.toast(trf("Not loaded: %s", e or "?"), 3000) return end
        cur = x
        r:set(title(), blocks_of(cur), page or 1)
        store.visit(cur.ref, cur.book, 1)
      end)
    end
    r = flow.reader{ title = title(), blocks = blocks_of(cur), page = opts.page, 
      on_end = function(d) if d > 0 then go(cur.next) else go(cur.prev, "end") end end,
      on_page = function(p) store.state.history[1].page = p end,
      on_hold = function(it, line) local s = it and it.data or line.block.data; if s then seg_menu(s, again) end end,
      on_back = function() store.save() end,
      tools = function()
        return {
          { label = tr("Contents"), icon = "contents", fn = function() if cur.book then ui.pop_screen(); R.book(cur.book) end end },
          { label = tr("Text"), icon = "text", fn = function() R.text_settings(function()
            if cur.want ~= store.state.lang then go(cur.ref) else again() end end) end },
          { label = store.mark(cur.ref, "bookmark") and tr("Marked") or tr("Mark"), icon = store.mark(cur.ref, "bookmark") and "bookmark" or "bookmark_outline", fn = function()
            local m = store.mark(cur.ref, "bookmark")
            store.set_mark(cur.ref, "bookmark", not m and "" or nil, plain(cur.segs[1].tr ~= "" and cur.segs[1].tr or cur.segs[1].he):sub(1, 200))
            ui.toast(m and tr("Bookmark removed") or tr("Bookmarked")) end },
          { label = tr("Connections"), icon = "reply", fn = function() R.links(cur.ref) end },
        }
      end }
    store.visit(cur.ref, cur.book, opts.page or 1)
    if not store.state.hint then
      store.state.hint = true
      ui.after(400, function() ui.toast(tr("Hold a passage for its commentaries, the dictionary and notes. Tap the middle for the menu."), 5000) end)
    end
  end
  store.text(ref, function(t, err) if sync then sync = false end show(t, err) end)
  if sync then sync = false; wait = wait_screen(ref) end
end

--- a book's contents
function R.book(name)
  local wait, done
  store.sections(name, function(list, numbers, err)
    done = true
    if wait then if ui.app.root ~= wait then return end ui.pop_screen() end
    if not list or #list == 0 then
      ui.dialog{ title = name, text = trf("The contents could not be loaded: %s", err or "?"), buttons = { { label = tr("OK") } } }
      return
    end
    if #list == 1 and list[1].ref then R.open(list[1].ref) return end
    local node = store.by_title and store.by_title[name]
    local title = gx.i18n.code == "he" and node and node.he or name
    local function save_book()
      local saved = store.state.saved[name]
      ui.confirm{ title = trf("Save %s on the reader?", name), text = tr("Every part is loaded once, so the whole book can be read without Wi-Fi.") .. (saved and ("\n\n" .. tr("It is already saved; this loads what is missing.")) or ""), ok = tr("Save"),
        on_ok = function()
          local ok, e = store.save_book(name, function(i, n, msg)
            if msg == "finished" then ui.toast(trf("%s is saved", name), 3000)
            elseif msg then ui.toast(msg, 4000)
            elseif i % 10 == 0 then ui.toast(trf("%s: %d of %d", name, i, n), 1500) end
          end)
          if not ok then ui.toast(e, 3000) end
        end }
    end
    local actions = { { icon = "download", fn = save_book } }
    if numbers then
      local last = store.state.history
      local here
      for _, h in ipairs(last) do if h.title == name then here = h.ref break end end
      local scr
      scr = ui.list_screen{ title = title, subtitle = title ~= name and name or (node and node.he), items = list, item_h = 110, actions = actions, no_push = true,
        draw_item = function(it, x, y, w, h)
          local S = gx.screen
          S.fill(x, y, w, h, ui.WHITE)
          local on = it.ref == here
          if on then S.rrect(x + 8, y + 8, w - 16, h - 16, 16, ui.BLACK)
          else S.rrect_outline(x + 8, y + 8, w - 16, h - 16, 16, 2, store.have(it.ref) and ui.BLACK or ui.GRAY) end
          local f = ui.font(30, true)
          S.text(x + (w - f:width(it.title)) // 2, y + (h - f:height()) // 2, it.title, f, on and ui.WHITE or ui.BLACK)
        end }
      scr.pager.cols = 6
      scr.pager.on_item = function(_, it) R.open(it.ref) end
      ui.push_screen(scr)
    else
      local function rows(l)
        local o = {}
        for _, s in ipairs(l) do
          o[#o + 1] = { title = gx.i18n.code == "he" and s.he or s.title, sub = gx.i18n.code ~= "he" and s.he or s.title, right = s.items and tostring(#s.items) or nil, fn = function()
            if s.items then ui.list_screen{ title = s.title, items = rows(s.items), item_h = 96 } else R.open(s.ref) end end }
        end
        return o
      end
      ui.list_screen{ title = title, items = rows(list), item_h = 110, actions = actions }
    end
  end)
  if not done then wait = wait_screen(name) end
end

return R

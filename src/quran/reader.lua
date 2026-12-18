--[[
Quran: the reader. A quarter of a hizb at a time (within a surah): verse by
verse with one or two translations and the transliteration, or the Arabic
text alone, flowing like a page of the mushaf. Hold a verse for its tafsir,
a bookmark, a note, every translation; "Memorise" hides the verses until
they are tapped.
]]

local ui = require("ui")
local flow = require("flow")
local store = require("store")
local T = require("tongue")

local R = {}
local fonts = {}
local function arabic(px)
  px = math.floor(px)
  if not fonts[px] then fonts[px] = gx.font.load(gx.package.read("AmiriQuran.ttf"), px, { data = true }) or ui.font(px) end
  return fonts[px]
end
R.arabic = arabic

local EASTERN = { "٠", "١", "٢", "٣", "٤", "٥", "٦", "٧", "٨", "٩" }
local function digits(n) return (tostring(n):gsub("%d", function(d) return EASTERN[tonumber(d) + 1] end)) end
R.digits = digits

--- the stretch of verses a verse is read in: first, last (global numbers)
local function stretch(g)
  local s = store.locate(g)
  local su = store.surahs[s]
  local first, last = su.first, su.first + su.verses - 1
  if su.verses <= 40 then return first, last end
  local q = store.part_of("quarter", g)
  local l = store.parts.quarter
  return math.max(first, l[q]), math.min(last, (l[q + 1] or 6237) - 1)
end

local function blocks_of(st)
  local c = store.state
  local out = {}
  local size = c.size
  local ar = arabic(size * 1.5)
  local s, v1 = store.locate(st.first)
  local _, v2 = store.locate(st.last)
  local su = store.surahs[s]
  if v1 == 1 then
    out[#out + 1] = { text = su.arabic, font = arabic(size * 1.9), align = "center", rtl = true, leading = 1, keep = true }
    out[#out + 1] = { text = su.name .. "  ·  " .. su.meaning, font = ui.font(26, true), align = "center", after = 4, keep = true }
    out[#out + 1] = { text = trf("Revealed in %s  ·  %d verses", tr(su.place), su.verses), font = ui.font(22), gray = ui.DARK, align = "center", after = 16, keep = true }
    if s ~= 1 and s ~= 9 then out[#out + 1] = { text = store.verse(1), font = ar, align = "center", rtl = true, after = size // 2, keep = true, leading = 1 } end
  end
  local num = ui.font(20, true)
  local function mark_text(g)
    return (store.sajda[g] and "  ۩ " .. tr("prostration") or "") .. (store.mark(g, "note") and "  ✎" or "") .. (store.mark(g, "bookmark") and "  ★" or "")
  end
  if c.mode == "mushaf" then
    local runs = {}
    for g = st.first, st.last do
      local _, v = store.locate(g)
      runs[#runs + 1] = { text = store.verse(g) .. " ﴿" .. digits(v) .. "﴾ ", font = ar, data = g, gray = store.mark(g, "bookmark") and ui.DARK or nil }
    end
    out[#out + 1] = { runs = runs, rtl = true, leading = 0.98 }
    return out
  end
  local tf = gx.font.get(size, false, "Noto Serif")
  local ti = gx.font.get(math.floor(size * 0.9), false, "Noto Serif", true)
  for g = st.first, st.last do
    local _, v = store.locate(g)
    local hidden = st.hide and not (st.shown or {})[g]
    out[#out + 1] = { text = v .. mark_text(g), font = num, gray = ui.DARK, data = g, keep = true, before = size // 3 }
    local text = store.verse(g)
    if hidden then
      local w = {}
      for x in text:gmatch("%S+") do w[#w + 1] = x end
      text = table.concat(w, " ", 1, math.min(#w, 2)) .. " …"
    end
    out[#out + 1] = { text = text .. " ﴿" .. digits(v) .. "﴾", font = ar, rtl = true, leading = 0.98, after = 6, data = g }
    if not hidden and c.mode ~= "arabic" then
      if c.transliteration then out[#out + 1] = { runs = flow.inline(store.verse(g, c.transliteration), { font = ti, gray = ui.DARK }), after = 8, data = g } end
      for i, id in ipairs(c.translations) do
        local e = store.editions()[id]
        local t = store.verse(g, id)
        if t ~= "" then
          out[#out + 1] = { runs = flow.inline(t, { font = tf, small = ui.font(18) }), rtl = e and e.rtl or false, after = 8, data = g, gray = i > 1 and ui.DARK or nil, indent = 0 }
        end
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------- tafsir and other translations

function R.tafsir(g, id)
  id = id or store.state.tafsir
  if not id then R.choose_tafsir(function(x) R.tafsir(g, x) end) return end
  local s, v = store.locate(g)
  ui.toast(tr("Loading…"), 1200)
  store.tafsir(id, s, function(by, err)
    if not by then ui.toast(trf("Not loaded: %s", err or "?"), 3000) return end
    -- many tafsirs explain several verses together, under the first of them
    local at = v
    while at > 1 and not (by[at] and by[at]:match("%S")) do at = at - 1 end
    local t = store.tafsirs()[id] or {}
    local blocks = { { text = store.verse(g), font = arabic(store.state.size * 1.4), rtl = true, leading = 0.98, after = 16 } }
    if at ~= v then blocks[#blocks + 1] = { text = trf("Explained together with verse %d", at), font = ui.font(22), gray = ui.DARK, after = 12 } end
    local f = gx.font.get(store.state.size, false, "Noto Serif")
    for line in (by[at] or tr("This tafsir says nothing about this verse.")):gsub("<[^>]+>", "\n"):gmatch("[^\n]+") do
      if line:match("%S") then
        local ar = gx.i18n.is_rtl(line)
        blocks[#blocks + 1] = { text = line, font = ar and arabic(store.state.size * 1.15) or f, rtl = ar, after = 12, leading = ar and 0.98 or 1.35 }
      end
    end
    flow.reader{ title = (t.name or "") .. "  ·  " .. store.ref_text(s, v), blocks = blocks, tools = function()
      return { { label = tr("Other tafsir"), icon = "book", fn = function() R.choose_tafsir(function(x) ui.pop_screen(); R.tafsir(g, x) end) end },
               { label = tr("Copy"), icon = "copy", fn = function() gx.clipboard.set((by[at] or "") .. "\n(" .. (t.name or "") .. ", " .. store.ref_text(s, v) .. ")"); ui.toast(tr("Copied")) end } }
    end }
  end)
end

local function languages_of(list, skip)
  local seen, o = {}, {}
  for _, e in ipairs(list) do if not seen[e.language] and e.language ~= skip then seen[e.language] = true; o[#o + 1] = e.language end end
  return T.sort(o)
end

function R.choose_tafsir(after)
  local list = store.tafsirs()
  local by = {}
  for _, t in ipairs(list) do by[t.language] = by[t.language] or {}; table.insert(by[t.language], t) end
  local langs = languages_of(list)
  local items = {}
  for _, l in ipairs(langs) do
    for _, t in ipairs(by[l]) do
      items[#items + 1] = { title = t.name, sub = T.label(l) .. (t.author ~= t.name and ("  ·  " .. t.author) or ""), check = t.id == store.state.tafsir, fn = function()
        store.state.tafsir = t.id
        store.save()
        ui.pop_screen()
        if after then after(t.id) end
      end }
    end
  end
  ui.list_screen{ title = tr("Choose a tafsir"), items = items, item_h = 110 }
end

local function compare(g)
  local s, v = store.locate(g)
  local blocks = { { text = store.verse(g), font = arabic(store.state.size * 1.5), rtl = true, leading = 0.98, after = 16 } }
  for _, e in ipairs(store.editions()) do
    if store.has_edition(e.id) then
      blocks[#blocks + 1] = { text = e.name .. "  ·  " .. e.language, font = ui.font(22, true), gray = ui.DARK, keep = true, before = 10, after = 4 }
      blocks[#blocks + 1] = { text = flow.plain(store.verse(g, e.id)), font = gx.font.get(store.state.size, false, "Noto Serif"), after = 12 }
    end
  end
  flow.screen{ title = store.ref_text(s, v), subtitle = tr("In every translation you have"), blocks = blocks }
end

local function verse_text(g)
  local s, v = store.locate(g)
  local t = { store.verse(g) }
  for _, id in ipairs(store.state.translations) do t[#t + 1] = flow.plain(store.verse(g, id)) end
  t[#t + 1] = "(" .. store.ref_text(s, v) .. ")"
  return table.concat(t, "\n")
end

function R.verse_menu(g, changed)
  local s, v = store.locate(g)
  local bm, note = store.mark(g, "bookmark"), store.mark(g, "note")
  ui.menu{ title = store.ref_text(s, v), items = {
    { label = tr("Tafsir"), fn = function() R.tafsir(g) end },
    { label = bm and tr("Remove bookmark") or tr("Bookmark"), fn = function() store.set_mark(g, "bookmark", not bm and "" or nil); changed() end },
    { label = note and tr("Edit note") or tr("Add a note"), fn = function()
      ui.edit_text{ title = store.ref_text(s, v), text = note and note.text or "", done_label = tr("Save"), on_done = function(t)
        store.set_mark(g, "note", t:match("%S") and t or nil); changed() end } end },
    { label = tr("Every translation"), fn = function() compare(g) end },
    { label = tr("Copy"), fn = function() gx.clipboard.set(verse_text(g)); ui.toast(tr("Copied")) end },
  } }
end

-- ---------------------------------------------------------------- settings

-- The language list: the reader's language first, each by its own name.
local function choose_language(list, selected, cb, skip)
  local count, o = {}, {}
  for _, e in ipairs(list) do count[e.language] = (count[e.language] or 0) + 1 end
  for _, l in ipairs((languages_of(list, skip))) do
    local label = T.label(l)
    o[#o + 1] = { id = l, label = label, sub = (label ~= l and (l .. "  ·  ") or "") .. trn("%d translation", "%d translations", count[l]) }
  end
  ui.choose{ title = tr("Language"), options = o, selected = selected, on_choose = cb }
end

-- the English ones most people look for, before the long alphabetical rest
local KNOWN = { ["eng-ummmuhammad"] = "Saheeh International", ["eng-mustafakhattaba"] = "The Clear Quran", ["eng-abdelhaleem"] = "Oxford",
                ["eng-mohammedmarmadu"] = "Pickthall", ["eng-abdullahyusufal"] = "Yusuf Ali" }

--- first: the app was just opened for the first time, nothing is chosen yet
function R.translations_screen(after, first)
  local scr
  local all = store.editions()
  local _, own = languages_of(all, "Transliteration")
  local lang = own or "English"
  local items
  local function refresh() scr:set_items(items()); if ui.app.root == scr then scr:redraw("text") end end
  local function leave() ui.pop_screen(); if after then after() end end
  local function use(e)
    local t = store.state.translations
    for i, id in ipairs(t) do if id == e.id then table.remove(t, i); store.save(); refresh() return end end
    if e.language == "Transliteration" then
      store.state.transliteration = store.state.transliteration ~= e.id and e.id or false
    else
      if #t >= 3 then table.remove(t, 1) end
      t[#t + 1] = e.id
      if store.state.mode == "arabic" then store.state.mode = "translation" end
    end
    store.save()
    refresh()
  end
  local function used(e)
    if store.state.transliteration == e.id then return true end
    for _, id in ipairs(store.state.translations) do if id == e.id then return true end end
    return false
  end
  local function row(e)
    local have = store.has_edition(e.id)
    local sub = {}
    if KNOWN[e.id] then sub[#sub + 1] = KNOWN[e.id] end
    if have and e.language ~= "Transliteration" then sub[#sub + 1] = T.label(e.language) end
    if e.academic then sub[#sub + 1] = tr("academic, by a non-Muslim") end
    return { title = e.name, sub = #sub > 0 and table.concat(sub, "  ·  ") or nil, check = have and used(e) or (not have and false), right = not have and tr("get") or nil, fn = function()
      if have then use(e) return end
      if not gx.net.online() then ui.toast(tr("Connect to Wi-Fi first"), 2500) return end
      ui.toast(trf("Loading %s…", e.name), 20000)
      store.get_edition(e.id, function(ok, err)
        if not ok then ui.toast(trf("Not loaded: %s", err or "?"), 4000) return end
        ui.toast(trf("%s is ready", e.name))
        if not used(e) then use(e) else refresh() end
        if first then leave() end
      end)
    end, long = have and function(_, r)
      ui.menu{ anchor = r, items = { { label = trf("Remove %s", e.name), danger = true, fn = function() store.remove_edition(e.id); refresh() end } } }
    end or nil }
  end
  local function heading(t) return { title = t, size = 24, bold = true, gray = ui.DARK } end
  items = function()
    local out, mine, rest = {}, {}, {}
    for _, e in ipairs(all) do
      if store.has_edition(e.id) then mine[#mine + 1] = e
      elseif e.language == lang then rest[#rest + 1] = e end
    end
    local function order(a, b)
      local x, y = KNOWN[a.id] and 0 or a.academic and 2 or 1, KNOWN[b.id] and 0 or b.academic and 2 or 1
      if x ~= y then return x < y end
      return a.name < b.name
    end
    if #mine > 0 then
      local at = {}
      for i, l in ipairs((languages_of(mine))) do at[l] = i end
      table.sort(mine, function(a, b) if a.language ~= b.language then return at[a.language] < at[b.language] end return order(a, b) end)
      out[1] = heading(tr("On this reader"))
      for _, e in ipairs(mine) do out[#out + 1] = row(e) end
    end
    if #rest > 0 then
      table.sort(rest, order)
      out[#out + 1] = heading(lang == "Transliteration" and tr("Transliteration") or trf("To download: %s", T.label(lang)))
      for _, e in ipairs(rest) do out[#out + 1] = row(e) end
    end
    if lang ~= "Transliteration" then
      out[#out + 1] = { title = tr("Transliteration"), sub = tr("The Arabic in Latin letters, to read along"), icon = "text", fn = function() lang = "Transliteration"; scr.pager.page = 1; refresh() end }
    end
    return out
  end
  local actions = { { label = tr("Language"), fn = function()
    choose_language(all, lang, function(id) lang = id; scr.pager.page = 1; refresh() end, "Transliteration") end } }
  if first then actions[#actions + 1] = { label = tr("Arabic only"), fn = function() store.state.mode = "arabic"; store.state.arabic_only = true; store.save(); leave() end } end
  scr = ui.list_screen{ title = first and tr("Which translation?") or tr("Translations"),
    subtitle = first and tr("It is shown under each verse and stays on the reader") or tr("Up to three under each verse; hold one to remove it"),
    items = items(), item_h = 104, actions = actions, on_back = leave }
end

--- The first time: ask which translation to load, in the reader's language.
-- the translation loaded by itself on the first start, per language (else the
-- first of that language that is not an academic one)
local DEFAULT = { English = "eng-ummmuhammad", German = "deu-asfbubenheimand", French = "fra-muhammadhamidul",
                  Russian = "rus-elmirkuliev", Indonesian = "ind-indonesianislam", Urdu = "urd-fatehmuhammadja",
                  Turkish = "tur-diyanetisleri", ["Chinese(simplified)"] = "zho-majian" }

function R.default_edition()
  local all = store.editions()
  local _, own = languages_of(all, "Transliteration")
  local lang = own or "English"
  if DEFAULT[lang] and all[DEFAULT[lang]] then return all[DEFAULT[lang]] end
  local pick
  for _, e in ipairs(all) do
    if e.language == lang and not e.academic and (not pick or e.name < pick.name) then pick = e end
  end
  return pick
end

--- Until a translation is chosen (or "Arabic only"): the translation in the
--- reader's language is loaded by itself (1.2; 1.1 asked once, and leaving
--- that screen left the app without any translation for good).
function R.first_time(after)
  local st = store.state
  if #st.translations > 0 or st.arabic_only then return end
  if gx.i18n.code == "ar" then st.mode = "arabic"; st.arabic_only = true; store.save() return end
  local e = R.default_edition()
  if e and store.has_edition(e.id) then
    st.translations = { e.id }
    store.save()
    if after then after() end
    return
  end
  if e and gx.net.online() then
    local name = KNOWN[e.id] or e.name
    ui.toast(trf("Loading a translation in your language: %s…", name), 30000)
    store.get_edition(e.id, function(ok)
      if ok and #st.translations == 0 then
        st.translations = { e.id }
        if st.mode == "arabic" then st.mode = "translation" end
        store.save()
        ui.toast(trf("%s is ready. Others: Settings > Text > Translations.", name), 4500)
        if after then after() end
      elseif not ok then
        R.translations_screen(after, true)
      end
    end)
    return
  end
  R.translations_screen(after, true)
end

function R.text_settings(after)
  local c = store.state
  local scr
  local items
  local function set(k, v) c[k] = v; store.save(); scr:set_items(items()); scr:redraw("text") end
  local MODES = { translation = tr("Verse by verse with translation"), arabic = tr("Verse by verse, Arabic only"), mushaf = tr("Flowing, like the mushaf") }
  items = function()
    return {
      { title = tr("Layout"), right = MODES[c.mode], fn = function()
        ui.choose{ title = tr("Layout"), options = { { id = "translation", label = MODES.translation }, { id = "arabic", label = MODES.arabic }, { id = "mushaf", label = MODES.mushaf } },
          selected = c.mode, on_choose = function(id) set("mode", id) end } end },
      { title = tr("Text size"), right = tostring(c.size), fn = function()
        local o = {}
        for _, n in ipairs({ 22, 26, 30, 34, 40, 48 }) do o[#o + 1] = { id = n, label = tostring(n) } end
        ui.choose{ title = tr("Text size"), options = o, selected = c.size, on_choose = function(id) set("size", id) end } end },
      { title = tr("Translations and transliteration"), right = #c.translations > 0 and tostring(#c.translations) or tr("none"), fn = function() R.translations_screen(function() scr:set_items(items()); scr:redraw("text") end) end },
      { title = tr("Tafsir"), right = c.tafsir and store.tafsirs()[c.tafsir] and store.tafsirs()[c.tafsir].name or tr("none"), fn = function() R.choose_tafsir(function() scr:set_items(items()); scr:redraw("text") end) end },
    }
  end
  scr = ui.list_screen{ title = tr("Text"), items = items(), item_h = 116, on_back = function() ui.pop_screen(); if after then after() end end }
end

-- ---------------------------------------------------------------- reading

--- the reading plan moves on when the verses after its place are read through
local function plan_read(first, last)
  local p = store.state.plan
  if p and first <= p.pos + 1 and last > p.pos then p.pos = last; store.save() end
end

function R.open(g, opts)
  opts = opts or {}
  local first, last = stretch(g)
  local st = { first = first, last = last }
  local r
  local function title()
    local s, v1 = store.locate(st.first)
    local _, v2 = store.locate(st.last)
    return store.surah_name(s) .. "  " .. s .. ":" .. v1 .. "–" .. v2
  end
  local function page_of(x)
    for pi, p in ipairs(r.view.pages) do
      for i = p.first, p.last do
        local l = r.view.lines[i]
        if l.block.data == x then return pi end
        for _, it in ipairs(l.items) do if it.data == x then return pi end end
      end
    end
    return 1
  end
  local function verse_here(rr)
    local r = rr or r
    local p = r.view.pages[r.view.page]
    for i = p.first, p.last do
      local l = r.view.lines[i]
      if l.block.data then return l.block.data end
      for _, it in ipairs(l.items) do if it.data then return it.data end end
    end
    return st.first
  end
  local function again() r:set(title(), blocks_of(st), "keep") end
  local function go(to, page, at)
    if to < 1 or to > 6236 then ui.toast(to < 1 and tr("This is the beginning") or tr("The end of the Quran"), 2500) return end
    st.first, st.last = stretch(to)
    st.shown = nil
    r:set(title(), blocks_of(st), page or 1)
    if at then r.view.page = page_of(at); r:redraw("text") end
    store.visit(at or to)
  end
  r = flow.reader{ title = title(), blocks = blocks_of(st), rtl = store.state.mode == "mushaf",
    left = function(rr) local x = verse_here(rr); return trf("Juz %d  ·  page %d", store.part_of("juz", x), store.part_of("page", x)) end,
    on_end = function(d)
      if d > 0 then plan_read(st.first, st.last); go(st.last + 1) else go(st.first - 1, "end") end end,
    on_page = function(p, n) store.state.history[1] = { g = verse_here(), time = gx.time.now() }; if p == n then plan_read(st.first, st.last) end end,
    on_hold = function(it, line) local x = it and it.data or line.block.data; if x then R.verse_menu(x, again) end end,
    on_back = function() store.save() end,
    tools = function()
      return {
        { label = tr("Surahs"), icon = "contents", fn = function() R.surahs(function(x) go(x, 1, x) end) end },
        { label = tr("Text"), icon = "text", fn = function() R.text_settings(function() r.view.rtl = store.state.mode == "mushaf"; again() end) end },
        { label = tr("Tafsir"), icon = "book", fn = function() R.tafsir(verse_here()) end },
        { label = st.hide and tr("Show all") or tr("Memorise"), icon = "target", fn = function()
          st.hide = not st.hide
          st.shown = {}
          if st.hide and store.state.mode == "mushaf" then store.state.mode = "translation" end
          r.view.on_word = st.hide and function(it, line)
            local x = it and it.data or line and line.block.data
            if x and not st.shown[x] then st.shown[x] = true; again() return true end
            return false
          end or nil
          again()
          if st.hide then ui.toast(tr("Recite, then tap a verse to check it."), 3000) end end },
        { label = store.mark(verse_here(), "bookmark") and tr("Marked") or tr("Mark"), icon = store.mark(verse_here(), "bookmark") and "bookmark" or "bookmark_outline", fn = function()
          local x = verse_here()
          local m = store.mark(x, "bookmark")
          store.set_mark(x, "bookmark", not m and "" or nil)
          again() end },
      }
    end }
  if g ~= first then r.view.page = page_of(g); r:redraw("text") end
  store.visit(g)
end

--- pick a surah, or go by juz or page
function R.surahs(go)
  go = go or function(g) R.open(g) end
  local scr
  local tab = "surah"
  local here = store.state.history[1] and store.locate(store.state.history[1].g)
  local function items()
    local out = {}
    if tab == "surah" then
      for _, s in ipairs(store.surahs) do
        out[#out + 1] = { title = s.n .. ".  " .. s.name, sub = s.meaning .. "  ·  " .. trn("%d verse", "%d verses", s.verses), arabic = s.arabic, bold = s.n == here, mem = store.state.memorised[tostring(s.n)], g = s.first, s = s }
      end
    else
      for i, g in ipairs(store.parts[tab]) do
        local s, v = store.locate(g)
        out[#out + 1] = { title = (tab == "juz" and trf("Juz %d", i) or trf("Page %d", i)), sub = store.surahs[s].name .. " " .. s .. ":" .. v, arabic = store.surahs[s].arabic, g = g }
      end
    end
    return out
  end
  local S = gx.screen
  scr = ui.list_screen{ title = tr("Surahs"), items = items(), item_h = 104,
    actions = { { label = tr("Juz"), fn = function() tab = tab == "juz" and "surah" or "juz"; scr.header.actions[1].label = tab == "juz" and tr("Surahs") or tr("Juz"); scr.header.actions[2].label = tr("Page"); scr.pager.page = 1; scr:set_items(items()); scr:redraw("text") end },
                { label = tr("Page"), fn = function()
                  ui.ask_text{ title = tr("Page of the mushaf (1–604)"), done_label = tr("Go"), allow_empty = false, on_done = function(t)
                    local n = tonumber(t)
                    if not n or not store.parts.page[n] then ui.toast(tr("There are 604 pages.")) return end
                    ui.pop_screen(); go(store.parts.page[n]) end } end } },
    draw_item = function(it, x, y, w, h)
      S.fill(x, y, w, h, ui.WHITE)
      local f, fs, fa = ui.font(30, true), ui.font(22), arabic(38)
      S.text(x + 40, y + 16, it.title .. (it.mem and "  ✓" or ""), f)
      S.text(x + 40, y + 60, it.sub, fs, ui.DARK)
      S.text(x + w - 40 - fa:width(it.arabic), y + (h - fa:height()) // 2, it.arabic, fa)
      if it.bold then S.fill(x, y + 10, 8, h - 20, ui.BLACK) end
      S.fill(x + 40, y + h - 1, w - 80, 1, ui.LIGHT)
    end }
  scr.pager.on_item = function(_, it) ui.pop_screen(); go(it.g) end
  function scr.pager:on_long_press(x, y)
    for k = 1, self:per_page() do
      local cx, cy, cw, ch = self:cell(k)
      if y >= cy and y < cy + ch then
        local it = self.items[(self.page - 1) * self:per_page() + k]
        if it and it.s then
          local key = tostring(it.s.n)
          ui.menu{ title = it.s.name, anchor = { x = cx, y = cy, w = cw, h = ch }, items = { { label = it.mem and tr("No longer memorised") or tr("I know it by heart"), fn = function()
            store.state.memorised[key] = not it.mem and gx.time.now() or nil
            store.save(); scr:set_items(items()); scr:redraw("text") end } } }
        end
        return
      end
    end
  end
  if here and here > 1 then scr.pager.page = (here - 1) // scr.pager:per_page() + 1; scr:redraw("text") end
end

return R

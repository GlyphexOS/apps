--[[
Bible: the library - your translations, and every public-domain Bible of
eBible.org to download (the list is bundled: catalog.tsv, and can be
refreshed). Study tools: Strong's dictionaries (Open Scriptures, CC BY-SA)
and cross references (openbible.info, CC BY).
]]

local ui = require("ui")
local store = require("store")
local C = require("core")
local T = require("tongue")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40

local L = {}
local DATA = store.DATA
local EBIBLE = "https://ebible.org/Scriptures/"

-- ---------------------------------------------------------------- the catalog

local function parse_catalog(text)
  local out = {}
  for line in text:gmatch("[^\n]+") do
    if not line:match("^#") then
      local f = store.split(line)
      if f[1] and f[1] ~= "" then
        out[#out + 1] = { id = f[1], language = f[2], title = f[3], ot = tonumber(f[4]) or 0, nt = tonumber(f[5]) or 0,
                          dc = tonumber(f[6]) or 0, format = f[7] or "vpl" }
      end
    end
  end
  return out
end

function L.catalog()
  local t = gx.fs.read("catalog.tsv") or gx.package.read("catalog.tsv") or ""
  return parse_catalog(t)
end

local function contents(e)
  local p = {}
  if e.ot > 0 then p[#p + 1] = e.ot == 39 and tr("Old Testament") or (trf("%s OT books", e.ot)) end
  if e.nt > 0 then p[#p + 1] = e.nt == 27 and tr("New Testament") or (trf("%s NT books", e.nt)) end
  if e.dc > 0 then p[#p + 1] = trf("%s deuterocanonical", e.dc) end
  return table.concat(p, " + ")
end

-- ---------------------------------------------------------------- downloading

--[[ a download with a progress screen; then fn(path) ]]
local function fetch(url, path, title, after)
  local id = C.bc.download(url, path)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = tr("Downloading"), back = false })
  local st = { state = "running", done = 0, size = -1 }
  local Body = ui.class(ui.View)
  function Body:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local f, fb = ui.font(28), ui.font(32, true)
    S.text_wrap(M, self.y + 60, title, fb, W - 2 * M, 3, 6)
    local y = self.y + 200
    S.rrect_outline(M, y, W - 2 * M, 40, 20, 2, ui.BLACK)
    local frac = st.size and st.size > 0 and st.done / st.size or 0
    if frac > 0 then S.rrect(M + 3, y + 3, math.max(34, math.floor((W - 2 * M - 6) * frac)), 34, 17, ui.BLACK) end
    local t = ui.size_text(st.done) .. (st.size and st.size > 0 and (trf(" of %s", ui.size_text(st.size))) or "")
    S.text(M, y + 60, st.state == "importing" and tr("Preparing it…") or t, f, ui.DARK)
    S.text_wrap(M, y + 140, trf("From %s", url:match("^https?://([^/]+)")), ui.font(22), W - 2 * M, 2, 4, ui.GRAY)
  end
  local body = scr:add(Body{ x = 0, y = 112, w = W, h = H - 112 })
  ui.push_screen(scr)
  local t
  t = ui.every(700, function()
    local state, done, size, err = C.bc.status(id)
    st.state, st.done, st.size = state, done or 0, size
    if state == "running" then body:redraw("fast") return end
    ui.cancel(t)
    if state == "failed" then
      ui.pop_screen()
      ui.dialog{ title = tr("Download failed"), text = trf("%s\n\nIs Wi-Fi on?", (err or "?")), buttons = { { label = "OK" } } }
      return
    end
    st.state = "importing"
    body:redraw("text")
    ui.after(50, function()
      local function finish(ok, e2)
        if e2 ~= "keep" then gx.fs.remove(path) end
        ui.pop_screen()
        if not ok then ui.dialog{ title = tr("Could not install it"), text = tostring(e2), buttons = { { label = "OK" } } } end
      end
      -- after(path, finish) may finish later (an import on a worker thread): it returns "async"
      local ok, e2 = after(path, finish)
      if ok ~= "async" then finish(ok, e2) end
    end)
  end)
end

--[[ Import on the library's worker thread, then cb(count) or cb(nil, err).
     A whole Bible takes many seconds on the Kobo: done on the app's own
     thread, it made the app "not responding" and the system stopped it. ]]
local function import_async(kind, src, out, cb)
  local jid = C.bc.import_start(kind, src, out)
  local t
  t = ui.every(400, function()
    local state, n, _, err = C.bc.status(jid)
    if state == "running" then return end
    ui.cancel(t)
    if state == "done" then cb(n) else cb(nil, err) end
  end)
  return "async"
end

function L.install(e, done)
  local zip = DATA .. "/tmp/" .. e.id .. ".zip"
  local url = e.url or EBIBLE .. e.id .. (e.format == "usfm" and "_usfm.zip" or "_vpl.zip")
  fetch(url, zip, e.title .. " (" .. e.language .. ")", function(path, finish)
    local out = DATA .. "/bibles/" .. e.id .. ".txt"
    return import_async(e.format == "usfm" and "usfm" or "vpl", path, out, function(n, err)
      if not n then finish(false, err) return end
      C.forget(e.id)
    local b, i = store.find_installed(e.id)
    if not b then store.installed[#store.installed + 1] = { id = e.id } ; b = store.installed[#store.installed] end
    b.title, b.language, b.format = e.title, e.language, e.format
    local st = gx.fs.stat(out)
    b.size = st and st.size or 0
    store.save_installed()
    C.books_changed()
    if not C.is_pack(e.id) and (store.cfg.translation == "" or C.is_pack(store.cfg.translation) or not store.find_installed(store.cfg.translation)) then store.cfg.translation = e.id; store.save_cfg() end
      ui.toast(trf("%s: %s verses", e.title, n), 2500)
      finish(true)
      if done then done() end
    end)
  end)
end

function L.remove(id)
  C.forget(id)
  gx.fs.remove(DATA .. "/bibles/" .. id .. ".txt")
  local _, i = store.find_installed(id)
  if i then table.remove(store.installed, i) end
  C.books_changed()
  store.save_installed()
  if store.cfg.translation == id then store.cfg.translation = ""; C.current(); store.save_cfg() end
  if store.cfg.parallel == id then store.cfg.parallel = ""; store.cfg.parallel_on = false; store.save_cfg() end
end

-- ---------------------------------------------------------------- screens

function L.browse(done)
  local cat = L.catalog()
  local function languages()
    local seen, o = {}, {}
    for _, e in ipairs(cat) do if not seen[e.language] then seen[e.language] = true; o[#o + 1] = e.language end end
    return T.sort(o)
  end
  -- the reader's language, if eBible.org has a public-domain Bible in it
  local _, own = languages()
  local lang = own or "English"
  local scr
  local function items()
    local out = {}
    for _, e in ipairs(cat) do
      if lang == "*" or e.language == lang then
        local have = store.find_installed(e.id)
        out[#out + 1] = { title = e.title, sub = (lang == "*" and (T.label(e.language) .. "  ·  ") or "") .. contents(e) ..
          (e.format == "usfm" and tr("  ·  Strong's numbers") or ""), right = have and tr("installed") or nil, e = e }
      end
    end
    return out
  end
  scr = ui.list_screen{ title = tr("Get a Bible"), subtitle = own and tr("Public domain translations from eBible.org") or
      trf("None in %s is in the public domain at eBible.org: these are in English", gx.i18n.name), items = items(), item_h = 120,
    actions = { { label = tr("Language"), fn = function()
      local opts, n = { { id = "*", label = tr("All languages"), sub = trn("%d translation", "%d translations", #cat) } }, {}
      for _, e in ipairs(cat) do n[e.language] = (n[e.language] or 0) + 1 end
      for _, l in ipairs((languages())) do
        local label = T.label(l)
        opts[#opts + 1] = { id = l, label = label, sub = (label ~= l and (l .. "  ·  ") or "") .. trn("%d translation", "%d translations", n[l]) }
      end
      ui.choose{ title = tr("Language"), options = opts, selected = lang, on_choose = function(id) lang = id; scr:set_items(items()); scr.pager.page = 1; scr:redraw("text") end }
    end }, { icon = "refresh", fn = function() L.refresh_catalog(function() cat = L.catalog(); scr:set_items(items()); scr:redraw("text") end) end } } }
  scr.pager.on_item = function(_, it)
    local e = it.e
    if store.find_installed(e.id) then ui.toast(tr("Already installed")) return end
    ui.dialog{ title = e.title, text = trf("%s\n%s%s\n\nPublic domain, from eBible.org (%s). About 2–6 MB.", T.label(e.language), contents(e), (e.format == "usfm" and tr("\n\nThis edition has Strong's numbers on its words: tap a word to see the Hebrew or Greek behind it.") or ""), e.id),
      buttons = { { label = tr("Cancel") }, { label = tr("Download"), on_tap = function()
        L.install(e, function() scr:set_items(items()); scr:redraw("text"); if done then done() end end)
      end } } }
  end
end

function L.refresh_catalog(after)
  local path = DATA .. "/tmp/translations.csv"
  fetch(EBIBLE .. "translations.csv", path, tr("The list of translations"), function(p)
    local t = gx.fs.read(p)
    if not t then return false, "empty" end
    -- CSV with quotes: id, language in English, title, books, copyright, downloadable
    local out = { "# from translations.csv" }
    local header
    for line in t:gmatch("[^\r\n]+") do
      local f, i = {}, 1
      while i <= #line do
        if line:sub(i, i) == '"' then
          local j, v = i + 1, {}
          while j <= #line do
            local c = line:sub(j, j)
            if c == '"' and line:sub(j + 1, j + 1) == '"' then v[#v + 1] = '"'; j = j + 2
            elseif c == '"' then break
            else v[#v + 1] = c; j = j + 1 end
          end
          f[#f + 1] = table.concat(v)
          i = j + 2
        else
          local j = line:find(",", i, true) or (#line + 1)
          f[#f + 1] = line:sub(i, j - 1)
          i = j + 1
        end
      end
      if not header then header = {} for k, n in ipairs(f) do header[n] = k end
      else
        local function g(n) return f[header[n] or 0] or "" end
        if g("Copyright"):lower():match("^public domain") and g("downloadable") == "True" then
          out[#out + 1] = table.concat({ g("translationId"), g("languageNameInEnglish"), (g("shortTitle") ~= "" and g("shortTitle") or g("title")),
            g("OTbooks"), g("NTbooks"), g("DCbooks"), g("translationId") == "eng-kjv2006" and "usfm" or "vpl" }, "\t")
        end
      end
    end
    if #out < 5 then return false, tr("the list could not be read") end
    gx.fs.write("catalog.tsv", table.concat(out, "\n") .. "\n")
    ui.toast(trf("%s public-domain translations", (#out - 1)))
    if after then after() end
    return true
  end)
end

function L.study_tools()
  local scr
  local function items()
    local has_x = gx.fs.stat(DATA .. "/study/xrefs.bin")
    local has_s = gx.fs.stat(DATA .. "/study/strongs.tsv")
    return {
      { title = tr("Cross references"), sub = has_x and tr("Installed  ·  openbible.info, CC BY (from the Treasury of Scripture Knowledge)") or
          tr("About 340,000 links between verses, ranked by votes. 2 MB."), check = has_x ~= nil, fn = function()
        if has_x then ui.toast(tr("Installed")) return end
        fetch("https://a.openbible.info/data/cross-references.zip", DATA .. "/tmp/xrefs.zip", tr("Cross references (openbible.info)"), function(p, finish)
          return import_async("xrefs", p, "", function(n, err)
            if not n then finish(false, err) return end
            finish(true)
            ui.toast(trf("%s cross references", n))
            scr:set_items(items()); scr:redraw("text")
          end)
        end)
      end },
      { title = tr("Strong's dictionaries"), sub = has_s and tr("Installed  ·  Open Scriptures, CC BY-SA (Strong, 1890/1894)") or
          tr("Every Hebrew and Greek word of the Bible explained. 3 MB."), check = has_s ~= nil, fn = function()
        if has_s then ui.toast(tr("Installed")) return end
        local base = "https://raw.githubusercontent.com/openscriptures/strongs/master/"
        local g, h = DATA .. "/tmp/greek.js", DATA .. "/tmp/hebrew.js"
        fetch(base .. "greek/strongs-greek-dictionary.js", g, tr("Strong's Greek dictionary"), function()
          ui.after(100, function()
            fetch(base .. "hebrew/strongs-hebrew-dictionary.js", h, tr("Strong's Hebrew dictionary"), function(_, finish)
              return import_async("strongs", g .. "|" .. h, "", function(n, err)
                gx.fs.remove(g)
                if not n then finish(false, err) return end
                finish(true)
                ui.toast(trf("%s entries", n))
                scr:set_items(items()); scr:redraw("text")
              end)
            end)
          end)
          return true, "keep"
        end)
      end },
      { title = tr("King James Version with Strong's numbers"), sub = store.find_installed("eng-kjv2006") and tr("Installed") or
          tr("Tap any word to see its Hebrew or Greek; find every use of a word."), check = store.find_installed("eng-kjv2006") ~= nil,
        fn = function()
          if store.find_installed("eng-kjv2006") then ui.toast(tr("Installed")) return end
          for _, e in ipairs(L.catalog()) do if e.id == "eng-kjv2006" then L.install(e, function() scr:set_items(items()); scr:redraw("text") end) return end end
          L.install({ id = "eng-kjv2006", title = "King James Version", language = "English", format = "usfm", ot = 39, nt = 27, dc = 0 })
        end },
    }
  end
  scr = ui.list_screen{ title = tr("Study tools"), items = items(), item_h = 140 }
end

-- ---------------------------------------------------------------- more scriptures (Apocrypha, Enoch, Book of Mormon, ...)

local PACKS_URL = "https://raw.githubusercontent.com/GlyphexOS/apps/main/data/scriptures/"

local function pack_books(p)
  local n = {}
  for _, code in ipairs(p.books) do n[#n + 1] = C.book_name(code) end
  return table.concat(n, ", ")
end

function L.more_scriptures(done)
  local scr
  local function items()
    local out = {}
    for _, p in ipairs(C.PACKS) do
      local have = store.find_installed(p.id)
      out[#out + 1] = { title = tr(p.title), sub = pack_books(p), right = have and tr("installed") or ui.size_text(p.size), p = p }
    end
    return out
  end
  local function changed() scr:set_items(items()); scr:redraw("text"); if done then done() end end
  scr = ui.list_screen{ title = tr("More scriptures"), subtitle = tr("Books outside most Bibles, in old public-domain English translations"),
    items = items(), item_h = 130,
    actions = { { label = tr("Where they go"), fn = function() L.canon_screen(done) end } } }
  scr.pager.on_item = function(_, it)
    local p = it.p
    local have = store.find_installed(p.id)
    ui.dialog{ title = tr(p.title), text = pack_books(p) .. "\n\n" .. trf("Text from %s.", p.from), buttons = {
      { label = tr("Cancel") },
      have and { label = tr("Remove"), on_tap = function() L.remove(p.id); changed() end } or
      { label = tr("Download"), on_tap = function()
        L.install({ id = p.id, title = p.title, language = "English", format = "vpl", url = PACKS_URL .. p.id .. ".zip" }, changed)
      end } } }
  end
end

--- main books, a section of their own or hidden: for a whole section, or book by book
function L.canon_screen(done)
  local PLACES = { { id = "main", label = tr("Among the main books"), sub = tr("Part of the Bible: turning pages and searching include them") },
                   { id = "own", label = tr("In a section of their own"), sub = tr("Apart from the Bible, one tap away in Books") },
                   { id = "hide", label = tr("Hidden"), sub = tr("Not shown and not searched") } }
  local NAME = { main = tr("Main books"), own = tr("Own section"), hide = tr("Hidden"), mixed = tr("Book by book") }
  local scr
  local function books_of(sec)
    local l = {}
    for _, b in ipairs(C.BOOKS) do if b.testament == sec.id then l[#l + 1] = b end end
    return l
  end
  local function place_of(sec)
    local p
    for _, b in ipairs(books_of(sec)) do
      local q = C.place(b.code)
      if p and q ~= p then return "mixed" end
      p = q
    end
    return p
  end
  local function book_screen(sec, changed)
    local s2
    local function items()
      local out = {}
      for _, b in ipairs(books_of(sec)) do
        out[#out + 1] = { title = b.name, sub = not C.have(b.code) and tr("Not downloaded") or nil, right = NAME[C.place(b.code)], fn = function()
          ui.choose{ title = b.name, options = PLACES, selected = C.place(b.code), on_choose = function(id)
            C.set_place(b.code, id); s2:set_items(items()); s2:redraw("text"); changed() end }
        end }
      end
      return out
    end
    s2 = ui.list_screen{ title = sec.name, items = items(), item_h = 100 }
  end
  local function items()
    local out = {}
    for _, sec in ipairs(C.SECTIONS) do
      if sec.id ~= "O" and sec.id ~= "N" then
        out[#out + 1] = { title = sec.name, sub = sec.sub, right = NAME[place_of(sec)], fn = function()
          local function changed() scr:set_items(items()); scr:redraw("text"); if done then done() end end
          local o = { table.unpack(PLACES) }
          o[#o + 1] = { id = "books", label = tr("Choose for each book…") }
          ui.choose{ title = sec.name, options = o, selected = place_of(sec), on_choose = function(id)
            if id == "books" then book_screen(sec, function() scr:set_items(items()) end)
            else C.set_section_place(sec.id, id); changed() end
          end }
        end }
      end
    end
    return out
  end
  scr = ui.list_screen{ title = tr("Main books and other scriptures"), subtitle = tr("You decide what counts as the Bible"), items = items(), item_h = 130 }
end

function L.screen(done)
  local scr
  local function items()
    local out, langs, at, mine = {}, {}, {}, {}
    for _, b in ipairs(store.installed) do
      if not at[b.language] then at[b.language] = 0; langs[#langs + 1] = b.language end
      mine[#mine + 1] = b
    end
    for i, l in ipairs((T.sort(langs))) do at[l] = i end           -- by language, the reader's own first
    table.sort(mine, function(a, b) if a.language ~= b.language then return at[a.language] < at[b.language] end return a.title < b.title end)
    for _, b in ipairs(mine) do
      if not C.is_pack(b.id) then
      out[#out + 1] = { title = b.title, sub = T.label(b.language) .. "  ·  " .. C.short(b.id) .. "  ·  " .. ui.size_text(b.size or 0) ..
        (b.id == store.cfg.translation and tr("  ·  reading") or ""), check = b.id == store.cfg.translation,
        fn = function() store.cfg.translation = b.id; store.save_cfg(); scr:set_items(items()); scr:redraw("text"); if done then done() end end,
        long = function(_, r)
          ui.menu{ anchor = r, items = { { label = trf("Remove %s", b.title), danger = true, fn = function()
            ui.confirm{ title = trf("Remove %s?", b.title), text = tr("Your highlights and notes stay."), ok = tr("Remove"), on_ok = function()
              L.remove(b.id); scr:set_items(items()); scr:redraw("text") end }
          end } } }
        end }
      end
    end
    out[#out + 1] = { title = tr("Get a Bible…"), sub = tr("Over 100 public-domain translations, many languages"), icon = "download",
      fn = function() L.browse(function() scr:set_items(items()); scr:redraw("text") end) end }
    local n = 0
    for _, p in ipairs(C.PACKS) do if store.find_installed(p.id) then n = n + 1 end end
    out[#out + 1] = { title = tr("More scriptures…"), sub = tr("Apocrypha, Enoch, Jubilees, early Christian writings, Book of Mormon…"), icon = "folder",
      right = n > 0 and trf("%d installed", n) or nil,
      fn = function() L.more_scriptures(function() scr:set_items(items()); if done then done() end end) end }
    out[#out + 1] = { title = tr("Main books and other scriptures…"), sub = tr("Which books count as the Bible, which have a section of their own"), icon = "settings",
      fn = function() L.canon_screen(done) end }
    out[#out + 1] = { title = tr("Study tools…"), sub = tr("Strong's dictionaries, cross references"), icon = "book", fn = L.study_tools }
    return out
  end
  scr = ui.list_screen{ title = tr("Library"), subtitle = tr("Tap to read it; hold to remove"), items = items(), item_h = 120 }
end

return L

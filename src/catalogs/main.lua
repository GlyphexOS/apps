--[[
Catalogs - free books from all over, and from your own server.

  Free libraries  Project Gutenberg, Standard Ebooks, the Internet Archive,
                  Wikisource, Feedbooks, ManyBooks and others in several
                  languages, arXiv for papers
  Your servers    calibre's content server, Calibre-Web, Kavita, Komga, COPS
                  or any other OPDS catalogue, with user name and password
  Downloads       straight into the library, going on in the background
]]

local ui = require("ui")
local flow = require("flow")
local http = require("http")
local json = require("json")
local N = require("net")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40

local state = { servers = {}, folder = "Downloads", hidden = {}, got = {} }
do local t = json.decode(gx.fs.read("state.json") or ""); if type(t) == "table" then for k, v in pairs(t) do state[k] = v end end end
local function save()
  local c = {}
  for k, v in pairs(state) do c[k] = v end
  c.servers = json.array({})
  for i, s in ipairs(state.servers) do c.servers[i] = { title = s.title, url = s.url, user = s.user, password = s.password, type = s.type } end
  gx.fs.write("state.json", json.encode(c))
end

-- the Internet Archive: what libraries scanned, not what anybody uploaded (much of that is not free)
local LIBS = "+AND+NOT+access-restricted-item:true+AND+collection:(americana+OR+toronto+OR+europeanlibraries+OR+gutenberg+OR+library_of_congress+OR+biodiversity+OR+cdl+OR+getty)"

local FREE = {
  { title = "Project Gutenberg", about = tr("75,000 free books, mostly English classics"), url = "https://www.gutenberg.org/ebooks.opds/", search = "https://www.gutenberg.org/ebooks/search.opds/?query={searchTerms}" },
  { title = "Standard Ebooks", about = tr("Classics, carefully typeset and proofread"), kind = "standard", url = "https://standardebooks.org/ebooks?per-page=24&sort=newest", search = "https://standardebooks.org/ebooks?per-page=24&query={searchTerms}",
    nav = { { tr("Newest"), "https://standardebooks.org/ebooks?per-page=24&sort=newest" }, { tr("Most popular"), "https://standardebooks.org/ebooks?per-page=24&sort=popularity" }, { tr("Fiction"), "https://standardebooks.org/subjects/fiction?per-page=24" }, { tr("Science Fiction"), "https://standardebooks.org/subjects/science-fiction?per-page=24" },
      { tr("Fantasy"), "https://standardebooks.org/subjects/fantasy?per-page=24" }, { tr("Mystery"), "https://standardebooks.org/subjects/mystery?per-page=24" }, { tr("Adventure"), "https://standardebooks.org/subjects/adventure?per-page=24" }, { tr("Philosophy"), "https://standardebooks.org/subjects/philosophy?per-page=24" },
      { tr("Poetry"), "https://standardebooks.org/subjects/poetry?per-page=24" }, { tr("Drama"), "https://standardebooks.org/subjects/drama?per-page=24" }, { tr("Short stories"), "https://standardebooks.org/subjects/shorts?per-page=24" }, { tr("Children's"), "https://standardebooks.org/subjects/childrens?per-page=24" } } },
  { title = "Internet Archive", about = tr("Millions of scanned books, also comics and magazines"), kind = "archive", search = "archive:?q=({searchTerms})+AND+mediatype:texts+AND+(format:EPUB+OR+format:PDF)" .. LIBS .. "&page=1",
    nav = { { tr("Most downloaded"), "archive:?q=mediatype:texts+AND+format:EPUB" .. LIBS .. "&page=1" }, { tr("Fiction"), "archive:?q=subject:fiction+AND+mediatype:texts+AND+format:EPUB" .. LIBS .. "&page=1" },
      { tr("History"), "archive:?q=subject:history+AND+mediatype:texts+AND+format:EPUB" .. LIBS .. "&page=1" }, { tr("Comics"), "archive:?q=collection:comics+AND+mediatype:texts+AND+NOT+collection:opensource+AND+NOT+access-restricted-item:true&page=1" },
      { tr("Pulp magazines"), "archive:?q=collection:pulpmagazinearchive+AND+mediatype:texts&page=1" }, { tr("Cookbooks"), "archive:?q=collection:cbk+AND+mediatype:texts&page=1" } } },
  { title = "Wikisource", about = tr("Texts of the Wikimedia library, in your language"), kind = "wikisource", wikisource = true },
  { title = "ManyBooks", about = tr("Free books by genre"), url = "https://manybooks.net/opds" },
  { title = "Unglue.it", about = tr("Books under Creative Commons licences"), url = "https://unglue.it/api/opds/" },
  { title = "arXiv", about = tr("Research papers, as PDF"), kind = "arxiv", search = "https://export.arxiv.org/api/query?search_query=all:{searchTerms}&start=0&max_results=25&sortBy=relevance",
    nav = { { tr("Computer science"), "https://export.arxiv.org/api/query?search_query=cat:cs.*&start=0&max_results=25&sortBy=submittedDate" }, { tr("Physics"), "https://export.arxiv.org/api/query?search_query=cat:physics.*&start=0&max_results=25&sortBy=submittedDate" },
      { tr("Mathematics"), "https://export.arxiv.org/api/query?search_query=cat:math.*&start=0&max_results=25&sortBy=submittedDate" }, { tr("Biology"), "https://export.arxiv.org/api/query?search_query=cat:q-bio.*&start=0&max_results=25&sortBy=submittedDate" },
      { tr("Economics"), "https://export.arxiv.org/api/query?search_query=cat:econ.*&start=0&max_results=25&sortBy=submittedDate" } } },
  { title = "Ebooks libres et gratuits", about = "Français", url = "https://www.ebooksgratuits.com/opds/index.php" },
  { title = "textos.info", about = "Español", url = "https://www.textos.info/catalogo.atom" },
  { title = "Wolne Lektury", about = "Polski", url = "https://wolnelektury.pl/opds/" },
}
local SERVER = {
  { id = "calibre", label = "calibre", sub = tr("In calibre: Connect/share > Start content server"), port = ":8080", path = "/opds" },
  { id = "calibreweb", label = "Calibre-Web", sub = tr("Your Calibre-Web address"), port = ":8083", path = "/opds" },
  { id = "kavita", label = "Kavita", sub = tr("The OPDS address from your Kavita account settings"), port = ":5000", path = "/api/opds/API-KEY" },
  { id = "komga", label = "Komga", sub = tr("Comics and manga server"), port = ":25600", path = "/opds/v1.2/catalog" },
  { id = "cops", label = "COPS", sub = tr("calibre OPDS PHP server"), port = "", path = "/feed.php" },
  { id = "other", label = tr("Another OPDS catalogue"), sub = tr("By its address"), port = "", path = "" },
}

-- ---------------------------------------------------------------- downloads

local active = {}
local redraw_now
local function clean(s) return (tostring(s):gsub("[/\\:%*%?\"<>|%c]", " "):gsub("%s+", " "):gsub("^[%s%.]+", ""):gsub("%s+$", ""):sub(1, 110)) end
local COMIC = { cbz = true, cbr = true }

local function download(src, b, link, done)
  local dir = gx.paths.books .. "/" .. state.folder
  local series = b.title:match("^(.-)%s*[,#]?%s+[Vv]ol[%a%.]*%s*%d+") or b.title:match("^(.-)%s*[,#]?%s+[Cc]h[%a%.]*%s*%d+") or b.title:match("^(.-)%s+#%d+")
  if COMIC[link.format] then dir = gx.paths.books .. "/Manga/" .. clean(series or b.series or b.title) end
  gx.fs.mkdir(dir)
  local name = clean((b.author and b.author ~= "" and not COMIC[link.format] and (b.author:match("^([^,;]+)") .. " - ") or "") .. b.title)
  local path = dir .. "/" .. name .. "." .. (link.format == "kepub" and "kepub.epub" or link.format)
  local job = { title = b.title, path = path, done = 0, total = link.size or 0 }
  active[#active + 1] = job
  local function finish(ok, err)
    for i, j in ipairs(active) do if j == job then table.remove(active, i) break end end
    if ok then
      state.got[link.url] = path
      save()
      gx.books.changed()
      if ui.paused then gx.notify.send{ title = tr("In your library"), body = b.title, action = "app:org.glyphex.catalogs open " .. path }
      else ui.toast(trf("“%s” is in your library", b.title), 3000) end
    else
      if ui.paused then gx.notify.send{ title = tr("Download failed"), body = b.title .. ": " .. (err or "?") } else ui.toast(trf("Not loaded: %s", err or "?"), 4000) end
    end
    if done then done(ok) end
    if redraw_now then redraw_now() end
    if #active == 0 and job.quit then gx.exit() end
  end
  local function start(again)
    job.id = http.save(link.url, path, { max = 1 << 30, headers = N.headers(src, link.url) }, function(p, err)
      if p then
        -- a page instead of a book: a server that says "not found" politely
        local f = io.open(p, "rb")
        local head = f and f:read(600) or ""
        if f then f:close() end
        if (link.format:find("epub") or link.format == "cbz") and head:sub(1, 2) ~= "PK" or link.format == "pdf" and not head:find("%%PDF") then
          gx.fs.remove(p)
          finish(false, tr("the server sent something else"))
        else finish(true) end
      elseif not again and src.user and (err or ""):find("401") and not src.digest then
        -- ask once, to learn how the server wants to be signed in to
        N.get(src, src.url, function() start(true) end)
      else finish(false, err) end
    end, function(d, t) job.done, job.total = d, t > 0 and t or job.total; if redraw_now then redraw_now(true) end end)
  end
  start()
  ui.toast(trf("Loading “%s”", b.title), 2000)
end

-- ---------------------------------------------------------------- covers

local covers, asked = {}, {}
local redraw_timer
local function cover(src, url, w, h, scr)
  if not url then return nil end
  if covers[url .. w] ~= nil then return covers[url .. w] or nil end
  local f = gx.package.cache_dir .. "/covers/" .. N.md5(url)
  if gx.fs.stat(f) then
    local img = gx.image.load(f)
    covers[url .. w] = img and img:fit(w, h) or false
    return covers[url .. w] or nil
  end
  if not asked[url] then
    asked[url] = true
    gx.fs.mkdir(gx.package.cache_dir .. "/covers")
    http.save(url, f, { low = true, max = 6 << 20, headers = N.headers(src, url) }, function(p)
      if p and not redraw_timer then redraw_timer = ui.after(800, function() redraw_timer = nil; if ui.app.root == scr and not ui.paused and not ui.top_overlay() then scr:redraw("text") end end) end
    end)
  end
end

-- ---------------------------------------------------------------- a book

local function in_library(b)
  for _, l in ipairs(b.links) do local p = state.got[l.url]; if p and gx.fs.stat(p) then return p end end
end

local function book_screen(src, b)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = b.title, subtitle = b.author ~= "" and b.author or nil })
  local loading = (b.archive and #b.links == 0) or (b.more and #b.links == 0)
  local Top = ui.class(ui.View)
  local main_btn, other_btn
  local function size(l) return l.size and l.size > 0 and ("  ·  " .. ui.size_text(l.size)) or "" end
  local function upd()
    local have = in_library(b)
    local l = b.links[1]
    main_btn.label = have and tr("Read") or loading and tr("Looking…") or l and (tr("Download") .. "  " .. l.format:upper()) or tr("Nothing to download")
    main_btn.disabled = not have and not l
    other_btn.hidden = #b.links < 2
    for _, j in ipairs(active) do if j.title == b.title then main_btn.label = j.total > 0 and ("%d %%"):format(j.done * 100 // j.total) or ui.size_text(j.done) end end
  end
  function Top:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local img = cover(src, b.big or b.cover, 300, 430, scr) or cover(src, b.cover, 300, 430, scr)
    if img then S.image(img, M, self.y + 20); S.rect(M, self.y + 20, img:width(), img:height(), 2, ui.BLACK)
    else S.rrect_outline(M, self.y + 20, 300, 430, 8, 2, ui.GRAY); S.text_wrap(M + 20, self.y + 60, b.title, ui.font(28, true), 260, 8, 4, ui.DARK) end
    local x, y, w = M + 340, self.y + 20, W - 2 * M - 340
    local n = S.text_wrap(x, y, b.title, ui.font(34, true), w, 3, 2)
    y = y + n * (ui.font(34, true):height() + 2) + 10
    local f = ui.font(26)
    for _, t in ipairs({ b.author or "", (b.year or "") .. (b.language and ((b.year and "  ·  " or "") .. b.language) or ""), b.series or "", src.title }) do if t ~= "" then S.text_ellipsis(x, y, t, f, w, ui.DARK); y = y + 42 end end
    if b.links[1] then S.text_ellipsis(x, y, b.links[1].format:upper() .. size(b.links[1]), f, w, ui.DARK) end
    upd()
  end
  scr:add(Top{ x = 0, y = 112, w = W, h = 470 })
  main_btn = scr:add(ui.Button{ x = M, y = 600, w = 560, h = 92, label = "", style = "filled", font = ui.font(30, true) })
  other_btn = scr:add(ui.Button{ x = M + 580, y = 600, w = W - 2 * M - 580, h = 92, label = tr("Other formats"), style = "outline", font = ui.font(26, true) })
  local function get(l) download(src, b, l, function() if ui.app.root == scr then scr:redraw("text") end end); scr:redraw("text") end
  function main_btn:on_tap()
    local have = in_library(b)
    if have then gx.books.scan(); gx.books.open(have) elseif b.links[1] then get(b.links[1]) end
  end
  function other_btn:on_tap()
    local items = {}
    for _, l in ipairs(b.links) do items[#items + 1] = { title = l.format:upper(), sub = (l.label or "") .. size(l), fn = function() ui.pop_screen(); get(l) end } end
    ui.list_screen{ title = tr("Formats"), items = items, item_h = 104 }
  end
  local function about_blocks()
    local about = {}
    for p in ((b.about or "") .. "\n"):gmatch("([^\n]*)\n") do if p:match("%S") then about[#about + 1] = { text = p, font = gx.font.get(28, false, "Noto Serif"), after = 12, leading = 1.3 } end end
    return about
  end
  local about_view = scr:add(flow.View{ x = 0, y = 700, w = W, h = H - 700, margin = M, blocks = about_blocks() })
  ui.push_screen(scr)
  local function found() loading = false; if ui.app.root == scr then scr:redraw("text") end end
  if b.archive and #b.links == 0 then N.archive_files(src, b, found)
  elseif b.more and #b.links == 0 then
    N.page(src, b.more, function(p)
      for _, e in ipairs(p and p.entries or {}) do
        if e.book and #e.book.links > 0 then
          for _, l in ipairs(e.book.links) do b.links[#b.links + 1] = l end
          b.about, b.big, b.language, b.year = b.about or e.book.about, b.big or e.book.big, b.language or e.book.language, b.year or e.book.year
        end
      end
      b.links = N.sort_links(b.links)
      about_view:set_blocks(about_blocks())
      found() end)
  end
end

-- ---------------------------------------------------------------- a catalogue

local feed_screen
local function search_in(src, page)
  ui.ask_text{ title = trf("Search %s", src.title), done_label = tr("Search"), allow_empty = false, on_done = function(q)
    N.search_url(src, page, q, function(url, err)
      if not url then ui.toast(err, 3000) return end
      feed_screen(src, url, "“" .. q .. "”")
    end) end }
end

feed_screen = function(src, url, title)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local page, items, loading = nil, {}, false
  local header = scr:add(ui.Header{ title = title or src.title, subtitle = tr("Loading…"), actions = {} })
  local pager
  local function load(u)
    if loading then return end
    loading = true
    N.page(src, u, function(p, err, status)
      loading = false
      if not p then
        header.subtitle = trf("Not loaded: %s", err or "?")
        if ui.app.root == scr then scr:redraw("text") end
        if status == 401 and src.own then ui.toast(tr("Set the user name and password: hold the server on the first screen."), 4000) end
        return
      end
      page = p
      for _, e in ipairs(p.entries) do items[#items + 1] = e end
      local only_one = #p.entries == 1 and p.entries[1].book
      header.title = title or p.title or src.title
      header.subtitle = #items == 0 and tr("Nothing here") or src.title ~= header.title and src.title or nil
      header.actions = {}
      if #p.facets > 0 then header.actions[#header.actions + 1] = { label = tr("Filter"), fn = function()
        local l = {}
        for _, f in ipairs(p.facets) do l[#l + 1] = { title = f.title, sub = f.group, check = f.on or nil, fn = function() ui.pop_screen(); feed_screen(src, f.url, f.title) end } end
        ui.list_screen{ title = tr("Filter"), items = l, item_h = 96 } end } end
      if src.search or p.search then header.actions[#header.actions + 1] = { icon = "search", fn = function() search_in(src, page) end } end
      local keep = pager.page
      pager:set_items(items)
      pager.page = keep
      if ui.app.root == scr then scr:redraw("text") end
      if only_one and #items == 1 then ui.after(50, function() if ui.app.root == scr then ui.pop_screen(); book_screen(src, only_one) end end) end
    end)
  end
  pager = scr:add(ui.Pager{ x = 0, y = 112, w = W, h = H - 112, item_h = 144, items = {}, footer = true, draw_item = function(_, e, x, y, w, h)
    S.fill(x, y, w, h, ui.WHITE)
    local b = e.book
    if not b then ui.draw_list_row({ title = e.title, sub = e.sub, icon = "folder", bold = true }, x, y, w, h) return end
    local img = cover(src, b.cover, 88, 126, scr)
    if img then S.image(img, x + M + (88 - img:width()) // 2, y + 8 + (126 - img:height()) // 2) else S.rect(x + M, y + 8, 88, 126, 2, ui.GRAY); ui.draw_icon("book", x + M, y + 8, 88, 126, 44, ui.GRAY) end
    local tx, tw = x + M + 112, w - 2 * M - 112 - 90
    local f, fs = ui.font(28, true), ui.font(22)
    local n = S.text_wrap(tx, y + 12, b.title, f, tw, 2, 0)
    S.text_ellipsis(tx, y + 14 + n * f:height(), (b.author ~= nil and b.author or "") .. (b.year and ("  ·  " .. b.year) or ""), fs, tw, ui.DARK)
    local have = in_library(b)
    local t = have and "✓" or b.links[1] and b.links[1].format:upper() or ""
    S.text(x + w - M - ui.font(20, true):width(t), y + h // 2 - 12, t, ui.font(20, true), ui.DARK)
    S.fill(x + M, y + h - 1, w - 2 * M, 1, ui.LIGHT)
  end })
  pager.on_item = function(_, e) if e.book then book_screen(src, e.book) else feed_screen(src, e.url, e.title) end end
  local flip = pager.flip
  function pager:flip(d)
    flip(self, d)
    if d > 0 and self.page >= self:pages() - 1 and page and page.next and not loading then local nx = page.next; page.next = nil; load(nx) end
  end
  ui.push_screen(scr)
  load(url)
end

local function open_source(src)
  if not gx.net.online() then ui.toast(tr("Wi-Fi is off. Switch it on in the top bar."), 3000) end
  if src.wikisource then
    local lang = state.ws_lang or ({ zh = "zh", ja = "ja" })[gx.i18n.code] or gx.i18n.code
    local s = { title = "Wikisource", kind = "wikisource", search = ("wikisource:?lang=%s&q={searchTerms}"):format(lang) }
    ui.list_screen{ title = "Wikisource", items = { { title = tr("Search"), icon = "search", bold = true, fn = function() search_in(s) end }, { title = tr("Language"), right = lang, icon = "globe", fn = function()
      local o = {}
      for _, l in ipairs({ "en", "de", "fr", "es", "it", "pt", "nl", "pl", "ru", "uk", "cs", "sv", "da", "fi", "el", "tr", "ar", "he", "fa", "hi", "ja", "zh", "ko", "vi", "th", "id", "la" }) do o[#o + 1] = { id = l, label = l .. ".wikisource.org" } end
      ui.choose{ title = tr("Language"), options = o, selected = lang, on_choose = function(id) state.ws_lang = id; save(); ui.pop_screen(); open_source(src) end } end } }, item_h = 110 }
    return
  end
  if src.nav then
    local items = { { title = tr("Search"), icon = "search", bold = true, fn = function() search_in(src) end } }
    for _, n in ipairs(src.nav) do items[#items + 1] = { title = n[1], icon = "folder", fn = function() feed_screen(src, n[2], n[1]) end } end
    ui.list_screen{ title = src.title, subtitle = src.about, items = items, item_h = 100 }
    return
  end
  feed_screen(src, src.url)
end

--- search every free library at once
local function search_all()
  ui.ask_text{ title = tr("Search the free libraries"), done_label = tr("Search"), allow_empty = false, on_done = function(q)
    local results, left = {}, 0
    local scr
    local function items()
      local out = {}
      for _, r in ipairs(results) do
        out[#out + 1] = { title = r.src.title, sub = r.text, icon = r.n and r.n > 0 and "book" or nil, bold = r.n and r.n > 0, right = r.n and r.n > 0 and (r.n .. (r.more and "+" or "")) or nil, fn = function() if r.url and (r.n or 0) > 0 then feed_screen(r.src, r.url, "“" .. q .. "”") end end }
      end
      return out
    end
    local list = {}
    for _, s in ipairs(FREE) do if not s.wikisource and s.kind ~= "arxiv" and not state.hidden[s.title] then list[#list + 1] = s end end
    for _, s in ipairs(state.servers) do list[#list + 1] = s end
    for _, s in ipairs(list) do
      local r = { src = s, text = tr("Searching…") }
      results[#results + 1] = r
      N.search_url(s, nil, q, function(url, err)
        if not url then
          -- the template is on the first page
          N.page(s, s.url, function(p, e) if p and p.search then N.search_url(s, p, q, function(u2, e2) r.go(u2, e2) end) else r.go(nil, e or err) end end)
        else r.go(url) end
      end)
      r.go = function(url, err)
        if not url then r.text = err or "?" if scr and ui.app.root == scr then scr:set_items(items()); scr:redraw("text") end return end
        r.url = url
        N.page(s, url, function(p, e)
          local n, first = 0, {}
          for _, x in ipairs(p and p.entries or {}) do if x.book then n = n + 1; if #first < 3 then first[#first + 1] = x.book.title end end end
          r.n, r.more = p and n or 0, p and p.next ~= nil
          r.text = not p and (e or "?") or n == 0 and tr("Nothing found") or table.concat(first, ", ")
          if scr and ui.app.root == scr then scr:set_items(items()); scr:redraw("text") end
        end)
      end
    end
    scr = ui.list_screen{ title = "“" .. q .. "”", items = items(), item_h = 116 }
  end }
end

-- ---------------------------------------------------------------- servers of your own

local home
local function edit_server(s, new)
  local scr
  local items
  local function upd() if not new then s.digest = nil; save() end scr:set_items(items()); scr:redraw("text") end
  items = function()
    return {
      { title = tr("Name"), right = s.title, fn = function() ui.ask_text{ title = tr("Name"), text = s.title or "", done_label = tr("OK"), on_done = function(t) s.title = t; upd() end } end },
      { title = tr("Address"), sub = s.url, fn = function() ui.ask_text{ title = tr("Address"), text = s.url, done_label = tr("OK"), allow_empty = false, on_done = function(t)
        t = t:gsub("%s", "")
        if not t:match("^%a+://") then t = "http://" .. t end
        if not t:match("^%a+://[^/]+/.") then for _, k in ipairs(SERVER) do if k.id == s.type then t = t:gsub("/$", "") .. k.path end end end
        s.url = t; upd() end } end },
      { title = tr("User name"), right = s.user or "", fn = function() ui.ask_text{ title = tr("User name"), text = s.user or "", done_label = tr("OK"), allow_empty = true, on_done = function(t) s.user = t ~= "" and t or nil; upd() end } end },
      { title = tr("Password"), right = s.password and "••••" or "", fn = function() ui.ask_secret{ title = tr("Password"), kind = "password", on_done = function(t) s.password = t; upd() end } end },
      { title = tr("Try it"), icon = "check_circle", fn = function()
        ui.toast(tr("Connecting…"), 2000)
        N.page(s, s.url, function(p, err)
          ui.dialog{ title = p and tr("It works") or tr("No connection"), text = p and (p.title or s.title) or trf("%s\n\nThe reader and the computer must be on the same Wi-Fi. Does the address open in a browser?", err or "?"), buttons = { { label = tr("OK") } } } end) end },
      not new and { title = tr("Remove this server"), icon = "trash", fn = function() for i, x in ipairs(state.servers) do if x == s then table.remove(state.servers, i) end end save(); ui.pop_screen(); home.rebuild(); home:redraw("text") end } or nil,
    }
  end
  scr = ui.list_screen{ title = new and tr("New server") or s.title, items = items(), item_h = 112, actions = { { label = tr("Done"), filled = true, fn = function()
    if new then state.servers[#state.servers + 1] = s end
    save(); ui.pop_screen(); home.rebuild(); home:redraw("text") end } } }
end
local function add_server()
  local items = {}
  for _, k in ipairs(SERVER) do
    items[#items + 1] = { title = k.label, sub = k.sub, icon = k.id == "other" and "globe" or "computer", fn = function()
      ui.pop_screen()
      local ip = ((gx.wifi.status() or {}).ip or ""):match("^(%d+%.%d+%.%d+%.)") or "192.168.1."
      ui.ask_text{ title = k.label, text = "http://" .. ip .. (k.id ~= "other" and ("2" .. k.port .. k.path) or ""), placeholder = "http://192.168.1.2:8080/opds", done_label = tr("Next"), allow_empty = false, on_done = function(t)
        t = t:gsub("%s", "")
        if not t:match("^%a+://") then t = "http://" .. t end
        edit_server({ title = k.id ~= "other" and k.label or t:match("//([^/:]+)"), url = t, type = k.id, own = true }, true) end } end }
  end
  ui.list_screen{ title = tr("Which kind of server?"), items = items, item_h = 110 }
end

-- ---------------------------------------------------------------- home

home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
local function settings()
  local scr
  local items
  items = function()
    local out = { { title = tr("Folder for books"), sub = tr("Comics go to Manga, in a folder of their series"), right = "Books/" .. state.folder, icon = "folder", fn = function()
      ui.ask_text{ title = tr("Folder inside Books"), text = state.folder, done_label = tr("Save"), allow_empty = false, on_done = function(t) state.folder = clean(t); save(); scr:set_items(items()); scr:redraw("text") end } end } }
    for _, s in ipairs(FREE) do out[#out + 1] = { title = s.title, sub = s.about, check = not state.hidden[s.title], fn = function() state.hidden[s.title] = not state.hidden[s.title] or nil; save(); scr:set_items(items()); scr:redraw("text") end } end
    return out
  end
  scr = ui.list_screen{ title = tr("Settings"), subtitle = tr("The libraries on the first screen"), items = items(), item_h = 104, on_back = function() ui.pop_screen(); home.rebuild(); home:redraw("text") end }
end
home:add(ui.Header{ title = tr("Catalogs"), back = false, actions = { { icon = "search", fn = search_all }, { icon = "plus", fn = add_server }, { icon = "settings", fn = settings } } })
local pager = home:add(ui.Pager{ x = 0, y = 112, w = W, h = H - 112, item_h = 104, items = {}, footer = true, draw_item = function(_, it, x, y, w, h)
  if it.head then
    S.fill(x, y, w, h, ui.WHITE)
    local f = ui.font(20, true)
    S.text(x + M, y + h - f:height() - 12, it.head:upper(), f, ui.DARK)
    S.fill(x + M, y + h - 2, w - 2 * M, 2, ui.BLACK)
  else ui.draw_list_row(it, x, y, w, h) end end })
function home.rebuild()
  local rows = {}
  if #active > 0 then
    rows[#rows + 1] = { head = tr("Loading") }
    for _, j in ipairs(active) do rows[#rows + 1] = { title = j.title, sub = ui.size_text(j.done) .. (j.total > 0 and (" / " .. ui.size_text(j.total)) or ""), icon = "download", right = j.total > 0 and (j.done * 100 // j.total .. " %") or nil } end
  end
  rows[#rows + 1] = { head = tr("Your servers") }
  for _, s in ipairs(state.servers) do s.own = true; rows[#rows + 1] = { title = s.title, sub = s.url, icon = "computer", fn = function() open_source(s) end, long = function() edit_server(s) end } end
  if #state.servers == 0 then rows[#rows + 1] = { title = tr("Add your calibre, Komga or Kavita"), sub = tr("Or any other catalogue with OPDS"), icon = "plus", fn = add_server } end
  rows[#rows + 1] = { head = tr("Free libraries") }
  for _, s in ipairs(FREE) do if not state.hidden[s.title] then rows[#rows + 1] = { title = s.title, sub = s.about, icon = "book", fn = function() open_source(s) end } end end
  pager:set_items(rows)
end
pager.on_item = function(_, it) if it.fn then it.fn() end end
function pager:on_long_press(x, y)
  for k = 1, self:per_page() do
    local cx, cy, cw, ch = self:cell(k)
    if y >= cy and y < cy + ch then local it = self.items[(self.page - 1) * self:per_page() + k]; if it and it.long then it.long() end return end
  end
end
local last_draw = 0
redraw_now = function(progress)
  if ui.paused or ui.top_overlay() then return end
  if progress and gx.uptime() - last_draw < 2500 then return end
  last_draw = gx.uptime()
  if ui.screen_depth() == 0 then home.rebuild(); home:redraw("text") elseif ui.app.root.draw then ui.app.root:redraw("text") end
end

local function open_arg(a)
  local p = a and a:match("^open (.+)$")
  if p and gx.fs.stat(p) then gx.books.scan(); gx.books.open(p) end
end
home.rebuild()
ui.set_root(home)
open_arg(gx.package.arg)
-- downloads go on when the app is closed
function ui.on_exit()
  if #active > 0 then for _, j in ipairs(active) do j.quit = true end if gx.system.background() then return false end end
end
ui.run{ on_resume = function(ev)
  for _, j in ipairs(active) do j.quit = nil end
  open_arg(ev.result and ev.result:match("^launch:(.*)$"))
  home.rebuild()
  if ui.screen_depth() == 0 then home:redraw("text") end
end }

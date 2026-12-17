--[[
Manga Downloads - manga and webtoons into the library, made for this screen.

  Sources    none are preset: the sites of the extension repositories you add
             (the addresses Mihon and its forks use); or your own in Lua
  Downloads  one chapter, the next ten, a range or all of them, in a queue that
             goes on in the background; followed series are looked after
  Pages      what Kindle Comic Converter does on a computer is done here:
             margins and page numbers cropped, double pages split, long strips
             cut, scaled to 1072 x 1448, gray, as CBZ or EPUB; all of it yours
             to set
]]

local ui = require("ui")
local flow = require("flow")
local http = require("http")
local Src = require("sources")
local Q = require("store")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 30
local st, opt = Q.state, Q.state.opt

-- ---------------------------------------------------------------- covers

local covers, asked = {}, {}
local redraw_timer
local function md(s) local h = 5381; for i = 1, #s do h = (h * 33 + s:byte(i)) & 0xFFFFFFFFFFFF end return ("%012x"):format(h) end
local function cover(src, m, w, h, scr)
  if not m.cover then return nil end
  local k = m.cover .. w
  if covers[k] ~= nil then return covers[k] or nil end
  local f = gx.package.cache_dir .. "/covers/" .. md(m.cover)
  if gx.fs.stat(f) then local i = gx.image.load(f); covers[k] = i and i:cover(w, h) or false; return covers[k] or nil end
  if not asked[m.cover] and gx.net.online() then
    asked[m.cover] = true
    gx.fs.mkdir(gx.package.cache_dir .. "/covers")
    http.save(m.cover, f, { low = true, max = 8 << 20, headers = { Referer = src and src.url and src.url .. "/" or nil } }, function(p)
      if p and not redraw_timer then redraw_timer = ui.after(700, function() redraw_timer = nil; if ui.app.root == scr and not ui.paused and not ui.top_overlay() then scr:redraw("text") end end) end
    end)
  end
end
local function draw_cell(scr, src, m, sub, x, y, w, h, badge)
  S.fill(x, y, w, h, ui.WHITE)
  local cw, ch = w - 24, h - 88
  local img = cover(src, m, cw, ch, scr)
  if img then S.image(img, x + 12, y + 8)
  else S.fill(x + 12, y + 8, cw, ch, ui.LIGHT); S.text_wrap(x + 24, y + 30, m.title, ui.font(24, true), cw - 24, 6, 2, ui.DARK) end
  S.rect(x + 12, y + 8, cw, ch, 2, ui.BLACK)
  if badge then
    local f = ui.font(22, true)
    local bw = math.max(44, f:width(badge) + 20)
    S.rrect(x + 12 + cw - bw - 6, y + 14, bw, 40, 12, ui.BLACK)
    S.text(x + 12 + cw - bw - 6 + (bw - f:width(badge)) // 2, y + 14 + (40 - f:height()) // 2, badge, f, ui.WHITE)
  end
  S.text_ellipsis(x + 12, y + ch + 14, m.title, ui.font(22, true), cw)
  S.text_ellipsis(x + 12, y + ch + 46, sub or "", ui.font(20), cw, ui.DARK)
end

-- ---------------------------------------------------------------- a series

local function loading_screen(title)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = title })
  scr:add(ui.Label{ x = 60, y = 320, w = W - 120, h = 200, lines = 4, text = tr("Loading…"), font = ui.font(30), gray = ui.DARK, align = "center" })
  ui.push_screen(scr)
  return scr
end
local function failed(title, err)
  ui.dialog{ title = title, text = trf("Not loaded: %s", err or "?") .. (gx.net.online() and "" or ("\n\n" .. tr("Wi-Fi is off."))), buttons = { { label = tr("OK") } } }
end

local function queued_toast(n) ui.toast(gx.net.online() and trn("%d download added", "%d downloads added", n) or tr("Added. It starts when Wi-Fi is on."), 2500) end

local function choose_chapters(src, m, list)
  local picked = {}
  local scr
  local n = 0
  local function items()
    local out = {}
    for _, c in ipairs(list) do out[#out + 1] = { title = c.name, sub = (c.group and (c.group .. "  ·  ") or "") .. (Q.have(src.id, c) and tr("in the library") or ""), check = picked[c] == true, fn = function()
      picked[c] = not picked[c] or nil
      n = n + (picked[c] and 1 or -1)
      scr.header.title = n > 0 and trn("%d chapter", "%d chapters", n) or tr("Choose chapters")
      scr:set_items(items()); scr:redraw("text") end } end
    return out
  end
  scr = ui.list_screen{ title = tr("Choose chapters"), items = items(), item_h = 96, actions = { { label = tr("Download"), filled = true, fn = function()
    local l = {}
    for c in pairs(picked) do l[#l + 1] = c end
    if #l == 0 then return end
    ui.pop_screen()
    queued_toast(Q.add(src, m, l)) end } } }
end

local function ask_range(src, m, list)
  ui.ask_text{ title = tr("From chapter – to chapter"), placeholder = "1-20", done_label = tr("Download"), allow_empty = false, on_done = function(t)
    local a, b = t:match("(%d+%.?%d*)%s*[%-–%s]+%s*(%d+%.?%d*)")
    a, b = tonumber(a or t:match("%d+%.?%d*")), tonumber(b)
    if not a then ui.toast(tr("For example 1-20")) return end
    b = b or a
    local l = {}
    for _, c in ipairs(list) do if c.number and c.number >= a and c.number <= b then l[#l + 1] = c end end
    if #l == 0 then ui.toast(tr("No such chapters")) return end
    queued_toast(Q.add(src, m, l)) end }
end

local function open_manga(src, m, follow)
  local wait = loading_screen(m.title)
  Src.ready(src, function(s, err)
    if not s then if ui.app.root == wait then ui.pop_screen(); failed(m.title, err) end return end
    s:details(m, function(d, e)
      if ui.app.root ~= wait then return end
      ui.pop_screen()
      if not d then failed(m.title, e) return end
      m = d
      m.chapters = m.chapters or {}
      if follow then follow.new = nil; follow.known = follow.known or {}; local k = {}; for _, x in ipairs(follow.known) do k[x] = true end; for _, c in ipairs(m.chapters) do if not k[c.id] then follow.known[#follow.known + 1] = c.id end end; Q.save() end
      local all = Q.pick_versions(m.chapters)
      table.sort(all, function(a, b) return (a.number or -1) > (b.number or -1) end)
      local newest = opt.sort_new
      local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
      scr:add(ui.Header{ title = m.title, subtitle = s.name .. (m.author and m.author ~= "" and ("  ·  " .. m.author) or "") })
      local Top = ui.class(ui.View)
      function Top:draw_self()
        S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
        local img = cover(s, m, 210, 300, scr)
        if img then S.image(img, M, self.y + 16) else S.fill(M, self.y + 16, 210, 300, ui.LIGHT) end
        S.rect(M, self.y + 16, 210, 300, 2, ui.BLACK)
        local x, w = M + 236, W - 2 * M - 236
        local state = ({ ongoing = tr("Still coming out"), finished = tr("Finished"), hiatus = tr("On hiatus"), cancelled = tr("Cancelled") })[m.status]
        S.text_ellipsis(x, self.y + 16, trn("%d chapter", "%d chapters", #all) .. (state and ("  ·  " .. state) or ""), ui.font(26, true), w)
        S.text_ellipsis(x, self.y + 54, table.concat(m.genres or {}, ", "), ui.font(22), w, ui.DARK)
        S.text_wrap(x, self.y + 92, flow.plain(m.about or ""), gx.font.get(24, false, "Noto Serif"), w, 6, 2)
      end
      local top = scr:add(Top{ x = 0, y = 112, w = W, h = 330 })
      function top:on_tap() if m.about then flow.screen{ title = m.title, blocks = flow.html((m.about or ""):gsub("\n", "<br>"), { size = 30 }) } end end
      local bw = (W - 2 * M - 32) // 3
      local function btn(i, label, style, fn) local b = scr:add(ui.Button{ x = M + (i - 1) * (bw + 16), y = 448, w = bw, h = 84, label = label, style = style, font = ui.font(26, true) }); b.on_tap = fn; return b end
      local pager, rebuild
      btn(1, tr("Download…"), "filled", function(b)
        local todo = {}
        for i = #all, 1, -1 do if not Q.have(s.id, all[i]) and not Q.in_queue(s.id, all[i]) then todo[#todo + 1] = all[i] end end          -- oldest first
        if #all == 0 then ui.toast(m.elsewhere and tr("The chapters are on the publisher's own site only.") or tr("No chapters here.")) return end
        local function first(n) local l = {}; for i = 1, math.min(n, #todo) do l[i] = todo[i] end queued_toast(Q.add(s, m, l)); rebuild(); scr:redraw("text") end
        local it = {}
        if #todo > 0 then it[#it + 1] = { label = trf("The next one (%s)", Q.file_name(m, todo[1])), fn = function() first(1) end } end
        for _, n in ipairs({ 5, 10, 25 }) do if #todo > n then it[#it + 1] = { label = trn("The next %d", "The next %d", n), fn = function() first(n) end } end end
        if #todo > 1 then it[#it + 1] = { label = trf("Everything not here yet (%d)", #todo), fn = function()
          if #todo > 50 then ui.confirm{ title = trf("Download %d chapters?", #todo), text = tr("That takes a while and some of the card. It goes on in the background."), ok = tr("Download"), on_ok = function() first(#todo) end } else first(#todo) end end } end
        it[#it + 1] = { label = tr("From … to …"), fn = function() ask_range(s, m, all) end }
        it[#it + 1] = { label = tr("Choose…"), fn = function() choose_chapters(s, m, m.chapters) end }
        ui.menu{ title = tr("Download"), anchor = { x = b.x, y = b.y, w = b.w, h = b.h }, items = it }
      end)
      local fbtn
      fbtn = btn(2, "", "outline", function()
        if Q.followed(s.id, m) then
          local f = Q.followed(s.id, m)
          ui.menu{ title = m.title, anchor = { x = fbtn.x, y = fbtn.y, w = fbtn.w, h = fbtn.h }, items = {
            { label = f.auto and tr("Don't download new chapters by itself") or tr("Download new chapters by itself"), fn = function() f.auto = not f.auto or nil; Q.save(); ui.toast(f.auto and tr("New chapters are downloaded when they come out.") or tr("Off")) end },
            { label = tr("Stop following"), fn = function() Q.follow(s, m); rebuild(); scr:redraw("text") end } } }
        else Q.follow(s, m); ui.toast(tr("Followed: you are told about new chapters."), 2500); rebuild(); scr:redraw("text") end end)
      btn(3, tr("Order"), "outline", function() opt.sort_new = not opt.sort_new; newest = opt.sort_new; Q.save(); pager.page = 1; rebuild(); scr:redraw("text") end)
      pager = scr:add(ui.Pager{ x = 0, y = 548, w = W, h = H - 548, item_h = 84, items = {}, footer = true, draw_item = function(_, c, x, y, w, h)
        S.fill(x, y, w, h, ui.WHITE)
        local have, q = Q.have(s.id, c), Q.in_queue(s.id, c)
        local f, fs = ui.font(27, have ~= nil), ui.font(20)
        S.text_ellipsis(x + M + 10, y + 12, c.name, f, w - 2 * M - 100)
        S.text_ellipsis(x + M + 10, y + 48, table.concat({ c.group or nil, c.time and require("dates").text(gx.time.localtime(c.time), "medium") or nil }, "  ·  "), fs, w - 2 * M - 100, ui.DARK)
        ui.draw_icon(have and "check" or q and "clock" or "download", x + w - M - 60, y + 14, 56, 56, 40, have and ui.BLACK or ui.DARK)
        S.fill(x + M, y + h - 1, w - 2 * M, 1, ui.LIGHT)
      end })
      pager.on_item = function(_, c)
        local p = Q.have(s.id, c)
        if p then
          ui.menu{ title = c.name, items = { { label = tr("Read"), fn = function() gx.books.scan(); gx.books.open(p) end }, { label = tr("Download again"), fn = function() queued_toast(Q.add(s, m, { c })); scr:redraw("text") end },
            { label = tr("Delete the file"), danger = true, fn = function() gx.fs.remove(p); st.got[Q.key(s.id, c)] = nil; Q.save(); gx.books.changed(); scr:redraw("text") end } } }
        elseif Q.in_queue(s.id, c) then ui.toast(tr("Already in the queue"))
        else queued_toast(Q.add(s, m, { c })); scr:redraw("text") end
      end
      rebuild = function()
        fbtn.label = Q.followed(s.id, m) and tr("Following") or tr("Follow")
        fbtn.style = Q.followed(s.id, m) and "filled" or "outline"
        local l = {}
        for i = 1, #all do l[i] = newest and all[i] or all[#all + 1 - i] end
        local p = pager.page
        pager:set_items(l)
        pager.page = math.min(p or 1, pager:pages())
      end
      rebuild()
      scr.is_manga = true
      ui.push_screen(scr)
    end)
  end)
end

-- ---------------------------------------------------------------- browsing a source

local function grid(title, src, load)
  local items, pageno, more, busy = {}, 0, true, false
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local header = scr:add(ui.Header{ title = title, subtitle = tr("Loading…") })
  local pager
  local function next_page()
    if not more or busy then return end
    busy = true
    pageno = pageno + 1
    load(pageno, function(list, has)
      busy = false
      if not list then more = false; header.subtitle = trf("Not loaded: %s", has or "?")
      else
        for _, m in ipairs(list) do items[#items + 1] = m end
        more = has == true
        header.subtitle = #items == 0 and tr("Nothing found") or src and src.name ~= title and src.name or nil
        local keep = pager.page
        pager:set_items(items)
        pager.page = keep
      end
      if ui.app.root == scr then scr:redraw("text") end
    end)
  end
  pager = scr:add(ui.Pager{ x = M - 12, y = 112, w = W - 2 * M + 24, h = H - 112, cols = 4, item_h = (H - 112 - 92) // 3, items = {}, footer = true,
    draw_item = function(_, m, x, y, w, h) draw_cell(scr, m.src or src, m, m.src and m.src.name or m.author, x, y, w, h, Q.followed((m.src or src).id, m) and "✓" or nil) end })
  pager.on_item = function(_, m) open_manga(m.src or src, m) end
  local flip = pager.flip
  function pager:flip(d) flip(self, d); if d > 0 and self.page >= self:pages() - 1 then next_page() end end
  ui.push_screen(scr)
  next_page()
end

local function open_source(src)
  local function with(fn) Src.ready(src, function(s, err) if s then fn(s) else failed(src.name, err) end end) end
  ui.list_screen{ title = src.name, subtitle = src.about or (src.url and src.url:match("//(.+)")), item_h = 104, items = {
    { title = tr("Popular"), icon = "star", bold = true, fn = function() with(function(s) grid(tr("Popular"), s, function(p, cb) s:list("popular", p, cb) end) end) end },
    { title = tr("New chapters"), icon = "clock", bold = true, fn = function() with(function(s) grid(tr("New chapters"), s, function(p, cb) s:list("latest", p, cb) end) end) end },
    { title = tr("Search"), icon = "search", bold = true, fn = function() ui.ask_text{ title = trf("Search %s", src.name), done_label = tr("Search"), allow_empty = false, on_done = function(q)
      with(function(s) grid("“" .. q .. "”", s, function(p, cb) s:search(q, p, cb) end) end) end } end },
    src == Src.Dex and { title = tr("Languages"), right = table.concat(opt.langs, ", "), icon = "globe", fn = function() ui.pop_screen(); src.choose_langs() end } or
      { title = tr("Made with"), right = src.engine or tr("found out when first opened"), icon = "info", fn = function() if not src.own then src.engine = nil; Q.save(); ui.toast(tr("It is found out again the next time.")) end end },
  } }
end

local LANG = { en = "English", de = "Deutsch", fr = "Français", es = "Español", ["es-la"] = "Español (LATAM)", it = "Italiano", ["pt-br"] = "Português (Brasil)", pt = "Português", nl = "Nederlands", pl = "Polski", ru = "Русский", uk = "Українська", tr = "Türkçe", ar = "العربية",
  he = "עברית", fa = "فارسی", hi = "हिन्दी", id = "Bahasa Indonesia", vi = "Tiếng Việt", th = "ไทย", ja = "日本語", ko = "한국어", zh = "中文", ["zh-hk"] = "中文 (香港)", all = tr("Several languages"), cs = "Čeština", ro = "Română", hu = "Magyar", el = "Ελλάδα", bg = "Български", sv = "Svenska", da = "Dansk", fi = "Suomi", no = "Norsk", ca = "Català", ms = "Melayu", mn = "Монгол", ["pt-BR"] = "Português (Brasil)", ["es-419"] = "Español (LATAM)", ["zh-Hans"] = "中文 (简体)", ["zh-Hant"] = "中文 (繁體)" }
function Src.Dex.choose_langs()
  local scr
  local function has(l) for i, x in ipairs(opt.langs) do if x == l then return i end end end
  local function items()
    local out = {}
    for _, l in ipairs({ "en", "de", "fr", "es", "es-la", "it", "pt", "pt-br", "nl", "pl", "cs", "ro", "hu", "el", "bg", "sv", "da", "fi", "no", "ca", "ru", "uk", "tr", "ar", "he", "fa", "hi", "id", "ms", "vi", "th", "mn", "ja", "ko", "zh", "zh-hk" }) do
      out[#out + 1] = { title = LANG[l] or l, check = has(l) ~= nil, fn = function() local i = has(l); if i then table.remove(opt.langs, i) else opt.langs[#opt.langs + 1] = l end Q.save(); scr:set_items(items()); scr:redraw("text") end }
    end
    return out
  end
  scr = ui.list_screen{ title = tr("Languages on MangaDex"), items = items(), item_h = 88 }
end

--- one search over all sources that are on
local function search_all(q)
  if #Q.sources() == 0 then ui.toast(tr("Add a source first (Browse)."), 2500) return end
  local function go(text)
    local scr
    local rows = {}
    local function items()
      local out = {}
      for _, r in ipairs(rows) do out[#out + 1] = { title = r.src.name, sub = r.text, right = r.n and r.n > 0 and tostring(r.n) .. (r.more and "+" or "") or nil, bold = (r.n or 0) > 0, fn = function()
        if (r.n or 0) > 0 then grid("“" .. text .. "”", r.s, function(p, cb) if p == 1 then cb(r.list, r.more) else r.s:search(text, p, cb) end end) end end } end
      return out
    end
    for _, s in ipairs(Q.sources()) do
      local r = { src = s, text = tr("Searching…") }
      rows[#rows + 1] = r
      Src.ready(s, function(x, err)
        local function done() if scr and ui.app.root == scr then scr:set_items(items()); scr:redraw("text") end end
        if not x then r.text = err or "?"; r.n = 0; done() return end
        r.s = x
        x:search(text, 1, function(l, more)
          r.list, r.more, r.n = l, more == true, l and #l or 0
          local t = {}
          for i = 1, math.min(3, r.n) do t[i] = l[i].title end
          r.text = not l and (more or "?") or r.n == 0 and tr("Nothing found") or table.concat(t, ", ")
          done()
        end)
      end)
    end
    scr = ui.list_screen{ title = "“" .. text .. "”", items = items(), item_h = 110 }
    if #rows == 1 and q == nil then return end
  end
  if q then go(q) else ui.ask_text{ title = tr("Search all sources"), done_label = tr("Search"), allow_empty = false, on_done = go } end
end

-- ---------------------------------------------------------------- repositories

local indexes = {}
local function repo_sources(repo)
  local function show(ix)
    local lang = gx.i18n.code
    local any = false
    for _, s in ipairs(ix.sources) do if s.lang == lang then any = true break end end
    if not any then lang = "en" end
    local find
    local scr
    local function items()
      local out = {}
      for _, s in ipairs(ix.sources) do
        if (lang == "*" or s.lang == lang) and (opt.adult or not s.nsfw) and (not find or s.name:lower():find(find, 1, true)) then
          out[#out + 1] = { title = s.name, sub = s.url:match("//(.+)") .. (lang == "*" and ("  ·  " .. (LANG[s.lang] or s.lang)) or "") .. (s.nsfw and "  ·  18+" or ""), check = Q.source_on(s) ~= nil, fn = function() Q.toggle_source(s); scr:set_items(items()); scr:redraw("text") end }
        end
      end
      table.sort(out, function(a, b) return a.title:lower() < b.title:lower() end)
      return out
    end
    scr = ui.list_screen{ title = ix.name or repo.name or tr("Sources"), subtitle = tr("Tap to switch a source on"), items = items(), item_h = 100, empty = tr("Nothing here for this language."), actions = {
      { icon = "search", fn = function() ui.ask_text{ title = tr("Name"), done_label = tr("Search"), allow_empty = true, on_done = function(t) find = t ~= "" and t:lower() or nil; if find then lang = "*" end scr.pager.page = 1; scr:set_items(items()); scr:redraw("text") end } end },
      { label = tr("Language"), fn = function()
        local seen, o = {}, { { id = "*", label = tr("All languages") } }
        for _, s in ipairs(ix.sources) do if not seen[s.lang] then seen[s.lang] = true; o[#o + 1] = { id = s.lang, label = LANG[s.lang] or s.lang } end end
        table.sort(o, function(a, b) if (a.id == "*") ~= (b.id == "*") then return a.id == "*" end return a.label < b.label end)
        ui.choose{ title = tr("Language"), options = o, selected = lang, on_choose = function(id) lang = id; scr.pager.page = 1; scr:set_items(items()); scr:redraw("text") end } end } } }
  end
  if indexes[repo.url] then show(indexes[repo.url]) return end
  ui.toast(tr("Loading the list of sources…"), 4000)
  Src.read_repo(repo.url, function(ix, err)
    if not ix then failed(tr("Extension repository"), err) return end
    indexes[repo.url] = ix
    repo.name, repo.count = ix.name or repo.name, #ix.sources
    Q.save()
    show(ix)
  end)
end

local function add_repo(after)
  ui.ask_text{ title = tr("Address of the repository"), placeholder = "https://…/index.min.json", done_label = tr("Add"), allow_empty = false, on_done = function(u)
    ui.toast(tr("Loading the list of sources…"), 4000)
    Src.read_repo(u, function(ix, err)
      if not ix then failed(tr("Extension repository"), err) return end
      local r = { url = ix.url, name = ix.name or ix.url:match("//raw%.githubusercontent%.com/([^/]+)") or ix.url:match("//([^/]+)"), count = #ix.sources }
      for i = #st.repos, 1, -1 do if st.repos[i].url == r.url then table.remove(st.repos, i) end end
      st.repos[#st.repos + 1] = r
      indexes[r.url] = ix
      Q.save()
      if after then after() end
      repo_sources(r)
    end)
  end }
end

-- No site and no repository is preset. This only says where people keep lists of them.
local REPO_LIST = "https://wotaku.wiki/ext/mihon"
local function find_repos()
  local b = { { label = tr("Close") }, { label = tr("Copy the address"), on_tap = function() gx.clipboard.set(REPO_LIST); ui.toast(tr("Copied")) end } }
  if gx.packages.get("org.glyphex.browser") then b[#b + 1] = { label = tr("Open in Browser"), on_tap = function() ui.launch("org.glyphex.browser", REPO_LIST) end } end
  ui.dialog{ title = tr("Where to find repositories"), text = trf("This app comes without sources. The community keeps a list of extension repositories at:\n\n%s\n\nCopy the address of a repository there, then add it here. GlyphexOS has no connection to these sites and does not check them.", REPO_LIST), buttons = b }
end

local function sources_screen()
  local scr
  local items
  local function upd() scr:set_items(items()); if ui.app.root == scr then scr:redraw("text") end end
  items = function()
    local out = {}
    for _, s in ipairs(Q.sources()) do
      out[#out + 1] = { title = s.name, sub = (LANG[s.lang] or s.lang) .. (s.url and ("  ·  " .. s.url:match("//(.+)")) or ""), icon = "book", bold = true, fn = function() open_source(s) end, long = not s.own and function(_, r)
        ui.menu{ title = s.name, anchor = r, items = { { label = tr("Switch this source off"), fn = function()
          if s == Src.Dex then for k = #st.sources, 1, -1 do if Src.is_dex(st.sources[k].url) then table.remove(st.sources, k) end end Q.save() else Q.toggle_source(s) end
          upd() end } } } end or nil }
    end
    for _, r in ipairs(st.repos) do out[#out + 1] = { title = trf("Sources of %s…", r.name), sub = trn("%d source", "%d sources", r.count or 0), icon = "plus", fn = function() repo_sources(r) end, long = function(_, a)
      ui.menu{ title = r.name, anchor = a, items = { { label = tr("Remove this repository"), danger = true, fn = function() for i, x in ipairs(st.repos) do if x == r then table.remove(st.repos, i) end end Q.save(); upd() end } } } end } end
    out[#out + 1] = { title = tr("Add an extension repository…"), sub = tr("The address you use in Mihon or one of its forks"), icon = "globe", fn = function() add_repo(upd) end }
    out[#out + 1] = { title = tr("Where to find repositories"), sub = tr("A list kept by the community"), icon = "search", fn = find_repos }
    out[#out + 1] = { title = tr("How sources work"), icon = "info", fn = function()
      flow.screen{ title = tr("How sources work"), blocks = flow.html(tr("<p>This app comes without sources. Sites come from <b>extension repositories</b>, the same addresses Mihon and its forks use: add one here and switch on the sites you want.</p><p>The extensions themselves are Android programs and do not run on this reader. But most of them cover hundreds of sites made with the same few systems, and this app speaks those. Some sites will not work: those that only let full browsers in, and those that hide their pages on purpose.</p><p>You can write a source yourself in Lua and put it into the folder <i>.local/share/org.glyphex.mangadl/sources</i>.</p><p>GlyphexOS has nothing to do with any site or repository. Load only what you are allowed to, and support the authors: buy what you love.</p>"), { size = 29 }) } end }
    return out
  end
  scr = ui.list_screen{ title = tr("Sources"), subtitle = #Q.sources() > 0 and tr("Hold one to switch it off") or tr("None yet: add an extension repository"), items = items(), item_h = 104, actions = { { icon = "search", fn = function() search_all() end } } }
end

-- ---------------------------------------------------------------- the queue

local function queue_screen()
  local scr
  local items
  items = function()
    local out = {}
    for _, j in ipairs(st.queue) do
      local active = Q.active() == j
      out[#out + 1] = { title = j.manga.title, sub = j.title .. "  ·  " .. (j.state == "failed" and trf("Stopped: %s", j.error or "?") or active and (j.state == "converting" and tr("making the comic") or trf("page %d of %d", j.done or 0, j.total or 0)) or tr("waiting")), right = active and Q.percent(j) .. " %" or nil,
        icon = j.state == "failed" and "close" or active and "download" or "clock", fn = function()
          ui.menu{ title = j.manga.title .. ", " .. j.title, items = { j.state == "failed" and { label = tr("Try again"), fn = function() Q.retry(j) end } or { label = tr("Do this one next"), fn = function()
            for i, x in ipairs(st.queue) do if x == j then table.remove(st.queue, i); table.insert(st.queue, Q.active() and 2 or 1, j) break end end Q.save(); scr:set_items(items()); scr:redraw("text") end },
            { label = tr("Remove"), danger = true, fn = function() Q.cancel(j) end } } } end }
    end
    return out
  end
  scr = ui.list_screen{ title = tr("Downloads"), subtitle = #st.queue > 0 and trn("%d file", "%d files", #st.queue) or nil, items = items(), item_h = 104, empty = tr("Nothing is being downloaded."), actions = {
    { label = st.paused and tr("Go on") or tr("Pause"), fn = function() st.paused = not st.paused or nil; Q.save(); scr.header.actions[1].label = st.paused and tr("Go on") or tr("Pause"); scr:redraw("text"); Q.pump() end },
    { icon = "more", fn = function(r) ui.menu{ anchor = r, items = { { label = tr("Try all failed ones again"), fn = function() for _, j in ipairs(st.queue) do if j.state == "failed" then j.state = nil end end Q.save(); Q.pump(); scr:set_items(items()); scr:redraw("text") end },
      { label = tr("Empty the queue"), danger = true, fn = function() ui.confirm{ title = tr("Empty the queue?"), ok = tr("Empty"), on_ok = function() Q.clear() end } end } } } end } } }
  scr.refresh = function() scr.header.subtitle = #st.queue > 0 and trn("%d file", "%d files", #st.queue) or nil; scr:set_items(items()); scr:redraw("text") end
  scr.is_queue = true
end

-- ---------------------------------------------------------------- settings

local function choose(title, key, options, after)
  return function() ui.choose{ title = title, options = options, selected = opt[key], on_choose = function(id) opt[key] = id; Q.save(); after() end } end
end
local function label_of(options, id) for _, o in ipairs(options) do if o.id == id then return o.label end end return tostring(id) end

local function comic_settings()
  local scr
  local items
  local function upd() scr:set_items(items()); scr:redraw("text") end
  local O = {
    format = { { id = "cbz", label = "CBZ", sub = tr("Best on this reader") }, { id = "epub", label = "EPUB", sub = tr("Fixed layout, for other readers and apps too") } },
    crop = { { id = "none", label = tr("Nothing") }, { id = "margins", label = tr("Margins") }, { id = "numbers", label = tr("Margins and page numbers") } },
    spread = { { id = "split", label = tr("Split"), sub = tr("Two pages, the right one first for manga") }, { id = "rotate", label = tr("Turn"), sub = tr("One page, the reader held sideways") }, { id = "both", label = tr("Turn, then split"), sub = tr("The whole picture first, then its halves") }, { id = "keep", label = tr("Leave as they are") } },
    fit = { { id = "upscale", label = tr("Enlarge to the screen"), sub = tr("Keeps the proportions") }, { id = "stretch", label = tr("Fill the screen"), sub = tr("Stretches a little, at most 6 %") }, { id = "keep", label = tr("Never enlarge"), sub = tr("Small pages stay small; large ones are always shrunk") } },
    panel_gaps = { { id = "leave", label = tr("Leave as they are") }, { id = "rows", label = tr("Close wide gaps between rows") }, { id = "both", label = tr("Close them both ways") } },
    direction = { { id = "auto", label = tr("As the source says"), sub = tr("Right to left for Japanese manga, and when it is not known") }, { id = "rtl", label = tr("Right to left") }, { id = "ltr", label = tr("Left to right") } },
    borders = { { id = "none", label = tr("None") }, { id = "auto", label = tr("In the page's colour") }, { id = "white", label = tr("White") }, { id = "black", label = tr("Black") } },
  }
  local function flag(title, sub, key) return { title = title, sub = sub, check = opt[key], fn = function() opt[key] = not opt[key]; Q.save(); upd() end } end
  items = function()
    local out = {
      { title = tr("File"), right = opt.format:upper(), fn = choose(tr("File"), "format", O.format, upd) },
      { title = tr("Crop"), right = label_of(O.crop, opt.crop), fn = choose(tr("Crop"), "crop", O.crop, upd) },
      { title = tr("How boldly to crop"), right = tostring(opt.crop_power), fn = choose(tr("How boldly to crop"), "crop_power", { { id = 1, label = "1", sub = tr("Only clean paper") }, { id = 2, label = "2", sub = tr("Normal") }, { id = 3, label = "3" }, { id = 4, label = "4" }, { id = 5, label = "5", sub = tr("Also over dirty scans") } }, upd) },
      { title = tr("Double pages"), right = label_of(O.spread, opt.spread), fn = choose(tr("Double pages"), "spread", O.spread, upd) },
      { title = tr("Reading direction"), right = label_of(O.direction, opt.direction), fn = choose(tr("Reading direction"), "direction", O.direction, upd) },
      { title = tr("Size"), right = label_of(O.fit, opt.fit), fn = choose(tr("Size"), "fit", O.fit, upd) },
      { title = tr("Gaps between panels"), right = label_of(O.panel_gaps, opt.panel_gaps), fn = choose(tr("Gaps between panels"), "panel_gaps", O.panel_gaps, upd) },
      flag(tr("Cut long strips into screens"), tr("For webtoons; cut where the picture is calm"), "strips"),
      { title = tr("Gamma"), sub = tr("1.0 leaves the gray tones alone; more is darker"), right = ("%.1f"):format(opt.gamma), fn = function()
        local o = {}
        for g = 5, 25 do o[#o + 1] = { id = g / 10, label = ("%.1f"):format(g / 10) } end
        ui.choose{ title = tr("Gamma"), options = o, selected = opt.gamma, on_choose = function(id) opt.gamma = id; Q.save(); upd() end } end },
      flag(tr("Deepen black and white"), tr("Pale scans get real blacks"), "contrast"),
      flag(tr("Smooth screentones"), tr("Against wavy patterns in dotted areas; a little softer"), "smooth"),
      flag(tr("Sharpen"), nil, "sharpen"),
      { title = tr("Borders"), sub = tr("To fill the screen around the page"), right = label_of(O.borders, opt.borders), fn = choose(tr("Borders"), "borders", O.borders, upd) },
      flag(tr("PNG with 16 grays"), tr("Exactly what the screen shows; larger files than JPEG"), "png"),
    }
    if not opt.png then out[#out + 1] = { title = tr("JPEG quality"), right = tostring(opt.quality), fn = function()
      local o = {}
      for q = 60, 95, 5 do o[#o + 1] = { id = q, label = tostring(q) .. (q == 85 and ("  (" .. tr("normal") .. ")") or "") } end
      ui.choose{ title = tr("JPEG quality"), options = o, selected = opt.quality, on_choose = function(id) opt.quality = id; Q.save(); upd() end } end } end
    out[#out + 1] = { title = tr("Screen"), sub = tr("For comics you want to take to another reader"), right = opt.width .. " × " .. opt.height, fn = function()
      local P = { { 1072, 1448, "Kobo Clara HD / 2E / BW" }, { 1264, 1680, "Kobo Libra / Kindle Paperwhite 5" }, { 1440, 1920, "Kobo Sage / Forma" }, { 1404, 1872, "Kobo Elipsa" }, { 1072, 1448, "Kindle Paperwhite 3 / 4" }, { 1860, 2480, "Kindle Scribe" }, { 758, 1024, "Kobo Nia" } }
      local o = {}
      for i, p in ipairs(P) do o[i] = { id = i, label = p[3], sub = p[1] .. " × " .. p[2] } end
      ui.choose{ title = tr("Screen"), options = o, selected = 1, on_choose = function(i) opt.width, opt.height = P[i][1], P[i][2]; Q.save(); upd() end } end }
    out[#out + 1] = { title = tr("Back to the usual settings"), icon = "undo", fn = function()
      for k, v in pairs({ format = "cbz", crop = "numbers", crop_power = 2, spread = "split", fit = "upscale", panel_gaps = "leave", strips = true, gamma = 1.0, contrast = true, smooth = false, sharpen = false, png = false, quality = 85, borders = "none", direction = "auto", width = 1072, height = 1448 }) do opt[k] = v end
      Q.save(); upd() end }
    return out
  end
  scr = ui.list_screen{ title = tr("How comics are made"), items = items(), item_h = 104 }
end

local function settings()
  local scr
  local items
  local function upd() scr:set_items(items()); scr:redraw("text") end
  local TOG = { { id = "chapter", label = tr("Each chapter") }, { id = "volume", label = tr("A whole volume"), sub = tr("Where the source names volumes; other chapters on their own") } }
  local CHECK = { { id = 0, label = tr("Never") }, { id = 6, label = tr("Every 6 hours") }, { id = 12, label = tr("Every 12 hours") }, { id = 24, label = tr("Once a day") }, { id = 168, label = tr("Once a week") } }
  local function flag(title, sub, key) return { title = title, sub = sub, check = opt[key], fn = function() opt[key] = not opt[key]; Q.save(); upd() end } end
  items = function()
    local out = {
      { title = tr("How comics are made"), sub = tr("Cropping, double pages, size, gray tones, file format"), icon = "image", fn = comic_settings },
      { title = tr("Sources"), sub = tr("Sites and extension repositories"), icon = "globe", fn = sources_screen },
      { title = tr("A file is"), right = label_of(TOG, opt.together), fn = choose(tr("A file is"), "together", TOG, upd) },
      flag(tr("Go on in the background"), tr("Downloads keep running while you read or use other apps"), "background"),
      flag(tr("Keep the reader awake while downloading"), nil, "keep_awake"),
      flag(tr("Notifications"), tr("When downloads are done and when there are new chapters"), "notify"),
      { title = tr("Look for new chapters"), right = label_of(CHECK, opt.check_hours), fn = choose(tr("Look for new chapters"), "check_hours", CHECK, upd) },
      flag(tr("Delete chapters you have finished"), tr("Only files this app made"), "delete_read"),
      flag(tr("Show adult sources and manga"), nil, "adult"),
    }
    if Q.sources().dex then table.insert(out, #out, flag(tr("Smaller pictures from MangaDex"), tr("Faster, and good enough for this screen"), "data_saver")) end
    return out
  end
  scr = ui.list_screen{ title = tr("Settings"), items = items(), item_h = 104 }
end

-- ---------------------------------------------------------------- home: the series you follow

local home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
local header = home:add(ui.Header{ title = tr("Manga Downloads"), back = false, actions = { { icon = "search", fn = function() search_all() end }, { icon = "refresh", fn = function()
  if #st.follow == 0 then ui.toast(tr("Follow a series first.")) return end
  ui.toast(tr("Looking for new chapters…"), 3000)
  Q.check(function(n) ui.toast(n > 0 and trn("%d new chapter", "%d new chapters", n) or tr("No new chapters"), 2500) end) end }, { icon = "settings", fn = settings } } })
local BOT = 110
local pager = home:add(ui.Pager{ x = M - 12, y = 112, w = W - 2 * M + 24, h = H - 112 - BOT, cols = 4, item_h = (H - 112 - BOT - 92) // 3, items = {}, footer = true,
  draw_item = function(_, f, x, y, w, h) local s = Q.source(f.src); draw_cell(home, s, f, (f.auto and "↓ " or "") .. (s and s.name or ""), x, y, w, h, f.new and tostring(f.new) or nil) end })
pager.on_item = function(_, f) local s = Q.source(f.src); if s then open_manga(s, f, f) else ui.toast(tr("Its source is switched off.")) end end
local Empty = ui.class(ui.View)
function Empty:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local t = #Q.sources() == 0 and tr("This app comes without sources. Tap Browse to add an extension repository, the kind Mihon uses, and choose the sites you want.") or
            tr("Find a manga under Browse or with the search, then download chapters or follow it. Series you follow show up here, with the number of new chapters.")
  S.text_wrap(80, self.y + 110, t, ui.font(30), W - 160, 8, 6, ui.DARK)
end
local empty = home:add(Empty{ x = 0, y = 112, w = W, h = H - 112 - BOT })
local bw = (W - 2 * M - 16) // 2
local b1 = home:add(ui.Button{ x = M, y = H - 96, w = bw, h = 80, label = tr("Browse"), style = "filled", font = ui.font(28, true) })
b1.on_tap = sources_screen
local b2 = home:add(ui.Button{ x = M + bw + 16, y = H - 96, w = bw, h = 80, label = "", style = "outline", font = ui.font(28, true) })
b2.on_tap = queue_screen
local function rebuild()
  local p = pager.page
  pager:set_items(st.follow)
  pager.page = math.min(p or 1, pager:pages())
  pager.hidden = #st.follow == 0
  empty.hidden = #st.follow > 0
  local a = Q.active()
  b2.label = #st.queue == 0 and tr("Downloads") or trf("Downloads (%d)", #st.queue) .. (a and ("  " .. Q.percent(a) .. " %") or "")
  header.subtitle = st.checked and #st.follow > 0 and trf("Looked for new chapters %s", require("dates").ago(st.checked) or "?") or nil
end

local last = 0
Q.on_change(function(progress)
  if ui.paused or ui.top_overlay() then return end
  if progress and gx.uptime() - last < 3000 then return end
  last = gx.uptime()
  local r = ui.app.root
  if r == home then rebuild(); home:redraw("text") elseif r and r.is_queue then r.refresh() elseif r and r.is_manga and not progress then r:redraw("text") end
end)

local function open_arg(a)
  if not a then return end
  local q = a:match("^search (.+)$")
  if q then search_all(q) elseif a == "queue" then queue_screen() end
end

local function tick()
  Q.delete_read()
  Q.pump()
  if gx.net.online() and Q.due() then Q.check() end
end

local in_background = gx.package.arg == "background"
local wanted = opt.background and (#st.queue > 0 or (#st.follow > 0 and opt.check_hours > 0))
if in_background and not wanted then gx.exit() end
rebuild()
ui.set_root(home)
if not in_background then open_arg(gx.package.arg) end
ui.after(1500, tick)
ui.every(5 * 60 * 1000, tick)
ui.every(4000, function() local a = Q.active(); if a and a.conv then if opt.keep_awake then require("comicconv").keep_awake() end if ui.app.root == home and not ui.paused and not ui.top_overlay() then rebuild(); b2:redraw("text") elseif ui.app.root.is_queue and not ui.paused and not ui.top_overlay() then ui.app.root.refresh() end end end)
function ui.on_exit()
  Q.save()
  if opt.background and (Q.busy() or (#st.follow > 0 and opt.check_hours > 0)) and gx.system.background() then return false end
end
ui.run{
  on_async = function(ev) Q.on_async(ev) end,
  on_resume = function(ev)
    rebuild()
    if ui.screen_depth() == 0 then home:redraw("text") end
    open_arg(ev.result and ev.result:match("^launch:(.*)$"))
  end,
  on_wifi = function() ui.after(3000, tick) end,
  on_wake = function() ui.after(20000, tick) end,
  on_quit = function() Q.save() end,
}

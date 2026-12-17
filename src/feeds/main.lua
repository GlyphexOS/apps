--[[
Feeds - news and blogs (RSS, Atom, JSON Feed) on GlyphexOS.

  Feeds       a list of built-in ones to switch on, any other by its address
              (or the site's), OPML files in and out, folders
  Reading     like a page of a book: text, pictures, links; the whole
              article is fetched when a feed only sends a summary; stars
  Background  off unless you want it: looks for news every hour or so while
              the reader is awake and on Wi-Fi, and can notify per feed
]]

local ui = require("ui")
local flow = require("flow")
local http = require("http")
local store = require("store")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40
local state = store.state

-- ---------------------------------------------------------------- looking for news

local home
local status_text

local function notify(fresh)
  if not state.notify then return end
  local by, order = {}, {}
  for _, x in ipairs(fresh) do
    if x.feed.notify then
      if not by[x.feed] then by[x.feed] = {}; order[#order + 1] = x.feed end
      table.insert(by[x.feed], x.item)
    end
  end
  for _, f in ipairs(order) do
    local l = by[f]
    gx.notify.send{ title = f.title, body = #l == 1 and l[1].title or trn("%d new article", "%d new articles", #l) .. ": " .. l[1].title,
      action = "app:" .. gx.package.id .. " feed " .. f.id }
  end
end

local function redraw_home() if home and ui.screen_depth() == 0 and not ui.paused and not ui.top_overlay() then home.rebuild(); home:redraw("text") end end

local function refresh(quiet)
  if store.busy() then return end
  if not gx.net.online() then
    if not quiet then ui.toast(tr("Wi-Fi is off. Switch it on in the top bar to get the news."), 3000) end
    return
  end
  status_text = tr("Looking for news…")
  redraw_home()
  store.refresh_all(nil, function(fresh, errors)
    status_text = nil
    if ui.paused or gx.package.arg == "background" then notify(fresh) end
    if not quiet then
      ui.toast((#fresh == 0 and tr("Nothing new") or trn("%d new article", "%d new articles", #fresh)) .. (errors > 0 and ("  ·  " .. trn("%d feed did not answer", "%d feeds did not answer", errors)) or ""), 2500)
    end
    redraw_home()
  end)
end

local function due() return gx.time.now() - (state.last or 0) >= state.minutes * 60 - 30 end
local function background_check()
  if state.background and due() and gx.net.online() and #state.feeds > 0 then refresh(true) end
end

-- ---------------------------------------------------------------- an article

local function open_web(url)
  if gx.packages.get and gx.packages.get("org.glyphex.browser") or not gx.packages.get then
    local ok = gx.packages.launch("org.glyphex.browser", url)
    if ok then return end
  end
  ui.dialog{ title = tr("Open in the Browser"), text = url .. "\n\n" .. tr("Install the Browser from the App Store to open web pages. The address was copied."), buttons = { { label = tr("OK") } } }
  gx.clipboard.set(url)
end

local images = {}
local function load_image(url, w, h)
  local f = store.image_file(url)
  if images[url] ~= nil then return images[url] or nil end
  if not gx.fs.stat(f) then return nil end
  local img = gx.image.load(f)
  if img then
    local s = math.min(w / img:width(), h / img:height(), 2)
    if img:width() > w or img:height() > h or img:width() > 500 then img = img:scale(math.max(1, math.floor(img:width() * s)), math.max(1, math.floor(img:height() * s))) end
  end
  images[url] = img or false
  return img
end

local function article(list, i)
  local x = list[i]
  local it, f = x.item, x.feed
  local wanted = {}
  local W2 = ui.SCREEN_W or W
  local function blocks()
    wanted = {}
    local size = state.size
    local out = {}
    out[#out + 1] = { text = it.title, font = gx.font.get(math.floor(size * 1.5), true, state.family), leading = 1.15, after = 10, keep = true }
    local D = require("dates")
    local when = it.time and (D.text(gx.time.localtime(it.time), "medium")) or ""
    out[#out + 1] = { text = f.title .. (it.by and it.by ~= "" and ("  ·  " .. it.by) or "") .. (when ~= "" and ("  ·  " .. when) or ""), font = ui.font(22), gray = ui.DARK, after = 24 }
    local html = it.full and gx.fs.read("full/" .. store.hash(it.id) .. ".html") or it.html or ""
    local base = it.link or f.site or f.url
    local shown = {}
    local function image(src)
      src = http.resolve(base, src)
      if not state.images or shown[src] or not src:match("^https?:") then return nil end
      shown[src] = true
      local img = load_image(src, W2 - 100, 900)
      if not img and images[src] == nil then wanted[#wanted + 1] = src end
      return img
    end
    if it.image and not html:find("<img", 1, true) then
      local img = image(it.image)
      if img then out[#out + 1] = { img = img, after = 20 } end
    end
    for _, b in ipairs(flow.html(html, { size = size, family = state.family, image = image, image_alt = false, base = base })) do out[#out + 1] = b end
    if #out <= 2 then out[#out + 1] = { text = tr("This feed sends only the headline. Tap the middle of the page, then Full text."), font = ui.font(28), gray = ui.DARK } end
    return out
  end
  if not it.read then it.read = true; store.save_items(f); store.save() end
  local r
  local function get_images()
    local left = #wanted
    if left == 0 or not gx.net.online() then return end
    gx.fs.mkdir(gx.package.cache_dir .. "/img")
    for _, src in ipairs(wanted) do
      http.save(src, store.image_file(src), { max = 12 << 20, low = true, headers = { Referer = it.link } }, function(path)
        if not path then images[src] = false
        else
          -- pictures are kept gray and no larger than the screen
          local res = gx.gray.convert(path, path .. "g", { max_w = 1072, max_h = 1448, quality = 80 })
          if res then gx.fs.remove(path); os.rename(res.path, path) end
        end
        left = left - 1
        if left == 0 and ui.app.root == r then r:set(nil, blocks(), "keep") end
      end)
    end
  end
  local function whole()
    if not it.link then return end
    ui.toast(tr("Loading the whole article…"), 2000)
    http.get(it.link, { max = 6 << 20, retry = 1, headers = { ["User-Agent"] = "Mozilla/5.0 (compatible; GlyphexOS/" .. gx.version .. ")", Accept = "text/html" } }, function(body, err, st)
      local t = body and (not st or st < 400) and store.extract(body)
      if not t then ui.toast(err and trf("Not loaded: %s", err) or tr("No article text was found on the page. The Browser can show it."), 3500) return end
      gx.fs.mkdir(gx.package.data_dir .. "/full")
      gx.fs.write("full/" .. store.hash(it.id) .. ".html", t)
      it.full = true
      store.save_items(f)
      if ui.app.root == r then r:set(nil, blocks(), 1); get_images() end
    end)
  end
  local function go(d)
    if not list[i + d] then ui.toast(d > 0 and tr("The last article") or tr("The first article")) return end
    ui.pop_screen()
    article(list, i + d)
  end
  r = flow.reader{ title = f.title, blocks = blocks(), on_end = go,
    on_link = function(href)
      ui.menu{ title = href:sub(1, 80), items = { { label = tr("Open in the Browser"), fn = function() open_web(href) end }, { label = tr("Copy the address"), fn = function() gx.clipboard.set(href); ui.toast(tr("Copied")) end } } } end,
    on_back = function() redraw_home() end,
    tools = function()
      return {
        { label = it.star and tr("Starred") or tr("Star"), icon = it.star and "star" or "star_outline", fn = function() it.star = not it.star or nil; store.save_items(f); ui.toast(it.star and tr("Kept under Starred") or tr("No longer starred")) end },
        { label = tr("Full text"), icon = "file_text", fn = whole },
        { label = tr("Browser"), icon = "globe", fn = function() if it.link then open_web(it.link) end end },
        { label = tr("Text"), icon = "text", fn = function()
          local o = {}
          for _, n in ipairs({ 24, 27, 30, 34, 38, 44 }) do o[#o + 1] = { id = n, label = tostring(n) } end
          ui.choose{ title = tr("Text size"), options = o, selected = state.size, on_choose = function(n) state.size = n; store.save(); r:set(nil, blocks(), "keep") end } end },
        { label = tr("Next"), icon = "send", fn = function() go(1) end },
      }
    end }
  get_images()
  if state.full[f.id] and not it.full then whole() end
end

-- ---------------------------------------------------------------- lists of articles

local function list_screen(title, which)
  local scr
  local only = state.only_unread and which ~= "starred"
  local list
  local function items()
    list = store.list(which, only)
    local out = {}
    for i, x in ipairs(list) do out[i] = { x = x, i = i } end
    return out
  end
  local D = require("dates")
  local actions = {}
  if which ~= "starred" then
    actions[1] = { label = only and tr("All") or tr("Unread"), fn = function()
      only = not only; state.only_unread = only; store.save()
      scr.header.actions[1].label = only and tr("All") or tr("Unread"); scr.pager.page = 1; scr:set_items(items()); scr:redraw("text") end }
    actions[2] = { icon = "check_circle", fn = function()
      ui.confirm{ title = tr("Mark everything here as read?"), ok = tr("Mark as read"), on_ok = function()
        local touched = {}
        for _, x in ipairs(store.list(which)) do if not x.item.read then x.item.read = true; touched[x.feed] = true end end
        for f in pairs(touched) do store.save_items(f) end
        store.save(); scr:set_items(items()); scr:redraw("text") end } end }
  end
  scr = ui.list_screen{ title = title, items = items(), item_h = 148, empty = only and tr("Nothing unread.") or tr("Nothing here yet."), actions = actions,
    draw_item = function(o, x, y, w, h)
      local it, f = o.x.item, o.x.feed
      S.fill(x, y, w, h, ui.WHITE)
      local fb, fs = ui.font(28, not it.read), ui.font(21)
      local sub = f.title .. (it.time and ("  ·  " .. (D.ago(it.time) or "")) or "")
      S.text_ellipsis(x + M, y + 12, sub, fs, w - 2 * M - 40, ui.DARK)
      S.text_wrap(x + M, y + 44, it.title, fb, w - 2 * M, 2, 2, it.read and ui.DARK or ui.BLACK)
      if it.star then ui.draw_icon("star", x + w - M - 34, y + 8, 34, 34, 30, ui.BLACK) end
      S.fill(x + M, y + h - 1, w - 2 * M, 1, ui.LIGHT)
    end }
  scr.pager.on_item = function(_, o) article(list, o.i) end
  -- back from an article: read marks
  local redraw = scr.draw
  function scr:draw(...) return redraw(self, ...) end
end

-- ---------------------------------------------------------------- choosing feeds

local function add_by_address(after)
  ui.ask_text{ title = tr("Add a feed"), placeholder = tr("The address of a feed or a website"), done_label = tr("Add"), allow_empty = false, on_done = function(u)
    u = u:gsub("%s", "")
    ui.toast(tr("Looking for feeds…"), 4000)
    store.discover(u, function(list, err)
      if not list then ui.toast(trf("Not loaded: %s", err or "?"), 3500) return end
      if #list == 0 then ui.toast(tr("No feed was found there."), 3000) return end
      local function add(x)
        local f = store.add(x.url, x.title ~= "" and x.title or nil)
        store.refresh(f, function(new, e)
          store.save()
          ui.toast(new and trf("%s added", f.title or x.url) or trf("Added, but not loaded yet: %s", e or "?"), 2500)
          if after then after() end
        end)
      end
      if #list == 1 then add(list[1]) return end
      local items = {}
      for _, x in ipairs(list) do items[#items + 1] = { title = x.title ~= "" and x.title or x.url, sub = x.url, fn = function() ui.pop_screen(); add(x) end } end
      ui.list_screen{ title = tr("Which one?"), items = items, item_h = 110 }
    end)
  end }
end

local function catalogue()
  local cat = {}
  for _, g in ipairs(require("catalog")) do                    -- the group in the reader's language first
    table.insert(cat, gx.i18n.code ~= "en" and g.name:find(gx.i18n.name, 1, true) and 1 or #cat + 1, g)
  end
  local scr
  local changed = {}
  local function group(g)
    local s2
    local function items()
      local out = {}
      for _, f in ipairs(g.feeds) do
        local on = store.find(f[2]) ~= nil
        out[#out + 1] = { title = f[1], sub = f[2]:match("//([^/]+)"), check = on, fn = function()
          if on then store.remove(store.find(f[2])) else changed[#changed + 1] = store.add(f[2], f[1], g.name) end
          s2:set_items(items()); s2:redraw("text")
        end }
      end
      return out
    end
    s2 = ui.list_screen{ title = g.name, subtitle = tr("Tap to switch on or off"), items = items(), item_h = 104, on_back = function()
      ui.pop_screen()
      scr:set_items(scr.make()); scr:redraw("text")
    end }
  end
  local function make()
    local out = {}
    for _, g in ipairs(cat) do
      local n = 0
      for _, f in ipairs(g.feeds) do if store.find(f[2]) then n = n + 1 end end
      out[#out + 1] = { title = g.name, sub = trn("%d feed", "%d feeds", #g.feeds), right = n > 0 and trf("%d on", n) or nil, fn = function() group(g) end }
    end
    out[#out + 1] = { title = tr("Another feed…"), sub = tr("By the address of the feed or the website"), icon = "plus", fn = function() add_by_address(redraw_home) end }
    out[#out + 1] = { title = tr("Import an OPML file…"), sub = tr("The list of feeds from another reader"), icon = "folder", fn = function()
      gx.files.pick{ title = tr("Choose an OPML file"), types = "opml,xml" } end }
    return out
  end
  scr = ui.list_screen{ title = tr("Add feeds"), items = make(), item_h = 110, on_back = function()
    ui.pop_screen()
    redraw_home()
    if #changed > 0 and gx.net.online() then
      status_text = tr("Looking for news…")
      store.refresh_all(nil, function() status_text = nil; redraw_home() end, changed)
    end
  end }
  scr.make = make
end

local function feed_menu(f, r)
  ui.menu{ title = f.title or f.url, anchor = r, items = {
    { label = f.notify and tr("Don't notify about new articles") or tr("Notify about new articles"), fn = function()
      f.notify = not f.notify
      if f.notify and not state.background then state.background = true; ui.toast(tr("Looking for news in the background is now on."), 3000) end
      store.save(); redraw_home() end },
    { label = state.full[f.id] and tr("Show what the feed sends") or tr("Always load the whole article"), fn = function() state.full[f.id] = not state.full[f.id] or nil; store.save() end },
    { label = tr("Folder…"), fn = function() ui.ask_text{ title = tr("Folder"), text = f.folder or "", done_label = tr("Save"), allow_empty = true, on_done = function(t) f.folder = t ~= "" and t or nil; store.save(); redraw_home() end } end },
    { label = tr("Rename…"), fn = function() ui.ask_text{ title = tr("Name"), text = f.title or "", done_label = tr("Save"), allow_empty = false, on_done = function(t) f.title = t; store.save(); redraw_home() end } end },
    { label = tr("Remove"), danger = true, fn = function() ui.confirm{ title = trf("Remove %s?", f.title or f.url), text = tr("Its articles are deleted, starred ones too."), ok = tr("Remove"), on_ok = function() store.remove(f); redraw_home() end } end },
  } }
end

-- ---------------------------------------------------------------- settings

local function settings()
  local scr
  local items
  local function upd() store.save(); scr:set_items(items()); scr:redraw("text") end
  items = function()
    return {
      { title = tr("Look for news in the background"), sub = tr("While the reader is awake and on Wi-Fi. Uses a little battery."), check = state.background, fn = function() state.background = not state.background; upd() end },
      { title = tr("How often"), right = trf("every %s", ui.duration_text(state.minutes * 60)), fn = function()
        local o = {}
        for _, n in ipairs({ 15, 30, 60, 120, 360, 720, 1440 }) do o[#o + 1] = { id = n, label = ui.duration_text(n * 60) } end
        ui.choose{ title = tr("How often"), options = o, selected = state.minutes, on_choose = function(n) state.minutes = n; upd() end } end },
      { title = tr("Notifications"), sub = tr("For the feeds you chose: hold a feed on the first screen"), check = state.notify, fn = function() state.notify = not state.notify; upd() end },
      { title = tr("Pictures"), check = state.images, fn = function() state.images = not state.images; upd() end },
      { title = tr("Export the list of feeds"), sub = tr("As an OPML file in Documents"), icon = "save", fn = function()
        local d = gx.paths.home .. "/Documents"
        gx.fs.mkdir(d)
        gx.fs.write(d .. "/Feeds.opml", store.opml())
        ui.toast(tr("Saved as Documents/Feeds.opml"), 3000) end },
      { title = tr("Delete loaded pictures"), icon = "trash", fn = function()
        for _, e in ipairs(gx.fs.list(gx.package.cache_dir .. "/img") or {}) do gx.fs.remove(gx.package.cache_dir .. "/img/" .. e.name) end
        images = {}
        ui.toast(tr("Deleted")) end },
    }
  end
  scr = ui.list_screen{ title = tr("Settings"), items = items(), item_h = 116 }
end

-- ---------------------------------------------------------------- home

home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
local header = home:add(ui.Header{ title = tr("Feeds"), back = false, actions = { { icon = "plus", fn = catalogue }, { icon = "refresh", fn = function() refresh() end }, { icon = "settings", fn = settings } } })
local pager = home:add(ui.Pager{ x = 0, y = 112, w = W, h = H - 112, item_h = 100, items = {}, footer = true,
  draw_item = function(_, it, x, y, w, h)
    S.fill(x, y, w, h, ui.WHITE)
    if it.head then
      local f = ui.font(20, true)
      S.text(x + M, y + h - f:height() - 10, it.head:upper(), f, ui.DARK)
      S.fill(x + M, y + h - 2, w - 2 * M, 2, ui.BLACK)
      return
    end
    ui.draw_list_row(it, x, y, w, h)
  end })
function home.rebuild()
  local rows = {}
  local D = require("dates")
  if #state.feeds == 0 then
    rows[1] = { title = tr("Choose feeds"), sub = tr("News, science, books, comics, in many languages; or any website"), icon = "plus", bold = true, fn = catalogue }
  else
    rows[1] = { title = tr("All articles"), icon = "rss", bold = true, right = store.unread() > 0 and tostring(store.unread()) or nil, fn = function() list_screen(tr("All articles"), nil) end }
    rows[2] = { title = tr("Starred"), icon = "star", fn = function() list_screen(tr("Starred"), "starred") end }
    local folders, by = {}, {}
    for _, f in ipairs(state.feeds) do
      local k = f.folder or ""
      if not by[k] then by[k] = {}; folders[#folders + 1] = k end
      table.insert(by[k], f)
    end
    table.sort(folders, function(a, b) if a == "" or b == "" then return b == "" and a ~= "" end return a < b end)
    for _, k in ipairs(folders) do
      rows[#rows + 1] = { head = k ~= "" and k or tr("Feeds"), fn = function() list_screen(k ~= "" and k or tr("Feeds"), { folder = k ~= "" and k or nil }) end }
      table.sort(by[k], function(a, b) return (a.title or a.url):lower() < (b.title or b.url):lower() end)
      for _, f in ipairs(by[k]) do
        rows[#rows + 1] = { title = (f.title or f.url) .. (f.notify and "  ◔" or ""), sub = f.error and trf("Not loaded: %s", f.error) or (f.checked and trf("Checked %s", D.ago(f.checked) or "") or tr("Not loaded yet")),
          right = (f.unread or 0) > 0 and tostring(f.unread) or nil, bold = (f.unread or 0) > 0, fn = function() list_screen(f.title or f.url, f) end, long = function(_, r) feed_menu(f, r) end }
      end
    end
  end
  header.subtitle = status_text or (state.last and trf("Last look: %s", D.ago(state.last) or "?") or nil)
  pager:set_items(rows)
end
pager.on_item = function(_, it) if it.fn then it.fn() end end
function pager:on_long_press(x, y)
  for k = 1, self:per_page() do
    local cx, cy, cw, ch = self:cell(k)
    if y >= cy and y < cy + ch then
      local it = self.items[(self.page - 1) * self:per_page() + k]
      if it and it.long then it.long(it, { x = cx, y = cy, w = cw, h = ch }) end
      return
    end
  end
end

local function open_arg(a)
  local id = a and a:match("^feed (%x+)")
  for _, f in ipairs(state.feeds) do if f.id == id then list_screen(f.title or f.url, f) return end end
  if a and a:match("^https?://") then
    store.discover(a, function(l) if l and l[1] then local f = store.add(l[1].url, l[1].title); store.refresh(f, function() store.save(); redraw_home() end) end end)
  end
end

if gx.package.arg == "background" and not state.background then gx.exit() end
home.rebuild()
ui.set_root(home)
if gx.package.arg ~= "background" then
  open_arg(gx.package.arg)
  if #state.feeds > 0 and due() and gx.net.online() then refresh(true) end
end
ui.every(5 * 60 * 1000, background_check)
function ui.on_exit()
  store.save()
  if state.background and gx.system.background() then return false end
end
ui.run{
  on_resume = function(ev)
    gx.package.arg = nil
    local a = ev.result and ev.result:match("^launch:(.*)$")
    if a then while ui.screen_depth() > 0 do ui.pop_screen() end; home.rebuild(); home:redraw("text"); open_arg(a) end
    -- a file chosen for the import
    local path = ev.result == "files:picked" and (gx.files.result() or {})[1]
    if path then
      local n = store.import_opml(gx.fs.read(path) or "")
      store.save()
      ui.toast(trn("%d feed added", "%d feeds added", n), 3000)
      home.rebuild()
      refresh(true)
    end
  end,
  on_wake = function() ui.after(20000, background_check) end,
  on_wifi = function() background_check() end,
  on_quit = function() store.save() end,
}

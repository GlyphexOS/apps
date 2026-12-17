--[[
Feeds: the feeds and their articles.

  feeds.json          the feeds chosen, settings, folders
  items/<id>.json     the articles of a feed (newest first, at most 150)

RSS 0.9x/1.0/2.0, Atom and JSON Feed are read.
]]

local http = require("http")
local json = require("json")
local flow = require("flow")

local store = {}
local KEEP = 150

store.state = { feeds = {}, minutes = 60, background = false, notify = true, images = true, size = 30, family = "Noto Serif", only_unread = false, full = {} }
do
  local t = json.decode(gx.fs.read("feeds.json") or "")
  if type(t) == "table" then for k, v in pairs(t) do store.state[k] = v end end
end
function store.save() gx.fs.write("feeds.json", json.encode(store.state)) end

local function hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) & 0xFFFFFFFF end
  return ("%08x"):format(h)
end
store.hash = hash

function store.find(url) for i, f in ipairs(store.state.feeds) do if f.url == url then return f, i end end end
function store.add(url, title, folder)
  local f = store.find(url)
  if f then return f end
  f = { id = hash(url), url = url, title = title, folder = folder, notify = false, unread = 0 }
  table.insert(store.state.feeds, f)
  store.save()
  return f
end
function store.remove(f)
  local _, i = store.find(f.url)
  if i then table.remove(store.state.feeds, i) end
  gx.fs.remove("items/" .. f.id .. ".json")
  store.items_of[f.id] = nil
  store.save()
end

-- ---------------------------------------------------------------- articles

store.items_of = {}
function store.items(f)
  if not store.items_of[f.id] then
    local t = json.decode(gx.fs.read("items/" .. f.id .. ".json") or "")
    store.items_of[f.id] = type(t) == "table" and t or {}
    for _, it in ipairs(store.items_of[f.id]) do it.feed = nil end
  end
  return store.items_of[f.id]
end
function store.save_items(f)
  local n = 0
  for _, it in ipairs(store.items(f)) do if not it.read then n = n + 1 end end
  f.unread = n
  gx.fs.mkdir(gx.package.data_dir .. "/items")
  gx.fs.write("items/" .. f.id .. ".json", json.encode(json.array(store.items(f))))
end
function store.unread() local n = 0 for _, f in ipairs(store.state.feeds) do n = n + (f.unread or 0) end return n end

--- every article, newest first: { item, feed }; which = nil (all) | feed | "starred" | { folder = name }
function store.list(which, only_unread)
  local out = {}
  for _, f in ipairs(store.state.feeds) do
    if which == nil or which == "starred" or which == f or (type(which) == "table" and which.folder and which.folder == f.folder) then
      for _, it in ipairs(store.items(f)) do
        if (which ~= "starred" or it.star) and (not only_unread or not it.read or which == "starred") then out[#out + 1] = { item = it, feed = f } end
      end
    end
  end
  table.sort(out, function(a, b) return (a.item.time or 0) > (b.item.time or 0) end)
  return out
end

-- ---------------------------------------------------------------- dates

local MON = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
local ZONE = { EST = -300, EDT = -240, CST = -360, CDT = -300, MST = -420, MDT = -360, PST = -480, PDT = -420 }
function store.parse_date(s)
  if not s then return nil end
  local D = require("dates")
  local y, m, d, hh, mm, ss, rest = s:match("(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):?(%d*)(.*)")
  if not y then
    local mon
    d, mon, y, hh, mm, ss, rest = s:match("(%d%d?)%s+(%a%a%a)%a*%s+(%d%d%d?%d?)%s+(%d%d):(%d%d):?(%d*)%s*(.*)")
    if not d then
      y, m, d = s:match("^%s*(%d%d%d%d)%-(%d%d)%-(%d%d)")
      if not y then return nil end
      hh, mm, ss, rest = 12, 0, 0, ""
    else m = MON[mon:lower()] end
  end
  y = tonumber(y)
  if not y or not tonumber(m) then return nil end
  if y < 100 then y = y + 2000 end
  local off = 0
  local sign, zh, zm = (rest or ""):match("([%+%-])(%d%d):?(%d%d)")
  if sign then off = (tonumber(zh) * 60 + tonumber(zm)) * (sign == "-" and -1 or 1)
  else off = ZONE[(rest or ""):match("%u%u%u") or ""] or 0 end
  return D.days(y, tonumber(m), tonumber(d)) * 86400 + tonumber(hh) * 3600 + tonumber(mm) * 60 + (tonumber(ss) or 0) - off * 60
end

-- ---------------------------------------------------------------- reading a feed

local function child(n, tag) for _, c in ipairs(n) do if type(c) == "table" and c.tag == tag then return c end end end
local function text_of(n)
  if not n then return nil end
  local out = {}
  local function walk(x) for _, c in ipairs(x) do if type(c) == "string" then out[#out + 1] = c else walk(c) end end end
  walk(n)
  return (table.concat(out):gsub("^%s+", ""):gsub("%s+$", ""))
end
-- the markup inside an element again (Atom's type="xhtml")
local function markup(n)
  local out = {}
  local function esc(s) return (s:gsub("&", "&amp;"):gsub("<", "&lt;")) end
  local function walk(x)
    for _, c in ipairs(x) do
      if type(c) == "string" then out[#out + 1] = esc(c)
      else
        out[#out + 1] = "<" .. c.tag
        for k, v in pairs(c.attr or {}) do out[#out + 1] = (' %s="%s"'):format(k, tostring(v):gsub('"', "&quot;")) end
        out[#out + 1] = ">"
        walk(c)
        out[#out + 1] = "</" .. c.tag .. ">"
      end
    end
  end
  walk(n)
  return table.concat(out)
end

--- -> { title, site, items = { { id, title, link, time, html, by, image } } } | nil, err
function store.parse(body, base)
  if body:match("^%s*{") then
    local j = json.decode(body)
    if not j or not j.items then return nil, tr("not a feed") end
    local out = { title = j.title, site = j.home_page_url, items = {} }
    for _, i in ipairs(j.items) do
      out.items[#out.items + 1] = { id = tostring(i.id or i.url), title = i.title or (i.content_text or ""):sub(1, 80), link = i.url, time = store.parse_date(i.date_published),
        html = i.content_html or (i.content_text and ("<p>" .. i.content_text:gsub("\n\n", "</p><p>") .. "</p>")), by = type(i.author) == "table" and i.author.name or nil, image = i.image }
    end
    return out
  end
  local root = gx.xml.parse(body)
  local top
  for _, c in ipairs(root or {}) do if type(c) == "table" and (c.tag == "rss" or c.tag == "feed" or c.tag == "rdf") then top = c end end
  if not top then return nil, tr("not a feed") end
  local out = { items = {} }
  local list = {}
  if top.tag == "feed" then
    out.title = text_of(child(top, "title"))
    for _, c in ipairs(top) do
      if type(c) == "table" and c.tag == "link" and (c.attr.rel == nil or c.attr.rel == "alternate") then out.site = http.resolve(base, c.attr.href) end
      if type(c) == "table" and c.tag == "entry" then list[#list + 1] = c end
    end
  else
    local ch = child(top, "channel") or top
    out.title = text_of(child(ch, "title"))
    out.site = text_of(child(ch, "link"))
    for _, from in ipairs({ ch, top }) do for _, c in ipairs(from) do if type(c) == "table" and c.tag == "item" then list[#list + 1] = c end end end
  end
  for _, e in ipairs(list) do
    local it = { title = nil }
    local summary, content
    for _, c in ipairs(e) do
      if type(c) == "table" then
        local t = c.tag
        if t == "title" and not it.title then it.title = flow.plain(text_of(c))
        elseif t == "link" then
          if c.attr and c.attr.href then
            if c.attr.rel == nil or c.attr.rel == "alternate" then it.link = http.resolve(base, c.attr.href)
            elseif c.attr.rel == "enclosure" and (c.attr.type or ""):match("^image") then it.image = c.attr.href end
          elseif not it.link then it.link = text_of(c) end
        elseif t == "guid" or t == "id" then it.id = text_of(c)
        elseif t == "pubdate" or t == "published" or t == "date" then it.time = it.time or store.parse_date(text_of(c))
        elseif t == "updated" then it.updated = store.parse_date(text_of(c))
        elseif t == "encoded" or t == "content" then
          if c.attr and c.attr.url then local kind = (c.attr.medium or "") .. (c.attr.type or "")
            if not kind:find("video") and not kind:find("audio") then it.image = c.attr.url end     -- the last one is usually the largest
          else content = c.attr and c.attr.type == "xhtml" and markup(c) or text_of(c) end
        elseif t == "description" or t == "summary" then summary = c.attr and c.attr.type == "xhtml" and markup(c) or text_of(c)
        elseif t == "creator" then it.by = text_of(c)
        elseif t == "author" then it.by = it.by or text_of(child(c, "name") or c)
        elseif t == "thumbnail" and c.attr then it.image = it.image or c.attr.url
        elseif t == "enclosure" and c.attr and (c.attr.type or ""):match("^image") then it.image = it.image or c.attr.url end
      end
    end
    if content and summary and #content < #summary then content = nil end
    it.html = content ~= "" and content or summary or ""
    it.id = it.id ~= "" and it.id or it.link or it.title or hash(it.html)
    it.time = it.time or it.updated
    it.updated = nil
    if not it.title or it.title == "" then it.title = flow.plain(it.html):sub(1, 90) end
    if it.title ~= "" or it.html ~= "" then out.items[#out.items + 1] = it end
  end
  return out
end

--- load a feed: cb(new articles | nil, err)
function store.refresh(f, cb)
  http.get(f.url, { max = 8 << 20, retry = 1, headers = { ["User-Agent"] = "GlyphexOS/" .. gx.version .. " (feed reader)",
    Accept = "application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, */*;q=0.5" } }, function(body, err, status)
    if not body or (status and status >= 400) then
      f.error = body and trf("the server answered %d", status) or err
      cb(nil, f.error)
      return
    end
    local ok, d, e = pcall(store.parse, body, f.url)
    if not ok or not d then f.error = ok and e or tr("the feed could not be read"); cb(nil, f.error) return end
    f.error = nil
    f.site = d.site or f.site
    if not f.title or f.title == "" then f.title = d.title and flow.plain(d.title) or f.url:match("//([^/]+)") end
    f.checked = gx.time.now()
    local items = store.items(f)
    local known = {}
    for _, it in ipairs(items) do known[it.id] = it end
    local fresh = {}
    local first = #items == 0
    for k, it in ipairs(d.items) do
      local old = known[it.id]
      if old then
        if it.html ~= "" and not old.full then old.html = it.html end
        old.title = it.title
      else
        it.time = math.min(it.time or (gx.time.now() - k), gx.time.now())
        -- a feed just added starts with its newest ten unread, not with everything it ever said
        if first and k > 10 then it.read = true end
        fresh[#fresh + 1] = it
        known[it.id] = it
        items[#items + 1] = it
      end
    end
    table.sort(items, function(a, b) return (a.time or 0) > (b.time or 0) end)
    local k = #items
    while #items > KEEP and k > 0 do
      if items[k].read and not items[k].star then table.remove(items, k) end
      k = k - 1
    end
    while #items > KEEP * 2 do table.remove(items) end
    store.save_items(f)
    cb(fresh, nil, first)
  end)
end

--- all feeds, a few at a time: each(feed, i, n), done(new articles as { item, feed }, errors)
local busy
function store.refresh_all(each, done, list)
  if busy then return false end
  list = list or store.state.feeds
  local n, left, fresh, errors = #list, #list, {}, 0
  if n == 0 then if done then done({}, 0) end return true end
  busy = true
  for _, f in ipairs({ table.unpack(list) }) do
    store.refresh(f, function(new, err, first)
      left = left - 1
      if not new then errors = errors + 1
      elseif not first then for _, it in ipairs(new) do fresh[#fresh + 1] = { item = it, feed = f } end end
      if each then each(f, n - left, n) end
      if left == 0 then
        busy = false
        store.state.last = gx.time.now()
        store.save()
        if done then done(fresh, errors) end
      end
    end)
  end
  return true
end
function store.busy() return busy end

-- ---------------------------------------------------------------- finding feeds, OPML

--- a web address -> its feeds: cb({ { url, title } } | nil, err)
function store.discover(url, cb)
  if not url:match("^https?://") then url = "https://" .. url end
  http.get(url, { max = 4 << 20, retry = 1 }, function(body, err, status)
    if not body or status and status >= 400 then cb(nil, err or trf("the server answered %d", status)) return end
    local ok, d = pcall(store.parse, body, url)
    if ok and d and (#d.items > 0 or d.title) then cb({ { url = url, title = d.title and flow.plain(d.title) } }) return end
    local out, seen = {}, {}
    for tag in body:gmatch("<[lL][iI][nN][kK]%s[^>]*>") do
      local ty = tag:match('type=["\']([^"\']+)')
      if ty and (ty:find("rss") or ty:find("atom") or ty:find("feed%+json")) then
        local href = tag:match('href=["\']([^"\']+)')
        if href then
          href = http.resolve(url, gx.xml.text(href))
          if not seen[href] then seen[href] = true; out[#out + 1] = { url = href, title = gx.xml.text(tag:match('title="([^"]*)"') or tag:match("title='([^']*)'") or "") } end
        end
      end
    end
    if #out > 0 then cb(out) return end
    -- the usual places
    local tries = { "/feed", "/rss.xml", "/atom.xml", "/feed.xml", "/index.xml", "/rss" }
    local host = url:match("^(https?://[^/]+)")
    local function try(i)
      if not tries[i] then cb({}) return end
      http.get(host .. tries[i], { max = 4 << 20 }, function(b, _, st)
        local ok2, d2 = false, nil
        if b and (not st or st < 400) then ok2, d2 = pcall(store.parse, b, host .. tries[i]) end
        if ok2 and d2 then cb({ { url = host .. tries[i], title = d2.title and flow.plain(d2.title) } }) else try(i + 1) end
      end)
    end
    try(1)
  end)
end

local function esc(s) return (tostring(s or ""):gsub("&", "&amp;"):gsub('"', "&quot;"):gsub("<", "&lt;")) end
function store.opml()
  local out = { '<?xml version="1.0" encoding="UTF-8"?>', '<opml version="2.0">', "<head><title>GlyphexOS feeds</title></head>", "<body>" }
  for _, f in ipairs(store.state.feeds) do
    out[#out + 1] = ('<outline type="rss" text="%s" title="%s" xmlUrl="%s" htmlUrl="%s" category="%s"/>'):format(esc(f.title), esc(f.title), esc(f.url), esc(f.site), esc(f.folder))
  end
  out[#out + 1] = "</body>"
  out[#out + 1] = "</opml>"
  return table.concat(out, "\n")
end
function store.import_opml(t)
  local n = 0
  local function walk(x, folder)
    for _, c in ipairs(x) do
      if type(c) == "table" then
        local a = c.attr or {}
        local url = a.xmlurl or a.xmlUrl
        if c.tag == "outline" and url then
          if not store.find(url) then store.add(url, a.title or a.text, a.category and a.category ~= "" and a.category or folder); n = n + 1 end
        else walk(c, c.tag == "outline" and (a.title or a.text) or folder) end
      end
    end
  end
  walk(gx.xml.parse(t) or {}, nil)
  return n
end

-- ---------------------------------------------------------------- the whole article, pictures

--[[ The text of a web page: the element whose own paragraphs hold the most text.
     Good enough for news sites; the Browser app shows pages as they are. ]]
function store.extract(html)
  local root = gx.xml.parse(html)
  local best, score = nil, 0
  local BAD = { script = true, style = true, nav = true, header = true, footer = true, aside = true, form = true, noscript = true, svg = true, button = true, iframe = true }
  local function junk(n)
    local c = ((n.attr or {}).class or "") .. " " .. ((n.attr or {}).id or "")
    c = c:lower()
    return c:find("comment") or c:find("related") or c:find("newsletter") or c:find("share") or c:find("promo") or c:find("cookie") or c:find("sidebar") or c:find("advert")
  end
  local function walk(n)
    local own = 0
    for i = #n, 1, -1 do
      local c = n[i]
      if type(c) == "table" then
        if BAD[c.tag] or junk(c) then table.remove(n, i)
        else
          local w = walk(c)
          if c.tag == "p" or c.tag == "blockquote" or c.tag == "h2" or c.tag == "h3" or c.tag == "li" then own = own + #(text_of(c) or "")
          else own = own + w * 0.6 end
        end
      end
    end
    if n.tag == "article" or n.tag == "main" then own = own * 1.2 end
    if own > score and n.tag ~= "#root" and n.tag ~= "html" and n.tag ~= "body" then best, score = n, own end
    return own
  end
  walk(root)
  if not best or score < 400 then return nil end
  return markup(best)
end

function store.image_file(url) return gx.package.cache_dir .. "/img/" .. hash(url) end

return store

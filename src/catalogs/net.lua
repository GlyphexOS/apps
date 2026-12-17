--[[
Catalogs: addresses, signing in, and reading what a catalogue sends.

Every source gives pages of the same shape, whatever it speaks (OPDS 1 and 2,
the Internet Archive, Standard Ebooks, Wikisource, arXiv):

  { title, entries = { { title, sub, url } | { book = { title, author, about,
    cover, links = { { type, url, size, label } }, more = address } }, … },
    next = address, search = template or address of one, facets = { … } }
]]

local http = require("http")
local json = require("json")
local flow = require("flow")

local N = {}

-- ---------------------------------------------------------------- MD5 (Digest sign-in of calibre's server)

local function md5(msg)
  local K, R = {}, { 7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21 }
  for i = 0, 63 do K[i] = math.floor(math.abs(math.sin(i + 1)) * 4294967296) & 0xFFFFFFFF end
  local a0, b0, c0, d0 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476
  local len = #msg * 8
  msg = msg .. "\128" .. ("\0"):rep((55 - #msg) % 64) .. string.pack("<I8", len)
  for pos = 1, #msg, 64 do
    local M = { string.unpack("<" .. ("I4"):rep(16), msg, pos) }
    local a, b, c, d = a0, b0, c0, d0
    for i = 0, 63 do
      local f, g
      if i < 16 then f, g = (b & c) | (~b & d), i
      elseif i < 32 then f, g = (d & b) | (~d & c), (5 * i + 1) % 16
      elseif i < 48 then f, g = b ~ c ~ d, (3 * i + 5) % 16
      else f, g = c ~ (b | (~d & 0xFFFFFFFF)), (7 * i) % 16 end
      f = (f + a + K[i] + M[g + 1]) & 0xFFFFFFFF
      a, d, c = d, c, b
      local r = R[(i // 16) * 4 + i % 4 + 1]
      b = (b + ((f << r) | (f >> (32 - r)))) & 0xFFFFFFFF
    end
    a0, b0, c0, d0 = (a0 + a) & 0xFFFFFFFF, (b0 + b) & 0xFFFFFFFF, (c0 + c) & 0xFFFFFFFF, (d0 + d) & 0xFFFFFFFF
  end
  return (string.pack("<I4I4I4I4", a0, b0, c0, d0):gsub(".", function(x) return ("%02x"):format(x:byte()) end))
end
N.md5 = md5

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    for k = 0, 3 do
      local v = (n >> (18 - 6 * k)) & 63
      out[#out + 1] = (k == 2 and not b or k == 3 and not c) and "=" or B64:sub(v + 1, v + 1)
    end
  end
  return table.concat(out)
end

--- the header that signs in for an address: Basic, or Digest once the server has asked for it
local function auth(src, url, method)
  if not src.user or src.user == "" then return nil end
  local host = url:match("^%a+://([^/]+)")
  if src.url and host ~= src.url:match("^%a+://([^/]+)") then return nil end        -- the password goes to its own server only
  local d = src.digest
  if not d then return "Basic " .. base64(src.user .. ":" .. (src.password or "")) end
  d.nc = (d.nc or 0) + 1
  local uri = url:match("^%a+://[^/]+(.*)$")
  if uri == "" then uri = "/" end
  local nc, cnonce = ("%08x"):format(d.nc), ("%08x"):format(math.random(0, 0x7FFFFFFF))
  local ha1 = md5(src.user .. ":" .. d.realm .. ":" .. (src.password or ""))
  if d.algorithm == "md5-sess" then ha1 = md5(ha1 .. ":" .. d.nonce .. ":" .. cnonce) end
  local ha2 = md5((method or "GET") .. ":" .. uri)
  local r = d.qop and md5(table.concat({ ha1, d.nonce, nc, cnonce, "auth", ha2 }, ":")) or md5(ha1 .. ":" .. d.nonce .. ":" .. ha2)
  local h = ('Digest username="%s", realm="%s", nonce="%s", uri="%s", response="%s"'):format(src.user, d.realm, d.nonce, uri, r)
  if d.qop then h = h .. (', qop=auth, nc=%s, cnonce="%s"'):format(nc, cnonce) end
  if d.opaque then h = h .. (', opaque="%s"'):format(d.opaque) end
  if d.algorithm then h = h .. ", algorithm=" .. d.algorithm:upper() end
  return h
end

local function learn_digest(src, headers)
  local l = (headers or ""):match("\n[Ww][Ww][Ww]%-[Aa]uthenticate:%s*[Dd]igest%s+([^\r\n]+)")
  if not l then return false end
  local function v(k) return l:match(k .. '="([^"]*)"') or l:match(k .. "=([^,%s]+)") end
  src.digest = { realm = v("realm") or "", nonce = v("nonce") or "", qop = (v("qop") or ""):find("auth") and "auth" or nil, opaque = v("opaque"), algorithm = v("algorithm") and v("algorithm"):lower() or nil }
  return true
end

--- cb(body, err, final status, content type)
function N.get(src, url, cb, accept, again)
  local h = { Accept = accept or "application/atom+xml, application/opds+json, application/json, text/html;q=0.8, */*;q=0.5" }
  h.Authorization = auth(src, url)
  http.get(url, { headers = h, retry = 1, max = 10 << 20 }, function(body, err, status, headers)
    if status == 401 and not again and src.user and src.user ~= "" and learn_digest(src, headers) then N.get(src, url, cb, accept, true) return end
    if not body then cb(nil, err) return end
    if status == 401 or status == 403 then cb(nil, tr("the server wants a user name and password (or refuses these)"), status) return end
    if status and status >= 400 then cb(nil, trf("the server answered %d", status), status) return end
    local ty = (headers or ""):match("\n[Cc]ontent%-[Tt]ype:%s*([^\r\n;]+)")
    cb(body, nil, status, ty)
  end)
end
function N.headers(src, url) local a = auth(src, url); return a and { Authorization = a } or nil end
N.learn_digest = learn_digest

-- ---------------------------------------------------------------- formats

local TYPES = {
  ["application/epub+zip"] = "epub", ["application/x-kobo-epub+zip"] = "kepub", ["application/kepub+zip"] = "kepub", ["application/x-mobipocket-ebook"] = "mobi", ["application/vnd.amazon.ebook"] = "azw3",
  ["application/vnd.amazon.mobi8-ebook"] = "azw3", ["application/x-mobi8-ebook"] = "azw3", ["application/pdf"] = "pdf", ["application/x-cbz"] = "cbz", ["application/vnd.comicbook+zip"] = "cbz", ["application/x-cbr"] = "cbr",
  ["application/vnd.comicbook-rar"] = "cbr", ["application/fb2+zip"] = "fb2.zip", ["application/fb2"] = "fb2", ["application/x-fictionbook+xml"] = "fb2", ["text/fb2+xml"] = "fb2", ["text/plain"] = "txt",
  ["application/x-cbr-compressed"] = "cbr", ["application/zip"] = "cbz",
}
local RANK = { kepub = 1, epub = 2, cbz = 3, azw3 = 4, mobi = 5, fb2 = 6, ["fb2.zip"] = 7, cbr = 8, pdf = 9, txt = 10 }
function N.format(link)
  local ty = (link.type or ""):lower():match("^[^;]+") or ""
  return TYPES[ty] or (link.url or ""):lower():match("%.(kepub)%.epub$") or ({ epub = "epub", pdf = "pdf", mobi = "mobi", azw3 = "azw3", cbz = "cbz", cbr = "cbr", fb2 = "fb2", txt = "txt" })[(link.url or ""):lower():gsub("[?#].*$", ""):match("%.(%w+)$") or ""]
end
function N.sort_links(links)
  local out = {}
  for _, l in ipairs(links) do
    l.format = N.format(l)
    if l.format then out[#out + 1] = l end
  end
  table.sort(out, function(a, b)
    local x, y = RANK[a.format] or 20, RANK[b.format] or 20
    if x ~= y then return x < y end
    local function plain(l) return (l:find("no images") and 2 or 0) + (l:find("older") and 1 or 0) end       -- Gutenberg's variants
    local p, q = plain(a.label or ""), plain(b.label or "")
    if p ~= q then return p < q end
    return (a.label or "") < (b.label or "")
  end)
  return out
end

-- ---------------------------------------------------------------- OPDS

local function kids(n, tag) local o = {}; for _, c in ipairs(n) do if type(c) == "table" and c.tag == tag then o[#o + 1] = c end end return o end
local function text(n)
  if not n then return nil end
  local o = {}
  local function w(x) for _, c in ipairs(x) do if type(c) == "string" then o[#o + 1] = c else w(c) end end end
  w(n)
  local s = table.concat(o):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
  return s ~= "" and s or nil
end
local function is_feed(ty) ty = ty or ""; return ty:find("atom%+xml") ~= nil or ty:find("opds%+json") ~= nil end

local function opds1(root, base)
  local feed = kids(root, "feed")[1] or kids(root, "entry")[1] and { tag = "feed", kids(root, "entry")[1] }
  if not feed then return nil, tr("not a catalogue") end
  local out = { title = text(kids(feed, "title")[1]), entries = {}, facets = {} }
  for _, l in ipairs(kids(feed, "link")) do
    local a = l.attr
    local rel = a.rel or ""
    if rel == "next" then out.next = http.resolve(base, a.href)
    elseif rel == "search" then
      -- a template right here, or the address of a description that has one
      if (a.href or ""):find("{searchTerms}", 1, true) then out.search = http.resolve(base, a.href) elseif not out.search then out.search = http.resolve(base, a.href) end
    elseif rel:find("facet") then out.facets[#out.facets + 1] = { group = a.facetgroup or tr("Show"), title = a.title or "?", url = http.resolve(base, a.href), on = a.activefacet == "true" } end
  end
  for _, e in ipairs(kids(feed, "entry")) do
    local title = text(kids(e, "title")[1]) or "?"
    local links, nav, cover, thumb, more = {}, nil, nil, nil, nil
    for _, l in ipairs(kids(e, "link")) do
      local a = l.attr
      local rel, href = a.rel or "", a.href and http.resolve(base, a.href)
      if href then
        if rel:find("acquisition") and not rel:find("buy") and not rel:find("sample") and not rel:find("subscribe") and not rel:find("borrow") then links[#links + 1] = { type = a.type, url = href, size = tonumber(a.length), label = a.title }
        elseif rel:find("image/thumbnail") or rel:find("opds%-spec.org/thumbnail") or rel:find("x%-stanza%-cover%-image%-thumbnail") then thumb = href
        elseif rel:find("opds%-spec.org/image") or rel:find("cover") then cover = href
        elseif is_feed(a.type) or rel:find("subsection") or rel == "http://opds-spec.org/sort/new" or rel == "http://opds-spec.org/sort/popular" or rel:find("opds%-spec.org/featured") then
          if (a.type or ""):find("type=entry") then more = href elseif not nav then nav = href end
        elseif rel == "" and N.format({ type = a.type, url = href }) then links[#links + 1] = { type = a.type, url = href, size = tonumber(a.length), label = a.title } end
      end
    end
    local about = kids(e, "content")[1] or kids(e, "summary")[1]
    local about_text = about and (about.attr.type == "xhtml" and text(about) or flow.plain(text(about) or "")) or nil
    links = N.sort_links(links)
    if #links > 0 or more then
      local names = {}
      for _, a in ipairs(kids(e, "author")) do names[#names + 1] = text(kids(a, "name")[1]) end
      out.entries[#out.entries + 1] = { book = { title = title, author = #names > 0 and table.concat(names, ", ") or nil, about = about_text, cover = thumb or cover, big = cover, links = links, more = more,
        year = (text(kids(e, "issued")[1]) or ""):match("%d%d%d%d"), language = text(kids(e, "language")[1]), series = text(kids(e, "series")[1]) } }
    elseif nav and nav:find("gutenberg%.org/ebooks/%d+%.opds") then
      -- Project Gutenberg lists a book as a folder with its formats inside
      local id = nav:match("(%d+)%.opds")
      out.entries[#out.entries + 1] = { book = { title = title, author = about_text, links = {}, more = nav, cover = ("https://www.gutenberg.org/cache/epub/%s/pg%s.cover.medium.jpg"):format(id, id) } }
    elseif nav then out.entries[#out.entries + 1] = { title = title, sub = about_text ~= title and about_text or nil, url = nav, cover = thumb and thumb:find("^http") and thumb or nil } end
  end
  return out
end

local function opds2(j, base)
  local out = { title = j.metadata and j.metadata.title, entries = {}, facets = {} }
  local function links_of(list, rel) for _, l in ipairs(list or {}) do local r = type(l.rel) == "table" and table.concat(l.rel, " ") or l.rel or ""; if r:find(rel, 1, true) then return l end end end
  local nx, se = links_of(j.links, "next"), links_of(j.links, "search")
  if nx then out.next = http.resolve(base, nx.href) end
  if se then out.search = http.resolve(base, (se.href:gsub("{%?.-}", "?query={searchTerms}"))) end
  local function nav(list, head) for _, l in ipairs(list or {}) do out.entries[#out.entries + 1] = { title = (l.title or "?"), sub = head, url = http.resolve(base, l.href) } end end
  local function pubs(list)
    for _, p in ipairs(list or {}) do
      local m = p.metadata or {}
      local names = {}
      local au = m.author
      if type(au) == "string" then names[1] = au elseif type(au) == "table" then if au.name then au = { au } end for _, a in ipairs(au) do names[#names + 1] = type(a) == "table" and (type(a.name) == "table" and select(2, next(a.name)) or a.name) or a end end
      local links = {}
      for _, l in ipairs(p.links or {}) do local r = type(l.rel) == "table" and table.concat(l.rel, " ") or l.rel or ""; if r:find("acquisition") then links[#links + 1] = { type = l.type, url = http.resolve(base, l.href), label = l.title } end end
      local img = p.images and p.images[1]
      out.entries[#out.entries + 1] = { book = { title = type(m.title) == "table" and select(2, next(m.title)) or m.title or "?", author = table.concat(names, ", "), about = flow.plain(m.description or ""), cover = img and http.resolve(base, img.href), links = N.sort_links(links) } }
    end
  end
  nav(j.navigation)
  pubs(j.publications)
  for _, g in ipairs(j.groups or {}) do nav(g.navigation, g.metadata and g.metadata.title); pubs(g.publications) end
  for _, f in ipairs(j.facets or {}) do for _, l in ipairs(f.links or {}) do out.facets[#out.facets + 1] = { group = f.metadata and f.metadata.title or tr("Show"), title = l.title, url = http.resolve(base, l.href) } end end
  return out
end

-- ---------------------------------------------------------------- sources that are not OPDS

local KIND = {}

-- the Internet Archive: texts with an EPUB or PDF anybody may download
function KIND.archive(src, url, cb)
  local q, page, sort = url:match("q=([^&]*)"), tonumber(url:match("page=(%d+)")) or 1, url:match("sort=([^&]*)") or "downloads+desc"
  local u = ("https://archive.org/advancedsearch.php?q=%s&fl[]=identifier&fl[]=title&fl[]=creator&fl[]=year&fl[]=description&sort[]=%s&rows=24&page=%d&output=json"):format(q, sort, page)
  N.get(src, u, function(body, err)
    local j = body and json.decode(body)
    if not j or not j.response then cb(nil, err or "?") return end
    local out = { title = src.title, entries = {}, facets = {} }
    for _, d in ipairs(j.response.docs) do
      local au, ds = d.creator, d.description
      if type(au) == "table" then au = table.concat(au, ", ") end
      if type(ds) == "table" then ds = table.concat(ds, " ") end
      out.entries[#out.entries + 1] = { book = { title = d.title or d.identifier, author = au, year = d.year and tostring(d.year), about = ds and flow.plain(ds):sub(1, 1500), cover = "https://archive.org/services/img/" .. d.identifier, archive = d.identifier, links = {} } }
    end
    if j.response.numFound > page * 24 then out.next = ("archive:?q=%s&sort=%s&page=%d"):format(q, sort, page + 1) end
    cb(out)
  end)
end
function N.archive_files(src, b, cb)
  N.get(src, "https://archive.org/metadata/" .. b.archive .. "/files", function(body, err)
    local j = body and json.decode(body)
    if not j or not j.result then cb(nil, err) return end
    local links = {}
    for _, f in ipairs(j.result) do
      local ext = (f.name or ""):lower():match("%.(%w+)$")
      if ({ epub = 1, pdf = 1, mobi = 1, cbz = 1, cbr = 1, txt = 1 })[ext] and f.private ~= "true" and not f.name:find("_djvu%.txt$") and not f.name:find("_encrypted") then
        links[#links + 1] = { url = "https://archive.org/download/" .. b.archive .. "/" .. http.urlencode(f.name):gsub("%%2F", "/"), size = tonumber(f.size), label = f.format }
      end
    end
    b.links = N.sort_links(links)
    cb(b.links)
  end)
end

-- Standard Ebooks: its pages (the OPDS feed is for its patrons)
function KIND.standard(src, url, cb)
  N.get(src, url, function(body, err)
    if not body then cb(nil, err) return end
    local out = { title = src.title, entries = {}, facets = {} }
    for li in body:gmatch('<li typeof="schema:Book"(.-)</li>') do
      local path = li:match('about="([^"]+)"')
      local names = {}
      for n in li:gmatch('class="author".-property="schema:name">([^<]+)<') do names[#names + 1] = gx.xml.text(n) end
      if path then
        local slug = path:gsub("^/ebooks/", ""):gsub("/", "_")
        local b = "https://standardebooks.org" .. path .. "/downloads/" .. slug
        out.entries[#out.entries + 1] = { book = { title = gx.xml.text(li:match('property="schema:url"><span property="schema:name">([^<]+)') or slug), author = table.concat(names, ", "),
          cover = li:match('src="([^"]+cover[^"]*%.jpg)"') and "https://standardebooks.org" .. li:match('src="([^"]+cover[^"]*%.jpg)"') or nil, page = "https://standardebooks.org" .. path,
          links = { { url = b .. ".kepub.epub?source=download", format = "kepub", label = "Kobo" }, { url = b .. ".epub?source=download", format = "epub", label = "EPUB" } } } }
      end
    end
    local nx = body:match('<a href="([^"]+)" rel="next"') or body:match('rel="next" href="([^"]+)"')
    if nx then out.next = http.resolve("https://standardebooks.org", gx.xml.text(nx)) end
    if #out.entries == 0 then cb(nil, tr("Nothing found")) return end
    cb(out)
  end, "text/html, application/xhtml+xml")
end

-- Wikisource, in any language, made into EPUB by its export service
function KIND.wikisource(src, url, cb)
  local lang, q, off = url:match("lang=(%a+)"), url:match("q=([^&]*)"), tonumber(url:match("off=(%d+)")) or 0
  N.get(src, ("https://%s.wikisource.org/w/api.php?action=query&list=search&srsearch=%s&srnamespace=0&srlimit=20&sroffset=%d&format=json"):format(lang, q, off), function(body, err)
    local j = body and json.decode(body)
    if not j or not j.query then cb(nil, err or "?") return end
    local out = { title = src.title, entries = {}, facets = {} }
    for _, s in ipairs(j.query.search) do
      if not s.title:find("/") then
        out.entries[#out.entries + 1] = { book = { title = s.title, about = flow.plain(s.snippet or ""), links = { { url = "https://ws-export.wmcloud.org/?format=epub&lang=" .. lang .. "&page=" .. http.urlencode(s.title), format = "epub", label = "EPUB" } } } }
      end
    end
    if j.continue and j.continue.sroffset then out.next = ("wikisource:?lang=%s&q=%s&off=%d"):format(lang, q, j.continue.sroffset) end
    cb(out)
  end)
end

-- arXiv: papers as PDF
function KIND.arxiv(src, url, cb)
  N.get(src, url, function(body, err)
    if not body then cb(nil, err) return end
    local f = kids(gx.xml.parse(body), "feed")[1]
    if not f then cb(nil, "?") return end
    local out = { title = src.title, entries = {}, facets = {} }
    for _, e in ipairs(kids(f, "entry")) do
      local id = (text(kids(e, "id")[1]) or ""):match("abs/(.+)$")
      local names = {}
      for _, a in ipairs(kids(e, "author")) do names[#names + 1] = text(kids(a, "name")[1]) end
      if id then out.entries[#out.entries + 1] = { book = { title = text(kids(e, "title")[1]), author = table.concat(names, ", "), about = text(kids(e, "summary")[1]), year = (text(kids(e, "published")[1]) or ""):match("^%d+"),
        links = { { url = "https://arxiv.org/pdf/" .. id, format = "pdf", label = "PDF" } } } } end
    end
    local st = tonumber(url:match("start=(%d+)")) or 0
    if #out.entries == 25 then out.next = url:gsub("start=%d+", "start=" .. (st + 25)) end
    cb(out)
  end)
end

-- ---------------------------------------------------------------- a page of any source

function N.page(src, url, cb)
  local scheme = url:match("^(%a+):%?")
  local kind = scheme or src.kind
  if kind and KIND[kind] then KIND[kind](src, url, cb) return end
  N.get(src, url, function(body, err, status)
    if not body then cb(nil, err, status) return end
    local ok, out, e
    if body:match("^%s*{") then
      local j = json.decode(body)
      if j then ok, out, e = pcall(opds2, j, url) end
    else ok, out, e = pcall(function() return opds1(gx.xml.parse(body, true), url) end) end
    if not ok or not out then cb(nil, ok and e or tr("this is not a catalogue (OPDS)")) return end
    if src.search then out.search = src.search end
    cb(out)
  end)
end

--- the address of a search: cb(url | nil, err)
function N.search_url(src, page, text_, cb)
  local s = src.search or page and page.search or src.found_search
  if not s then cb(nil, tr("this catalogue has no search")) return end
  local q = http.urlencode(text_)
  if s:find("{searchTerms}", 1, true) then cb((s:gsub("{searchTerms}", function() return q end):gsub("{[^}]*}", ""))) return end
  N.get(src, s, function(body, err)
    local best
    for tag in (body or ""):gmatch("<[%w:]*Url%s[^>]*>") do
      local ty, t = tag:match('type="([^"]*)"') or "", tag:match('template="([^"]*)"')
      if t and (ty:find("atom") or ty:find("opds")) then best = gx.xml.text(t) if ty:find("acquisition") then break end end
    end
    if not best then cb(nil, err or tr("this catalogue has no search")) return end
    src.found_search = http.resolve(s, best)
    cb((src.found_search:gsub("{searchTerms}", function() return q end):gsub("{[^}]*}", "")))
  end, "application/opensearchdescription+xml, application/xml, */*")
end

return N

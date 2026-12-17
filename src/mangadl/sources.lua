--[[
Manga Downloads: where manga comes from.

A source answers four questions, each with a callback:
  src:list(kind, page, cb)      kind "popular" | "latest"       -> { manga, … }, more
  src:search(text, page, cb)                                    -> { manga, … }, more
  src:details(manga, cb)        fills in about, author, genres, status, chapters
  src:pages(chapter, cb)                                        -> { address, … }, headers

  manga   = { id, title, cover, url }
  chapter = { id, url, name, number, volume, group, time, lang }   newest first

Mihon's extensions are Android programs and cannot run here. But most of them
say the same thing about hundreds of sites: "this one is made with Madara" or
"… with MangaThemesia". The engines below speak those; which one a site uses
is found out from its first page. The list of sites comes from the same
extension repositories Mihon reads (old and new format). The app comes
without any source and without any repository: the user adds them.

Your own source: a Lua file in this app's folder sources/ that returns a table
with name, lang and the four functions above (docs/sources.md in the apps
repository).
]]

local http = require("http")
local json = require("json")
local D = require("dom")

local S = {}
S.ENGINE = {}

local AGENT = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Mobile Safari/537.36"

-- ---------------------------------------------------------------- helpers

local function get(src, url, cb, opts)
  opts = opts or {}
  local h = { ["User-Agent"] = AGENT, Accept = opts.accept or "text/html,application/xhtml+xml,*/*;q=0.8", ["Accept-Language"] = (src.lang and src.lang ~= "all" and (src.lang .. ",") or "") .. "en;q=0.7", Referer = (src.url or "") .. "/" }
  for k, v in pairs(opts.headers or {}) do h[k] = v end
  http.get(url, { method = opts.method, body = opts.body, content_type = opts.content_type, headers = h, retry = 1, max = 8 << 20 }, function(body, err, status, headers)
    if not body then cb(nil, err) return end
    if status and status >= 400 then
      if (status == 403 or status == 503) and (body:find("cf%-chl") or body:find("Just a moment") or (headers or ""):lower():find("cf%-mitigated")) then
        cb(nil, tr("this site checks for a real browser and does not let the reader in"), status)
      else cb(nil, trf("the site answered %d", status), status) end
      return
    end
    cb(body, nil, status)
  end)
end
S.get = get
local function page(src, url, cb, opts) get(src, url, function(b, err, st) if b then cb(D.parse(b), nil, b) else cb(nil, err, st) end end, opts) end
local function abs(src, u, base) return u and http.resolve(base or src.url .. "/", u) end

--- chapter and volume from a name
function S.number(name)
  local n = " " .. (name or ""):lower():gsub(",", ".") .. " "
  local vol = n:match("vol%a*%.?%s*(%d+%.?%d*)") or n:match("season%s*(%d+)") or n:match("tome?%s*(%d+)")
  local ch = n:match("ch%a*[%.%s%-:#]*(%d+%.?%d*)") or n:match("cap%a*[%.%s%-:#]*(%d+%.?%d*)") or n:match("episode[%.%s%-:#]*(%d+%.?%d*)") or n:match("ep[%.%s]*(%d+%.?%d*)") or n:match("bölüm%s*(%d+%.?%d*)") or n:match("глава%s*(%d+%.?%d*)") or n:match("#%s*(%d+%.?%d*)")
  if not ch then ch = n:gsub("vol%a*%.?%s*%d+%.?%d*", ""):match("(%d+%.?%d*)") end
  ch = ch and ch:gsub("%.$", "")
  return tonumber(ch), tonumber(vol and vol:gsub("%.$", "") or nil)
end

local MONTH = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
function S.date(s)
  if not s then return nil end
  local dates = require("dates")
  local l = s:lower()
  local n, unit = l:match("(%d+)%s*(%a+)%s+ago")
  if n then
    local k = unit:match("^min") and 60 or unit:match("^hour") and 3600 or unit:match("^day") and 86400 or unit:match("^week") and 604800 or unit:match("^month") and 2592000 or unit:match("^year") and 31536000 or 0
    return gx.time.now() - tonumber(n) * k
  end
  local y, m, d = l:match("(%d%d%d%d)[%-/%.](%d%d?)[%-/%.](%d%d?)")
  if not y then local mon; mon, d, y = l:match("(%a%a%a)%a*%.?%s+(%d%d?),?%s+(%d%d%d%d)"); if not mon then d, mon, y = l:match("(%d%d?)%s+(%a%a%a)%a*%.?,?%s+(%d%d%d%d)") end m = mon and MONTH[mon] end
  if not y then d, m, y = l:match("(%d%d?)[%-/%.](%d%d?)[%-/%.](%d%d%d%d)") end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if not (y and m and d) or m > 12 or d > 31 then return nil end
  return dates.days(y, m, d) * 86400
end

local function chapter(src, url, name, date)
  local n, v = S.number(name)
  return { id = url, url = url, name = name, number = n, volume = v, time = S.date(date), lang = src.lang }
end

local STATUS = { { "complet", "finished" }, { "finish", "finished" }, { "ongoing", "ongoing" }, { "publishing", "ongoing" }, { "releasing", "ongoing" }, { "hiatus", "hiatus" }, { "cancel", "cancelled" }, { "dropped", "cancelled" } }
function S.status(t) t = (t or ""):lower(); for _, s in ipairs(STATUS) do if t:find(s[1], 1, true) then return s[2] end end end

-- ---------------------------------------------------------------- MangaDex
-- Not preset: it speaks the site's public API, used when the user switched the
-- site on in a repository they added (Q.sources in store.lua).

local Dex = { id = "mangadex", name = "MangaDex", lang = "all", url = "https://mangadex.org", api = true, about = tr("Many languages, translated by volunteer groups") }
local API = "https://api.mangadex.org"
Dex.langs = { "en" }
local function dex(path, cb) http.json(API .. path, { headers = { ["User-Agent"] = "GlyphexOS/" .. (gx.version or "") .. " (manga reader)" }, retry = 2, max = 8 << 20 }, cb) end
local function dex_text(t, lang)
  if type(t) ~= "table" then return nil end
  return t[lang or "en"] or t.en or t["ja-ro"] or t["ko-ro"] or t["zh-ro"] or select(2, next(t))
end
local function dex_manga(d)
  local a = d.attributes
  local m = { id = d.id, url = "https://mangadex.org/title/" .. d.id, title = dex_text(a.title, gx.i18n.code), about = dex_text(a.description, gx.i18n.code), genres = {}, status = S.status(a.status), rtl = a.originalLanguage == "ja", nsfw = a.contentRating == "erotica" or a.contentRating == "pornographic" }
  for _, t in ipairs(a.altTitles or {}) do if t.en and not (a.title or {}).en then m.title = t.en break end end
  for _, t in ipairs(a.tags or {}) do m.genres[#m.genres + 1] = dex_text(t.attributes.name) end
  local names = {}
  for _, r in ipairs(d.relationships or {}) do
    if r.type == "cover_art" and r.attributes then m.cover = ("https://uploads.mangadex.org/covers/%s/%s.256.jpg"):format(d.id, r.attributes.fileName)
    elseif r.type == "author" and r.attributes then names[#names + 1] = r.attributes.name end
  end
  m.author = table.concat(names, ", ")
  return m
end
local function dex_langs(key)
  local o = {}
  for _, l in ipairs(Dex.langs) do o[#o + 1] = "&" .. key .. "[]=" .. l end
  return table.concat(o)
end
local function dex_list(query, pageno, cb)
  local ratings = "&contentRating[]=safe&contentRating[]=suggestive" .. (S.adult and "&contentRating[]=erotica&contentRating[]=pornographic" or "")
  dex(("/manga?limit=30&offset=%d&includes[]=cover_art&includes[]=author%s%s%s"):format((pageno - 1) * 30, ratings, dex_langs("availableTranslatedLanguage"), query), function(j, err)
    if not j then cb(nil, err) return end
    local out = {}
    for _, d in ipairs(j.data or {}) do out[#out + 1] = dex_manga(d) end
    cb(out, (j.offset or 0) + 30 < (j.total or 0))
  end)
end
function Dex:list(kind, p, cb) dex_list(kind == "latest" and "&order[latestUploadedChapter]=desc" or "&order[followedCount]=desc&hasAvailableChapters=true", p, cb) end
function Dex:search(q, p, cb) dex_list("&order[relevance]=desc&title=" .. http.urlencode(q), p, cb) end
function Dex:details(m, cb)
  local ch, seen = {}, 0
  local function feed(off)
    dex(("/manga/%s/feed?limit=500&offset=%d&order[chapter]=desc&order[volume]=desc&includes[]=scanlation_group&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic%s"):format(m.id, off, dex_langs("translatedLanguage")), function(j, err)
      if not j then cb(nil, err) return end
      for _, c in ipairs(j.data or {}) do
        local a = c.attributes
        seen = seen + 1
        if (a.pages or 0) > 0 and (a.externalUrl == nil or a.externalUrl == json.null) then
          local group
          for _, r in ipairs(c.relationships or {}) do if r.type == "scanlation_group" and r.attributes then group = r.attributes.name end end
          local num, vol = tonumber(a.chapter), tonumber(a.volume)
          local t = type(a.title) == "string" and a.title or ""
          ch[#ch + 1] = { id = c.id, name = (num and trf("Chapter %s", a.chapter) or tr("One-shot")) .. (t ~= "" and (" - " .. t) or ""), number = num, volume = vol, group = group, time = S.date(a.readableAt), lang = a.translatedLanguage, count = a.pages }
        end
      end
      if off + 500 < (j.total or 0) then feed(off + 500) return end
      m.chapters = ch
      m.elsewhere = #ch == 0 and seen > 0
      if m.about then cb(m) return end
      dex("/manga/" .. m.id .. "?includes[]=cover_art&includes[]=author", function(d) if d and d.data then for k, v in pairs(dex_manga(d.data)) do m[k] = v end end cb(m) end)
    end)
  end
  feed(0)
end
function Dex:pages(c, cb)
  dex("/at-home/server/" .. c.id, function(j, err)
    if not j or not j.chapter then cb(nil, err or "?") return end
    local out = {}
    local saver = S.data_saver and j.chapter.dataSaver and #j.chapter.dataSaver > 0
    for i, f in ipairs(saver and j.chapter.dataSaver or j.chapter.data) do out[i] = j.baseUrl .. (saver and "/data-saver/" or "/data/") .. j.chapter.hash .. "/" .. f end
    cb(out, {})
  end)
end
S.Dex = Dex
function S.is_dex(url) return (url or ""):match("^https?://[%w%.]*mangadex%.org") ~= nil end

-- ---------------------------------------------------------------- Madara (WordPress)

local M = {}
S.ENGINE.madara = M
local function madara_items(src, doc)
  local out, seen = {}, {}
  for _, it in ipairs(D.all(doc, "div.page-item-detail, div.c-tabs-item__content, div.manga__item, div.page-listing-item div.col-6")) do
    local a = D.one(it, "div.post-title a, h3 a, h4 a, h5 a") or D.one(it, "a")
    local href = abs(src, D.attr(a, "href"))
    if href and not seen[href] then
      seen[href] = true
      out[#out + 1] = { id = href, url = href, title = D.line(a) or D.attr(D.one(it, "a"), "title") or "?", cover = abs(src, D.image(D.one(it, "img"))) }
    end
  end
  return out
end
function M:list(kind, p, cb)
  local order = kind == "latest" and "latest" or "views"
  local dir = self.dir or "manga"
  local function try(path, again)
    page(self, ("%s/%s/%s?m_orderby=%s"):format(self.url, path, p > 1 and ("page/" .. p .. "/") or "", order), function(doc, err, raw)
      local list = doc and madara_items(self, doc) or {}
      if #list == 0 and again then
        -- the folder is named differently: take it from a link on the first page
        page(self, self.url .. "/", function(home)
          local first = home and madara_items(self, home)[1]
          local d = first and first.url:match("^https?://[^/]+/([^/]+)/")
          if d and d ~= path then self.dir = d; try(d) else cb(home and madara_items(self, home) or nil, err) end
        end)
        return
      end
      if not doc then cb(nil, err) return end
      cb(list, #list >= 10)
    end)
  end
  try(dir, p == 1)
end
function M:search(q, p, cb)
  page(self, ("%s/%s?s=%s&post_type=wp-manga"):format(self.url, p > 1 and ("page/" .. p .. "/") or "", http.urlencode(q)), function(doc, err)
    if not doc then cb(nil, err) return end
    local l = madara_items(self, doc)
    cb(l, #l >= 10)
  end)
end
local function madara_chapters(src, doc, base)
  local out = {}
  for _, li in ipairs(D.all(doc, "li.wp-manga-chapter")) do
    local a = D.one(li, "a")
    local href = abs(src, D.attr(a, "href"), base)
    if href and href ~= "#" and not (D.attr(li, "class") or ""):find("premium%-block") then
      out[#out + 1] = chapter(src, href:gsub("%?style=%w+", ""), D.line(a) or "?", D.line(D.one(li, "span.chapter-release-date")) or D.attr(D.one(li, "span.chapter-release-date a"), "title"))
    end
  end
  return out
end
function M:details(m, cb)
  page(self, m.url, function(doc, err, raw)
    if not doc then cb(nil, err) return end
    m.cover = abs(self, D.image(D.one(doc, "div.summary_image img"))) or m.cover
    m.about = D.text(D.one(doc, "div.description-summary div.summary__content, div.summary_content div.post-content_item div p, div.manga-excerpt"))
    m.author = D.line(D.one(doc, "div.author-content a")) or D.line(D.one(doc, "div.artist-content a"))
    m.genres = {}
    for _, g in ipairs(D.all(doc, "div.genres-content a")) do m.genres[#m.genres + 1] = D.line(g) end
    for _, s in ipairs(D.all(doc, "div.post-status div.summary-content, div.post-content_item div.summary-content")) do m.status = m.status or S.status(D.line(s)) end
    local ch = madara_chapters(self, doc, m.url)
    if #ch > 0 then m.chapters = ch; cb(m) return end
    -- the list comes with a second request: the new address, then the old one
    local base = m.url:gsub("/*$", "/")
    page(self, base .. "ajax/chapters/", function(d2)
      local c2 = d2 and madara_chapters(self, d2, m.url) or {}
      if #c2 > 0 then m.chapters = c2; cb(m) return end
      local id = raw and (raw:match('data%-id="(%d+)"') or raw:match('"manga_id":"?(%d+)'))
      if not id then m.chapters = {}; cb(m) return end
      page(self, self.url .. "/wp-admin/admin-ajax.php", function(d3)
        m.chapters = d3 and madara_chapters(self, d3, m.url) or {}
        cb(m)
      end, { method = "POST", body = "action=manga_get_chapters&manga=" .. id, content_type = "application/x-www-form-urlencoded", headers = { ["X-Requested-With"] = "XMLHttpRequest" } })
    end, { method = "POST", body = "", content_type = "application/x-www-form-urlencoded", headers = { ["X-Requested-With"] = "XMLHttpRequest" } })
  end)
end
function M:pages(c, cb)
  page(self, c.url .. (c.url:find("?", 1, true) and "&" or "?") .. "style=list", function(doc, err, raw)
    if not doc then cb(nil, err) return end
    local out, seen = {}, {}
    for _, i in ipairs(D.all(doc, "div.page-break img, div.reading-content img, li.blocks-gallery-item img, div.text-left img")) do
      local u = abs(self, D.image(i), c.url)
      if u and not seen[u] then seen[u] = true; out[#out + 1] = u end
    end
    if #out == 0 and raw:find("chapter%-protector") then cb(nil, tr("this chapter is encrypted by the site")) return end
    cb(#out > 0 and out or nil, #out > 0 and { Referer = c.url } or tr("no pages found"))
  end)
end

-- ---------------------------------------------------------------- MangaThemesia (WordPress)

local T = {}
S.ENGINE.mangathemesia = T
local function themesia_items(src, doc)
  local out, seen = {}, {}
  for _, it in ipairs(D.all(doc, "div.listupd div.bsx, div.listupd div.bs, div.utao div.uta, div.listo div.bsx")) do
    local a = D.one(it, "a")
    local href = abs(src, D.attr(a, "href"))
    if href and not seen[href] then
      seen[href] = true
      out[#out + 1] = { id = href, url = href, title = D.line(D.one(it, "div.tt")) or D.attr(a, "title") or D.line(a) or "?", cover = abs(src, D.image(D.one(it, "img"))) }
    end
  end
  return out
end
function T:list(kind, p, cb)
  local function try(dir, again)
    page(self, ("%s/%s/?page=%d&order=%s"):format(self.url, dir, p, kind == "latest" and "update" or "popular"), function(doc, err, st)
      local l = doc and themesia_items(self, doc) or {}
      if #l == 0 and again then
        page(self, self.url .. "/", function(home)
          local x = home and themesia_items(self, home)[1]
          local d = x and x.url:match("^https?://[^/]+/([^/]+)/")
          if d and d ~= dir then self.dir = d; try(d) else cb(home and themesia_items(self, home) or nil, err) end
        end)
        return
      end
      if not doc then cb(nil, err) return end
      cb(l, #l >= 10)
    end)
  end
  try(self.dir or "manga", p == 1)
end
function T:search(q, p, cb)
  page(self, ("%s/%s?s=%s"):format(self.url, p > 1 and ("page/" .. p .. "/") or "", http.urlencode(q)), function(doc, err)
    if not doc then cb(nil, err) return end
    local l = themesia_items(self, doc)
    cb(l, #l >= 10)
  end)
end
function T:details(m, cb)
  page(self, m.url, function(doc, err)
    if not doc then cb(nil, err) return end
    m.cover = abs(self, D.image(D.one(doc, "div.thumb img, div.infomanga div.thumb img"))) or m.cover
    m.about = D.text(D.one(doc, "div.entry-content[itemprop=description], div.desc, div.entry-content"))
    m.genres = {}
    for _, g in ipairs(D.all(doc, "span.mgen a, div.mgen a, div.gnr a, div.seriestugenre a")) do m.genres[#m.genres + 1] = D.line(g) end
    for _, r in ipairs(D.all(doc, "div.tsinfo div.imptdt, div.fmed, table.infotable tr, div.spe span")) do
      local l = (D.line(r) or ""):lower()
      if l:find("status") then m.status = m.status or S.status(l) elseif l:find("author") then m.author = m.author or (D.line(r) or ""):gsub("^[Aa]uthor%(?s?%)?:?%s*", "") end
    end
    m.chapters = {}
    for _, li in ipairs(D.all(doc, "div#chapterlist li, div.eplister li, div.bxcl li, ul.clstyle li")) do
      local a = D.one(li, "a")
      local href = abs(self, D.attr(a, "href"), m.url)
      if href and not href:find("#$") then m.chapters[#m.chapters + 1] = chapter(self, href, D.line(D.one(li, "span.chapternum, div.lch a")) or D.line(a) or "?", D.line(D.one(li, "span.chapterdate"))) end
    end
    cb(m)
  end)
end
function T:pages(c, cb)
  page(self, c.url, function(doc, err, raw)
    if not doc then cb(nil, err) return end
    local out = {}
    local blob = raw:match("ts_reader%.run%((%b{})%)") or (raw:match('src="data:text/javascript;base64,([%w+/=]+)"') and nil)
    local j = blob and json.decode(blob)
    if j and j.sources and j.sources[1] then for _, u in ipairs(j.sources[1].images or {}) do out[#out + 1] = abs(self, u, c.url) end end
    if #out == 0 then for _, i in ipairs(D.all(doc, "div#readerarea img")) do local u = abs(self, D.image(i), c.url); if u then out[#out + 1] = u end end end
    cb(#out > 0 and out or nil, #out > 0 and { Referer = c.url } or tr("no pages found"))
  end)
end

-- ---------------------------------------------------------------- sites of no known make

--[[ Guessing: links with a picture are titles, links that say "chapter" are chapters, and
     the run of large pictures on a chapter's page is the chapter. Works on many plain sites. ]]
local G = {}
S.ENGINE.generic = G
local function generic_items(src, doc)
  local out, seen = {}, {}
  local host = src.url:match("//([^/]+)")
  for _, a in ipairs(D.all(doc, "a")) do
    local img = D.one(a, "img")
    local href = abs(src, D.attr(a, "href"))
    if href and not seen[href] and href:find(host, 1, true) and href:match("//[^/]+/[^/]+/[^/?]+") and not href:lower():find("chap") then
      local title = img and (D.attr(a, "title") or D.attr(img, "alt") or D.attr(img, "title"))
      if img and title and title:match("%S") and #title > 1 then seen[href] = true; out[#out + 1] = { id = href, url = href, title = title:gsub("%s+[Mm]anga%s+[Cc]over$", ""):gsub("%s+[Cc]over$", ""), cover = abs(src, D.image(img)) } end
    end
  end
  return out
end
function G:list(kind, p, cb) page(self, p == 1 and self.url .. "/" or self.url .. "/?page=" .. p, function(doc, err) if not doc then cb(nil, err) return end local l = generic_items(self, doc); cb(l, p == 1 and false) end) end
function G:search(q, p, cb)
  local tries = { "/?s=%s", "/search?q=%s", "/search?keyword=%s", "/search/%s", "/search?query=%s" }
  local function try(i)
    if not tries[i] then cb({}, false) return end
    page(self, self.url .. tries[i]:format(http.urlencode(q)), function(doc)
      local l = {}
      local w = q:lower():match("%S+") or ""
      for _, m in ipairs(doc and generic_items(self, doc) or {}) do if m.title:lower():find(w, 1, true) then l[#l + 1] = m end end
      if #l > 0 then cb(l, false) else try(i + 1) end
    end)
  end
  try(1)
end
function G:details(m, cb)
  page(self, m.url, function(doc, err, raw)
    if not doc then cb(nil, err) return end
    m.about = D.attr(D.one(doc, "meta[name=description]"), "content") or D.attr(D.one(doc, "meta[property=og:description]"), "content")
    m.cover = D.attr(D.one(doc, "meta[property=og:image]"), "content") or m.cover
    m.genres = {}
    m.chapters = {}
    local seen = {}
    for _, a in ipairs(D.all(doc, "a")) do
      local href, t = abs(self, D.attr(a, "href"), m.url), D.line(a)
      local l = (href or ""):lower()
      if href and t and not seen[href] and (l:find("chap") or l:find("/ch[%-_/]") or l:find("episode") or l:find("capitulo") or l:find("/c%d") or l:find("/read/")) and (t:find("%d")) then
        seen[href] = true
        m.chapters[#m.chapters + 1] = chapter(self, href, (t:gsub("%s*%d%d?/%d%d?/%d%d%d%d.*$", ""):gsub("%s*%d%d%d%d%-%d%d%-%d%d.*$", "")):sub(1, 120), t)
      end
    end
    cb(m)
  end)
end
function G:pages(c, cb)
  page(self, c.url, function(doc, err, raw)
    if not doc then cb(nil, err) return end
    -- the element that holds the most pictures of its own
    local best, n = nil, 0
    local function other(u) u = u:lower(); for _, w in ipairs({ "logo", "avatar", "%.gif", "%.svg", "cover", "thumb", "icon", "banner", "title%-", "/ads", "emoji" }) do if u:find(w) then return true end end end
    local function walk(x)
      local k = 0
      for _, y in ipairs(x) do if type(y) == "table" then
        if y.tag == "img" then k = k + 1 else k = k + (walk(y) == 1 and #D.all(y, "img") == 1 and 1 or 0) end
      end end
      if k > n then best, n = x, k end
      return k
    end
    walk(doc)
    local out, seen = {}, {}
    for _, i in ipairs(best and D.all(best, "img") or {}) do
      local u = abs(self, D.image(i), c.url)
      if u and not seen[u] and not other(u) then seen[u] = true; out[#out + 1] = u end
    end
    if #out < 3 then
      -- addresses inside a script
      out, seen = {}, {}
      for u in raw:gsub("\\+/", "/"):gsub("\\+u0026", "&"):gsub('\\+"', '"'):gmatch('"(https?://[^"%s]+%.[jpw][pne][egb][gp]?[^"%s]*)"') do if not seen[u] and not other(u) then seen[u] = true; out[#out + 1] = u end end
    end
    cb(#out > 0 and out or nil, #out > 0 and { Referer = c.url } or tr("no pages found"))
  end)
end

-- ---------------------------------------------------------------- what a site is made with

function S.detect(src, cb)
  get(src, src.url .. "/", function(body, err)
    if not body then cb(nil, err) return end
    local l = body:lower()
    if l:find("themes/madara") or l:find("wp%-manga") or l:find("madara%-core") or l:find("manga_get_chapters") then cb("madara")
    elseif l:find("ts_reader") or l:find("themesia") or l:find('class="bsx"') or l:find("mangareader/assets") or l:find("themes/mangastream") then cb("mangathemesia")
    else cb("generic") end
  end)
end

local function make(t)
  local e = S.ENGINE[t.engine or ""]
  if e then setmetatable(t, { __index = e }) end
  return t
end
--- ready to use: finds out the engine first when it is not known. cb(src | nil, err)
function S.ready(src, cb)
  if src.list ~= nil and (src.api or src.engine or src.own) then cb(src) return end
  if src.engine then cb(make(src)) return end
  S.detect(src, function(e, err)
    if not e then cb(nil, err) return end
    src.engine = e
    make(src)
    if src.on_detect then src.on_detect(src) end
    cb(src)
  end)
end

-- ---------------------------------------------------------------- extension repositories

--- an index of extensions (Mihon's old and new format) -> { name, sources = { { id, name, lang, url, nsfw } } }
function S.parse_index(body)
  local j = json.decode(body)
  if type(j) ~= "table" then return nil, tr("not an extension repository") end
  local out = { sources = {} }
  local seen = {}
  local function add(x, name, url, lang, nsfw)
    if not url or url == "" then return end
    url = url:match("^%s*(https?://[^,%s]+)")                     -- some list several addresses
    if not url then return end
    url = url:gsub("/+$", "")
    local key = url .. "|" .. (lang or "")
    if seen[key] then return end
    seen[key] = true
    out.sources[#out.sources + 1] = { id = tostring(x.id or key), name = name or url, lang = lang or "all", url = url, nsfw = nsfw or nil }
  end
  if j.extensionList then
    out.name = j.name
    for _, e in ipairs(j.extensionList.extensions or {}) do
      local warn = e.contentWarning or ""
      for _, s in ipairs(e.sources or {}) do add(s, s.name or e.name, s.homeUrl, s.language, warn:find("NSFW") ~= nil or warn:find("MIXED") ~= nil) end
    end
  elseif j[1] then
    for _, e in ipairs(j) do for _, s in ipairs(e.sources or {}) do add(s, s.name or e.name, s.baseUrl, s.lang, e.nsfw == 1) end end
  else return nil, tr("not an extension repository") end
  if #out.sources == 0 then return nil, tr("no sources in it") end
  return out
end

--- read a repository by the address used in Mihon. cb(index | nil, err)
function S.read_repo(url, cb)
  url = url:gsub("%s", "")
  if not url:match("^https?://") then url = "https://" .. url end
  -- a GitHub page: its raw files
  local owner, repo = url:match("^https?://github%.com/([^/]+)/([^/#?]+)")
  local base = url:gsub("/[^/]*%.json$", ""):gsub("/+$", "")
  if owner then base = ("https://raw.githubusercontent.com/%s/%s/repo"):format(owner, repo) end
  local tries = { base .. "/index.min.json", base .. "/index.json" }
  if url:match("%.json$") and not owner then table.insert(tries, 1, url) end
  local last
  local function try(i, best)
    if not tries[i] then if best then cb(best) else cb(nil, last or tr("not an extension repository")) end return end
    http.get(tries[i], { max = 16 << 20, retry = 1 }, function(body, err, st)
      if not body or st >= 400 then last = err or trf("the server answered %d", st); try(i + 1, best) return end
      local r, e = S.parse_index(body)
      if not r then last = e; try(i + 1, best) return end
      r.url = tries[i]
      -- an index that only says "please update" has one or two entries: look at the other file too
      if #r.sources < 5 and tries[i + 1] then try(i + 1, best or r) return end
      if best and #best.sources > #r.sources then r = best end
      cb(r)
    end)
  end
  try(1)
end

-- ---------------------------------------------------------------- sources written in Lua

function S.own()
  local out = {}
  for _, f in ipairs(gx.fs.list(gx.package.data_dir .. "/sources") or {}) do
    if f.name:match("%.lua$") then
      local code = gx.fs.read("sources/" .. f.name)
      local fn, err = load(code or "", "@" .. f.name, "t")
      local ok, t = false, err
      if fn then ok, t = pcall(fn, { get = get, dom = D, http = http, json = json, number = S.number, date = S.date, engines = S.ENGINE }) end
      if ok and type(t) == "table" and t.name then
        t.id = t.id or ("lua:" .. f.name)
        t.own = true
        t.lang = t.lang or "all"
        if t.engine then make(t) end
        out[#out + 1] = t
      else gx.warn("source " .. f.name .. ": " .. tostring(t)) end
    end
  end
  return out
end

return S

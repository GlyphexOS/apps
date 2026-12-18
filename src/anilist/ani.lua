--[[
AniList: talking to graphql.anilist.co, what is kept on the reader, and the
sync of what you read here.

  state.json     account, settings, matches of your series to AniList, queue
  lists.json     your manga lists as they were last loaded
  covers/        cover pictures (cache)

AniList allows 90 requests a minute (30 when it is busy); this app makes one
to load the lists and one to send changes, however many there are.
]]

local http = require("http")
local json = require("json")

local A = {}
local API = "https://graphql.anilist.co"

A.state = { opt = { background = true, minutes = 60, auto = true, adult = false, title = "userPreferred", private = false }, matches = {}, sent = {}, log = {} }
do
  local t = json.decode(gx.fs.read("state.json") or "")
  if type(t) == "table" then
    for k, v in pairs(t) do if k == "opt" then for a, b in pairs(v) do A.state.opt[a] = b end else A.state[k] = v end end
  end
end
function A.save() gx.fs.write("state.json", json.encode(A.state)) end
function A.log(text)
  table.insert(A.state.log, 1, { time = gx.time.now(), text = text })
  while #A.state.log > 60 do table.remove(A.state.log) end
end
function A.signed_in() return A.state.token ~= nil end
function A.user() return A.state.user end

-- ---------------------------------------------------------------- requests

local wait_until = 0
local function null_free(v)
  if v == json.null then return nil end
  if type(v) == "table" then for k, x in pairs(v) do v[k] = null_free(x) end end
  return v
end
function A.query(q, vars, cb)
  if gx.time.now() < wait_until then cb(nil, tr("AniList asks to wait a minute; try again shortly.")) return end
  local h = {}
  if A.state.token then h.Authorization = "Bearer " .. A.state.token end
  http.post(API, { query = q, variables = vars or {} }, { headers = h, retry = 1, max = 12 << 20 }, function(j, err, status)
    if status == 429 then wait_until = gx.time.now() + 60 end
    if not j then
      if status == 400 and err and err:lower():find("invalid token") then err = tr("The sign-in has run out. Sign in again in Settings.") end
      cb(nil, err)
      return
    end
    if not j.data or j.data == json.null then cb(nil, j.errors and j.errors[1] and j.errors[1].message or "?") return end
    cb(null_free(j.data))
  end)
end

local MEDIA = [[id title { romaji english native userPreferred } synonyms chapters volumes status format averageScore genres countryOfOrigin isAdult
  startDate { year } coverImage { large extraLarge }]]
local ENTRY = [[id mediaId status score(format: POINT_100) progress progressVolumes repeat private notes updatedAt startedAt { year month day } completedAt { year month day }]]
A.MEDIA = MEDIA

function A.title(m)
  local t = m.title or {}
  return t[A.state.opt.title] or t.userPreferred or t.english or t.romaji or t.native or "?"
end

-- ---------------------------------------------------------------- the account

--- sign in with a token (checked), cb(user | nil, err)
function A.sign_in(token, cb)
  token = token:gsub("%s", ""):gsub("^.*access_token=", ""):gsub("&.*$", "")
  local old = A.state.token
  A.state.token = token
  A.query("query { Viewer { id name mediaListOptions { scoreFormat } statistics { manga { count chaptersRead } } } }", {}, function(d, err)
    if not d or not d.Viewer then A.state.token = old; cb(nil, err or "?") return end
    A.state.user = { id = d.Viewer.id, name = d.Viewer.name, score = d.Viewer.mediaListOptions and d.Viewer.mediaListOptions.scoreFormat }
    A.save()
    cb(A.state.user)
  end)
end
--- only look: somebody's public lists
function A.use_name(name, cb)
  A.query("query ($n: String) { User(name: $n) { id name mediaListOptions { scoreFormat } } }", { n = name }, function(d, err)
    if not d or not d.User then cb(nil, err or tr("no such user")) return end
    A.state.user = { id = d.User.id, name = d.User.name, score = d.User.mediaListOptions and d.User.mediaListOptions.scoreFormat }
    A.state.token = nil
    A.save()
    cb(A.state.user)
  end)
end
function A.sign_out() A.state.token, A.state.user = nil, nil; A.entries = {}; gx.fs.remove("lists.json"); A.save() end

-- ---------------------------------------------------------------- the lists

A.STATUS = { "CURRENT", "PLANNING", "COMPLETED", "PAUSED", "DROPPED", "REPEATING" }
A.STATUS_NAME = { CURRENT = tr("Reading"), PLANNING = tr("Plan to read"), COMPLETED = tr("Completed"), PAUSED = tr("Paused"), DROPPED = tr("Dropped"), REPEATING = tr("Rereading") }

A.entries = {}                   -- media id -> entry (with .media)
do
  local t = json.decode(gx.fs.read("lists.json") or "")
  for _, e in ipairs(type(t) == "table" and t or {}) do A.entries[e.mediaId] = e end
end
local function save_lists()
  local l = {}
  for _, e in pairs(A.entries) do l[#l + 1] = e end
  gx.fs.write("lists.json", json.encode(json.array(l)))
end
function A.list(status)
  local out = {}
  for _, e in pairs(A.entries) do if e.status == status then out[#out + 1] = e end end
  table.sort(out, function(a, b) return (a.updatedAt or 0) > (b.updatedAt or 0) end)
  return out
end
function A.load_lists(cb)
  if not A.state.user then cb(nil, tr("Not signed in")) return end
  A.query("query ($id: Int) { MediaListCollection(userId: $id, type: MANGA) { lists { isCustomList entries { " .. ENTRY .. " media { " .. MEDIA .. " } } } } }", { id = A.state.user.id }, function(d, err)
    if not d or not d.MediaListCollection then cb(nil, err) return end
    local e = {}
    for _, l in ipairs(d.MediaListCollection.lists or {}) do for _, x in ipairs(l.entries or {}) do if x.media then e[x.mediaId] = x end end end
    A.entries = e
    A.state.loaded = gx.time.now()
    save_lists()
    A.save()
    cb(true)
  end)
end

--- send changes: { { media, fields = { status, progress, progressVolumes, score, notes, private, repeat_, startedAt, completedAt } } }; one request
function A.push(changes, cb)
  if #changes == 0 then cb(true) return end
  local defs, body, vars = {}, {}, {}
  for i, c in ipairs(changes) do
    local f = c.fields
    local args = { "mediaId: $m" .. i }
    defs[#defs + 1] = "$m" .. i .. ": Int"
    vars["m" .. i] = c.media.id
    local function add(name, ty, v, arg)
      if v == nil then return end
      defs[#defs + 1] = "$" .. name .. i .. ": " .. ty
      vars[name .. i] = v
      args[#args + 1] = (arg or name) .. ": $" .. name .. i
    end
    add("status", "MediaListStatus", f.status)
    add("progress", "Int", f.progress)
    add("progressVolumes", "Int", f.progressVolumes)
    add("scoreRaw", "Int", f.score)
    add("notes", "String", f.notes)
    add("private", "Boolean", f.private)
    add("rep", "Int", f.repeats, "repeat")
    add("startedAt", "FuzzyDateInput", f.startedAt)
    add("completedAt", "FuzzyDateInput", f.completedAt)
    body[#body + 1] = ("e%d: SaveMediaListEntry(%s) { %s }"):format(i, table.concat(args, ", "), ENTRY)
  end
  A.query("mutation (" .. table.concat(defs, ", ") .. ") { " .. table.concat(body, "\n") .. " }", vars, function(d, err)
    if not d then cb(nil, err) return end
    for i, c in ipairs(changes) do
      local e = d["e" .. i]
      if e then e.media = c.media; A.entries[c.media.id] = e end
    end
    save_lists()
    cb(true)
  end)
end
function A.delete(entry, cb)
  A.query("mutation ($id: Int) { DeleteMediaListEntry(id: $id) { deleted } }", { id = entry.id }, function(d, err)
    if not d then cb(nil, err) return end
    A.entries[entry.mediaId] = nil
    save_lists()
    cb(true)
  end)
end

-- ---------------------------------------------------------------- finding manga

function A.page(args, vars, page, cb)
  vars.page = page
  local defs = { "$page: Int" }
  for k in pairs(vars) do if k ~= "page" then defs[#defs + 1] = ({ search = "$search: String", genre = "$genre: [String]", sort = "$sort: [MediaSort]", country = "$country: CountryCode", status = "$status: MediaStatus", year = "$year: FuzzyDateInt" })[k] end end
  A.query(("query (%s) { Page(page: $page, perPage: 30) { pageInfo { hasNextPage } media(type: MANGA, %s%s) { %s popularity } } }"):format(table.concat(defs, ", "), args,
    A.state.opt.adult and "" or ", isAdult: false", MEDIA), vars, function(d, err)
    if not d then cb(nil, err) return end
    cb(d.Page.media or {}, d.Page.pageInfo and d.Page.pageInfo.hasNextPage)
  end)
end
function A.search(text, page, cb) A.page("search: $search, sort: [SEARCH_MATCH, POPULARITY_DESC]", { search = text }, page, cb) end
function A.details(id, cb)
  A.query([[query ($id: Int) { Media(id: $id) { ]] .. MEDIA .. [[ description(asHtml: false) popularity favourites siteUrl endDate { year } tags { name rank isMediaSpoiler }
    staff(perPage: 6) { edges { role node { name { full } } } }
    externalLinks { site url }
    relations { edges { relationType(version: 2) node { type ]] .. MEDIA .. [[ } } }
    recommendations(perPage: 10, sort: RATING_DESC) { nodes { mediaRecommendation { type ]] .. MEDIA .. [[ } } } } }]], { id = id }, function(d, err) cb(d and d.Media, err) end)
end
function A.stats(cb)
  A.query([[query ($id: Int) { User(id: $id) { statistics { manga { count chaptersRead volumesRead meanScore genres(limit: 8, sort: COUNT_DESC) { genre count } statuses { status count } releaseYears(limit: 6, sort: COUNT_DESC) { releaseYear count } } } } }]],
    { id = A.state.user.id }, function(d, err) cb(d and d.User and d.User.statistics.manga, err) end)
end

-- ---------------------------------------------------------------- what is read on this reader

local function numbers(b)
  local n = (b.number or "") .. " "
  local ch = n:match("[Cc]h%a*%.?%s*(%d+%.?%d*)") or n:match("[Cc]hapter%s*(%d+%.?%d*)")
  local vol = n:match("[Vv]ol%a*%.?%s*(%d+)")
  if not ch and not vol then
    local name = " " .. (b.path:match("([^/]+)%.%w+$") or "")
    ch = name:match("[Cc]h%a*%.?%s*(%d+%.?%d*)") or name:match("[^%a][Cc](%d+%.?%d*)")
    vol = name:match("[Vv]ol%a*%.?%s*(%d+)") or name:match("[^%a][Vv](%d+)")
    if not ch and not vol then ch = n:match("(%d+%.?%d*)") end
  end
  return tonumber(ch), tonumber(vol)
end

--- { { name, chapters, volumes (read), total, last (time), started } } from the library's comics
function A.local_series()
  local out = {}
  for _, s in ipairs(gx.books.series("comic")) do
    local x = { name = s.name, chapters = 0, volumes = 0, count = #s.books, last = 0, started = false, cover = s.cover, unread = 0 }
    for _, b in ipairs(s.books) do
      local ch, vol = numbers(b)
      if b.status == "finished" then
        if ch then x.chapters = math.max(x.chapters, math.floor(ch)) elseif vol then x.volumes = math.max(x.volumes, vol) end
        x.started = true
      elseif b.status == "reading" then x.started = true
      else x.unread = x.unread + 1 end
      x.last = math.max(x.last, b.last_read or 0)
    end
    out[#out + 1] = x
  end
  table.sort(out, function(a, b) return a.last > b.last end)
  return out
end

local function plain(s) return (s or ""):lower():gsub("[%s%p]", "") end
--- how alike a name and a manga's titles are, 0–1
function A.alike(name, m)
  local n = plain(name)
  local best = 0
  local list = { m.title.romaji or "", m.title.english or "", m.title.native or "" }
  for _, s in ipairs(m.synonyms or {}) do list[#list + 1] = s end
  for _, t in ipairs(list) do
    local p = plain(t)
    if p ~= "" then
      if p == n then return 1 end
      if #p > 5 and #n > 5 and (p:sub(1, #n) == n or n:sub(1, #p) == p) then best = math.max(best, math.min(#p, #n) / math.max(#p, #n) * 0.95) end
    end
  end
  return best
end

--- find the manga of a series: first in your own lists, then on AniList. cb(media | nil, err)
function A.match(name, cb)
  local best, score
  for _, e in pairs(A.entries) do
    local a = A.alike(name, e.media)
    if a > (score or 0.86) then best, score = e.media, a end
  end
  if best then cb(best) return end
  A.search(name, 1, function(list, err)
    if not list then cb(nil, err) return end
    for i, m in ipairs(list) do
      local a = A.alike(name, m) - i * 0.001
      if a > (score or 0.86) then best, score = m, a end
    end
    cb(best)
  end)
end

local function today()
  local t = gx.time.localtime()
  return { year = t.year, month = t.month, day = t.day }
end

--- what a series read here changes on AniList: fields, or nil when nothing does. Never goes back.
function A.change_of(s, media)
  local e = A.entries[media.id]
  local f = {}
  local ch = s.chapters
  if media.chapters and ch > media.chapters then ch = media.chapters end
  if ch > (e and e.progress or 0) then f.progress = ch end
  if s.volumes > (e and e.progressVolumes or 0) then f.progressVolumes = media.volumes and math.min(s.volumes, media.volumes) or s.volumes end
  local done = (media.chapters and ch >= media.chapters and ch > 0) or (media.volumes and s.volumes >= media.volumes and s.volumes > 0)
  local st = e and e.status
  if done and st ~= "COMPLETED" and media.status == "FINISHED" then
    f.status = "COMPLETED"
    if not (e and e.completedAt and e.completedAt.year) then f.completedAt = today() end
  elseif not st or st == "PLANNING" or ((st == "PAUSED" or st == "DROPPED") and (f.progress or f.progressVolumes)) then
    if s.started then f.status = "CURRENT" end
  end
  if f.status == "CURRENT" and not (e and e.startedAt and e.startedAt.year) then f.startedAt = today() end
  if A.state.opt.private and not e then f.private = true end
  return next(f) and f or nil
end

local syncing
--- cb(changes sent | nil, err)
function A.sync(why, cb)
  cb = cb or function() end
  if syncing then return false end
  if not A.signed_in() then cb(nil, tr("Not signed in")) return end
  if not gx.net.online() then cb(nil, tr("no connection")) return end
  syncing = true
  local function finish(n, err)
    syncing = false
    A.state.synced = gx.time.now()
    if n and n > 0 or err then A.log(err and trf("Not synced: %s", err) or trn("%d change sent", "%d changes sent", n)) end
    A.save()
    cb(n, err)
  end
  local function send()
    local changes = {}
    for _, s in ipairs(A.local_series()) do
      local m = A.state.matches[s.name]
      if m and m.id and s.started then
        local media = A.entries[m.id] and A.entries[m.id].media or m.media
        local f = media and A.change_of(s, media)
        if f then changes[#changes + 1] = { media = media, fields = f }; A.log(A.title(media) .. ": " .. (f.progress and trf("chapter %d", f.progress) or f.progressVolumes and trf("volume %d", f.progressVolumes) or A.STATUS_NAME[f.status] or "")) end
      end
    end
    A.push(changes, function(ok, err) finish(ok and #changes or nil, err) end)
  end
  local function match_next()
    for _, s in ipairs(A.local_series()) do
      if s.started and A.state.matches[s.name] == nil and A.state.opt.auto then
        A.match(s.name, function(m, err)
          if err then finish(nil, err) return end
          A.state.matches[s.name] = m and { id = m.id, media = m, auto = true } or { id = false }
          if m then A.log(trf("%s is %s", s.name, A.title(m))) else A.log(trf("%s was not found on AniList: choose it under Your series", s.name)) end
          A.save()
          match_next()
        end)
        return
      end
    end
    send()
  end
  A.load_lists(function(ok, err) if not ok then finish(nil, err) else match_next() end end)
  return true
end
function A.syncing() return syncing end

-- ---------------------------------------------------------------- covers

-- A cover is shown whole: scaled to fit inside w x h with its own shape kept
-- (never cropped). `big` uses AniList's largest picture (~460 px wide) for the
-- manga's own page; the grids use the 230 px one, which is already about the
-- size they are drawn at.
local covers, loading = {}, {}
function A.cover(m, w, h, ready, big)
  local ci = m and m.coverImage
  local url = ci and (big and ci.extraLarge or ci.large)
  if not url then url = ci and ci.large; big = false end
  if not url then return nil end
  local key = m.id .. (big and "x" or "") .. "@" .. w .. "x" .. h
  if covers[key] then return covers[key] end
  local dir = gx.package.cache_dir .. "/covers"
  local f = dir .. "/" .. m.id .. (big and "-xl" or "") .. ".jpg"
  if gx.fs.stat(f) then
    local img = gx.image.load(f)
    if img then covers[key] = img:fit(w, h); return covers[key] end
    gx.fs.remove(f)                                   -- broken download: load it again
  end
  if not loading[f] and gx.net.online() then
    loading[f] = true
    gx.fs.mkdir(dir)
    http.save(url, f, { max = 4 << 20, low = true, retry = 2 }, function(path) loading[f] = path == nil or nil; if path and ready then ready() end end)
  end
  -- the big picture is not there yet: the small one meanwhile
  if big and gx.fs.stat(dir .. "/" .. m.id .. ".jpg") then
    local img = gx.image.load(dir .. "/" .. m.id .. ".jpg")
    if img then return img:fit(w, h) end
  end
  return nil
end
function A.forget_covers() covers = {} end

return A

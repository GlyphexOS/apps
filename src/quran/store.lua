--[[
Quran: data. The Arabic text, the lists of surahs, translations, tafsirs and
hadith books are in the package; translations, tafsirs and hadith are loaded
from the open collections of fawazahmed0 (quran-api, hadith-api) and spa5k
(tafsir_api), through the jsDelivr network, and kept on the reader.

  state.json            settings, places, bookmarks, plan, memorised surahs
  editions/<id>.txt     a translation, one verse per line (6,236 lines)
  tafsir/<id>.<n>.json  a tafsir of one surah
  hadith/<id>.<n>.json  a chapter of a hadith book
]]

local http = require("http")
local json = require("json")

local store = {}
local CDN = "https://cdn.jsdelivr.net/gh/"
local DATA = gx.package.data_dir

store.state = { mode = "translation", size = 30, translations = {}, transliteration = false, history = {}, marks = {}, method = "mwl", hanafi = false,
                adjust = {}, hijri_adjust = 0, alarms = {}, alarm_ids = {}, tafsir = nil, memorised = {}, tasbih = {}, hadith_lang = ({ ar = "ara", fr = "fra", id = "ind", tr = "tur", ru = "rus" })[gx.i18n.code] or "eng" }
do
  local t = json.decode(gx.fs.read("state.json") or "")
  if type(t) == "table" then for k, v in pairs(t) do store.state[k] = v end end
end
function store.save() gx.fs.write("state.json", json.encode(store.state)) end

local function split(line)
  local f = {}
  for v in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = v end
  return f
end
local function rows(name)
  local out = {}
  for line in (gx.package.read(name) or ""):gmatch("[^\n]+") do out[#out + 1] = split(line) end
  return out
end

-- ---------------------------------------------------------------- surahs and verses

store.surahs = {}
do
  local first = 1
  for _, f in ipairs(rows("surahs.tsv")) do
    local s = { n = tonumber(f[1]), name = f[2], arabic = f[3]:gsub("^%S+%s", ""), meaning = f[4], place = f[5] == "Me" and "Mecca" or "Madina", verses = tonumber(f[6]), first = first }
    store.surahs[s.n] = s
    first = first + s.verses
  end
end
store.parts = {}                               -- page, juz, quarter, manzil, ruku, sajda -> { global verse number, … }
for _, f in ipairs(rows("parts.tsv")) do
  local l = {}
  for s, v in f[2]:gmatch("(%d+):(%d+)") do l[#l + 1] = store.surahs[tonumber(s)].first + tonumber(v) - 1 end
  store.parts[f[1]] = l
end
store.sajda = {}
for _, g in ipairs(store.parts.sajda) do store.sajda[g] = true end

function store.global(s, v) return store.surahs[s].first + v - 1 end
function store.locate(g)
  local lo, hi = 1, 114
  while lo < hi do
    local mid = (lo + hi + 1) // 2
    if store.surahs[mid].first <= g then lo = mid else hi = mid - 1 end
  end
  return lo, g - store.surahs[lo].first + 1
end
--- which juz, page, quarter … a verse is in
function store.part_of(kind, g)
  local l = store.parts[kind]
  local lo, hi = 1, #l
  while lo < hi do
    local mid = (lo + hi + 1) // 2
    if l[mid] <= g then lo = mid else hi = mid - 1 end
  end
  return lo
end
function store.surah_name(n) return gx.i18n.code == "ar" and store.surahs[n].arabic or store.surahs[n].name end
function store.ref_text(s, v) return store.surah_name(s) .. " " .. s .. (v and (":" .. v) or "") end

--- the verses' texts of an edition: a function(global) -> text, or nil when it is not on the reader
local loaded = {}
function store.edition(id)
  if loaded[id] then return loaded[id] end
  local t = id == "arabic" and gx.package.read("quran.txt") or gx.fs.read("editions/" .. id .. ".txt")
  if not t then return nil end
  local lines, n = {}, 0
  for line in t:gmatch("([^\n]*)\n") do n = n + 1; lines[n] = line; if n == 6236 then break end end
  if id == "arabic" then
    -- Tanzil's text has the basmala in front of the first verse of each surah: the reader shows it above
    local last = lines[1]:match("(%S+)$")
    for _, s in ipairs(store.surahs) do
      local word, rest = lines[s.first]:match("^%S+ %S+ %S+ (%S+) (.+)$")
      if s.n ~= 1 and word == last then lines[s.first] = rest end
    end
    -- a pause mark stays with the word in front of it
    for i = 1, n do lines[i] = lines[i]:gsub(" (\xDB[\x96-\x9C])", "\u{a0}%1") end
  end
  if n < 6236 then return nil end
  loaded[id] = lines
  return lines
end
function store.verse(g, id) local e = store.edition(id or "arabic"); return e and e[g] or "" end

-- ---------------------------------------------------------------- translations

local editions
function store.editions()
  if not editions then
    editions = {}
    for _, f in ipairs(rows("editions.tsv")) do
      local e = { id = f[1], language = f[2], name = f[3], rtl = f[4] == "rtl", academic = f[5] == "academic" }
      editions[#editions + 1] = e
      editions[e.id] = e
    end
  end
  return editions
end
function store.has_edition(id) return gx.fs.stat("editions/" .. id .. ".txt") ~= nil end
function store.get_edition(id, cb, progress)
  http.save(CDN .. "fawazahmed0/quran-api@1/editions/" .. id .. ".min.json", DATA .. "/tmp.json", { max = 12 << 20, retry = 1 }, function(path, err)
    if not path then cb(nil, err) return end
    local j = json.decode(gx.fs.read("tmp.json") or "")
    gx.fs.remove("tmp.json")
    local q = type(j) == "table" and j.quran
    if type(q) ~= "table" or #q ~= 6236 then cb(nil, tr("the download is damaged")) return end
    local out = {}
    for i, v in ipairs(q) do out[i] = v.text:gsub("[\r\n]+", " ") end
    gx.fs.mkdir(DATA .. "/editions")
    gx.fs.write("editions/" .. id .. ".txt", table.concat(out, "\n") .. "\n")
    loaded[id] = nil
    cb(true)
  end, progress)
end
function store.remove_edition(id)
  gx.fs.remove("editions/" .. id .. ".txt")
  loaded[id] = nil
  for i = #store.state.translations, 1, -1 do if store.state.translations[i] == id then table.remove(store.state.translations, i) end end
  if store.state.transliteration == id then store.state.transliteration = false end
  store.save()
end

-- ---------------------------------------------------------------- tafsir

function store.tafsirs()
  local out = {}
  for _, f in ipairs(rows("tafsirs.tsv")) do out[#out + 1] = { id = f[1], language = f[2], name = f[3], author = f[4] }; out[f[1]] = out[#out] end
  return out
end
function store.tafsir(id, surah, cb)
  local f = ("tafsir/%s.%d.json"):format(id, surah)
  local function done(j)
    local by = {}
    for _, a in ipairs(j.ayahs or {}) do by[tonumber(a.ayah) or 0] = a.text end
    if j.text and not by[1] then by[1] = j.text end
    cb(by)
  end
  local old = json.decode(gx.fs.read(f) or "")
  if type(old) == "table" then done(old) return end
  http.json(CDN .. "spa5k/tafsir_api@main/tafsir/" .. id .. "/" .. surah .. ".json", { max = 12 << 20, retry = 1 }, function(j, err)
    if not j then cb(nil, err) return end
    gx.fs.mkdir(DATA .. "/tafsir")
    gx.fs.write(f, json.encode(j))
    done(j)
  end)
end

-- ---------------------------------------------------------------- hadith

local books
function store.hadith_books()
  if not books then
    books = {}
    local cur
    for _, f in ipairs(rows("hadith.tsv")) do
      if f[1] == "#" then
        cur = { id = f[2], name = f[3], langs = {}, sections = {} }
        for l in f[4]:gmatch("%a+") do cur.langs[#cur.langs + 1] = l; cur.langs[l] = true end
        books[#books + 1] = cur
      else cur.sections[#cur.sections + 1] = { n = tonumber(f[1]), name = f[2], first = tonumber(f[3]), last = tonumber(f[4]) } end
    end
  end
  return books
end
--- a chapter in the reader's language and in Arabic: cb({ { n, text, arabic, grades } })
function store.hadith(book, section, cb)
  local lang = book.langs[store.state.hadith_lang] and store.state.hadith_lang or "eng"
  local function one(l, done)
    local f = ("hadith/%s-%s.%d.json"):format(l, book.id, section.n)
    local old = json.decode(gx.fs.read(f) or "")
    if type(old) == "table" then done(old) return end
    http.json(CDN .. ("fawazahmed0/hadith-api@1/editions/%s-%s/sections/%d.min.json"):format(l, book.id, section.n), { max = 12 << 20, retry = 1 }, function(j, err)
      if not j then done(nil, err) return end
      gx.fs.mkdir(DATA .. "/hadith")
      gx.fs.write(f, json.encode(j))
      done(j)
    end)
  end
  one(lang, function(j, err)
    if not j then cb(nil, err) return end
    one("ara", function(a)
      local ar = {}
      for _, h in ipairs(a and a.hadiths or {}) do ar[tostring(h.hadithnumber)] = h.text end
      local out = {}
      for _, h in ipairs(j.hadiths or {}) do
        if h.text ~= "" or ar[tostring(h.hadithnumber)] then
          local g = {}
          for _, x in ipairs(h.grades or {}) do g[#g + 1] = (x.name or "") .. ": " .. (x.grade or "") end
          out[#out + 1] = { n = h.hadithnumber, text = h.text, arabic = ar[tostring(h.hadithnumber)], grades = g }
        end
      end
      cb(out)
    end)
  end)
end

-- ---------------------------------------------------------------- adhkar, cities

function store.adhkar()
  local out = {}
  for _, f in ipairs(rows("adhkar.tsv")) do
    out[#out + 1] = { type = tonumber(f[1]), count = tonumber(f[2]) or 1, arabic = f[3], text = f[4], say = f[5], source = f[6] }
  end
  return out
end
function store.cities()
  local out = {}
  for _, f in ipairs(rows("cities.tsv")) do out[#out + 1] = { name = f[1], country = f[2], lat = tonumber(f[3]), lon = tonumber(f[4]), zone = f[5] } end
  return out
end

-- ---------------------------------------------------------------- searching

-- Arabic without points and with one form of each letter, to find words however they are typed
local FOLD = { [0x0671] = 0x0627, [0x0623] = 0x0627, [0x0625] = 0x0627, [0x0622] = 0x0627, [0x0649] = 0x064A, [0x0629] = 0x0647, [0x0624] = 0x0648, [0x0626] = 0x064A, [0x06CC] = 0x064A, [0x06A9] = 0x0643 }
local function fold(s)
  local out = {}
  for _, cp in utf8.codes(s, true) do
    if cp == 0x0670 then out[#out + 1] = "ا"                                 -- the small alif is written out in modern spelling
    elseif (cp >= 0x064B and cp <= 0x065F) or (cp >= 0x06D6 and cp <= 0x06ED) or cp == 0x0640 or (cp >= 0x08D3 and cp <= 0x08FF) then -- points
    else out[#out + 1] = utf8.char(FOLD[cp] or cp) end
  end
  return table.concat(out)
end
--- -> { { g, where = edition id } }, stopped after max
function store.search(q, max)
  local out, seen = {}, {}
  max = max or 300
  if q:find("[\xD8-\xDB]") then
    local plain = gx.fs.read("plain.txt")
    if not plain then
      local t = {}
      for i, v in ipairs(store.edition("arabic")) do t[i] = fold(v) end
      plain = table.concat(t, "\n") .. "\n"
      gx.fs.write("plain.txt", plain)
    end
    local want = fold(q)
    local want2 = want:gsub("ا", "")                                        -- "الرحمن" is written with or without the alif
    local i = 0
    for line in plain:gmatch("([^\n]*)\n") do
      i = i + 1
      if line:find(want, 1, true) or (#want2 > 4 and line:gsub("ا", ""):find(want2, 1, true)) then out[#out + 1] = { g = i, where = "arabic" }; seen[i] = true end
      if #out >= max then break end
    end
    if #out > 0 then return out end
  end
  local words = {}
  for w in q:lower():gmatch("%S+") do words[#words + 1] = w end
  for _, id in ipairs(store.state.translations) do
    for g, line in ipairs(store.edition(id) or {}) do
      if not seen[g] then
        local l = line:lower()
        local all = true
        for _, w in ipairs(words) do if not l:find(w, 1, true) then all = false break end end
        if all then out[#out + 1] = { g = g, where = id }; seen[g] = true end
        if #out >= max then return out end
      end
    end
  end
  return out
end

--- "2:255", "al-baqara 255", "kahf" -> surah, verse
function store.parse(s)
  local a, v = s:match("^%s*(%d+)%s*[:%s]%s*(%d+)%s*$")
  if not a then a = s:match("^%s*(%d+)%s*$") end
  a, v = tonumber(a), tonumber(v)
  if a then if store.surahs[a] then return a, v and math.min(math.max(v, 1), store.surahs[a].verses) or nil end return nil end
  local name, num = s:match("^%s*(.-)%s*(%d*)%s*$")
  local function key(x) return (x:lower():gsub("^a[lnrstzd]h?[%s%-]", ""):gsub("[%s%-'`’]", ""):gsub("aa", "a"):gsub("ee", "i"):gsub("oo", "u")) end
  local k = key(name)
  if #k < 3 then return nil end
  for _, x in ipairs(store.surahs) do
    if key(x.name):sub(1, #k) == k or x.meaning:lower():gsub("^the ", "") == name:lower() or x.arabic:find(name, 1, true) then return x.n, tonumber(num) end
  end
end

-- ---------------------------------------------------------------- places and marks

function store.visit(g)
  local s = store.locate(g)
  local h = store.state.history
  for i = #h, 1, -1 do if store.locate(h[i].g) == s then table.remove(h, i) end end
  table.insert(h, 1, { g = g, time = gx.time.now() })
  while #h > 40 do table.remove(h) end
  store.save()
end
function store.mark(g, kind) for i, m in ipairs(store.state.marks) do if m.g == g and m.kind == kind then return m, i end end end
function store.set_mark(g, kind, text)
  local m, i = store.mark(g, kind)
  if text == nil then if i then table.remove(store.state.marks, i) end
  elseif m then m.text = text
  else table.insert(store.state.marks, 1, { g = g, kind = kind, text = text, time = gx.time.now() }) end
  store.save()
end

return store

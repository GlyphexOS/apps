--[[
Sefarim: what is kept on the card, and the texts of sefaria.org.

  state.json            settings, the last places, bookmarks, notes
  texts/<ref>.json      every section read or saved, trimmed to what is shown
]]

local http = require("http")
local json = require("json")

local store = {}
local API = "https://www.sefaria.org/api/"

-- ---------------------------------------------------------------- settings, places, bookmarks

store.state = { show = "both", size = 32, lang = ({ fr = "fr", de = "de", es = "es", ru = "ru", it = "it", pt = "pt", pl = "pl", fa = "fa", ar = "ar" })[gx.i18n.code] or "en", vowels = "all", layout = "stacked", history = {}, marks = {}, saved = {} }
do
  local t = json.decode(gx.fs.read("state.json") or "")
  if type(t) == "table" then for k, v in pairs(t) do store.state[k] = v end end
end
function store.save() gx.fs.write("state.json", json.encode(store.state)) end

function store.visit(ref, title, page)
  local h = store.state.history
  for i = #h, 1, -1 do if h[i].ref == ref or (h[i].title == title and title) then table.remove(h, i) end end
  table.insert(h, 1, { ref = ref, title = title, page = page, time = gx.time.now() })
  while #h > 60 do table.remove(h) end
  store.save()
end

function store.mark(ref, kind)
  for i, m in ipairs(store.state.marks) do if m.ref == ref and m.kind == kind then return m, i end end
end
function store.set_mark(ref, kind, text, quote)
  local m, i = store.mark(ref, kind)
  if text == nil then if i then table.remove(store.state.marks, i) end
  elseif m then m.text = text
  else table.insert(store.state.marks, 1, { ref = ref, kind = kind, text = text, quote = quote, time = gx.time.now() }) end
  store.save()
end

-- ---------------------------------------------------------------- the list of texts

local toc
--- the tree: { name, he, about, kind = "c"|"t"|"d", items = {...}, parent }
function store.toc()
  if toc then return toc end
  toc = { name = tr("Library"), kind = "c", items = {} }
  store.by_title = {}
  local path = { [0] = toc }
  for line in (gx.package.read("toc.tsv") or ""):gmatch("[^\n]+") do
    local d, kind, name, he, about = line:match("^(%d+)\t(%a)\t([^\t]*)\t?([^\t]*)\t?([^\t]*)")
    if d then
      d = tonumber(d)
      local n = { name = name, he = he, about = about, kind = kind, items = kind == "c" and {} or nil, parent = path[d] }
      local into = path[d].items
      into[#into + 1] = n
      if kind == "c" then path[d + 1] = n else store.by_title[name] = n end
    end
  end
  return toc
end

-- ---------------------------------------------------------------- texts

local function file_of(ref) return "texts/" .. ref:gsub("[/%%%c]", "_"):sub(1, 150) .. ".json" end

local function depth_of(v)
  local d = 0
  while type(v) == "table" do
    local n
    for _, x in ipairs(v) do if type(x) == "table" and #x > 0 then n = x break elseif type(x) == "string" then n = x break end end
    d = d + 1
    v = n
  end
  return d
end

local function strip_notes(s)
  s = s:gsub('<sup[^>]*class="footnote%-marker"[^>]*>.-</sup>', "")
  -- footnotes hold nested <i>…</i>: cut to the balanced end
  while true do
    local a, b = s:find('<i[^>]*class="footnote"[^>]*>')
    if not a then break end
    local depth, pos = 1, b + 1
    while depth > 0 do
      local x, y, close = s:find("<(/?)i[^%w][^>]*>", pos)
      local x2, y2, close2 = s:find("<(/?)i>", pos)
      if x2 and (not x or x2 < x) then x, y, close = x2, y2, close2 end
      if not x then pos = #s + 1 break end
      depth = depth + (close == "/" and -1 or 1)
      pos = y + 1
    end
    s = s:sub(1, a - 1) .. s:sub(pos)
  end
  return s
end

--- an API answer -> { ref, he_ref, next, prev, book, segs = { { n = "1", ref, he, tr } } , credit, lang }
local function trim(j)
  local he, en, credit
  for _, v in ipairs(j.versions or {}) do
    if type(v.text) == "table" and #v.text > 0 or type(v.text) == "string" and v.text ~= "" then
      if v.actualLanguage == "he" or v.isPrimary == true and not he then
        if not he then he = v end
      elseif not en then en = v end
    end
  end
  local function credit_of(v) return v and { title = v.versionTitle, license = v.license, source = v.versionSource, lang = v.actualLanguage } or nil end
  local out = { ref = j.ref, he_ref = j.heRef, next = j.next or nil, prev = j.prev or nil, book = j.indexTitle or j.book, he_book = j.heIndexTitle,
                names = j.sectionNames, segs = {}, he_credit = credit_of(he), tr_credit = credit_of(en), time = gx.time.now() }
  if out.next == json.null then out.next = nil end
  if out.prev == json.null then out.prev = nil end
  local ht, et = he and he.text or {}, en and en.text or {}
  if type(ht) == "string" then ht = { ht } end
  if type(et) == "string" then et = { et } end
  local nest = math.max(depth_of(ht), depth_of(et))
  local secs = type(j.sections) == "table" and j.sections or {}
  local fixed = math.max(0, (j.textDepth or nest) - nest)
  local prefix = {}
  for i = 1, fixed do prefix[i] = tostring(secs[i] or "") end
  local base = j.ref
  -- "Genesis 1" -> the part before the section numbers, to build the address of a segment
  local title = j.ref
  if #secs > 0 then title = j.ref:gsub("%s[%dab:%-–]+$", "") end
  local function walk(a, b, level, path, first)
    local n = math.max(type(a) == "table" and #a or 0, type(b) == "table" and #b or 0)
    local start = first and tonumber((tostring(secs[fixed + level] or "1"):match("^%d+"))) or 1
    local suffix = tostring(secs[fixed + level] or ""):match("^%d+([ab])$")
    if level < nest or nest == 0 then suffix = first and suffix or nil else suffix = nil end
    for i = 1, n do
      local x, y = type(a) == "table" and a[i] or nil, type(b) == "table" and b[i] or nil
      local num = tostring(start + i - 1)
      if suffix then local k = (start - 1) * 2 + (suffix == "b" and 1 or 0) + i - 1; num = (k // 2 + 1) .. (k % 2 == 0 and "a" or "b") end
      local p = { table.unpack(path) }
      p[#p + 1] = num
      if type(x) == "table" or type(y) == "table" then walk(x, y, level + 1, p, first and i == 1)
      else
        x, y = type(x) == "string" and strip_notes(x) or "", type(y) == "string" and strip_notes(y) or ""
        if x ~= "" or y ~= "" then
          local full = { table.unpack(prefix) }
          for _, q in ipairs(p) do full[#full + 1] = q end
          out.segs[#out.segs + 1] = { n = #p > 1 and table.concat(p, ":") or p[1], ref = title .. " " .. table.concat(full, ":"), he = x, tr = y }
        end
      end
    end
  end
  walk(ht, et, 1, {}, true)
  return out
end

local LANGS = { en = "english", fr = "french", de = "german", es = "spanish", ru = "russian", it = "italian", pt = "portuguese", pl = "polish",
                fa = "farsi", yi = "yiddish", ar = "arabic" }
store.LANGS = LANGS

--- cb(text, err); from the card if it is there (unless force)
function store.text(ref, cb, opts)
  opts = opts or {}
  local f = file_of(ref)
  if not opts.force then
    local t = json.decode(gx.fs.read(f) or "")
    if type(t) == "table" and (t.want == store.state.lang or not gx.net.online()) then
      if opts.async then require("ui").after(1, function() cb(t) end) else cb(t) end
      return
    end
  end
  local lang = LANGS[store.state.lang] or "english"
  local url = API .. "v3/texts/" .. http.urlencode(ref) .. "?version=hebrew&version=" .. lang
  http.json(url, { retry = 1 }, function(j, err)
    if not j then cb(nil, err) return end
    if j.error then cb(nil, j.error) return end
    local has
    for _, v in ipairs(j.versions or {}) do if v.actualLanguage == store.state.lang then has = true end end
    local function done(x)
      local t = trim(x)
      if #t.segs == 0 then cb(nil, tr("There is no text here.")) return end
      t.want = store.state.lang
      gx.fs.mkdir(gx.package.data_dir .. "/texts")
      gx.fs.write(f, json.encode(t))
      cb(t)
    end
    if has or store.state.lang == "en" then done(j) return end
    -- not in the reader's language: the English one
    http.json(API .. "v3/texts/" .. http.urlencode(ref) .. "?version=hebrew&version=english", { retry = 1 }, function(j2) done(j2 or j) end)
  end)
end
function store.have(ref) return gx.fs.stat(file_of(ref)) ~= nil end

-- ---------------------------------------------------------------- the sections of a book

--[[ -> { { title, he, ref } | { title, items = {…} }, … }: chapters, pages of Talmud, or the
     named parts of a prayer book ]]
function store.sections(book, cb)
  local f = "texts/_shape " .. book:gsub("[/%%%c]", "_") .. ".json"
  local function build(sh)
    local s = sh[1] or {}
    local out = {}
    if s.isComplex and type(s.chapters) == "table" then
      for _, c in ipairs(s.chapters) do
        if type(c) == "table" and c.title then
          local name = c.title:gsub("^" .. book:gsub("%p", "%%%0") .. "[,:]?%s*", "")
          if type(c.chapters) == "table" and #c.chapters > 1 and type(c.chapters[1]) ~= "nil" and (c.length or 0) > 1 then
            local items = {}
            for i = 1, #c.chapters do items[i] = { title = name .. " " .. i, ref = c.title .. " " .. i, short = tostring(i) } end
            out[#out + 1] = { title = name, he = c.heTitle, items = items }
          else out[#out + 1] = { title = name ~= "" and name or c.title, he = c.heTitle, ref = c.title } end
        end
      end
      return out, false
    end
    local daf = false
    local cat = s.section or ""
    -- the Babylonian Talmud counts pages: 2a, 2b, 3a …
    if store.is_talmud(book) then daf = true end
    local ch = type(s.chapters) == "table" and s.chapters or { s.chapters }
    for i = 1, #ch do
      local n = ch[i]
      local size = type(n) == "table" and #n or tonumber(n) or 0
      if size > 0 then
        local label = daf and (((i - 1) // 2 + 1) .. (i % 2 == 1 and "a" or "b")) or tostring(i)
        out[#out + 1] = { title = label, short = label, ref = book .. " " .. label, n = size }
      end
    end
    return out, true
  end
  local old = json.decode(gx.fs.read(f) or "")
  if type(old) == "table" then cb(build(old)) return end
  http.json(API .. "shape/" .. http.urlencode(book), { retry = 1 }, function(j, err)
    if not j then cb(nil, nil, err) return end
    gx.fs.mkdir(gx.package.data_dir .. "/texts")
    gx.fs.write(f, json.encode(j))
    cb(build(j))
  end)
end

function store.is_talmud(book)
  store.toc()
  local n = store.by_title[book]
  while n do
    if n.name == "Yerushalmi" or n.name == "Minor Tractates" then return false end
    if n.name == "Bavli" then return true end
    n = n.parent
  end
  return false
end

--- save a whole book: cb(done, total, err|"finished")
local saving
function store.save_book(book, cb)
  if saving then return false, tr("Another book is being saved") end
  store.sections(book, function(list, _, err)
    if not list then cb(0, 0, err) return end
    local refs = {}
    for _, s in ipairs(list) do
      if s.ref then refs[#refs + 1] = s.ref end
      for _, i in ipairs(s.items or {}) do refs[#refs + 1] = i.ref end
    end
    saving = { book = book, i = 0, total = #refs, failed = 0 }
    local function step()
      if not saving then return end
      saving.i = saving.i + 1
      local ref = refs[saving.i]
      if not ref then
        local failed = saving.failed
        saving = nil
        store.state.saved[book] = { time = gx.time.now(), n = #refs - failed }
        store.save()
        cb(#refs, #refs, failed > 0 and trf("%d parts could not be loaded", failed) or "finished")
        return
      end
      store.text(ref, function(t, e)
        if not t then saving.failed = saving.failed + 1 end
        if saving.failed > 5 and not gx.net.online() then saving = nil; cb(0, #refs, e or tr("no connection")) return end
        cb(saving.i, #refs)
        step()
      end, { async = true })
    end
    step()
  end)
  return true
end
function store.saving() return saving end
function store.stop_saving() saving = nil end

-- ---------------------------------------------------------------- the rest of the API

--- today's learning: cb({ { title, value, ref } })
function store.calendar(cb)
  local lt = gx.time.localtime()
  local day = ("%04d-%02d-%02d"):format(lt.year, lt.month, lt.day)
  local c = store.state.calendar
  if c and c.day == day and c.lang == gx.i18n.code then cb(c.items) return end
  local q = ("calendars?year=%d&month=%d&day=%d"):format(lt.year, lt.month, lt.day)
  http.json(API .. q, function(j, err)
    if not j then cb(c and c.items, err) return end
    local items = {}
    local he = gx.i18n.code == "he"
    for _, x in ipairs(j.calendar_items or {}) do
      if x.ref and x.ref ~= json.null then
        items[#items + 1] = { title = he and x.title.he or x.title.en, value = he and x.displayValue.he or x.displayValue.en, ref = x.ref,
                              about = type(x.description) == "table" and x.description.en or nil }
      end
    end
    store.state.calendar = { day = day, lang = gx.i18n.code, items = items, hebrew = nil }
    store.save()
    cb(items)
  end)
end

--- commentaries and other texts that quote a passage: cb({ { name, items = { { title, refs } } } })
function store.links(ref, cb)
  http.json(API .. "links/" .. http.urlencode(ref) .. "?with_text=0&with_sheet_links=0", { max = 8 << 20, retry = 1 }, function(j, err)
    if not j then cb(nil, err) return end
    if j.error then cb(nil, j.error) return end
    local cats, order = {}, {}
    for _, l in ipairs(j) do
      local cat = l.category or "Other"
      local c = cats[cat]
      if not c then c = { name = cat, items = {}, by = {} }; cats[cat] = c; order[#order + 1] = c end
      local t = type(l.collectiveTitle) == "table" and l.collectiveTitle.en or l.index_title or l.ref
      local it = c.by[t]
      if not it then
        it = { title = t, he = type(l.collectiveTitle) == "table" and l.collectiveTitle.he or l.heTitle, refs = {}, seen = {} }
        c.by[t] = it
        c.items[#c.items + 1] = it
      end
      local r = l.sourceRef or l.ref
      if r and not it.seen[r] then it.seen[r] = true; it.refs[#it.refs + 1] = r end
    end
    local RANK = { Commentary = 1, Targum = 2, Talmud = 3, Midrash = 4, Mishnah = 5, Halakhah = 6, Tanakh = 7 }
    table.sort(order, function(a, b)
      local x, y = RANK[a.name] or 20, RANK[b.name] or 20
      if x ~= y then return x < y end
      return a.name < b.name
    end)
    for _, c in ipairs(order) do table.sort(c.items, function(a, b) return a.title < b.title end); c.by = nil end
    cb(order)
  end)
end

--- a name or address someone typed: cb(ref | nil, { suggestions })
function store.find(text, cb)
  http.json(API .. "name/" .. http.urlencode(text) .. "?limit=20", function(j, err)
    if not j then cb(nil, {}, err) return end
    local sug = {}
    for _, o in ipairs(j.completion_objects or {}) do
      if o.type == "ref" and type(o.key) == "string" then sug[#sug + 1] = { title = o.title, ref = o.key } end
    end
    cb(j.is_ref and j.ref or nil, sug, nil, j.is_book)
  end)
end

--- full-text search: cb({ { ref, version, text } }, total)
function store.search(q, from, cb)
  local hebrew = q:find("[\xD6\xD7]") ~= nil
  local body = { query = q, type = "text", field = hebrew and "exact" or "naive_lemmatizer", slop = 10, size = 30, start = from, sort_type = "score",
                 sort_fields = json.array({ "pagesheetrank" }), sort_method = "score", sort_score_missing = 0.04, filters = json.array({}), filter_fields = json.array({}) }
  http.post(API .. "search-wrapper/es8", body, function(j, err)
    if not j or not j.hits then cb(nil, err or tr("The search did not work")) return end
    local out = {}
    for _, h in ipairs(j.hits.hits or {}) do
      local ref, ver = h._id:match("^(.-) %((.*)%)$")
      local hl = {}
      for _, l in pairs(h.highlight or {}) do for _, t in ipairs(l) do hl[#hl + 1] = t end end
      out[#out + 1] = { ref = ref or h._id, version = ver, text = table.concat(hl, " … ") }
    end
    cb(out, type(j.hits.total) == "table" and j.hits.total.value or j.hits.total or #out)
  end)
end

--- dictionary entries of a Hebrew or Aramaic word: cb({ { word, dict, html } })
function store.word(w, cb)
  w = w:gsub("[\"'“”„׃:%.,;%?!%(%)%[%]]", ""):gsub("\xD7\x83", "")
  http.json(API .. "words/" .. http.urlencode(w), function(j, err)
    if not j then cb(nil, err) return end
    local out = {}
    local function senses(list, depth, acc)
      for i, s in ipairs(list or {}) do
        if type(s) == "table" then
          local d = s.definition
          if type(d) == "string" and d ~= "" then
            acc[#acc + 1] = ('<p>%s%s %s%s</p>'):format(("&#160;&#160;"):rep(depth), s.number or (i .. "."), s.grammar and type(s.grammar) == "table" and s.grammar.verbal_stem and ("<i>" .. s.grammar.verbal_stem .. "</i> ") or "", d)
          end
          if type(s.senses) == "table" then senses(s.senses, depth + 1, acc) end
        end
      end
      return acc
    end
    for _, e in ipairs(j) do
      local c = type(e.content) == "table" and e.content or {}
      local html = (type(c.morphology) == "string" and ("<p><i>" .. c.morphology .. "</i></p>") or "") .. table.concat(senses(c.senses, 0, {}))
      out[#out + 1] = { word = e.headword or w, dict = e.parent_lexicon or "", html = html, say = e.pronunciation, latin = e.transliteration }
    end
    cb(out)
  end)
end

return store

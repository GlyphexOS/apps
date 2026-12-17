--[[
Manga Downloads: what is kept, and the download queue.

  state.json   settings, repositories, the sources switched on, the series
               followed, the queue, which chapters were downloaded

A job is one file of the library: a chapter, or the chapters of a volume. Its
pages are loaded (three at a time), then turned into a CBZ or EPUB made for
this screen (comicconv, a native library on its own thread), then deleted.
]]

local http = require("http")
local json = require("json")
local conv = require("comicconv")
local S = require("sources")

local Q = {}
local PAGES = gx.package.cache_dir .. "/pages"

Q.state = {
  opt = { -- downloads
          together = "chapter", keep_awake = true, background = true, notify = true, check_hours = 24, adult = false, data_saver = false, delete_read = false, langs = { gx.i18n.code }, sort_new = true,
          -- the comics made of them (the names are those of Kindle Comic Converter's options)
          format = "cbz", crop = "numbers", crop_power = 2, spread = "split", fit = "upscale", panel_gaps = "leave", strips = true, gamma = 1.0, contrast = true, smooth = false, sharpen = false, png = false, quality = 85,
          borders = "none", direction = "auto", width = 1072, height = 1448 },
  repos = {}, sources = {}, follow = {}, queue = {}, got = {},
}
do
  local t = json.decode(gx.fs.read("state.json") or "")
  -- until 1.0 MangaDex was preset: who used it keeps it, like a source of their own
  if type(t) == "table" and not t.no_preset then
    local used = false
    for _, l in ipairs({ t.follow or {}, t.queue or {} }) do for _, x in ipairs(l) do if x.src == "mangadex" then used = true end end end
    for k in pairs(t.got or {}) do if k:match("^mangadex|") then used = true end end
    if used then t.sources = t.sources or {}; table.insert(t.sources, 1, { id = "mangadex", name = "MangaDex", lang = "all", url = "https://mangadex.org" }) end
  end
  if type(t) == "table" then for k, v in pairs(t) do if k == "opt" then for a, b in pairs(v) do Q.state.opt[a] = b end else Q.state[k] = v end end end
end
local opt = Q.state.opt
function Q.save()
  local st = {}
  for k, v in pairs(Q.state) do st[k] = v end
  st.no_preset = true
  -- sources: only what describes them
  st.sources = json.array({})
  for i, s in ipairs(Q.state.sources) do st.sources[i] = { id = s.id, name = s.name, lang = s.lang, url = s.url, nsfw = s.nsfw, engine = s.engine, dir = s.dir } end
  for _, k in ipairs({ "repos", "follow", "queue" }) do st[k] = json.array(st[k]) end
  gx.fs.write("state.json", json.encode(st))
  S.adult, S.data_saver = opt.adult, opt.data_saver
  S.Dex.langs = #opt.langs > 0 and opt.langs or { "en" }
end
S.adult, S.data_saver, S.Dex.langs = opt.adult, opt.data_saver, opt.langs

-- ---------------------------------------------------------------- sources

local own
function Q.sources()
  own = own or S.own()
  local out = {}
  for _, s in ipairs(own) do out[#out + 1] = s end
  for _, s in ipairs(Q.state.sources) do 
    if S.is_dex(s.url) then                      -- one entry, however many languages are on
      if not out.dex then out.dex = true; out[#out + 1] = S.Dex end
    else s.on_detect = function() Q.save() end; out[#out + 1] = s end
  end
  return out
end
function Q.source(id) for _, s in ipairs(Q.sources()) do if s.id == id then return s end end end
function Q.source_on(s) for i, x in ipairs(Q.state.sources) do if x.url == s.url and x.lang == s.lang then return i end end end
function Q.toggle_source(s)
  local i = Q.source_on(s)
  if S.is_dex(s.url) and s.lang and s.lang ~= "all" then       -- its languages are a choice of the app
    for k = #opt.langs, 1, -1 do if opt.langs[k] == s.lang then table.remove(opt.langs, k) end end
    if not i then opt.langs[#opt.langs + 1] = s.lang end
  end
  if i then table.remove(Q.state.sources, i) else table.insert(Q.state.sources, { id = s.id, name = s.name, lang = s.lang, url = s.url, nsfw = s.nsfw }) end
  Q.save()
end

-- ---------------------------------------------------------------- names of files

local function clean(s) return (tostring(s):gsub("[/\\:%*%?\"<>|%c]", " "):gsub("%s+", " "):gsub("^[%s%.]+", ""):gsub("[%s%.]+$", ""):sub(1, 100)) end
local function num(n) return n and (n == math.floor(n) and ("%02d"):format(n) or (("%02d"):format(math.floor(n)) .. ("%g"):format(n % 1):sub(2))) end
function Q.folder(manga) return gx.paths.books .. "/Manga/" .. clean(manga.title) end
function Q.file_name(manga, c)
  if c.number then return "Chapter " .. num(c.number) end
  return clean(c.name ~= "" and c.name or "One-shot")
end
function Q.key(src, c) return src .. "|" .. c.id end
function Q.have(src, c)
  local p = Q.state.got[Q.key(src, c)]
  return p and p ~= "deleted" and gx.fs.stat(p) and p or nil
end
function Q.was_got(src, c) return Q.state.got[Q.key(src, c)] ~= nil end

-- ---------------------------------------------------------------- the queue

local current
local listeners = {}
function Q.on_change(fn) listeners[#listeners + 1] = fn end
local function changed(progress) for _, f in ipairs(listeners) do f(progress) end end

local function in_queue(id, c) for _, j in ipairs(Q.state.queue) do for _, x in ipairs(j.chapters) do if j.src == id and x.id == c.id then return j end end end end
Q.in_queue = in_queue

--- put chapters in the queue (oldest first); returns how many files that makes
function Q.add(src, manga, chapters)
  local l = {}
  for _, c in ipairs(chapters) do if not in_queue(src.id, c) then l[#l + 1] = c end end
  table.sort(l, function(a, b)
    if (a.number or 1e9) ~= (b.number or 1e9) then return (a.number or 1e9) < (b.number or 1e9) end
    return a.name < b.name
  end)
  local jobs, by_vol = {}, {}
  local m = { title = manga.title, author = manga.author, rtl = manga.rtl, url = manga.url, id = manga.id }
  for _, c in ipairs(l) do
    local x = { id = c.id, url = c.url, name = c.name, number = c.number, volume = c.volume, lang = c.lang }
    if opt.together == "volume" and c.volume then
      local j = by_vol[c.volume]
      if not j then j = { src = src.id, manga = m, chapters = {}, title = "Volume " .. num(c.volume) }; by_vol[c.volume] = j; jobs[#jobs + 1] = j end
      table.insert(j.chapters, x)
    else jobs[#jobs + 1] = { src = src.id, manga = m, chapters = { x }, title = Q.file_name(manga, c) } end
  end
  for _, j in ipairs(jobs) do table.insert(Q.state.queue, j) end
  Q.save()
  changed()
  Q.pump()
  return #jobs
end

local function wipe_pages()
  for _, f in ipairs(gx.fs.list(PAGES) or {}) do gx.fs.remove(PAGES .. "/" .. f.name) end
end

local finished = 0
local function job_done(j, err)
  current = nil
  wipe_pages()
  if err == "cancelled" then
    -- taken out by the user
  elseif err then
    j.error = err
    j.state = "failed"
  else
    for i, x in ipairs(Q.state.queue) do if x == j then table.remove(Q.state.queue, i) break end end
    finished = finished + 1
    gx.books.changed()
  end
  Q.save()
  changed()
  local more = false
  for _, x in ipairs(Q.state.queue) do if x.state ~= "failed" then more = true end end
  if not more then
    if opt.notify and finished > 0 and require("ui").paused then
      gx.notify.send{ title = tr("Manga downloaded"), body = trn("%d file is in the library", "%d files are in the library", finished) .. "  ·  " .. j.manga.title, action = "app:" .. gx.package.id .. " queue" }
    end
    finished = 0
    if Q.on_idle then Q.on_idle() end
  end
  Q.pump()
end

local function convert(j, files)
  if j.cancelled then job_done(j, "cancelled") return end
  local dir = Q.folder(j.manga)
  gx.fs.mkdir(dir)
  local out = dir .. "/" .. j.title .. (opt.format == "epub" and ".epub" or ".cbz")
  local rtl = opt.direction == "rtl" or (opt.direction == "auto" and j.manga.rtl ~= false)
  local first = j.chapters[1]
  j.state = "converting"
  local o = { pages = files, out = out, title = j.title, series = j.manga.title, author = j.manga.author or "", number = first.number and ("%g"):format(first.number) or "", volume = first.volume and ("%g"):format(first.volume) or "",
              language = first.lang and first.lang ~= "all" and first.lang or "", rtl = rtl, epub = opt.format == "epub" }
  for _, k in ipairs({ "crop", "crop_power", "spread", "fit", "panel_gaps", "strips", "gamma", "contrast", "smooth", "sharpen", "png", "quality", "borders", "width", "height" }) do o[k] = opt[k] end
  j.conv = conv.start(o)
  j.out = out
  changed()
end

--- the native library says that it is done ("async" event, key "comicconv")
function Q.on_async(ev)
  if ev.key ~= "comicconv" then return false end
  local j = current
  if not j or j.conv ~= ev.id then return true end
  local state, _, _, err = conv.status(ev.id)
  if state == "done" then
    for _, c in ipairs(j.chapters) do Q.state.got[Q.key(j.src, c)] = j.out end
    j.conv = nil
    job_done(j)
  else j.conv = nil; job_done(j, j.cancelled and "cancelled" or err or "?") end
  return true
end

local function load_pages(j, src)
  local files = {}
  local ci = 0
  local function chapter_next()
    ci = ci + 1
    local c = j.chapters[ci]
    if j.cancelled then job_done(j, "cancelled") return end
    if not c then convert(j, files) return end
    src:pages(c, function(urls, headers)
      if not urls then job_done(j, headers or tr("no pages found")) return end
      if j.cancelled then job_done(j, "cancelled") return end
      j.total = (j.total or 0) + #urls
      local base = #files
      for k = 1, #urls do files[base + k] = ("%s/%05d"):format(PAGES, base + k) end
      local nexti, running, failed = 1, 0, nil
      local function more()
        if failed or j.cancelled then
          if running == 0 then job_done(j, j.cancelled and "cancelled" or failed) end
          return
        end
        if nexti > #urls and running == 0 then chapter_next() return end
        while running < 3 and nexti <= #urls do
          local k = nexti
          nexti = nexti + 1
          running = running + 1
          local h = { ["User-Agent"] = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Mobile Safari/537.36", Accept = "image/jpeg,image/png,image/webp,image/*;q=0.8" }
          if src.api then h["User-Agent"] = nil end
          for a, b in pairs(headers or {}) do h[a] = b end
          local tries = 0
          local function one()
            http.save((urls[k]:gsub(" ", "%%20")), files[base + k], { max = 40 << 20, headers = h }, function(p, err)
              if not p and tries < 3 and not j.cancelled then
                tries = tries + 1
                require("ui").after(1500 * tries, one)
                return
              end
              running = running - 1
              if not p then failed = trf("page %d: %s", k, err or "?") else j.done = (j.done or 0) + 1 end
              if opt.keep_awake then conv.keep_awake() end
              changed(true)
              more()
            end)
          end
          one()
        end
      end
      more()
    end)
  end
  chapter_next()
end

function Q.pump()
  if current or Q.state.paused then return end
  if not gx.net.online() then return end
  for _, j in ipairs(Q.state.queue) do
    if j.state ~= "failed" then
      current = j
      j.state, j.done, j.total, j.error, j.cancelled, j.conv = "loading", 0, 0, nil, nil, nil
      wipe_pages()
      gx.fs.mkdir(PAGES)
      local src = Q.source(j.src)
      if not src then job_done(j, tr("its source is gone")) return end
      S.ready(src, function(s, err) if s then load_pages(j, s) else job_done(j, err) end end)
      changed()
      return
    end
  end
end
function Q.active() return current end
function Q.busy() return current ~= nil end
function Q.cancel(j)
  for i, x in ipairs(Q.state.queue) do if x == j then table.remove(Q.state.queue, i) break end end
  if current == j then j.cancelled = true; if j.conv then conv.cancel(j.conv) end end
  Q.save()
  changed()
end
function Q.retry(j) j.state, j.error = nil, nil; Q.save(); changed(); Q.pump() end
function Q.clear() for i = #Q.state.queue, 1, -1 do Q.cancel(Q.state.queue[i]) end end
function Q.percent(j)
  if j.conv then local _, d, t = conv.status(j.conv); return t and t > 0 and 70 + d * 30 // t or 70 end
  return (j.total or 0) > 0 and (j.done or 0) * 70 // j.total or 0
end

-- ---------------------------------------------------------------- series that are followed

function Q.followed(src, m) for i, f in ipairs(Q.state.follow) do if f.src == src and f.id == m.id then return f, i end end end
function Q.follow(src, m)
  local f, i = Q.followed(src.id, m)
  if f then table.remove(Q.state.follow, i); Q.save() return nil end
  f = { src = src.id, id = m.id, url = m.url, title = m.title, cover = m.cover, author = m.author, rtl = m.rtl, known = {}, time = gx.time.now() }
  for _, c in ipairs(m.chapters or {}) do f.known[#f.known + 1] = c.id end
  f.known = json.array(f.known)
  table.insert(Q.state.follow, 1, f)
  Q.save()
  return f
end

--- look for new chapters of every followed series; cb(number of new ones)
local checking
function Q.check(cb)
  if checking then return end
  checking = true
  local list, new, names = { table.unpack(Q.state.follow) }, 0, {}
  local function step(i)
    local f = list[i]
    if not f then
      checking = false
      Q.state.checked = gx.time.now()
      Q.save()
      changed()
      if new > 0 and opt.notify then gx.notify.send{ title = trn("%d new chapter", "%d new chapters", new), body = table.concat(names, ", "), action = "app:" .. gx.package.id .. " library" } end
      if cb then cb(new) end
      return
    end
    local src = Q.source(f.src)
    if not src then step(i + 1) return end
    S.ready(src, function(s)
      if not s then step(i + 1) return end
      s:details({ id = f.id, url = f.url, title = f.title }, function(m)
        if m and m.chapters then
          local known, fresh = {}, {}
          for _, k in ipairs(f.known) do known[k] = true end
          for _, c in ipairs(m.chapters) do if not known[c.id] then fresh[#fresh + 1] = c; f.known[#f.known + 1] = c.id end end
          if #fresh > 0 then
            new = new + #fresh
            f.new = (f.new or 0) + #fresh
            names[#names + 1] = f.title
            if f.auto then Q.add(s, f, Q.pick_versions(fresh)) end
          end
        end
        require("ui").after(1200, function() step(i + 1) end)                  -- one after the other, gently
      end)
    end)
  end
  step(1)
end
function Q.due() return #Q.state.follow > 0 and opt.check_hours > 0 and gx.time.now() - (Q.state.checked or 0) > opt.check_hours * 3600 end

--- several groups translate the same chapter: one of each (the group that did most of them wins)
function Q.pick_versions(chapters)
  local count = {}
  for _, c in ipairs(chapters) do local k = (c.group or "") .. (c.lang or ""); count[k] = (count[k] or 0) + 1 end
  local best, out, order = {}, {}, {}
  for _, c in ipairs(chapters) do
    local n = c.number and (c.number .. "") or c.name
    local b = best[n]
    if not b then order[#order + 1] = n end
    if not b or count[(c.group or "") .. (c.lang or "")] > count[(b.group or "") .. (b.lang or "")] then best[n] = c end
  end
  for i, n in ipairs(order) do out[i] = best[n] end
  return out
end

--- chapters read to the end, when they should go
function Q.delete_read()
  if not opt.delete_read then return 0 end
  local n = 0
  for k, p in pairs(Q.state.got) do
    local b = p ~= "deleted" and gx.books.get(p)
    if b and b.status == "finished" then gx.fs.remove(p); Q.state.got[k] = "deleted"; n = n + 1 end
  end
  if n > 0 then Q.save(); gx.books.changed() end
  return n
end

return Q

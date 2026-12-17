--[[
Quran - read and study the Quran on GlyphexOS.

  Reading    the Arabic text (on the reader), 290 translations in 97
             languages and the transliteration to load, tafsirs, bookmarks,
             notes, memorising, search, a plan to finish it in so many days
  Hadith     ten collections with the Arabic text, in eight languages
  Every day  prayer times for where you are, with a reminder if you like,
             the Hijri date and calendar, the direction of the Kaaba,
             morning and evening adhkar, duas of the Quran, a tasbih counter

Everything but loading translations, tafsirs and hadith works offline.
]]

local ui = require("ui")
local flow = require("flow")
local store = require("store")
local T = require("times")
local R = require("reader")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40
local state = store.state

-- ---------------------------------------------------------------- place and prayer times

local function offset_at(utc) return (gx.time.localtime(utc) or { offset = 0 }).offset / 60 end
local function today()
  local lt = gx.time.localtime()
  return T.day_number(lt.year, lt.month, lt.day), lt
end
local function times_of(day)
  local p = state.place
  if not p then return nil end
  local _, hm = T.hijri(day + state.hijri_adjust)
  return T.compute(p.lat, p.lon, day, offset_at(day * 86400 + 43200), { method = state.method, hanafi = state.hanafi, adjust = state.adjust, ramadan = hm == 9 })
end
local PRAYER = { fajr = tr("Fajr"), sunrise = tr("Sunrise"), dhuhr = tr("Dhuhr"), asr = tr("Asr"), maghrib = tr("Maghrib"), isha = tr("Isha") }

--- the next prayer: name, hours of the day, hours until it
local function next_prayer()
  local day, lt = today()
  local now = lt.hour + lt.min / 60
  for d = 0, 1 do
    local t = times_of(day + d)
    if not t then return nil end
    for _, n in ipairs(T.NAMES) do
      if n ~= "sunrise" and t[n] and t[n] + d * 24 > now then return n, t[n], t[n] + d * 24 - now end
    end
  end
end

--- reminders: alarms for the next five days (set again whenever the app is opened)
local function set_alarms()
  for _, id in ipairs(state.alarm_ids) do gx.alarm.cancel(id) end
  state.alarm_ids = {}
  if state.place then
    local day = today()
    local now = gx.time.now()
    for d = 0, 4 do
      local t = times_of(day + d)
      for _, n in ipairs(T.NAMES) do
        if state.alarms[n] and t[n] then
          local utc = (day + d) * 86400 + math.floor((t[n] - offset_at((day + d) * 86400 + 43200)) * 3600)
          if utc > now + 30 then
            local id = gx.alarm.set{ time = utc, title = PRAYER[n] .. "  " .. T.text(t[n]), body = tr("Prayer time"), light = false, snooze = 5 }
            if id then state.alarm_ids[#state.alarm_ids + 1] = id end
          end
        end
      end
    end
  end
  store.save()
end

local function choose_place(after)
  local function picked(p)
    state.place = p
    store.save()
    set_alarms()
    if after then after() end
  end
  local zone = gx.settings.get("time.zone") or ""
  local cities = store.cities()
  local function list(q)
    local out = {}
    for _, c in ipairs(cities) do
      if (q and c.name:lower():find(q:lower(), 1, true)) or (not q and c.zone == zone) then
        out[#out + 1] = { title = c.name, sub = c.country .. "  ·  " .. c.zone:gsub("_", " "), fn = function()
          ui.pop_screen(); picked({ name = c.name, lat = c.lat, lon = c.lon }) end }
      end
    end
    return out
  end
  local scr
  scr = ui.list_screen{ title = tr("Where are you?"), subtitle = tr("Cities in your time zone; it stays on this reader"), items = list(), item_h = 104, empty = tr("No city found. Search, or enter the coordinates."),
    actions = { { icon = "search", fn = function() ui.ask_text{ title = tr("City"), done_label = tr("Search"), allow_empty = false, on_done = function(t) scr:set_items(list(t)); scr.pager.page = 1; scr:redraw("text") end } end },
      { label = tr("Coordinates"), fn = function()
        ui.ask_text{ title = tr("Latitude, longitude"), placeholder = "51.5, -0.12", done_label = tr("Save"), allow_empty = false, on_done = function(t)
          local a, b = t:match("(%-?%d+%.?%d*)%s*[,; ]%s*(%-?%d+%.?%d*)")
          a, b = tonumber(a), tonumber(b)
          if not a or math.abs(a) > 90 or math.abs(b) > 180 then ui.toast(tr("Two numbers, for example 51.5, -0.12")) return end
          ui.pop_screen(); picked({ name = ("%.2f, %.2f"):format(a, b), lat = a, lon = b }) end } end } } }
end

local function prayer_screen()
  if not state.place then choose_place(prayer_screen) return end
  local scr
  local day0 = today()
  local day = day0
  local function items()
    local t = times_of(day)
    local out = {}
    local nextp = day == day0 and next_prayer() or nil
    for _, n in ipairs(T.NAMES) do
      out[#out + 1] = { title = PRAYER[n], right = T.text(t[n]), bold = n == nextp, size = 36, sub = n ~= "sunrise" and (state.alarms[n] and tr("Reminder on (tap to turn off)") or tr("Tap for a reminder")) or nil, fn = function()
        if n == "sunrise" then return end
        state.alarms[n] = not state.alarms[n] or nil
        set_alarms()
        scr:set_items(items()); scr:redraw("text")
        if state.alarms[n] then ui.toast(tr("It rings at that time, also when the reader sleeps. Open the app every few days: the times move with the season."), 5000) end
      end }
    end
    out[#out + 1] = { title = tr("Place"), right = state.place.name, icon = "globe", fn = function() choose_place(function() scr:set_items(items()); scr:redraw("text") end) end }
    out[#out + 1] = { title = tr("Method"), right = tr((T.by_id[state.method] or T.METHODS[1]).name), icon = "settings", fn = function()
      local o = {}
      for _, m in ipairs(T.METHODS) do o[#o + 1] = { id = m.id, label = tr(m.name), sub = trf("Fajr %s°", m.fajr) .. "  ·  " .. (m.isha_min and trf("Isha %d min after Maghrib", m.isha_min) or trf("Isha %s°", m.isha)) } end
      ui.choose{ title = tr("How Fajr and Isha are worked out"), options = o, selected = state.method, on_choose = function(id) state.method = id; set_alarms(); scr:set_items(items()); scr:redraw("text") end }
    end }
    out[#out + 1] = { title = tr("Asr"), right = state.hanafi and tr("Hanafi (later)") or tr("Shafi, Maliki, Hanbali"), icon = "clock", fn = function() state.hanafi = not state.hanafi; set_alarms(); scr:set_items(items()); scr:redraw("text") end }
    out[#out + 1] = { title = tr("Adjust by minutes"), sub = tr("To match your mosque"), icon = "edit", fn = function()
      local s2
      local function it2()
        local l = {}
        for _, n in ipairs(T.NAMES) do
          l[#l + 1] = { title = PRAYER[n], sub = T.text(times_of(day)[n]), right = ("%+d"):format(state.adjust[n] or 0), fn = function()
            local o = {}
            for k = -15, 15 do o[#o + 1] = { id = k, label = trf("%+d minutes", k) } end
            ui.choose{ title = PRAYER[n], options = o, selected = state.adjust[n] or 0, on_choose = function(k) state.adjust[n] = k ~= 0 and k or nil; set_alarms(); s2:set_items(it2()); s2:redraw("text") end }
          end }
        end
        return l
      end
      s2 = ui.list_screen{ title = tr("Adjust by minutes"), items = it2(), item_h = 110, on_back = function() ui.pop_screen(); scr:set_items(items()); scr:redraw("text") end }
    end }
    return out
  end
  local function sub()
    local y, m, d = T.hijri(day + state.hijri_adjust)
    return (day == day0 and tr("Today") or require("dates").text(day, "day")) .. "  ·  " .. d .. " " .. T.MONTHS[m] .. " " .. y
  end
  scr = ui.list_screen{ title = tr("Prayer times"), subtitle = sub(), items = items(), item_h = 112, actions = {
    { label = "‹", fn = function() day = day - 1; scr.header.subtitle = sub(); scr:set_items(items()); scr:redraw("text") end },
    { label = "›", fn = function() day = day + 1; scr.header.subtitle = sub(); scr:set_items(items()); scr:redraw("text") end } } }
end

local function qibla_screen()
  if not state.place then choose_place(qibla_screen) return end
  local dir, km = T.qibla(state.place.lat, state.place.lon)
  local az, alt = T.sun_now(state.place.lat, state.place.lon, gx.time.now())
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = tr("Qibla"), subtitle = state.place.name, actions = { { label = tr("Place"), fn = function() ui.pop_screen(); choose_place(qibla_screen) end } } })
  local V = ui.class(ui.View)
  function V:draw_self()
    local cx, cy, r = W // 2, self.y + 470, 360
    S.circle(cx, cy, r, ui.BLACK, 4)
    local f, fb = ui.font(28, true), ui.font(40, true)
    local function at(a, d) local x = math.rad(a); return math.floor(cx + math.sin(x) * d), math.floor(cy - math.cos(x) * d) end
    for a = 0, 350, 10 do
      local x0, y0 = at(a, r - (a % 90 == 0 and 40 or 18))
      local x1, y1 = at(a, r)
      S.line(x0, y0, x1, y1, a % 90 == 0 and 5 or 2, ui.BLACK)
    end
    for _, c in ipairs({ { 0, tr("N") }, { 90, tr("E") }, { 180, tr("S") }, { 270, tr("W") } }) do
      local x, y = at(c[1], r - 70)
      S.text(x - fb:width(c[2]) // 2, y - fb:height() // 2, c[2], fb, ui.DARK)
    end
    -- the sun, to turn the reader the right way without a compass
    if alt > 0 then
      local x, y = at(az, r + 46)
      ui.draw_icon("sun", x - 32, y - 32, 64, 64, 56, ui.BLACK)
    end
    local tx, ty = at(dir, r - 110)
    local lx, ly = at(dir - 8, r - 190)
    local rx, ry = at(dir + 8, r - 190)
    S.line(cx, cy, tx, ty, 10, ui.BLACK)
    S.triangle(tx, ty, lx, ly, rx, ry, ui.BLACK)
    S.circle(cx, cy, 16, ui.BLACK)
    local t = trf("%d° from north", math.floor(dir + 0.5))
    S.text((W - fb:width(t)) // 2, self.y + 920, t, fb)
    local t2 = trf("%d km to Makkah", math.floor(km + 0.5))
    S.text((W - f:width(t2)) // 2, self.y + 980, t2, f, ui.DARK)
    local d = (dir - az) % 360
    local hint = alt > 0 and (d <= 180 and trf("Face the sun, then turn %d° to the right.", math.floor(d + 0.5)) or trf("Face the sun, then turn %d° to the left.", math.floor(360 - d + 0.5)))
      or tr("The sun is down: use a compass and turn from north to the arrow.")
    S.text_wrap(M + 20, self.y + 1040, hint, ui.font(26), W - 2 * M - 40, 3, 6, ui.BLACK)
  end
  scr:add(V{ x = 0, y = 112, w = W, h = H - 112 })
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- the Hijri calendar

local function hijri_screen()
  local day0 = today()
  local y, m = T.hijri(day0 + state.hijri_adjust)
  local dates = require("dates")
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local V = ui.class(ui.View)
  local header, v
  local function flip(d)
    m = m + d
    if m > 12 then m, y = 1, y + 1 elseif m < 1 then m, y = 12, y - 1 end
    header.title = T.MONTHS[m] .. " " .. y
    scr:redraw("text")
  end
  header = scr:add(ui.Header{ title = T.MONTHS[m] .. " " .. y, actions = { { label = "‹", fn = function() flip(-1) end }, { label = "›", fn = function() flip(1) end },
    { label = tr("Adjust"), fn = function()
      ui.choose{ title = tr("The month began"), options = { { id = -2, label = tr("2 days later") }, { id = -1, label = tr("1 day later") }, { id = 0, label = tr("As calculated") }, { id = 1, label = tr("1 day earlier") }, { id = 2, label = tr("2 days earlier") } },
        selected = state.hijri_adjust, on_choose = function(id) state.hijri_adjust = id; store.save(); scr:redraw("text") end } end } } })
  function V:draw_self()
    local first = T.hijri_to_day(y, m, 1) - state.hijri_adjust
    local n = T.hijri_month_days(y, m)
    local fd = dates.first_day()
    local f, fb, fs = ui.font(24, true), ui.font(34, true), ui.font(20)
    local cw = (W - 2 * M) // 7
    for i = 0, 6 do
      local t = dates.DAYS_SHORT[(fd + i) % 7 + 1]
      S.text(M + i * cw + (cw - f:width(t)) // 2, self.y + 20, t, f, ui.DARK)
    end
    local col = ((first + 4) % 7 - fd) % 7
    for d = 1, n do
      local i = col + d - 1
      local x, yy = M + (i % 7) * cw, self.y + 70 + (i // 7) * 120
      local is = first + d - 1 == day0
      local ev
      for _, e in ipairs(T.EVENTS) do if e[1] == m and e[2] == d then ev = e end end
      if is then S.rrect(x + 6, yy, cw - 12, 108, 18, ui.BLACK) elseif ev then S.rrect_outline(x + 6, yy, cw - 12, 108, 18, 3, ui.BLACK) end
      local t = tostring(d)
      S.text(x + (cw - fb:width(t)) // 2, yy + 12, t, fb, is and ui.WHITE or ui.BLACK)
      local _, gm, gd = dates.civil(first + d - 1)
      local gt = gd .. "." .. gm .. "."
      S.text(x + (cw - fs:width(gt)) // 2, yy + 66, gt, fs, is and ui.LIGHT or ui.DARK)
    end
    local yy = self.y + 70 + 6 * 120 + 16
    for _, e in ipairs(T.EVENTS) do
      if e[1] == m and yy < self.y + self.h - 50 then
        S.text(M, yy, e[2] .. " " .. T.MONTHS[m] .. "  ·  " .. e[3], ui.font(28))
        yy = yy + 50
      end
    end
  end
  v = scr:add(V{ x = 0, y = 112, w = W, h = H - 112 })
  function v:on_swipe(d) flip(d == "left" and 1 or d == "right" and -1 or 0) end
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- adhkar, duas, tasbih

local function adhkar_screen(kind)
  local blocks = {}
  local fa, f, fi, fs = R.arabic(state.size * 1.35), gx.font.get(state.size, false, "Noto Serif"), gx.font.get(state.size - 2, false, "Noto Serif", true), ui.font(20)
  for _, a in ipairs(store.adhkar()) do
    if a.type == 0 or a.type == kind then
      blocks[#blocks + 1] = { text = a.count > 1 and trf("%d times", a.count) or tr("Once"), font = ui.font(22, true), gray = ui.DARK, keep = true, before = 12 }
      blocks[#blocks + 1] = { text = a.arabic, font = fa, rtl = true, leading = 0.98, after = 8 }
      blocks[#blocks + 1] = { text = a.say, font = fi, gray = ui.DARK, after = 8 }
      blocks[#blocks + 1] = { text = a.text, font = f, after = 8 }
      blocks[#blocks + 1] = { text = a.source, font = fs, gray = ui.DARK, after = 10 }
      blocks[#blocks + 1] = { rule = true, after = 10 }
    end
  end
  flow.reader{ title = kind == 1 and tr("Morning adhkar") or tr("Evening adhkar"), blocks = blocks }
end

local DUAS = { { 1, 5, 7 }, { 2, 127 }, { 2, 128 }, { 2, 201 }, { 2, 250 }, { 2, 286 }, { 3, 8, 9 }, { 3, 16 }, { 3, 38 }, { 3, 53 }, { 3, 147 }, { 3, 191, 194 }, { 4, 75 }, { 5, 83 }, { 5, 114 }, { 7, 23 }, { 7, 47 }, { 7, 89 },
  { 7, 126 }, { 9, 129 }, { 10, 85, 86 }, { 11, 47 }, { 12, 101 }, { 14, 35 }, { 14, 40, 41 }, { 17, 24 }, { 17, 80 }, { 18, 10 }, { 20, 25, 28 }, { 20, 114 }, { 21, 83 }, { 21, 87 }, { 21, 89 }, { 23, 29 }, { 23, 97, 98 },
  { 23, 109 }, { 23, 118 }, { 25, 65 }, { 25, 74 }, { 26, 83, 85 }, { 27, 19 }, { 28, 16 }, { 28, 24 }, { 29, 30 }, { 37, 100 }, { 40, 7, 9 }, { 44, 12 }, { 46, 15 }, { 54, 10 }, { 59, 10 }, { 60, 4, 5 }, { 66, 8 }, { 71, 28 }, { 113, 1, 5 }, { 114, 1, 6 } }
local function duas_screen()
  local blocks = {}
  local fa, f = R.arabic(state.size * 1.35), gx.font.get(state.size, false, "Noto Serif")
  for _, d in ipairs(DUAS) do
    local a = store.global(d[1], d[2])
    local b = store.global(d[1], d[3] or d[2])
    local ar, tx = {}, {}
    for g = a, b do
      ar[#ar + 1] = store.verse(g)
      local id = state.translations[1]
      if id then tx[#tx + 1] = flow.plain(store.verse(g, id)) end
    end
    blocks[#blocks + 1] = { text = store.ref_text(d[1], d[2]) .. (d[3] and ("–" .. d[3]) or ""), font = ui.font(22, true), gray = ui.DARK, keep = true, before = 12, data = a }
    blocks[#blocks + 1] = { text = table.concat(ar, " "), font = fa, rtl = true, leading = 0.98, after = 8, data = a }
    if #tx > 0 then blocks[#blocks + 1] = { text = table.concat(tx, " "), font = f, after = 12, data = a } end
  end
  flow.reader{ title = tr("Duas of the Quran"), blocks = blocks, on_hold = function(_, line) if line.block.data then R.open(line.block.data) end end }
end

local function tasbih_screen()
  local PH = { { "سُبْحَانَ اللَّهِ", "SubhanAllah", 33 }, { "الْحَمْدُ لِلَّهِ", "Alhamdulillah", 33 }, { "اللَّهُ أَكْبَرُ", "Allahu Akbar", 34 }, { "أَسْتَغْفِرُ اللَّهَ", "Astaghfirullah", 100 },
    { "لَا إِلَٰهَ إِلَّا اللَّهُ", "La ilaha illallah", 100 }, { "اللَّهُمَّ صَلِّ عَلَىٰ مُحَمَّدٍ", "Allahumma salli ala Muhammad", 100 } }
  local t = state.tasbih
  t.i = t.i or 1
  t.n = t.n or 0
  t.total = t.total or 0
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local pad
  scr:add(ui.Header{ title = tr("Tasbih"), back = function() store.save(); ui.pop_screen() end, actions = {
    { label = tr("Phrase"), fn = function()
      local o = {}
      for i, p in ipairs(PH) do o[#o + 1] = { id = i, label = p[2], sub = p[1] .. "  ·  " .. p[3] } end
      ui.choose{ title = tr("Phrase"), options = o, selected = t.i, on_choose = function(i) t.i, t.n = i, 0; store.save(); scr:redraw("text") end } end },
    { icon = "refresh", fn = function() t.n = 0; store.save(); pad:redraw("text") end } } })
  local V = ui.class(ui.View)
  function V:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local p = PH[t.i]
    local fa = R.arabic(80)
    S.text((W - fa:width(p[1])) // 2, self.y + 60, p[1], fa)
    local f = ui.font(32)
    S.text((W - f:width(p[2])) // 2, self.y + 260, p[2], f, ui.DARK)
    local cx, cy, r = W // 2, self.y + 660, 280
    S.circle(cx, cy, r, ui.BLACK, 6)
    for i = 1, p[3] do
      local a = math.rad(i * 360 / p[3])
      local x, y = math.floor(cx + math.sin(a) * (r - 34)), math.floor(cy - math.cos(a) * (r - 34))
      if i <= t.n then S.circle(x, y, p[3] > 40 and 6 or 12, ui.BLACK) else S.circle(x, y, p[3] > 40 and 5 or 10, ui.BLACK, 2) end
    end
    local fb = gx.font.get(130, true, "Noto Sans")
    local n = tostring(t.n)
    S.text(cx - fb:width(n) // 2, cy - fb:height() // 2 - 10, n, fb)
    local s = "/ " .. p[3]
    S.text(cx - f:width(s) // 2, cy + 80, s, f, ui.DARK)
    local h = trf("Tap anywhere to count  ·  %d in all", t.total)
    S.text((W - ui.font(24):width(h)) // 2, self.y + self.h - 80, h, ui.font(24), ui.DARK)
  end
  function V:on_tap()
    local p = PH[t.i]
    if t.n >= p[3] then
      t.n = 0
      if t.i < 3 then t.i = t.i + 1 elseif t.i == 3 then t.i = 1; ui.toast(tr("33 + 33 + 34: done"), 2000) end
      store.save()
      self:redraw("text")
      return
    end
    t.n = t.n + 1
    t.total = t.total + 1
    self:redraw(t.n == p[3] and "text" or "fast")
  end
  pad = scr:add(V{ x = 0, y = 112, w = W, h = H - 112 })
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- hadith

local HLANG = { eng = "English", ara = "العربية", fra = "Français", ind = "Bahasa Indonesia", tur = "Türkçe", urd = "اردو", ben = "বাংলা", rus = "Русский", tam = "தமிழ்" }
local function hadith_screen()
  local items = {}
  for _, b in ipairs(store.hadith_books()) do
    items[#items + 1] = { title = b.name, sub = trn("%d chapter", "%d chapters", #b.sections), fn = function()
      local l = {}
      for i, s in ipairs(b.sections) do
        l[#l + 1] = { title = s.n .. ".  " .. s.name, sub = trf("Hadith %d–%d", s.first, s.last), fn = function()
          local function open(k, page)
            local sec = b.sections[k]
            ui.toast(tr("Loading…"), 1500)
            store.hadith(b, sec, function(list, err)
              if not list then ui.toast(trf("Not loaded: %s", err or "?"), 3500) return end
              local blocks = { { text = sec.name, font = gx.font.get(state.size + 10, true, "Noto Serif"), align = "center", after = 24 } }
              local f, fa = gx.font.get(state.size, false, "Noto Serif"), R.arabic(state.size * 1.2)
              for _, h in ipairs(list) do
                blocks[#blocks + 1] = { text = tostring(h.n), font = ui.font(22, true), gray = ui.DARK, keep = true, before = 10, data = h }
                if h.arabic and h.arabic ~= "" and state.hadith_arabic ~= false then blocks[#blocks + 1] = { text = h.arabic, font = fa, rtl = true, leading = 0.98, after = 8, data = h } end
                if h.text ~= "" and state.hadith_lang ~= "ara" then blocks[#blocks + 1] = { text = h.text:gsub("<[^>]+>", " "), font = f, after = 8, data = h } end
                if #h.grades > 0 then blocks[#blocks + 1] = { text = table.concat(h.grades, "  ·  "), font = ui.font(20), gray = ui.DARK, after = 8, data = h } end
              end
              local r
              r = flow.reader{ title = b.name .. "  ·  " .. sec.name, blocks = blocks, page = page,
                on_end = function(d) if b.sections[k + d] then ui.pop_screen(); open(k + d, d < 0 and "end" or 1) else ui.toast(tr("The last chapter")) end end,
                on_hold = function(_, line)
                  local h = line.block.data
                  if not h then return end
                  ui.menu{ title = b.name .. " " .. h.n, items = { { label = tr("Copy"), fn = function() gx.clipboard.set((h.arabic and (h.arabic .. "\n") or "") .. h.text .. "\n(" .. b.name .. " " .. h.n .. ")"); ui.toast(tr("Copied")) end } } }
                end }
            end)
          end
          open(i)
        end }
      end
      ui.list_screen{ title = b.name, items = l, item_h = 104 }
    end }
  end
  ui.list_screen{ title = tr("Hadith"), items = items, item_h = 110, actions = { { label = tr("Language"), fn = function()
    local o = {}
    for _, c in ipairs({ "eng", "ara", "fra", "ind", "tur", "urd", "ben", "rus", "tam" }) do o[#o + 1] = { id = c, label = HLANG[c] } end
    ui.choose{ title = tr("Language"), options = o, selected = state.hadith_lang, on_choose = function(id) state.hadith_lang = id; store.save() end } end } } }
end

-- ---------------------------------------------------------------- search, marks, plan

local function snippet(x)
  local id = x.where ~= "arabic" and x.where or state.translations[1]
  return id and flow.plain(store.verse(x.g, id)) or nil
end
local function verse_list(title, list, empty, actions)
  local items = {}
  for _, x in ipairs(list) do
    local s, v = store.locate(x.g)
    items[#items + 1] = { title = store.ref_text(s, v), sub = x.text and x.text ~= "" and x.text or snippet(x), arabic = store.verse(x.g), g = x.g }
  end
  local scr = ui.list_screen{ title = title, items = items, item_h = 200, empty = empty, actions = actions, draw_item = function(it, x, y, w, h)
    S.fill(x, y, w, h, ui.WHITE)
    S.text(x + M, y + 12, it.title, ui.font(24, true))
    local fa = R.arabic(34)
    local tw = math.min(w - 2 * M, fa:width(it.arabic))
    S.text_ellipsis(x + w - M - tw, y + 40, it.arabic, fa, w - 2 * M)
    if it.sub then S.text_wrap(x + M, y + 110, it.sub, ui.font(24), w - 2 * M, 2, 2, ui.DARK) end
    S.fill(x + M, y + h - 1, w - 2 * M, 1, ui.LIGHT)
  end }
  scr.pager.on_item = function(_, it) R.open(it.g) end
end

local function search()
  ui.ask_text{ title = tr("Search"), placeholder = tr("Al-Kahf 10, 2:255, or words"), done_label = tr("Search"), allow_empty = false, on_done = function(q)
    local s, v = store.parse(q)
    if s then R.open(store.global(s, v or 1)) return end
    ui.toast(tr("Searching…"), 1500)
    ui.after(50, function()
      local l = store.search(q)
      if #l == 0 and #state.translations == 0 then ui.toast(tr("Nothing found. Load a translation to search in your language."), 3500) return end
      verse_list("“" .. q .. "”  ·  " .. #l, l, tr("Nothing found."))
    end)
  end }
end

local function marks_screen()
  verse_list(tr("Bookmarks and notes"), state.marks, tr("Hold a verse while reading to bookmark it or write a note."))
end

local function plan_screen()
  local p = state.plan
  if not p then
    ui.choose{ title = tr("Finish the Quran in…"), options = { { id = 30, label = tr("30 days"), sub = tr("a juz a day") }, { id = 7, label = tr("7 days"), sub = tr("a manzil a day") }, { id = 60, label = tr("60 days") }, { id = 90, label = tr("90 days") },
      { id = 180, label = tr("6 months") }, { id = 365, label = tr("a year") } }, on_choose = function(n)
      state.plan = { start = today(), days = n, pos = 0 }
      store.save()
      plan_screen()
    end }
    return
  end
  local day = today() - p.start + 1
  local goal = math.min(6236, math.ceil(6236 * day / p.days))
  local s, v = store.locate(math.min(6236, p.pos + 1))
  local gs, gv = store.locate(goal)
  local done = p.pos >= 6236
  ui.dialog{ title = trf("Day %d of %d", math.min(day, p.days), p.days), text = done and tr("You have finished the Quran. May it be accepted.") or
      (trf("Read so far: %d%%", p.pos * 100 // 6236) .. "\n\n" .. (p.pos >= goal and tr("Today's part is done.") or trf("Today: from %s to %s", store.ref_text(s, v), store.ref_text(gs, gv))) .. "\n\n" .. tr("Verses count when you turn past them, in order.")),
    buttons = { { label = tr("Stop the plan"), on_tap = function() state.plan = nil; store.save() end }, { label = done and tr("OK") or tr("Read"), on_tap = function() if not done then R.open(p.pos + 1) end end } } }
end

local function settings()
  ui.list_screen{ title = tr("Settings"), item_h = 116, items = {
    { title = tr("Text"), sub = tr("Layout, size, translations, tafsir"), icon = "text", fn = function() R.text_settings() end },
    { title = tr("Prayer times"), sub = tr("Place, method, reminders"), icon = "clock", fn = prayer_screen },
    { title = tr("Delete loaded tafsirs and hadith"), sub = tr("They are loaded again when you open them"), icon = "trash", fn = function()
      ui.confirm{ title = tr("Delete them?"), text = tr("Translations, bookmarks and notes stay."), ok = tr("Delete"), on_ok = function()
        for _, d in ipairs({ "tafsir", "hadith" }) do for _, f in ipairs(gx.fs.list(d) or {}) do gx.fs.remove(d .. "/" .. f.name) end end
        ui.toast(tr("Deleted")) end } end },
    { title = tr("About"), icon = "info", fn = function()
      ui.dialog{ title = tr("Quran"), text = tr("Arabic text: Tanzil Project (tanzil.net), Uthmani, unchanged. Translations, tafsirs and hadith: the open collections quran-api and hadith-api by fawazahmed0 and tafsir_api by spa5k. Adhkar: Seen-Arabic (MIT). Cities: GeoNames (CC BY). Font: Amiri Quran (SIL Open Font License).\n\nPrayer times and the Hijri calendar are calculated; follow your mosque where they differ."), buttons = { { label = tr("OK") } } } end },
  } }
end

-- ---------------------------------------------------------------- home

local home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
home:add(ui.Header{ title = tr("Quran"), back = false, actions = { { icon = "search", fn = search }, { icon = "settings", fn = settings } } })
local VOTD = { { 2, 152 }, { 2, 186 }, { 2, 255 }, { 2, 286 }, { 3, 139 }, { 3, 159 }, { 8, 46 }, { 9, 51 }, { 11, 88 }, { 13, 28 }, { 14, 7 }, { 16, 97 }, { 16, 128 }, { 17, 82 }, { 20, 46 }, { 23, 1 }, { 24, 35 }, { 25, 63 }, { 29, 69 }, { 30, 21 },
  { 33, 41 }, { 39, 53 }, { 40, 60 }, { 41, 34 }, { 42, 30 }, { 47, 7 }, { 49, 13 }, { 50, 16 }, { 55, 13 }, { 57, 4 }, { 59, 22 }, { 64, 11 }, { 65, 3 }, { 67, 2 }, { 93, 5 }, { 94, 6 }, { 103, 3 }, { 112, 1 } }
local Home = ui.class(ui.View)
function Home:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  self.zones = {}
  local y = self.y + 24
  local fl, fb, f = ui.font(20, true), ui.font(34, true), ui.font(24)
  local last = state.history[1]
  local g = last and last.g or 1
  local s, v = store.locate(g)
  S.rrect(M, y, W - 2 * M, 130, 24, ui.BLACK)
  S.text(M + 30, y + 20, last and tr("CONTINUE READING") or tr("START READING"), fl, ui.LIGHT)
  S.text_ellipsis(M + 30, y + 54, store.ref_text(s, v), fb, W - 2 * M - 330, ui.WHITE)
  local fa = R.arabic(48)
  S.text(W - M - 30 - fa:width(store.surahs[s].arabic), y + (130 - fa:height()) // 2, store.surahs[s].arabic, fa, ui.WHITE)
  self.zones[#self.zones + 1] = { x = 0, w = W, y = y, h = 130, fn = function() R.open(g) end }
  y = y + 150
  -- prayer times
  local day = today()
  local hy, hm, hd = T.hijri(day + state.hijri_adjust)
  S.rrect_outline(M, y, W - 2 * M, 190, 24, 2, ui.BLACK)
  local hdate = hd .. " " .. T.MONTHS[hm] .. " " .. hy
  if state.place then
    local n, _, left = next_prayer()
    local head = n and trf("%s in %s", PRAYER[n], ui.duration_text(math.floor(left * 60) * 60)) or tr("Prayer times")
    S.text(M + 30, y + 18, head, ui.font(30, true))
    S.text(W - M - 30 - f:width(hdate), y + 22, hdate, f, ui.DARK)
    local t = times_of(day)
    local cw = (W - 2 * M - 40) // 6
    for i, k in ipairs(T.NAMES) do
      local x = M + 20 + (i - 1) * cw
      local on = k == n
      if on then S.rrect(x + 4, y + 78, cw - 8, 94, 16, ui.BLACK) end
      local fg = on and ui.WHITE or ui.BLACK
      S.text(x + (cw - f:width(PRAYER[k])) // 2, y + 90, PRAYER[k], f, on and ui.WHITE or ui.DARK)
      local tt = T.text(t[k])
      local ft = ui.font(26, true)
      S.text(x + (cw - ft:width(tt)) // 2, y + 126, tt, ft, fg)
    end
  else
    S.text(M + 30, y + 24, hdate, ui.font(30, true))
    S.text_wrap(M + 30, y + 84, tr("Tap to choose your city and see the prayer times."), f, W - 2 * M - 60, 2, 4, ui.DARK)
  end
  self.zones[#self.zones + 1] = { x = 0, w = W, y = y, h = 190, fn = prayer_screen }
  y = y + 210
  -- a verse for the day
  local vd = VOTD[day % #VOTD + 1]
  local vg = store.global(vd[1], vd[2])
  local lines = flow.layout({ { text = store.verse(vg), font = R.arabic(40), rtl = true, leading = 1.05 } }, W - 2 * M - 60)
  local nl = math.min(#lines, 2)
  local tl = state.translations[1] and flow.plain(store.verse(vg, state.translations[1]))
  local hh = 70 + lines[nl].y + lines[nl].h + (tl and 84 or 0)
  S.rrect(M, y, W - 2 * M, hh, 24, ui.LIGHT)
  S.text(M + 30, y + 16, tr("VERSE OF THE DAY") .. "  ·  " .. store.ref_text(vd[1], vd[2]), fl, ui.DARK)
  flow.draw(lines, { first = 1, last = nl, y = 0 }, M + 30, y + 46)
  if tl then S.text_wrap(M + 30, y + hh - 84, tl, gx.font.get(24, false, "Noto Serif", true), W - 2 * M - 60, 2, 2, ui.BLACK) end
  self.zones[#self.zones + 1] = { x = 0, w = W, y = y, h = hh, fn = function() R.open(vg) end }
  y = y + hh + 14
  local tools = { { tr("Surahs"), "contents", function() R.surahs() end }, { tr("Plan"), "target", plan_screen }, { tr("Bookmarks"), "bookmark", marks_screen }, { tr("Hadith"), "book", hadith_screen },
    { tr("Duas"), "highlight", duas_screen }, { tr("Adhkar"), "sun", function()
      local lt = gx.time.localtime()
      ui.menu{ title = tr("Adhkar"), items = { { label = tr("Morning adhkar"), fn = function() adhkar_screen(1) end }, { label = tr("Evening adhkar"), fn = function() adhkar_screen(2) end } } } end },
    { tr("Tasbih"), "refresh", tasbih_screen }, { tr("Qibla"), "globe", qibla_screen }, { tr("Hijri calendar"), "calendar", hijri_screen } }
  local cols, cw = 3, (W - 2 * M) // 3
  local ch = math.min(150, (self.y + self.h - y - 10) // 3)
  for i, t in ipairs(tools) do
    local cx, cy = M + ((i - 1) % cols) * cw, y + ((i - 1) // cols) * ch
    S.rrect_outline(cx + 8, cy + 8, cw - 16, ch - 16, 20, 2, ui.BLACK)
    ui.draw_icon(t[2], cx + (cw - 48) // 2, cy + 14, 48, 48, 42, ui.BLACK)
    local ft = ui.font(22, true)
    S.text(cx + (cw - ft:width(t[1])) // 2, cy + ch - 24 - ft:height(), t[1], ft)
    self.zones[#self.zones + 1] = { x = cx, w = cw, y = cy, h = ch, fn = t[3] }
  end
end
function Home:on_tap(x, y)
  for _, z in ipairs(self.zones or {}) do if x >= z.x and x < z.x + z.w and y >= z.y and y < z.y + z.h then z.fn() return end end
end
home:add(Home{ x = 0, y = 112, w = W, h = H - 112 })

set_alarms()
ui.set_root(home)
-- which translation: asked when the app is opened for the first time
ui.after(50, function() R.first_time(function() home:redraw("text") end) end)
ui.every_minute(function() if ui.screen_depth() == 0 and not ui.paused and not ui.top_overlay() then home:redraw("text") end end)
ui.run{
  on_quit = function() store.save() end,
  on_pause = function() store.save() end,
  on_wake = function() set_alarms() end,
}

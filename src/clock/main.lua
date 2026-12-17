--[[
Clock - a GlyphexOS app.

  Clock       the time in big digits (or an analog face: tap it), the date,
              the next alarm, and up to five world clocks
  Alarms      alarms that wake the reader from sleep: the system rings them
              (gx.alarm) with the front light and the LED flashing, Snooze and
              Dismiss, even when this app is closed. Repeat on weekdays,
              label, snooze length, light on or off
  Timer       a countdown that rings through the same system alarm, so it
              works with the app closed or the reader asleep; pause, +1 min
  Stopwatch   start, stop, laps (fastest and slowest marked); keeps running
              while the app is closed
  Reading     Lectern's reading timer: every timer you used (book, planned,
              read, pages, how it ended), your totals, and its settings
              (usual length, picture, message, finish the page)

E Ink: the screen changes once a minute on the Clock tab; the timer and the
stopwatch redraw only their digits, once a second, while they are in front.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40
local TAB_H = 124
local LECTERN = "org.glyphex.lectern"
local HISTORY = (gx.paths and gx.paths.home or "/home/reader") .. "/.local/share/glyphex/reading-timers.tsv"
local DAY_SHORT = { [0] = tr("Sun"), tr("Mon"), tr("Tue"), tr("Wed"), tr("Thu"), tr("Fri"), tr("Sat") }
local DAY_LETTER = { [0] = "S", "M", "T", "W", "T", "F", "S" }
local DAY_LONG = { [0] = tr("Sunday"), tr("Monday"), tr("Tuesday"), tr("Wednesday"), tr("Thursday"), tr("Friday"), tr("Saturday") }
local MONTH = { tr("January"), tr("February"), tr("March"), tr("April"), tr("May"), tr("June"), tr("July"), tr("August"), tr("September"), tr("October"),
                tr("November"), tr("December") }

-- ---------------------------------------------------------------- state

local st = { tab = "clock", analog = false, cities = {}, timer = { set = 300 }, sw = { base = 0, laps = {} } }

local function serialize(v, ind)
  ind = ind or ""
  if type(v) == "table" then
    local out = { "{\n" }
    for k, x in pairs(v) do
      local key = type(k) == "number" and ("[" .. k .. "]") or ("[" .. string.format("%q", k) .. "]")
      out[#out + 1] = ind .. "  " .. key .. " = " .. serialize(x, ind .. "  ") .. ",\n"
    end
    out[#out + 1] = ind .. "}"
    return table.concat(out)
  elseif type(v) == "string" then return string.format("%q", v)
  else return tostring(v) end
end

local function save() gx.fs.write("state.lua", "return " .. serialize(st) .. "\n") end

do
  local t = gx.fs.read("state.lua")
  if t then
    local f = load(t, "state", "t", {})
    local ok, v = pcall(f or function() end)
    if ok and type(v) == "table" then
      for k, x in pairs(v) do st[k] = x end
    end
  end
  st.cities = st.cities or {}
  st.timer = st.timer or { set = 300 }
  st.sw = st.sw or { base = 0, laps = {} }
  st.sw.laps = st.sw.laps or {}
end

-- ---------------------------------------------------------------- helpers

local fonts = {}
local function big(px, bold)
  local k = px .. (bold and "b" or "")
  if fonts[k] == nil then
    local f
    for _, fam in ipairs({ tr("Liberation Sans"), tr("Noto Sans") }) do
      local ok, x = pcall(gx.font.family, fam, px, { bold = bold })
      if ok and x then f = x; break end
    end
    fonts[k] = f or ui.font(64, true)
  end
  return fonts[k]
end

local function h24()
  local v = gx.settings.get("time.24h")
  return v == nil or v == true or v == 1 or v == "1"
end

local function hm(h, m)
  if h24() then return string.format("%02d:%02d", h, m), nil end
  return string.format("%d:%02d", (h + 11) % 12 + 1, m), h < 12 and "AM" or "PM"
end

local function now() return gx.time.now() end
local function dur(sec)
  sec = math.max(0, math.floor(sec + 0.5))
  local h, m, s = sec // 3600, sec // 60 % 60, sec % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
  return string.format("%02d:%02d", m, s)
end
local function words(sec)
  sec = math.max(0, math.floor(sec))
  local d, h, m = sec // 86400, sec // 3600 % 24, (sec + 59) // 60 % 60
  if sec < 60 then return tr("less than a minute") end
  local t = {}
  if d > 0 then t[#t + 1] = trn("%s day", "%s days", d) end
  if h > 0 then t[#t + 1] = h .. " h" end
  if m > 0 and d == 0 then t[#t + 1] = trf("%s min", m) end
  return table.concat(t, " ")
end

local function center(text, y, f, gray, x, w)
  x, w = x or 0, w or W
  S.text(x + (w - f:width(text)) // 2, y, text, f, gray or ui.BLACK)
end

local function days_text(days)
  if not days or #days == 0 then return tr("Once") end
  local set = {}
  for _, d in ipairs(days) do set[d] = true end
  if #days == 7 then return tr("Every day") end
  if #days == 5 and not set[0] and not set[6] then return tr("Weekdays") end
  if #days == 2 and set[0] and set[6] then return tr("Weekends") end
  local t = {}
  for d = 1, 7 do local dd = d % 7; if set[dd] then t[#t + 1] = DAY_SHORT[dd] end end
  return table.concat(t, ", ")
end

local function pressed(v)
  if v.draw_self then v:draw_self(true); S.refresh_sync("fast") end
end

-- a rounded button drawn by hand (inside custom views)
local function pill(x, y, w, h, label, filled, f, disabled)
  f = f or ui.font(28, true)
  S.rrect(x, y, w, h, h // 2, filled and ui.BLACK or ui.WHITE)
  if not filled then S.rrect_outline(x, y, w, h, h // 2, 3, disabled and ui.LIGHT or ui.BLACK) end
  local g = filled and ui.WHITE or (disabled and ui.LIGHT or ui.BLACK)
  S.text(x + (w - f:width(label)) // 2, y + (h - f:height()) // 2, label, f, g)
  return { x = x, y = y, w = w, h = h }
end
local function hit(r, x, y) return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

-- ---------------------------------------------------------------- the frame: content + tabs

local TABS = {
  { id = "clock", label = tr("Clock"), icon = "clock" },
  { id = "alarms", label = tr("Alarms"), icon = "alarm" },
  { id = "timer", label = tr("Timer"), icon = "timer" },
  { id = "stopwatch", label = tr("Stopwatch"), icon = "stopwatch" },
  { id = "reading", label = tr("Reading"), icon = "book" },
}

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
local content
local ticker
local show_tab     -- forward

local TabBar = ui.class(ui.View)
function TabBar:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  S.fill(self.x, self.y, self.w, 2, ui.BLACK)
  local cw = self.w // #TABS
  for i, t in ipairs(TABS) do
    local x = self.x + (i - 1) * cw
    local on = st.tab == t.id
    if on then S.fill(x + 24, self.y + 2, cw - 48, 7, ui.BLACK) end
    ui.draw_icon(t.icon, x + (cw - 60) // 2, self.y + 18, 60, 60, 50, on and ui.BLACK or ui.DARK, false)
    local f = ui.font(22, on)
    S.text(x + (cw - f:width(t.label)) // 2, self.y + self.h - f:height() - 12, t.label, f, on and ui.BLACK or ui.DARK)
  end
end
function TabBar:on_tap(x)
  local i = math.max(1, math.min(#TABS, (x - self.x) // (self.w // #TABS) + 1))
  if TABS[i].id ~= st.tab then show_tab(TABS[i].id) end
end
local tabbar = TabBar{ x = 0, y = H - TAB_H, w = W, h = TAB_H }

local function every(ms, fn)
  if ticker then ui.cancel(ticker); ticker = nil end
  if ms then ticker = ui.every(ms, fn) end
end

-- ---------------------------------------------------------------- Clock tab

local function zones()
  local z = gx.time.zones and gx.time.zones() or {}
  local by_id = {}
  for _, c in ipairs(z) do by_id[c.id] = c end
  return z, by_id
end

local ClockView = ui.class(ui.View)

function ClockView:draw_face(cx, cy, r, t)
  S.circle(cx, cy, r, ui.BLACK, 8)
  for k = 0, 59 do
    local a = k * math.pi / 30
    local r0 = k % 5 == 0 and r - 34 or r - 16
    local w = k % 15 == 0 and 9 or (k % 5 == 0 and 6 or 2)
    S.line(math.floor(cx + math.sin(a) * r0), math.floor(cy - math.cos(a) * r0),
           math.floor(cx + math.sin(a) * (r - 10)), math.floor(cy - math.cos(a) * (r - 10)), w, k % 5 == 0 and ui.BLACK or ui.DARK)
  end
  local f = big(40, true)
  for k = 1, 12 do
    local a = k * math.pi / 6
    local s = tostring(k)
    S.text(math.floor(cx + math.sin(a) * (r - 74) - f:width(s) / 2), math.floor(cy - math.cos(a) * (r - 74) - f:height() / 2), s, f)
  end
  local ha = ((t.hour % 12) + t.min / 60) * math.pi / 6
  local ma = t.min * math.pi / 30
  S.line(cx, cy, math.floor(cx + math.sin(ha) * r * 0.5), math.floor(cy - math.cos(ha) * r * 0.5), 18, ui.BLACK)
  S.line(cx, cy, math.floor(cx + math.sin(ma) * r * 0.78), math.floor(cy - math.cos(ma) * r * 0.78), 10, ui.BLACK)
  S.circle(cx, cy, 16, ui.BLACK)
  S.circle(cx, cy, 6, ui.WHITE)
end

function ClockView:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local t = gx.time.localtime()
  if not t then
    center(tr("The clock is not set yet"), 300, ui.font(36, true))
    center(tr("It is set the next time Wi-Fi connects."), 360, ui.font(28), ui.DARK)
    return
  end
  local y = self.y + 30
  self.face = { x = 0, y = y, w = W, h = 520 }
  if st.analog then
    ui.unmirrored(self.face, self.draw_face, self, W // 2, y + 250, 240, t)   -- a clock face is never mirrored
    local s, ap = hm(t.hour, t.min)
    center(s .. (ap and (" " .. ap) or ""), y + 510, ui.font(32, true), ui.DARK)
    y = y + 560
  else
    local s, ap = hm(t.hour, t.min)
    local f = big(250, true)
    local tw = f:width(s) + (ap and big(64, true):width(ap) + 20 or 0)
    local x = (W - tw) // 2
    S.text(x, y + 40, s, f)
    if ap then S.text(x + f:width(s) + 20, y + 40 + f:height() - big(64, true):height() - 40, ap, big(64, true), ui.DARK) end
    y = y + 40 + f:height()
  end
  local date = string.format("%s, %d %s %d", DAY_LONG[t.wday], t.day, MONTH[t.month], t.year)
  center(date, y + 10, ui.font(40, true))
  y = y + 10 + ui.font(40, true):height() + 14
  local na = gx.alarm and gx.alarm.next and gx.alarm.next()
  if na then
    local lt = gx.time.localtime(na)
    local s, ap = hm(lt.hour, lt.min)
    local label = trf("Next alarm %s · in %s", s .. (ap and (" " .. ap) or ""), words(na - now()))
    local f = ui.font(28)
    local iw = 44
    local x = (W - f:width(label) - iw - 12) // 2
    ui.draw_icon("alarm", x, y - 4, iw, iw, 40, ui.DARK, false)
    S.text(x + iw + 12, y, label, f, ui.DARK)
  else
    center(tr("No alarm set"), y, ui.font(28), ui.GRAY)
  end
  y = y + 70
  -- world clocks
  self.rows = {}
  local hy = math.max(y, self.y + 700)
  S.text(M, hy + 10, tr("WORLD CLOCKS"), ui.font(24, true), ui.DARK)
  self.add = pill(W - M - 230, hy, 230, 64, tr("+ Add city"), false, ui.font(26, true), #st.cities >= 5)
  S.fill(M, hy + 74, W - 2 * M, 3, ui.BLACK)
  y = hy + 80
  local _, by_id = zones()
  local here = gx.time.localtime(now())
  if #st.cities == 0 then
    S.text_wrap(M, y + 30, tr("Add cities to see their time next to yours: friends, family, the places you travel to."),
                ui.font(26), W - 2 * M, 3, 4, ui.DARK)
  end
  for i, id in ipairs(st.cities) do
    local c = by_id[id]
    local lt = gx.time.localtime(now(), id)
    if c and lt and here then
      local rh = 100
      local ry = y + (i - 1) * rh
      local s, ap = hm(lt.hour, lt.min)
      local diff = (lt.offset or 0) - (here.offset or (gx.time.localtime(now()).offset or 0))
      local dd = (lt.year * 400 + lt.month * 32 + lt.day) - (here.year * 400 + here.month * 32 + here.day)
      local day = dd > 0 and tr("Tomorrow") or dd < 0 and tr("Yesterday") or tr("Today")
      local sign = diff >= 0 and "+" or "−"
      local ad = math.abs(diff)
      local off = diff == 0 and tr("same time") or (sign .. (ad // 60) .. (ad % 60 > 0 and string.format(":%02d", ad % 60) or "") .. " h")
      S.text_ellipsis(M, ry + 16, c.city, ui.font(32, true), W / 2)
      S.text(M, ry + 18 + ui.font(32, true):height(), day .. " · " .. off, ui.font(24), ui.DARK)
      local tf = big(56, true)
      local tt = s .. (ap and (" " .. ap) or "")
      S.text(W - M - tf:width(tt), ry + (rh - tf:height()) // 2, tt, tf)
      S.fill(M, ry + rh - 1, W - 2 * M, 1, ui.LIGHT)
      self.rows[i] = { x = 0, y = ry, w = W, h = rh, id = id, city = c.city }
    end
  end
end

local function add_city(on_done)
  local z = zones()
  local regions, seen = {}, {}
  for _, c in ipairs(z) do
    if not seen[c.region] then seen[c.region] = true; regions[#regions + 1] = c.region end
  end
  table.sort(regions)
  local items = {}
  for _, r in ipairs(regions) do
    items[#items + 1] = { title = r, fn = function()
      local cities = {}
      for _, c in ipairs(z) do
        if c.region == r then
          local lt = gx.time.localtime(now(), c.id)
          local s, ap = lt and hm(lt.hour, lt.min) or "?"
          cities[#cities + 1] = { title = c.city, right = s .. (ap and (" " .. ap) or ""), fn = function()
            ui.pop_screen(); ui.pop_screen()
            for _, x in ipairs(st.cities) do if x == c.id then return end end
            st.cities[#st.cities + 1] = c.id
            save()
            if on_done then on_done() end
          end }
        end
      end
      table.sort(cities, function(a, b) return a.title < b.title end)
      ui.list_screen{ title = r, items = cities }
    end }
  end
  ui.list_screen{ title = tr("Add a city"), items = items }
end

function ClockView:on_tap(x, y)
  if hit(self.face, x, y) then
    st.analog = not st.analog
    save()
    self:redraw("full")
    return
  end
  if hit(self.add, x, y) then
    if #st.cities >= 5 then ui.toast(tr("Up to five cities: hold one to remove it")) return end
    add_city(function() self:redraw("full") end)
    return
  end
end

function ClockView:on_long_press(x, y)
  for i, r in ipairs(self.rows or {}) do
    if hit(r, x, y) then
      ui.action_sheet{ title = r.city, subtitle = tr("World clock"), items = {
        { label = tr("Move up"), icon = "up", disabled = i == 1, fn = function()
            st.cities[i], st.cities[i - 1] = st.cities[i - 1], st.cities[i]; save(); self:redraw("text") end },
        { label = tr("Remove"), icon = "trash", danger = true, fn = function()
            table.remove(st.cities, i); save(); self:redraw("text") end },
      } }
      return
    end
  end
end

-- ---------------------------------------------------------------- Alarms tab

local ACTION = "app:org.glyphex.clock alarms"

local function alarms()
  local list = gx.alarm.list()
  local out = {}
  for _, a in ipairs(list) do
    if not a.title:match("%(snoozed%)$") and a.title ~= "Timer" then
      if not a.hour then
        local lt = gx.time.localtime(a.time)
        a.hour, a.min = lt and lt.hour or 0, lt and lt.min or 0
      end
      out[#out + 1] = a
    end
  end
  table.sort(out, function(a, b) return a.hour * 60 + a.min < b.hour * 60 + b.min end)
  return out
end

local edit_alarm   -- forward

local AlarmsView = ui.class(ui.View)
function AlarmsView:init() ui.View.init(self); self.page = 1 end

function AlarmsView:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local list = alarms()
  self.list = list
  local y = self.y + 24
  local na = gx.alarm.next()
  local head = tr("No alarm is on")
  if na then head = trf("Next alarm in %s", words(na - now())) end
  S.text(M, y, head, ui.font(34, true))
  S.text(M, y + 50, tr("The reader wakes up for its alarms, even from sleep. The front light flashes."), ui.font(22), ui.DARK)
  y = y + 100
  S.fill(M, y, W - 2 * M, 3, ui.BLACK)
  local RH = 150
  local area = self.y + self.h - 140 - y
  local per = math.max(1, area // RH)
  self.per = per
  local pages = math.max(1, (#list + per - 1) // per)
  self.page = math.min(self.page, pages)
  self.rows = {}
  if #list == 0 then
    S.text_wrap(M, y + 40, tr("No alarms yet. Tap “New alarm” to wake up to your Kobo: it lights up and shows the alarm until you dismiss or snooze it."),
                ui.font(28), W - 2 * M, 4, 6, ui.DARK)
  end
  for i = 1, per do
    local a = list[(self.page - 1) * per + i]
    if not a then break end
    local ry = y + (i - 1) * RH
    local s, ap = hm(a.hour, a.min)
    local f = big(84, true)
    local g = a.enabled and ui.BLACK or ui.GRAY
    S.text(M, ry + 18, s, f, g)
    if ap then S.text(M + f:width(s) + 10, ry + 18 + f:height() - 50, ap, ui.font(32, true), g) end
    local sub = days_text(a.days) .. (a.title ~= "" and a.title ~= "Alarm" and (" · " .. a.title) or "")
    S.text_ellipsis(M, ry + 18 + f:height() + 4, sub, ui.font(26), W - 2 * M - 140, a.enabled and ui.DARK or ui.GRAY)
    -- the switch
    local tx, ty = W - M - 110, ry + (RH - 60) // 2
    S.rrect(tx, ty, 110, 60, 30, a.enabled and ui.BLACK or ui.WHITE)
    if not a.enabled then S.rrect_outline(tx, ty, 110, 60, 30, 3, ui.BLACK) end
    S.circle(a.enabled and tx + 80 or tx + 30, ty + 30, 22, a.enabled and ui.WHITE or ui.BLACK)
    S.fill(M, ry + RH - 1, W - 2 * M, 1, ui.LIGHT)
    self.rows[#self.rows + 1] = { y = ry, h = RH, a = a, switch = { x = tx - 30, y = ry, w = 170, h = RH } }
  end
  local by = self.y + self.h - 120
  if pages > 1 then
    local t = self.page .. " / " .. pages
    S.text(M, by + 30, t, ui.font(26), ui.DARK)
    self.prev = pill(M + 110, by + 10, 90, 80, "‹", false, ui.font(40, true), self.page == 1)
    self.next = pill(M + 210, by + 10, 90, 80, "›", false, ui.font(40, true), self.page == pages)
  else self.prev, self.next = nil, nil end
  self.new = pill(W - M - 320, by + 10, 320, 90, tr("+ New alarm"), true, ui.font(30, true))
end

function AlarmsView:on_tap(x, y)
  if hit(self.new, x, y) then edit_alarm(nil, function() self:redraw("text") end) return end
  if hit(self.prev, x, y) and self.page > 1 then self.page = self.page - 1; self:redraw("text") return end
  if hit(self.next, x, y) then self.page = self.page + 1; self:redraw("text") return end
  for _, r in ipairs(self.rows or {}) do
    if y >= r.y and y < r.y + r.h then
      local a = r.a
      if hit(r.switch, x, y) then
        a.enabled = not a.enabled
        gx.alarm.set{ id = a.id, hour = a.hour, min = a.min, days = a.days, title = a.title, body = a.body,
                      snooze = a.snooze, light = a.light, enabled = a.enabled, action = ACTION }
        if a.enabled then
          local na = gx.alarm.next()
          ui.toast(trf("Alarm in %s", words((na or now()) - now())), 2000)
        end
        self:redraw("text")
      else
        edit_alarm(a, function() self:redraw("text") end)
      end
      return
    end
  end
end

function AlarmsView:on_swipe(d)
  if d == "left" or d == "up" then self.page = self.page + 1 elseif self.page > 1 then self.page = self.page - 1 else return end
  self:redraw("text")
end

-- the editor: big hour and minute with arrows, days, label, snooze, light
edit_alarm = function(a, on_done)
  local e = a and { id = a.id, hour = a.hour, min = a.min, days = {}, title = a.title, snooze = a.snooze or 10,
                    light = a.light ~= false, enabled = true }
            or { hour = 7, min = 0, days = {}, title = tr("Alarm"), snooze = 10, light = true, enabled = true }
  for _, d in ipairs(a and a.days or {}) do e.days[#e.days + 1] = d end
  local dayset = {}
  for _, d in ipairs(e.days) do dayset[d] = true end
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local Ed = ui.class(ui.View)
  local ed = Ed{ x = 0, y = 112, w = W, h = H - 112 }
  local function close() ui.pop_screen(); if on_done then on_done() end end
  local function save_it()
    local days = {}
    for d = 0, 6 do if dayset[d] then days[#days + 1] = d end end
    local id, err = gx.alarm.set{ id = e.id, hour = e.hour, min = e.min, days = days, title = e.title ~= "" and e.title or tr("Alarm"),
                                  snooze = e.snooze, light = e.light, enabled = true, action = ACTION }
    if not id then ui.toast(trf("Could not set the alarm: %s", tostring(err)), 3000) return end
    local na
    for _, x in ipairs(gx.alarm.list()) do if x.id == id then na = x.time end end
    ui.toast(trf("Alarm in %s", words((na or now()) - now())), 2500)
    close()
  end
  scr:add(ui.Header{ title = a and tr("Edit alarm") or tr("New alarm"), back = close,
                     actions = { { label = tr("Save"), fn = save_it } } })
  function Ed:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local y = self.y + 30
    local f = big(190, true)
    local s, ap = hm(e.hour, e.min)
    local hs, ms = s:match("^(%d+):(%d+)$")
    local colon = f:width(":")
    local hw, mw = f:width("00"), f:width("00")
    local tw = hw + colon + mw + (ap and 150 or 0)
    local x0 = (W - tw) // 2
    self.h_up = { x = x0, y = y, w = hw, h = 90 }
    self.m_up = { x = x0 + hw + colon, y = y, w = mw, h = 90 }
    local function arrow(r, up)
      S.rrect_outline(r.x + 20, r.y + 10, r.w - 40, 70, 20, 3, ui.BLACK)
      local cx, cy = r.x + r.w // 2, r.y + 45
      if up then S.triangle(cx - 22, cy + 12, cx + 22, cy + 12, cx, cy - 14, ui.BLACK)
      else S.triangle(cx - 22, cy - 12, cx + 22, cy - 12, cx, cy + 14, ui.BLACK) end
    end
    arrow(self.h_up, true)
    arrow(self.m_up, true)
    local ty = y + 100
    S.text(x0 + (hw - f:width(hs)) // 2, ty, hs, f)
    S.text(x0 + hw, ty, ":", f)
    S.text(x0 + hw + colon + (mw - f:width(ms)) // 2, ty, ms, f)
    if ap then
      self.ampm = { x = x0 + hw + colon + mw + 20, y = ty + 40, w = 130, h = 100 }
      pill(self.ampm.x, self.ampm.y, 130, 100, ap, true, ui.font(40, true))
    else self.ampm = nil end
    local dy = ty + f:height() + 6
    self.h_dn = { x = x0, y = dy, w = hw, h = 90 }
    self.m_dn = { x = x0 + hw + colon, y = dy, w = mw, h = 90 }
    arrow(self.h_dn, false)
    arrow(self.m_dn, false)
    -- quick minute steps
    y = dy + 110
    local q = { tr("−10 min"), "−5", "+5", tr("+10 min") }
    local qw = (W - 2 * M - 3 * 16) // 4
    self.quick = {}
    for i, t in ipairs(q) do self.quick[i] = pill(M + (i - 1) * (qw + 16), y, qw, 72, t, false, ui.font(26, true)) end
    y = y + 110
    -- repeat
    S.text(M, y, tr("REPEAT"), ui.font(24, true), ui.DARK)
    y = y + 44
    local dw = (W - 2 * M) // 7
    self.days = {}
    for i = 0, 6 do
      local d = (i + 1) % 7                -- Monday first
      local cx, cy, r = M + i * dw + dw // 2, y + 46, 42
      if dayset[d] then S.circle(cx, cy, r, ui.BLACK) else S.circle(cx, cy, r, ui.BLACK, 3) end
      local lf = ui.font(32, true)
      S.text(cx - lf:width(DAY_LETTER[d]) // 2, cy - lf:height() // 2, DAY_LETTER[d], lf, dayset[d] and ui.WHITE or ui.BLACK)
      self.days[#self.days + 1] = { x = cx - r - 6, y = cy - r - 6, w = 2 * r + 12, h = 2 * r + 12, d = d }
    end
    y = y + 110
    local chips = { { tr("Once"), {} }, { tr("Weekdays"), { 1, 2, 3, 4, 5 } }, { tr("Weekends"), { 0, 6 } }, { tr("Every day"), { 0, 1, 2, 3, 4, 5, 6 } } }
    local cw = (W - 2 * M - 3 * 16) // 4
    self.chips = {}
    for i, c in ipairs(chips) do
      local set = {}
      for _, d in ipairs(c[2]) do set[d] = true end
      local same = true
      for d = 0, 6 do if (set[d] or false) ~= (dayset[d] or false) then same = false end end
      self.chips[i] = pill(M + (i - 1) * (cw + 16), y, cw, 68, c[1], same, ui.font(24, true))
      self.chips[i].set = c[2]
    end
    y = y + 100
    -- rows: label, snooze, light
    local function row(label, value, ry)
      S.fill(M, ry, W - 2 * M, 1, ui.LIGHT)
      S.text(M, ry + 26, label, ui.font(30, true))
      local vf = ui.font(28)
      S.text(W - M - 40 - vf:width(value), ry + 28, value, vf, ui.DARK)
      S.text(W - M - ui.font(44, true):width("›"), ry + 18, "›", ui.font(44, true), ui.DARK)
      return { x = 0, y = ry, w = W, h = 96 }
    end
    self.r_label = row(tr("Label"), e.title ~= "" and e.title or tr("Alarm"), y)
    self.r_snooze = row(tr("Snooze"), trf("%s min", e.snooze), y + 96)
    S.fill(M, y + 192, W - 2 * M, 1, ui.LIGHT)
    S.text(M, y + 192 + 26, tr("Flash the front light"), ui.font(30, true))
    local tx, ty2 = W - M - 110, y + 192 + 18
    S.rrect(tx, ty2, 110, 60, 30, e.light and ui.BLACK or ui.WHITE)
    if not e.light then S.rrect_outline(tx, ty2, 110, 60, 30, 3, ui.BLACK) end
    S.circle(e.light and tx + 80 or tx + 30, ty2 + 30, 22, e.light and ui.WHITE or ui.BLACK)
    self.r_light = { x = 0, y = y + 192, w = W, h = 96 }
    y = y + 300
    if a then self.del = pill(M, y, W - 2 * M, 90, tr("Delete this alarm"), false, ui.font(30, true)) else self.del = nil end
  end
  function Ed:on_tap(x, y)
    local function bump(h, m)
      e.hour = (e.hour + h) % 24
      local t = e.hour * 60 + e.min + m
      t = t % 1440
      e.hour, e.min = t // 60, t % 60
      self:redraw("fast")
    end
    if hit(self.h_up, x, y) then bump(1, 0) return end
    if hit(self.h_dn, x, y) then bump(-1, 0) return end
    if hit(self.m_up, x, y) then bump(0, 1) return end
    if hit(self.m_dn, x, y) then bump(0, -1) return end
    if hit(self.ampm, x, y) then bump(12, 0) return end
    for i, r in ipairs(self.quick or {}) do
      if hit(r, x, y) then bump(0, ({ -10, -5, 5, 10 })[i]) return end
    end
    for _, r in ipairs(self.days or {}) do
      if hit(r, x, y) then dayset[r.d] = not dayset[r.d] or nil; self:redraw("fast") return end
    end
    for _, c in ipairs(self.chips or {}) do
      if hit(c, x, y) then dayset = {}; for _, d in ipairs(c.set) do dayset[d] = true end; self:redraw("text") return end
    end
    if hit(self.r_label, x, y) then
      ui.edit_text{ title = tr("Label"), text = e.title == "Alarm" and "" or e.title, placeholder = tr("Alarm"), max_len = 40,
        done_label = tr("Done"), on_done = function(t) e.title = t; ui.redraw_all("full") end }
      return
    end
    if hit(self.r_snooze, x, y) then
      local opts = {}
      for _, n in ipairs({ 1, 3, 5, 10, 15, 20, 30 }) do opts[#opts + 1] = { id = n, label = trf("%s min", n) } end
      ui.choose{ title = tr("Snooze"), options = opts, selected = e.snooze, on_choose = function(v) e.snooze = v; ui.redraw_all("full") end }
      return
    end
    if hit(self.r_light, x, y) then e.light = not e.light; self:redraw("fast") return end
    if hit(self.del, x, y) then
      ui.confirm{ title = tr("Delete this alarm?"), ok = tr("Delete"), on_ok = function()
        gx.alarm.cancel(a.id); close() end }
      return
    end
  end
  scr:add(ed)
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- Timer tab

local PRESETS = { 60, 180, 300, 600, 900, 1200, 1800, 2700, 3600, 5400 }

local function timer_left()
  local t = st.timer
  if t.paused then return t.paused end
  if t.ends then return math.max(0, t.ends - now()) end
  return nil
end

local function timer_start(secs)
  local t = st.timer
  t.duration = secs
  t.ends = now() + secs
  t.paused = nil
  if t.alarm then gx.alarm.cancel(t.alarm) end
  t.alarm = gx.alarm.set{ time = t.ends, title = tr("Timer"), body = trf("%s is done", (t.label and t.label ~= "" and t.label or (trf("%s timer", dur(secs))))),
                          snooze = 1, light = true, action = "app:org.glyphex.clock timer" }
  save()
end

local function timer_stop()
  local t = st.timer
  if t.alarm then gx.alarm.cancel(t.alarm) end
  t.alarm, t.ends, t.paused = nil, nil, nil
  save()
end

local TimerView = ui.class(ui.View)

function TimerView:draw_digits(kind)
  local left = timer_left()
  local t = st.timer
  local y = self.y + 60
  S.fill(0, y, W, 300, ui.WHITE)
  local f = big(200, true)
  local s = dur(left or t.set)
  S.text((W - f:width(s)) // 2, y + 20, s, f, (t.paused and ui.DARK) or ui.BLACK)
  -- progress bar
  if left and t.duration and t.duration > 0 then
    local frac = 1 - left / t.duration
    S.rrect_outline(M, y + 260, W - 2 * M, 26, 13, 3, ui.BLACK)
    S.rrect(M + 4, y + 264, math.max(18, math.floor((W - 2 * M - 8) * frac)), 18, 9, ui.BLACK)
  end
  if kind then ui.request_refresh(kind) end
end

function TimerView:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local t = st.timer
  local left = timer_left()
  self:draw_digits()
  local y = self.y + 380
  self.btn = {}
  if left then
    local at = gx.time.localtime(t.ends or (now() + left))
    local s, ap = hm(at.hour, at.min)
    center(t.paused and tr("Paused") or (trf("Rings at %s · even if you close the app or the reader sleeps", s .. (ap and (" " .. ap) or ""))),
           y, ui.font(24), ui.DARK, M, W - 2 * M)
    y = y + 80
    local bw = (W - 2 * M - 2 * 24) // 3
    self.btn.pause = pill(M, y, bw, 110, t.paused and tr("Resume") or tr("Pause"), true, ui.font(32, true))
    self.btn.plus = pill(M + bw + 24, y, bw, 110, tr("+1 min"), false, ui.font(32, true))
    self.btn.cancel = pill(M + 2 * (bw + 24), y, bw, 110, tr("Cancel"), false, ui.font(32, true))
    return
  end
  -- setting the time
  local bw = (W - 2 * M - 3 * 16) // 4
  local adj = { { tr("−1 min"), -60 }, { "−10 s", -10 }, { "+10 s", 10 }, { tr("+1 min"), 60 } }
  self.btn.adj = {}
  for i, a in ipairs(adj) do
    self.btn.adj[i] = pill(M + (i - 1) * (bw + 16), y, bw, 80, a[1], false, ui.font(26, true))
    self.btn.adj[i].d = a[2]
  end
  y = y + 120
  S.text(M, y, tr("QUICK"), ui.font(24, true), ui.DARK)
  y = y + 44
  local cols = 5
  local cw = (W - 2 * M - (cols - 1) * 16) // cols
  self.btn.presets = {}
  for i, p in ipairs(PRESETS) do
    local r, c = (i - 1) // cols, (i - 1) % cols
    local label = p < 3600 and (trf("%s min", p // 60)) or (p % 3600 == 0 and (p // 3600 .. " h") or string.format("%d:%02d h", p // 3600, p % 3600 // 60))
    self.btn.presets[i] = pill(M + c * (cw + 16), y + r * 96, cw, 80, label, st.timer.set == p, ui.font(26, true))
    self.btn.presets[i].secs = p
  end
  y = y + 2 * 96 + 20
  self.btn.label = pill(M, y, W - 2 * M, 80, trf("Name: %s", ((t.label and t.label ~= "") and t.label or tr("none (tap to name it)"))), false, ui.font(26))
  y = y + 110
  self.btn.start = pill(M, y, W - 2 * M, 120, tr("Start"), true, ui.font(40, true), t.set <= 0)
end

function TimerView:on_tap(x, y)
  local b, t = self.btn or {}, st.timer
  if hit(b.pause, x, y) then
    if t.paused then timer_start(t.paused); t.duration = t.duration_total or t.duration
    else
      local left = timer_left()
      if t.alarm then gx.alarm.cancel(t.alarm) end
      t.duration_total = t.duration
      t.alarm, t.ends, t.paused = nil, nil, left
      save()
    end
    self:redraw("text")
    return
  end
  if hit(b.plus, x, y) then
    local left = timer_left() or 0
    local total = (t.duration or 0) + 60
    if t.paused then t.paused = left + 60; t.duration = total; save()
    else timer_start(left + 60); t.duration = total; save() end
    self:redraw("text")
    return
  end
  if hit(b.cancel, x, y) then timer_stop(); self:redraw("text") return end
  for _, r in ipairs(b.adj or {}) do
    if hit(r, x, y) then t.set = math.max(0, math.min(99 * 3600, t.set + r.d)); save(); self:draw_digits("fast"); self:redraw("fast") return end
  end
  for _, r in ipairs(b.presets or {}) do
    if hit(r, x, y) then t.set = r.secs; save(); self:redraw("text") return end
  end
  if hit(b.label, x, y) then
    ui.edit_text{ title = tr("Name this timer"), text = t.label or "", placeholder = tr("Tea, laundry, nap…"), max_len = 40,
      done_label = tr("Done"), allow_empty = true, on_done = function(s) t.label = s; save(); ui.redraw_all("full") end }
    return
  end
  if hit(b.start, x, y) and t.set > 0 then timer_start(t.set); self:redraw("text") return end
end

function TimerView:tick()
  local left = timer_left()
  if not left then return end
  if left <= 0 and not st.timer.paused then
    st.timer.ends, st.timer.alarm = nil, nil       -- the system rings it
    save()
    self:redraw("text")
    return
  end
  if not st.timer.paused then self:draw_digits("fast") end
end

-- ---------------------------------------------------------------- Stopwatch tab

local function sw_elapsed()
  local s = st.sw
  if not s.running then return s.base or 0 end
  local up = gx.uptime() - (s.start_up or 0)
  local wall = (now() - (s.start_wall or now())) * 1000
  -- the uptime clock stops while the reader sleeps and starts again after a restart
  local e = (up >= 0 and wall <= up + 2000) and up or wall
  return (s.base or 0) + math.max(0, e)
end

local function ms_text(ms, tenths)
  local s = ms // 1000
  local h, m, sec = s // 3600, s // 60 % 60, s % 60
  local t = h > 0 and string.format("%d:%02d:%02d", h, m, sec) or string.format("%02d:%02d", m, sec)
  if tenths then t = t .. "." .. (ms // 100 % 10) end
  return t
end

local SwView = ui.class(ui.View)

function SwView:draw_digits(kind)
  local y = self.y + 60
  S.fill(0, y, W, 260, ui.WHITE)
  local f = big(190, true)
  local s = ms_text(sw_elapsed(), not st.sw.running)
  S.text((W - f:width(s)) // 2, y + 20, s, f)
  if st.sw.running and #st.sw.laps > 0 then
    local lap = sw_elapsed() - st.sw.laps[#st.sw.laps]
    center(trf("Lap %s  %s", (#st.sw.laps + 1), ms_text(lap)), y + 220, ui.font(28), ui.DARK)
  end
  if kind then ui.request_refresh(kind) end
end

function SwView:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  self:draw_digits()
  local s = st.sw
  local y = self.y + 360
  local bw = (W - 2 * M - 24) // 2
  self.b1 = pill(M, y, bw, 120, s.running and tr("Stop") or ((s.base or 0) > 0 and tr("Continue") or tr("Start")), true, ui.font(36, true))
  self.b2 = pill(M + bw + 24, y, bw, 120, s.running and tr("Lap") or tr("Reset"), false, ui.font(36, true), not s.running and (s.base or 0) == 0)
  y = y + 160
  -- laps, newest first
  local laps = s.laps
  if #laps == 0 then
    S.text_wrap(M, y + 10, tr("Laps appear here. The stopwatch keeps running when you close the app or the reader sleeps."),
                ui.font(26), W - 2 * M, 3, 4, ui.DARK)
    return
  end
  local times = {}
  for i = 1, #laps do times[i] = laps[i] - (laps[i - 1] or 0) end
  local best, worst = 1, 1
  for i = 1, #times do
    if times[i] < times[best] then best = i end
    if times[i] > times[worst] then worst = i end
  end
  S.text(M, y, tr("LAP"), ui.font(24, true), ui.DARK)
  S.text(W // 2 - 60, y, tr("LAP TIME"), ui.font(24, true), ui.DARK)
  S.text(W - M - ui.font(24, true):width("TOTAL"), y, tr("TOTAL"), ui.font(24, true), ui.DARK)
  S.fill(M, y + 40, W - 2 * M, 3, ui.BLACK)
  y = y + 50
  local rows = math.max(1, (self.y + self.h - y - 20) // 64)
  for k = 0, rows - 1 do
    local i = #laps - k
    if i < 1 then break end
    local ry = y + k * 64
    local mark = (#laps > 1 and i == best) and tr(" fastest") or ((#laps > 1 and i == worst) and tr(" slowest") or "")
    local f = ui.font(30, mark ~= "")
    S.text(M, ry + 12, trf("Lap %s", i), f)
    S.text(W // 2 - 60, ry + 12, ms_text(times[i], true), f)
    if mark ~= "" then S.text(W // 2 + 140, ry + 16, mark, ui.font(22), ui.DARK) end
    local tt = ms_text(laps[i], true)
    S.text(W - M - ui.font(30):width(tt), ry + 12, tt, ui.font(30), ui.DARK)
    S.fill(M, ry + 63, W - 2 * M, 1, ui.LIGHT)
  end
end

function SwView:on_tap(x, y)
  local s = st.sw
  if hit(self.b1, x, y) then
    if s.running then s.base, s.running = sw_elapsed(), false
    else s.running, s.start_up, s.start_wall = true, gx.uptime(), now() end
    save()
    self:redraw("text")
    show_tab(st.tab)               -- the ticker follows the state
    return
  end
  if hit(self.b2, x, y) then
    if s.running then s.laps[#s.laps + 1] = sw_elapsed()
    elseif (s.base or 0) > 0 then s.base, s.laps = 0, {} end
    save()
    self:redraw("text")
  end
end

function SwView:tick() if st.sw.running then self:draw_digits("fast") end end

-- ---------------------------------------------------------------- Reading tab (Lectern's timer)

local function lectern_setting(k)
  local v = gx.settings.get("pkg." .. LECTERN .. "." .. k)
  return v
end
local function set_lectern(k, v)
  local ok = gx.settings.set("pkg." .. LECTERN .. "." .. k, v)
  if not ok then ui.toast(tr("Lectern did not accept this setting"), 2500) end
  return ok
end

local function history()
  local out = {}
  for line in (gx.fs.read(HISTORY) or ""):gmatch("[^\n]+") do
    local f = {}
    for x in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = x end
    if #f >= 6 then
      out[#out + 1] = { start = tonumber(f[1]) or 0, finish = tonumber(f[2]) or 0, planned = tonumber(f[3]) or 0,
                        secs = tonumber(f[4]) or 0, outcome = f[5], pages = tonumber(f[6]) or 0, title = f[7] or "",
                        path = f[8] or "" }
    end
  end
  table.sort(out, function(a, b) return a.start > b.start end)
  return out
end

local OUTCOME = { done = tr("time was up"), stopped = "stopped", sleep = tr("the reader slept"), closed = tr("book closed") }
local STYLES = { { "cat", tr("Sleepy cat") }, { "moon", tr("Moon and stars") }, { "tea", tr("Cup of tea") }, { "worm", tr("Bookworm") },
                 { "sun", tr("Sunny day") }, { "plain", tr("Plain clock") } }

local ReadView = ui.class(ui.View)
function ReadView:init() ui.View.init(self); self.page = 1 end

function ReadView:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local h = history()
  self.hist = h
  local y = self.y + 24
  S.text(M, y, tr("Lectern's reading timer"), ui.font(34, true))
  y = y + 60
  -- the last 7 days in four tiles
  local week = now() - 7 * 86400
  local n, secs, done, pages = 0, 0, 0, 0
  for _, e in ipairs(h) do
    if e.start >= week then
      n = n + 1; secs = secs + e.secs; pages = pages + e.pages
      if e.outcome == "done" then done = done + 1 end
    end
  end
  local tiles = {
    { tostring(n), n == 1 and tr("timer this week") or tr("timers this week") },
    { secs >= 3600 and string.format("%d h %02d", secs // 3600, secs % 3600 // 60) or (trf("%s min", (secs // 60))), tr("read with a timer") },
    { n > 0 and (trf("%s min", (secs // n // 60))) or "–", tr("average sitting") },
    { n > 0 and (math.floor(done / n * 100 + 0.5) .. " %") or "–", tr("read until the end") },
  }
  local tw, th = (W - 2 * M - 24) // 2, 130
  for i, t in ipairs(tiles) do
    local r, c = (i - 1) // 2, (i - 1) % 2
    local tx, ty = M + c * (tw + 24), y + r * (th + 20)
    S.rrect_outline(tx, ty, tw, th, 20, 3, ui.BLACK)
    S.text(tx + 26, ty + 16, t[1], big(56, true))
    S.text(tx + 26, ty + 16 + big(56, true):height() + 2, t[2], ui.font(24), ui.DARK)
  end
  y = y + 2 * (th + 20) + 10
  -- settings (Lectern's own)
  S.text(M, y, tr("TIMER SETTINGS"), ui.font(24, true), ui.DARK)
  S.fill(M, y + 40, W - 2 * M, 3, ui.BLACK)
  y = y + 44
  self.set_rows = {}
  local minutes = lectern_setting("timer_minutes")
  if minutes == nil then
    S.text_wrap(M, y + 20, tr("Lectern's timer settings appear here once Lectern (GlyphexOS 0.9 or newer) is installed."),
                ui.font(26), W - 2 * M, 3, 4, ui.DARK)
    y = y + 120
  else
    local style = lectern_setting("timer_style") or "cat"
    local sname = style
    for _, s in ipairs(STYLES) do if s[1] == style then sname = s[2] end end
    local rows = {
      { tr("Usual length"), trf("%s min", tostring(minutes)), "minutes" },
      { tr("Picture when the time is up"), sname, "style" },
      { tr("Message"), (lectern_setting("timer_message") or "") ~= "" and lectern_setting("timer_message") or tr("Time for a break!"), "message" },
      { tr("Finish the page first"), lectern_setting("timer_finish_page") and tr("On") or tr("Off"), "finish" },
    }
    for i, r in ipairs(rows) do
      local ry = y + (i - 1) * 84
      S.text(M, ry + 24, r[1], ui.font(28, true))
      local vf = ui.font(26)
      S.text_ellipsis(W - M - 40 - math.min(vf:width(r[2]), 380), ry + 26, r[2], vf, 380, ui.DARK)
      S.text(W - M - ui.font(40, true):width("›"), ry + 18, "›", ui.font(40, true), ui.DARK)
      S.fill(M, ry + 83, W - 2 * M, 1, ui.LIGHT)
      self.set_rows[#self.set_rows + 1] = { x = 0, y = ry, w = W, h = 84, id = r[3] }
    end
    y = y + #rows * 84 + 16
  end
  -- history
  S.text(M, y, tr("HISTORY"), ui.font(24, true), ui.DARK)
  self.clear = #h > 0 and pill(W - M - 180, y - 8, 180, 56, tr("Clear"), false, ui.font(24, true)) or nil
  S.fill(M, y + 52, W - 2 * M, 3, ui.BLACK)
  y = y + 58
  local RH = 96
  local per = math.max(1, (self.y + self.h - y - 70) // RH)
  local pages = math.max(1, (#h + per - 1) // per)
  self.page = math.min(self.page, pages)
  self.pages = pages
  if #h == 0 then
    S.text_wrap(M, y + 20, tr("When you use the timer in Lectern (Timer at the bottom of the reading menu), every sitting is listed here."),
                ui.font(26), W - 2 * M, 3, 4, ui.DARK)
    return
  end
  for i = 1, per do
    local e = h[(self.page - 1) * per + i]
    if not e then break end
    local ry = y + (i - 1) * RH
    local lt = gx.time.localtime(e.start)
    local s, ap = hm(lt.hour, lt.min)
    local when = string.format("%s %d %s, %s%s", DAY_SHORT[lt.wday], lt.day, MONTH[lt.month]:sub(1, 3), s, ap and (" " .. ap) or "")
    S.text_ellipsis(M, ry + 10, e.title ~= "" and e.title or tr("A book"), ui.font(28, true), W - 2 * M - 260)
    local rt = when
    S.text(W - M - ui.font(22):width(rt), ry + 14, rt, ui.font(22), ui.DARK)
    local sub = trf("%d min planned · read %d min%s · %s", e.planned, (e.secs + 30) // 60,
                              e.pages > 0 and (" · " .. trn("%s page", "%s pages", e.pages)) or "",
                              OUTCOME[e.outcome] or e.outcome)
    S.text_ellipsis(M, ry + 52, sub, ui.font(22), W - 2 * M, ui.DARK)
    S.fill(M, ry + RH - 1, W - 2 * M, 1, ui.LIGHT)
  end
  if pages > 1 then center(trf("‹  %d / %d  ›   (swipe)", self.page, pages), self.y + self.h - 56, ui.font(24), ui.DARK) end
end

function ReadView:on_swipe(d)
  if d == "left" or d == "up" then if self.page < (self.pages or 1) then self.page = self.page + 1 else return end
  elseif self.page > 1 then self.page = self.page - 1 else return end
  self:redraw("text")
end

function ReadView:on_tap(x, y)
  if hit(self.clear, x, y) then
    ui.confirm{ title = tr("Clear the timer history?"), text = tr("Your reading statistics in the home screen are not touched."),
      ok = tr("Clear"), on_ok = function() gx.fs.remove(HISTORY); self.page = 1; self:redraw("text") end }
    return
  end
  for _, r in ipairs(self.set_rows or {}) do
    if hit(r, x, y) then
      if r.id == "minutes" then
        local opts = {}
        for _, m in ipairs({ 5, 10, 15, 20, 25, 30, 40, 45, 60, 75, 90, 120 }) do opts[#opts + 1] = { id = m, label = trf("%s minutes", m) } end
        ui.choose{ title = tr("Usual length"), options = opts, selected = lectern_setting("timer_minutes"),
                   on_choose = function(v) set_lectern("timer_minutes", v); ui.redraw_all("full") end }
      elseif r.id == "style" then
        local opts = {}
        for _, s in ipairs(STYLES) do opts[#opts + 1] = { id = s[1], label = s[2] } end
        ui.choose{ title = tr("Picture"), options = opts, selected = lectern_setting("timer_style"),
                   on_choose = function(v) set_lectern("timer_style", v); ui.redraw_all("full") end }
      elseif r.id == "message" then
        ui.edit_text{ title = tr("Message when the time is up"), text = lectern_setting("timer_message") or "", max_len = 80,
          placeholder = tr("Time for a break!"), allow_empty = true, done_label = tr("Save"),
          on_done = function(t) set_lectern("timer_message", t); ui.redraw_all("full") end }
      elseif r.id == "finish" then
        set_lectern("timer_finish_page", not lectern_setting("timer_finish_page"))
        self:redraw("text")
      end
      return
    end
  end
end

-- ---------------------------------------------------------------- tabs

local VIEWS = { clock = ClockView, alarms = AlarmsView, timer = TimerView, stopwatch = SwView, reading = ReadView }
local minute_armed = false

show_tab = function(id)
  st.tab = id
  save()
  root:clear_children()
  content = VIEWS[id]{ x = 0, y = 0, w = W, h = H - TAB_H }
  root:add(content)
  root:add(tabbar)
  every(nil)
  if id == "timer" and timer_left() then every(1000, function() if content.tick then content:tick() end end)
  elseif id == "stopwatch" and st.sw.running then every(1000, function() content:tick() end) end
  ui.set_root(root)
  ui.redraw_all("full")
end

if not minute_armed then
  minute_armed = true
  ui.every_minute(function()
    if st.tab == "clock" or st.tab == "alarms" then content:redraw("text") end
  end)
end

-- opened from an alarm or timer notification: "alarms" / "timer"
local arg = gx.package.arg or ""
if arg == "alarms" or arg == "timer" or arg == "stopwatch" or arg == "reading" then st.tab = arg end
if st.tab == "timer" and st.timer.ends and timer_left() == 0 then st.timer.ends, st.timer.alarm = nil, nil end

show_tab(st.tab)
ui.run{
  on_resume = function(ev)
    if ev and ev.key and ev.key:match("^launch:") then
      local a = ev.key:sub(8)
      if VIEWS[a] then show_tab(a) return end
    end
    show_tab(st.tab)
  end,
  on_wake = function() show_tab(st.tab) end,
  on_setting = function(ev) if ev.key == "time.24h" or ev.key == "time.zone" then ui.redraw_all("full") end end,
  on_quit = function() save() end,
}

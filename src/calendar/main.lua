--[[
Calendar - your days on GlyphexOS.

  Month, week and a list of what comes; events with a time or all day, over
  several days, repeating, with a reminder that rings even while the reader
  sleeps. Calendars from elsewhere by their address (Google's "secret iCal
  address", Nextcloud, iCloud's public calendars, holidays) are shown next to
  yours; .ics files can be imported and exported. What is planned also shows
  in the calendar behind the clock of the top bar.
]]

local ui = require("ui")
local dates = require("dates")
local C = require("cal")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 30

local view = C.state.view or "month"
local sel = dates.today()
local year, month = dates.civil(sel)
local root, header, body

local function refresh_view(kind) body:redraw(kind or "text") end
local function show(day) sel = day; year, month = dates.civil(day) end

-- ---------------------------------------------------------------- an event

local REPEATS = { { id = "", label = tr("Does not repeat") }, { id = "DAILY", label = tr("Every day") }, { id = "WEEKDAYS", label = tr("Every weekday (Monday to Friday)") }, { id = "WEEKLY", label = tr("Every week") },
  { id = "BIWEEKLY", label = tr("Every two weeks") }, { id = "MONTHLY", label = tr("Every month, on this date") }, { id = "MONTHLYWD", label = tr("Every month, on this weekday") }, { id = "YEARLY", label = tr("Every year") } }
local function repeat_id(r)
  if not r then return "" end
  if r.freq == "WEEKLY" and r.byday and #r.byday == 5 then return "WEEKDAYS" end
  if r.freq == "WEEKLY" and r.interval == 2 then return "BIWEEKLY" end
  if r.freq == "MONTHLY" and r.byday then return "MONTHLYWD" end
  return r.freq
end
local function make_rule(id, day, till)
  if id == "" then return nil end
  local r = { freq = id, interval = 1, till = till }
  if id == "WEEKDAYS" then r.freq = "WEEKLY"; r.byday = { { 0, 1 }, { 0, 2 }, { 0, 3 }, { 0, 4 }, { 0, 5 } }
  elseif id == "BIWEEKLY" then r.freq = "WEEKLY"; r.interval = 2
  elseif id == "MONTHLYWD" then
    local _, _, d = dates.civil(day)
    r.freq = "MONTHLY"; r.byday = { { (d - 1) // 7 + 1, dates.weekday(day) } }
  end
  return r
end
local function repeat_text(r)
  local id = repeat_id(r)
  for _, x in ipairs(REPEATS) do if x.id == id then return x.label .. (r and r.till and ("  ·  " .. trf("until %s", dates.text(r.till, "medium"))) or "") end end
  return tr("Repeats")
end
local REMIND = { { id = -1, label = tr("None") }, { id = 0, label = tr("When it starts") }, { id = 5, label = tr("5 minutes before") }, { id = 10, label = tr("10 minutes before") }, { id = 30, label = tr("30 minutes before") },
  { id = 60, label = tr("1 hour before") }, { id = 120, label = tr("2 hours before") }, { id = 1440, label = tr("1 day before") }, { id = 2880, label = tr("2 days before") } }
local function remind_text(m)
  for _, x in ipairs(REMIND) do if x.id == (m or -1) then return x.label end end
  return trf("%d minutes before", m)
end

local function pick_day(day, title, cb)
  local y, m = dates.civil(day)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = title })
  local V = ui.class(ui.View)
  local hit
  local function turn(d) m = m + d; if m < 1 then m, y = 12, y - 1 elseif m > 12 then m, y = 1, y + 1 end end
  function V:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local f, fa = ui.font(36, true), ui.font(60, true)
    local t = dates.text({ year = y, month = m, day = 1 }, "month")
    S.text((W - f:width(t)) // 2, self.y + 40, t, f)
    S.text(80, self.y + 22, "‹", fa); S.text(W - 80 - fa:width("›"), self.y + 22, "›", fa)
    hit = ui.draw_month{ x = M, y = self.y + 130, w = W - 2 * M, year = y, month = m, selected = day, cell_h = 130 }
  end
  function V:on_tap(x, yy)
    if yy < self.y + 120 then turn(x < W // 2 and -1 or 1); self:redraw("text") return end
    local d = hit and hit(x, yy)
    if d then ui.pop_screen(); cb(d) end
  end
  function V:on_swipe(d) turn(d == "left" and 1 or d == "right" and -1 or 0); self:redraw("text") end
  scr:add(V{ x = 0, y = 112, w = W, h = H - 112 })
  ui.push_screen(scr)
end

local function pick_time(min, title, cb)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = title, actions = { { label = tr("OK"), filled = true, fn = function() ui.pop_screen(); cb(min) end } } })
  local V = ui.class(ui.View)
  V.no_mirror = true
  function V:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local fb = gx.font.get(110, true, "Noto Sans")
    local t = ui.clock_text(min)
    S.text((W - fb:width(t)) // 2, self.y + 30, t, fb)
    local f, fl = ui.font(32, true), ui.font(24)
    S.text(M, self.y + 210, tr("Hour"), fl, ui.DARK)
    for h = 0, 23 do
      local x, y = M + (h % 6) * 169, self.y + 250 + (h // 6) * 110
      local on = min // 60 == h
      if on then S.rrect(x, y, 155, 96, 20, ui.BLACK) else S.rrect_outline(x, y, 155, 96, 20, 2, ui.BLACK) end
      local s = gx.settings.get("time.24h") ~= false and ("%02d"):format(h) or (ui.clock_text(h * 60):gsub(":00", ""))
      S.text(x + (155 - f:width(s)) // 2, y + 28, s, f, on and ui.WHITE or ui.BLACK)
    end
    S.text(M, self.y + 710, tr("Minutes"), fl, ui.DARK)
    for i = 0, 11 do
      local x, y = M + (i % 6) * 169, self.y + 750 + (i // 6) * 110
      local on = min % 60 // 5 == i
      if on then S.rrect(x, y, 155, 96, 20, ui.BLACK) else S.rrect_outline(x, y, 155, 96, 20, 2, ui.BLACK) end
      local s = (":%02d"):format(i * 5)
      S.text(x + (155 - f:width(s)) // 2, y + 28, s, f, on and ui.WHITE or ui.BLACK)
    end
  end
  function V:on_tap(x, y)
    local c = (x - M) // 169
    if c < 0 or c > 5 then return end
    local r = (y - self.y - 250) // 110
    if r >= 0 and r < 4 then min = (r * 6 + c) * 60 + min % 60
    else
      r = (y - self.y - 750) // 110
      if r < 0 or r > 1 then return end
      min = min // 60 * 60 + (r * 6 + c) * 5
    end
    self:redraw("text")
  end
  scr:add(V{ x = 0, y = 112, w = W, h = H - 112 })
  ui.push_screen(scr)
end

--- e: an event to change, or nil for a new one on the day
local function edit(e, day, done)
  local new = e == nil
  local x = {}
  for k, v in pairs(e or {}) do x[k] = v end
  if new then
    local lt = gx.time.localtime()
    x.day, x.min, x.dur, x.title = day, math.min(23, (day == dates.today() and lt.hour + 1 or 9)) * 60, 60, ""
  end
  local scr
  local items
  local function upd() scr:set_items(items()); scr:redraw("text") end
  local function name(after)
    ui.ask_text{ title = tr("What is it?"), text = x.title, done_label = tr("OK"), allow_empty = false, on_done = function(t) x.title = t; upd(); if after then after() end end }
  end
  local function save()
    if x.title == "" then name(save) return end
    if e then
      for k in pairs(e) do e[k] = nil end
      for k, v in pairs(x) do e[k] = v end
      C.publish()
    else C.add(x) end
    ui.pop_screen()
    if done then done(x) end
  end
  items = function()
    local last = x.min and x.day + (x.min + (x.dur or 0)) // 1440 or x.day + (x.days or 1) - 1
    local out = {
      { title = x.title ~= "" and x.title or tr("Title"), gray = x.title == "" and ui.GRAY or nil, bold = true, size = 38, fn = function() name() end },
      { title = tr("All day"), check = x.min == nil, fn = function()
        if x.min then x.min, x.dur, x.days = nil, nil, 1 else x.min, x.dur, x.days = 540, 60, nil end
        upd() end },
      { title = tr("Starts"), right = dates.text(x.day, "day"), fn = function() pick_day(x.day, tr("Starts"), function(d) x.day = d; if x.rule and repeat_id(x.rule) == "MONTHLYWD" then x.rule = make_rule("MONTHLYWD", d, x.rule.till) end upd() end) end },
    }
    if x.min then
      out[#out + 1] = { title = tr("At"), right = ui.clock_text(x.min), fn = function() pick_time(x.min, tr("Starts"), function(m) x.min = m; upd() end) end }
      out[#out + 1] = { title = tr("Ends"), right = ui.clock_text((x.min + (x.dur or 0)) % 1440) .. (last ~= x.day and ("  ·  " .. dates.text(last, "short")) or ""), fn = function()
        pick_time((x.min + (x.dur or 0)) % 1440, tr("Ends"), function(m) x.dur = (m - x.min) % 1440; upd() end) end }
    else
      out[#out + 1] = { title = tr("Until and including"), right = dates.text(last, "day"), fn = function() pick_day(last, tr("Until and including"), function(d) x.days = math.max(1, d - x.day + 1); upd() end) end }
    end
    out[#out + 1] = { title = tr("Repeat"), right = repeat_text(x.rule), fn = function()
      ui.choose{ title = tr("Repeat"), options = REPEATS, selected = repeat_id(x.rule), on_choose = function(id) x.rule = make_rule(id, x.day, x.rule and x.rule.till); if id == "" then x.ex = nil end upd() end } end }
    if x.rule then out[#out + 1] = { title = tr("Repeat until"), right = x.rule.till and dates.text(x.rule.till, "medium") or tr("for ever"), fn = function()
      ui.menu{ title = tr("Repeat until"), items = { { label = tr("For ever"), fn = function() x.rule.till = nil; x.rule.count = nil; upd() end }, { label = tr("Choose a day…"), fn = function() pick_day(x.rule.till or x.day + 30, tr("Repeat until"), function(d) x.rule.till = d; x.rule.count = nil; upd() end) end } } } end } end
    out[#out + 1] = { title = tr("Reminder"), right = remind_text(x.remind), fn = function()
      ui.choose{ title = tr("Reminder"), options = REMIND, selected = x.remind or -1, on_choose = function(id) x.remind = id >= 0 and id or nil; upd() end } end }
    out[#out + 1] = { title = tr("Place"), right = x.place ~= "" and x.place or nil, fn = function() ui.ask_text{ title = tr("Place"), text = x.place or "", done_label = tr("OK"), allow_empty = true, on_done = function(t) x.place = t ~= "" and t or nil; upd() end } end }
    out[#out + 1] = { title = tr("Note"), sub = x.note and x.note:gsub("\n", " ") or nil, fn = function() ui.edit_text{ title = tr("Note"), text = x.note or "", done_label = tr("OK"), allow_empty = true, on_done = function(t) x.note = t ~= "" and t or nil; upd() end } end }
    return out
  end
  scr = ui.list_screen{ title = new and tr("New event") or tr("Change the event"), items = items(), item_h = 106, actions = { { label = tr("Save"), filled = true, fn = save } } }
  if new then name() end
end

local function sub_name(id) for _, s in ipairs(C.state.subs) do if s.id == id then return s.name end end end

local function details(o)
  local e = o.e
  local flow = require("flow")
  local f, fb = ui.font(30), ui.font(30, true)
  local when
  if e.min then
    when = dates.text(o.day, "long") .. "\n" .. ui.clock_text(e.min) .. (e.dur and e.dur > 0 and ("–" .. ui.clock_text((e.min + e.dur) % 1440) .. "  ·  " .. ui.duration_text(e.dur * 60)) or "")
  else when = dates.text(o.day, "long") .. ((e.days or 1) > 1 and (" – " .. dates.text(o.day + e.days - 1, "day")) or "") .. "\n" .. tr("All day") end
  local blocks = { { text = e.title, font = ui.font(46, true), after = 20 }, { text = when, font = fb, after = 16 } }
  if e.rule then blocks[#blocks + 1] = { text = repeat_text(e.rule), font = f, gray = ui.DARK, after = 12 } end
  if e.place then blocks[#blocks + 1] = { text = e.place, font = f, after = 12 } end
  if e.remind then blocks[#blocks + 1] = { text = trf("Reminder: %s", remind_text(e.remind)), font = f, gray = ui.DARK, after = 12 } end
  if e.cal then blocks[#blocks + 1] = { text = trf("From the calendar “%s”", sub_name(e.cal) or "?"), font = ui.font(24), gray = ui.DARK, after = 12 } end
  if e.note then
    blocks[#blocks + 1] = { rule = true, before = 8, after = 16 }
    if e.note:find("<%a") then for _, b in ipairs(flow.html(e.note, { size = 28 })) do blocks[#blocks + 1] = b end
    else for l in (e.note .. "\n"):gmatch("([^\n]*)\n") do blocks[#blocks + 1] = { text = l, font = gx.font.get(28, false, "Noto Serif"), after = 8 } end end
  end
  local actions = {}
  if not e.cal then
    local function gone() ui.pop_screen(); refresh_view() end
    actions = { { icon = "trash", fn = function()
      if e.rule then
        ui.menu{ title = tr("Delete"), items = { { label = tr("Only this day"), fn = function() e.ex = e.ex or {}; e.ex[o.day] = true; C.publish(); gone() end },
          { label = tr("This and all later ones"), fn = function() if o.day <= e.day then C.remove(e) else e.rule.till = o.day - 1; e.rule.count = nil; C.publish() end gone() end }, { label = tr("The whole series"), danger = true, fn = function() C.remove(e); gone() end } } }
      else ui.confirm{ title = trf("Delete “%s”?", e.title), ok = tr("Delete"), on_ok = function() C.remove(e); gone() end } end end },
      { label = tr("Change"), fn = function() ui.pop_screen(); edit(e, o.day, function() refresh_view() end) end } }
  else
    actions = { { label = tr("Copy to mine"), fn = function()
      local x = {}
      for k, v in pairs(e) do x[k] = v end
      x.cal, x.uid, x.recur = nil, nil, nil
      C.add(x); ui.pop_screen(); refresh_view(); ui.toast(tr("Copied to your own events")) end } }
  end
  flow.screen{ title = tr("Event"), blocks = blocks, actions = actions }
end

-- ---------------------------------------------------------------- reading, as a quiet line of the day

local reading
local function reading_of(day)
  if not C.state.reading then return nil end
  if not reading then
    reading = {}
    local ok, j = pcall(gx.books.journal, (dates.today() - 400) * 86400)
    for _, s in ipairs(ok and j or {}) do
      local lt = gx.time.localtime(s.start)
      if lt then
        local d = dates.days(lt.year, lt.month, lt.day)
        local r = reading[d] or { seconds = 0, done = {} }
        reading[d] = r
        if s.kind == "finished" then local b = gx.books.get(s.path); r.done[#r.done + 1] = b and b.title or s.path:match("([^/]+)$") else r.seconds = r.seconds + (s.seconds or 0) end
      end
    end
  end
  return reading[day]
end

-- ---------------------------------------------------------------- the views

local hits = {}
local function event_row(o, x, y, w, h)
  local f, fb = ui.font(28), ui.font(24, true)
  local t = o.min and ui.clock_text(o.min) or o.cont and "…" or tr("All day")
  if o.e.cal then S.rect(x + 4, y + 14, 8, h - 28, 2, ui.BLACK) else S.fill(x + 4, y + 14, 8, h - 28, ui.BLACK) end
  S.text(x + 28, y + (h - fb:height()) // 2, t, fb, ui.DARK)
  local tw = 168
  S.text_ellipsis(x + 28 + tw, y + (h - f:height()) // 2, o.e.title .. (o.e.place and ("  ·  " .. o.e.place) or ""), f, w - tw - 60)
  S.fill(x, y + h - 1, w, 1, ui.LIGHT)
  hits[#hits + 1] = { x = x, y = y, w = w, h = h, fn = function() details(o) end }
end

local function draw_day_list(day, x, y, w, bottom)
  local by = C.range(day, day)
  local list = by[day] or {}
  local f = ui.font(30, true)
  S.text(x, y, dates.text(day, "day"), f)
  local r = reading_of(day)
  if r and (r.seconds >= 60 or #r.done > 0) then
    local t = trf("read %s", ui.duration_text(r.seconds // 60 * 60)) .. (#r.done > 0 and ("  ·  " .. trf("finished %s", table.concat(r.done, ", "))) or "")
    local fs = ui.font(22)
    local tx = x + f:width(dates.text(day, "day")) + 24
    S.text_ellipsis(tx, y + 8, t, fs, w - (tx - x), ui.DARK)
  end
  y = y + 54
  if #list == 0 then S.text(x, y + 14, tr("Nothing planned"), ui.font(26), ui.DARK) return end
  local rows = (bottom - y) // 74
  for i = 1, math.min(#list, rows) do
    if i == rows and #list > rows then
      S.text(x + 28, y + 20, trf("and %d more", #list - rows + 1), ui.font(26, true), ui.DARK)
      hits[#hits + 1] = { x = x, y = y, w = w, h = 74, fn = function()
        local items = {}
        for _, o in ipairs(list) do items[#items + 1] = { title = o.e.title, sub = o.min and ui.clock_text(o.min) or tr("All day"), fn = function() ui.pop_screen(); details(o) end } end
        ui.list_screen{ title = dates.text(day, "day"), items = items, item_h = 100 } end }
      break
    end
    event_row(list[i], x, y, w, 74)
    y = y + 74
  end
end

local Body = ui.class(ui.View)
function Body:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  hits = {}
  local y0 = self.y
  -- month name, arrows
  local ft, fa = ui.font(40, true), ui.font(60, true)
  local title = view == "agenda" and tr("What comes next") or view == "week" and (dates.text(sel - (dates.weekday(sel) - dates.first_day()) % 7, "short") .. " – " .. dates.text(sel - (dates.weekday(sel) - dates.first_day()) % 7 + 6, "medium")) or dates.text({ year = year, month = month, day = 1 }, "month")
  S.text((W - ft:width(title)) // 2, y0 + 22, title, ft)
  if view ~= "agenda" then
    S.text(M + 20, y0 + 4, "‹", fa); S.text(W - M - 20 - fa:width("›"), y0 + 4, "›", fa)
    hits[#hits + 1] = { x = 0, y = y0, w = 200, h = 96, fn = function() self:turn(-1) end }
    hits[#hits + 1] = { x = W - 200, y = y0, w = 200, h = 96, fn = function() self:turn(1) end }
  end
  local top = y0 + 100
  if view == "month" then
    local first = dates.first_day()
    local cw, d0 = (W - 2 * M) // 7, dates.days(year, month, 1)
    local lead, n = (dates.weekday(d0) - first) % 7, dates.month_days(year, month)
    local rows = (lead + n + 6) // 7
    local ch = 118
    local fd, f, fb, fs = ui.font(22, true), ui.font(28), ui.font(28, true), ui.font(18)
    local by = C.range(d0 - lead, d0 + rows * 7 - lead)
    for i = 0, 6 do local t = dates.DAYS_SHORT[(first + i) % 7 + 1]; S.text(M + i * cw + (cw - fd:width(t)) // 2, top, t, fd, ui.DARK) end
    top = top + 36
    for i = 0, rows * 7 - 1 do
      local d = d0 - lead + i
      local x, y = M + (i % 7) * cw, top + (i // 7) * ch
      local inside = i >= lead and i < lead + n
      local _, _, dom = dates.civil(d)
      S.fill(x, y, cw, 1, ui.LIGHT)
      if d == sel then S.rrect_outline(x + 2, y + 3, cw - 4, ch - 5, 12, 4, ui.BLACK) end
      local t = tostring(dom)
      local today = d == dates.today()
      if today then S.circle(x + 30, y + 28, 21, ui.BLACK) end
      S.text(x + 30 - (today and fb or f):width(t) // 2, y + 28 - f:height() // 2, t, today and fb or f, today and ui.WHITE or inside and ui.BLACK or ui.GRAY)
      local r = reading_of(d)
      if r and r.seconds >= 300 then S.fill(x + 8, y + ch - 12, math.min(cw - 16, 10 + r.seconds // 60), 5, ui.GRAY) end
      for k, o in ipairs(by[d] or {}) do
        if k > 2 then S.text(x + cw - 34, y + ch - 25, "+" .. (#by[d] - 2), fs, ui.DARK) break end
        local ey = y + 54 + (k - 1) * 22
        if not o.min then S.fill(x + 8, ey, cw - 16, 20, inside and ui.DARK or ui.GRAY); S.text_ellipsis(x + 12, ey - 1, o.e.title, fs, cw - 24, ui.WHITE)
        else S.text_ellipsis(x + 8, ey - 1, o.e.title, fs, cw - (k == 2 and #by[d] > 2 and 44 or 14), inside and ui.BLACK or ui.GRAY) end
      end
      hits[#hits + 1] = { x = x, y = y, w = cw, h = ch, fn = function()
        if d == sel then edit(nil, d, function(e) show(e.day); refresh_view() end) else show(d); refresh_view() end end }
    end
    draw_day_list(sel, M + 10, top + rows * ch + 18, W - 2 * M - 20, y0 + self.h)
  elseif view == "week" then
    local first = sel - (dates.weekday(sel) - dates.first_day()) % 7
    local by = C.range(first, first + 6)
    local rh = (self.h - 110) // 7
    local fb, fs, fn = ui.font(24, true), ui.font(20), ui.font(40, true)
    for i = 0, 6 do
      local d, y = first + i, top + i * rh
      local _, _, dom = dates.civil(d)
      S.fill(M, y, W - 2 * M, 2, ui.BLACK)
      S.text(M + 8, y + 14, dates.DAYS_SHORT[dates.weekday(d) + 1], fs, ui.DARK)
      if d == dates.today() then S.rrect(M + 2, y + 42, 84, 60, 16, ui.BLACK) end
      S.text(M + 10, y + 46, tostring(dom), fn, d == dates.today() and ui.WHITE or ui.BLACK)
      hits[#hits + 1] = { x = 0, y = y, w = M + 110, h = rh, fn = function() edit(nil, d, function() refresh_view() end) end }
      local n = (rh - 14) // 48
      for k, o in ipairs(by[d] or {}) do
        local ey = y + 10 + (k - 1) * 48
        if k == n and #by[d] > n then S.text(M + 130, ey + 8, trf("and %d more", #by[d] - n + 1), fs, ui.DARK) hits[#hits + 1] = { x = M + 110, y = ey, w = W, h = 48, fn = function() view = "month"; show(d); refresh_view("full") end } break end
        local t = o.min and ui.clock_text(o.min) or o.cont and "…" or tr("All day")
        S.text(M + 130, ey + 8, t, fb, ui.DARK)
        S.text_ellipsis(M + 280, ey + 4, o.e.title, ui.font(28), W - 2 * M - 290)
        hits[#hits + 1] = { x = M + 110, y = ey, w = W - M - 110, h = 48, fn = function() details(o) end }
      end
    end
  else
    local today = dates.today()
    local by = C.range(today, today + 365)
    local rows = {}
    for d = today, today + 365 do
      if by[d] then rows[#rows + 1] = { day = d }; for _, o in ipairs(by[d]) do if not o.cont or d == today then rows[#rows + 1] = { o = o } end end end
      if rows[#rows] and rows[#rows].day then rows[#rows] = nil end
    end
    self.rows = rows
    self.first = self.first or 1
    local y, i = top, self.first
    local bottom = y0 + self.h - 60
    if #rows == 0 then S.text(M + 10, y + 40, tr("Nothing planned in the next year. Tap + to add something."), ui.font(26), ui.DARK) end
    while rows[i] do
      local r = rows[i]
      local h = r.day and 66 or 74
      if y + h > bottom then break end
      if r.day then
        local n = r.day - today
        S.text(M + 10, y + 22, dates.text(r.day, "day") .. (n == 0 and ("  ·  " .. tr("today")) or n == 1 and ("  ·  " .. tr("tomorrow")) or n < 60 and ("  ·  " .. trn("in %s day", "in %s days", n)) or ""), ui.font(26, true))
      else event_row(r.o, M, y, W - 2 * M, h) end
      y = y + h
      i = i + 1
    end
    self.next_first = rows[i] and i or nil
  end
end
function Body:turn(d)
  if view == "week" then show(sel + 7 * d)
  elseif view == "month" then
    month = month + d
    if month < 1 then month, year = 12, year - 1 elseif month > 12 then month, year = 1, year + 1 end
    local ty, tm = dates.civil(dates.today())
    sel = (ty == year and tm == month) and dates.today() or dates.days(year, month, 1)
  else
    self.back = self.back or {}
    if d > 0 and self.next_first then self.back[#self.back + 1] = self.first; self.first = self.next_first
    elseif d < 0 and #self.back > 0 then self.first = table.remove(self.back) else return end
  end
  self:redraw("text")
end
function Body:on_swipe(dir) if dir == "left" then self:turn(1) elseif dir == "right" then self:turn(-1) end end
function Body:on_tap(x, y)
  for i = #hits, 1, -1 do local z = hits[i]; if x >= z.x and x < z.x + z.w and y >= z.y and y < z.y + z.h then z.fn() return end end
end

-- ---------------------------------------------------------------- calendars from elsewhere, settings

local function subscribe()
  ui.ask_text{ title = tr("Address of the calendar"), placeholder = "https://…/basic.ics", done_label = tr("Add"), allow_empty = false, on_done = function(u)
    u = u:gsub("%s", "")
    if not u:match("^%a+://") then u = "https://" .. u end
    ui.toast(tr("Loading the calendar…"), 3000)
    C.subscribe(u, function(s, err)
      if not s then ui.dialog{ title = tr("Not added"), text = trf("%s\n\nUse the address that ends in .ics: in Google Calendar it is the “Secret address in iCal format” of the calendar's settings; in Nextcloud “Copy subscription link”.", err or "?"), buttons = { { label = tr("OK") } } } return end
      ui.toast(trf("%s added", s.name), 2500)
      refresh_view()
    end)
  end }
end

local HOLIDAYS = { { "de", "Deutschland" }, { "austrian", "Österreich" }, { "ch", "Schweiz" }, { "uk", "United Kingdom" }, { "usa", "United States" }, { "canadian", "Canada" }, { "australian", "Australia" }, { "irish", "Ireland" }, { "french", "France" },
  { "spain", "España" }, { "italian", "Italia" }, { "portuguese", "Portugal" }, { "brazilian", "Brasil" }, { "mexican", "México" }, { "dutch", "Nederland" }, { "be", "België / Belgique" }, { "polish", "Polska" }, { "czech", "Česko" }, { "danish", "Danmark" },
  { "swedish", "Sverige" }, { "norwegian", "Norge" }, { "finnish", "Suomi" }, { "turkish", "Türkiye" }, { "greek", "Ελλάδα" }, { "russian", "Россия" }, { "ukrainian", "Україна" }, { "japanese", "日本" }, { "south_korea", "대한민국" }, { "china", "中国" },
  { "indian", "India" }, { "indonesian", "Indonesia" }, { "vietnamese", "Việt Nam" }, { "th", "ประเทศไทย" }, { "judaism", tr("Jewish holidays") }, { "islamic", tr("Muslim holidays") }, { "christian", tr("Christian holidays") }, { "hinduism", tr("Hindu holidays") } }
local function holidays()
  local o = {}
  for _, h in ipairs(HOLIDAYS) do o[#o + 1] = { id = h[1], label = h[2] } end
  ui.choose{ title = tr("Holidays"), options = o, on_choose = function(id)
    local l = ({ en = "en", de = "de", fr = "fr", es = "es", it = "it", pt = "pt", nl = "nl", pl = "pl", cs = "cs", da = "da", sv = "sv", tr = "tr", ru = "ru", uk = "uk", ja = "ja", ko = "ko", zh = "zh-cn", ar = "ar", he = "iw", hi = "hi", id = "id", vi = "vi", th = "th", el = "el" })[gx.i18n.code] or "en"
    ui.toast(tr("Loading the calendar…"), 3000)
    C.subscribe(("https://calendar.google.com/calendar/ical/%s.%s%%23holiday%%40group.v.calendar.google.com/public/basic.ics"):format(l, id), function(s, err)
      ui.toast(s and trf("%s added", s.name) or trf("Not loaded: %s", err or "?"), 3000)
      refresh_view()
    end)
  end }
end

local function settings()
  local scr
  local items
  local function upd() C.save(); scr:set_items(items()); scr:redraw("text") end
  items = function()
    local out = {}
    for _, s in ipairs(C.state.subs) do
      out[#out + 1] = { title = s.name or s.url, sub = s.error and trf("Not loaded: %s", s.error) or (s.time and trf("Loaded %s", dates.ago(s.time) or "?")), check = s.on ~= false, fn = function() s.on = s.on == false; C.publish(); upd() end,
        long = function(_, r) ui.menu{ title = s.name, anchor = r, items = { { label = tr("Rename…"), fn = function() ui.ask_text{ title = tr("Name"), text = s.name or "", done_label = tr("Save"), on_done = function(t) s.name = t; upd() end } end },
          { label = tr("Remove"), danger = true, fn = function() for i, x in ipairs(C.state.subs) do if x == s then table.remove(C.state.subs, i) end end gx.fs.remove("subs/" .. s.id .. ".ics"); C.publish(); upd() end } } } end }
    end
    out[#out + 1] = { title = tr("Add a calendar by its address…"), sub = tr("Google, Nextcloud, iCloud, any .ics address. Only shown here, not changed."), icon = "plus", fn = subscribe }
    out[#out + 1] = { title = tr("Add holidays…"), sub = tr("Of a country or a religion"), icon = "calendar", fn = holidays }
    if #C.state.subs > 0 then out[#out + 1] = { title = tr("Load the calendars again"), sub = tr("Done by itself when you open the app and a day has passed"), icon = "refresh", fn = function() ui.toast(tr("Loading…")); C.refresh_all(function() upd(); ui.toast(tr("Done")) end) end } end
    out[#out + 1] = { title = tr("Show how much I read"), sub = tr("A small bar in the month, and the books finished on a day"), check = C.state.reading, fn = function() C.state.reading = not C.state.reading; upd() end }
    out[#out + 1] = { title = tr("Import an .ics file…"), icon = "folder", fn = function() gx.files.pick{ title = tr("Choose a calendar file"), types = "ics" } end }
    out[#out + 1] = { title = tr("Export my events"), sub = tr("As Documents/Calendar.ics"), icon = "save", fn = function()
      gx.fs.mkdir(gx.paths.home .. "/Documents")
      gx.fs.write(gx.paths.home .. "/Documents/Calendar.ics", C.to_ics(C.state.events))
      ui.toast(tr("Saved as Documents/Calendar.ics"), 3000) end }
    return out
  end
  scr = ui.list_screen{ title = tr("Calendars"), subtitle = tr("Tap to show or hide, hold to rename or remove"), items = items(), item_h = 112, on_back = function() ui.pop_screen(); refresh_view() end }
end

-- ---------------------------------------------------------------- the first screen

root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
local NEXT = { month = "week", week = "agenda", agenda = "month" }
local LABEL = { month = tr("Week"), week = tr("List"), agenda = tr("Month") }
header = root:add(ui.Header{ title = tr("Calendar"), back = false, actions = {
  { label = tr("Today"), fn = function() show(dates.today()); refresh_view() end },
  { label = LABEL[view], fn = function()
    view = NEXT[view]; C.state.view = view; C.save()
    header.actions[2].label = LABEL[view]; body.first, body.back = nil, nil
    root:redraw("text") end },
  { icon = "plus", fn = function() edit(nil, sel, function(e) show(e.day); refresh_view() end) end },
  { icon = "settings", fn = settings } } })
body = root:add(Body{ x = 0, y = 112, w = W, h = H - 112 })

local function open_arg(a)
  local d = a and a:match("^day (%-?%d+)")
  if d then show(tonumber(d)); if view == "agenda" then view = "month"; header.actions[2].label = LABEL[view] end end
  local file = a and a:match("%.ics$") and a
  if file then
    local ok, list = pcall(C.parse_ics, gx.fs.read(file) or "")
    if not ok or #list == 0 then ui.after(300, function() ui.toast(tr("No events in that file."), 3000) end) return end
    ui.after(300, function()
      ui.confirm{ title = trn("Add %d event?", "Add %d events?", #list), text = list[1].title .. (list[2] and ("\n" .. list[2].title) or "") .. (list[3] and "\n…" or ""), ok = tr("Add"), on_ok = function()
        for _, e in ipairs(list) do e.recur = nil; e.id = e.uid or ("%x%d"):format(gx.time.now(), _); table.insert(C.state.events, e) end
        C.publish(); show(list[1].day); refresh_view() end }
    end)
  end
end

ui.set_root(root)
open_arg(gx.package.arg)
refresh_view()
C.publish()
do
  local old = 0
  for _, s in ipairs(C.state.subs) do old = math.max(old, gx.time.now() - (s.time or 0)) end
  if old > 86400 and gx.net.online() then C.refresh_all(function() if ui.screen_depth() == 0 then refresh_view() end end) end
end
ui.run{ on_resume = function(ev)
    local a = ev.result and ev.result:match("^launch:(.*)$")
    if a then open_arg(a); refresh_view() end
    if ev.result == "files:picked" then open_arg((gx.files.result() or {})[1]) end
  end,
  on_quit = function() C.save() end }

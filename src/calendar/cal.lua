--[[
Calendar: events, repeating ones worked out, iCalendar (.ics) in and out.

  calendar.json      your events, the calendars subscribed to, settings
  subs/<id>.ics      what a subscribed calendar last sent

An event: { id, title, day, [min], [dur] (minutes) | [days] (all-day length),
            [rule = { freq, interval, count, till, byday = { {n, wd}, … } }], [ex = { [day] = true }],
            [remind] (minutes before), [note], [place], [cal] (a subscription's id) }
day: days since 1970 in the reader's time zone; no min: all day.
]]

local json = require("json")
local dates = require("dates")

local C = {}
C.state = { events = {}, subs = {}, reading = true, week = false, alarm_ids = {} }
do
  local t = json.decode(gx.fs.read("calendar.json") or "")
  if type(t) == "table" then for k, v in pairs(t) do C.state[k] = v end end
  for _, e in ipairs(C.state.events) do
    if e.ex then local x = {}; for _, d in ipairs(e.ex) do x[d] = true end; e.ex = x end
  end
end

local function new_id() return ("%x%04x"):format(gx.time.now(), math.random(0, 0xFFFF)) end

-- ---------------------------------------------------------------- repeating

local function month_add(y, m, n) m = m - 1 + n; return y + m // 12, m % 12 + 1 end

--- the days an event starts on, between from and to
function C.starts(e, from, to)
  local out = {}
  local span = e.min and ((e.min + (e.dur or 0)) // 1440) or (e.days or 1) - 1
  local function put(d)
    if d + span >= from and d <= to and not (e.ex and e.ex[d]) then out[#out + 1] = d end
  end
  local r = e.rule
  if not r then put(e.day) return out, span end
  local till = r.till and math.min(r.till, to) or to
  local count, n = r.count or math.huge, 0
  local iv = math.max(1, r.interval or 1)
  local y0, m0, d0 = dates.civil(e.day)
  local guard = 0
  if r.freq == "DAILY" then
    local d = e.day
    if not r.count and d < from - span then d = d + ((from - span - d) // iv) * iv end
    while d <= till and n < count do n = n + 1; put(d); d = d + iv end
  elseif r.freq == "WEEKLY" then
    local wds = {}
    for _, b in ipairs(r.byday or {}) do wds[b[2]] = true end
    if not next(wds) then wds[dates.weekday(e.day)] = true end
    local first = (r.wkst or 1)
    local week = e.day - (dates.weekday(e.day) - first) % 7
    if not r.count and week < from - span - 7 * iv then week = week + ((from - span - week) // (7 * iv) - 1) * 7 * iv end
    while week <= till and n < count do
      for k = 0, 6 do
        local d = week + k
        if d >= e.day and wds[dates.weekday(d)] and d <= till and n < count then n = n + 1; put(d) end
      end
      week = week + 7 * iv
    end
  elseif r.freq == "MONTHLY" or r.freq == "YEARLY" then
    local step = r.freq == "YEARLY" and 12 * iv or iv
    local k = 0
    while guard < 2400 and n < count do
      guard = guard + 1
      local y, m = month_add(y0, m0, k * step)
      k = k + 1
      local first = dates.days(y, m, 1)
      if first > till then break end
      local len = dates.month_days(y, m)
      if r.byday and r.byday[1] then
        local ds = {}
        for _, b in ipairs(r.byday) do
          local nth, wd = b[1], b[2]
          if nth and nth ~= 0 then
            local d
            if nth > 0 then d = first + (wd - dates.weekday(first)) % 7 + (nth - 1) * 7
            else local last = first + len - 1; d = last - (dates.weekday(last) - wd) % 7 + (nth + 1) * 7 end
            if d >= first and d < first + len then ds[#ds + 1] = d end
          else for d = first, first + len - 1 do if dates.weekday(d) == wd then ds[#ds + 1] = d end end end
        end
        table.sort(ds)
        for _, d in ipairs(ds) do if d >= e.day and d <= till and n < count then n = n + 1; put(d) end end
      else
        for _, dom in ipairs(r.bymonthday or { d0 }) do
          local dd = dom < 0 and len + dom + 1 or dom
          if dd >= 1 and dd <= len then
            local d = first + dd - 1
            if d >= e.day and d <= till and n < count then n = n + 1; put(d) end
          end
        end
      end
    end
  else put(e.day) end
  return out, span
end

-- ---------------------------------------------------------------- iCalendar

local ZONES = { ["W. Europe Standard Time"] = "Europe/Berlin", ["Central European Standard Time"] = "Europe/Warsaw", ["Romance Standard Time"] = "Europe/Paris", ["GMT Standard Time"] = "Europe/London",
  ["Eastern Standard Time"] = "America/New_York", ["Central Standard Time"] = "America/Chicago", ["Mountain Standard Time"] = "America/Denver", ["Pacific Standard Time"] = "America/Los_Angeles",
  ["UTC"] = "UTC", ["Tokyo Standard Time"] = "Asia/Tokyo", ["China Standard Time"] = "Asia/Shanghai", ["India Standard Time"] = "Asia/Kolkata", ["AUS Eastern Standard Time"] = "Australia/Sydney" }

--- "20261217T140000Z" + zone -> day, minute (nil: all day) in the reader's time zone
local function ical_time(v, zone, is_date)
  local y, m, d, hh, mm, _, z = v:match("^(%d%d%d%d)(%d%d)(%d%d)T?(%d?%d?)(%d?%d?)(%d?%d?)(Z?)")
  if not y then return nil end
  local day = dates.days(tonumber(y), tonumber(m), tonumber(d))
  if hh == "" or is_date then return day end
  local min = tonumber(hh) * 60 + tonumber(mm)
  local utc
  if z == "Z" or zone == "UTC" then utc = day * 86400 + min * 60
  elseif zone then
    zone = ZONES[zone] or zone
    local lt = gx.time.localtime(day * 86400 + min * 60, zone)
    if lt and lt.offset then
      utc = day * 86400 + min * 60 - lt.offset * 60
      local again = gx.time.localtime(utc, zone)
      if again and again.offset ~= lt.offset then utc = day * 86400 + min * 60 - again.offset * 60 end
    end
  end
  if not utc then return day, min end                  -- a time without a zone: local
  local here = gx.time.localtime(utc)
  return dates.days(here.year, here.month, here.day), here.hour * 60 + here.min
end

local WD = { SU = 0, MO = 1, TU = 2, WE = 3, TH = 4, FR = 5, SA = 6 }
local function parse_rule(v)
  local r = {}
  for k, x in v:gmatch("([%w%-]+)=([^;]+)") do
    if k == "FREQ" then r.freq = x
    elseif k == "INTERVAL" then r.interval = tonumber(x)
    elseif k == "COUNT" then r.count = tonumber(x)
    elseif k == "UNTIL" then r.till = (ical_time(x))
    elseif k == "WKST" then r.wkst = WD[x]
    elseif k == "BYDAY" then
      r.byday = {}
      for n, w in x:gmatch("([%+%-]?%d*)(%u%u)") do if WD[w] then r.byday[#r.byday + 1] = { tonumber(n) or 0, WD[w] } end end
    elseif k == "BYMONTHDAY" then
      r.bymonthday = {}
      for n in x:gmatch("%-?%d+") do r.bymonthday[#r.bymonthday + 1] = tonumber(n) end
    end
  end
  return r.freq and r or nil
end
local function unescape(s) return (s:gsub("\\[nN]", "\n"):gsub("\\([,;\\])", "%1")) end

--- an .ics file -> events, its name
function C.parse_ics(text)
  text = text:gsub("\r\n", "\n"):gsub("\n[ \t]", "")
  local events, name = {}, text:match("\nX%-WR%-CALNAME:([^\n]*)")
  local moved = {}
  for body in text:gmatch("\nBEGIN:VEVENT\n(.-)\nEND:VEVENT") do
    local e, e_day, e_min, dur, recur, uid = { ex = {} }, nil, nil, nil, nil, nil
    body = body:gsub("BEGIN:VALARM.-END:VALARM", function(a)
      local s = a:match("TRIGGER[^:]*:%-P(%S+)")
      if s and not e.remind then
        e.remind = (tonumber(s:match("(%d+)W")) or 0) * 10080 + (tonumber(s:match("(%d+)D")) or 0) * 1440 + (tonumber(s:match("(%d+)H")) or 0) * 60 + (tonumber(s:match("(%d+)M")) or 0)
      elseif a:match("TRIGGER[^:]*:P?T?0") then e.remind = 0 end
      return ""
    end)
    for line in (body .. "\n"):gmatch("([^\n]+)\n") do
      local key, params, v = line:match("^([%w%-]+)([^:]*):(.*)$")
      -- parameters may hold quoted colons
      if params and params:find('"') then key, params, v = line:match('^([%w%-]+)(;[^"]*"[^"]*"[^:]*):(.*)$') end
      if key then
        local zone = params:match("TZID=\"?([^;\":]+)")
        local is_date = params:find("VALUE=DATE") and not params:find("DATE%-TIME")
        if key == "SUMMARY" then e.title = unescape(v)
        elseif key == "DESCRIPTION" then e.note = unescape(v):sub(1, 2000)
        elseif key == "LOCATION" then e.place = unescape(v)
        elseif key == "DTSTART" then e.day, e.min = ical_time(v, zone, is_date)
        elseif key == "DTEND" then e_day, e_min = ical_time(v, zone, is_date)
        elseif key == "DURATION" then
          dur = (tonumber(v:match("(%d+)W")) or 0) * 10080 + (tonumber(v:match("(%d+)D")) or 0) * 1440 + (tonumber(v:match("(%d+)H")) or 0) * 60 + (tonumber(v:match("(%d+)M")) or 0)
        elseif key == "RRULE" then e.rule = parse_rule(v)
        elseif key == "EXDATE" then for x in v:gmatch("[^,]+") do local d = ical_time(x, zone, is_date); if d then e.ex[d] = true end end
        elseif key == "RECURRENCE-ID" then recur = (ical_time(v, zone, is_date))
        elseif key == "UID" then uid = v
        elseif key == "STATUS" and v == "CANCELLED" then e.cancelled = true end
      end
    end
    if e.day then
      e.title = e.title and e.title ~= "" and e.title or tr("(no title)")
      if e.min then
        if e_day then e.dur = math.max(0, (e_day - e.day) * 1440 + (e_min or 0) - e.min) else e.dur = dur or 0 end
      else e.days = math.max(1, e_day and e_day - e.day or (dur and dur // 1440) or 1) end
      e.uid = uid
      if recur and uid then moved[#moved + 1] = { uid, recur } end
      if not next(e.ex) then e.ex = nil end
      if not e.cancelled then events[#events + 1] = e end
      e.recur = recur
    end
  end
  -- a single day of a series that was changed or cancelled
  for _, m in ipairs(moved) do
    for _, e in ipairs(events) do
      if e.uid == m[1] and e.rule and not e.recur then e.ex = e.ex or {}; e.ex[m[2]] = true end
    end
  end
  return events, name and unescape(name) or nil
end

local function stamp(day, min)
  local y, m, d = dates.civil(day + (min and min // 1440 or 0))
  local s = ("%04d%02d%02d"):format(y, m, d)
  if min then min = min % 1440; s = s .. ("T%02d%02d00"):format(min // 60, min % 60) end
  return s
end
function C.to_ics(events)
  local names = { [0] = "SU", "MO", "TU", "WE", "TH", "FR", "SA" }
  local function esc(s) return (s:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("([,;])", "\\%1")) end
  local out = { "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//GlyphexOS//Calendar//EN" }
  for _, e in ipairs(events) do
    out[#out + 1] = "BEGIN:VEVENT"
    out[#out + 1] = "UID:" .. (e.uid or (e.id .. "@glyphexos"))
    out[#out + 1] = "DTSTAMP:" .. stamp(dates.today(), 0)
    out[#out + 1] = "SUMMARY:" .. esc(e.title)
    if e.min then
      out[#out + 1] = "DTSTART:" .. stamp(e.day, e.min)
      out[#out + 1] = "DTEND:" .. stamp(e.day, e.min + (e.dur or 0))
    else
      out[#out + 1] = "DTSTART;VALUE=DATE:" .. stamp(e.day)
      out[#out + 1] = "DTEND;VALUE=DATE:" .. stamp(e.day + (e.days or 1))
    end
    local r = e.rule
    if r then
      local s = "RRULE:FREQ=" .. r.freq .. ";INTERVAL=" .. (r.interval or 1)
      if r.count then s = s .. ";COUNT=" .. r.count end
      if r.till then s = s .. ";UNTIL=" .. stamp(r.till) end
      if r.byday then local b = {}; for _, x in ipairs(r.byday) do b[#b + 1] = (x[1] ~= 0 and x[1] or "") .. names[x[2]] end; s = s .. ";BYDAY=" .. table.concat(b, ",") end
      out[#out + 1] = s
    end
    for d in pairs(e.ex or {}) do out[#out + 1] = e.min and ("EXDATE:" .. stamp(d, e.min)) or ("EXDATE;VALUE=DATE:" .. stamp(d)) end
    if e.place and e.place ~= "" then out[#out + 1] = "LOCATION:" .. esc(e.place) end
    if e.note and e.note ~= "" then out[#out + 1] = "DESCRIPTION:" .. esc(e.note) end
    if e.remind then out[#out + 1] = "BEGIN:VALARM\r\nACTION:DISPLAY\r\nDESCRIPTION:" .. esc(e.title) .. "\r\nTRIGGER:-PT" .. e.remind .. "M\r\nEND:VALARM" end
    out[#out + 1] = "END:VEVENT"
  end
  out[#out + 1] = "END:VCALENDAR"
  return table.concat(out, "\r\n") .. "\r\n"
end

-- ---------------------------------------------------------------- everything together

local sub_events = {}
function C.sub_events(s)
  if not sub_events[s.id] then
    local ok, ev = pcall(C.parse_ics, gx.fs.read("subs/" .. s.id .. ".ics") or "")
    sub_events[s.id] = ok and ev or {}
    for _, e in ipairs(sub_events[s.id]) do e.cal = s.id end
  end
  return sub_events[s.id]
end
function C.forget_sub(id) sub_events[id] = nil end

--- { [day] = { { e, day (it starts), min, all_day, cont (goes on from the day before) }, … } }
function C.range(from, to)
  local by = {}
  local function add(list)
    for _, e in ipairs(list) do
      local starts, span = C.starts(e, from, to)
      for _, d in ipairs(starts) do
        for k = 0, math.max(0, span) do
          local at = d + k
          -- an event that ends at midnight does not touch the next day
          if at >= from and at <= to and not (k > 0 and e.min and (e.min + (e.dur or 0)) == k * 1440) then
            by[at] = by[at] or {}
            table.insert(by[at], { e = e, day = d, min = k == 0 and e.min or nil, cont = k > 0 })
          end
        end
      end
    end
  end
  add(C.state.events)
  for _, s in ipairs(C.state.subs) do if s.on ~= false then add(C.sub_events(s)) end end
  for _, l in pairs(by) do
    table.sort(l, function(a, b)
      local x, y = a.min or -1, b.min or -1
      if x ~= y then return x < y end
      return a.e.title < b.e.title
    end)
  end
  return by
end

--- save, and tell the rest of the system: the top bar's calendar and the reminders
function C.save()
  local st = {}
  for k, v in pairs(C.state) do st[k] = v end
  st.events = {}
  for i, e in ipairs(C.state.events) do
    local x = {}
    for k, v in pairs(e) do x[k] = v end
    if e.ex then x.ex = {}; for d in pairs(e.ex) do x.ex[#x.ex + 1] = d end end
    st.events[i] = x
  end
  st.events = json.array(st.events)
  gx.fs.write("calendar.json", json.encode(st))
end
function C.publish()
  local today = dates.today()
  local by = C.range(today - 40, today + 120)
  local out = {}
  for d, l in pairs(by) do for _, x in ipairs(l) do out[#out + 1] = d .. "\t" .. (x.min or -1) .. "\t" .. x.e.title:gsub("[\t\n]", " ") end end
  table.sort(out)
  local dir = gx.paths.home .. "/.local/share/glyphex"
  gx.fs.mkdir(dir)
  gx.fs.write(dir .. "/events.tsv", table.concat(out, "\n") .. "\n")
  -- reminders for the next two weeks (the system rings them, also when the reader sleeps)
  for _, id in ipairs(C.state.alarm_ids) do gx.alarm.cancel(id) end
  C.state.alarm_ids = {}
  local now = gx.time.now()
  local due = {}
  for d = today, today + 15 do
    for _, x in ipairs(by[d] or {}) do
      if x.e.remind and not x.cont then
        local min = (x.min or 540) - x.e.remind                    -- an all-day event: 9 in the morning
        local lt = gx.time.localtime(d * 86400 + 43200)
        local utc = d * 86400 + min * 60 - (lt.offset or 0) * 60
        if utc > now + 20 then due[#due + 1] = { utc = utc, x = x, d = d } end
      end
    end
  end
  table.sort(due, function(a, b) return a.utc < b.utc end)
  for i = 1, math.min(12, #due) do
    local a = due[i]
    local id = gx.alarm.set{ time = a.utc, title = a.x.e.title, body = (a.x.min and require("ui").clock_text(a.x.min) or tr("All day")) .. (a.x.e.place and a.x.e.place ~= "" and ("  ·  " .. a.x.e.place) or ""),
      action = "day " .. a.d, light = false, snooze = 10 }
    if id then C.state.alarm_ids[#C.state.alarm_ids + 1] = id end
  end
  C.save()
end

function C.add(e) e.id = e.id or new_id(); table.insert(C.state.events, e); C.publish(); return e end
function C.remove(e) for i, x in ipairs(C.state.events) do if x == e then table.remove(C.state.events, i) break end end C.publish() end

-- ---------------------------------------------------------------- subscriptions

function C.refresh(s, cb)
  local url = s.url:gsub("^webcal://", "https://")
  require("http").get(url, { max = 10 << 20, retry = 1 }, function(body, err, st)
    if not body or (st and st >= 400) or not body:find("BEGIN:VCALENDAR", 1, true) then
      s.error = err or (st and st >= 400 and trf("the server answered %d", st)) or tr("not a calendar")
      cb(nil, s.error)
      return
    end
    gx.fs.mkdir(gx.package.data_dir .. "/subs")
    gx.fs.write("subs/" .. s.id .. ".ics", body)
    sub_events[s.id] = nil
    s.error = nil
    s.time = gx.time.now()
    local _, name = C.parse_ics(body:sub(1, 4000) .. "\n")
    if not s.name or s.name == "" then s.name = name or url:match("//([^/]+)") end
    cb(true)
  end)
end
function C.refresh_all(cb)
  local left = #C.state.subs
  if left == 0 then if cb then cb() end return end
  for _, s in ipairs(C.state.subs) do
    C.refresh(s, function() left = left - 1; if left == 0 then C.publish(); if cb then cb() end end end)
  end
end
function C.subscribe(url, cb)
  local s = { id = new_id(), url = url, on = true }
  C.refresh(s, function(ok, err)
    if ok then table.insert(C.state.subs, s); C.publish(); cb(s) else cb(nil, err) end
  end)
end

return C

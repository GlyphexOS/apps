--[[
Quran: prayer times, the Hijri date and the direction of the Kaaba, worked
out on the reader (no network). The usual astronomical method: the sun's
declination and the equation of time for the day, then the hour angle at
which the sun is so many degrees below the horizon.
]]

local T = {}
local sin, cos, tan, asin, acos, atan = math.sin, math.cos, math.tan, math.asin, math.acos, math.atan
local rad, deg, floor = math.rad, math.deg, math.floor

T.METHODS = {
  { id = "mwl", name = "Muslim World League", fajr = 18, isha = 17 },
  { id = "isna", name = "ISNA (North America)", fajr = 15, isha = 15 },
  { id = "egypt", name = "Egyptian General Authority", fajr = 19.5, isha = 17.5 },
  { id = "makkah", name = "Umm al-Qura, Makkah", fajr = 18.5, isha_min = 90, ramadan_min = 120 },
  { id = "karachi", name = "University of Karachi", fajr = 18, isha = 18 },
  { id = "diyanet", name = "Diyanet, Türkiye", fajr = 18, isha = 17 },
  { id = "france", name = "UOIF, France", fajr = 12, isha = 12 },
  { id = "russia", name = "Spiritual Administration, Russia", fajr = 16, isha = 15 },
  { id = "singapore", name = "MUIS, Singapore", fajr = 20, isha = 18 },
  { id = "indonesia", name = "Kemenag, Indonesia", fajr = 20, isha = 18 },
  { id = "gulf", name = "Gulf region", fajr = 19.5, isha_min = 90 },
  { id = "kuwait", name = "Kuwait", fajr = 18, isha = 17.5 },
  { id = "qatar", name = "Qatar", fajr = 18, isha_min = 90 },
  { id = "morocco", name = "Morocco", fajr = 19, isha = 17 },
  { id = "tehran", name = "University of Tehran", fajr = 17.7, maghrib = 4.5, isha = 14 },
  { id = "jafari", name = "Shia Ithna-Ashari, Qum", fajr = 16, maghrib = 4, isha = 14 },
}
T.by_id = {}
for _, m in ipairs(T.METHODS) do T.by_id[m.id] = m end

T.NAMES = { "fajr", "sunrise", "dhuhr", "asr", "maghrib", "isha" }

function T.day_number(y, m, d)                -- days since 1970-01-01
  y = m <= 2 and y - 1 or y
  local era = floor(y / 400)
  local yoe = y - era * 400
  local doy = floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  return era * 146097 + yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy - 719468
end

local function sun(jd)                        -- declination (degrees), equation of time (hours)
  local D = jd - 2451545.0
  local g = rad((357.529 + 0.98560028 * D) % 360)
  local q = (280.459 + 0.98564736 * D) % 360
  local L = rad((q + 1.915 * sin(g) + 0.020 * sin(2 * g)) % 360)
  local e = rad(23.439 - 0.00000036 * D)
  local ra = deg(atan(cos(e) * sin(L), cos(L))) / 15
  local eqt = q / 15 - (ra % 24)
  if eqt > 12 then eqt = eqt - 24 elseif eqt < -12 then eqt = eqt + 24 end
  return deg(asin(sin(e) * sin(L))), eqt
end

--[[ times for a day: lat, lon, day (days since 1970), offset (hours east of UTC at that place),
     opts { method, hanafi, adjust = { fajr = minutes, … }, ramadan } -> { fajr = hours, … } ]]
function T.compute(lat, lon, day, offset, opts)
  local m = T.by_id[opts.method or "mwl"] or T.METHODS[1]
  local jd = day + 2440587.5 - lon / (15 * 24)
  local function noon(t) local _, e = sun(jd + t); return (12 - e) % 24 end
  local function at(angle, t, before)         -- the time the sun is `angle` degrees below the horizon
    local d = sun(jd + t)
    local x = (-sin(rad(angle)) - sin(rad(d)) * sin(rad(lat))) / (cos(rad(d)) * cos(rad(lat)))
    if x > 1 or x < -1 then return nil end
    local h = deg(acos(x)) / 15
    return noon(t) + (before and -h or h)
  end
  local function asr(factor, t)
    local d = sun(jd + t)
    local a = -deg(atan(1 / (factor + tan(rad(math.abs(lat - d))))))
    return at(a, t, false)
  end
  local r = {}
  r.sunrise = at(0.833, 6 / 24, true)
  r.sunset = at(0.833, 18 / 24, false)
  r.dhuhr = noon(12 / 24) + 1 / 60
  r.asr = asr(opts.hanafi and 2 or 1, 15 / 24)
  r.fajr = at(m.fajr, 5 / 24, true)
  r.maghrib = m.maghrib and at(m.maghrib, 18 / 24, false) or r.sunset
  if m.isha_min then r.isha = r.sunset and r.sunset + (opts.ramadan and m.ramadan_min or m.isha_min) / 60
  else r.isha = at(m.isha, 18 / 24, false) end
  -- where twilight does not end (far north or south): the night is divided by the angle
  if r.sunset and r.sunrise then
    local night = (r.sunrise - r.sunset) % 24
    local function limit(angle) return night * angle / 60 end
    if not r.fajr or (r.sunrise - r.fajr) % 24 > limit(m.fajr) + 0.01 and lat > 48 then r.fajr = r.sunrise - limit(m.fajr) end
    if not m.isha_min and (not r.isha or (r.isha - r.sunset) % 24 > limit(m.isha) + 0.01 and lat > 48) then r.isha = r.sunset + limit(m.isha) end
  end
  local out = {}
  for k, v in pairs(r) do out[k] = v + offset - lon / 15 + ((opts.adjust or {})[k] or 0) / 60 end
  return out
end

--- hours -> "5:07" in the reader's clock format
function T.text(h)
  if not h then return "—" end
  local mins = floor(h * 60 + 0.5) % 1440
  local ui = package.loaded.ui
  if ui and ui.clock_text then return ui.clock_text(mins) end
  return ("%d:%02d"):format(mins // 60, mins % 60)
end

-- ---------------------------------------------------------------- the Kaaba

local KLAT, KLON = 21.422487, 39.826206
--- degrees clockwise from north, kilometres
function T.qibla(lat, lon)
  local a, b, dl = rad(lat), rad(KLAT), rad(KLON - lon)
  local y = sin(dl)
  local x = cos(a) * tan(b) - sin(a) * cos(dl)
  local dir = deg(atan(y, x)) % 360
  local h = sin((b - a) / 2) ^ 2 + cos(a) * cos(b) * sin(dl / 2) ^ 2
  return dir, 6371 * 2 * asin(math.sqrt(h))
end
--- where the sun stands now: azimuth from north, height (degrees)
function T.sun_now(lat, lon, utc)
  local jd = utc / 86400 + 2440587.5
  local d, e = sun(jd)
  local hours = (utc % 86400) / 3600 + lon / 15 + e
  local H = rad((hours - 12) * 15)
  local la, de = rad(lat), rad(d)
  local alt = asin(sin(la) * sin(de) + cos(la) * cos(de) * cos(H))
  local az = atan(-sin(H), tan(de) * cos(la) - sin(la) * cos(H))
  return deg(az) % 360, deg(alt)
end

-- ---------------------------------------------------------------- the Hijri calendar (tabular; a day can be added or taken away)

T.MONTHS = { tr("Muharram"), tr("Safar"), tr("Rabi al-Awwal"), tr("Rabi al-Thani"), tr("Jumada al-Ula"), tr("Jumada al-Akhirah"), tr("Rajab"),
             tr("Shaban"), tr("Ramadan"), tr("Shawwal"), tr("Dhu al-Qadah"), tr("Dhu al-Hijjah") }
local EPOCH = -492148                         -- 1 Muharram 1, as days since 1970

function T.hijri_to_day(y, m, d) return d + math.ceil(29.5 * (m - 1)) + (y - 1) * 354 + floor((3 + 11 * y) / 30) + EPOCH - 1 end
function T.hijri(day)
  local y = floor((30 * (day - EPOCH) + 10646) / 10631)
  local m = math.min(12, math.ceil((day - (29 + T.hijri_to_day(y, 1, 1))) / 29.5) + 1)
  if m < 1 then m = 1 end
  return y, m, day - T.hijri_to_day(y, m, 1) + 1
end
function T.hijri_month_days(y, m)
  if m == 12 then return T.hijri_to_day(y + 1, 1, 1) - T.hijri_to_day(y, 12, 1) end
  return T.hijri_to_day(y, m + 1, 1) - T.hijri_to_day(y, m, 1)
end
T.EVENTS = { { 1, 1, tr("Islamic New Year") }, { 1, 10, tr("Day of Ashura") }, { 3, 12, tr("Mawlid an-Nabi") }, { 7, 27, tr("Isra and Miraj") }, { 8, 15, tr("Mid-Shaban") },
             { 9, 1, tr("First day of Ramadan") }, { 9, 27, tr("Laylat al-Qadr (27th night)") }, { 10, 1, tr("Eid al-Fitr") }, { 12, 8, tr("The Hajj begins") },
             { 12, 9, tr("Day of Arafah") }, { 12, 10, tr("Eid al-Adha") } }

return T

--[[
System Monitor - a GlyphexOS app.

Live view of the device: battery and power draw, CPU load, memory, storage,
Wi-Fi, front light and how long the system has been running. Below them four
lists: every task (with the app it works for), the apps that run (memory,
processor, battery use; stop them), battery usage since the last charge
(parts of the reader and apps) and the hardware bring-up results. Values
update every 2 seconds (only what changed is redrawn, so the screen stays calm).

Also an example of: gx.system.load(), gx.system.processes(), gx.power.usage(),
gx.power.battery_stats(), gx.wifi, timers (ui.every) and partial redraws.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 32
local TOP = 112
local CW, CH = (W - 3 * M) // 2, 142
local tab = "tasks"

local function card_values()
  local b = gx.power.battery() or { percent = 0, voltage_mv = 0, current_ma = 0, power_mw = 0 }
  local st = gx.power.battery_stats and gx.power.battery_stats() or {}
  local sys = gx.system.info()
  local load = gx.system.load and gx.system.load() or { cpu = 0, irq_per_s = 0, tasks = {} }
  local wifi = ui.wifi_status()
  local l = gx.light.get()
  local state = b.full and "full" or b.charging and "charging" or (b.usb and tr("USB power") or tr("on battery"))
  local left = (st.ready and st.minutes_left) or (b.minutes_left and b.minutes_left >= 0 and b.minutes_left)
  local up = (sys.uptime_ms or gx.uptime()) // 1000
  local cards = {
    { tr("Battery"), b.percent .. "%", trf("%d mV · %s", b.voltage_mv, state) .. (st.health and trf(" · health %d%%", st.health) or "") },
    { tr("Power draw"), trf("%s mW", math.abs(b.power_mw or 0)), trf("%+d mA · %s", b.current_ma or 0,
        left and (trf("%s left", ui.hours_minutes(left))) or tr("time left: learning")) },
    { "CPU", string.format("%.1f%%", load.cpu or 0), trf("%d interrupts/s", load.irq_per_s or 0) },
    { tr("Memory free"), trf("%d MB", sys.memory_free // 1048576),
        trf("of %d MB · this app %d KB", sys.memory_total // 1048576, (sys.memory_used or 0) // 1024) },
    { tr("Storage free"), trf("%.1f GB", (sys.storage_free or 0) / 1073741824),
        trf("of %.1f GB", (sys.storage_total or 0) / 1073741824) },
    { tr("Running for"), ui.duration_text(up, true), sys.name .. " " .. sys.version },
    { tr("Wi-Fi"), wifi.enabled and (wifi.state == "connected" and (wifi.signal .. "%") or wifi.state) or "off",
        wifi.state == "connected" and ((wifi.ssid or "") .. " · " .. (wifi.ip or "")) or
        (wifi.ftp and tr("FTP on") or (wifi.error or "")) },
    { tr("Front light"), l.on and (l.brightness .. "%") or "off", trf("colour %s%% warm", l.warmth) },
  }
  return cards, load
end

local Top = ui.class(ui.View)
function Top:draw_self()
  S.fill(0, 0, W, TOP, ui.WHITE)
  S.fill(0, TOP - 2, W, 2, ui.BLACK)
  S.text(M, (TOP - ui.font(38, true):height()) // 2, tr("System Monitor"), ui.font(38, true))
end

local Card = ui.class(ui.View)
function Card:draw_self()
  local c = self.values
  if not c then return end
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  S.rrect_outline(self.x, self.y, self.w, self.h, 20, 3, ui.BLACK)
  local fv = ui.font(40, true)
  S.text(self.x + 22, self.y + 12, c[1], ui.font(22, true), ui.DARK)
  S.text_ellipsis(self.x + 22, self.y + 42, c[2], fv, self.w - 44)
  S.text_ellipsis(self.x + 22, self.y + self.h - 38, c[3] or "", ui.font(21), self.w - 44, ui.DARK)
end

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(Top{ x = 0, y = 0, w = W, h = TOP })
-- closing: Back in the system top bar

local cards = {}
for i = 1, 8 do
  local col, row = (i - 1) % 2, (i - 1) // 2
  cards[i] = root:add(Card{ x = M + col * (CW + M), y = TOP + 20 + row * (CH + 14), w = CW, h = CH })
end
local list_y = TOP + 20 + 4 * (CH + 14) + 4

-- tabs: tasks / apps / battery / hardware
local TABS = { { "tasks", tr("Tasks") }, { "apps", tr("Apps") }, { "battery", tr("Battery") }, { "hw", tr("Hardware") } }
local Tabs = ui.class(ui.View)
function Tabs:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local tw = W // #TABS
  for i, t in ipairs(TABS) do
    local on = t[1] == tab
    local f = ui.font(28, on)
    S.text((i - 1) * tw + (tw - f:width(t[2])) // 2, self.y + (self.h - f:height()) // 2, t[2], f, on and ui.BLACK or ui.DARK)
    if on then S.fill((i - 1) * tw + 30, self.y + self.h - 8, tw - 60, 6, ui.BLACK) end
  end
end
local list
local prev_cpu, prev_t = {}, 0          -- apps: processor time at the previous update
local app_cpu = {}

local function app_name(id)
  if not id then return "" end
  local p = gx.packages.get(id)
  return p and p.name or id
end

local function items_for(t)
  if t == "hw" then return gx.system.hardware() end
  if t == "tasks" then
    local load = gx.system.load and gx.system.load() or { tasks = {} }
    local tasks = {}
    for _, x in ipairs(load.tasks or {}) do tasks[#tasks + 1] = x end
    table.sort(tasks, function(a, b) if a.cpu ~= b.cpu then return a.cpu > b.cpu end return (a.cpu_s or 0) > (b.cpu_s or 0) end)
    return tasks
  end
  if t == "apps" then
    local procs = gx.system.processes and gx.system.processes() or {}
    local u = gx.power.usage and gx.power.usage() or { who = {}, total_mwh = 0 }
    local use = {}
    for _, w in ipairs(u.who or {}) do use[w.id] = w end
    local now = gx.uptime()
    for _, p in ipairs(procs) do
      local before = prev_cpu[p.id]
      if before and now > prev_t then app_cpu[p.id] = math.max(0, (p.cpu_ms - before) * 100 / (now - prev_t)) end
      prev_cpu[p.id] = p.cpu_ms
      p.cpu = app_cpu[p.id] or 0
      p.share = use[p.id] and u.total_mwh > 0 and math.floor(use[p.id].mwh * 100 / u.total_mwh + 0.5) or nil
    end
    prev_t = now
    return procs
  end
  -- battery: the parts, then who used it
  local u = gx.power.usage and gx.power.usage()
  if not u or (u.total_mwh or 0) < 0.5 then return { { head = tr("Nothing measured since the last charge yet") } } end
  local out = { { head = trf("Since the last charge: %s on battery, %s asleep", ui.duration_text(u.on_battery_s), ui.duration_text(u.asleep_s)) } }
  local PART = { screen = tr("Screen"), light = tr("Front light"), wifi = tr("Wi-Fi"), cpu = tr("Processor"), touch = tr("Touch screen"),
                 led = tr("Status light"), sleep = tr("Sleep"), base = tr("Standby base") }
  local parts = {}
  for k, v in pairs(u.parts) do if v >= 0.5 then parts[#parts + 1] = { name = PART[k] or k, mwh = v } end end
  table.sort(parts, function(a, b) return a.mwh > b.mwh end)
  for _, p in ipairs(parts) do p.pct = math.floor(p.mwh * 100 / u.total_mwh + 0.5); out[#out + 1] = p end
  out[#out + 1] = { head = tr("Apps and services") }
  for _, w in ipairs(u.who) do
    if w.mwh >= 0.5 then out[#out + 1] = { name = w.name, mwh = w.mwh, pct = math.floor(w.mwh * 100 / u.total_mwh + 0.5) } end
  end
  return out
end

function Tabs:on_tap(x)
  local i = math.max(1, math.min(#TABS, x // (W // #TABS) + 1))
  local t = TABS[i][1]
  if t ~= tab then tab = t; list.page = 1; list:set_items(items_for(tab)); ui.redraw_all("text") end
end
root:add(Tabs{ x = 0, y = list_y, w = W, h = 72 })

local STATE = { blocked = tr("Waiting"), ready = tr("Ready to run"), running = tr("Running"), suspended = tr("Paused") }

local function bar(x, y, w, h, pct)
  S.rrect_outline(x, y, w, h, 8, 2, ui.DARK)
  local bw = math.floor(w * math.min(100, pct) / 100)
  if bw > 0 then S.rrect(x, y, math.max(bw, 6), h, 8, ui.BLACK) end
end

local function mwh_text(v) return v >= 1000 and string.format("%.1f Wh", v / 1000) or string.format("%d mWh", math.floor(v + 0.5)) end

list = root:add(ui.Pager{ x = 0, y = list_y + 76, w = W, h = H - list_y - 76, item_h = 78, items = {},
  draw_item = function(_, it, x, y, w, h)
    S.fill(x, y, w, h, ui.WHITE)
    local f, fs = ui.font(24, true), ui.font(20)
    local mid = y + (h - f:height()) // 2
    if tab == "tasks" then
      S.text_ellipsis(M, y + 6, it.name, f, 300)
      local sub = it.app and app_name(it.app) or STATE[it.state] or STATE.suspended
      S.text_ellipsis(M, y + 10 + f:height(), sub or "", fs, 300, ui.DARK)
      bar(M + 330, y + 18, w - M - 330 - 300, h - 36, it.cpu)
      local t = string.format("%.1f%%", it.cpu)
      S.text(w - M - 150 - f:width(t), mid, t, f)
      local cs = it.cpu_s and ui.duration_text(it.cpu_s, true) or ""
      S.text_ellipsis(w - M - 136, mid + 2, cs, fs, 136, ui.DARK)
    elseif tab == "apps" then
      S.text_ellipsis(M, y + 6, it.name, f, 360)
      local where = it.where == "front" and tr("In front") or it.where == "behind" and tr("Open behind it") or tr("In the background")
      S.text_ellipsis(M, y + 10 + f:height(), where .. " · " .. ui.size_text(it.memory or 0), fs, 360, ui.DARK)
      local t = string.format("%.1f%%", it.cpu or 0)
      S.text(M + 380, mid, t, f)
      if it.share then S.text(M + 520, mid, trf("battery %d%%", it.share), fs, ui.DARK) end
      if not it.home and it.id ~= gx.package.id then
        local bl = tr("Stop")
        local bw = f:width(bl) + 36
        S.rrect_outline(w - M - bw, y + 8, bw, h - 16, 14, 3, ui.BLACK)
        S.text(w - M - bw + 18, mid, bl, f)
      end
    elseif tab == "battery" then
      if it.head then
        S.text_ellipsis(M, mid, it.head, f, w - 2 * M, ui.DARK)
      else
        S.text_ellipsis(M, mid, it.name, f, 420)
        bar(M + 440, y + 20, w - M - 440 - 300, h - 40, it.pct)
        local t = it.pct .. "%"
        S.text(w - M - 170 - f:width(t), mid, t, f)
        S.text_ellipsis(w - M - 150, mid + 2, mwh_text(it.mwh), fs, 150, ui.DARK)
      end
    else
      S.text(M, mid, it.state, f)
      S.text_ellipsis(M + 100, mid, it.name, f, 280)
      S.text_ellipsis(M + 400, mid, it.detail, ui.font(22), w - M - 400 - M, ui.DARK)
    end
  end,
  on_item = function(_, it)
    if tab ~= "apps" or it.home or it.id == gx.package.id then return end
    ui.confirm{ title = trf("Stop %s?", it.name), ok = tr("Stop"), text = tr("It closes now. Anything it was doing in the background stops until you open it again."),
      on_ok = function()
        local ok, err = gx.system.stop(it.id)
        if not ok then ui.toast(tostring(err), 3000) end
        ui.after(900, function() list:set_items(items_for(tab)); list:draw(); ui.request_refresh("text") end)
      end }
  end })

local function update(kind)
  local values = card_values()
  local changed = false
  for i, c in ipairs(cards) do
    local v = values[i]
    if not c.values or c.values[2] ~= v[2] or c.values[3] ~= v[3] then
      c.values = v
      c:draw()
      changed = true
    end
  end
  if tab ~= "hw" then
    list:set_items(items_for(tab))
    list:draw()
    changed = true
  end
  if changed then ui.request_refresh(kind or "text") end
end

update()
ui.every(2000, function() if ui.top_overlay() == nil then update() end end)

ui.run{
  root = root,
  on_battery = function() update() end,
  on_wifi = function(ev) ui.wifi_event(ev.what); update() end,
  on_resume = function() update("full") end,
}

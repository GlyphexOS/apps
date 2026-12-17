--[[
KDE Connect - a GlyphexOS app.

Makes the reader a KDE Connect device, so KDE Connect (Linux, Windows,
macOS) or GSConnect (GNOME) on a computer in the same Wi-Fi lists it. Only
two things are done, and done well:

  clipboard   what you copy on the computer is on the reader's clipboard
              (paste it into any text field: the Paste button above the
              keyboard), and what you copy on the reader goes to the
              computer. Texts and links sent with "Share" land there too.
  files       files sent from the computer land in Downloads (books go
              straight into the library, Books/Received); the reader sends
              files to the computer's Downloads folder.

The protocol, TLS and pairing are in lib/kdec.so (native/kdec.c). The app
starts with the reader (background = auto) and keeps the connection while
the reader is awake; opening it shows the computers and the transfers.
]]

local ui = require("ui")
local kdec = require("kdec")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 36
local BACKGROUND = (gx.package.arg or "") == "background"

local CONF = gx.package.config_dir .. "/settings.txt"
local conf = { name = tr("Kobo Clara HD") }
do
  local t = gx.fs.read(CONF)
  if t then for k, v in t:gmatch("([%w_]+)%s*=%s*([^\n]*)") do conf[k] = v end end
end
local function save_conf()
  gx.fs.mkdir(gx.package.config_dir)
  local lines = {}
  for k, v in pairs(conf) do lines[#lines + 1] = k .. " = " .. tostring(v) end
  gx.fs.write(CONF, table.concat(lines, "\n") .. "\n")
end

local announce_to = {}
for ip in (conf.announce_to or ""):gmatch("[%d%.]+") do announce_to[#announce_to + 1] = ip end
local ok, err = kdec.start{ dir = gx.package.data_dir, name = conf.name, announce_to = announce_to,
                            auto_accept = conf.auto_accept == "yes" }
if not ok then gx.log("KDE Connect could not start: " .. tostring(err)) end

-- ---------------------------------------------------------------- drawing helpers

local function pill(x, y, w, h, label, filled, f)
  f = f or ui.font(26, true)
  S.rrect(x, y, w, h, h // 2, filled and ui.BLACK or ui.WHITE)
  if not filled then S.rrect_outline(x, y, w, h, h // 2, 3, ui.BLACK) end
  S.text_ellipsis(x + math.max(10, (w - f:width(label)) // 2), y + (h - f:height()) // 2, label, f, w - 20,
                  filled and ui.WHITE or ui.BLACK)
  return { x = x, y = y, w = w, h = h }
end

local function hit(r, x, y) return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

local function pct(t)
  if not t.size or t.size <= 0 then return "" end
  return string.format("%d %%", math.floor(t.done * 100 / t.size))
end

-- ---------------------------------------------------------------- the screen

local Screen = ui.class(ui.View)
local root
local st = kdec.status()

local function device_state(d)
  if d.pair == "incoming" then return tr("Wants to pair with this reader") end
  if d.pair == "requested" then return tr("Waiting: accept the request on the computer") end
  if d.paired then
    if d.connected then return trf("Paired · connected%s", (d.ip and (" · " .. d.ip) or "")) end
    return tr("Paired · not reachable now (same Wi-Fi? KDE Connect running?)")
  end
  if d.connected then return tr("Found in your network · not paired") end
  if d.connecting then return tr("Connecting…") end
  return tr("Seen in your network")
end

function Screen:draw_self()
  st = kdec.status()
  self.hits = {}
  local hits = self.hits
  S.fill(0, 0, W, H, ui.WHITE)
  -- header
  local ft = ui.font(40, true)
  S.text(M, 26, tr("KDE Connect"), ft)
  local wifi = gx.wifi.status()
  local line
  if not st.running then line = trf("Not running: %s", (st.error or tr("unknown error")))
  elseif not wifi.connected then line = tr("Wi-Fi is off or not connected: computers can only find the reader on Wi-Fi.")
  else line = trf("Visible as “%s” in KDE Connect%s", st.name, (st.ip and (" · " .. st.ip) or "")) end
  local fs = ui.font(24)
  S.text_wrap(M, 86, line, fs, W - 2 * M, 2, 4, ui.DARK)
  local y = 152
  hits.rename = pill(M, y, 220, 72, tr("Rename"))
  hits.search = pill(M + 240, y, 260, 72, tr("Search again"))
  hits.clip = pill(W - M - 260, y, 260, 72, tr("Clipboard…"))
  y = y + 100
  S.fill(M, y, W - 2 * M, 2, ui.BLACK)
  y = y + 18
  S.text(M, y, tr("Devices"), ui.font(30, true))
  y = y + 56
  local devs = st.devices or {}
  table.sort(devs, function(a, b)
    if a.paired ~= b.paired then return a.paired end
    if a.connected ~= b.connected then return a.connected end
    return a.name < b.name
  end)
  if #devs == 0 then
    y = y + 8 + 4 + S.text_wrap(M, y + 8, trf("No computer found yet.\n\nInstall KDE Connect on your computer (Linux: the kdeconnect package; Windows and macOS: kdeconnect.kde.org; GNOME: the GSConnect extension) and keep it in the same Wi-Fi as the reader. The reader then appears in its list of devices as “%s”: pair it from there or from here.", (st.name or "")),
      ui.font(26), W - 2 * M, 9, 6, ui.DARK) * 36
  end
  hits.devices = {}
  for _, d in ipairs(devs) do
    if y > H - 420 then break end
    local rh = 150
    S.rrect_outline(M, y, W - 2 * M, rh - 16, 18, 3, ui.BLACK)
    local fn = ui.font(32, true)
    S.text_ellipsis(M + 28, y + 20, d.name .. (d.type ~= "" and ("  (" .. d.type .. ")") or ""), fn, W - 2 * M - 420)
    S.text_ellipsis(M + 28, y + 70, device_state(d), ui.font(24), W - 2 * M - 400, ui.DARK)
    local bx, by, bw, bh = W - M - 28, y + 32, 170, 70
    local h = { dev = d }
    if d.pair == "incoming" then
      h.accept = pill(bx - bw, by, bw, bh, tr("Accept"), true)
      h.decline = pill(bx - 2 * bw - 16, by, bw, bh, tr("Decline"))
    elseif d.paired and d.connected then
      h.send = pill(bx - bw - 20, by, bw + 20, bh, tr("Send file"), true)
      h.more = pill(bx - 2 * bw - 36, by, bw - 20, bh, tr("More"))
    elseif d.paired then
      h.more = pill(bx - bw, by, bw, bh, tr("More"))
    elseif d.connected and d.pair ~= "requested" then
      h.pair = pill(bx - bw, by, bw, bh, tr("Pair"), true)
    end
    h.row = { x = M, y = y, w = W - 2 * M, h = rh - 16 }
    hits.devices[#hits.devices + 1] = h
    y = y + rh
  end
  -- transfers
  local xs = st.transfers or {}
  if #xs > 0 and y < H - 200 then
    y = y + 8
    S.fill(M, y, W - 2 * M, 2, ui.BLACK)
    y = y + 18
    S.text(M, y, tr("Files"), ui.font(30, true))
    y = y + 54
    hits.xfers = {}
    for _, t in ipairs(xs) do
      if y > H - 110 then break end
      local what = t.incoming and (trf("from %s", t.device)) or (trf("to %s", t.device))
      local state = t.state == "running" and pct(t) or t.state == "done" and (t.incoming and "received" or "sent")
                    or (trf("failed: %s", (t.error or "?")))
      S.text_ellipsis(M, y, t.name, ui.font(28, true), W - 2 * M - 200)
      S.text_ellipsis(M, y + 40, what .. " · " .. ui.size_text(t.size) .. " · " .. state, ui.font(22), W - 2 * M, ui.DARK)
      if t.state == "running" and t.size > 0 then
        S.rrect_outline(W - M - 180, y + 6, 180, 24, 12, 2, ui.BLACK)
        S.rrect(W - M - 180, y + 6, math.max(24, 180 * t.done // t.size), 24, 12, ui.BLACK)
      end
      hits.xfers[#hits.xfers + 1] = { x = M, y = y, w = W - 2 * M, h = 84, t = t }
      y = y + 92
    end
  end
end

local function redraw(kind)
  if BACKGROUND or not root then return end
  root:draw()
  ui.request_refresh(kind or "text")
end

-- E Ink: many events arrive during a transfer; redraw at most every 1.5 s
local pending
local function redraw_soon()
  if pending or BACKGROUND then return end
  pending = ui.after(1500, function() pending = nil; redraw("text") end)
end

-- ---------------------------------------------------------------- actions

local function pairing_dialog(d)
  ui.dialog{ title = trf("Pair with %s?", d.name),
    text = tr("The computer can then send files and its clipboard to this reader, and gets what you copy here. Only accept if you asked for it on that computer."),
    buttons = {
      { label = tr("Decline"), on_tap = function() kdec.reject(d.id); redraw() end },
      { label = tr("Accept"), style = "filled", on_tap = function()
          local ok2, e = kdec.accept(d.id)
          ui.toast(ok2 and (trf("Paired with %s", d.name)) or tostring(e), 2500)
          redraw()
        end },
    } }
end

local function send_file(d)
  root.sending_to = d.id
  local ok2, e = gx.files.pick{ title = trf("Send to %s", d.name), multiple = true }
  if not ok2 then ui.toast(tostring(e or tr("No file manager")), 3000) end
end

local function more_menu(d, anchor)
  local items = {}
  if d.connected then
    items[#items + 1] = { label = tr("Send the clipboard"), sub = tr("What you copied last on the reader"), fn = function()
      local ok2, e = kdec.send_clipboard(d.id); ui.toast(ok2 and tr("Sent") or tostring(e), 1500) end }
    items[#items + 1] = { label = tr("Ping"), sub = tr("A notification on the computer"), fn = function()
      local ok2, e = kdec.ping(d.id); ui.toast(ok2 and tr("Pinged") or tostring(e), 1500) end }
  end
  items[#items + 1] = { label = tr("Unpair"), sub = tr("Forget this computer"), fn = function()
    ui.confirm{ title = trf("Unpair %s?", d.name), text = tr("It can no longer send anything until you pair again."),
      ok = tr("Unpair"), on_ok = function() kdec.unpair(d.id); redraw() end }
  end }
  ui.menu{ title = d.name, items = items, anchor = anchor }
end

function Screen:on_tap(x, y)
  local h = self.hits or {}
  if hit(h.rename, x, y) then
    ui.ask_text{ title = tr("Name of this reader"), text = st.name, max_len = 32, allow_empty = false,
      hint = tr("How the reader appears in KDE Connect on your computers."),
      on_done = function(t)
        conf.name = kdec.set_name(t)
        save_conf()
        redraw()
      end }
    return
  end
  if hit(h.search, x, y) then
    kdec.announce()
    ui.toast(tr("Looking for computers…"), 1500)
    ui.after(2500, function() redraw() end)
    return
  end
  if hit(h.clip, x, y) then
    ui.clipboard_picker{ title = tr("Clipboard"), on_pick = function(t) gx.clipboard.set(t); ui.toast(tr("Copied"), 1500) end }
    return
  end
  for _, d in ipairs(h.devices or {}) do
    if hit(d.accept, x, y) then local ok2, e = kdec.accept(d.dev.id); ui.toast(ok2 and tr("Paired") or tostring(e), 2000); redraw(); return end
    if hit(d.decline, x, y) then kdec.reject(d.dev.id); redraw(); return end
    if hit(d.pair, x, y) then
      local ok2, e = kdec.pair(d.dev.id)
      ui.toast(ok2 and tr("Accept the request on the computer") or tostring(e), 3000)
      redraw()
      return
    end
    if hit(d.send, x, y) then send_file(d.dev); return end
    if hit(d.more, x, y) then more_menu(d.dev, d.more); return end
    if hit(d.row, x, y) then
      if d.dev.pair == "incoming" then pairing_dialog(d.dev) end
      return
    end
  end
  for _, t in ipairs(h.xfers or {}) do
    if hit(t, x, y) then
      local x2 = t.t
      if x2.state == "done" and x2.incoming and x2.path ~= "" then ui.launch("org.glyphex.files", x2.path)
      elseif x2.state ~= "running" then kdec.forget(x2.id); redraw() end
      return
    end
  end
end

-- a pairing request from the notification: "pair:<device id>"
local function handle_arg(a)
  local id = (a or ""):match("^pair:(.+)$")
  if not id then return end
  for _, d in ipairs(kdec.status().devices or {}) do
    if d.id == id and d.pair == "incoming" then pairing_dialog(d) return end
  end
  ui.toast(tr("The pairing request has expired: pair again from the computer"), 3500)
end

if not BACKGROUND then
  root = Screen{ x = 0, y = 0, w = W, h = H }
  ui.set_root(root)
  handle_arg(gx.package.arg)
end

ui.run{
  on_async = function(ev)
    if not (ev.key or ""):match("^kdeconnect:") then return end
    local what = ev.key:sub(12)
    if what == "pair_request" and not BACKGROUND then
      for _, d in ipairs(kdec.status().devices or {}) do if d.pair == "incoming" then pairing_dialog(d) break end end
    end
    if what == "progress" then redraw_soon() else redraw() end
  end,
  on_wifi = function() kdec.announce(); redraw_soon() end,
  on_wake = function() kdec.announce() end,
  on_resume = function(ev)
    local r = ev and ev.result or ""
    if BACKGROUND and r:match("^launch:") then
      BACKGROUND = false
      root = Screen{ x = 0, y = 0, w = W, h = H }
      ui.set_root(root)
    end
    if r:match("^launch:") then handle_arg(r:sub(8)) end
    if r == "files:picked" and root and root.sending_to then
      local picked = gx.files.result() or {}
      local n = 0
      for _, path in ipairs(picked) do
        local id, e = kdec.send_file(root.sending_to, path)
        if id then n = n + 1 else ui.toast(tostring(e), 3000) end
      end
      root.sending_to = nil
      if n > 0 then ui.toast(n == 1 and tr("Sending…") or (trf("Sending %s files…", n)), 2000) end
    end
    redraw()
  end,
}

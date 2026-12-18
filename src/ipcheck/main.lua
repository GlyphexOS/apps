--[[
IP Check - which addresses the reader has, and which one others see.

  On your network   Wi-Fi name, signal, the reader's address, router, name server, MAC
  On the internet   the public address with country, place and provider (ipinfo.io,
                    ifconfig.co when that does not answer), and how long the answer took
  VPN               on or off, its server, the address inside the tunnel, and which
                    apps go through it (IP Check itself and Downloads)
  Torrents          what a torrent tracker sees: at once from this app (ipleak.net's
                    tracker), or for real with the Downloads app and a magnet link that
                    only reports addresses (it downloads nothing)

Only these three services are asked, and only when the user opens the app or
taps a button. Nothing is kept but the last torrent test's code (to keep
asking ipleak.net after Downloads ran it). Tap a value to copy it.
]]

local ui = require("ui")
local http = require("http")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40
local DOWNLOADS = "org.glyphex.downloads"

local state = { public = nil, public_err = nil, public_ms = nil, checking = false,
                torrent_self = nil, torrent_err = nil, torrent_seen = nil, hash = gx.fs.read("torrent-hash.txt") }

local home, list, build_items
local poll_timer, polls = nil, 0
local function refresh_list() if list then list:set_items(build_items()); home:redraw("text") end end

-- ---------------------------------------------------------------- checks

local function check_public()
  if not gx.net.online() then state.public, state.public_err = nil, tr("Not connected to the internet"); refresh_list() return end
  state.checking = true
  state.public_err = nil
  refresh_list()
  local t0 = gx.uptime()
  http.json("https://ipinfo.io/json", { retry = 1 }, function(v, err)
    if type(v) == "table" and v.ip then
      state.public = { ip = v.ip, city = v.city, region = v.region, country = v.country, org = v.org, host = v.hostname, source = "ipinfo.io" }
      state.public_ms = gx.uptime() - t0
      state.checking = false
      refresh_list()
      return
    end
    -- the second source
    http.json("https://ifconfig.co/json", { retry = 1 }, function(v2, err2)
      state.checking = false
      if type(v2) == "table" and v2.ip then
        state.public = { ip = v2.ip, city = v2.city, region = v2.region_name, country = v2.country, org = v2.asn_org, host = v2.hostname, source = "ifconfig.co" }
        state.public_ms = gx.uptime() - t0
      else
        state.public_err = tostring(err2 or err or tr("no answer"))
      end
      refresh_list()
    end)
  end)
end

local function new_hash()
  local h = {}
  for i = 1, 40 do h[i] = string.format("%x", math.random(0, 15)) end
  return table.concat(h)
end

-- the tracker itself says which address it saw (its "warning message")
local function torrent_self()
  if not gx.net.online() then ui.toast(tr("Connect to Wi-Fi first"), 2500) return end
  local h = new_hash()
  local ih = h:gsub("..", "%%%0")
  local url = "https://ipleak.net/announce.php?h=" .. h .. "&info_hash=" .. ih ..
              "&peer_id=-GX0100-" .. h:sub(1, 12) .. "&port=6881&uploaded=0&downloaded=0&left=0&compact=1&event=started"
  state.torrent_self, state.torrent_err = nil, nil
  ui.toast(tr("Asking the test tracker…"), 2000)
  http.get(url, { retry = 1 }, function(body, err)
    local ip = body and body:match("Detected IP:([%x%.:]+)")
    if ip then state.torrent_self = ip else state.torrent_err = tostring(err or tr("the tracker gave no address")) end
    refresh_list()
  end)
end

local function poll_seen()
  if not state.hash then return end
  http.get("https://ipleak.net/?thash=" .. state.hash .. "&details=0", function(body)
    if body then
      local seen = {}
      for ip, port in body:gmatch("IP:%s*<a[^>]*>([%x%.:]+)</a>,%s*Port:%s*<b>(%d+)</b>") do seen[#seen + 1] = { ip = ip, port = port } end
      if #seen > 0 then state.torrent_seen = seen; refresh_list() end
    end
  end)
end

local function start_polling()
  if poll_timer then ui.cancel(poll_timer) end
  polls = 0
  poll_seen()
  poll_timer = ui.every(10000, function()
    polls = polls + 1
    if polls > 18 or (state.torrent_seen and polls > 3) then ui.cancel(poll_timer); poll_timer = nil return end
    poll_seen()
  end)
end

-- for real: the Downloads app gets a magnet link whose tracker only notes the address
local function torrent_with_downloads()
  if not gx.packages.get(DOWNLOADS) then
    ui.dialog{ title = tr("Downloads is not installed"), text = tr("The real test uses the Downloads app (from the App Store). The quick test works without it."),
      buttons = { { label = tr("OK") } } }
    return
  end
  ui.dialog{ title = tr("Test with Downloads?"),
    text = tr("Downloads gets a magnet link from ipleak.net that downloads nothing: its tracker only notes the address your torrents show to others. Come back here after a minute; the result appears below. Remove the entry “ipleak.net torrent detection” in Downloads afterwards."),
    buttons = { { label = tr("Cancel") }, { label = tr("Start the test"), on_tap = function()
      state.hash = new_hash()
      state.torrent_seen = nil
      gx.fs.write("torrent-hash.txt", state.hash)
      local magnet = "magnet:?xt=urn:btih:" .. state.hash .. "&tr=https://ipleak.net/announce.php%3Fh%3D" .. state.hash ..
                     "&dn=ipleak.net+torrent+detection"
      local ok, err = gx.packages.launch(DOWNLOADS, "add:" .. magnet)
      if not ok then ui.toast(tostring(err), 3000) return end
      start_polling()
    end } } }
end

-- ---------------------------------------------------------------- the list

local function yes_no(b) return b and tr("Yes") or tr("No") end

local function vpn_apps()
  local l = tostring(gx.settings.get("vpn.apps") or "")
  local on = {}
  for id in l:gmatch("[^,]+") do on[id] = true end
  return on
end

build_items = function()
  local items = {}
  local function head(t) items[#items + 1] = { head = t } end
  local function row(k, v, sub) items[#items + 1] = { k = k, v = v or "–", sub = sub } end
  local w = gx.wifi.status()

  head(tr("On your network"))
  if w.connected then
    row(tr("Wi-Fi"), w.ssid, trf("signal %d%%, channel %d", w.signal or 0, w.channel or 0))
    row(tr("This reader's address"), w.ip)
    row(tr("Router"), w.gateway)
    row(tr("Name server (DNS)"), w.dns)
    row(tr("MAC address"), w.mac)
    if w.connected_s then row(tr("Connected for"), ui.duration_text(w.connected_s)) end
  else
    row(tr("Wi-Fi"), w.enabled and tr("Not connected") or tr("Off"))
  end

  head(tr("On the internet"))
  if state.checking then row(tr("Public address"), tr("Asking…"))
  elseif state.public then
    local p = state.public
    row(tr("Public address"), p.ip, trf("as seen by %s, answer in %d ms", p.source, state.public_ms or 0))
    local place = {}
    for _, x in ipairs({ p.city, p.region, p.country }) do if x and x ~= "" then place[#place + 1] = x end end
    row(tr("Place"), table.concat(place, ", "))
    if p.org then row(tr("Provider"), (tostring(p.org):gsub("^AS%d+%s*", ""))) end
    if p.host then row(tr("Host name"), p.host) end
  else
    row(tr("Public address"), state.public_err or tr("Not checked yet"))
  end

  head(tr("VPN"))
  local v = gx.vpn and gx.vpn.status() or { state = "off" }
  local on = vpn_apps()
  local mode = gx.settings.get("vpn.mode") or "off"
  local VPN_STATE = { off = tr("Off"), connecting = tr("Connecting…"), connected = tr("Connected"), failed = tr("Not connected") }
  row(tr("Status"), VPN_STATE[v.state] or v.state, v.state == "failed" and v.error or nil)
  if v.state == "connected" then
    row(tr("Server"), v.endpoint)
    row(tr("Address in the tunnel"), v.ip)
  end
  if mode == "all" then row(tr("What goes through it"), tr("Everything"))
  elseif mode == "apps" then
    row(tr("IP Check goes through it"), yes_no(v.here), not v.here and tr("Add IP Check in Settings > Wi-Fi & FTP > VPN to see the VPN's address here") or nil)
    row(tr("Downloads goes through it"), yes_no(on[DOWNLOADS] == true))
  else row(tr("What goes through it"), tr("Nothing")) end

  head(tr("What torrent peers see"))
  if state.torrent_self then
    local same = state.public and state.public.ip == state.torrent_self
    row(tr("Tracker sees (this app)"), state.torrent_self, same and tr("the same as your public address") or nil)
  elseif state.torrent_err then
    row(tr("Tracker sees (this app)"), state.torrent_err)
  end
  if state.torrent_seen then
    for _, s in ipairs(state.torrent_seen) do
      local same = state.public and state.public.ip == s.ip
      row(tr("Tracker sees (Downloads)"), s.ip, same and tr("your real address: torrents are not hidden") or trf("port %s", s.port))
    end
  elseif state.hash and poll_timer then
    row(tr("Tracker sees (Downloads)"), tr("Waiting for Downloads…"), tr("Checked every 10 seconds"))
  end
  return items
end

-- ---------------------------------------------------------------- screen

home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
home:add(ui.Header{ title = tr("IP Check"), back = false, actions = {
  { icon = "refresh", fn = function() check_public(); refresh_list() end },
  { icon = "info", fn = function()
      ui.dialog{ title = tr("IP Check"), buttons = { { label = tr("Close") } },
        text = tr("Shows which addresses the reader has and which one the internet sees. Asks ipinfo.io (or ifconfig.co) for your public address and ipleak.net for the torrent test, only when you open the app or tap a button. Not affiliated with these services.") }
    end } } })

local BAR = 124
list = home:add(ui.Pager{ x = 0, y = 112, w = W, h = H - 112 - BAR, item_h = 92, items = {},
  draw_item = function(_, it, x, y, w, h)
    S.fill(x, y, w, h, ui.WHITE)
    if it.head then
      local f = ui.font(24, true)
      S.text(M, y + h - f:height() - 12, it.head, f, ui.DARK)
      S.fill(M, y + h - 4, w - 2 * M, 2, ui.BLACK)
    else
      local fk, fv, fs = ui.font(24), ui.font(30, true), ui.font(20)
      S.text_ellipsis(M, y + 10, it.k, fk, w - 2 * M, ui.DARK)
      local vw = math.min(fv:width(it.v), w - 2 * M)
      S.text_ellipsis(M, y + 14 + fk:height(), it.v, fv, w - 2 * M)
      if it.sub then
        local sx = M + vw + 24
        if sx < w - M - 120 then S.text_ellipsis(sx, y + 22 + fk:height(), it.sub, fs, w - M - sx, ui.DARK)
        else S.text_ellipsis(M + fk:width(it.k) + 24, y + 14, it.sub, fs, w - 2 * M - fk:width(it.k) - 24, ui.DARK) end
      end
      S.fill(M, y + h - 1, w - 2 * M, 1, ui.LIGHT)
    end
  end,
  on_item = function(_, it)
    if it.v and it.v ~= "–" and gx.clipboard then
      gx.clipboard.set(it.v)
      ui.toast(trf("Copied: %s", it.v), 1500)
    end
  end })

-- the two torrent tests, always at the bottom
local bw = (W - 2 * M - 24) // 2
local b1 = home:add(ui.Button{ x = M, y = H - BAR + 18, w = bw, h = 88, label = tr("Quick torrent test"), style = "filled", font = ui.font(26, true) })
b1.on_tap = torrent_self
local b2 = home:add(ui.Button{ x = M + bw + 24, y = H - BAR + 18, w = bw, h = 88, label = tr("Test with Downloads"), font = ui.font(26, true) })
b2.on_tap = torrent_with_downloads

math.randomseed(gx.uptime() + (gx.time.now() or 0))
list:set_items(build_items())
check_public()
if state.hash then start_polling() end

ui.run{
  root = home,
  on_wifi = function(ev)
    ui.wifi_event(ev.what)
    local w = gx.wifi.status()
    if w.connected and not state.public and not state.checking then check_public() end
    refresh_list()
  end,
  on_resume = function() refresh_list(); if state.hash and not poll_timer and not state.torrent_seen then start_polling() end end,
  on_setting = function(ev) if tostring(ev.key or ""):match("^vpn") then refresh_list() end end,
}

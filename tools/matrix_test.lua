-- Matrix: verification and the sync loop (the real client.lua and verify.lua with a fake server,
-- clock and timers). Run from the repository: lua tools/matrix_test.lua
local SRC = "src/matrix/"
package.path = SRC .. "?.lua"
local now, up, timers, tid, logs = 1800000000, 1000, {}, 0, {}
gx = { time = { now = function() return now end }, uptime = function() return up end, log = function(s) logs[#logs + 1] = s end,
       fs = { read = function() end, write = function() end, remove = function() end }, notify = { send = function() end } }
local n = 0
package.loaded.matrix = { b64 = function() n = n + 1; return "id" .. n end, random = function() return "" end, sas_new = function() return { pubkey = function() return "k" end } end,
  json = function() end, tojson = function() return "{}" end, sha256 = function() return "" end }
package.loaded.ui = { after = function(ms, f) tid = tid + 1; timers[tid] = { due = up + ms, f = f }; return tid end,
  every = function(ms, f) tid = tid + 1; timers[tid] = { due = up + ms, f = f, rep = ms }; return tid end, cancel = function(i) if i then timers[i] = nil end end }
local function run(ms)
  local stop = up + ms
  while true do
    local bi, b
    for i, x in pairs(timers) do if x.due <= stop and (not b or x.due < b.due) then bi, b = i, x end end
    if not b then break end
    now = now + (b.due - up) // 1000; up = math.max(up, b.due)
    if b.rep then b.due = b.due + b.rep else timers[bi] = nil end
    b.f()
  end
  up = stop
end
local sent, good, bad = {}, 0, 0
local function check(c, what) if c then good = good + 1 else bad = bad + 1; print("FAIL " .. what) end end
package.loaded.crypto = { log = function(...) logs[#logs + 1] = table.concat({ ... }, " ") end, device_list = function() return { { id = "PHONE" } } end,
  send_to_devices = function(t, m) sent[#sent + 1] = t end, init = function() end, upload_keys = function() end, query = function() end,
  on_sync = function(r) if r.boom then error("boom") end end, forget_requests = function() end }
local syncs = {}
package.loaded.api = { token = "t", hs = "h", urlencode = function(s) return s end, pending = {},
  call = function(m, p, b, cb) if p:find("/sync") then syncs[#syncs + 1] = { cb = cb, live = true }; return #syncs end
    if p:find("/filter") then cb(true, { filter_id = "1" }) end return -1 end,
  cancel = function(i) if syncs[i] then syncs[i].live = false end end }

-- 1. verification: an unanswered request must not block later ones
local V = require("verify"); V.init("@me", "KOBO")
V.start(); check(V.state == "requested" and V.active(), "requested")
now = now + 700
check(not V.active() and V.state == nil, "an unanswered request runs out")
V.start(); local k = #sent
V.start(); check(sent[k + 1] == "m.key.verification.cancel" and sent[k + 2] == "m.key.verification.request", "asking again replaces the old request")
V.on_event("m.key.verification.ready", { transaction_id = "id" .. n, from_device = "PHONE" }, "@me"); check(V.state == "started", "started")
V.on_event("m.key.verification.request", { transaction_id = "x", from_device = "PHONE", timestamp = now * 1000 }, "@me"); check(V.state == "started", "busy: ignored")
now = now + 700
V.on_event("m.key.verification.request", { transaction_id = "y", from_device = "PHONE", timestamp = now * 1000 }, "@me"); check(V.state == "incoming", "a stale one no longer blocks incoming requests")

-- 2. the sync loop
local K = require("client"); local store = require("store")
K.me = "@me"; store.session.token = "t"; store.session.next_batch = "s1"; store.session.settings = {}
local function live() local c = 0; for _, x in ipairs(syncs) do if x.live then c = c + 1 end end return c end
local function answer(ok, data) local x = syncs[#syncs]; x.live = false; x.cb(ok, data) end
K.start(); check(live() == 1, "one sync")
answer(true, { next_batch = "s2", boom = true }); check(live() == 1 and store.session.next_batch == "s2", "an error in an answer does not stop it")
K.reconnect("test"); check(live() == 1, "reconnect: still exactly one")
run(140000); local a = #syncs; check(live() == 1, "waiting")
run(130000); check(#syncs > a and live() == 1, "no answer: started again")
answer(false, "offline"); check(live() == 0, "offline: waits"); run(2100); check(live() == 1, "tries again")
for _ = 1, 8 do answer(false, "offline"); run(125000) end
local b = #syncs; run(1000); check(live() == 1, "in flight after a long time offline")
run(70000); check(#syncs == b, "the watchdog leaves a fresh request alone")
K.reconnect("Wi-Fi"); answer(true, { next_batch = "s3" }); check(live() == 1, "back")
print(good .. " ok, " .. bad .. " failed"); os.exit(bad == 0)

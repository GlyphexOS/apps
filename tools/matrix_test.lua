-- Matrix: verification and the sync loop (the real client.lua and verify.lua with a fake server,
-- clock and timers). Run from the repository: lua tools/matrix_test.lua
local SRC = "src/matrix/"
package.path = SRC .. "?.lua"
local now, up, timers, tid, logs = 1800000000, 1000, {}, 0, {}
gx = { time = { now = function() return now end }, uptime = function() return up end, log = function(s) logs[#logs + 1] = s end,
       fs = { read = function() end, write = function() end, remove = function() end }, notify = { send = function() end } }
tr, trf, trn = function(s) return s end, string.format, function(a, b, n) return string.format(n == 1 and a or b, n) end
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
  on_sync = function(r) if r.boom then error("boom") end end, forget_requests = function() end, is_verified = function() return false end, retry_secrets = function() end, reset = function() end,
  decrypt_event = function() return nil, "missing_key" end, request_key = function() end, wait_for_key = function() end }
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

-- 3. a chat: history, edits, reactions, deletions
local calls = {}
local fake = package.loaded.api
local plain = fake.call
fake.call = function(m, p, b, cb, o) if p:find("/rooms/") then calls[#calls + 1] = { m = m, p = p, cb = cb, o = o } return -2 end return plain(m, p, b, cb, o) end
local function msg(id, body, extra) local e = { event_id = id, sender = "@bob", origin_server_ts = 1000 * tonumber(id:match("%d+")), type = "m.room.message", content = { msgtype = "m.text", body = body } }; for k, v in pairs(extra or {}) do e[k] = v end return e end
local function sync(events, more) answer(true, { next_batch = "s", rooms = { join = { ["!r"] = { timeline = { events = events, limited = more and more.limited, prev_batch = more and more.prev } } } } }) end
sync({ { event_id = "$1", type = "m.room.name", state_key = "", sender = "@bob", content = { name = "Now" } }, msg("$10", "ten"), msg("$11", "eleven") }, { limited = true, prev = "p1" })
local R = K.rooms["!r"]
check(R.name == "Now" and #R.timeline == 3, "a room with its messages")
K.load_older("!r"); calls[#calls].cb(true, { ["end"] = "p2", chunk = {
  { event_id = "$91", sender = "@eve", origin_server_ts = 9100, type = "m.reaction", content = { ["m.relates_to"] = { event_id = "$8", key = "+" } } },
  msg("$9", "* eight!", { content = { msgtype = "m.text", body = "* eight!", ["m.new_content"] = { msgtype = "m.text", body = "eight!" }, ["m.relates_to"] = { rel_type = "m.replace", event_id = "$8" } } }),
  { event_id = "$85", type = "m.room.name", state_key = "", sender = "@bob", origin_server_ts = 8500, content = { name = "Before" } },
  msg("$8", "eight") } })
K.room_name(R)
check(R.name == "Now", "history does not bring back the old name")
local eight; for _, x in ipairs(R.timeline) do if x.id == "$8" then eight = x end end
check(eight and eight.body == "eight!" and eight.edited, "an edit met before its message")
check(eight.reactions and eight.reactions["+"] == 1, "a reaction met before its message")
sync({ { event_id = "$91", sender = "@eve", type = "m.reaction", content = { ["m.relates_to"] = { event_id = "$8", key = "+" } } } })
check(eight.reactions["+"] == 1, "the same reaction counts once")
sync({ { event_id = "$92", type = "m.room.redaction", sender = "@eve", redacts = "$91", content = {} } })
check(eight.reactions == nil, "a reaction taken back")
sync({ { event_id = "$93", type = "m.room.redaction", sender = "@bob", redacts = "$11", content = {} } })
local eleven; for _, x in ipairs(R.timeline) do if x.id == "$11" then eleven = x end end
check(eleven.kind == "redacted" and not eleven.content.body, "a message deleted by somebody")
K.visible_room = "!r"
for p = 1, 8 do local c = {}; for i = 1, 30 do c[i] = msg("$" .. (100000 - p * 100 - i), "x") end K.load_older("!r"); calls[#calls].cb(true, { ["end"] = "q" .. p, chunk = c }) end
check(#R.timeline > 240, "scrolling back far keeps what was loaded (" .. #R.timeline .. ")")
K.visible_room = nil; sync({ msg("$200000", "new") }); check(#R.timeline == 150 and R.trimmed, "afterwards the oldest go")
K.load_older("!r"); check(calls[#calls].p:find("/context/"), "and their place is asked for again")
calls[#calls].cb(true, { start = "c1", events_before = {} }); check(calls[#calls].p:find("/messages") and calls[#calls].o.query.from == "c1", "from where the list was cut")

-- 4. the device list: a change that comes while an answer is on its way
package.loaded.crypto, package.loaded.store = nil, { crypto = {}, save = function() end, pickle_key = function() return "k" end }
local mx, asked, sig = package.loaded.matrix, {}, {}
mx.array = function(t) return t end
mx.account_new = function() return { identity_keys = function() return { curve25519 = "c", ed25519 = "e" } end, pickle = function() return "p" end, sign = function() return "s" end, max_one_time_keys = function() return 100 end } end
mx.ed25519_verify = function(pub, _, s) return s == pub end
fake.call = function(_, p, b, cb) if p:find("/keys/query") then asked[#asked + 1] = cb end end
local C = require("crypto"); C.init("@me", "KOBO"); package.loaded.store.crypto.uploaded = true
local function keys(signed) return { master_keys = { ["@me"] = { keys = { ["ed25519:M"] = "M" } } }, self_signing_keys = { ["@me"] = { keys = { ["ed25519:S"] = "S" }, signatures = { ["@me"] = { ["ed25519:M"] = "M" } } } },
  device_keys = { ["@me"] = { KOBO = { user_id = "@me", device_id = "KOBO", keys = { ["ed25519:KOBO"] = "e", ["curve25519:KOBO"] = "c" }, signatures = { ["@me"] = { ["ed25519:KOBO"] = "e", ["ed25519:S"] = signed and "S" or nil } } } } } } end
local told = 0; C.on_own_devices = function() told = told + 1 end
C.query({ "@me" }); C.on_sync({ device_lists = { changed = { "@me" } }, device_one_time_keys_count = { signed_curve25519 = 50 } })
check(#asked == 1, "one question at a time")
asked[1](true, keys(false)); check(not C.is_verified(), "the first answer is from before the signature")
check(#asked == 2, "so it is asked again"); asked[2](true, keys(true)); check(C.is_verified() and told >= 2 and #asked == 2, "verified, and the screens are told")
local ok_after = 0; C.query({ "@me" }, function() ok_after = ok_after + 1 end); C.query({ "@me" }, function() ok_after = ok_after + 1 end)
asked[3](true, keys(true)); asked[4](true, keys(true)); check(ok_after == 2, "everybody who asked is answered")
C.reset(); check(not C.is_verified(), "signed out: nothing is left")
print(good .. " ok, " .. bad .. " failed"); os.exit(bad == 0)

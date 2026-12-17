--[[
Matrix client: what is kept on the card (in the app's private data folder,
/home/reader/.local/share/org.glyphex.matrix):

  session.json   homeserver, user id, device id, access token, sync token,
                 settings
  crypto.json    the Olm account, Olm and Megolm sessions (each pickled =
                 encrypted with the pickle key), device lists, cross-signing
                 keys, verification state
  rooms.json     a cache of the room list and the last messages of each
                 room (so the app opens instantly; /sync fills in the rest)
  pickle.key     a random key that encrypts the pickles

Writes are atomic: the new file is complete under another name before the old
one goes, and a start that finds only the new one uses it. Changes of the keys
are written within a second (store.on_dirty): an Olm session that falls back
to an older state cannot read what was sent to it in between.
]]

local mx = require("matrix")
local store = {}

local function read_json(name)
  for _, n in ipairs({ name, name .. ".tmp" }) do            -- .tmp: stopped between removing and renaming
    local t = gx.fs.read(n)
    local v = t and t ~= "" and mx.json(t)
    if type(v) == "table" then
      if n ~= name then gx.log("store: " .. name .. " recovered from " .. n) end
      return v
    end
  end
end

local function write_json(name, value)
  local text = mx.tojson(value)
  gx.fs.write(name .. ".tmp", text)
  if gx.files and gx.files.rename then
    local full = "/home/reader/.local/share/org.glyphex.matrix/"
    gx.fs.remove(full .. name)
    gx.files.rename(full .. name .. ".tmp", full .. name)
  else
    gx.fs.write(name, text)
  end
end

function store.pickle_key()
  local k = gx.fs.read("pickle.key")
  if not k or #k < 32 then
    k = mx.b64(mx.random(32))
    gx.fs.write("pickle.key", k)
  end
  return k
end

store.session = read_json("session.json") or {}
store.crypto = read_json("crypto.json") or {}
store.rooms = read_json("rooms.json") or {}

local dirty = {}
store.on_dirty = nil             -- fn(): something waits to be written (main.lua starts a short timer)
function store.save(which, now)
  local first = not next(dirty)
  dirty[which] = true
  if now then store.flush() elseif first and store.on_dirty then store.on_dirty() end
end
function store.is_dirty() return next(dirty) ~= nil end

-- The keys first and the sync token last: stopped in between, the server sends the same
-- events again, instead of events being marked as seen whose keys were never written.
function store.flush()
  local d = dirty
  dirty = {}
  if d.crypto then write_json("crypto.json", store.crypto) end
  if d.rooms then write_json("rooms.json", store.rooms) end
  if d.session then write_json("session.json", store.session) end
end

function store.wipe()
  for _, n in ipairs({ "session.json", "crypto.json", "rooms.json", "pickle.key" }) do gx.fs.remove(n); gx.fs.remove(n .. ".tmp") end
  store.session, store.crypto, store.rooms = {}, {}, {}
  dirty = {}
end

return store

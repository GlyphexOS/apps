--[[
Hardcover: the API client (https://docs.hardcover.app/api/).

Sign-in uses the reader's own Hardcover app: every person creates a free
developer app at hardcover.app/account/developer-apps/new (type "Mobile,
desktop, or CLI", Device Authorization Grant on) and types its public
Client ID here once. GlyphexOS ships no shared app, so nobody shares anyone
else's API limits.
  * "Sign in with a code" (OAuth 2.0 Device Authorization Grant, RFC 8628):
    the reader shows a short code, you enter it at hardcover.app/link on a
    phone or computer and approve. No password or token is typed on the Kobo.
  * Or a personal access token (hardcover.app/account/api), typed in or read
    from the file "Hardcover token.txt" in your home folder (USB or FTP).
Tokens are kept in this app's data folder (your home folder: encrypted when
your home folder is). Signing out revokes them at Hardcover.

Every call is asynchronous (gx.net.request): H.query(q, vars, cb(data, err)).
401 refreshes an OAuth token once and retries; 429 and 503 retry later.
]]

local json = require("json")
local ui = require("ui")
local H = {}

local function today()
  local t = gx.time.localtime(gx.time.now())
  return t and string.format("%04d-%02d-%02d", t.year, t.month, t.day) or nil
end
H.today = today

-- The user's own application at hardcover.app (Developer apps). A client id
-- is public by design (RFC 8628: device clients have no secret); it is kept
-- in this app's data folder, which lives in the user's home.
H.DEV_APP_PAGE = "hardcover.app/account/developer-apps/new"
H.TOKEN_PAGE = "hardcover.app/account/api/keys/new"
H.CLIENT_FILE = (gx.paths and gx.paths.home or "/home/reader") .. "/Hardcover client id.txt"
H.SCOPE = "read:me:content read:library write:library read:catalog read:lists write:lists read:goals read:journal"

local GRAPHQL = "https://api.hardcover.app/v1/graphql"
local DEVICE = "https://api.hardcover.app/oauth2/device"
local TOKEN = "https://api.hardcover.app/oauth2/token"
local REVOKE = "https://api.hardcover.app/oauth2/revoke"
H.LINK_PAGE = "hardcover.app/link"
H.TOKEN_FILE = (gx.paths and gx.paths.home or "/home/reader") .. "/Hardcover token.txt"

local auth = {}             -- { kind = "oauth"|"pat", access, refresh, expires, user = {id, username, name} }
local pending = {}          -- request id -> callback(status table)
H.calls_today, H.last_error = 0, nil

local function load_auth()
  local t = gx.fs.read("auth.json")
  auth = t and json.decode(t) or {}
  if type(auth) ~= "table" then auth = {} end
end
local function save_auth() gx.fs.write("auth.json", json.encode(auth)) end
load_auth()

local function trim(t) return (tostring(t or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local client_id = trim(gx.fs.read("client_id.txt"))

function H.signed_in() return auth.access ~= nil and auth.access ~= "" end
function H.user() return auth.user end
function H.kind() return auth.kind end
function H.client_id() return client_id end
function H.can_device_sign_in() return client_id ~= "" end

--- A Client ID typed by the user, or one saved as "Hardcover client id.txt"
--- in the home folder when id is nil: true or false, reason
function H.set_client_id(id)
  local from_file = id == nil
  id = trim(id or gx.fs.read(H.CLIENT_FILE))
  if id == "" then
    return false, from_file and "No “Hardcover client id.txt” in your home folder." or "Type the Client ID of your Hardcover app."
  end
  if id:find("%s") or #id > 200 or not id:match("^[%w%-%._~]+$") then
    return false, "That does not look like a Client ID: copy the one shown under your app at hardcover.app/account/developer-apps."
  end
  client_id = id
  gx.fs.write("client_id.txt", id)
  if from_file then gx.fs.remove(H.CLIENT_FILE) end
  return true
end
function H.client_id_in_file() return gx.fs.stat(H.CLIENT_FILE) ~= nil end

local function urlenc(s)
  return (tostring(s):gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end
local function form(t)
  local out = {}
  for k, v in pairs(t) do out[#out + 1] = urlenc(k) .. "=" .. urlenc(v) end
  table.sort(out)
  return table.concat(out, "&")
end

-- one HTTP call; cb(status, body_table_or_nil, raw)
local function call(o, cb)
  local id, err = gx.net.request(o)
  if not id then cb(0, nil, err) return end
  pending[id] = cb
  H.calls_today = H.calls_today + 1
end

--- The app's event loop passes every "async" event here.
function H.on_async(ev)
  if ev.key ~= "net" then return false end
  local cb = pending[ev.id]
  if not cb then return false end
  local st = gx.net.status(ev.id)
  if not st or st.state == "running" then return true end
  pending[ev.id] = nil
  gx.net.forget(ev.id)
  local body = st.body and json.decode(st.body) or nil
  if st.state == "failed" then cb(0, nil, st.error ~= "" and st.error or "no connection")
  else cb(st.status, body, st.body) end
  return true
end

function H.busy() return next(pending) ~= nil end

-- ---------------------------------------------------------------- OAuth device sign-in

-- Hardcover's OAuth errors (RFC 6749 / 8628) in words a person can act on
local function oauth_error(b, raw)
  local e = b and b.error or ""
  if e == "invalid_client" then
    return "Hardcover does not know this Client ID. Check it under your app at hardcover.app/account/developer-apps, then tap “Change” to type it again."
  elseif e == "unauthorized_client" then
    return "Your Hardcover app does not allow sign-in with a code. Edit it at hardcover.app/account/developer-apps and turn on “Device Authorization Grant”."
  elseif e == "invalid_scope" then
    return "Your Hardcover app is missing permissions. Edit it at hardcover.app/account/developer-apps and tick: " .. H.SCOPE:gsub(" ", ", ") .. "."
  end
  return (b and (b.error_description or b.error)) or raw or "no answer"
end
H.oauth_error = oauth_error

--- Start: cb(info | nil, err); info = { user_code, verification_uri, verification_uri_complete, interval, expires_in, device_code }
function H.device_start(cb)
  if not H.can_device_sign_in() then cb(nil, "Type the Client ID of your Hardcover app first.") return end
  local cid = client_id
  call({ url = DEVICE, method = "POST", content_type = "application/x-www-form-urlencoded",
         body = form{ client_id = cid, scope = H.SCOPE } }, function(status, b, raw)
    if status == 200 and b and b.device_code then b.client_id = cid; cb(b) else cb(nil, oauth_error(b, raw)) end
  end)
end

local function took_tokens(b, cid)
  auth = { kind = "oauth", access = b.access_token, refresh = b.refresh_token, client_id = cid,
           expires = gx.time.now() + (tonumber(b.expires_in) or 3600) - 60 }
  save_auth()
end

--- Poll once: cb("ok" | "pending" | "slow_down" | "denied" | "expired" | "error", detail)
function H.device_poll(dev, cb)
  call({ url = TOKEN, method = "POST", content_type = "application/x-www-form-urlencoded",
         body = form{ grant_type = "urn:ietf:params:oauth:grant-type:device_code", device_code = dev.device_code,
                      client_id = dev.client_id } }, function(status, b, raw)
    if status == 200 and b and b.access_token then took_tokens(b, dev.client_id); cb("ok") return end
    local e = b and b.error or ""
    if e == "authorization_pending" then cb("pending")
    elseif e == "slow_down" then cb("slow_down")
    elseif e == "access_denied" then cb("denied")
    elseif e == "expired_token" then cb("expired")
    else cb("error", oauth_error(b, raw)) end
  end)
end

local refreshing
local function refresh(cb)
  if auth.kind ~= "oauth" or not auth.refresh then cb(false) return end
  if refreshing then refreshing[#refreshing + 1] = cb return end
  refreshing = { cb }
  call({ url = TOKEN, method = "POST", content_type = "application/x-www-form-urlencoded",
         body = form{ grant_type = "refresh_token", refresh_token = auth.refresh, client_id = auth.client_id or client_id } }, function(status, b)
    local ok = status == 200 and b and b.access_token
    if ok then
      local user = auth.user
      took_tokens(b, auth.client_id or client_id)
      auth.user = user
      save_auth()
    elseif status == 400 or status == 401 then
      -- the user revoked us at hardcover.app (Authorized apps): signed out
      auth = {}; save_auth()
    end
    local w = refreshing
    refreshing = nil
    for _, f in ipairs(w) do f(ok and true or false) end
  end)
end

-- ---------------------------------------------------------------- personal access token

--- Use a token typed in (a string) or, with nil, from the file: cb(ok, err)
function H.use_token(tok, cb)
  local from_file = tok == nil
  tok = trim(tok or gx.fs.read(H.TOKEN_FILE)):gsub("^[Bb]earer%s+", ""):gsub("%s+", "")
  if tok == "" then cb(false, from_file and "No “Hardcover token.txt” in your home folder." or "Type the token.") return end
  auth = { kind = "pat", access = tok }
  H.me(function(me, err)
    if not me then
      auth = {}; save_auth()
      local e = tostring(err):lower()
      cb(false, (e:find("401") or e:find("jwt") or e:find("invalid") or e:find("not accepted"))
        and "Hardcover did not accept this token. Make a new one at " .. H.TOKEN_PAGE .. "." or err)
      return
    end
    save_auth()
    if from_file then gx.fs.remove(H.TOKEN_FILE) end   -- do not leave the token lying in the home folder
    cb(true)
  end)
end

function H.sign_out(cb)
  local a = auth
  auth = {}
  save_auth()
  gx.fs.remove("auth.json")
  local cid = a.client_id or client_id
  if a.kind == "oauth" and a.refresh and cid ~= "" then
    call({ url = REVOKE, method = "POST", content_type = "application/x-www-form-urlencoded",
           body = form{ token = a.refresh, token_type_hint = "refresh_token", client_id = cid } },
         function() if cb then cb() end end)
  elseif cb then cb() end
end

-- ---------------------------------------------------------------- GraphQL

local function errmsg(status, b, raw)
  if b and b.errors then
    local e = b.errors[1]
    return type(e) == "table" and (e.message or json.encode(e)) or tostring(e)
  end
  if b and b.error then return b.error_description or b.message or b.error end
  if status == 0 then return raw or "no connection" end
  return "Hardcover answered " .. tostring(status)
end

--- query(q, vars, cb(data, err)); cb gets data = the "data" table
function H.query(q, vars, cb, retried)
  if not H.signed_in() then cb(nil, "not signed in") return end
  if auth.kind == "oauth" and auth.expires and gx.time.now() > auth.expires and not retried then
    refresh(function(ok)
      if ok then H.query(q, vars, cb, true) else cb(nil, "Hardcover signed this reader out: sign in again") end
    end)
    return
  end
  call({ url = GRAPHQL, method = "POST", content_type = "application/json",
         headers = { Authorization = "Bearer " .. auth.access },
         body = json.encode({ query = q, variables = vars or {} }) },
    function(status, b, raw)
      if status == 401 and not retried and auth.kind == "oauth" then
        refresh(function(ok) if ok then H.query(q, vars, cb, true) else cb(nil, "signed out by Hardcover") end end)
        return
      end
      if status == 401 then H.last_error = "The token was not accepted (expired or revoked)"; cb(nil, H.last_error) return end
      if (status == 429 or status == 503) and not retried then
        ui.after(15000, function() H.query(q, vars, cb, true) end)
        return
      end
      if status ~= 200 or not b or b.errors or not b.data then
        H.last_error = errmsg(status, b, raw)
        cb(nil, H.last_error)
        return
      end
      H.last_error = nil
      cb(b.data)
    end)
end

local function first(v)
  if type(v) == "table" and v[1] ~= nil then return v[1] end
  return v
end

function H.me(cb)
  H.query([[query { me { id username name books_count image { url } } }]], nil, function(d, err)
    local me = d and first(d.me)
    if not me or type(me) ~= "table" then cb(nil, err or "no user") return end
    auth.user = { id = me.id, username = me.username, name = me.name, books = me.books_count,
                  image = type(me.image) == "table" and me.image.url or nil }
    save_auth()
    cb(auth.user)
  end)
end

H.STATUS = { [1] = "Want to read", [2] = "Currently reading", [3] = "Read", [4] = "Paused", [5] = "Did not finish", [6] = "Ignored" }

local BOOK_FIELDS = [[id title subtitle pages release_year rating ratings_count users_count description slug
  image { url } contributions { author { name } }]]

-- user_books of a status (or all), newest first
function H.library(status, offset, cb)
  local where = status and "{user_id: {_eq: $uid}, status_id: {_eq: $status}}" or "{user_id: {_eq: $uid}}"
  local q = "query ($uid: Int!" .. (status and ", $status: Int!" or "") .. ", $offset: Int!) { user_books(where: " .. where ..
    ", order_by: {id: desc}, limit: 30, offset: $offset) { id status_id rating edition_id book_id book { " .. BOOK_FIELDS ..
    " } user_book_reads(where: {finished_at: {_is_null: true}}, order_by: {id: desc}, limit: 1) { id progress_pages started_at } } }"
  H.query(q, { uid = auth.user and auth.user.id or 0, status = status, offset = offset or 0 }, function(d, err)
    cb(d and d.user_books, err)
  end)
end

function H.user_book(book_id, cb)
  H.query([[query ($uid: Int!, $b: Int!) { user_books(where: {user_id: {_eq: $uid}, book_id: {_eq: $b}}, limit: 1) {
      id status_id rating review_raw edition_id
      user_book_reads(order_by: {id: desc}, limit: 5) { id progress_pages started_at finished_at } } }]],
    { uid = auth.user and auth.user.id or 0, b = book_id }, function(d, err)
      if not d then cb(nil, err) return end
      cb(d.user_books and d.user_books[1] or false)
    end)
end

function H.book(id, cb)
  H.query("query ($id: Int!) { books_by_pk(id: $id) { " .. BOOK_FIELDS .. " } }", { id = id }, function(d, err)
    cb(d and d.books_by_pk, err)
  end)
end

--- search(text, page, cb(hits, found, err)); hits: Typesense documents
function H.search(text, page, cb)
  H.query([[query ($q: String!, $p: Int!) { search(query: $q, query_type: "Book", per_page: 20, page: $p) { results } }]],
    { q = text, p = page or 1 }, function(d, err)
      local r = d and d.search and d.search.results
      if type(r) == "string" then r = json.decode(r) end
      if type(r) ~= "table" then cb(nil, 0, err or "no results") return end
      local hits = {}
      for _, h in ipairs(r.hits or {}) do
        local doc = h.document or h
        doc.id = tonumber(doc.id) or doc.id
        hits[#hits + 1] = doc
      end
      cb(hits, r.found or #hits)
    end)
end

function H.set_status(book_id, user_book_id, status, cb)
  if user_book_id then
    H.query([[mutation ($id: Int!, $s: Int!) { update_user_book(id: $id, object: {status_id: $s}) { error user_book { id status_id } } }]],
      { id = user_book_id, s = status }, function(d, err)
        local r = d and d.update_user_book
        if r and r.error and r.error ~= json.null then cb(nil, r.error) else cb(r and r.user_book, err) end
      end)
  else
    H.query([[mutation ($b: Int!, $s: Int!) { insert_user_book(object: {book_id: $b, status_id: $s}) { id error user_book { id status_id } } }]],
      { b = book_id, s = status }, function(d, err)
        local r = d and d.insert_user_book
        if r and r.error and r.error ~= json.null then cb(nil, r.error) else cb(r and (r.user_book or { id = r.id, status_id = status }), err) end
      end)
  end
end

function H.set_rating(user_book_id, rating, cb)
  H.query([[mutation ($id: Int!, $r: numeric) { update_user_book(id: $id, object: {rating: $r}) { error user_book { id rating } } }]],
    { id = user_book_id, r = rating and rating > 0 and rating or json.null }, function(d, err) cb(d and d.update_user_book, err) end)
end

function H.set_review(user_book_id, text, spoilers, cb)
  H.query([[mutation ($id: Int!, $t: String, $sp: Boolean) { update_user_book(id: $id, object: {review_raw: $t, review_has_spoilers: $sp}) { error user_book { id } } }]],
    { id = user_book_id, t = text, sp = spoilers and true or false }, function(d, err) cb(d and d.update_user_book, err) end)
end

function H.remove(user_book_id, cb)
  H.query([[mutation ($id: Int!) { delete_user_book(id: $id) { id } }]], { id = user_book_id }, function(d, err) cb(d ~= nil, err) end)
end

--- progress on the read in progress (starts one if there is none)
function H.set_progress(user_book_id, read_id, pages, cb)
  if read_id then
    H.query([[mutation ($id: Int!, $p: Int!) { update_user_book_read(id: $id, object: {progress_pages: $p}) { error user_book_read { id progress_pages } } }]],
      { id = read_id, p = pages }, function(d, err)
        local r = d and d.update_user_book_read
        cb(r and r.user_book_read, err or (r and r.error ~= json.null and r.error) or nil)
      end)
  else
    H.query([[mutation ($ub: Int!, $p: Int!, $d: date) { insert_user_book_read(user_book_id: $ub, user_book_read: {progress_pages: $p, started_at: $d}) { error user_book_read { id progress_pages } } }]],
      { ub = user_book_id, p = pages, d = today() }, function(d, err)
        local r = d and d.insert_user_book_read
        cb(r and r.user_book_read, err)
      end)
  end
end

function H.lists(cb)
  H.query([[query ($uid: Int!) { lists(where: {user_id: {_eq: $uid}}, order_by: {id: desc}) { id name description books_count
      list_books(order_by: {position: asc}, limit: 40) { book { id title image { url } contributions { author { name } } } } } }]],
    { uid = auth.user and auth.user.id or 0 }, function(d, err) cb(d and d.lists, err) end)
end

function H.add_to_list(list_id, book_id, cb)
  H.query([[mutation ($l: Int!, $b: Int!) { insert_list_book(object: {list_id: $l, book_id: $b}) { id } }]],
    { l = list_id, b = book_id }, function(d, err) cb(d and d.insert_list_book, err) end)
end

function H.goals(cb)
  H.query([[query ($uid: Int!) { goals(where: {user_id: {_eq: $uid}, archived: {_eq: false}}, order_by: {end_date: desc}, limit: 10) {
      id goal metric progress start_date end_date description } }]],
    { uid = auth.user and auth.user.id or 0 }, function(d, err) cb(d and d.goals, err) end)
end

function H.journal(book_id, cb)
  H.query([[query ($uid: Int!, $b: Int!) { reading_journals(where: {user_id: {_eq: $uid}, book_id: {_eq: $b}}, order_by: {action_at: desc}, limit: 30) {
      id event entry action_at privacy_setting_id } }]],
    { uid = auth.user and auth.user.id or 0, b = book_id }, function(d, err) cb(d and d.reading_journals, err) end)
end

--- add a note or a quote (privacy 1 everyone, 2 followers, 3 only you)
function H.add_entry(book_id, event, text, privacy, cb)
  H.query([[mutation ($b: Int!, $e: String!, $t: String!, $p: Int!) { insert_reading_journal(object: {book_id: $b, event: $e, entry: $t, privacy_setting_id: $p, tags: []}) { errors reading_journal { id } } }]],
    { b = book_id, e = event, t = text, p = privacy or 3 }, function(d, err)
      local r = d and d.insert_reading_journal
      cb(r and r.reading_journal, err)
    end)
end

function H.authors(b)
  local t = {}
  if type(b) ~= "table" then return "" end
  if type(b.author_names) == "table" then for _, n in ipairs(b.author_names) do t[#t + 1] = n end
  else for _, c in ipairs(type(b.contributions) == "table" and b.contributions or {}) do
    if type(c) == "table" and type(c.author) == "table" and c.author.name then t[#t + 1] = c.author.name end end end
  return table.concat(t, ", ", 1, math.min(#t, 3))
end

function H.cover_url(b)
  local im = type(b) == "table" and b.image
  return type(im) == "table" and type(im.url) == "string" and im.url or nil
end

return H

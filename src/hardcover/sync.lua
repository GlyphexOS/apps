--[[
Hardcover: keeping Hardcover up to date with what you read on the Kobo.

For every book on the reader that you are reading or have finished:

  1. Matching. Each book is linked to a Hardcover book once: the app searches
     Hardcover for its title and author and links it when the best result is
     clearly the same book (same title, an author in common). Otherwise the
     book waits in "Needs a match" (Sync tab), where you pick the right one
     or say it is not on Hardcover. You can relink any book from its page.
  2. Status. Starting a book here makes it "Currently reading" there;
     finishing it here makes it "Read" (Hardcover then finishes the read and
     records the date). Only changes made on the Kobo since the last sync are
     sent, so a status you set on the website is never overwritten by an
     unchanged book.
  3. Progress. Your position becomes pages of the Hardcover edition
     (progress × its page count) on the read in progress; sent when it moved
     by at least 1 % (or 3 pages).
  4. Quotes (optional, off by default): new highlights become quotes in your
     Hardcover reading journal, with the privacy you choose.
  5. Goals (optional): your Hardcover reading goals appear among the goals of
     the Reading tab (goals.lua).

Requests are limited (hc.lua), so nothing is asked that is known already:
the shelves are on the reader (shelf.lua), every changed book goes out in one
single request, and when nothing changed here no request is made at all. It
runs when the app opens, every half hour in the background while you read
(you choose how often), when the reader wakes and when Wi-Fi connects. State:
sync.json in this app's data folder.
]]

local json = require("json")
local H = require("hc")
local D = require("shelf")
local Y = {}

local st = { links = {}, ignore = {}, needs = {}, quotes = {}, last = 0, log = {},
             opt = { auto = true, background = true, quotes = false, quote_privacy = 3, finish = true, min_progress = 1, minutes = 30, goals = false } }

local function load()
  local t = gx.fs.read("sync.json")
  local v = t and json.decode(t)
  if type(v) == "table" then
    for k, x in pairs(v) do st[k] = x end
  end
  for _, k in ipairs({ "links", "ignore", "needs", "quotes", "log" }) do if type(st[k]) ~= "table" then st[k] = {} end end
  for k, d in pairs({ auto = true, background = true, quotes = false, quote_privacy = 3, finish = true, min_progress = 1, minutes = 30, goals = false }) do
    if st.opt[k] == nil then st.opt[k] = d end
  end
end
local function save() gx.fs.write("sync.json", json.encode(st)) end
load()
Y.state = st
Y.save = save

local function log(text)
  table.insert(st.log, 1, { t = gx.time.now(), text = text })
  while #st.log > 60 do table.remove(st.log) end
end
Y.log = log

-- ---------------------------------------------------------------- matching

local function norm(s)
  s = (s or ""):lower()
  s = s:gsub("%b()", " "):gsub("%b[]", " ")
  local cut = s:find(":", 1, true) or s:find(" %- ") or s:find(" \226\128\148 ") or s:find(" \226\128\147 ")
  if cut and cut > 3 then s = s:sub(1, cut - 1) end                              -- drop a subtitle
  s = s:gsub("^the%s+", ""):gsub("^a%s+", ""):gsub("^an%s+", "")
  s = s:gsub("[^%w%s]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return s
end

local function surname_set(names)
  local t = {}
  for n in (names or ""):gmatch("[^,&;]+") do
    local last = n:gsub("%s+$", ""):match("([%w\128-\255]+)$")
    if last and #last > 1 then t[last:lower()] = true end
  end
  return t
end

--- how sure we are that hit is the book (0..1)
function Y.score(book, hit)
  local a, b = norm(book.title), norm(hit.title)
  if a == "" or b == "" then return 0 end
  local s = 0
  if a == b then s = 0.7
  elseif b:sub(1, #a) == a or a:sub(1, #b) == b then s = 0.5
  else return 0 end
  local mine = surname_set(book.author)
  local theirs = surname_set(H.authors(hit))
  local common = false
  for k in pairs(mine) do if theirs[k] then common = true end end
  if common then s = s + 0.3
  elseif next(mine) == nil then s = s + 0.05 end
  return s
end

function Y.link(path, hit, confirmed)
  st.links[path] = { book_id = hit.id, title = hit.title, author = H.authors(hit), pages = tonumber(hit.pages) or 0,
                     image = H.cover_url(hit), confirmed = confirmed or false, last_status = nil, last_pages = nil, last_sent = 0 }
  st.needs[path] = nil
  st.ignore[path] = nil
  save()
end

function Y.unlink(path, ignore)
  st.links[path] = nil
  st.needs[path] = nil
  if ignore then st.ignore[path] = true end
  save()
end

function Y.needs_list()
  local t = {}
  for path, n in pairs(st.needs) do t[#t + 1] = { path = path, title = n.title, author = n.author, hits = n.hits } end
  table.sort(t, function(a, b) return a.title < b.title end)
  return t
end

-- ---------------------------------------------------------------- the run

local running = false
local listeners = {}
function Y.on_change(fn) listeners[#listeners + 1] = fn end
local function changed() for _, f in ipairs(listeners) do pcall(f) end end
function Y.running() return running end

local function candidates()
  local out = {}
  local recent = gx.time.now() - 120 * 86400
  for _, b in ipairs(gx.books.list() or {}) do
    if (b.status == "reading" or b.status == "finished") and (b.last_read or 0) > recent and not st.ignore[b.path] then
      out[#out + 1] = b
    end
  end
  table.sort(out, function(a, b) return (a.last_read or 0) > (b.last_read or 0) end)
  return out
end

-- a tiny sequential runner: steps are function(next)
local function chain(steps, done)
  local i = 0
  local function nxt()
    i = i + 1
    local f = steps[i]
    if not f then if done then done() end return end
    local ok, err = pcall(f, nxt)
    if not ok then log("error: " .. tostring(err)); nxt() end
  end
  nxt()
end

local function want_status(b) return b.status == "finished" and 3 or 2 end

-- What has to be sent for a book: { status =, pages = } or nil when nothing changed here.
local function changes_of(b, l)
  local desired = want_status(b)
  local pages = (l.pages or 0) > 0 and math.floor((b.progress or 0) * l.pages + 0.5) or nil
  if desired == 3 then
    if l.last_status == 3 or not st.opt.finish then return nil end
    return { status = 3 }
  end
  local status = l.last_status ~= desired and desired or nil
  local moved = pages and pages > 0 and (not l.last_pages or math.abs(pages - l.last_pages) >= math.max(3, math.floor(l.pages * st.opt.min_progress / 100)))
  if not status and not moved then return nil end
  return { status = status, pages = moved and pages or nil }
end

-- Send every changed book in one request; cb(number sent, err)
local function push(books, cb)
  local ops = {}
  local function op(name, args, fields, done) ops[#ops + 1] = { name = name, args = args, fields = fields, done = done } end
  local later = {}
  for _, x in ipairs(books) do
    local l, c = x.l, x.c
    local ub = D.books[l.book_id]
    local title = "“" .. l.title .. "”"
    if not ub then
      local want = c.status or 2
      op("insert_user_book", "object: {book_id: " .. l.book_id .. ", status_id: " .. want .. "}", "id error user_book { id status_id }", function(r)
        local id = type(r.user_book) == "table" and r.user_book.id or tonumber(r.id)
        if not id then return tostring(r.error or "?") end
        D.put{ id = id, book_id = l.book_id, status_id = want, changed = os.date("!%Y-%m-%dT%H:%M:%S"),
               book = { id = l.book_id, title = l.title, pages = l.pages, author_names = { l.author }, image = l.image and { url = l.image } or nil } }
        l.last_status = want
        log(title .. ": " .. H.STATUS[want])
        if c.pages then later[#later + 1] = { b = x.b, l = l, c = { pages = c.pages } } end
      end)
    else
      if c.status and ub.status_id ~= c.status then
        op("update_user_book", "id: " .. ub.id .. ", object: {status_id: " .. c.status .. "}", "error user_book { id status_id }", function(r)
          if r.error then return tostring(r.error) end
          ub.status_id, ub.changed = c.status, os.date("!%Y-%m-%dT%H:%M:%S")
          if c.status == 3 then ub.read = nil end
          l.last_status = c.status
          log(title .. ": " .. H.STATUS[c.status])
        end)
      elseif c.status then l.last_status = c.status end
      if c.pages and ub.read then
        -- the other fields go along unchanged: the server replaces the whole read
        local o = "progress_pages: " .. c.pages
        if ub.read.edition_id then o = o .. ", edition_id: " .. math.tointeger(ub.read.edition_id) end
        if ub.read.started_at then o = o .. ", started_at: \"" .. tostring(ub.read.started_at):sub(1, 10):gsub("[^%d%-]", "") .. "\"" end
        op("update_user_book_read", "id: " .. ub.read.id .. ", object: {" .. o .. "}", "error user_book_read { id progress_pages }", function(r)
          if r.error then return tostring(r.error) end
          ub.read.pages, l.last_pages = c.pages, c.pages
          ub.changed = os.date("!%Y-%m-%dT%H:%M:%S")
          log(title .. ": " .. trf("page %d of %d", c.pages, l.pages))
        end)
      elseif c.pages and (ub.status_id == 2 or c.status == 2) then
        op("insert_user_book_read", "user_book_id: " .. ub.id .. ", user_book_read: {progress_pages: " .. c.pages .. ", started_at: \"" .. (H.today() or "") .. "\"}",
          "error user_book_read { id progress_pages }", function(r)
            local rd = type(r.user_book_read) == "table" and r.user_book_read
            if not rd then return tostring(r.error or "?") end
            ub.read = { id = rd.id, pages = c.pages, started_at = H.today() }
            l.last_pages = c.pages
            log(title .. ": " .. trf("page %d of %d", c.pages, l.pages))
          end)
      end
    end
  end
  if #ops == 0 then save() cb(0) return end
  H.batch(ops, function(res, err)
    if not res then log(trf("not sent: %s", tostring(err))); cb(0, err) return end
    for i, o in ipairs(ops) do
      local e = o.done(res[i])
      if e then log(trf("Hardcover refused a change: %s", e)); D.since = nil end       -- our copy is wrong: read it all again
    end
    D.save()
    save()
    if #later > 0 then push(later, function() cb(#ops) end) else cb(#ops) end
  end)
end

local function push_quotes(b, l, nxt)
  if not st.opt.quotes then nxt() return end
  local ok, ann = pcall(require, "annotations")
  if not ok then nxt() return end
  local store = ann.open({ path = b.path, title = b.title, author = b.author })
  local sent = st.quotes[b.path] or {}
  st.quotes[b.path] = sent
  local steps = {}
  for _, it in ipairs(store and store:filter("highlight") or {}) do
    if it.text and it.text ~= "" and not sent[it.id] and #steps < 10 then
      steps[#steps + 1] = function(n2)
        H.add_entry(l.book_id, "quote", it.text, st.opt.quote_privacy, function(r)
          if r then sent[it.id] = true; save() end
          n2()
        end)
      end
    end
  end
  chain(steps, nxt)
end

--- Is there anything to send? (costs nothing)
function Y.pending()
  local out, new = {}, {}
  for _, b in ipairs(candidates()) do
    local l = st.links[b.path]
    if l then
      local c = changes_of(b, l)
      if c then out[#out + 1] = { b = b, l = l, c = c } end
    elseif st.opt.auto and not st.needs[b.path] then new[#new + 1] = b end
  end
  return out, new
end

local BY_ITSELF = { timer = true, wake = true, wifi = true, start = true }

--- run(reason, done(summary)). reason "now": everything, also what changed on
--- Hardcover; the others ask for nothing that is not needed.
function Y.run(reason, done)
  local function say(r) if done then done(r) end end
  if running then say(tr("already syncing")) return end
  if not H.signed_in() then say(tr("not signed in")) return end
  if not gx.net.online() then say(tr("waiting for Wi-Fi")) return end
  local alone = BY_ITSELF[reason]
  if alone and not H.may_by_itself() then say(tr("saving requests for later this month")) return end
  local books, new = Y.pending()
  local now = gx.time.now()
  if alone and now - (st.last_push or 0) < st.opt.minutes * 60 - 30 then books = {} end
  local pull = reason == "now" or reason == "sign-in" or not D.since or
               (reason == "open" and now - D.at > 1800) or (#books > 0 and now - D.at > 6 * 3600)
  if #books == 0 and #new == 0 and not pull then say("done") return end
  running = true
  changed()
  local steps = {}
  -- first what changed there, so that our copy is right before we change it
  if pull then
    steps[#steps + 1] = function(nxt)
      D.pull(false, function(ok, what)
        if not ok then log(trf("could not read your shelves: %s", tostring(what))); books, new = {}, {} end
        changed()
        nxt()
      end)
    end
  end
  for i = 1, math.min(#new, alone and 2 or 6) do
    local b = new[i]
    steps[#steps + 1] = function(nxt)
      -- on one of your shelves already? then there is nothing to ask
      local best, bs = nil, 0
      for _, ub in pairs(D.books) do
        local s = Y.score(b, ub.book or {})
        if s > bs then best, bs = ub.book, s end
      end
      local function linked(hit)
        Y.link(b.path, hit, false)
        log(trf("linked “%s” to Hardcover", b.title))
        local l = st.links[b.path]
        local c = changes_of(b, l)
        if c then books[#books + 1] = { b = b, l = l, c = c } end
        nxt()
      end
      if best and bs >= 0.95 then linked(best) return end
      if not (reason == "now" or H.may_by_itself()) then nxt() return end
      local q = b.title .. (b.author ~= "" and (" " .. b.author:match("^[^,&]+")) or "")
      H.search(q, 1, function(hits, _, err)
        if not hits then log(trf("search for “%s” failed: %s", b.title, tostring(err))); nxt() return end
        best, bs = nil, 0
        for _, h in ipairs(hits) do
          local s = Y.score(b, h)
          if s > bs then best, bs = h, s end
        end
        if best and bs >= 0.95 then linked(best) return end
        local short = {}
        for k = 1, math.min(8, #hits) do
          local h = hits[k]
          short[k] = { id = h.id, title = h.title, author_names = h.author_names, pages = h.pages, release_year = h.release_year, image = h.image }
        end
        st.needs[b.path] = { title = b.title, author = b.author, hits = short }
        log(trf("“%s”: please choose the Hardcover book", b.title))
        save()
        nxt()
      end)
    end
  end
  steps[#steps + 1] = function(nxt)
    if #books == 0 then nxt() return end
    push(books, function(n, err) if n > 0 then st.last_push = gx.time.now() end nxt() end)
  end
  if st.opt.quotes then
    for _, b in ipairs(candidates()) do
      local l = st.links[b.path]
      if l then steps[#steps + 1] = function(nxt) push_quotes(b, l, nxt) end end
    end
  end
  if st.opt.goals and (reason == "now" or now - (st.goals_at or 0) > 86400) then
    steps[#steps + 1] = function(nxt) require("goals").sync(function(err) if err then log(tostring(err)) else st.goals_at = gx.time.now() end nxt() end) end
  end
  chain(steps, function()
    running = false
    st.last = gx.time.now()
    save()
    changed()
    say("done")
  end)
end

return Y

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
     by at least 1 % (or 3 pages), at most once per book every 5 minutes.
  4. Quotes (optional, off by default): new highlights become quotes in your
     Hardcover reading journal, with the privacy you choose.

It runs when the app opens, every 10 minutes in the background (the app
starts with the reader: manifest background = auto), when the reader wakes,
and when Wi-Fi connects. Nothing is sent without a Wi-Fi connection; changes
wait. State: sync.json in this app's data folder.
]]

local json = require("json")
local H = require("hc")
local Y = {}

local st = { links = {}, ignore = {}, needs = {}, quotes = {}, last = 0, log = {},
             opt = { auto = true, background = true, quotes = false, quote_privacy = 3, finish = true, min_progress = 1 } }

local function load()
  local t = gx.fs.read("sync.json")
  local v = t and json.decode(t)
  if type(v) == "table" then
    for k, x in pairs(v) do st[k] = x end
  end
  for _, k in ipairs({ "links", "ignore", "needs", "quotes", "log" }) do if type(st[k]) ~= "table" then st[k] = {} end end
  for k, d in pairs({ auto = true, background = true, quotes = false, quote_privacy = 3, finish = true, min_progress = 1 }) do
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

local function push_book(b, l, nxt)
  local desired = want_status(b)
  local pages = l.pages > 0 and math.floor((b.progress or 0) * l.pages + 0.5) or nil
  if desired == 3 and l.pages > 0 then pages = l.pages end
  local status_changed = l.last_status ~= desired
  local moved = pages and (not l.last_pages or math.abs(pages - l.last_pages) >= math.max(3, math.floor(l.pages * st.opt.min_progress / 100)))
  local fresh = gx.time.now() - (l.last_sent or 0) > 300
  if not status_changed and not (moved and fresh) then nxt() return end
  if desired == 3 and not st.opt.finish then nxt() return end
  H.user_book(l.book_id, function(ub, err)
    if ub == nil then log("“" .. l.title .. "”: " .. tostring(err)); nxt() return end
    local function after_status(ubid)
      if desired ~= 2 or not pages or not ubid then
        l.last_status, l.last_pages, l.last_sent = desired, pages, gx.time.now()
        save(); nxt() return
      end
      H.user_book(l.book_id, function(u2)
        local read = u2 and u2.user_book_reads and u2.user_book_reads[1]
        local open_read = read and (read.finished_at == nil or read.finished_at == json.null) and read.id or nil
        H.set_progress(ubid, open_read, pages, function(r, e2)
          if r then
            log("“" .. l.title .. "”: page " .. pages .. " of " .. l.pages)
            l.last_status, l.last_pages, l.last_sent = desired, pages, gx.time.now()
            save()
          else log("“" .. l.title .. "”: progress not sent (" .. tostring(e2) .. ")") end
          nxt()
        end)
      end)
    end
    if ub and ub.status_id == desired then after_status(ub.id) return end
    -- only a change made here moves the status there
    if not status_changed and ub then after_status(ub.id) return end
    H.set_status(l.book_id, ub and ub.id or nil, desired, function(r, e2)
      if not r then log("“" .. l.title .. "”: status not changed (" .. tostring(e2) .. ")"); nxt() return end
      log("“" .. l.title .. "”: " .. H.STATUS[desired]:lower())
      after_status(r.id or (ub and ub.id))
    end)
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

--- run(reason, done(summary))
function Y.run(reason, done)
  if running then if done then done("already syncing") end return end
  if not H.signed_in() then if done then done("not signed in") end return end
  if not gx.net.online() then if done then done("waiting for Wi-Fi") end return end
  running = true
  changed()
  local books = candidates()
  local searches, steps = 0, {}
  for _, b in ipairs(books) do
    local l = st.links[b.path]
    if not l and st.opt.auto and searches < 6 and not st.needs[b.path] then
      searches = searches + 1
      steps[#steps + 1] = function(nxt)
        local q = b.title .. (b.author ~= "" and (" " .. b.author:match("^[^,&]+")) or "")
        H.search(q, 1, function(hits, _, err)
          if not hits then log("search for “" .. b.title .. "” failed: " .. tostring(err)); nxt() return end
          local best, bs = nil, 0
          for _, h in ipairs(hits) do
            local s = Y.score(b, h)
            if s > bs then best, bs = h, s end
          end
          if best and bs >= 0.95 then
            Y.link(b.path, best, false)
            log("linked “" .. b.title .. "” to Hardcover book " .. best.id)
            push_book(b, st.links[b.path], function() push_quotes(b, st.links[b.path], nxt) end)
          else
            local short = {}
            for i = 1, math.min(8, #hits) do
              local h = hits[i]
              short[i] = { id = h.id, title = h.title, author_names = h.author_names, pages = h.pages,
                           release_year = h.release_year, image = h.image }
            end
            st.needs[b.path] = { title = b.title, author = b.author, hits = short }
            log("“" .. b.title .. "” needs you to pick the Hardcover book")
            save()
            nxt()
          end
        end)
      end
    elseif l then
      steps[#steps + 1] = function(nxt) push_book(b, l, function() push_quotes(b, l, nxt) end) end
    end
  end
  chain(steps, function()
    running = false
    st.last = gx.time.now()
    save()
    changed()
    if done then done("done") end
  end)
end

function Y.next_due() return (st.last or 0) + 600 end

return Y

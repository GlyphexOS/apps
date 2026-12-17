--[[
Hardcover: the copy of your shelves on the reader.

Everything the app shows comes from here, so opening a shelf or a book costs
nothing and works without Wi-Fi. Hardcover is asked only for what changed
since the last time (user_books has updated_at): one request for all shelves
together, usually with a handful of books in it. Books removed on the website
are noticed by a complete reading, once a week or when you ask for it.

  D.books            book_id -> { id, status_id, rating, review_raw, edition_id, book = {...}, read = {...}|nil }
  D.shelf(status)    the books of a shelf, newest change first
  D.pull(full, cb)   fetch changes (or everything); cb(ok, how many | reason)
  D.put(ub)          what a change we sent came back as
  D.remove(book_id)
]]

local json = require("json")
local H = require("hc")
local D = { books = {}, at = 0, full_at = 0, since = nil }

do
  local t = gx.fs.read("shelves.json")
  local v = t and json.decode(t)
  if type(v) == "table" and type(v.books) == "table" then
    D.at, D.full_at, D.since = v.at or 0, v.full_at or 0, v.since
    for id, ub in pairs(v.books) do D.books[tonumber(id) or id] = ub end
  end
end

function D.save()
  local b = {}
  for id, ub in pairs(D.books) do b[tostring(id)] = ub end
  gx.fs.write("shelves.json", json.encode{ at = D.at, full_at = D.full_at, since = D.since, books = b })
end

function D.clear()
  D.books, D.at, D.full_at, D.since = {}, 0, 0, nil
  gx.fs.remove("shelves.json")
end

local function val(v) if v == json.null then return nil end return v end

-- one row of the server -> what we keep
local function tidy(u)
  local old = D.books[u.book_id]
  local read = type(u.user_book_reads) == "table" and u.user_book_reads[1] or nil
  if read and val(read.finished_at) then read = nil end
  return { id = u.id, book_id = u.book_id, status_id = u.status_id, rating = val(u.rating), review_raw = val(u.review_raw), edition_id = val(u.edition_id),
           changed = val(u.updated_at), book = val(u.book) or old and old.book or { id = u.book_id },
           read = read and { id = read.id, pages = tonumber(val(read.progress_pages)) or 0, started_at = val(read.started_at), edition_id = val(read.edition_id) } or nil }
end

function D.put(u)
  local old = D.books[u.book_id] or { book = u.book }
  for k, v in pairs(u) do old[k] = v end
  D.books[u.book_id] = old
  return old
end

function D.remove(book_id) D.books[book_id] = nil end

function D.shelf(status)
  local t = {}
  for _, ub in pairs(D.books) do if ub.status_id == status then t[#t + 1] = ub end end
  table.sort(t, function(a, b)
    if (a.changed or "") ~= (b.changed or "") then return (a.changed or "") > (b.changed or "") end
    return (a.id or 0) > (b.id or 0)
  end)
  return t
end

local PAGE = 100
local pulling
function D.pull(full, cb)
  if pulling then pulling[#pulling + 1] = cb return end
  pulling = { cb }
  full = full or not D.since or gx.time.now() - D.full_at > 7 * 86400
  local fresh, n = {}, 0
  local function done(ok, what)
    local w = pulling
    pulling = nil
    for _, f in ipairs(w) do if f then f(ok, what) end end
  end
  local since = not full and D.since or nil
  local newest = D.since
  local function step(offset)
    H.changes(since, PAGE, offset, function(rows, err)
      if not rows then done(false, tostring(err)) return end
      for _, u in ipairs(rows) do
        local t = tidy(u)
        fresh[t.book_id] = t
        n = n + 1
        if t.changed and (not newest or t.changed > newest) then newest = t.changed end
      end
      if #rows == PAGE and offset < 5000 then step(offset + PAGE) return end
      if full then D.books = fresh; D.full_at = gx.time.now()
      else for id, t in pairs(fresh) do D.books[id] = t end end
      D.since, D.at = newest, gx.time.now()
      D.save()
      done(true, n)
    end)
  end
  step(0)
end

return D

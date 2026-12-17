--[[
Hardcover: reading goals, together with the goals of GlyphexOS (the Reading
tab > Goals). Only when "Share reading goals" is on in the Sync tab.

A goal for books or pages that covers a calendar year on Hardcover becomes
the same goal here; a change of the target there changes it here. A yearly
goal made here that Hardcover does not have is created there. The progress is
not sent: Hardcover counts the books you finish, which sync.lua tells it.
Which goal belongs to which is kept in goals.json, so a goal you delete here
does not come back, and nothing is ever deleted on Hardcover.
]]

local json = require("json")
local H = require("hc")
local RS = require("reading_stats")
local G = {}

local KIND = { books = "books_year", pages = "pages_year" }
local map = {}                 -- hardcover id -> { kind, year, target }
do
  local t = gx.fs.read("goals.json")
  local v = t and json.decode(t)
  if type(v) == "table" then map = v end
end
local function save() gx.fs.write("goals.json", json.encode(map)) end

local function year_of(g)
  local y0, m0 = tostring(g.start_date):match("^(%d+)%-(%d+)")
  local y1, m1 = tostring(g.end_date):match("^(%d+)%-(%d+)")
  if y0 == y1 and tonumber(m0) == 1 and tonumber(m1) == 12 then return tonumber(y0) end
end

function G.sync(cb)
  H.goals(function(list, err)
    if not list then cb(err or "goals") return end
    local mine = RS.goals()
    local function find(kind, year) for i, g in ipairs(mine) do if g.kind == kind and g.year == year then return g, i end end end
    local changed, have = false, {}
    for _, g in ipairs(list) do
      local kind, year, target = KIND[(g.metric or ""):lower():gsub("s?$", "s")], year_of(g), tonumber(g.goal)
      if kind and year and target and target > 0 then
        have[kind .. year] = g
        local key = tostring(g.id)
        local known, here = map[key], find(kind, year)
        if here then
          if known and known.target ~= target and here.target == known.target then here.target = target; changed = true end
        elseif not known then
          local id = 0
          for _, x in ipairs(mine) do id = math.max(id, x.id) end
          mine[#mine + 1] = { id = id + 1, kind = kind, target = target, year = year }
          changed = true
        end
        map[key] = { kind = kind, year = year, target = target }
      end
    end
    if changed then RS.save_goals(mine) end
    save()
    -- goals made here that Hardcover does not have (this year and later)
    local now = gx.time.localtime().year
    local new = {}
    for _, g in ipairs(mine) do
      local metric = g.kind == "books_year" and "book" or g.kind == "pages_year" and "page"
      if metric and g.year and g.year >= now and not have[g.kind .. g.year] and not map["sent:" .. g.kind .. g.year] then new[#new + 1] = { g = g, metric = metric } end
    end
    if #new == 0 then cb() return end
    local ops = {}
    for i, n in ipairs(new) do
      ops[i] = { name = "insert_goal", fields = "id errors",
        args = string.format('object: {goal: %d, metric: "%s", start_date: "%d-01-01", end_date: "%d-12-31", description: "%d", conditions: {}, privacy_setting_id: 1}',
          n.g.target, n.metric, n.g.year, n.g.year, n.g.year) }
    end
    H.batch(ops, function(res, e2)
      for i, n in ipairs(new) do
        map["sent:" .. n.g.kind .. n.g.year] = true            -- tried: never again by itself
        local r = res and res[i]
        if r and tonumber(r.id) then map[tostring(r.id)] = { kind = n.g.kind, year = n.g.year, target = n.g.target } end
      end
      save()
      cb(not res and trf("your goal could not be created on Hardcover: %s", tostring(e2)) or nil)
    end)
  end)
end

return G

--[[
Word Trail: making levels. Nothing is stored: a level is worked out from its
number (the same number gives the same level), so there is no last one.

  gen.load(lang)                       the word list, most frequent first
  gen.trail(n), gen.daily(day), gen.custom{ letters, words, rare, seed }
    -> { letters = { … }, words = { { text, cells = { {x, y}, … } }, … }, w, h,
         cells = { ["x,y"] = { ch, x, y } }, bonus = { [word] = true } }
]]

local gen = {}
local words, by_len, rank, sigs

local function split(w) local o = {}; for _, c in utf8.codes(w) do o[#o + 1] = utf8.char(c) end return o end
gen.split = split
local function counts(l) local c = {}; for _, x in ipairs(l) do c[x] = (c[x] or 0) + 1 end return c end

function gen.load(lang)
  words, by_len, rank, sigs = {}, {}, {}, {}
  for w in (gx.package.read("words/" .. lang .. ".txt") or gx.package.read("words/en.txt")):gmatch("[^\n]+") do
    local i = #words + 1
    words[i] = w
    rank[w] = i
    local n = utf8.len(w)
    by_len[n] = by_len[n] or {}
    table.insert(by_len[n], w)
  end
end

-- a small generator of its own, so a level never changes with the system's
local function rng(seed)
  local s = (seed * 2654435761 + 12345) & 0xFFFFFFFF
  if s == 0 then s = 1 end
  return function(n)
    s = s ~ (s << 13) & 0xFFFFFFFF
    s = s ~ (s >> 17)
    s = s ~ (s << 5) & 0xFFFFFFFF
    return s % n + 1
  end
end

--- every word that the letters make, most frequent first
local function made_of(letters, limit)
  local have = counts(letters)
  local n = #letters
  local set = {}
  for k in pairs(have) do set[#set + 1] = k end
  local out = {}
  for i = 1, limit or #words do
    local w = words[i]
    if #w <= n * 2 then
      local ok, used, k = true, nil, 0
      for _, cp in utf8.codes(w) do
        local c = utf8.char(cp)
        local h = have[c]
        if not h then ok = false break end
        k = k + 1
        if h == 1 or true then
          used = used or {}
          used[c] = (used[c] or 0) + 1
          if used[c] > h then ok = false break end
        end
      end
      if ok and k <= n then out[#out + 1] = w end
    end
  end
  return out
end

--- lay the words out so that they cross
local function layout(list, want, maxw, maxh, r)
  local grid, placed = {}, {}
  local x0, y0, x1, y1 = 0, 0, 0, 0
  local function at(x, y) return grid[x .. "," .. y] end
  local function put(l, x, y, dx, dy, text)
    local cells = {}
    for i, c in ipairs(l) do
      local cx, cy = x + (i - 1) * dx, y + (i - 1) * dy
      grid[cx .. "," .. cy] = { ch = c, x = cx, y = cy, h = (at(cx, cy) or {}).h or dx == 1, v = (at(cx, cy) or {}).v or dy == 1 }
      cells[i] = { cx, cy }
      x0, y0, x1, y1 = math.min(x0, cx), math.min(y0, cy), math.max(x1, cx), math.max(y1, cy)
    end
    placed[#placed + 1] = { text = text, cells = cells }
  end
  for _, w in ipairs(list) do
    if #placed >= want then break end
    local l = split(w)
    if #placed == 0 then put(l, 0, 0, 1, 0, w)
    else
      local best, bs
      for _, cell in pairs(grid) do
        for i, c in ipairs(l) do
          if c == cell.ch then
            for dir = 0, 1 do
              local dx, dy = 1 - dir, dir
              if not (dx == 1 and cell.h) and not (dy == 1 and cell.v) then
                local x, y = cell.x - (i - 1) * dx, cell.y - (i - 1) * dy
                local ok, cross = not at(x - dx, y - dy) and not at(x + #l * dx, y + #l * dy), 0
                for k = 0, ok and #l - 1 or -1 do
                  local cx, cy = x + k * dx, y + k * dy
                  local g = at(cx, cy)
                  if g then if g.ch ~= l[k + 1] then ok = false break end cross = cross + 1
                  elseif at(cx + dy, cy + dx) or at(cx - dy, cy - dx) then ok = false break end
                end
                if ok then
                  local nx0, ny0, nx1, ny1 = math.min(x0, x), math.min(y0, y), math.max(x1, x + (#l - 1) * dx), math.max(y1, y + (#l - 1) * dy)
                  local w2, h2 = nx1 - nx0 + 1, ny1 - ny0 + 1
                  if w2 <= maxw and h2 <= maxh then
                    local s = cross * 12 - (w2 * h2 - (x1 - x0 + 1) * (y1 - y0 + 1)) - math.abs(w2 - h2) * 2 + r(5)
                    if not bs or s > bs or (s == bs and (x < best[1] or x == best[1] and y < best[2])) then best, bs = { x, y, dx, dy }, s end
                  end
                end
              end
            end
          end
        end
      end
      if best then put(l, best[1], best[2], best[3], best[4], w) end
    end
  end
  for _, p in ipairs(placed) do for _, c in ipairs(p.cells) do c[1], c[2] = c[1] - x0, c[2] - y0 end end
  local cells = {}
  for _, g in pairs(grid) do cells[(g.x - x0) .. "," .. (g.y - y0)] = { ch = g.ch, x = g.x - x0, y = g.y - y0 } end
  return placed, cells, x1 - x0 + 1, y1 - y0 + 1
end

--- o: letters (how many), words (how many to find), limit (only the so many most frequent words), long (prefer long ones)
local function make(seed, o)
  local best
  for try = 0, 300 do
    if try > 40 and best and best.score >= 3 then break end
    if try == 41 then o = { letters = math.max(4, o.letters), words = o.words, limit = math.min(14000, o.limit * 4), long = o.long, min = o.min } end
    local r = rng(seed * 131 + try * 7919)
    local pool = by_len[o.letters]
    -- a word to take the letters from
    local n = 0
    for i, w in ipairs(pool) do if rank[w] <= o.limit then n = i else break end end
    if n < 20 then n = math.min(#pool, 200) end
    local base = pool[r(n)]
    local letters = split(base)
    local many = 0
    for _, c in pairs(counts(letters)) do many = math.max(many, c) end
    if many <= 2 then
      local all = made_of(letters)
      local good, others = {}, {}
      for _, w in ipairs(all) do if w ~= base and rank[w] <= o.limit and utf8.len(w) >= (o.min or 3) then good[#good + 1] = w end end
      if #good + 1 >= math.min(o.words, 4) then
        -- the order they are tried in: shuffled, long ones more to the front
        for i = #good, 2, -1 do local j = r(i); good[i], good[j] = good[j], good[i] end
        table.sort(good, function(a, b)
          local x, y = utf8.len(a), utf8.len(b)
          if x ~= y then return x > y end
          return (rank[a] * 7919) % 1009 < (rank[b] * 7919) % 1009
        end)
        -- not only long ones: a mixture
        local mixed = { base }
        local i, j = 1, #good
        while i <= j do
          if r(100) <= (o.long or 60) then mixed[#mixed + 1] = good[i]; i = i + 1 else mixed[#mixed + 1] = good[j]; j = j - 1 end
        end
        local placed, cells, w, h = layout(mixed, o.words, 11, 9, r)
        local s = #placed - math.max(0, 4 - #placed) * 3
        if not best or s > best.score then
          local lv = { letters = letters, words = placed, cells = cells, w = w, h = h, bonus = {}, score = s, base = base }
          local on = {}
          for _, p in ipairs(placed) do on[p.text] = true end
          for _, x in ipairs(all) do if not on[x] then lv.bonus[x] = true end end
          for k = #letters, 2, -1 do local q = r(k); letters[k], letters[q] = letters[q], letters[k] end
          best = lv
        end
        if #placed >= o.words then break end
      end
    end
  end
  return best
end

--- how hard level n is: more letters, more and rarer words; every fifth one is a little easier
function gen.difficulty(n)
  local letters = n <= 10 and 4 or n <= 45 and 5 or n <= 160 and 6 or 7
  if n > 160 and n % 7 == 3 then letters = 6 end
  if n > 400 and n % 6 == 0 then letters = 8 end
  if n > 10 and n % 5 == 1 then letters = math.max(4, letters - 1) end
  local words_ = math.min(14, (n <= 2 and 3 or 4) + (n // 12) + (letters - 4))
  return { letters = letters, words = math.max(3, words_), limit = math.min(14000, 1200 + n * 30), long = math.min(85, 45 + n // 8), min = 3 }
end
function gen.trail(n, lang) return make(n, gen.difficulty(n)) end
function gen.daily(day) return make(900000 + day, { letters = 6 + day % 2, words = 10, limit = 6000, long = 65 }) end
function gen.custom(o) return make(o.seed, { letters = o.letters, words = o.words, limit = ({ common = 2000, normal = 6000, rare = 14000 })[o.rare] or 6000, long = 60 }) end

return gen

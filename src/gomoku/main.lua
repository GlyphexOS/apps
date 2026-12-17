--[[
Gomoku - five in a row, against the computer or a friend.

15 x 15 board. Rules: five or more in a row wins (freestyle), or exactly
five (overlines do not count). The computer looks for threats the way a good
player does: every empty point near the stones is scored by the lines it
would make for both sides (five, open four, four, open three, ...), then an
alpha-beta search looks a few moves ahead through the strongest candidates.
Levels: Easy, Medium, Hard, and Custom (depth, breadth, randomness, attack
or defence, who starts, rules).
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H
local N = 15

local LEVELS = {
  easy = { name = tr("Easy"), depth = 1, breadth = 8, noise = 0.35, attack = 1.0, time = 1 },
  medium = { name = tr("Medium"), depth = 2, breadth = 10, noise = 0.08, attack = 1.0, time = 2 },
  hard = { name = tr("Hard"), depth = 6, breadth = 9, noise = 0, attack = 1.05, time = 5 },
}

local st = { level = "medium", rule = "free", first = "you", mode = "computer", stats = {},
             custom = { name = tr("Custom"), depth = 4, breadth = 10, noise = 0, attack = 1.0, time = 5 } }

local function serialize(v, ind)
  ind = ind or ""
  if type(v) == "table" then
    local o = { "{\n" }
    for k, x in pairs(v) do o[#o + 1] = ind .. "  [" .. (type(k) == "number" and k or string.format("%q", k)) .. "] = " .. serialize(x, ind .. "  ") .. ",\n" end
    return table.concat(o) .. ind .. "}"
  elseif type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
local function save() gx.fs.write("gomoku.lua", "return " .. serialize(st)) end
do
  local t = gx.fs.read("gomoku.lua")
  local f = t and load(t, "g", "t", {})
  local ok, v = pcall(f or function() end)
  if ok and type(v) == "table" then for k, x in pairs(v) do st[k] = x end end
end
local function level() return st.level == "custom" and st.custom or LEVELS[st.level] end

-- ---------------------------------------------------------------- the board
-- b[i] = 0 empty, 1 black (moves first), 2 white; i = y * N + x (0-based)

local b, moves, winner, win_line = {}, {}, nil, nil
local you = 1                       -- your colour against the computer
local function idx(x, y) return y * N + x end
local function at(x, y) if x < 0 or y < 0 or x >= N or y >= N then return -1 end return b[idx(x, y)] end

local DIRS = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 1, -1 } }

local function line_count(x, y, c, dx, dy)
  local n, ends = 1, 0
  local i, j = x + dx, y + dy
  while at(i, j) == c do n = n + 1; i = i + dx; j = j + dy end
  if at(i, j) ~= 0 then ends = ends + 1 end
  i, j = x - dx, y - dy
  while at(i, j) == c do n = n + 1; i = i - dx; j = j - dy end
  if at(i, j) ~= 0 then ends = ends + 1 end
  return n, ends
end

local function five_at(x, y, c)
  for _, d in ipairs(DIRS) do
    local n = line_count(x, y, c, d[1], d[2])
    if n == 5 or (n > 5 and st.rule == "free") then return d end
  end
end

-- how strong a stone of colour c at (x,y) would be: patterns on its 4 lines
local SCORE = { five = 1000000, open4 = 50000, four = 4000, open3 = 3000, three = 300, open2 = 120, two = 20, one = 2 }

local function point_score(x, y, c)
  local s, fours, threes = 0, 0, 0
  for _, d in ipairs(DIRS) do
    local dx, dy = d[1], d[2]
    -- a window view: count stones and gaps within 4 either side (allows split shapes like X_XX)
    local n, ends = line_count(x, y, c, dx, dy)
    if n >= 5 then
      if n == 5 or st.rule == "free" then s = s + SCORE.five end
    else
      -- split threes and fours: one gap
      local best = n
      for side = -1, 1, 2 do
        local i, j = x + side * dx, y + side * dy
        local k = 0
        while at(i, j) == c do i = i + side * dx; j = j + side * dy; k = k + 1 end
        if at(i, j) == 0 then
          local i2, j2 = i + side * dx, j + side * dy
          local extra = 0
          while at(i2, j2) == c do extra = extra + 1; i2 = i2 + side * dx; j2 = j2 + side * dy end
          if extra > 0 and n + extra >= best then
            best = n + extra
            if best >= 4 then ends = math.max(ends, 1) end       -- a split four is a (closed) four
          end
        end
      end
      if best >= 4 then
        if ends == 0 and best == n then s = s + SCORE.open4; fours = fours + 2 else s = s + SCORE.four; fours = fours + 1 end
      elseif best == 3 then
        if ends == 0 then s = s + SCORE.open3; threes = threes + 1 elseif ends == 1 then s = s + SCORE.three end
      elseif best == 2 then
        if ends == 0 then s = s + SCORE.open2 elseif ends == 1 then s = s + SCORE.two end
      else s = s + SCORE.one end
    end
  end
  -- double threats win
  if fours >= 2 or (fours >= 1 and threes >= 1) then s = s + SCORE.open4 end
  if threes >= 2 then s = s + SCORE.open4 // 3 end
  return s
end

local function candidates(c, lv)
  local cand = {}
  local seen = {}
  local any = false
  for y = 0, N - 1 do
    for x = 0, N - 1 do
      if b[idx(x, y)] ~= 0 then
        any = true
        for dy = -2, 2 do for dx = -2, 2 do
          local i, j = x + dx, y + dy
          if at(i, j) == 0 and not seen[idx(i, j)] then
            seen[idx(i, j)] = true
            local mine = point_score(i, j, c)
            local theirs = point_score(i, j, 3 - c)
            local v = mine * lv.attack + theirs * (2 - lv.attack) * 0.9
            if mine >= SCORE.five then v = v + 1e9 elseif theirs >= SCORE.five then v = v + 1e8 end
            cand[#cand + 1] = { x = i, y = j, v = v, mine = mine, theirs = theirs }
          end
        end end
      end
    end
  end
  if not any then return { { x = N // 2, y = N // 2, v = 1, mine = 0, theirs = 0 } } end
  table.sort(cand, function(a, bb) return a.v > bb.v end)
  return cand
end

local deadline, aborted = 0, false

local WIN, SURE = 1e8, 5e5

-- every window of five squares on the board: lists of five indices
local WINDOWS = {}
for y = 0, N - 1 do for x = 0, N - 1 do
  for _, d in ipairs(DIRS) do
    local ex, ey = x + 4 * d[1], y + 4 * d[2]
    if ex >= 0 and ex < N and ey >= 0 and ey < N then
      local w = {}
      for k = 0, 4 do w[k + 1] = idx(x + k * d[1], y + k * d[2]) end
      WINDOWS[#WINDOWS + 1] = w
    end
  end
end end
local WEIGHT = { [0] = 0, 1, 12, 150, 1500, 0 }

-- the board for side c: windows that only c can still complete, weighted by stones
local function evaluate(c)
  local mine, theirs = 0, 0
  for k = 1, #WINDOWS do
    local w = WINDOWS[k]
    local a, o = 0, 0
    for j = 1, 5 do
      local v = b[w[j]]
      if v == c then a = a + 1 elseif v ~= 0 then o = o + 1 end
    end
    if o == 0 then mine = mine + WEIGHT[a] elseif a == 0 then theirs = theirs + WEIGHT[o] end
  end
  return mine * 1.15 - theirs
end

-- c to move. A single threat of five must be blocked: that move is played
-- without using up depth (a threat extension), so forcing lines are read to
-- the end. Two threats of five lose; making an open four wins.
local function negamax(c, depth, alpha, beta, lv, ext)
  if aborted or gx.uptime() > deadline then aborted = true return 0 end
  local cand = candidates(c, lv)
  if #cand == 0 then return 0 end
  local top = cand[1]
  if top.mine >= SCORE.five then return WIN + depth end
  local threats, block = 0, nil
  for i = 1, #cand do
    if cand[i].theirs >= SCORE.five then threats = threats + 1; block = block or cand[i] end
  end
  if threats >= 2 then return -(WIN + depth) end
  ext = ext or 0
  if threats == 1 and ext < 10 then
    b[idx(block.x, block.y)] = c
    local v = -negamax(3 - c, depth, -beta, -alpha, lv, ext + 1)
    b[idx(block.x, block.y)] = 0
    return v
  end
  if depth == 0 then
    if threats == 0 and top.mine >= SCORE.open4 then return SURE end
    return evaluate(c)
  end
  local best = -math.huge
  for i = 1, math.min(#cand, lv.breadth) do
    local m = cand[i]
    b[idx(m.x, m.y)] = c
    local v = -negamax(3 - c, depth - 1, -beta, -alpha, lv, ext)
    b[idx(m.x, m.y)] = 0
    if aborted then return 0 end
    if v > best then best = v end
    if v > alpha then alpha = v end
    if alpha >= beta then break end
  end
  return best
end

-- iterative deepening inside a time budget: the deepest finished search wins
local function think(c)
  local lv = level()
  local cand = candidates(c, lv)
  if #cand == 0 then return nil end
  if cand[1].mine >= SCORE.five then return cand[1] end        -- win now
  if cand[1].theirs >= SCORE.five then return cand[1] end      -- or block their five
  local root = {}
  for i = 1, math.min(#cand, lv.breadth) do root[i] = { m = cand[i], v = cand[i].v } end
  local results = root
  deadline, aborted = gx.uptime() + (lv.time or 3) * 1000, false
  for depth = 2, lv.depth do
    local this = {}
    local alpha = -math.huge
    for i, r in ipairs(results) do
      b[idx(r.m.x, r.m.y)] = c
      local v = -negamax(3 - c, depth - 1, -math.huge, -alpha + 1, lv)
      b[idx(r.m.x, r.m.y)] = 0
      if aborted then break end
      this[i] = { m = r.m, v = v }
      if v > alpha then alpha = v end
    end
    if aborted then break end
    table.sort(this, function(x, y) if x.v ~= y.v then return x.v > y.v end return x.m.v > y.m.v end)
    -- every move loses against perfect play: keep the shallower choice, which
    -- makes the opponent find the win instead of giving it away
    if this[1].v <= -SURE then break end
    results = this
    if results[1].v >= SURE then break end                       -- a forced win found
  end
  local pick = results[1].m
  if lv.noise > 0 then
    for i = 2, #results do
      if math.random() < lv.noise and results[i].v > results[1].v - math.abs(results[1].v) * 0.5 - 500 then pick = results[i].m end
    end
  end
  return pick
end

-- ---------------------------------------------------------------- the view

local CELL = 68
local BW = CELL * (N - 1)
local BX = (W - BW) // 2
local BY = 140
local message
local busy = false

local function new_game()
  b, moves, winner, win_line, message = {}, {}, nil, nil, nil
  for i = 0, N * N - 1 do b[i] = 0 end
  you = st.first == "you" and 1 or st.first == "computer" and 2 or (math.random(2))
end
new_game()

local Board = ui.class(ui.View)
function Board:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local lv = level()
  local turn = (#moves % 2) + 1
  local head = st.mode == "two" and tr("Two players") or (trf("You (%s) vs computer · %s", (you == 1 and tr("Black") or tr("White")), lv.name))
  S.text(BX - 20, 24, head, ui.font(26, true))
  local stat = message or (winner and "") or (busy and tr("Thinking…")) or
    (st.mode == "two" and (trf("%s to play", (turn == 1 and tr("Black") or tr("White")))) or (turn == you and tr("Your move") or ""))
  local fs = ui.font(26)
  S.text(W - BX + 20 - fs:width(stat), 24, stat, fs, ui.DARK)
  S.text(BX - 20, 66, st.rule == "free" and tr("Five or more in a row wins") or tr("Exactly five in a row wins"), ui.font(22), ui.DARK)
  -- grid
  S.fill(BX - 34, BY - 34, BW + 68, BW + 68, 0xDD)
  for i = 0, N - 1 do
    S.line(BX, BY + i * CELL, BX + BW, BY + i * CELL, 2, ui.DARK)
    S.line(BX + i * CELL, BY, BX + i * CELL, BY + BW, 2, ui.DARK)
  end
  for _, p in ipairs({ { 3, 3 }, { 11, 3 }, { 7, 7 }, { 3, 11 }, { 11, 11 } }) do S.circle(BX + p[1] * CELL, BY + p[2] * CELL, 6, ui.BLACK) end
  for y = 0, N - 1 do for x = 0, N - 1 do
    local c = b[idx(x, y)]
    if c ~= 0 then
      local cx, cy = BX + x * CELL, BY + y * CELL
      if c == 1 then S.circle(cx, cy, 29, ui.BLACK) else S.circle(cx, cy, 29, ui.WHITE); S.circle(cx, cy, 29, ui.BLACK, 4) end
    end
  end end
  local last = moves[#moves]
  if last then S.circle(BX + last.x * CELL, BY + last.y * CELL, 8, b[idx(last.x, last.y)] == 1 and ui.WHITE or ui.BLACK) end
  if win_line then
    S.line(BX + win_line[1] * CELL, BY + win_line[2] * CELL, BX + win_line[3] * CELL, BY + win_line[4] * CELL, 10, ui.BLACK)
  end
end

local board = Board{ x = 0, y = 0, w = W, h = BY + BW + 60 }

local function finish(c, x, y, d)
  winner = c
  -- the ends of the winning line
  local dx, dy = d[1], d[2]
  local x0, y0, x1, y1 = x, y, x, y
  while at(x0 - dx, y0 - dy) == c do x0 = x0 - dx; y0 = y0 - dy end
  while at(x1 + dx, y1 + dy) == c do x1 = x1 + dx; y1 = y1 + dy end
  win_line = { x0, y0, x1, y1 }
  local text
  if st.mode == "two" then text = trf("%s wins", (c == 1 and tr("Black") or tr("White")))
  else
    text = c == you and tr("You win!") or tr("The computer wins")
    local r = st.stats[st.level] or { won = 0, lost = 0 }
    if c == you then r.won = r.won + 1 else r.lost = r.lost + 1 end
    st.stats[st.level] = r
    save()
  end
  message = text
  board:redraw("text")
  ui.after(500, function()
    ui.dialog{ title = text, buttons = { { label = tr("Look") }, { label = tr("New game"), on_tap = function() new_game(); ui.redraw_all("full"); if st.mode == "computer" and you == 2 then ui.after(50, function() board.computer() end) end end } } }
  end)
end

local function place(x, y)
  local c = (#moves % 2) + 1
  b[idx(x, y)] = c
  moves[#moves + 1] = { x = x, y = y }
  local d = five_at(x, y, c)
  if d then finish(c, x, y, d) return true end
  if #moves == N * N then winner = 0; message = tr("Draw: the board is full"); board:redraw("text") return true end
  return false
end

function board.computer()
  if winner or st.mode ~= "computer" then return end
  busy = true
  board:redraw("fast")
  ui.after(30, function()
    local m = think((#moves % 2) + 1)
    busy = false
    if m then place(m.x, m.y) end
    board:redraw("text")
  end)
end

function Board:on_tap(x, y)
  if winner or busy then return end
  local gx_, gy = math.floor((x - BX) / CELL + 0.5), math.floor((y - BY) / CELL + 0.5)
  if gx_ < 0 or gy < 0 or gx_ >= N or gy >= N or b[idx(gx_, gy)] ~= 0 then return end
  local turn = (#moves % 2) + 1
  if st.mode == "computer" and turn ~= you then return end
  message = nil
  if place(gx_, gy) then return end
  board:redraw("text")
  if st.mode == "computer" then board.computer() end
end

-- ---------------------------------------------------------------- buttons and options

local function custom_screen()
  local c = st.custom
  c.time = c.time or 5
  local rows = {
    { "depth", tr("Look ahead (at most)"), 1, 8, 1, function(v) return trn("%s move", "%s moves", v) end },
    { "time", tr("Thinking time"), 1, 30, 1, function(v) return trf("%s s at most", v) end },
    { "breadth", tr("Moves considered"), 4, 20, 1, function(v) return tostring(v) end },
    { "noise", tr("Randomness"), 0, 0.5, 0.05, function(v) return math.floor(v * 100 + 0.5) .. " %" end },
    { "attack", tr("Attack or defence"), 0.6, 1.4, 0.1, function(v) return v > 1.05 and "attacks" or v < 0.95 and "defends" or "balanced" end },
  }
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = tr("Custom computer"), back = function() ui.pop_screen() end })
  local y = 140
  for _, r in ipairs(rows) do
    local key = r[1]
    local L = ui.class(ui.View)
    local lab = scr:add(L{ x = 0, y = y, w = W - 260, h = 110 })
    function lab:draw_self()
      S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
      S.text(40, self.y + 18, r[2], ui.font(30, true))
      S.text(40, self.y + 62, r[6](c[key]), ui.font(26), ui.DARK)
    end
    local function bump(d)
      c[key] = math.max(r[3], math.min(r[4], math.floor((c[key] + d * r[5]) * 100 + 0.5) / 100))
      save(); lab:draw(); ui.request_refresh("fast")
    end
    scr:add(ui.Button{ x = W - 250, y = y + 16, w = 100, h = 76, label = "−", on_tap = function() bump(-1) end }).on_tap = function() bump(-1) end
    scr:add(ui.Button{ x = W - 140, y = y + 16, w = 100, h = 76, label = "+" }).on_tap = function() bump(1) end
    y = y + 120
  end
  ui.push_screen(scr)
end

local function options()
  local function pickf(title, opts, key, after)
    local o = {}
    for _, x in ipairs(opts) do o[#o + 1] = { id = x[1], label = x[2], sub = x[3] } end
    ui.choose{ title = title, options = o, selected = st[key], on_choose = function(v) st[key] = v; save(); if after then after() end; ui.redraw_all("full") end }
  end
  ui.action_sheet{ title = tr("Gomoku"), subtitle = level().name .. " · " .. (st.rule == "free" and tr("five or more") or tr("exactly five")),
    quick = {
      { label = tr("Level"), icon = "settings", fn = function()
          pickf(tr("Level"), { { "easy", tr("Easy") }, { "medium", tr("Medium") }, { "hard", tr("Hard"), tr("Thinks a few seconds") }, { "custom", tr("Custom") } }, "level") end },
      { label = tr("Custom"), icon = "edit", fn = custom_screen },
      { label = tr("Opponent"), icon = "person", fn = function()
          pickf(tr("Opponent"), { { "computer", tr("The computer") }, { "two", tr("A friend on this reader") } }, "mode", new_game) end },
    },
    items = {
      { label = tr("Who starts"), sub = st.first == "you" and tr("You (black)") or st.first == "computer" and tr("The computer") or tr("Random"),
        icon = "play", fn = function() pickf(tr("Who starts"), { { "you", tr("You (black)") }, { "computer", tr("The computer") }, { "random", tr("Random") } }, "first") end },
      { label = tr("Rules"), sub = st.rule == "free" and tr("Five or more in a row") or tr("Exactly five"), icon = "info",
        fn = function() pickf(tr("Rules"), { { "free", tr("Five or more in a row") }, { "exact", tr("Exactly five (overlines do not win)") } }, "rule") end },
      { label = tr("Statistics"), icon = "stats", sub = (function()
          local r = st.stats[st.level]; return r and (trf("%s won, %s lost at %s", r.won, r.lost, level().name)) or tr("No games yet") end)(), fn = function() end },
    } }
end

local Bar = ui.class(ui.View)
local LABELS = { tr("New game"), tr("Undo"), tr("Options") }
function Bar:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local bw = (W - 80 - 2 * 16) // 3
  self.b = {}
  for i, l in ipairs(LABELS) do
    local x = 40 + (i - 1) * (bw + 16)
    S.rrect_outline(x, self.y + 10, bw, 88, 44, 3, ui.BLACK)
    local f = ui.font(28, true)
    S.text(x + (bw - f:width(l)) // 2, self.y + 10 + (88 - f:height()) // 2, l, f)
    self.b[i] = { x = x, w = bw }
  end
end
function Bar:on_tap(x)
  for i, r in ipairs(self.b or {}) do
    if x >= r.x and x < r.x + r.w then
      if i == 1 then new_game(); ui.redraw_all("full"); if st.mode == "computer" and you == 2 then board.computer() end
      elseif i == 2 then
        if busy or #moves == 0 then return end
        local function undo_one() local m = table.remove(moves); b[idx(m.x, m.y)] = 0 end
        undo_one()
        if st.mode == "computer" and #moves > 0 and ((#moves % 2) + 1) ~= you then undo_one() end
        winner, win_line, message = nil, nil, nil
        board:redraw("text")
        if st.mode == "computer" and ((#moves % 2) + 1) ~= you then board.computer() end
      else options() end
      return
    end
  end
end

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(board)
root:add(Bar{ x = 0, y = H - 130, w = W, h = 130 })
ui.set_root(root)
if st.mode == "computer" and you == 2 then board.computer() end
ui.run{ on_quit = save }

--[[
2048 - a GlyphexOS game.

Swipe (or tap the arrows) to slide every tile; two equal tiles merge.
Reach 2048, then keep going. Sizes 4x4 (classic), 5x5 and 6x6, undo of
the last move, the best score per size, saved as you play.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H

local st = { size = 4, grid = nil, score = 0, best = {}, won = false, prev = nil }

local function serialize(v)
  if type(v) == "table" then
    local o = {}
    for k, x in pairs(v) do o[#o + 1] = "[" .. (type(k) == "number" and k or string.format("%q", k)) .. "]=" .. serialize(x) end
    return "{" .. table.concat(o, ",") .. "}"
  elseif type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
local function save() gx.fs.write("2048.lua", "return " .. serialize(st)) end
do
  local t = gx.fs.read("2048.lua")
  local f = t and load(t, "s", "t", {})
  local ok, v = pcall(f or function() end)
  if ok and type(v) == "table" then for k, x in pairs(v) do st[k] = x end end
end

local function empty_cells()
  local e = {}
  for i = 1, st.size * st.size do if st.grid[i] == 0 then e[#e + 1] = i end end
  return e
end
local function spawn()
  local e = empty_cells()
  if #e == 0 then return end
  st.grid[e[math.random(#e)]] = math.random(10) == 1 and 4 or 2
end
local function new_game(size)
  st.size = size or st.size
  st.grid, st.score, st.won, st.prev = {}, 0, false, nil
  for i = 1, st.size * st.size do st.grid[i] = 0 end
  spawn(); spawn()
  save()
end
if not st.grid or #st.grid ~= st.size * st.size then new_game() end

-- slide one line toward its start; returns the new line and points
local function slide(line)
  local vals = {}
  for _, v in ipairs(line) do if v ~= 0 then vals[#vals + 1] = v end end
  local out, pts, i = {}, 0, 1
  while i <= #vals do
    if vals[i + 1] and vals[i] == vals[i + 1] then out[#out + 1] = vals[i] * 2; pts = pts + vals[i] * 2; i = i + 2
    else out[#out + 1] = vals[i]; i = i + 1 end
  end
  while #out < #line do out[#out + 1] = 0 end
  return out, pts
end

local function move(dir)
  local n, g = st.size, st.grid
  local before = {}
  for i = 1, n * n do before[i] = g[i] end
  local gained = 0
  for k = 1, n do
    local idx = {}
    for m = 1, n do
      if dir == "left" then idx[m] = (k - 1) * n + m
      elseif dir == "right" then idx[m] = (k - 1) * n + (n - m + 1)
      elseif dir == "up" then idx[m] = (m - 1) * n + k
      else idx[m] = (n - m) * n + k end
    end
    local line = {}
    for m = 1, n do line[m] = g[idx[m]] end
    local out, pts = slide(line)
    for m = 1, n do g[idx[m]] = out[m] end
    gained = gained + pts
  end
  local changed = false
  for i = 1, n * n do if g[i] ~= before[i] then changed = true end end
  if not changed then return false end
  st.prev = { grid = before, score = st.score }
  st.score = st.score + gained
  if st.score > (st.best[n] or 0) then st.best[n] = st.score end
  spawn()
  save()
  return true
end

local function can_move()
  local n, g = st.size, st.grid
  for i = 1, n * n do
    if g[i] == 0 then return true end
    local c, r = (i - 1) % n, (i - 1) // n
    if c < n - 1 and g[i] == g[i + 1] then return true end
    if r < n - 1 and g[i] == g[i + n] then return true end
  end
  return false
end

local function max_tile() local m = 0; for _, v in ipairs(st.grid) do if v > m then m = v end end return m end

-- ---------------------------------------------------------------- view

local BOARD = 860
local BX, BY = (W - 860) // 2, 180

local SHADE = { [2] = 0xF4, [4] = 0xE8, [8] = 0xD8, [16] = 0xC4, [32] = 0xB0, [64] = 0x98, [128] = 0x80, [256] = 0x68,
                [512] = 0x50, [1024] = 0x38, [2048] = 0x10 }

local Board = ui.class(ui.View)
function Board:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local n = st.size
  S.text(BX, 30, "2048", ui.font(64, true))
  local function box(x, label, value)
    S.rrect(x, 30, 220, 120, 18, ui.BLACK)
    local f, fv = ui.font(22, true), ui.font(40, true)
    S.text(x + (220 - f:width(label)) // 2, 42, label, f, ui.WHITE)
    S.text(x + (220 - fv:width(value)) // 2, 76, value, fv, ui.WHITE)
  end
  box(W - BX - 460, tr("SCORE"), tostring(st.score))
  box(W - BX - 220, tr("BEST"), tostring(st.best[n] or 0))
  S.text(BX, 120, trf("%s x %s · swipe to move", n, n), ui.font(24), ui.DARK)
  S.rrect(BX, BY, BOARD, BOARD, 24, 0x88)
  local gap = 16
  local cell = (BOARD - gap * (n + 1)) // n
  for i = 1, n * n do
    local c, r = (i - 1) % n, (i - 1) // n
    local x, y = BX + gap + c * (cell + gap), BY + gap + r * (cell + gap)
    local v = st.grid[i]
    if v == 0 then S.rrect(x, y, cell, cell, 14, 0xC8)
    else
      local shade = SHADE[v] or 0x00
      S.rrect(x, y, cell, cell, 14, shade)
      local s = tostring(v)
      local size = #s <= 2 and 64 or #s == 3 and 56 or #s == 4 and 48 or 40
      if n >= 5 then size = size - 12 end
      local f = ui.font(size, true)
      S.text(x + (cell - f:width(s)) // 2, y + (cell - f:height()) // 2, s, f, shade < 0x90 and ui.WHITE or ui.BLACK)
    end
  end
end

local board = Board{ x = 0, y = 0, w = W, h = BY + BOARD + 20 }

local function after_move()
  board:redraw("text")
  if max_tile() >= 2048 and not st.won then
    st.won = true; save()
    ui.dialog{ title = "2048!", text = tr("You made the 2048 tile. Keep going for a higher score?"),
      buttons = { { label = tr("New game"), on_tap = function() new_game(); board:redraw("full") end }, { label = tr("Keep going") } } }
  elseif not can_move() then
    ui.dialog{ title = tr("No more moves"), text = trf("Score %s", st.score) .. (st.score >= (st.best[st.size] or 0) and tr(" · a new best") or ""),
      buttons = { { label = tr("Undo the last move"), on_tap = function()
          if st.prev then st.grid, st.score = st.prev.grid, st.prev.score; st.prev = nil; save(); board:redraw("text") end end },
        { label = tr("New game"), on_tap = function() new_game(); board:redraw("full") end } } }
  end
end

function board:on_swipe(d) if move(d) then after_move() end end

local Bar = ui.class(ui.View)
function Bar:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  -- arrows (for people who prefer tapping) and the buttons
  local cx, cy, a = W // 2, self.y + 140, 100
  self.arrows = { up = { cx - a // 2, cy - a - 10 }, down = { cx - a // 2, cy + 10 }, left = { cx - a - a // 2 - 20, cy - a // 2 }, right = { cx + a // 2 + 20, cy - a // 2 } }
  for d, p in pairs(self.arrows) do
    S.rrect_outline(p[1], p[2], a, a, 20, 3, ui.BLACK)
    local mx, my = p[1] + a // 2, p[2] + a // 2
    if d == "up" then S.triangle(mx - 24, my + 12, mx + 24, my + 12, mx, my - 18, ui.BLACK)
    elseif d == "down" then S.triangle(mx - 24, my - 12, mx + 24, my - 12, mx, my + 18, ui.BLACK)
    elseif d == "left" then S.triangle(mx + 12, my - 24, mx + 12, my + 24, mx - 18, my, ui.BLACK)
    else S.triangle(mx - 12, my - 24, mx - 12, my + 24, mx + 18, my, ui.BLACK) end
  end
  local labels = { tr("New"), tr("Undo"), tr("Size") }
  self.b = {}
  for i, l in ipairs(labels) do
    local x, y = i == 1 and 40 or i == 2 and 40 or W - 40 - 220, i == 2 and cy + 20 or cy - 100
    if i == 3 then y = cy - 40 end
    S.rrect_outline(x, y, 220, 84, 42, 3, ui.BLACK)
    local f = ui.font(28, true)
    S.text(x + (220 - f:width(l)) // 2, y + (84 - f:height()) // 2, l, f)
    self.b[i] = { x = x, y = y, w = 220, h = 84 }
  end
end
function Bar:on_tap(x, y)
  for d, p in pairs(self.arrows or {}) do
    if x >= p[1] and x < p[1] + 100 and y >= p[2] and y < p[2] + 100 then if move(d) then after_move() end return end
  end
  for i, r in ipairs(self.b or {}) do
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then
      if i == 1 then ui.confirm{ title = tr("Start a new game?"), ok = tr("New game"), on_ok = function() new_game(); board:redraw("full") end }
      elseif i == 2 then
        if st.prev then st.grid, st.score = st.prev.grid, st.prev.score; st.prev = nil; save(); board:redraw("text")
        else ui.toast(tr("Only the last move can be undone"), 1500) end
      else
        ui.choose{ title = tr("Board size"), selected = st.size, options = {
          { id = 4, label = "4 x 4", sub = tr("The classic game") }, { id = 5, label = "5 x 5", sub = tr("More room") }, { id = 6, label = "6 x 6", sub = tr("A long game") } },
          on_choose = function(v) new_game(v); ui.redraw_all("full") end }
      end
      return
    end
  end
end

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(board)
root:add(Bar{ x = 0, y = BY + BOARD + 20, w = W, h = H - (BY + BOARD + 20) })
ui.set_root(root)
ui.run{ on_quit = save, on_swipe = function(d) if move(d) then after_move() end end }

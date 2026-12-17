--[[
Snake - a GlyphexOS game made for E Ink.

Steer with swipes or the four buttons; eat the dots, grow, do not bite
yourself. Only the squares that change are redrawn, with the fast black and
white update, so the snake moves smoothly on the panel. Speeds Relaxed,
Normal and Fast, walls or a board that wraps around, pause, best scores.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H

local COLS, ROWS, CELL = 20, 19, 52
local GX, GY = (W - COLS * CELL) // 2, 110
local SPEEDS = { relaxed = { tr("Relaxed"), 700 }, normal = { tr("Normal"), 480 }, fast = { tr("Fast"), 320 } }

local st = { speed = "normal", walls = true, best = {} }
do
  local t = gx.fs.read("snake.txt")
  for line in (t or ""):gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k == "speed" then st.speed = SPEEDS[v] and v or "normal"
    elseif k == "walls" then st.walls = v == "1"
    elseif k and k:sub(1, 5) == "best_" then st.best[k:sub(6)] = tonumber(v) end
  end
end
local function save()
  local t = { "speed=" .. st.speed, "walls=" .. (st.walls and 1 or 0) }
  for k, v in pairs(st.best) do t[#t + 1] = "best_" .. k .. "=" .. v end
  gx.fs.write("snake.txt", table.concat(t, "\n") .. "\n")
end
local function best_key() return st.speed .. (st.walls and "_walls" or "_wrap") end

local snake, dir, next_dir, food, alive, paused, score, timer, occupied

local function cell_rect(c, r) return GX + c * CELL, GY + r * CELL end

local function draw_cell(c, r, what)
  local x, y = cell_rect(c, r)
  S.fill(x, y, CELL, CELL, ui.WHITE)
  if what == "body" then S.rrect(x + 3, y + 3, CELL - 6, CELL - 6, 10, ui.BLACK)
  elseif what == "head" then
    S.rrect(x + 1, y + 1, CELL - 2, CELL - 2, 14, ui.BLACK)
    local ex, ey = dir[1], dir[2]
    local cx, cy = x + CELL // 2 + ex * 10, y + CELL // 2 + ey * 10
    S.circle(cx - ey * 10, cy - ex * 10, 5, ui.WHITE)
    S.circle(cx + ey * 10, cy + ex * 10, 5, ui.WHITE)
  elseif what == "food" then
    S.circle(x + CELL // 2, y + CELL // 2, CELL // 2 - 8, ui.BLACK)
    S.circle(x + CELL // 2, y + CELL // 2, CELL // 2 - 16, ui.WHITE)
  end
end

local function draw_header()
  S.fill(0, 0, W, GY - 6, ui.WHITE)
  local f = ui.font(30, true)
  S.text(GX, 30, trf("Score %s", score), f)
  local b = trf("Best %s", (st.best[best_key()] or 0)) .. " · " .. SPEEDS[st.speed][1] .. (st.walls and tr(", walls") or tr(", wraps around"))
  S.text(W - GX - ui.font(24):width(b), 36, b, ui.font(24), ui.DARK)
end

local function place_food()
  local free = {}
  for r = 0, ROWS - 1 do for c = 0, COLS - 1 do if not occupied[r * COLS + c] then free[#free + 1] = { c, r } end end end
  if #free == 0 then return nil end
  return free[math.random(#free)]
end

local board

local function draw_all()
  S.fill(0, 0, W, GY + ROWS * CELL + 10, ui.WHITE)
  draw_header()
  S.rect(GX - 6, GY - 6, COLS * CELL + 12, ROWS * CELL + 12, st.walls and 6 or 2, ui.BLACK)
  for i, p in ipairs(snake) do draw_cell(p[1], p[2], i == 1 and "head" or "body") end
  if food then draw_cell(food[1], food[2], "food") end
  if paused or not alive then
    local t = not alive and tr("Game over · tap to play again") or tr("Paused · tap to go on")
    local f = ui.font(36, true)
    local w = f:width(t) + 80
    S.rrect((W - w) // 2, GY + ROWS * CELL // 2 - 50, w, 100, 50, ui.BLACK)
    S.text((W - f:width(t)) // 2, GY + ROWS * CELL // 2 - f:height() // 2, t, f, ui.WHITE)
  end
end

local function stop() if timer then ui.cancel(timer); timer = nil end end

local function step()
  if not alive or paused then return end
  dir = next_dir
  local h = snake[1]
  local nc, nr = h[1] + dir[1], h[2] + dir[2]
  if st.walls then
    if nc < 0 or nr < 0 or nc >= COLS or nr >= ROWS then alive = false end
  else nc, nr = nc % COLS, nr % ROWS end
  local eating = alive and food and nc == food[1] and nr == food[2]
  if alive then
    local tail = snake[#snake]
    if occupied[nr * COLS + nc] and not (not eating and nc == tail[1] and nr == tail[2]) then alive = false end
  end
  if not alive then
    stop()
    local k = best_key()
    if score > (st.best[k] or 0) then st.best[k] = score; save() end
    draw_all()
    S.refresh("text")
    return
  end
  -- the old head becomes body, the new head appears, the tail leaves (unless eating)
  draw_cell(h[1], h[2], "body")
  table.insert(snake, 1, { nc, nr })
  occupied[nr * COLS + nc] = true
  draw_cell(nc, nr, "head")
  if eating then
    score = score + 1
    food = place_food()
    if food then draw_cell(food[1], food[2], "food") end
    draw_header()
  else
    local t = table.remove(snake)
    occupied[t[2] * COLS + t[1]] = nil
    draw_cell(t[1], t[2], nil)
  end
  S.refresh("fast")
end

local function start()
  stop()
  if alive and not paused then timer = ui.every(SPEEDS[st.speed][2], step) end
end

local function reset()
  snake = { { 10, 9 }, { 9, 9 }, { 8, 9 } }
  occupied = {}
  for _, p in ipairs(snake) do occupied[p[2] * COLS + p[1]] = true end
  dir, next_dir = { 1, 0 }, { 1, 0 }
  alive, paused, score = true, false, 0
  food = place_food()
end

local function new_game()
  reset()
  draw_all()
  S.refresh("full")
  start()
end

local function turn(d)
  local v = ({ up = { 0, -1 }, down = { 0, 1 }, left = { -1, 0 }, right = { 1, 0 } })[d]
  if not v or not alive then return end
  if v[1] == -dir[1] and v[2] == -dir[2] then return end          -- no reversing into yourself
  next_dir = v
  if paused then paused = false; draw_all(); S.refresh("text"); start() end
end

local Board = ui.class(ui.View)
function Board:draw_self() draw_all() end
function Board:on_tap(x, y)
  if not alive then new_game() return end
  paused = not paused
  draw_all(); S.refresh("text")
  if paused then stop() else start() end
end
function Board:on_swipe(d) turn(d) end
board = Board{ x = 0, y = 0, w = W, h = GY + ROWS * CELL + 10 }

local Pad = ui.class(ui.View)
function Pad:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local a = 96
  local cx, cy = W // 2, self.y + self.h // 2
  self.k = { up = { cx - a // 2, cy - a - 4 }, down = { cx - a // 2, cy + 4 }, left = { cx - a - a // 2 - 12, cy - a // 2 }, right = { cx + a // 2 + 12, cy - a // 2 } }
  for d, p in pairs(self.k) do
    S.rrect_outline(p[1], p[2], a, a, 22, 3, ui.BLACK)
    local mx, my = p[1] + a // 2, p[2] + a // 2
    if d == "up" then S.triangle(mx - 22, my + 12, mx + 22, my + 12, mx, my - 16, ui.BLACK)
    elseif d == "down" then S.triangle(mx - 22, my - 12, mx + 22, my - 12, mx, my + 16, ui.BLACK)
    elseif d == "left" then S.triangle(mx + 12, my - 22, mx + 12, my + 22, mx - 16, my, ui.BLACK)
    else S.triangle(mx - 12, my - 22, mx - 12, my + 22, mx + 16, my, ui.BLACK) end
  end
  self.opt = { x = 40, y = cy - 42, w = 200, h = 84 }
  S.rrect_outline(40, cy - 42, 200, 84, 42, 3, ui.BLACK)
  S.text(40 + (200 - ui.font(26, true):width(tr("Options"))) // 2, cy - ui.font(26, true):height() // 2, tr("Options"), ui.font(26, true))
end
function Pad:on_tap(x, y)
  for d, p in pairs(self.k or {}) do if x >= p[1] and x < p[1] + 96 and y >= p[2] and y < p[2] + 96 then turn(d) return end end
  local o = self.opt
  if o and x >= o.x and x < o.x + o.w and y >= o.y and y < o.y + o.h then
    paused = alive and true or paused
    stop()
    ui.action_sheet{ title = tr("Snake"), subtitle = SPEEDS[st.speed][1] .. (st.walls and tr(" · walls") or tr(" · wraps around")),
      quick = {
        { label = tr("Relaxed"), icon = "play", fn = function() st.speed = "relaxed"; save(); new_game() end },
        { label = tr("Normal"), icon = "play", fn = function() st.speed = "normal"; save(); new_game() end },
        { label = tr("Fast"), icon = "play", fn = function() st.speed = "fast"; save(); new_game() end },
      },
      items = {
        { label = st.walls and tr("Walls: on") or tr("Walls: off (wraps around)"), icon = "select", fn = function() st.walls = not st.walls; save(); new_game() end },
        { label = tr("New game"), icon = "refresh", fn = new_game },
      } }
  end
end

reset()
local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(board)
root:add(Pad{ x = 0, y = GY + ROWS * CELL + 10, w = W, h = H - (GY + ROWS * CELL + 10) })
ui.set_root(root)
start()
ui.run{
  on_swipe = turn,
  on_sleep = function() paused = true; stop() end,
  on_pause = function() paused = true; stop() end,
  on_resume = function() ui.redraw_all("full") end,
  on_quit = save,
}

--[[
Minesweeper - a GlyphexOS game.

Tap to open a square, hold (or switch to Flag) to mark a mine. Tapping a
number whose mines are all flagged opens the squares around it. The first
square you open is never a mine. Beginner 9x9 (10 mines), Intermediate
13x16 (30), Expert 16x20 (64), or Custom. Best times per level.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H

local LEVELS = {
  { "beginner", tr("Beginner"), 9, 9, 10 },
  { "intermediate", tr("Intermediate"), 13, 16, 30 },
  { "expert", tr("Expert"), 16, 20, 64 },
}
local st = { level = "beginner", best = {}, custom = { cols = 12, rows = 15, mines = 25 } }
do
  local t = gx.fs.read("mines.txt")
  for line in (t or ""):gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k == "level" then st.level = v
    elseif k and k:sub(1, 5) == "best_" then st.best[k:sub(6)] = tonumber(v)
    elseif k == "custom" then local c, r, m = v:match("(%d+),(%d+),(%d+)"); if c then st.custom = { cols = tonumber(c), rows = tonumber(r), mines = tonumber(m) } end end
  end
end
local function save()
  local t = { "level=" .. st.level, string.format("custom=%d,%d,%d", st.custom.cols, st.custom.rows, st.custom.mines) }
  for k, v in pairs(st.best) do t[#t + 1] = "best_" .. k .. "=" .. v end
  gx.fs.write("mines.txt", table.concat(t, "\n") .. "\n")
end

local function dims()
  if st.level == "custom" then return st.custom.cols, st.custom.rows, st.custom.mines, tr("Custom") end
  for _, l in ipairs(LEVELS) do if l[1] == st.level then return l[3], l[4], l[5], l[2] end end
  return 9, 9, 10, tr("Beginner")
end

local cols, rows, mines, lname
local mine, open, flag, count = {}, {}, {}, {}
local state, started_at, finished_ms, flag_mode, opened, flags
local GX, GY, CELL

local function i_of(c, r) return r * cols + c end

local function new_game()
  cols, rows, mines, lname = dims()
  mine, open, flag, count = {}, {}, {}, {}
  state, started_at, finished_ms, opened, flags = "new", nil, nil, 0, 0
  CELL = math.min((W - 40) // cols, (H - 260) // rows)
  GX, GY = (W - CELL * cols) // 2, 110
end
new_game()

local function place_mines(safe)
  local cand = {}
  local sc, sr = safe % cols, safe // cols
  for i = 0, cols * rows - 1 do
    local c, r = i % cols, i // cols
    if math.abs(c - sc) > 1 or math.abs(r - sr) > 1 then cand[#cand + 1] = i end
  end
  for k = #cand, 2, -1 do local j = math.random(k); cand[k], cand[j] = cand[j], cand[k] end
  for k = 1, math.min(mines, #cand) do mine[cand[k]] = true end
  for i = 0, cols * rows - 1 do
    local c, r, n = i % cols, i // cols, 0
    for dr = -1, 1 do for dc = -1, 1 do
      local cc, rr = c + dc, r + dr
      if (dc ~= 0 or dr ~= 0) and cc >= 0 and rr >= 0 and cc < cols and rr < rows and mine[i_of(cc, rr)] then n = n + 1 end
    end end
    count[i] = n
  end
end

local function elapsed()
  if not started_at then return 0 end
  return ((finished_ms or gx.uptime()) - started_at) // 1000
end

local function flood(i)
  local stack = { i }
  while #stack > 0 do
    local k = table.remove(stack)
    if not open[k] and not flag[k] then
      open[k] = true
      opened = opened + 1
      if count[k] == 0 then
        local c, r = k % cols, k // cols
        for dr = -1, 1 do for dc = -1, 1 do
          local cc, rr = c + dc, r + dr
          if cc >= 0 and rr >= 0 and cc < cols and rr < rows then
            local j = i_of(cc, rr)
            if not open[j] and not mine[j] then stack[#stack + 1] = j end
          end
        end end
      end
    end
  end
end

local board
local function finish(won)
  state = won and "won" or "lost"
  finished_ms = gx.uptime()
  local t = elapsed()
  local record = false
  if won and st.level ~= "custom" and (not st.best[st.level] or t < st.best[st.level]) then st.best[st.level] = t; record = true; save() end
  board:redraw("text")
  ui.after(400, function()
    ui.dialog{ title = won and tr("Cleared!") or tr("Boom!"), text = won and (trf("Time %s s", t) .. (record and tr(" · a new best time") or "")) or tr("You opened a mine."),
      buttons = { { label = tr("Look") }, { label = tr("New game"), on_tap = function() new_game(); ui.redraw_all("full") end } } }
  end)
end

local function reveal(i)
  if state == "won" or state == "lost" or flag[i] then return end
  if state == "new" then place_mines(i); state = "play"; started_at = gx.uptime() end
  if open[i] then
    -- chord: all mines around flagged -> open the rest
    local c, r, f = i % cols, i // cols, 0
    for dr = -1, 1 do for dc = -1, 1 do
      local cc, rr = c + dc, r + dr
      if cc >= 0 and rr >= 0 and cc < cols and rr < rows and flag[i_of(cc, rr)] then f = f + 1 end
    end end
    if f ~= count[i] then return end
    for dr = -1, 1 do for dc = -1, 1 do
      local cc, rr = c + dc, r + dr
      if cc >= 0 and rr >= 0 and cc < cols and rr < rows then
        local j = i_of(cc, rr)
        if not open[j] and not flag[j] then
          if mine[j] then open[j] = true; finish(false) return end
          flood(j)
        end
      end
    end end
  elseif mine[i] then open[i] = true; finish(false) return
  else flood(i) end
  if opened == cols * rows - mines then finish(true) return end
  board:redraw("text")
end

local function toggle_flag(i)
  if state == "won" or state == "lost" or open[i] then return end
  flag[i] = not flag[i] or nil
  flags = flags + (flag[i] and 1 or -1)
  board:redraw("fast")
end

local Board = ui.class(ui.View)
function Board:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local f = ui.font(28, true)
  S.text(GX, 24, trf("%s · %s mines left", lname, (mines - flags)), f)
  local t = elapsed() .. " s" .. (st.best[st.level] and (trf("  ·  best %s s", st.best[st.level])) or "")
  S.text(W - GX - ui.font(26):width(t), 26, t, ui.font(26), ui.DARK)
  local nf = ui.font(CELL >= 70 and 48 or CELL >= 56 and 40 or 32, true)
  for i = 0, cols * rows - 1 do
    local x, y = GX + (i % cols) * CELL, GY + (i // cols) * CELL
    if open[i] then
      S.fill(x, y, CELL, CELL, ui.WHITE)
      if mine[i] then
        S.fill(x, y, CELL, CELL, ui.BLACK)
        S.circle(x + CELL // 2, y + CELL // 2, CELL // 4, ui.WHITE)
      elseif count[i] > 0 then
        local s = tostring(count[i])
        S.text(x + (CELL - nf:width(s)) // 2, y + (CELL - nf:height()) // 2, s, nf, count[i] >= 3 and ui.BLACK or 0x33)
      end
    else
      S.fill(x, y, CELL, CELL, 0xC8)
      S.fill(x + 3, y + 3, CELL - 6, CELL - 6, 0xDC)
      if flag[i] then
        local cx, cy = x + CELL // 2, y + CELL // 2
        S.line(cx - 6, cy - CELL // 3, cx - 6, cy + CELL // 3, 4, ui.BLACK)
        S.triangle(cx - 6, cy - CELL // 3, cx + CELL // 4, cy - CELL // 6, cx - 6, cy, ui.BLACK)
        if state == "lost" and not mine[i] then S.line(x + 6, y + 6, x + CELL - 6, y + CELL - 6, 4, ui.BLACK) end
      elseif state == "lost" and mine[i] then
        S.circle(x + CELL // 2, y + CELL // 2, CELL // 4, ui.BLACK)
      end
    end
    S.rect(x, y, CELL, CELL, 1, 0x99)
  end
end
function Board:on_tap(x, y)
  local c, r = (x - GX) // CELL, (y - GY) // CELL
  if c < 0 or r < 0 or c >= cols or r >= rows then return end
  local i = i_of(c, r)
  if flag_mode and not open[i] then toggle_flag(i) else reveal(i) end
end
function Board:on_long_press(x, y)
  local c, r = (x - GX) // CELL, (y - GY) // CELL
  if c < 0 or r < 0 or c >= cols or r >= rows then return end
  toggle_flag(i_of(c, r))
end
board = Board{ x = 0, y = 0, w = W, h = H - 140 }

local Bar = ui.class(ui.View)
function Bar:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local labels = { tr("New game"), flag_mode and tr("Flag: on") or tr("Flag: off"), tr("Level") }
  local bw = (W - 80 - 32) // 3
  self.b = {}
  for i, l in ipairs(labels) do
    local x = 40 + (i - 1) * (bw + 16)
    local on = i == 2 and flag_mode
    S.rrect(x, self.y + 20, bw, 92, 46, on and ui.BLACK or ui.WHITE)
    S.rrect_outline(x, self.y + 20, bw, 92, 46, 3, ui.BLACK)
    local f = ui.font(28, true)
    S.text(x + (bw - f:width(l)) // 2, self.y + 20 + (92 - f:height()) // 2, l, f, on and ui.WHITE or ui.BLACK)
    self.b[i] = { x = x, w = bw }
  end
end
function Bar:on_tap(x)
  for i, r in ipairs(self.b or {}) do
    if x >= r.x and x < r.x + r.w then
      if i == 1 then new_game(); ui.redraw_all("full")
      elseif i == 2 then flag_mode = not flag_mode; self:redraw("fast")
      else
        local opts = {}
        for _, l in ipairs(LEVELS) do opts[#opts + 1] = { id = l[1], label = l[2], sub = trf("%s x %s, %s mines", l[3], l[4], l[5]) .. (st.best[l[1]] and (trf(" · best %s s", st.best[l[1]])) or "") } end
        opts[#opts + 1] = { id = "custom", label = tr("Custom"), sub = trf("%s x %s, %s mines (tap to change)", st.custom.cols, st.custom.rows, st.custom.mines) }
        ui.choose{ title = tr("Level"), options = opts, selected = st.level, on_choose = function(v)
          st.level = v; save()
          if v == "custom" then
            ui.ask_text{ title = tr("Columns, rows, mines"), text = st.custom.cols .. " " .. st.custom.rows .. " " .. st.custom.mines,
              placeholder = "12 15 25", done_label = tr("Play"), on_done = function(t)
                local c, r, m = t:match("(%d+)%D+(%d+)%D+(%d+)")
                c, r, m = tonumber(c), tonumber(r), tonumber(m)
                if c and r and m then
                  c, r = math.max(5, math.min(20, c)), math.max(5, math.min(24, r))
                  st.custom = { cols = c, rows = r, mines = math.max(1, math.min(c * r - 9, m)) }
                  save()
                end
                new_game(); ui.redraw_all("full")
              end }
          else new_game(); ui.redraw_all("full") end
        end }
      end
      return
    end
  end
end

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(board)
root:add(Bar{ x = 0, y = H - 140, w = W, h = 140 })
ui.set_root(root)
ui.every(10000, function() if state == "play" then board:redraw("text") end end)
ui.run{ on_quit = save }

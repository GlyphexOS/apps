--[[
Sudoku - a GlyphexOS game.

Every puzzle is made on the reader and has exactly one solution (checked by
a solver while the clues are removed). Levels: Easy, Medium, Hard, Expert.
Tap a square, then a number; Notes writes small pencil marks instead.
The numbers like the one selected are highlighted, mistakes can be shown at
once or only when you check, a hint fills one square, undo, a timer, and
the best times per level. The game is saved as you play.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H

local LEVELS = { { "easy", tr("Easy"), 40 }, { "medium", tr("Medium"), 33 }, { "hard", tr("Hard"), 28 }, { "expert", tr("Expert"), 24 } }

local st = { level = "medium", grid = nil, given = nil, sol = nil, notes = nil, undo = {}, elapsed = 0,
             best = {}, show_errors = true, done = false, hints = 0 }

local function serialize(v, ind)
  ind = ind or ""
  if type(v) == "table" then
    local o = { "{\n" }
    for k, x in pairs(v) do o[#o + 1] = ind .. "[" .. (type(k) == "number" and k or string.format("%q", k)) .. "]=" .. serialize(x, ind) .. ",\n" end
    return table.concat(o) .. ind .. "}"
  elseif type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
local function save() gx.fs.write("sudoku.lua", "return " .. serialize(st)) end
do
  local t = gx.fs.read("sudoku.lua")
  local f = t and load(t, "s", "t", {})
  local ok, v = pcall(f or function() end)
  if ok and type(v) == "table" then for k, x in pairs(v) do st[k] = x end end
end

-- ---------------------------------------------------------------- solver and generator (cells 1..81)

local ROW, COL, BOX = {}, {}, {}
for i = 1, 81 do
  local r, c = (i - 1) // 9, (i - 1) % 9
  ROW[i], COL[i], BOX[i] = r + 1, c + 1, (r // 3) * 3 + c // 3 + 1
end

-- counts solutions up to limit; fills sol if given
local function solve(g, limit, sol, shuffle)
  local rows, cols, boxes = {}, {}, {}
  for k = 1, 9 do rows[k], cols[k], boxes[k] = 0, 0, 0 end
  for i = 1, 81 do
    local v = g[i]
    if v ~= 0 then
      local bit = 1 << v
      if rows[ROW[i]] & bit ~= 0 or cols[COL[i]] & bit ~= 0 or boxes[BOX[i]] & bit ~= 0 then return 0 end
      rows[ROW[i]] = rows[ROW[i]] | bit; cols[COL[i]] = cols[COL[i]] | bit; boxes[BOX[i]] = boxes[BOX[i]] | bit
    end
  end
  local cells = {}
  for i = 1, 81 do cells[i] = g[i] end
  local count = 0
  local function rec()
    -- the empty cell with the fewest candidates
    local best, bestn, bestmask = nil, 10, 0
    for i = 1, 81 do
      if cells[i] == 0 then
        local used = rows[ROW[i]] | cols[COL[i]] | boxes[BOX[i]]
        local n = 0
        for v = 1, 9 do if used & (1 << v) == 0 then n = n + 1 end end
        if n < bestn then best, bestn, bestmask = i, n, used; if n <= 1 then break end end
      end
    end
    if not best then
      count = count + 1
      if sol and count == 1 then for i = 1, 81 do sol[i] = cells[i] end end
      return count >= limit
    end
    if bestn == 0 then return false end
    local order = { 1, 2, 3, 4, 5, 6, 7, 8, 9 }
    if shuffle then for k = 9, 2, -1 do local j = math.random(k); order[k], order[j] = order[j], order[k] end end
    for _, v in ipairs(order) do
      local bit = 1 << v
      if bestmask & bit == 0 then
        cells[best] = v
        rows[ROW[best]] = rows[ROW[best]] | bit; cols[COL[best]] = cols[COL[best]] | bit; boxes[BOX[best]] = boxes[BOX[best]] | bit
        if rec() then return true end
        rows[ROW[best]] = rows[ROW[best]] & ~bit; cols[COL[best]] = cols[COL[best]] & ~bit; boxes[BOX[best]] = boxes[BOX[best]] & ~bit
        cells[best] = 0
      end
    end
    return false
  end
  rec()
  return count
end

local function generate(clues)
  local empty = {}
  for i = 1, 81 do empty[i] = 0 end
  local full = {}
  solve(empty, 1, full, true)
  local g = {}
  for i = 1, 81 do g[i] = full[i] end
  -- remove in random symmetric pairs while the solution stays unique
  local order = {}
  for i = 1, 41 do order[i] = i end
  for k = #order, 2, -1 do local j = math.random(k); order[k], order[j] = order[j], order[k] end
  local filled = 81
  for _, i in ipairs(order) do
    if filled <= clues then break end
    local j = 82 - i
    local a, bb = g[i], g[j]
    g[i], g[j] = 0, 0
    if solve(g, 2) ~= 1 then g[i], g[j] = a, bb
    else filled = filled - (i == j and 1 or 2) end
  end
  -- then single squares, for the hardest levels
  if filled > clues then
    local cells = {}
    for i = 1, 81 do if g[i] ~= 0 then cells[#cells + 1] = i end end
    for k = #cells, 2, -1 do local j = math.random(k); cells[k], cells[j] = cells[j], cells[k] end
    for _, i in ipairs(cells) do
      if filled <= clues then break end
      local a = g[i]
      g[i] = 0
      if solve(g, 2) ~= 1 then g[i] = a else filled = filled - 1 end
    end
  end
  return g, full
end

-- ---------------------------------------------------------------- game

local sel = nil
local notes_mode = false
local started = gx.uptime()
local tick

local function fmt_time(s) s = math.floor(s); return s >= 3600 and string.format("%d:%02d:%02d", s // 3600, s // 60 % 60, s % 60) or string.format("%d:%02d", s // 60, s % 60) end
local function elapsed() return st.elapsed + (st.done and 0 or (gx.uptime() - started) / 1000) end

local function level_info(id) for _, l in ipairs(LEVELS) do if l[1] == id then return l end end return LEVELS[2] end

local function make_puzzle()
  local g, sol = generate(level_info(st.level)[3])
  st.grid, st.given, st.sol, st.notes, st.undo, st.elapsed, st.done, st.hints = {}, {}, sol, {}, {}, 0, false, 0
  for i = 1, 81 do st.grid[i] = g[i]; st.given[i] = g[i] ~= 0; st.notes[i] = 0 end
  started = gx.uptime()
  sel = nil
  save()
end

local function new_game(level_id)
  st.level = level_id or st.level
  make_puzzle()
  ui.redraw_all("full")
end

local CELLW = 112
local GX = (W - 9 * CELLW) // 2
local GY = 96

local Board = ui.class(ui.View)
function Board:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local lv = level_info(st.level)
  S.text(GX, 24, lv[2] .. (st.hints > 0 and (" · " .. trn("%s hint", "%s hints", st.hints)) or ""), ui.font(28, true))
  local t = fmt_time(elapsed()) .. (st.best[st.level] and (trf("  ·  best %s", fmt_time(st.best[st.level]))) or "")
  S.text(W - GX - ui.font(26):width(t), 26, t, ui.font(26), ui.DARK)
  local selv = sel and st.grid[sel] or 0
  for i = 1, 81 do
    local x, y = GX + (COL[i] - 1) * CELLW, GY + (ROW[i] - 1) * CELLW
    local v = st.grid[i]
    local same = selv ~= 0 and v == selv
    local peer = sel and (ROW[i] == ROW[sel] or COL[i] == COL[sel] or BOX[i] == BOX[sel])
    local bg = i == sel and ui.BLACK or same and 0x99 or peer and 0xE4 or ui.WHITE
    S.fill(x, y, CELLW, CELLW, bg)
    local fg = (i == sel or same) and ui.WHITE or ui.BLACK
    if v ~= 0 then
      local wrong = st.show_errors and not st.given[i] and v ~= st.sol[i]
      local f = ui.font(64, st.given[i])
      local s = tostring(v)
      local g = fg
      if not st.given[i] and i ~= sel and not same then g = 0x44 end       -- your numbers lighter than the clues
      S.text(x + (CELLW - f:width(s)) // 2, y + (CELLW - f:height()) // 2, s, f, g)
      if wrong then S.line(x + 14, y + CELLW - 18, x + CELLW - 14, y + 18, 5, i == sel and ui.WHITE or ui.BLACK) end
    elseif st.notes[i] ~= 0 then
      local f = ui.font(24, true)
      for n = 1, 9 do
        if st.notes[i] & (1 << n) ~= 0 then
          local nx, ny = x + ((n - 1) % 3) * 36 + 10, y + ((n - 1) // 3) * 36 + 4
          S.text(nx + 6, ny, tostring(n), f, i == sel and ui.WHITE or ui.DARK)
        end
      end
    end
  end
  for k = 0, 9 do
    local th = k % 3 == 0 and 6 or 2
    S.fill(GX + k * CELLW - th // 2, GY, th, 9 * CELLW, ui.BLACK)
    S.fill(GX, GY + k * CELLW - th // 2, 9 * CELLW, th, ui.BLACK)
  end
end

local board = Board{ x = 0, y = 0, w = W, h = GY + 9 * CELLW + 10 }

local function check_done()
  for i = 1, 81 do if st.grid[i] ~= st.sol[i] then return end end
  st.done = true
  local t = elapsed()
  st.elapsed = t
  local best = st.best[st.level]
  local record = not best or t < best
  if record and st.hints == 0 then st.best[st.level] = math.floor(t) end
  save()
  ui.after(300, function()
    ui.dialog{ title = tr("Solved!"), text = trf("Time %s", fmt_time(t)) .. (st.hints > 0 and (trf(" with %s hints", st.hints)) or "") .. ((record and st.hints == 0) and tr("\nA new best time.") or ""),
      buttons = { { label = tr("Look") }, { label = tr("New puzzle"), on_tap = function() new_game() end } } }
  end)
end

local function set_cell(i, v, note)
  if st.done or not i or st.given[i] then return end
  st.undo[#st.undo + 1] = { i = i, v = st.grid[i], n = st.notes[i] }
  if #st.undo > 300 then table.remove(st.undo, 1) end
  if note then
    if st.grid[i] ~= 0 then return end
    st.notes[i] = st.notes[i] ~ (1 << v)
  else
    st.grid[i] = st.grid[i] == v and 0 or v
    st.notes[i] = 0
    if st.grid[i] ~= 0 then             -- the same number leaves the notes of the row, column and box
      for j = 1, 81 do
        if ROW[j] == ROW[i] or COL[j] == COL[i] or BOX[j] == BOX[i] then st.notes[j] = st.notes[j] & ~(1 << v) end
      end
    end
  end
  save()
  board:redraw("text")
  check_done()
end

function Board:on_tap(x, y)
  local c, r = (x - GX) // CELLW, (y - GY) // CELLW
  if c < 0 or c > 8 or r < 0 or r > 8 then return end
  local i = r * 9 + c + 1
  if sel == i then sel = nil else sel = i end
  self:redraw("fast")
end

-- number pad and tools
local Pad = ui.class(ui.View)
function Pad:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local kw = (W - 2 * GX) // 9
  self.keys = {}
  local counts = {}
  for i = 1, 81 do local v = st.grid[i]; if v ~= 0 then counts[v] = (counts[v] or 0) + 1 end end
  for n = 1, 9 do
    local x = GX + (n - 1) * kw
    local full = (counts[n] or 0) >= 9
    S.rrect(x + 4, self.y + 8, kw - 8, 104, 18, ui.WHITE)
    S.rrect_outline(x + 4, self.y + 8, kw - 8, 104, 18, 3, full and ui.LIGHT or ui.BLACK)
    local f = ui.font(48, true)
    S.text(x + (kw - f:width(tostring(n))) // 2, self.y + 8 + (104 - f:height()) // 2, tostring(n), f, full and ui.LIGHT or ui.BLACK)
    self.keys[n] = { x = x, y = self.y, w = kw, h = 120 }
  end
  local tools = { notes_mode and tr("Notes: on") or tr("Notes: off"), tr("Erase"), tr("Undo"), tr("Hint"), tr("More") }
  local tw = (W - 2 * GX - 4 * 12) // 5
  self.tools = {}
  for k, l in ipairs(tools) do
    local x = GX + (k - 1) * (tw + 12)
    local on = k == 1 and notes_mode
    S.rrect(x, self.y + 134, tw, 84, 42, on and ui.BLACK or ui.WHITE)
    S.rrect_outline(x, self.y + 134, tw, 84, 42, 3, ui.BLACK)
    local f = ui.font(24, true)
    S.text(x + (tw - f:width(l)) // 2, self.y + 134 + (84 - f:height()) // 2, l, f, on and ui.WHITE or ui.BLACK)
    self.tools[k] = { x = x, y = self.y + 134, w = tw, h = 84 }
  end
end

local function hit(r, x, y) return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

function Pad:on_tap(x, y)
  for n, r in ipairs(self.keys or {}) do
    if hit(r, x, y) then if sel then set_cell(sel, n, notes_mode); self:redraw("text") end return end
  end
  for k, r in ipairs(self.tools or {}) do
    if hit(r, x, y) then
      if k == 1 then notes_mode = not notes_mode; self:redraw("fast")
      elseif k == 2 then if sel and not st.given[sel] then st.grid[sel] = 0; st.notes[sel] = 0; save(); board:redraw("text") end
      elseif k == 3 then
        local u = table.remove(st.undo)
        if u then st.grid[u.i], st.notes[u.i] = u.v, u.n; save(); board:redraw("text"); self:redraw("text") end
      elseif k == 4 then
        local target = sel and not st.given[sel] and st.grid[sel] ~= st.sol[sel] and sel
        if not target then
          for i = 1, 81 do if st.grid[i] ~= st.sol[i] then target = i; break end end
        end
        if target then st.hints = st.hints + 1; sel = target; set_cell(target, st.sol[target], false); self:redraw("text") end
      else
        ui.action_sheet{ title = tr("Sudoku"), subtitle = level_info(st.level)[2],
          quick = {
            { label = tr("Easy"), icon = "play", fn = function() new_game("easy") end },
            { label = tr("Medium"), icon = "play", fn = function() new_game("medium") end },
            { label = tr("Hard"), icon = "play", fn = function() new_game("hard") end },
            { label = tr("Expert"), icon = "play", fn = function() new_game("expert") end },
          },
          items = {
            { label = st.show_errors and tr("Mistakes: shown at once") or tr("Mistakes: hidden"), icon = "check",
              sub = tr("Tap to change"), fn = function() st.show_errors = not st.show_errors; save(); ui.redraw_all("text") end },
            { label = tr("Check the board"), icon = "search", fn = function()
                local wrong = 0
                for i = 1, 81 do if st.grid[i] ~= 0 and st.grid[i] ~= st.sol[i] then wrong = wrong + 1 end end
                ui.toast(wrong == 0 and tr("No mistakes so far") or (trf("%s wrong", trn("%s square is", "%s squares are", wrong))), 2500)
              end },
            { label = tr("Start this puzzle again"), icon = "refresh", fn = function()
                for i = 1, 81 do if not st.given[i] then st.grid[i] = 0; st.notes[i] = 0 end end
                st.undo, st.done = {}, false; save(); ui.redraw_all("text") end },
            { label = tr("Best times"), icon = "stats", sub = (function()
                local t = {}
                for _, l in ipairs(LEVELS) do if st.best[l[1]] then t[#t + 1] = l[2] .. " " .. fmt_time(st.best[l[1]]) end end
                return #t > 0 and table.concat(t, " · ") or tr("None yet") end)(), fn = function() end },
          } }
      end
      return
    end
  end
end

if not st.grid or not st.sol then make_puzzle() end
local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(board)
local pad = Pad{ x = 0, y = GY + 9 * CELLW + 20, w = W, h = H - (GY + 9 * CELLW + 20) }
root:add(pad)
ui.set_root(root)
-- the clock: redrawn once a minute (E Ink)
ui.every(60000, function() if not st.done then board:redraw("text") end end)
ui.run{
  on_quit = function() st.elapsed = elapsed(); save() end,
  on_sleep = function() st.elapsed = elapsed(); started = gx.uptime(); save() end,
  on_wake = function() started = gx.uptime(); ui.redraw_all("full") end,
  on_resume = function() ui.redraw_all("full") end,
}

--[[
Checkers - English, international, Brazilian and Russian rules, against the
computer at five strengths or a friend. Tap a piece, then where it goes; with
several jumps in a row tap each landing square (or the last one, when there
is only one way). Pieces that can move are marked. Saved as you play.
]]

local ui = require("ui")
local game = require("game")
local core = require("checkcore")
local S = gx.screen
local W, H = ui.W, ui.H

local LEVELS = { { id = "1", label = tr("Beginner"), depth = 1, time = 200, noise = 120 }, { id = "2", label = tr("Easy"), depth = 3, time = 400, noise = 50 }, { id = "3", label = tr("Medium"), depth = 5, time = 900, noise = 15 },
  { id = "4", label = tr("Hard"), depth = 9, time = 2500, noise = 0 }, { id = "5", label = tr("Expert"), sub = tr("Thinks up to six seconds"), depth = 40, time = 6000, noise = 0 } }
local RULES = { { id = "english", label = tr("English (American)"), sub = tr("8 × 8, kings move one step, men jump forwards") }, { id = "international", label = tr("International"), sub = tr("10 × 10, flying kings, the longest capture counts") },
  { id = "brazilian", label = tr("Brazilian"), sub = tr("International rules on 8 × 8") }, { id = "russian", label = tr("Russian"), sub = tr("8 × 8, flying kings, any capture, crowned in mid-jump") } }
local st = game.state({ rules = "english", turn = "b", mode = "computer", me = "b", level = "3", log = {}, marks = true })
if not st.board then st.board = core.start(st.rules) end
local function size() return st.rules == "international" and 10 or 8 end
local function first() return st.rules == "english" and "b" or "w" end
local function level() for _, l in ipairs(LEVELS) do if l.id == st.level then return l end end return LEVELS[3] end
local function my_turn() return st.mode == "friend" or st.turn == st.me end

local M, BY = 34, 180
local SIDE = W - 2 * M
local moves, sel, way, last, thinking, hint = {}, nil, {}, nil, false, nil
local root, board, computer
-- the human's men move up the screen
local function flipped() return (st.mode == "computer" and st.me or "w") == "b" end
local function at(sq) local n = size(); local i = flipped() and n * n + 1 - sq or sq; return (i - 1) % n, (i - 1) // n end

local function load_moves() moves = core.moves(st.rules, st.board, st.turn) end
local function other(c) return c == "w" and "b" or "w" end

local function finish(text)
  st.over = true
  local winner = other(st.turn)
  local draw = text ~= nil
  if st.mode == "computer" then game.count(st, st.rules .. st.level, draw and "drawn" or winner == st.me and "won" or "lost") end
  st:save()
  game.over{ title = draw and tr("A draw") or st.mode == "friend" and (winner == "w" and tr("White wins") or tr("Black wins")) or winner == st.me and tr("You win") or tr("The computer wins"),
    text = text or (st.mode == "friend" and "" or tr("No moves are left.")), again = function() root.new() end }
end

local function done(m)
  st.log[#st.log + 1] = { st.board, st.turn, st.quiet or 0 }
  local quiet = #m.caps == 0 and st.board:sub(m.from, m.from):match("%u")
  st.quiet = quiet and (st.quiet or 0) + 1 or 0
  st.board, last, sel, way, hint = m.board, m, nil, {}, nil
  st.turn = other(st.turn)
  load_moves()
  st:save()
  board:redraw("text")
  if #moves == 0 then finish() elseif st.quiet >= 50 then finish(tr("Fifty moves with kings only and no capture.")) elseif not my_turn() then computer() end
end

computer = function()
  thinking = true
  board:redraw("text")
  game.think(function()
    local i = core.think(st.rules, st.board, st.turn, level())
    thinking = false
    if i and moves[i] then done(moves[i]) end
  end)
end

root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(ui.Header{ title = tr("Checkers"), back = false, actions = { { label = tr("New game"), fn = function() root.new() end } } })
local Board = ui.class(ui.View)
Board.no_mirror = true
local function disc(cx, cy, r, c)
  S.circle(cx, cy, r, ui.BLACK)
  if c == "w" or c == "W" then S.circle(cx, cy, r - 4, ui.WHITE); S.circle(cx, cy, r - 14, ui.BLACK, 2) else S.circle(cx, cy, r - 12, ui.WHITE, 2) end
  if c == "W" or c == "B" then
    local g = c == "W" and ui.BLACK or ui.WHITE
    local w = r * 9 // 10
    S.triangle(cx - w // 2, cy - w // 4, cx - w // 2, cy + w // 3, cx, cy + w // 3, g)
    S.triangle(cx + w // 2, cy - w // 4, cx + w // 2, cy + w // 3, cx, cy + w // 3, g)
    S.triangle(cx, cy - w // 3, cx - w // 4, cy + w // 3, cx + w // 4, cy + w // 3, g)
  end
end
-- the moves that begin the way the player has tapped so far
local function fitting()
  local out = {}
  for _, m in ipairs(moves) do
    if m.from == sel then
      local ok = true
      for i, s in ipairs(way) do if m.path[i + 1] ~= s then ok = false break end end
      if ok then out[#out + 1] = m end
    end
  end
  return out
end
function Board:draw_self()
  local n = size()
  local SQ = SIDE // n
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local fs = ui.font(26)
  local cw, cb = select(2, st.board:gsub("[wW]", "")), select(2, st.board:gsub("[bB]", ""))
  local msg = thinking and tr("Thinking…") or st.over and tr("The game is over") or st.mode == "friend" and (st.turn == "b" and tr("Black to play") or tr("White to play")) or (#moves > 0 and #moves[1].caps > 0 and tr("Your turn: you must capture") or tr("Your turn"))
  S.text((W - fs:width(msg)) // 2, 138, msg, fs, ui.DARK)
  S.text(M, 138, "● " .. cb, ui.font(26, true))
  local t = "○ " .. cw
  S.text(W - M - ui.font(26, true):width(t), 138, t, ui.font(26, true))
  S.rect(M - 3, BY - 3, n * SQ + 6, n * SQ + 6, 3, ui.BLACK)
  local can, to = {}, {}
  if my_turn() and not thinking and not st.over then
    for _, m in ipairs(moves) do can[m.from] = true end
    if sel then for _, m in ipairs(fitting()) do to[m.path[#way + 2] or 0] = true; to[m.to] = true end end
  end
  for sq = 1, n * n do
    local c, r = at(sq)
    local x, y = M + c * SQ, BY + r * SQ
    local rr, cc = (sq - 1) // n, (sq - 1) % n
    local dark = (rr + cc) % 2 == 1
    if dark then S.fill(x, y, SQ, SQ, 0xBB) end
    if last and (last.from == sq or last.to == sq) then S.rect(x + 2, y + 2, SQ - 4, SQ - 4, 5, ui.DARK) end
    local p = st.board:sub(sq, sq)
    local cx, cy, rad = x + SQ // 2, y + SQ // 2, SQ // 2 - 10
    if p ~= "." then
      disc(cx, cy, rad, p)
      if sel == sq then S.rect(x + 2, y + 2, SQ - 4, SQ - 4, 8, ui.BLACK)
      elseif can[sq] and st.marks and not sel then S.fill(x + 8, y + SQ - 12, SQ - 16, 6, ui.BLACK) end
    end
    if to[sq] then S.circle(cx, cy, 14, ui.BLACK); S.circle(cx, cy, 8, ui.WHITE) end
    if hint and (hint.from == sq or hint.to == sq) then S.rect(x + 4, y + 4, SQ - 8, SQ - 8, 8, ui.BLACK) end
  end
  local l = ""
  for _, x in ipairs(RULES) do if x.id == st.rules then l = x.label end end
  local rec = l .. (st.mode == "computer" and ("  ·  " .. level().label .. "  ·  " .. game.record(st, st.rules .. st.level)) or "")
  rec = rec:gsub("%s*·%s*$", "")
  S.text((W - ui.font(24):width(rec)) // 2, BY + n * SQ + 8, rec, ui.font(24), ui.DARK)
end
function Board:on_tap(x, y)
  if thinking or st.over or not my_turn() then return end
  local n = size()
  local SQ = SIDE // n
  local c, r = (x - M) // SQ, (y - BY) // SQ
  if c < 0 or r < 0 or c >= n or r >= n then return end
  local sq = r * n + c + 1
  if flipped() then sq = n * n + 1 - sq end
  if sel then
    local f = fitting()
    -- the whole move: its last square, when only one way leads there
    local ends = {}
    for _, m in ipairs(f) do if m.to == sq then ends[#ends + 1] = m end end
    if #ends >= 1 then
      local same = true
      for _, m in ipairs(ends) do if m.board ~= ends[1].board then same = false end end
      if same then done(ends[1]) return end
    end
    for _, m in ipairs(f) do if m.path[#way + 2] == sq then way[#way + 1] = sq; self:redraw("text") return end end
  end
  sel, way = nil, {}
  for _, m in ipairs(moves) do if m.from == sq then sel = sq break end end
  self:redraw("text")
end
board = root:add(Board{ x = 0, y = 112, w = W, h = H - 116 - 112 })

function root.new()
  game.setup{ values = st, options = { { key = "rules", title = tr("Rules"), choices = RULES }, { key = "mode", title = tr("Play against"), choices = { { id = "computer", label = tr("The computer") }, { id = "friend", label = tr("A friend, on this reader") } } },
    { key = "level", title = tr("Strength"), choices = LEVELS, show = function(v) return v.mode == "computer" end }, { key = "me", title = tr("You are"), choices = { { id = "w", label = tr("White") }, { id = "b", label = tr("Black") } }, show = function(v) return v.mode == "computer" end },
    { key = "marks", title = tr("Mark the pieces that can move"), choices = { { id = true, label = tr("Yes") }, { id = false, label = tr("No") } } } },
    on_start = function()
      st.board, st.turn, st.over, st.log, st.quiet = core.start(st.rules), first(), nil, {}, 0
      sel, way, last, hint = nil, {}, nil, nil
      load_moves()
      st:save()
      root:redraw("text")
      if not my_turn() then computer() end
    end }
end
game.bar(root, H - 110, { { label = tr("Undo"), icon = "undo", fn = function()
  if thinking or #st.log == 0 then return end
  local e = table.remove(st.log)
  while st.mode == "computer" and e[2] ~= st.me and #st.log > 0 do e = table.remove(st.log) end
  st.board, st.turn, st.quiet, st.over, sel, way, last, hint = e[1], e[2], e[3], nil, nil, {}, nil, nil
  load_moves(); st:save(); board:redraw("text")
  if not my_turn() then computer() end end },
  { label = tr("Hint"), icon = "star_outline", fn = function()
    if thinking or st.over or not my_turn() then return end
    thinking = true; board:redraw("text")
    game.think(function() local i = core.think(st.rules, st.board, st.turn, { depth = 12, time = 1800 }); thinking = false; hint = i and moves[i]; board:redraw("text") end) end } })

load_moves()
ui.set_root(root)
if not st.over and not my_turn() then computer() end
ui.run{ on_quit = function() st:save() end }

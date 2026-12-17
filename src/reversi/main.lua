--[[
Reversi (Othello) - against the computer at five strengths or a friend on the
same reader. Dots show where you may play; undo, a hint, the last move and
the discs it turned are marked. The game is saved as you play.
]]

local ui = require("ui")
local game = require("game")
local core = require("revcore")
local S = gx.screen
local W, H = ui.W, ui.H

local LEVELS = { { id = "1", label = tr("Beginner"), sub = tr("Sees one move ahead and makes mistakes"), depth = 1, time = 200, noise = 90, exact = 2 }, { id = "2", label = tr("Easy"), depth = 2, time = 300, noise = 40, exact = 6 },
  { id = "3", label = tr("Medium"), depth = 4, time = 800, noise = 10, exact = 9 }, { id = "4", label = tr("Hard"), depth = 7, time = 2000, noise = 0, exact = 12 }, { id = "5", label = tr("Expert"), sub = tr("Thinks up to six seconds, plays the end perfectly"), depth = 30, time = 6000, noise = 0, exact = 16 } }
local st = game.state({ black = "0000000810000000", white = "0000001008000000", turn = "b", mode = "computer", me = "b", level = "3", hints = true, log = {} })

local function level() for _, l in ipairs(LEVELS) do if l.id == st.level then return l end end return LEVELS[3] end
local function sides(t) if t == "b" then return st.black, st.white end return st.white, st.black end
local function set(t, own, other) if t == "b" then st.black, st.white = own, other else st.white, st.black = own, other end end
local function bit(hex, sq) local v = tonumber(hex:sub(16 - sq // 4, 16 - sq // 4), 16); return (v >> (sq % 4)) & 1 == 1 end
local function count(hex) local n = 0; for c in hex:gmatch(".") do local v = tonumber(c, 16); while v > 0 do n = n + v % 2; v = v // 2 end end return n end

local M = 34
local SQ = (W - 2 * M) // 8
local BY = 192
local legal, last, turned, hint, thinking, note = {}, nil, {}, nil, false, nil

local function refresh_legal()
  legal = {}
  for _, s in ipairs(core.legal(sides(st.turn))) do legal[s] = true end
end
local function my_turn() return st.mode == "friend" or st.turn == st.me end
local root, board
local computer

local function finish()
  local b, w = count(st.black), count(st.white)
  st.over = true
  local title = b == w and tr("A draw") or st.mode == "friend" and (b > w and tr("Black wins") or tr("White wins")) or ((b > w) == (st.me == "b") and tr("You win") or tr("The computer wins"))
  if st.mode == "computer" then game.count(st, st.level, b == w and "drawn" or (b > w) == (st.me == "b") and "won" or "lost") end
  st:save()
  game.over{ title = title, text = trf("Black %d, white %d", b, w), again = function() root.new() end }
end

local function next_turn()
  st.turn = st.turn == "b" and "w" or "b"
  refresh_legal()
  note = nil
  if not next(legal) then
    local who = st.turn
    st.turn = st.turn == "b" and "w" or "b"
    refresh_legal()
    if not next(legal) then board:redraw("text"); finish() return end
    note = who == "b" and tr("Black cannot move and passes") or tr("White cannot move and passes")
  end
  st:save()
  board:redraw("text")
  if not my_turn() then computer() end
end

local function play(sq)
  local own, other = sides(st.turn)
  local o2, t2, f = core.play(own, other, sq)
  if not o2 then return end
  st.log[#st.log + 1] = { st.black, st.white, st.turn }
  set(st.turn, o2, t2)
  last, hint, turned = sq, nil, {}
  for _, s in ipairs(f) do turned[s] = true end
  next_turn()
end

computer = function()
  thinking = true
  board:redraw("text")
  game.think(function()
    local own, other = sides(st.turn)
    local l = level()
    local sq = core.think(own, other, l)
    thinking = false
    if sq then play(sq) end
  end)
end

root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(ui.Header{ title = tr("Reversi"), back = false, actions = { { label = tr("New game"), fn = function() root.new() end } } })
local Board = ui.class(ui.View)
Board.no_mirror = true
function Board:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  -- who has how many
  local f, fs = ui.font(44, true), ui.font(24)
  local nb, nw = count(st.black), count(st.white)
  S.circle(M + 34, 160, 28, ui.BLACK)
  S.text(M + 78, 160 - f:height() // 2, tostring(nb), f)
  S.circle(W - M - 34, 160, 28, ui.BLACK, 4)
  local t = tostring(nw)
  S.text(W - M - 78 - f:width(t), 160 - f:height() // 2, t, f)
  local msg = thinking and tr("Thinking…") or note or st.over and tr("The game is over") or st.mode == "friend" and (st.turn == "b" and tr("Black to play") or tr("White to play")) or tr("Your turn")
  S.text((W - fs:width(msg)) // 2, 148, msg, fs, ui.DARK)
  S.fill(M, BY, 8 * SQ, 8 * SQ, 0xDD)
  for i = 0, 8 do S.fill(M + i * SQ - 1, BY, 3, 8 * SQ + 2, ui.BLACK); S.fill(M, BY + i * SQ - 1, 8 * SQ + 2, 3, ui.BLACK) end
  for sq = 0, 63 do
    local cx, cy = M + (sq % 8) * SQ + SQ // 2 + 1, BY + (sq // 8) * SQ + SQ // 2 + 1
    local b, w = bit(st.black, sq), bit(st.white, sq)
    if b or w then
      S.circle(cx, cy, SQ // 2 - 10, ui.BLACK)
      if w then S.circle(cx, cy, SQ // 2 - 14, ui.WHITE) end
      if sq == last then S.circle(cx, cy, 12, w and ui.BLACK or ui.WHITE) elseif turned[sq] then S.circle(cx, cy, 8, w and ui.GRAY or ui.GRAY) end
    elseif legal[sq] and my_turn() and not thinking and (st.hints or hint == sq) then
      if hint == sq then S.circle(cx, cy, SQ // 2 - 12, ui.BLACK, 6) else S.circle(cx, cy, 9, ui.DARK) end
    end
  end
  local r = st.mode == "computer" and (level().label .. "  ·  " .. game.record(st, st.level)) or tr("Two players")
  r = r:gsub("%s*·%s*$", "")
  S.text((W - fs:width(r)) // 2, BY + 8 * SQ + 8, r, fs, ui.DARK)
end
function Board:on_tap(x, y)
  if thinking or st.over or not my_turn() then return end
  local c, r = (x - M) // SQ, (y - BY) // SQ
  if c < 0 or c > 7 or r < 0 or r > 7 then return end
  if legal[r * 8 + c] then play(r * 8 + c) end
end
board = root:add(Board{ x = 0, y = 112, w = W, h = H - 116 - 112 })

local function undo()
  if thinking or #st.log == 0 then return end
  local e = table.remove(st.log)
  while st.mode == "computer" and e[3] ~= st.me and #st.log > 0 do e = table.remove(st.log) end
  st.black, st.white, st.turn, st.over = e[1], e[2], e[3], nil
  last, turned, hint, note = nil, {}, nil, nil
  refresh_legal()
  st:save()
  board:redraw("text")
  if not my_turn() then computer() end
end
function root.new()
  game.setup{ values = st, options = { { key = "mode", title = tr("Play against"), choices = { { id = "computer", label = tr("The computer") }, { id = "friend", label = tr("A friend, on this reader") } } },
    { key = "level", title = tr("Strength"), choices = LEVELS, show = function(v) return v.mode == "computer" end },
    { key = "me", title = tr("You are"), choices = { { id = "b", label = tr("Black (begins)") }, { id = "w", label = tr("White") } }, show = function(v) return v.mode == "computer" end },
    { key = "hints", title = tr("Show where one can play"), choices = { { id = true, label = tr("Yes") }, { id = false, label = tr("No") } } } },
    on_start = function()
      st.black, st.white, st.turn, st.over, st.log = "0000000810000000", "0000001008000000", "b", nil, {}
      last, turned, hint, note = nil, {}, nil, nil
      refresh_legal()
      st:save()
      root:redraw("text")
      if not my_turn() then computer() end
    end }
end
game.bar(root, H - 110, { { label = tr("Undo"), icon = "undo", fn = undo }, { label = tr("Hint"), icon = "star_outline", fn = function()
  if thinking or st.over or not my_turn() then return end
  thinking = true
  board:redraw("text")
  game.think(function()
    local own, other = sides(st.turn)
    hint = core.think(own, other, { depth = 8, time = 1500, exact = 12 })
    thinking = false
    board:redraw("text") end) end },
  { label = tr("Rules"), icon = "info", fn = function() ui.dialog{ title = tr("Reversi"), text = tr("Place a disc so that a row of the other colour lies between it and another disc of yours: they all turn to your colour. Whoever cannot do that passes. When nobody can move, the one with more discs wins. Corners are never turned back."), buttons = { { label = tr("OK") } } } end } })

refresh_legal()
ui.set_root(root)
if not st.over and not my_turn() then computer() end
ui.run{ on_quit = function() st:save() end }

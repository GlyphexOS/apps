--[[
Go - 9 x 9, 13 x 13 and 19 x 19, against the computer at five strengths or a
friend. Area scoring with a suggestion which stones are dead, handicap and
komi as you like, undo, a hint. Saved as you play.
]]

local ui = require("ui")
local game = require("game")
local core = require("gocore")
local S = gx.screen
local W, H = ui.W, ui.H

local LEVELS = { { id = "1", label = tr("Beginner"), playouts = 40, time = 1500, noise = 40 }, { id = "2", label = tr("Easy"), playouts = 250, time = 2500, noise = 15 }, { id = "3", label = tr("Medium"), playouts = 1500, time = 4000 },
  { id = "4", label = tr("Hard"), playouts = 6000, time = 7000 }, { id = "5", label = tr("Expert"), sub = tr("Thinks up to twelve seconds a move"), time = 12000 } }
local st = game.state({ size = 9, board = ("."):rep(81), turn = "x", mode = "computer", me = "x", level = "2", komi = 7, handicap = 0, log = {}, capx = 0, capo = 0, marks = false })

local function level() for _, l in ipairs(LEVELS) do if l.id == st.level then return l end end return LEVELS[2] end
local function other(c) return c == "x" and "o" or "x" end
local function my_turn() return st.mode == "friend" or st.turn == st.me end

local root, board, pass_btn
local thinking, hint, owners, pending = false, nil, nil, nil
local M, BY = 30, 180
local SIDE = W - 2 * M
local legal
local function load_legal() legal = core.legal(st.size, st.board, st.turn, st.prev) end

local function result()
  local lead, own = core.score(st.size, st.board, st.komi)
  owners = own
  st.over = true
  local win = lead > 0 and "x" or lead < 0 and "o" or nil
  if st.mode == "computer" and not st.counted then st.counted = true; game.count(st, st.size .. "-" .. st.level, win == nil and "drawn" or win == st.me and "won" or "lost") end
  st:save()
  board:redraw("text")
  local a = math.abs(lead)
  game.over{ title = win == nil and tr("A draw") or st.mode == "friend" and (win == "x" and tr("Black wins") or tr("White wins")) or win == st.me and tr("You win") or tr("The computer wins"),
    text = (a == math.floor(a) and trf("By %d points.", a) or trf("By %s points.", ("%.1f"):format(a))) .. "\n\n" .. tr("Area scoring: living stones and the places they surround. The small squares on the board show who gets what; stones with the other colour's square are taken as dead."), again = function() root.new() end }
end

local computer
local function after_move()
  hint, pending, owners = nil, nil, nil
  load_legal()
  st:save()
  board:redraw("text")
  if (st.passes or 0) >= 2 then result() elseif not my_turn() then computer() end
end
local function remember() st.log[#st.log + 1] = { st.board, st.turn, st.prev or "", st.last or 0, st.capx, st.capo, st.passes or 0 } end
local function play(p)
  local b, n = core.play(st.size, st.board, st.turn, p)
  if not b then return false end
  remember()
  st.prev, st.board, st.last, st.passes = st.board, b, p, 0
  if st.turn == "x" then st.capx = st.capx + n else st.capo = st.capo + n end
  st.turn = other(st.turn)
  after_move()
  return true
end
local function pass()
  remember()
  st.passes = (st.passes or 0) + 1
  st.prev, st.last = nil, 0
  local who = st.turn
  st.turn = other(st.turn)
  if st.mode == "computer" and who ~= st.me then ui.toast(tr("The computer passes"), 2500) end
  after_move()
end
computer = function()
  thinking = true
  board:redraw("text")
  game.think(function()
    local l = level()
    local p, rate = core.think(st.size, st.board, st.turn, { time = l.time, playouts = l.playouts, komi = st.komi, ko = st.prev, last = st.last, noise = l.noise })
    thinking = false
    -- hopeless: give up; nothing left to gain after the other passed: pass too
    local stones = #st.log
    if p ~= 0 and (st.passes or 0) == 1 then
      local lead = core.score(st.size, st.board, st.komi, 120)
      if (st.turn == "x" and lead > 0) or (st.turn == "o" and lead < 0) then pass() return end
    end
    if p == 0 then pass()
    elseif rate < 0.04 and stones > st.size * 4 then
      st.over = true
      if not st.counted then st.counted = true; game.count(st, st.size .. "-" .. st.level, "won") end
      st:save(); board:redraw("text")
      game.over{ title = tr("You win"), text = tr("The computer gives up."), again = function() root.new() end }
    elseif not play(p) then pass() end
  end)
end

root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(ui.Header{ title = tr("Go"), back = false, actions = { { label = tr("New game"), fn = function() root.new() end } } })
local Board = ui.class(ui.View)
Board.no_mirror = true
local STARS = { [9] = { { 3, 3 }, { 7, 3 }, { 5, 5 }, { 3, 7 }, { 7, 7 } }, [13] = { { 4, 4 }, { 10, 4 }, { 7, 7 }, { 4, 10 }, { 10, 10 } }, [19] = { { 4, 4 }, { 10, 4 }, { 16, 4 }, { 4, 10 }, { 10, 10 }, { 16, 10 }, { 4, 16 }, { 10, 16 }, { 16, 16 } } }
function Board:geo() local n = st.size; local c = SIDE // n; return n, c, M + (SIDE - c * n) // 2 + c // 2, BY + c // 2 end
function Board:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local n, c, ox, oy = self:geo()
  local fs, fb = ui.font(24), ui.font(26, true)
  local msg = thinking and tr("Thinking…") or st.over and tr("The game is over") or pending and tr("Tap again to play there") or st.mode == "friend" and (st.turn == "x" and tr("Black to play") or tr("White to play")) or tr("Your turn")
  S.text((W - fs:width(msg)) // 2, 138, msg, fs, ui.DARK)
  S.circle(M + 20, 154, 16, ui.BLACK); S.text(M + 46, 138, trf("took %d", st.capx), fb)
  local t = trf("took %d", st.capo)
  S.text(W - M - 46 - fb:width(t), 138, t, fb); S.circle(W - M - 20, 154, 16, ui.BLACK, 3)
  S.fill(ox - c // 2, oy - c // 2, n * c, n * c, 0xE6)
  for i = 0, n - 1 do
    local th = (i == 0 or i == n - 1) and 3 or 2
    S.fill(ox, oy + i * c - 1, (n - 1) * c + 1, th, ui.BLACK); S.fill(ox + i * c - 1, oy, th, (n - 1) * c + 1, ui.BLACK)
  end
  for _, s in ipairs(STARS[n] or {}) do S.circle(ox + (s[1] - 1) * c, oy + (s[2] - 1) * c, n == 19 and 5 or 8, ui.BLACK) end
  local r = c // 2 - 1
  for i = 1, n * n do
    local x, y = ox + ((i - 1) % n) * c, oy + ((i - 1) // n) * c
    local v = st.board:sub(i, i)
    if v ~= "." then
      S.circle(x, y, r, ui.BLACK)
      if v == "o" then S.circle(x, y, r - 3, ui.WHITE) end
      if st.last == i then S.circle(x, y, r // 2, v == "o" and ui.BLACK or ui.WHITE, 3) end
    end
    if owners then
      local o = owners:sub(i, i)
      if o ~= "." and o ~= v then local q = c // 5; S.fill(x - q, y - q, 2 * q, 2 * q, ui.BLACK); if o == "o" then S.fill(x - q + 3, y - q + 3, 2 * q - 6, 2 * q - 6, ui.WHITE) end end
    end
    if hint == i then S.circle(x, y, r, ui.BLACK, 5) end
    if pending == i then S.circle(x, y, r, st.turn == "x" and ui.DARK or ui.BLACK, st.turn == "x" and r or 4); S.circle(x, y, r + 4, ui.BLACK, 3) end
  end
  local rec = n .. " × " .. n .. "  ·  " .. trf("komi %s", st.komi) .. (st.mode == "computer" and ("  ·  " .. level().label .. "  ·  " .. game.record(st, n .. "-" .. st.level)) or "")
  rec = rec:gsub("%s*·%s*$", "")
  S.text((W - fs:width(rec)) // 2, BY + SIDE + 8, rec, fs, ui.DARK)
end
function Board:on_tap(x, y)
  if thinking or st.over or not my_turn() then return end
  local n, c, ox, oy = self:geo()
  local cx, cy = (x - ox + c // 2) // c, (y - oy + c // 2) // c
  if cx < 0 or cy < 0 or cx >= n or cy >= n then return end
  local p = cy * n + cx + 1
  if st.board:sub(p, p) ~= "." then return end
  if not legal[p] then ui.toast(st.prev and core.play(st.size, st.board, st.turn, p) and tr("Ko: play somewhere else first") or tr("That stone would have no liberties"), 2000) return end
  -- on the big boards the points are small: a first tap shows, a second one plays
  if n > 9 and pending ~= p then pending = p; self:redraw("text") return end
  play(p)
end
board = root:add(Board{ x = 0, y = 112, w = W, h = H - 116 - 112 })

function root.new()
  local kc, hc = {}, { { id = 0, label = tr("None") } }
  for _, k in ipairs({ 0, 0.5, 5.5, 6, 6.5, 7, 7.5 }) do kc[#kc + 1] = { id = k, label = tostring(k) } end
  for i = 2, 9 do hc[#hc + 1] = { id = i, label = trf("%d stones for Black", i) } end
  game.setup{ values = st, options = { { key = "size", title = tr("Board"), choices = { { id = 9, label = "9 × 9", sub = tr("A quarter of an hour") }, { id = 13, label = "13 × 13" }, { id = 19, label = "19 × 19" } } },
    { key = "mode", title = tr("Play against"), choices = { { id = "computer", label = tr("The computer") }, { id = "friend", label = tr("A friend, on this reader") } } },
    { key = "level", title = tr("Strength"), choices = LEVELS, show = function(v) return v.mode == "computer" end }, { key = "me", title = tr("You are"), choices = { { id = "x", label = tr("Black (begins)") }, { id = "o", label = tr("White") } }, show = function(v) return v.mode == "computer" end },
    { key = "handicap", title = tr("Handicap"), choices = hc }, { key = "komi", title = tr("Komi"), sub = tr("Points White gets for playing second"), choices = kc } },
    on_start = function()
      local n = st.size
      local b = {}
      for i = 1, n * n do b[i] = "." end
      st.turn = "x"
      if st.handicap > 0 then
        local a, z, m = n > 9 and 4 or 3, n > 9 and n - 3 or n - 2, (n + 1) // 2
        local at = { { z, a }, { a, z }, { z, z }, { a, a }, { a, m }, { z, m }, { m, a }, { m, z } }
        local k = st.handicap
        local odd = k >= 5 and k % 2 == 1
        for i = 1, math.min(8, odd and k - 1 or k) do b[(at[i][2] - 1) * n + at[i][1]] = "x" end
        if odd then b[(m - 1) * n + m] = "x" end
        st.turn = "o"
        st.komi = 0.5
      end
      st.board, st.over, st.counted, st.log, st.prev, st.last, st.capx, st.capo, st.passes = table.concat(b), nil, nil, {}, nil, 0, 0, 0, 0
      owners, hint, pending = nil, nil, nil
      load_legal(); st:save(); root:redraw("text")
      if not my_turn() then computer() end
    end }
end
game.bar(root, H - 110, {
  { label = tr("Pass"), icon = "send", fn = function() if not thinking and not st.over and my_turn() then ui.confirm{ title = tr("Pass?"), text = tr("When both pass one after the other, the game ends and is counted."), ok = tr("Pass"), on_ok = pass } end end },
  { label = tr("Undo"), icon = "undo", fn = function()
    if thinking or #st.log == 0 then return end
    local e = table.remove(st.log)
    while st.mode == "computer" and e[2] ~= st.me and #st.log > 0 do e = table.remove(st.log) end
    st.board, st.turn, st.prev, st.last, st.capx, st.capo, st.passes, st.over = e[1], e[2], e[3] ~= "" and e[3] or nil, e[4], e[5], e[6], e[7], nil
    owners, hint, pending = nil, nil, nil
    load_legal(); st:save(); board:redraw("text")
    if not my_turn() then computer() end end },
  { label = tr("Hint"), icon = "star_outline", fn = function()
    if thinking or st.over or not my_turn() then return end
    thinking = true; board:redraw("text")
    game.think(function()
      local p = core.think(st.size, st.board, st.turn, { time = 3000, komi = st.komi, ko = st.prev, last = st.last })
      thinking = false; hint = p ~= 0 and p or nil
      if p == 0 then ui.toast(tr("Nothing left to gain: pass."), 2500) end
      board:redraw("text") end) end },
  { label = tr("Count"), icon = "stats", fn = function()
    if thinking then return end
    if owners then owners = nil; board:redraw("text") return end
    local lead, own = core.score(st.size, st.board, st.komi)
    owners = own; board:redraw("text")
    ui.toast(lead == 0 and tr("Even") or lead > 0 and trf("Black leads by %s", math.abs(lead)) or trf("White leads by %s", math.abs(lead)), 3500) end },
  { label = tr("Rules"), icon = "info", fn = function() ui.dialog{ title = tr("Go"), text = tr("Players take turns placing a stone on a point. Connected stones without an empty point next to them are taken off. A position may not be repeated at once (ko). Pass when there is nothing left to gain; after two passes whoever holds more of the board wins, White getting the komi on top."), buttons = { { label = tr("OK") } } } end } })

load_legal()
ui.set_root(root)
if not st.over and not my_turn() then computer() end
ui.run{ on_quit = function() st:save() end }

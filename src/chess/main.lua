--[[
Chess - a GlyphexOS game.

Play the computer (Easy, Medium, Hard, or Custom: depth, thinking time,
randomness, mistakes, contempt and style) or a friend on the same reader.
Tap a piece, then where it goes (dots show the legal squares). Undo, a hint,
flip the board, the moves so far, wins and losses per level. The game is
saved as you play.

The engine is C (native/engine.c -> lib/chesscore.so): alpha-beta with a
transposition table, quiescence search, null move, late-move reductions and
a tapered evaluation. Its move generator is checked by perft.
]]

local ui = require("ui")
local C = require("chesscore")
local S = gx.screen
local W, H = ui.W, ui.H

local START = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
local LEVELS = {
  easy   = { name = tr("Easy"), depth = 2, time = 600, noise = 150, mistakes = 15, contempt = 0, book = true },
  medium = { name = tr("Medium"), depth = 5, time = 1500, noise = 35, mistakes = 3, contempt = 10, book = true },
  hard   = { name = tr("Hard"), depth = 64, time = 5000, noise = 0, mistakes = 0, contempt = 15, book = true },
}
local CUSTOM_DEFAULT = { name = tr("Custom"), depth = 8, time = 3000, noise = 0, mistakes = 0, contempt = 10, mobility = 100,
                         king_safety = 100, pawns = 100, style = 100, book = true }

-- ---------------------------------------------------------------- state

local st = { moves = {}, fen = START, human = "w", mode = "computer", level = "medium", flip = false,
             custom = nil, stats = {}, show_coords = true }

local function serialize(v, ind)
  ind = ind or ""
  if type(v) == "table" then
    local o = { "{\n" }
    for k, x in pairs(v) do
      o[#o + 1] = ind .. "  [" .. (type(k) == "number" and k or string.format("%q", k)) .. "] = " .. serialize(x, ind .. "  ") .. ",\n"
    end
    return table.concat(o) .. ind .. "}"
  elseif type(v) == "string" then return string.format("%q", v) end
  return tostring(v)
end
local function save() gx.fs.write("game.lua", "return " .. serialize(st)) end
do
  local t = gx.fs.read("game.lua")
  local f = t and load(t, "game", "t", {})
  local ok, v = pcall(f or function() end)
  if ok and type(v) == "table" then for k, x in pairs(v) do st[k] = x end end
  st.custom = st.custom or {}
  for k, x in pairs(CUSTOM_DEFAULT) do if st.custom[k] == nil then st.custom[k] = x end end
  st.stats = st.stats or {}
end

local function level() return st.level == "custom" and st.custom or LEVELS[st.level] or LEVELS.medium end

local function replay()
  C.fen(st.fen or START)
  local good = {}
  for _, m in ipairs(st.moves) do if C.play(m) then good[#good + 1] = m else break end end
  st.moves = good
end
replay()

-- ---------------------------------------------------------------- the view

local BOARD = 1024
local SQ = BOARD // 8
local BX = (W - BOARD) // 2
local BY = 104
local sel, targets, last_from, last_to, hint = nil, {}, nil, nil, nil
local thinking = false
local message
local san_list = {}

local pieces = {}
local function piece_img(code)
  if code == "" then return nil end
  local key = (code:upper() == code and "w" or "b") .. code:lower()
  if pieces[key] == nil then
    local img = gx.image.load("pkg:pieces/" .. key .. ".png")
    pieces[key] = img and img:fit(SQ - 10, SQ - 10) or false
  end
  return pieces[key] or nil
end

-- square index 0..63 (a1 = 0) -> screen position
local function sq_xy(i)
  local f, r = i % 8, i // 8
  if st.flip then f, r = 7 - f, 7 - r end
  return BX + f * SQ, BY + (7 - r) * SQ
end
local function xy_sq(x, y)
  local f, r = (x - BX) // SQ, 7 - (y - BY) // SQ
  if f < 0 or f > 7 or r < 0 or r > 7 then return nil end
  if st.flip then f, r = 7 - f, 7 - r end
  return r * 8 + f
end

local function sq_name(i) return string.char(97 + i % 8) .. (i // 8 + 1) end

local function rebuild_san()
  san_list = {}
  C.fen(st.fen or START)
  for _, m in ipairs(st.moves) do san_list[#san_list + 1] = C.play(m) or m end
end
rebuild_san()

local function result_text(s)
  if s.state == "checkmate" then
    local winner = s.turn == "w" and "b" or "w"
    if st.mode == "two" then return trf("%s wins by checkmate", (winner == "w" and tr("White") or tr("Black"))) end
    return winner == st.human and tr("Checkmate: you win!") or tr("Checkmate: the computer wins")
  end
  return ({ stalemate = tr("Draw: stalemate"), fifty = tr("Draw: 50 moves without a capture or pawn move"),
            material = tr("Draw: not enough pieces to mate"), repetition = tr("Draw: the same position three times") })[s.state]
end

local Board = ui.class(ui.View)
Board.no_mirror = true   -- a board is never turned around (right-to-left languages)

function Board:draw_square(i)
  local x, y = sq_xy(i)
  local light = ((i % 8) + (i // 8)) % 2 == 1
  S.fill(x, y, SQ, SQ, light and ui.WHITE or 0xB4)
  if i == last_from or i == last_to then S.rect(x + 3, y + 3, SQ - 6, SQ - 6, 5, 0x55) end
  if hint and (i == hint.from or i == hint.to) then S.rect(x + 2, y + 2, SQ - 4, SQ - 4, 8, ui.BLACK) end
  if i == sel then S.rect(x, y, SQ, SQ, 8, ui.BLACK) end
  local b = self.board
  local img = piece_img(b[i] or "")
  if img then S.image(img, x + (SQ - img:width()) // 2, y + (SQ - img:height()) // 2) end
  if targets[i] then
    if b[i] ~= "" then S.circle(x + SQ // 2, y + SQ // 2, SQ // 2 - 6, ui.BLACK, 6)
    else S.circle(x + SQ // 2, y + SQ // 2, 16, ui.BLACK) end
  end
  if st.show_coords then
    local f = ui.font(20, true)
    local file, rank = i % 8, i // 8
    local g = light and 0x88 or ui.WHITE
    if (not st.flip and rank == 0) or (st.flip and rank == 7) then S.text(x + SQ - 16, y + SQ - f:height() - 2, string.char(97 + file), f, g) end
    if (not st.flip and file == 0) or (st.flip and file == 7) then S.text(x + 4, y + 2, tostring(rank + 1), f, g) end
  end
end

function Board:draw_self()
  self.board = C.board()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  -- header: who plays, whose turn
  local s = C.status()
  local lv = level()
  local top = st.mode == "two" and tr("Two players") or (trf("You (%s) vs computer · %s", (st.human == "w" and tr("White") or tr("Black")), lv.name))
  S.text(BX, 18, top, ui.font(26, true))
  local status = message or result_text(s) or (thinking and tr("Thinking…")) or
    (st.mode == "two" and (trf("%s to move%s", (s.turn == "w" and tr("White") or tr("Black")), (s.check and tr(" · check!") or "")))) or
    (s.turn == st.human and (tr("Your move") .. (s.check and tr(" · you are in check!") or "")) or "")
  local fs = ui.font(26)
  S.text(W - BX - fs:width(status), 18, status, fs, (s.check or result_text(s)) and ui.BLACK or ui.DARK)
  S.fill(BX, 64, BOARD, 2, ui.LIGHT)
  -- captured material
  local count = { P = 8, N = 2, B = 2, R = 2, Q = 1, p = 8, n = 2, b = 2, r = 2, q = 1 }
  for i = 0, 63 do local p = self.board[i]; if count[p] then count[p] = count[p] - 1 end end
  local cx = BX
  local sm = {}
  for _, p in ipairs({ "Q", "R", "B", "N", "P", "q", "r", "b", "n", "p" }) do
    for _ = 1, math.max(0, count[p]) do sm[#sm + 1] = p end
  end
  for _, p in ipairs(sm) do
    local img = piece_img(p)
    if img then
      local key = "s" .. p
      if not pieces[key] then pieces[key] = img:fit(30, 30) end
      S.image(pieces[key], cx, 70)
      cx = cx + 26
    end
  end
  S.rect(BX - 3, BY - 3, BOARD + 6, BOARD + 6, 3, ui.BLACK)
  for i = 0, 63 do self:draw_square(i) end
  -- moves so far
  local y = BY + BOARD + 14
  local parts = {}
  local first = math.max(1, #san_list - 13)
  if first % 2 == 0 then first = first - 1 end
  for i = first, #san_list do
    if i % 2 == 1 then parts[#parts + 1] = ((i + 1) // 2) .. ". " .. san_list[i] else parts[#parts + 1] = san_list[i] end
  end
  S.text_ellipsis(BX, y, #parts > 0 and table.concat(parts, "  ") or tr("No moves yet"), ui.font(24), BOARD, ui.DARK)
end

local board = Board{ x = 0, y = 0, w = W, h = BY + BOARD + 60 }

-- ---------------------------------------------------------------- playing

local function computer_turn()
  local s = C.status()
  return st.mode == "computer" and s.state == "play" and s.turn ~= st.human
end

local finish_game          -- forward

local function after_move()
  save()
  rebuild_san()
  local s = C.status()
  if s.state ~= "play" then finish_game(s) end
end

local function engine_move()
  if not computer_turn() then return end
  thinking = true
  board:redraw("text")
  ui.after(30, function()
    local lv = level()
    C.options{ depth = lv.depth, time = lv.time, noise = lv.noise, mistakes = lv.mistakes, contempt = lv.contempt,
               mobility = lv.mobility or 100, king_safety = lv.king_safety or 100, pawns = lv.pawns or 100,
               style = lv.style or 100, book = lv.book }
    local m = C.think()
    thinking = false
    if m then
      C.play(m.uci)
      st.moves[#st.moves + 1] = m.uci
      last_from, last_to = m.from, m.to
    end
    hint = nil
    after_move()
    board:redraw("text")
  end)
end

local function choose_promotion(from, to, fn)
  local color = C.status().turn
  local items = {}
  for _, p in ipairs({ { "q", tr("Queen") }, { "r", tr("Rook") }, { "b", tr("Bishop") }, { "n", tr("Knight") } }) do
    items[#items + 1] = { label = p[2], fn = function() fn(p[1]) end }
  end
  ui.menu{ title = tr("Promote to"), items = items, w = 520 }
end

local function do_move(m)
  C.play(m.uci)
  st.moves[#st.moves + 1] = m.uci
  last_from, last_to = m.from, m.to
  sel, targets, hint, message = nil, {}, nil, nil
  after_move()
  board:redraw("text")
  engine_move()
end

function Board:on_tap(x, y)
  if thinking then return end
  local s = C.status()
  if s.state ~= "play" then return end
  if st.mode == "computer" and s.turn ~= st.human then return end
  local i = xy_sq(x, y)
  if not i then return end
  local b = self.board or C.board()
  local p = b[i] or ""
  local mine = p ~= "" and ((p:upper() == p) == (s.turn == "w"))
  if sel and targets[i] then
    local cands = {}
    for _, m in ipairs(C.moves()) do if m.from == sel and m.to == i then cands[#cands + 1] = m end end
    if #cands > 1 then
      choose_promotion(sel, i, function(pr)
        for _, m in ipairs(cands) do if m.uci:sub(5, 5) == pr then do_move(m) end end
      end)
    elseif cands[1] then do_move(cands[1]) end
    return
  end
  local old = sel
  if mine then
    sel, targets = i, {}
    for _, m in ipairs(C.moves()) do if m.from == i then targets[m.to] = true end end
  else
    sel, targets = nil, {}
  end
  if old ~= sel then board:redraw("fast") end
end

local function new_game(opts)
  st.fen, st.moves = START, {}
  for k, v in pairs(opts or {}) do st[k] = v end
  if st.human == "random" then st.human = math.random(2) == 1 and "w" or "b" end
  st.flip = st.human == "b" and st.mode == "computer"
  last_from, last_to, sel, targets, hint, message = nil, nil, nil, {}, nil, nil
  st.recorded = false
  replay()
  rebuild_san()
  save()
  ui.redraw_all("full")
  engine_move()
end

finish_game = function(s)
  if st.recorded or st.mode ~= "computer" then return end
  st.recorded = true
  local key = st.level
  local r = st.stats[key] or { won = 0, lost = 0, drawn = 0 }
  if s.state == "checkmate" then
    if (s.turn == "w" and "b" or "w") == st.human then r.won = r.won + 1 else r.lost = r.lost + 1 end
  else r.drawn = r.drawn + 1 end
  st.stats[key] = r
  save()
  ui.after(400, function()
    ui.dialog{ title = result_text(s) or tr("Game over"), text = trf("%s: %d won, %d lost, %d drawn.", level().name, r.won, r.lost, r.drawn),
      buttons = { { label = tr("Look at the board") }, { label = tr("New game"), on_tap = function() new_game() end } } }
  end)
end

-- ---------------------------------------------------------------- the menus

local function custom_screen(on_done)
  local c = st.custom
  local rows = {
    { "depth", tr("Search depth"), 1, 20, 1, tr("moves ahead it may look"), function(v) return trf("%s plies", v) end },
    { "time", tr("Thinking time"), 200, 15000, 200, tr("the most it thinks per move"), function(v) return string.format("%.1f s", v / 1000) end },
    { "noise", tr("Randomness"), 0, 300, 10, tr("how loosely it picks among good moves"), function(v) return v == 0 and "none" or (trf("%s cp", v)) end },
    { "mistakes", tr("Mistakes"), 0, 50, 1, tr("chance of a random move"), function(v) return v .. " %" end },
    { "contempt", tr("Draws"), -100, 100, 10, tr("below 0 it is happy to draw, above 0 it plays on"), function(v) return v > 0 and (trf("avoids (%s)", v)) or v < 0 and (trf("accepts (%s)", v)) or "neutral" end },
    { "mobility", tr("Piece activity"), 0, 300, 10, tr("how much it values active pieces"), function(v) return v .. " %" end },
    { "king_safety", tr("King safety"), 0, 300, 10, tr("how much it shelters its king"), function(v) return v .. " %" end },
    { "pawns", tr("Pawn structure"), 0, 300, 10, tr("passed, isolated pawns"), function(v) return v .. " %" end },
    { "style", tr("Positional weight"), 50, 200, 10, tr("position against material"), function(v) return v .. " %" end },
  }
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = tr("Custom computer"), back = function() ui.pop_screen(); on_done() end,
                     actions = { { label = tr("Reset"), fn = function()
                       for k, x in pairs(CUSTOM_DEFAULT) do c[k] = x end; save(); ui.pop_screen(); custom_screen(on_done) end } } })
  local y = 128
  local RH = 116
  for _, r in ipairs(rows) do
    local key = r[1]
    local L = ui.class(ui.View)
    local lab = scr:add(L{ x = 0, y = y, w = W, h = RH })
    function lab:draw_self()
      S.fill(self.x, self.y, 560, self.h, ui.WHITE)
      S.text(40, self.y + 18, r[2], ui.font(28, true))
      S.text(40, self.y + 58, r[6], ui.font(20), ui.DARK)
      S.fill(560, self.y, W - 560 - 260, self.h, ui.WHITE)
      local v = r[7](c[key])
      S.text(W - 280 - ui.font(26, true):width(v), self.y + 36, v, ui.font(26, true))
    end
    local minus = scr:add(ui.Button{ x = W - 250, y = y + 20, w = 100, h = 76, label = "−" })
    local plus = scr:add(ui.Button{ x = W - 140, y = y + 20, w = 100, h = 76, label = "+" })
    local function bump(d)
      c[key] = math.max(r[3], math.min(r[4], c[key] + d * r[5]))
      save()
      lab:draw(); ui.request_refresh("fast")
    end
    minus.on_tap = function() bump(-1) end
    plus.on_tap = function() bump(1) end
    y = y + RH
  end
  local T = ui.class(ui.View)
  local t = scr:add(T{ x = 0, y = y, w = W, h = RH })
  function t:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    S.text(40, self.y + 18, tr("Opening book"), ui.font(28, true))
    S.text(40, self.y + 58, tr("known first moves, for variety"), ui.font(20), ui.DARK)
  end
  local tg = scr:add(ui.Toggle{ x = W - 136, y = y + 30, value = c.book })
  tg.on_change = function(_, v) c.book = v; save() end
  ui.push_screen(scr)
end

local function new_game_screen()
  local pick = { human = st.human == "b" and "b" or "w", mode = st.mode, level = st.level }
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = tr("New game"), back = function() ui.pop_screen() end })
  local B = ui.class(ui.View)
  local v = scr:add(B{ x = 0, y = 112, w = W, h = H - 112 })
  local function chips(y, title, opts, key)
    S.text(40, y, title, ui.font(24, true), ui.DARK)
    local cw = (W - 80 - (#opts - 1) * 16) // #opts
    v.hits = v.hits or {}
    for i, o in ipairs(opts) do
      local x = 40 + (i - 1) * (cw + 16)
      local on = pick[key] == o[1]
      S.rrect(x, y + 40, cw, 96, 48, on and ui.BLACK or ui.WHITE)
      S.rrect_outline(x, y + 40, cw, 96, 48, 3, ui.BLACK)
      local f = ui.font(28, true)
      S.text(x + (cw - f:width(o[2])) // 2, y + 40 + (96 - f:height()) // 2, o[2], f, on and ui.WHITE or ui.BLACK)
      v.hits[#v.hits + 1] = { x = x, y = y + 40, w = cw, h = 96, key = key, val = o[1] }
    end
  end
  function v:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    self.hits = {}
    local y = self.y + 40
    chips(y, "OPPONENT", { { "computer", tr("Computer") }, { "two", tr("A friend") } }, "mode")
    if pick.mode == "computer" then
      chips(y + 180, tr("YOU PLAY"), { { "w", tr("White") }, { "b", tr("Black") }, { "random", tr("Random") } }, "human")
      chips(y + 360, "LEVEL", { { "easy", tr("Easy") }, { "medium", tr("Medium") }, { "hard", tr("Hard") }, { "custom", tr("Custom") } }, "level")
      local r = st.stats[pick.level]
      local t = r and trf("%d won · %d lost · %d drawn at this level", r.won, r.lost, r.drawn) or tr("No games at this level yet")
      S.text(40, y + 520, t, ui.font(24), ui.DARK)
      if pick.level == "custom" then
        local f = ui.font(26, true)
        self.cust = { x = 40, y = y + 580, w = W - 80, h = 90 }
        S.rrect_outline(40, y + 580, W - 80, 90, 45, 3, ui.BLACK)
        local lab = tr("Adjust the custom computer…")
        S.text(40 + (W - 80 - f:width(lab)) // 2, y + 580 + (90 - f:height()) // 2, lab, f)
      else self.cust = nil end
    end
    self.start = { x = 40, y = self.y + self.h - 180, w = W - 80, h = 120 }
    S.rrect(40, self.start.y, W - 80, 120, 60, ui.BLACK)
    local f = ui.font(36, true)
    S.text((W - f:width(tr("Start"))) // 2, self.start.y + (120 - f:height()) // 2, tr("Start"), f, ui.WHITE)
  end
  function v:on_tap(x, y)
    local function hit(r) return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end
    for _, h in ipairs(self.hits or {}) do if hit(h) then pick[h.key] = h.val; self:redraw("text") return end end
    if hit(self.cust) then custom_screen(function() v:redraw("full") end) return end
    if hit(self.start) then ui.pop_screen(); new_game{ human = pick.human, mode = pick.mode, level = pick.level } end
  end
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- buttons

local Bar = ui.class(ui.View)
local LABELS = { tr("New"), tr("Undo"), tr("Hint"), tr("Flip"), tr("More") }
function Bar:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local bw = (W - 2 * BX - 4 * 14) // 5
  self.btns = {}
  for i, l in ipairs(LABELS) do
    local x = BX + (i - 1) * (bw + 14)
    S.rrect_outline(x, self.y + 10, bw, 84, 42, 3, ui.BLACK)
    local f = ui.font(28, true)
    S.text(x + (bw - f:width(l)) // 2, self.y + 10 + (84 - f:height()) // 2, l, f)
    self.btns[i] = { x = x, w = bw }
  end
end
function Bar:on_tap(x)
  for i, b in ipairs(self.btns or {}) do
    if x >= b.x and x < b.x + b.w then
      local l = LABELS[i]
      if l == "New" then new_game_screen()
      elseif l == "Undo" then
        if thinking or #st.moves == 0 then return end
        local n = (st.mode == "computer" and C.status().turn == st.human) and 2 or 1
        for _ = 1, math.min(n, #st.moves) do table.remove(st.moves) end
        st.recorded = false
        replay(); rebuild_san()
        last_from, last_to, sel, targets, hint, message = nil, nil, nil, {}, nil, nil
        save()
        board:redraw("text")
        engine_move()
      elseif l == "Hint" then
        if thinking or C.status().state ~= "play" then return end
        message = tr("Thinking of a hint…")
        board:redraw("fast")
        ui.after(30, function()
          C.options{ depth = 64, time = 2000, noise = 0, mistakes = 0, book = true }
          local m = C.think()
          hint = m
          message = m and (trf("Hint: %s", m.san)) or nil
          board:redraw("text")
        end)
      elseif l == "Flip" then st.flip = not st.flip; save(); board:redraw("text")
      elseif l == "More" then
        ui.action_sheet{ title = tr("Chess"), subtitle = level().name .. (st.mode == "two" and tr(" · two players") or ""),
          items = {
            { label = tr("Resign"), icon = "close", fn = function()
                if st.mode == "computer" and C.status().state == "play" and #st.moves > 0 and not st.recorded then
                  local r = st.stats[st.level] or { won = 0, lost = 0, drawn = 0 }
                  r.lost = r.lost + 1; st.stats[st.level] = r; st.recorded = true; save()
                  message = tr("You resigned")
                  board:redraw("text")
                end
              end },
            { label = st.show_coords and tr("Hide coordinates") or tr("Show coordinates"), icon = "text", fn = function()
                st.show_coords = not st.show_coords; save(); board:redraw("text") end },
            { label = tr("Custom computer…"), icon = "settings", fn = function() custom_screen(function() ui.redraw_all("full") end) end },
            { label = tr("Copy position (FEN) to Notes"), icon = "note", fn = function()
                local home = gx.paths and gx.paths.home or "/home/reader"
                gx.fs.mkdir(home .. "/Notes")
                gx.fs.write(home .. "/Notes/Chess position.txt", C.fen() .. "\n" .. table.concat(san_list, " ") .. "\n")
                ui.toast(tr("Saved in Notes"), 2000) end },
          } }
      end
      return
    end
  end
end

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(board)
root:add(Bar{ x = 0, y = BY + BOARD + 60, w = W, h = H - (BY + BOARD + 60) })
ui.set_root(root)
if computer_turn() then engine_move() end
ui.run{ on_quit = function() save() end, on_resume = function() ui.redraw_all("full") end }

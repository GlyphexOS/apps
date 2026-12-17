--[[
Hangman - a GlyphexOS game.

Guess the word one letter at a time before the drawing is finished. Words
from six categories (animals, countries, food, books, science, everyday) or
all of them; Easy gives 10 wrong guesses and short words, Normal 8, Hard 6
and long words. A hint shows a letter (it costs a guess). Two players: one
types a word, the other guesses. Wins, losses and the best streak.
]]

local ui = require("ui")
local WORDS = require("words")
local S = gx.screen
local W, H = ui.W, ui.H

local LEVELS = { easy = { tr("Easy"), 10, 3, 8 }, normal = { tr("Normal"), 8, 4, 12 }, hard = { tr("Hard"), 6, 7, 30 } }

local st = { level = "normal", category = tr("All"), won = 0, lost = 0, streak = 0, best_streak = 0 }
do
  local t = gx.fs.read("hangman.txt")
  for line in (t or ""):gmatch("[^\n]+") do
    local k, v = line:match("^([%w_]+)=(.*)$")
    if k then st[k] = tonumber(v) or v end
  end
end
local function save()
  local t = {}
  for k, v in pairs(st) do t[#t + 1] = k .. "=" .. tostring(v) end
  gx.fs.write("hangman.txt", table.concat(t, "\n") .. "\n")
end

local word, guessed, wrong, over, category_of, max_wrong, hints

-- the categories of words.lua, as they are shown
local CATEGORY = { Animals = tr("Animals"), Countries = tr("Countries"), Food = tr("Food"), Books = tr("Books"),
  Science = tr("Science"), Everyday = tr("Everyday") }

local function pick_word()
  local lv = LEVELS[st.level] or LEVELS.normal
  local pool = {}
  for cat, list in pairs(WORDS) do
    if st.category == "All" or st.category == cat then
      for _, w in ipairs(list) do
        local letters = #w:gsub("[^A-Z]", "")
        if letters >= lv[3] and letters <= lv[4] then pool[#pool + 1] = { w, cat } end
      end
    end
  end
  if #pool == 0 then for cat, list in pairs(WORDS) do for _, w in ipairs(list) do pool[#pool + 1] = { w, cat } end end end
  local p = pool[math.random(#pool)]
  return p[1], p[2]
end

local function new_game(custom)
  if custom then word, category_of = custom:upper(), tr("Your friend's word")
  else word, category_of = pick_word(); category_of = CATEGORY[category_of] or category_of end
  guessed, wrong, over, hints = {}, 0, nil, 0
  max_wrong = (LEVELS[st.level] or LEVELS.normal)[2]
end
new_game()

local function solved()
  for c in word:gmatch("[A-Z]") do if not guessed[c] then return false end end
  return true
end

-- ---------------------------------------------------------------- the drawing

local function draw_gallows(x, y, stage, total)
  -- stage 0..total; the parts appear evenly whatever the level
  local parts = 10
  local shown = math.floor(stage * parts / total + 0.0001)
  local g = ui.BLACK
  local t = 8
  if shown >= 1 then S.line(x, y + 380, x + 220, y + 380, t, g) end                 -- ground
  if shown >= 2 then S.line(x + 50, y + 380, x + 50, y, t, g) end                   -- post
  if shown >= 3 then S.line(x + 46, y, x + 220, y, t, g); S.line(x + 50, y + 60, x + 110, y, 6, g) end
  if shown >= 4 then S.line(x + 200, y, x + 200, y + 50, 5, g) end                  -- rope
  if shown >= 5 then S.circle(x + 200, y + 90, 40, g, 6) end                        -- head
  if shown >= 6 then S.line(x + 200, y + 130, x + 200, y + 250, 6, g) end           -- body
  if shown >= 7 then S.line(x + 200, y + 160, x + 150, y + 210, 6, g) end           -- arms
  if shown >= 8 then S.line(x + 200, y + 160, x + 250, y + 210, 6, g) end
  if shown >= 9 then S.line(x + 200, y + 250, x + 160, y + 330, 6, g) end           -- legs
  if shown >= 10 then
    S.line(x + 200, y + 250, x + 240, y + 330, 6, g)
    S.line(x + 184, y + 78, x + 194, y + 88, 4, g); S.line(x + 194, y + 78, x + 184, y + 88, 4, g)
    S.line(x + 206, y + 78, x + 216, y + 88, 4, g); S.line(x + 216, y + 78, x + 206, y + 88, 4, g)
  end
end

local Game = ui.class(ui.View)
function Game:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local lv = LEVELS[st.level] or LEVELS.normal
  S.text(40, 24, category_of .. " · " .. lv[1], ui.font(28, true))
  local s = trf("%d won · %d lost · streak %d (best %d)", st.won, st.lost, st.streak, st.best_streak)
  S.text(W - 40 - ui.font(22):width(s), 30, s, ui.font(22), ui.DARK)
  draw_gallows(60, 110, over == "lost" and max_wrong or wrong, max_wrong)
  -- lives
  S.text(400, 130, trn("%s wrong guess left", "%s wrong guesses left", max_wrong - wrong), ui.font(32, true))
  local misses = {}
  for c, kind in pairs(guessed) do if kind == "wrong" then misses[#misses + 1] = c end end
  table.sort(misses)
  S.text_wrap(400, 190, #misses > 0 and (trf("Not in the word: %s", table.concat(misses, " "))) or tr("No wrong guesses yet"), ui.font(28), W - 440, 3, 4, ui.DARK)
  if over then
    local f = ui.font(40, true)
    S.text(400, 320, over == "won" and tr("You got it!") or tr("The word was:"), f)
  end
  ui.unmirrored(self, self.draw_word, self)
end

-- the word, letter boxes wrapped by words (an English word: always left to right)
function Game:draw_word()
  local fw = ui.font(56, true)
  local bw, gap = 64, 10
  local x, y = 40, 540
  for part in word:gmatch("%S+") do
    local need = #part * (bw + gap)
    if x + need > W - 40 then x, y = 40, y + 110 end
    for c in part:gmatch(".") do
      local show = guessed[c] or over == "lost" or not c:match("[A-Z]")
      S.fill(x, y + 86, bw, 5, ui.BLACK)
      if show then
        local g = (over == "lost" and not guessed[c]) and 0x66 or ui.BLACK
        S.text(x + (bw - fw:width(c)) // 2, y + 6, c, fw, g)
      end
      x = x + bw + gap
    end
    x = x + bw // 2
  end
end

local game = Game{ x = 0, y = 0, w = W, h = 820 }

local function finish(result)
  over = result
  if result == "won" then st.won = st.won + 1; st.streak = st.streak + 1; if st.streak > st.best_streak then st.best_streak = st.streak end
  else st.lost = st.lost + 1; st.streak = 0 end
  save()
end

local function guess(c)
  if over or guessed[c] then return end
  if word:find(c, 1, true) then guessed[c] = "right"; if solved() then finish("won") end
  else guessed[c] = "wrong"; wrong = wrong + 1; if wrong >= max_wrong then finish("lost") end end
end

-- the letters
local Keys = ui.class(ui.View)
Keys.no_mirror = true   -- English letters, also on a right-to-left screen
local ROWS = { "ABCDEFGHI", "JKLMNOPQR", "STUVWXYZ" }
function Keys:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local kw, kh = (W - 80) // 9, 104
  self.k = {}
  for r, row in ipairs(ROWS) do
    local off = (W - 80 - #row * kw) // 2
    for i = 1, #row do
      local c = row:sub(i, i)
      local x, y = 40 + off + (i - 1) * kw, self.y + 10 + (r - 1) * (kh + 10)
      local g = guessed[c]
      S.rrect(x + 4, y, kw - 8, kh, 16, g == "right" and ui.BLACK or ui.WHITE)
      S.rrect_outline(x + 4, y, kw - 8, kh, 16, 3, g == "wrong" and ui.LIGHT or ui.BLACK)
      local f = ui.font(44, true)
      S.text(x + (kw - f:width(c)) // 2, y + (kh - f:height()) // 2, c, f, g == "right" and ui.WHITE or g == "wrong" and ui.LIGHT or ui.BLACK)
      if g == "wrong" then S.line(x + 16, y + kh - 16, x + kw - 16, y + 16, 3, ui.LIGHT) end
      self.k[#self.k + 1] = { x = x, y = y, w = kw, h = kh, c = c }
    end
  end
  local by = self.y + 10 + 3 * (kh + 10) + 6
  local labels = { over and tr("Next word") or tr("Hint"), tr("Options") }
  local bw = (W - 80 - 16) // 2
  self.b = {}
  for i, l in ipairs(labels) do
    local x = 40 + (i - 1) * (bw + 16)
    local filled = over and i == 1
    S.rrect(x, by, bw, 84, 42, filled and ui.BLACK or ui.WHITE)
    S.rrect_outline(x, by, bw, 84, 42, 3, ui.BLACK)
    local f = ui.font(28, true)
    S.text(x + (bw - f:width(l)) // 2, by + (84 - f:height()) // 2, l, f, filled and ui.WHITE or ui.BLACK)
    self.b[i] = { x = x, y = by, w = bw, h = 84 }
  end
end
local function hit(r, x, y) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end
function Keys:on_tap(x, y)
  for _, k in ipairs(self.k or {}) do
    if hit(k, x, y) then
      if over then return end
      guess(k.c)
      ui.redraw_all("text")
      return
    end
  end
  for i, r in ipairs(self.b or {}) do
    if hit(r, x, y) then
      if i == 1 then
        if over then new_game(); ui.redraw_all("full")
        elseif wrong + 1 < max_wrong then
          local missing = {}
          for c in word:gmatch("[A-Z]") do if not guessed[c] then missing[#missing + 1] = c end end
          if #missing > 0 then
            local c = missing[math.random(#missing)]
            guessed[c] = "right"; wrong = wrong + 1; hints = hints + 1
            if solved() then finish("won") end
            ui.redraw_all("text")
          end
        else ui.toast(tr("No guess left to pay for a hint"), 2000) end
      else
        local cats = { { id = "All", label = tr("All categories") } }
        local names = {}
        for k in pairs(WORDS) do names[#names + 1] = k end
        table.sort(names)
        for _, k in ipairs(names) do cats[#cats + 1] = { id = k, label = CATEGORY[k] or k, sub = trf("%s words", #WORDS[k]) } end
        ui.action_sheet{ title = tr("Hangman"), subtitle = st.category .. " · " .. (LEVELS[st.level] or LEVELS.normal)[1],
          quick = {
            { label = tr("Easy"), icon = "play", fn = function() st.level = "easy"; save(); new_game(); ui.redraw_all("full") end },
            { label = tr("Normal"), icon = "play", fn = function() st.level = "normal"; save(); new_game(); ui.redraw_all("full") end },
            { label = tr("Hard"), icon = "play", fn = function() st.level = "hard"; save(); new_game(); ui.redraw_all("full") end },
          },
          items = {
            { label = tr("Category"), sub = st.category, icon = "contents", fn = function()
                ui.choose{ title = tr("Category"), options = cats, selected = st.category, on_choose = function(v)
                  st.category = v; save(); new_game(); ui.redraw_all("full") end } end },
            { label = tr("Two players"), sub = tr("Type a word for a friend to guess"), icon = "person", fn = function()
                ui.ask_text{ title = tr("A word for your friend"), placeholder = tr("Letters and spaces"), mask = true, max_len = 30,
                  done_label = tr("Play"), on_done = function(t)
                    t = t:upper():gsub("[^A-Z ]", ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
                    if #t:gsub(" ", "") < 2 then ui.toast(tr("At least two letters"), 2000) return end
                    new_game(t); ui.redraw_all("full")
                  end } end },
            { label = tr("Give up"), icon = "close", fn = function() if not over then finish("lost"); ui.redraw_all("text") end end },
          } }
      end
      return
    end
  end
end

local root = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
root:add(game)
root:add(Keys{ x = 0, y = 820, w = W, h = H - 820 })
ui.set_root(root)
ui.run{ on_quit = save }

--[[
Word Trail - find the words hidden in a ring of letters; they fit together in
a little crossword. Draw a line through the letters, or tap them one by one.

  Trail     levels without end, each worked out on the reader, slowly harder
  Today     the same puzzle for everyone on that day, with a streak
  At ease   letters, number and rarity of words as you like, hints for free

Points for words, longer ones more; words that are not in the crossword fill
a jar that gives coins; coins buy hints. Stars open new looks for the tiles
and the ring. Eight languages.
]]

local ui = require("ui")
local game = require("game")
local gen = require("gen")
local S = gx.screen
local W, H = ui.W, ui.H
local LANGS = { { id = "en", label = "English" }, { id = "de", label = "Deutsch" }, { id = "es", label = "Español" }, { id = "fr", label = "Français" }, { id = "it", label = "Italiano" }, { id = "pt", label = "Português" }, { id = "nl", label = "Nederlands" }, { id = "pl", label = "Polski" } }

local st = game.state({ lang = nil, level = {}, points = 0, coins = 60, stars = 0, jar = 0, bonus_total = 0, words_total = 0, best_streak = 0, tile = "paper", ring = "plain", backdrop = "none",
                        ease = { letters = 6, words = 8, rare = "normal" }, daily = { streak = 0 }, longest = "" })
if not st.lang then st.lang = "en"; for _, l in ipairs(LANGS) do if l.id == gx.i18n.code then st.lang = l.id end end end
gen.load(st.lang)
local function level_no() return st.level[st.lang] or 1 end

-- ---------------------------------------------------------------- looks, opened with stars

local TILES = { { id = "paper", label = tr("Paper"), need = 0 }, { id = "round", label = tr("Pebbles"), need = 10 }, { id = "ink", label = tr("Ink"), need = 30 }, { id = "type", label = tr("Typewriter"), need = 70 }, { id = "stamp", label = tr("Stamps"), need = 140 } }
local RINGS = { { id = "plain", label = tr("Plain"), need = 0 }, { id = "disc", label = tr("Disc"), need = 20 }, { id = "night", label = tr("Night"), need = 50 }, { id = "flower", label = tr("Flower"), need = 100 } }
local BACKS = { { id = "none", label = tr("None"), need = 0 }, { id = "hills", label = tr("Hills"), need = 5 }, { id = "waves", label = tr("Waves"), need = 40 }, { id = "stars", label = tr("Starry sky"), need = 85 }, { id = "forest", label = tr("Forest"), need = 170 } }
local PLACES = { tr("The Meadow"), tr("The Harbour"), tr("The Old Library"), tr("The Orchard"), tr("The Lighthouse"), tr("The Mill"), tr("The Night Train"), tr("The Glasshouse"), tr("The Mountain Hut"), tr("The Market"), tr("The Observatory"), tr("The Canal") }

local function backdrop(x, y, w, h)
  local g = 0xE8
  if st.backdrop == "hills" then
    for k = 0, 2 do local base = y + h - 60 + k * 30; for i = 0, w, 8 do local a = math.floor(70 * (1 + math.sin(i / (150 + 60 * k) + k * 2))); S.fill(x + i, base - a, 8, y + h - base + a, g - k * 10) end end
  elseif st.backdrop == "waves" then
    for r = 0, h // 60 do for i = 0, w, 12 do S.fill(x + i, y + 20 + r * 60 + math.floor(8 * math.sin(i / 34 + r)), 12, 3, 0xD4) end end
  elseif st.backdrop == "stars" then
    local s = 7
    for _ = 1, 70 do s = (s * 1103515245 + 12345) & 0x7FFFFFFF; local a = s % w; s = (s * 1103515245 + 12345) & 0x7FFFFFFF; local b = s % h; S.circle(x + a, y + b, 2 + s // 999 % 4, 0xC4) end
  elseif st.backdrop == "forest" then
    for i = 0, 14 do local cx, th = x + 30 + i * (w - 60) // 14, 120 + (i * 53) % 90; local b = y + h; S.triangle(cx, b - th, cx - 44, b, cx + 44, b, 0xE2); S.triangle(cx, b - th - 40, cx - 32, b - th // 2, cx + 32, b - th // 2, 0xE2) end
  end
end

-- ---------------------------------------------------------------- a level on the screen

local TOP, GRID_H = 112, 640
local play_screen

--- mode: "trail" | "daily" | "ease"
play_screen = function(mode, key)
  local lv
  local sid = mode .. ":" .. st.lang .. ":" .. key
  if mode == "trail" then lv = gen.trail(key) elseif mode == "daily" then lv = gen.daily(key) else lv = gen.custom{ letters = st.ease.letters, words = st.ease.words, rare = st.ease.rare, seed = key } end
  -- where one left off
  local p = st.current and st.current.id == sid and st.current or { id = sid, found = {}, bonus = {}, shown = {}, hints = 0, streak = 0 }
  st.current = p
  local found, bonus, shown = {}, {}, {}
  for _, w in ipairs(p.found) do found[w] = true end
  for _, w in ipairs(p.bonus) do bonus[w] = true end
  for _, c in ipairs(p.shown) do shown[c] = true end
  local function keep()
    p.found, p.bonus, p.shown = {}, {}, {}
    for w in pairs(found) do table.insert(p.found, w) end
    for w in pairs(bonus) do table.insert(p.bonus, w) end
    for c in pairs(shown) do table.insert(p.shown, c) end
    st:save()
  end
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local title = mode == "trail" and trf("Level %d", key) or mode == "daily" and tr("Puzzle of the day") or tr("At ease")
  local header = scr:add(ui.Header{ title = title, subtitle = mode == "trail" and PLACES[((key - 1) // 10) % #PLACES + 1] or nil, back = function() keep(); ui.pop_screen() end })
  local Head = ui.class(ui.View)
  function Head:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local f = ui.font(28, true)
    local t = tostring(st.points)
    local x = W - 30 - f:width(t)
    S.text(x, self.y + 10, t, f); ui.draw_icon("star", x - 46, self.y + 8, 40, 40, 34, ui.BLACK)
    local c = mode == "ease" and tr("free") or tostring(st.coins)
    S.text(W - 30 - f:width(c), self.y + 54, c, f); S.circle(W - 30 - f:width(c) - 26, self.y + 72, 15, ui.BLACK, 4)
  end
  local head = scr:add(Head{ x = W - 320, y = 4, w = 320, h = 104 })

  -- the crossword
  local cs = math.min(96, (W - 60) // lv.w, (GRID_H - 30) // lv.h)
  local gx0, gy0 = (W - cs * lv.w) // 2, TOP + 12 + (GRID_H - 24 - cs * lv.h) // 2
  local Grid = ui.class(ui.View)
  Grid.no_mirror = true
  local function open_cells()
    local o = {}
    for _, w in ipairs(lv.words) do if found[w.text] then for _, c in ipairs(w.cells) do o[c[1] .. "," .. c[2]] = true end end end
    for c in pairs(shown) do o[c] = true end
    return o
  end
  local fresh = {}
  function Grid:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    backdrop(self.x, self.y, self.w, self.h)
    local o = open_cells()
    local f = ui.font(cs * 5 // 8, true)
    local tile = st.tile
    for k, c in pairs(lv.cells) do
      local x, y, s = gx0 + c.x * cs + 3, gy0 + c.y * cs + 3, cs - 6
      local on = o[k]
      local dark = tile == "ink"
      if tile == "round" then
        S.circle(x + s // 2, y + s // 2, s // 2, on and ui.BLACK or ui.DARK, nil)
        S.circle(x + s // 2, y + s // 2, s // 2 - 4, on and (fresh[k] and 0xCC or ui.WHITE) or ui.WHITE)
      elseif dark then S.rrect(x, y, s, s, 10, on and ui.BLACK or 0xBB)
      elseif tile == "type" then S.fill(x, y, s, s, ui.WHITE); S.rect(x, y, s, s, 2, ui.BLACK); S.fill(x, y + s - 8, s, 8, on and ui.BLACK or ui.GRAY)
      elseif tile == "stamp" then
        S.fill(x, y, s, s, ui.WHITE); S.rect(x + 5, y + 5, s - 10, s - 10, 2, ui.BLACK)
        for i = 0, s - 6, 12 do S.circle(x + i + 6, y, 3, ui.DARK); S.circle(x + i + 6, y + s, 3, ui.DARK); S.circle(x, y + i + 6, 3, ui.DARK); S.circle(x + s, y + i + 6, 3, ui.DARK) end
      else S.rrect(x, y, s, s, 12, ui.BLACK); S.rrect(x + 3, y + 3, s - 6, s - 6, 10, on and fresh[k] and 0xCC or ui.WHITE) end
      if on then
        local t = c.ch:upper()
        if utf8.len(t) and c.ch:byte() > 127 then t = ({ ["ä"] = "Ä", ["ö"] = "Ö", ["ü"] = "Ü", ["ñ"] = "Ñ", ["ą"] = "Ą", ["ć"] = "Ć", ["ę"] = "Ę", ["ł"] = "Ł", ["ń"] = "Ń", ["ó"] = "Ó", ["ś"] = "Ś", ["ź"] = "Ź", ["ż"] = "Ż" })[c.ch] or c.ch end
        S.text(x + (s - f:width(t)) // 2, y + (s - f:height()) // 2 - (tile == "type" and 3 or 0), t, f, dark and ui.WHITE or ui.BLACK)
      end
    end
  end
  local grid = scr:add(Grid{ x = 0, y = TOP, w = W, h = GRID_H })

  -- the ring
  local letters = { table.unpack(lv.letters) }
  local CX, CY, R = W // 2, H - 262, 190
  local LR = #letters > 6 and 52 or 60
  local picked = {}
  local message
  local function pos(i) local a = -math.pi / 2 + (i - 1) * 2 * math.pi / #letters; return math.floor(CX + math.cos(a) * R + 0.5), math.floor(CY + math.sin(a) * R + 0.5) end
  local UP = { ["ä"] = "Ä", ["ö"] = "Ö", ["ü"] = "Ü", ["ñ"] = "Ñ", ["ą"] = "Ą", ["ć"] = "Ć", ["ę"] = "Ę", ["ł"] = "Ł", ["ń"] = "Ń", ["ó"] = "Ó", ["ś"] = "Ś", ["ź"] = "Ź", ["ż"] = "Ż" }
  local function up(c) return UP[c] or c:upper() end
  local function word() local o = {}; for _, i in ipairs(picked) do o[#o + 1] = letters[i] end return table.concat(o) end
  local Ring = ui.class(ui.View)
  Ring.no_mirror = true
  local PREVIEW = 74
  function Ring:draw_letter(i)
    local x, y = pos(i)
    local on = false
    for _, k in ipairs(picked) do if k == i then on = true end end
    local f = ui.font(64, true)
    local night = st.ring == "night"
    S.circle(x, y, LR, on and (night and ui.WHITE or ui.BLACK) or (night and ui.BLACK or ui.WHITE))
    local t = up(letters[i])
    S.text(x - f:width(t) // 2, y - f:height() // 2, t, f, (on ~= night) and ui.WHITE or ui.BLACK)
  end
  function Ring:draw_preview()
    S.fill(170, self.y, W - 340, PREVIEW, ui.WHITE)
    local f = ui.font(44, true)
    local t = #picked > 0 and word() or nil
    if t then
      local o = {}
      for _, i in ipairs(picked) do o[#o + 1] = up(letters[i]) end
      t = table.concat(o, " ")
      local w = f:width(t) + 50
      S.rrect((W - w) // 2, self.y + 6, w, 62, 31, ui.BLACK)
      S.text((W - f:width(t)) // 2, self.y + 6 + (62 - f:height()) // 2, t, f, ui.WHITE)
    elseif message then
      local fm = ui.font(28, true)
      S.text_ellipsis(math.max(170, (W - fm:width(message)) // 2), self.y + 20, message, fm, W - 340, ui.BLACK)
    end
  end
  function Ring:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    self:draw_preview()
    if st.ring == "disc" then S.circle(CX, CY, R + LR + 4, 0xE4) elseif st.ring == "night" then S.circle(CX, CY, R + LR + 4, ui.BLACK)
    elseif st.ring == "flower" then for i = 1, #letters do local x, y = pos(i); S.circle(x, y, LR + 10, ui.BLACK, 3) end S.circle(CX, CY, 46, ui.BLACK, 3)
    else S.circle(CX, CY, R + LR + 4, ui.BLACK, 3) end
    for k = 2, #picked do local a, b = pos(picked[k - 1]); local c, d = pos(picked[k]); S.line(a, b, c, d, 14, st.ring == "night" and ui.WHITE or ui.BLACK) end
    for i = 1, #letters do self:draw_letter(i) end
  end
  local ring

  local function finished() for _, w in ipairs(lv.words) do if not found[w.text] then return false end end return true end
  local function complete()
    local stars = p.hints == 0 and 3 or p.hints <= 2 and 2 or 1
    st.current = nil
    if mode == "ease" then
      st:save()
      ui.dialog{ title = tr("All found"), text = trn("%d word, and %s more that were not in the crossword.", "%d words, and %s more that were not in the crossword.", #lv.words, #p.bonus), buttons = { { label = tr("Back"), on_tap = function() ui.pop_screen() end }, { label = tr("Another one"), on_tap = function() ui.pop_screen(); play_screen("ease", gx.time.now()) end } } }
      return
    end
    local gain = 20 + 10 * #lv.words
    local before = st.stars
    st.points, st.coins, st.stars = st.points + gain, st.coins + 4 + stars * 2, st.stars + stars
    local extra = ""
    if mode == "trail" then st.level[st.lang] = math.max(level_no(), key + 1)
    else
      local d = st.daily
      d.streak = d.last == key - 1 and (d.streak or 0) + 1 or 1
      d.last = key
      st.coins = st.coins + math.min(20, 5 + d.streak)
      extra = "\n\n" .. trn("%d day in a row", "%d days in a row", d.streak)
    end
    for _, group in ipairs({ TILES, RINGS, BACKS }) do for _, l in ipairs(group) do if l.need > before and l.need <= st.stars then extra = extra .. "\n\n" .. trf("New look: %s (see Looks)", l.label) end end end
    st:save()
    ui.dialog{ title = ({ tr("Done"), tr("Well done"), tr("Perfect") })[stars] .. "   " .. ("★"):rep(stars) .. ("☆"):rep(3 - stars), text = trf("%d points", gain) .. extra, buttons = { { label = tr("Back"), on_tap = function() ui.pop_screen() end },
      mode == "trail" and { label = trf("Level %d", key + 1), on_tap = function() ui.pop_screen(); play_screen("trail", key + 1) end } or nil } }
  end

  local function submit()
    local w = word()
    local n = utf8.len(w)
    picked = {}
    if n < 3 then message = nil; ring:redraw("text") return end
    fresh = {}
    local target
    for _, x in ipairs(lv.words) do if x.text == w then target = x end end
    if target and not found[w] then
      found[w] = true
      p.streak = p.streak + 1
      st.best_streak = math.max(st.best_streak, p.streak)
      st.words_total = st.words_total + 1
      if utf8.len(st.longest) < n then st.longest = w end
      local pts = n * 10 + math.min(50, (p.streak - 1) * 5)
      st.points = st.points + pts
      message = "+" .. pts .. (p.streak > 2 and ("   " .. trf("%d in a row", p.streak)) or "")
      for _, c in ipairs(target.cells) do fresh[c[1] .. "," .. c[2]] = true end
      keep()
      scr:redraw("text")
      if finished() then ui.after(600, complete) end
      return
    elseif target then message = tr("Already there")
    elseif bonus[w] then message = tr("Already in the jar")
    elseif lv.bonus[w] then
      bonus[w] = true
      st.points = st.points + n * 4
      st.bonus_total = st.bonus_total + 1
      st.jar = st.jar + 1
      message = tr("Bonus word!")
      if st.jar >= 5 then st.jar = 0; st.coins = st.coins + 10; message = tr("The jar is full: 10 coins") end
      keep()
      head:redraw("text")
    else p.streak = 0; message = tr("Not in the list") end
    ring:redraw("text")
  end

  local function letter_at(x, y)
    for i = 1, #letters do local a, b = pos(i); if (x - a) ^ 2 + (y - b) ^ 2 <= (LR + 6) ^ 2 then return i end end
  end
  local stroke, moved
  function Ring:on_drag(phase, x, y)
    local i = letter_at(x, y)
    local function has(k) for q, v in ipairs(picked) do if v == k then return q end end end
    if phase == "down" then
      stroke = i ~= nil
      moved = false
      if not i then return end
      message = nil
      local q = has(i)
      if q and q == #picked and #picked > 1 then return end                    -- tapped the last one again: see "up"
      if q then picked = {} self:draw() end
      picked[#picked + 1] = i
      if #picked > 1 then self:draw() else self:draw_preview(); self:draw_letter(i) end
      S.refresh("fast")
    elseif phase == "move" and stroke and i then
      local q = has(i)
      if not q then
        -- a line from letter to letter; letters tapped before stay in front
        picked[#picked + 1] = i
        moved = true
        local a, b = pos(picked[#picked - 1]); local c, d = pos(i)
        S.line(a, b, c, d, 14, st.ring == "night" and ui.WHITE or ui.BLACK)
        self:draw_letter(picked[#picked - 1]); self:draw_letter(i); self:draw_preview()
        S.refresh("fast")
      elseif q == #picked - 1 then
        picked[#picked] = nil
        self:draw()
        S.refresh("fast")
      end
    elseif phase == "up" and stroke then
      stroke = false
      if moved then submit()
      elseif i and has(i) == #picked and #picked > 1 and self.last_tap == i then submit() end
      self.last_tap = i
    end
  end
  function Ring:on_tap(x, y) if y < self.y + PREVIEW and #picked > 0 then submit() end end
  ring = scr:add(Ring{ x = 170, y = TOP + GRID_H, w = W - 340, h = H - TOP - GRID_H })

  -- the corners: mix, hints, the jar
  local function corner(x, y, icon, label, fn)
    local b = scr:add(ui.Button{ x = x, y = y, w = 150, h = 104, label = "", style = "outline", radius = 22 })
    function b:draw_self()
      S.rrect(self.x, self.y, self.w, self.h, 22, self.pressed and ui.BLACK or ui.WHITE)
      S.rrect_outline(self.x, self.y, self.w, self.h, 22, 2, ui.BLACK)
      local c = self.pressed and ui.WHITE or ui.BLACK
      ui.draw_icon(icon, self.x + 51, self.y + 10, 48, 48, 42, c)
      local f = ui.font(20, true)
      local t = type(label) == "function" and label() or label
      S.text(self.x + (self.w - f:width(t)) // 2, self.y + 68, t, f, c)
    end
    b.on_tap = fn
    return b
  end
  local function pay(n) if mode == "ease" then return true end if st.coins < n then ui.toast(trf("That costs %d coins. Bonus words fill the jar.", n), 2500) return false end st.coins = st.coins - n return true end
  local function hidden_cells() local o, out = open_cells(), {}; for k in pairs(lv.cells) do if not o[k] then out[#out + 1] = k end end table.sort(out) return out end
  local function check_words()
    local o = open_cells()
    for _, w in ipairs(lv.words) do
      if not found[w.text] then
        local all = true
        for _, c in ipairs(w.cells) do if not o[c[1] .. "," .. c[2]] then all = false end end
        if all then found[w.text] = true end
      end
    end
    keep()
    scr:redraw("text")
    if finished() then ui.after(600, complete) end
  end
  corner(14, H - 480, "refresh", tr("Mix"), function() for k = #letters, 2, -1 do local q = math.random(k); letters[k], letters[q] = letters[q], letters[k] end picked = {}; ring:redraw("text") end)
  corner(14, H - 124, "search", mode == "ease" and tr("Letter") or tr("Letter · 10"), function()
    local c = hidden_cells()
    if #c == 0 or not pay(10) then return end
    local k = c[math.random(#c)]
    shown[k] = true; fresh = { [k] = true }; p.hints = p.hints + 1; p.streak = 0
    check_words() end)
  corner(W - 164, H - 124, "star_outline", mode == "ease" and tr("Word") or tr("Word · 25"), function()
    local left = {}
    for _, w in ipairs(lv.words) do if not found[w.text] then left[#left + 1] = w end end
    if #left == 0 or not pay(25) then return end
    local w = left[math.random(#left)]
    fresh = {}
    for _, c in ipairs(w.cells) do shown[c[1] .. "," .. c[2]] = true; fresh[c[1] .. "," .. c[2]] = true end
    p.hints = p.hints + 2; p.streak = 0
    check_words() end)
  corner(W - 164, H - 480, "archive", function() return trf("Jar %d / 5", st.jar) end, function()
    local l = {}
    for w in pairs(bonus) do l[#l + 1] = w end
    table.sort(l)
    local n = 0
    for _ in pairs(lv.bonus) do n = n + 1 end
    ui.dialog{ title = tr("Bonus words"), text = (#l > 0 and table.concat(l, ", ") or tr("None yet: words that are real but not in the crossword.")) .. "\n\n" .. trf("%d of %d found here. Five of them fill the jar: 10 coins.", #l, n), buttons = { { label = tr("OK") } } } end)
  ui.push_screen(scr)
  if not st.told then
    st.told = true
    ui.dialog{ title = tr("Word Trail"), text = tr("Draw a line through the letters to make a word. You can also tap them one by one; tap the last one twice to finish."), buttons = { { label = tr("OK") } } }
  end
end

-- ---------------------------------------------------------------- home

local home
local function looks()
  local scr
  local function items()
    local out = {}
    for _, g in ipairs({ { "tile", tr("Tiles"), TILES }, { "ring", tr("Ring"), RINGS }, { "backdrop", tr("Backdrop"), BACKS } }) do
      for _, l in ipairs(g[3]) do
        local open = st.stars >= l.need
        out[#out + 1] = { title = g[2] .. ": " .. l.label, sub = not open and trn("Opens with %d star", "Opens with %d stars", l.need) or nil, check = open and st[g[1]] == l.id or nil, icon = not open and "lock" or nil, gray = not open and ui.GRAY or nil, fn = function()
          if open then st[g[1]] = l.id; st:save(); scr:set_items(items()); scr:redraw("text") end end }
      end
    end
    return out
  end
  scr = ui.list_screen{ title = tr("Looks"), subtitle = trn("You have %d star", "You have %d stars", st.stars), items = items(), item_h = 96 }
end
local function ease()
  local L, N = {}, {}
  for i = 4, 8 do L[#L + 1] = { id = i, label = tostring(i) } end
  for _, i in ipairs({ 4, 6, 8, 10, 12, 14 }) do N[#N + 1] = { id = i, label = tostring(i) } end
  game.setup{ title = tr("At ease"), values = st.ease, options = { { key = "letters", title = tr("Letters"), choices = L }, { key = "words", title = tr("Words"), choices = N },
    { key = "rare", title = tr("Kind of words"), choices = { { id = "common", label = tr("Everyday words") }, { id = "normal", label = tr("A mixture") }, { id = "rare", label = tr("Rare ones too") } } } },
    on_start = function() st:save(); play_screen("ease", gx.time.now()) end }
end
local function statistics()
  local n = 0
  local items = { { title = tr("Points"), right = tostring(st.points) }, { title = tr("Stars"), right = tostring(st.stars) }, { title = tr("Coins"), right = tostring(st.coins) }, { title = tr("Words found"), right = tostring(st.words_total) }, { title = tr("Bonus words"), right = tostring(st.bonus_total) },
    { title = tr("Longest word"), right = st.longest }, { title = tr("Most words in a row"), right = tostring(st.best_streak) }, { title = tr("Puzzles of the day in a row"), right = tostring(st.daily.streak or 0) } }
  for _, l in ipairs(LANGS) do if st.level[l.id] then items[#items + 1] = { title = trf("Level in %s", l.label), right = tostring(st.level[l.id]) } end end
  ui.list_screen{ title = tr("Statistics"), items = items, item_h = 92 }
end
local function language()
  ui.choose{ title = tr("Words in"), options = LANGS, selected = st.lang, on_choose = function(id) st.lang = id; st.current = nil; st:save(); gen.load(id); home:redraw("text") end }
end

home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
home:add(ui.Header{ title = tr("Word Trail"), back = false, actions = { { icon = "globe", fn = language }, { icon = "stats", fn = statistics } } })
local Home = ui.class(ui.View)
function Home:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  self.z = {}
  local n = level_no()
  local chapter = (n - 1) // 10
  local f, fb, fl = ui.font(26), gx.font.get(96, true, "Noto Serif"), ui.font(34, true)
  -- the trail: ten stones of this chapter
  local y = self.y + 60
  local t = PLACES[chapter % #PLACES + 1]
  S.text((W - fl:width(t)) // 2, y, t, fl)
  local pts = {}
  for i = 0, 9 do pts[i] = { 110 + i * (W - 220) // 9, y + 150 + math.floor(50 * math.sin(i * 1.1 + chapter)) } end
  for i = 1, 9 do S.line(pts[i - 1][1], pts[i - 1][2], pts[i][1], pts[i][2], 4, ui.GRAY) end
  for i = 0, 9 do
    local k = chapter * 10 + i + 1
    local x, yy = pts[i][1], pts[i][2]
    if k < n then S.circle(x, yy, 30, ui.BLACK); ui.draw_icon("check", x - 20, yy - 20, 40, 40, 34, ui.WHITE)
    elseif k == n then S.circle(x, yy, 42, ui.BLACK); local s = tostring(k); local fn = ui.font(30, true); S.text(x - fn:width(s) // 2, yy - fn:height() // 2, s, fn, ui.WHITE)
    else S.circle(x, yy, 30, ui.WHITE); S.circle(x, yy, 30, ui.BLACK, 3); local s = tostring(k); local fn = ui.font(22, true); S.text(x - fn:width(s) // 2, yy - fn:height() // 2, s, fn, ui.DARK) end
  end
  y = y + 260
  local d = gen.difficulty(n)
  S.rrect(90, y, W - 180, 210, 40, ui.BLACK)
  local lt = trf("Level %d", n)
  S.text((W - fb:width(lt)) // 2, y + 24, lt, fb, ui.WHITE)
  local s = trn("%d letter", "%d letters", d.letters) .. "  ·  " .. trn("%d word", "%d words", d.words)
  S.text((W - f:width(s)) // 2, y + 150, s, f, ui.LIGHT)
  self.z[#self.z + 1] = { x = 90, y = y, w = W - 180, h = 210, fn = function() play_screen("trail", level_no()) end }
  y = y + 250
  local today = require("dates").today()
  local done = st.daily.last == today
  local rows = { { tr("Puzzle of the day"), done and trn("Done. %d day in a row", "Done. %d days in a row", st.daily.streak) or (st.daily.last == today - 1 and (st.daily.streak or 0) > 0 and trn("Keep it up: %d day in a row", "Keep it up: %d days in a row", st.daily.streak) or tr("The same for everyone")), "calendar", function() if done then ui.toast(tr("The next one comes tomorrow.")) else play_screen("daily", today) end end },
    { tr("At ease"), tr("Your own mixture, hints are free"), "sun", ease }, { tr("Looks"), trn("%d star", "%d stars", st.stars), "star", looks } }
  for _, r in ipairs(rows) do
    S.rrect_outline(90, y, W - 180, 124, 28, 2, ui.BLACK)
    ui.draw_icon(r[3], 120, y + 26, 72, 72, 56, ui.BLACK)
    S.text(220, y + 22, r[1], ui.font(32, true))
    S.text_ellipsis(220, y + 72, r[2], f, W - 340, ui.DARK)
    self.z[#self.z + 1] = { x = 90, y = y, w = W - 180, h = 124, fn = r[4] }
    y = y + 144
  end
  local line = trf("%d points", st.points) .. "  ·  " .. trn("%d coin", "%d coins", st.coins)
  S.text((W - f:width(line)) // 2, y + 10, line, f, ui.DARK)
end
function Home:on_tap(x, y) for _, z in ipairs(self.z or {}) do if x >= z.x and x < z.x + z.w and y >= z.y and y < z.y + z.h then z.fn() return end end end
home:add(Home{ x = 0, y = 112, w = W, h = H - 112 })
ui.set_root(home)
ui.run{ on_quit = function() st:save() end, on_pause = function() st:save() end }

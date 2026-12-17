--[[
Hardcover - a GlyphexOS app for hardcover.app, the book tracking community.

  Library   your shelves: Currently reading, Want to read, Read, Paused,
            Did not finish; covers, authors, page progress and your rating
  Search    every book on Hardcover by title, author, series or ISBN
  Book      cover, details, description; set the status, rate it (half
            stars), update the page, write a review, add notes and quotes
            to your reading journal, add it to a list, link it to a book on
            this reader
  Lists     your lists and their books
  Goals     your reading challenges with their progress
  Sync      what is synced automatically from this reader: status and
            page progress of the books you read here, books waiting for a
            match, the log, and the options (background, quotes, privacy)

The app also starts in the background with the reader (no screen) and keeps
Hardcover up to date while you read in Lectern (sync.lua).
]]

local ui = require("ui")
local json = require("json")
local H = require("hc")
local Y = require("sync")
local D = require("shelf")
local S = gx.screen
local W, Hh = ui.W, ui.H
local M = 40
local TAB_H = 124
local BACKGROUND = (gx.package.arg or "") == "background"

-- ---------------------------------------------------------------- background sync

local sync_timer
local function schedule_sync()
  if sync_timer then ui.cancel(sync_timer) end
  -- looking costs nothing: a request is made only when something changed here
  -- and the time chosen in the Sync tab has passed
  sync_timer = ui.every(5 * 60 * 1000, function()
    if Y.state.opt.background or not BACKGROUND then Y.run("timer") end
  end)
end

if BACKGROUND then
  if not H.signed_in() or not Y.state.opt.background then gx.exit() end
end

-- ---------------------------------------------------------------- helpers

local function hit(r, x, y) return r and x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

local function pill(x, y, w, h, label, filled, f, disabled)
  f = f or ui.font(28, true)
  S.rrect(x, y, w, h, h // 2, filled and ui.BLACK or ui.WHITE)
  if not filled then S.rrect_outline(x, y, w, h, h // 2, 3, disabled and ui.LIGHT or ui.BLACK) end
  local g = filled and ui.WHITE or (disabled and ui.LIGHT or ui.BLACK)
  S.text_ellipsis(x + math.max(8, (w - f:width(label)) // 2), y + (h - f:height()) // 2, label, f, w - 16, g)
  return { x = x, y = y, w = w, h = h }
end

local function stars(x, y, rating, size, gray)
  size = size or 36
  rating = tonumber(rating) or 0
  local full = ui.icon("star", size)
  local empty = ui.icon("star_outline", size)
  for i = 1, 5 do
    local ic = rating >= i and full or empty
    if ic then S.image(ic, x + (i - 1) * (size + 6), y, gray or ui.BLACK) end
    if rating >= i - 0.5 and rating < i and full then          -- a half star: the left half filled
      local half = full:crop(0, 0, full:width() // 2, full:height())
      S.image(half, x + (i - 1) * (size + 6), y, gray or ui.BLACK)
    end
  end
  return 5 * (size + 6)
end

-- covers: downloaded once into the cache, decoded on demand
local COVERS = (gx.paths and gx.paths.home or "/home/reader") .. "/.cache/org.glyphex.hardcover/covers"
gx.fs.mkdir(COVERS)
local cover_mem, cover_wait = {}, {}
local redraw_soon
local function cover(url, w, h)
  if not url then return nil end
  local name = url:gsub("[^%w]", ""):sub(-60)
  local path = COVERS .. "/" .. name
  local key = name .. "@" .. w .. "x" .. h
  if cover_mem[key] then return cover_mem[key] end
  if gx.fs.stat(path) then
    local img = gx.image.load(path)
    if img then img = img:fit(w, h); cover_mem[key] = img; return img end
    return nil
  end
  if not cover_wait[path] and gx.net.online() then
    local id = gx.net.get(url, { to = path, max = 3 * 1024 * 1024 })
    if id then cover_wait[path] = id; cover_wait[id] = path end
  end
  return nil
end

local function draw_cover(url, x, y, w, h)
  local img = cover(url, w, h)
  if img then
    S.image(img, x + (w - img:width()) // 2, y + (h - img:height()) // 2)
  else
    S.rrect(x, y, w, h, 8, 0xEE)
    S.rrect_outline(x, y, w, h, 8, 2, ui.LIGHT)
    ui.draw_icon("book", x + (w - 48) // 2, y + (h - 48) // 2, 48, 48, 40, ui.GRAY, false)
  end
end

local function ago(t)
  local d = gx.time.now() - (t or 0)
  if d < 90 then return tr("just now") elseif d < 3600 then return trf("%s min ago", (d // 60))
  elseif d < 86400 then return trf("%s h ago", (d // 3600)) else return trf("%s d ago", (d // 86400)) end
end

-- ---------------------------------------------------------------- frame and tabs

local TABS = {
  { id = "library", label = tr("Library"), icon = "book" },
  { id = "search", label = tr("Search"), icon = "search" },
  { id = "lists", label = tr("Lists"), icon = "contents" },
  { id = "goals", label = tr("Goals"), icon = "target" },
  { id = "sync", label = tr("Sync"), icon = "refresh" },
}
local tab = "library"
local root = ui.View{ x = 0, y = 0, w = W, h = Hh, bg = ui.WHITE }
local content
local show_tab, open_book   -- forward

local TabBar = ui.class(ui.View)
function TabBar:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  S.fill(self.x, self.y, self.w, 2, ui.BLACK)
  local cw = self.w // #TABS
  for i, t in ipairs(TABS) do
    local x = self.x + (i - 1) * cw
    local on = tab == t.id
    if on then S.fill(x + 24, self.y + 2, cw - 48, 7, ui.BLACK) end
    ui.draw_icon(t.icon, x + (cw - 60) // 2, self.y + 18, 60, 60, 48, on and ui.BLACK or ui.DARK, false)
    if t.id == "sync" and next(Y.state.needs) then S.circle(x + cw // 2 + 30, self.y + 24, 11, ui.BLACK) end
    local f = ui.font(22, on)
    S.text(x + (cw - f:width(t.label)) // 2, self.y + self.h - f:height() - 12, t.label, f, on and ui.BLACK or ui.DARK)
  end
end
function TabBar:on_tap(x)
  local i = math.max(1, math.min(#TABS, (x - self.x) // (self.w // #TABS) + 1))
  show_tab(TABS[i].id)
end
local tabbar = TabBar{ x = 0, y = Hh - TAB_H, w = W, h = TAB_H }

local redraw_soon_t
redraw_soon = function()
  if redraw_soon_t then return end
  redraw_soon_t = ui.after(600, function() redraw_soon_t = nil; if content and not BACKGROUND then ui.redraw_all("text") end end)
end

-- ---------------------------------------------------------------- sign in

local SignIn = ui.class(ui.View)

-- numbered steps: returns the y under them
local function steps(y, list, f)
  local nf = ui.font(28, true)
  for i, t in ipairs(list) do
    S.circle(M + 22, y + 20, 22, ui.BLACK)
    local n = tostring(i)
    S.text(M + 22 - nf:width(n) // 2, y + 20 - nf:height() // 2, n, nf, ui.WHITE)
    local lines = S.text_wrap(M + 64, y, t, f, W - 2 * M - 64, 6, 4)
    y = y + math.max(48, lines * (f:height() + 4)) + 18
  end
  return y
end

function SignIn:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local y = self.y + 40
  self.btn = {}
  local body, small = ui.font(28), ui.font(24)
  if self.dev then
    S.text(M, y, tr("Sign in to Hardcover"), ui.font(44, true))
    y = y + 110
    S.text(M, y, tr("On your phone or computer, open"), ui.font(30))
    y = y + 56
    S.text(M, y, H.LINK_PAGE, ui.font(48, true))
    y = y + 90
    S.text(M, y, tr("and enter this code:"), ui.font(30))
    y = y + 60
    local code = self.dev.user_code or ""
    local cf = ui.font(64, true)
    local spaced = code:gsub("(.)", "%1 "):gsub(" $", "")
    S.rrect_outline(M, y, W - 2 * M, 150, 24, 4, ui.BLACK)
    S.text((W - cf:width(spaced)) // 2, y + (150 - cf:height()) // 2, spaced, cf)
    y = y + 190
    S.text_wrap(M, y, self.msg or tr("Waiting for you to approve your Hardcover app…"), ui.font(26), W - 2 * M, 3, 4, ui.DARK)
    y = y + 120
    self.btn.cancel = pill(M, y, W - 2 * M, 96, tr("Cancel"), false)
    return
  end
  if self.mode == "token" then
    S.text(M, y, tr("Personal token"), ui.font(44, true))
    y = y + 90
    y = steps(y, {
      trf("On a phone or computer, sign in to Hardcover and open %s to make a token. Give it these permissions: %s.", H.TOKEN_PAGE, H.SCOPE:gsub(" ", ", ")),
      tr("Type the token here, or save it as “Hardcover token.txt” in the home folder of this reader (over USB or FTP) and read it from the file. The file is deleted once the token works."),
    }, body)
    y = y + 20
    self.btn.type_token = pill(M, y, W - 2 * M, 100, tr("Type the token"), true, ui.font(32, true))
    y = y + 124
    self.btn.file_token = pill(M, y, W - 2 * M, 96, tr("Read “Hardcover token.txt”"), false, ui.font(30, true))
    y = y + 120
    self.btn.back = pill(M, y, W - 2 * M, 96, tr("Back"), false, ui.font(30, true))
    if self.msg then S.text_wrap(M, self.y + self.h - 200, self.msg, ui.font(26, true), W - 2 * M, 5, 4) end
    return
  end
  S.text(M, y, tr("Hardcover"), ui.font(48, true))
  y = y + 76
  y = y + S.text_wrap(M, y, tr("Track what you read, rate and review books, keep reading goals. While you read on this Kobo, your progress goes to Hardcover by itself."),
              body, W - 2 * M, 4, 4, ui.DARK) * (body:height() + 4) + 30
  if not H.can_device_sign_in() then
    S.text(M, y, tr("Connect your own Hardcover app (once)"), ui.font(30, true))
    y = y + 56
    y = steps(y, {
      trf("On a phone or computer, sign in to Hardcover and open %s.", H.DEV_APP_PAGE),
      trf("Choose “Mobile, desktop, or CLI”, any name (e.g. “My Kobo”), keep “Device Authorization Grant” on and tick: %s. Save.", H.SCOPE:gsub(" ", ", ")),
      tr("Type the app's Client ID here. It is yours alone: what you do stays within your own Hardcover limits."),
    }, body)
    y = y + 6
    self.btn.client = pill(M, y, W - 2 * M, 104, tr("Type the Client ID"), true, ui.font(32, true))
    y = y + 120
    if H.client_id_in_file() then
      self.btn.client_file = pill(M, y, W - 2 * M, 84, tr("Read “Hardcover client id.txt”"), false, ui.font(28, true))
      y = y + 100
    end
  else
    self.btn.code = pill(M, y, W - 2 * M, 110, tr("Sign in with a code"), true, ui.font(34, true))
    y = y + 126
    S.text_wrap(M, y, tr("You approve on your phone or computer: no password is typed on the Kobo."), small, W - 2 * M, 2, 4, ui.DARK)
    y = y + 80
    local id = H.client_id()
    local shown = #id > 22 and (id:sub(1, 10) .. "…" .. id:sub(-8)) or id
    S.text(M, y + 18, trf("Your Hardcover app: %s", shown), small, ui.DARK)
    self.btn.change = pill(W - M - 180, y, 180, 70, tr("Change"), false, ui.font(26, true))
    y = y + 100
  end
  self.btn.token = pill(M, y, W - 2 * M, 84, tr("Use a personal token instead"), false, ui.font(28, true))
  if self.msg then S.text_wrap(M, self.y + self.h - 170, self.msg, ui.font(26, true), W - 2 * M, 5, 4) end
end

function SignIn:poll()
  if not self.dev then return end
  H.device_poll(self.dev, function(r, detail)
    if not self.dev then return end
    if r == "ok" then
      self.dev = nil
      H.me(function(me, err)
        if me then ui.toast(trf("Signed in as %s", (me.username or me.name or "you")), 2500); Y.run("sign-in"); show_tab("library")
        else self.msg = trf("Signed in, but your profile could not be read: %s", tostring(err)); self:redraw("text") end
      end)
    elseif r == "pending" or r == "slow_down" then
      if r == "slow_down" then self.interval = (self.interval or 5) + 5 end
      if gx.time.now() > self.deadline then self.dev = nil; self.msg = tr("The code expired. Try again."); self:redraw("text") return end
      self.timer = ui.after((self.interval or 5) * 1000, function() self:poll() end)
    else
      self.dev = nil
      self.msg = r == "denied" and tr("Sign-in was declined on Hardcover.") or r == "expired" and tr("The code expired. Try again.")
                 or (trf("Sign-in failed: %s", tostring(detail)))
      self:redraw("text")
    end
  end)
end

function SignIn:on_tap(x, y)
  local b = self.btn or {}
  local function signed_in() ui.toast(tr("Signed in"), 2000); Y.run("sign-in"); show_tab("library") end
  local function check_token(tok)
    if not gx.net.online() then ui.toast(tr("Connect to Wi-Fi first"), 2500) return end
    self.msg = tr("Checking the token…")
    self:redraw("text")
    H.use_token(tok, function(ok, err)
      if ok then self.mode = nil; signed_in() else self.msg = tostring(err); self:redraw("text") end
    end)
  end
  local function took_client(ok, err)
    self.msg = ok and nil or err
    if ok then ui.toast(tr("Client ID saved: now sign in with a code"), 2500) end
    self:redraw("full")
  end
  if hit(b.code, x, y) then
    if not gx.net.online() then ui.toast(tr("Connect to Wi-Fi first"), 2500) return end
    self.msg = tr("Asking Hardcover for a code…")
    self:redraw("text")
    H.device_start(function(dev, err)
      if not dev then self.msg = tostring(err); self:redraw("text") return end
      self.dev, self.msg = dev, nil
      self.interval = tonumber(dev.interval) or 5
      self.deadline = gx.time.now() + (tonumber(dev.expires_in) or 600)
      self:redraw("full")
      self.timer = ui.after(self.interval * 1000, function() self:poll() end)
    end)
  elseif hit(b.cancel, x, y) then
    if self.timer then ui.cancel(self.timer) end
    self.dev, self.msg = nil, nil
    self:redraw("full")
  elseif hit(b.client, x, y) or hit(b.change, x, y) then
    ui.ask_text{ title = tr("Client ID of your Hardcover app"), text = H.client_id(), placeholder = tr("From hardcover.app/account/developer-apps"),
      max_len = 200, done_label = tr("Save"), on_done = function(t) took_client(H.set_client_id(t)) end }
  elseif hit(b.client_file, x, y) then
    took_client(H.set_client_id(nil))
  elseif hit(b.token, x, y) then
    self.mode, self.msg = "token", nil
    self:redraw("full")
  elseif hit(b.back, x, y) then
    self.mode, self.msg = nil, nil
    self:redraw("full")
  elseif hit(b.type_token, x, y) then
    ui.ask_text{ title = tr("Your Hardcover token"), placeholder = tr("Paste or type the whole token"), max_len = 4000,
      done_label = tr("Sign in"), on_done = function(t) check_token(t) end }
  elseif hit(b.file_token, x, y) then
    check_token(nil)
  end
end

-- ---------------------------------------------------------------- Library

local SHELVES = { { 2, tr("Reading") }, { 1, tr("Want to read") }, { 3, tr("Read") }, { 4, tr("Paused") }, { 5, tr("Did not finish") } }
local shelf = 2

local Library = ui.class(ui.View)
function Library:init() ui.View.init(self); self.page = 1 end

-- what changed on the website since the last look (one request)
function Library:reload(full)
  if not gx.net.online() then ui.toast(tr("Connect to Wi-Fi first"), 2500) return end
  self.err = nil
  ui.toast(full and tr("Reading all your shelves…") or tr("Looking for changes…"), 1200)
  D.pull(full, function(ok, what)
    if not ok then self.err = what; ui.toast(trf("Could not load: %s", tostring(what)), 3000) end
    if content == self then self:redraw("text") end
  end)
end

function Library:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local y = self.y + 20
  -- shelf chips
  local fx = M
  self.chips = {}
  local f = ui.font(24, true)
  for _, s in ipairs(SHELVES) do
    local w = f:width(s[2]) + 44
    if fx + w > W - M then break end
    self.chips[#self.chips + 1] = pill(fx, y, w, 64, s[2], shelf == s[1], f)
    self.chips[#self.chips].status = s[1]
    fx = fx + w + 10
  end
  y = y + 84
  local u = H.user()
  if not D.since and next(D.books) == nil then
    S.text_wrap(M, y + 30, self.err and trf("Could not load: %s", self.err) or (gx.net.online() and tr("Loading your books…") or tr("Connect to Wi-Fi to see your books.")),
           ui.font(28), W - 2 * M, 4, 4, ui.DARK)
    return
  end
  local items = D.shelf(shelf)
  local RH = 190
  local per = math.max(1, (self.y + self.h - y - 60) // RH)
  local pages = math.max(1, (#items + per - 1) // per)
  self.page = math.min(self.page, pages)
  self.pages = pages
  self.rows = {}
  if #items == 0 then
    S.text_wrap(M, y + 30, tr("Nothing on this shelf yet. Find books in Search, or start reading one on this Kobo."), ui.font(28), W - 2 * M, 3, 4, ui.DARK)
  end
  for i = 1, per do
    local ub = items[(self.page - 1) * per + i]
    if not ub then break end
    local ry = y + (i - 1) * RH
    local b = ub.book or {}
    draw_cover(H.cover_url(b), M, ry + 14, 110, 162)
    local tx = M + 140
    local tw = W - tx - M
    S.text_wrap(tx, ry + 16, b.title or "?", ui.font(30, true), tw, 2, 2)
    local nt = math.min(2, ui.font(30, true):lines(b.title or "?", tw, 2))
    local ay = ry + 16 + nt * (ui.font(30, true):height() + 2)
    S.text_ellipsis(tx, ay, H.authors(b), ui.font(24), tw, ui.DARK)
    local pg = ub.read and ub.read.pages
    if shelf == 2 and pg and (b.pages or 0) > 0 then
      local frac = math.min(1, pg / b.pages)
      S.rrect(tx, ry + 128, tw - 200, 14, 7, 0xDD)
      S.rrect(tx, ry + 128, math.max(14, math.floor((tw - 200) * frac)), 14, 7, ui.BLACK)
      S.text(tx + tw - 180, ry + 118, string.format("%d / %d", pg, b.pages), ui.font(22), ui.DARK)
    elseif tonumber(ub.rating) and tonumber(ub.rating) > 0 then
      stars(tx, ry + 116, ub.rating, 30)
    elseif b.pages and b.pages ~= json.null then
      S.text(tx, ry + 118, trf("%s pages%s", b.pages, (b.release_year and b.release_year ~= json.null and (" · " .. b.release_year) or "")), ui.font(22), ui.DARK)
    end
    S.fill(M, ry + RH - 1, W - 2 * M, 1, ui.LIGHT)
    self.rows[#self.rows + 1] = { y = ry, h = RH, ub = ub }
  end
  local fy = self.y + self.h - 54
  if pages > 1 then
    local t = trf("‹  Page %d of %d  ›", self.page, pages)
    S.text((W - ui.font(24):width(t)) // 2, fy + 10, t, ui.font(24), ui.DARK)
  end
  if u then S.text(M, fy + 10, "@" .. (u.username or ""), ui.font(22), ui.DARK) end
  local rt = tr("Refresh")
  local fr = ui.font(24, true)
  S.text(W - M - fr:width(rt), fy + 10, rt, fr)
  self.refresh_btn = { x = W - M - fr:width(rt) - 20, y = fy - 4, w = fr:width(rt) + 40, h = 58 }
end

function Library:on_tap(x, y)
  for _, c in ipairs(self.chips or {}) do
    if hit(c, x, y) then
      shelf = c.status; self.page = 1
      self:redraw("text")
      return
    end
  end
  if hit(self.refresh_btn, x, y) then self:reload(false) return end
  if y > self.y + self.h - 60 and (self.pages or 1) > 1 then
    if x < W / 2 and self.page > 1 then self.page = self.page - 1 elseif x >= W / 2 and self.page < self.pages then self.page = self.page + 1 end
    self:redraw("text")
    return
  end
  for _, r in ipairs(self.rows or {}) do
    if y >= r.y and y < r.y + r.h then open_book(r.ub.book, r.ub) return end
  end
end

function Library:on_swipe(d)
  if d == "left" or d == "up" then if self.page < (self.pages or 1) then self.page = self.page + 1 else return end
  elseif d == "right" or d == "down" then if self.page > 1 then self.page = self.page - 1 else return end end
  self:redraw("text")
end

function Library:on_long_press() self:reload(true) end

-- ---------------------------------------------------------------- Search

local search = { text = "", hits = nil, page = 1, found = 0 }
local Search = ui.class(ui.View)

local function do_search(view, text)
  search.text, search.page, search.hits, search.err = text, 1, nil, nil
  view:redraw("text")
  H.search(text, 1, function(hits, found, err)
    search.hits, search.found, search.err = hits, found or 0, err
    if content == view then view:redraw("text") end
  end)
end

function Search:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local y = self.y + 20
  S.rrect_outline(M, y, W - 2 * M, 90, 45, 3, ui.BLACK)
  ui.draw_icon("search", M + 20, y + 21, 48, 48, 40, ui.DARK, false)
  local q = search.text ~= "" and search.text or tr("Title, author, series or ISBN")
  S.text_ellipsis(M + 84, y + (90 - ui.font(30):height()) // 2, q, ui.font(30), W - 2 * M - 110, search.text ~= "" and ui.BLACK or ui.GRAY)
  self.box = { x = M, y = y, w = W - 2 * M, h = 90 }
  y = y + 120
  self.rows = {}
  if search.err then S.text_wrap(M, y, trf("Search failed: %s", search.err), ui.font(28), W - 2 * M, 3, 4, ui.DARK) return end
  if search.text ~= "" and not search.hits then S.text(M, y, tr("Searching Hardcover…"), ui.font(28), ui.DARK) return end
  if not search.hits then
    S.text_wrap(M, y, tr("Find any book on Hardcover, then set its status, rate it or add it to a list."), ui.font(28), W - 2 * M, 3, 4, ui.DARK)
    return
  end
  if #search.hits == 0 then S.text(M, y, tr("No books found."), ui.font(28), ui.DARK) return end
  S.text(M, y, trn("%s book", "%s books", search.found), ui.font(22, true), ui.DARK)
  y = y + 40
  local RH = 172
  local per = math.max(1, (self.y + self.h - y - 20) // RH)
  for i = 1, per do
    local h = search.hits[(search.page - 1) * per + i]
    if not h then break end
    local ry = y + (i - 1) * RH
    draw_cover(H.cover_url(h), M, ry + 10, 100, 148)
    local tx, tw = M + 130, W - M - 130 - M
    S.text_wrap(tx, ry + 12, h.title or "?", ui.font(28, true), tw, 2, 2)
    local nt = math.min(2, ui.font(28, true):lines(h.title or "?", tw, 2))
    local ay = ry + 12 + nt * (ui.font(28, true):height() + 2)
    S.text_ellipsis(tx, ay, H.authors(h), ui.font(24), tw, ui.DARK)
    local bits = {}
    if h.release_year and h.release_year ~= json.null then bits[#bits + 1] = tostring(h.release_year) end
    if tonumber(h.pages) and tonumber(h.pages) > 0 then bits[#bits + 1] = trf("%s pages", h.pages) end
    if tonumber(h.rating) and tonumber(h.rating) > 0 then bits[#bits + 1] = string.format("★ %.1f", h.rating) end
    if tonumber(h.users_count) then bits[#bits + 1] = trf("%s readers", h.users_count) end
    S.text_ellipsis(tx, ay + 34, table.concat(bits, " · "), ui.font(22), tw, ui.DARK)
    S.fill(M, ry + RH - 1, W - 2 * M, 1, ui.LIGHT)
    self.rows[#self.rows + 1] = { y = ry, h = RH, hit = h }
  end
  self.per = per
end

function Search:on_tap(x, y)
  if hit(self.box, x, y) then
    ui.edit_text{ title = tr("Search Hardcover"), text = search.text, placeholder = tr("Title, author, series or ISBN"),
      done_label = tr("Search"), allow_empty = false, max_len = 120, on_done = function(t) do_search(self, t) end }
    return
  end
  for _, r in ipairs(self.rows or {}) do
    if y >= r.y and y < r.y + r.h then open_book(r.hit) return end
  end
end

function Search:on_swipe(d)
  if not search.hits or not self.per then return end
  local pages = math.max(1, (#search.hits + self.per - 1) // self.per)
  if (d == "left" or d == "up") and search.page < pages then search.page = search.page + 1
  elseif (d == "right" or d == "down") and search.page > 1 then search.page = search.page - 1 else return end
  self:redraw("text")
end

-- ---------------------------------------------------------------- the book page

local PRIVACY = { [1] = tr("Everyone"), [2] = tr("Followers"), [3] = tr("Only me") }

local function local_books_for(book_id)
  local t = {}
  for path, l in pairs(Y.state.links) do if l.book_id == book_id then t[#t + 1] = path end end
  return t
end

open_book = function(book, ub)
  if not book or not book.id then return end
  local scr = ui.View{ x = 0, y = 0, w = W, h = Hh, bg = ui.WHITE }
  local B = ui.class(ui.View)
  local v = B{ x = 0, y = 112, w = W, h = Hh - 112 }
  -- the copy on the reader: no request for a book that is on a shelf
  if not D.books[book.id] and ub and ub.book_id then D.put(ub) end
  local st = { book = book, ub = D.books[book.id], page = 1 }
  local function close() ui.pop_screen() end
  scr:add(ui.Header{ title = book.title or tr("Book"), back = close })
  local function reload()
    st.ub = D.books[book.id]
    D.save()
    if content then v:redraw("text") end
  end
  if not book.description and gx.net.online() then
    H.book(book.id, function(full)
      if full then for k, x in pairs(full) do if book[k] == nil or book[k] == json.null then book[k] = x end end end
      v:redraw("text")
    end)
  end

  function B:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local y = self.y + 24
    draw_cover(H.cover_url(book), M, y, 220, 330)
    local tx, tw = M + 250, W - M - 250 - M
    S.text_wrap(tx, y, book.title or "?", ui.font(36, true), tw, 3, 2)
    local nt = math.min(3, ui.font(36, true):lines(book.title or "?", tw, 3))
    local ty = y + nt * (ui.font(36, true):height() + 2) + 6
    S.text_wrap(tx, ty, H.authors(book), ui.font(28), tw, 2, 2, ui.DARK)
    ty = ty + 80
    local bits = {}
    if tonumber(book.pages) and tonumber(book.pages) > 0 then bits[#bits + 1] = trf("%s pages", book.pages) end
    if book.release_year and book.release_year ~= json.null then bits[#bits + 1] = tostring(book.release_year) end
    S.text(tx, ty, table.concat(bits, " · "), ui.font(24), ui.DARK)
    ty = ty + 40
    if tonumber(book.rating) and tonumber(book.rating) > 0 then
      S.text(tx, ty, trf("Hardcover: ★ %.2f (%s ratings)", book.rating, tostring(book.ratings_count or "?")), ui.font(24), ui.DARK)
    end
    y = y + 360
    -- your status
    local u = st.ub
    local status = u and u.status_id or nil
    S.text(M, y, tr("YOUR SHELF"), ui.font(22, true), ui.DARK)
    y = y + 36
    self.status_btns = {}
    local sw = (W - 2 * M - 2 * 12) // 3
    local order = { 1, 2, 3, 4, 5 }
    for i, s in ipairs(order) do
      local r, c = (i - 1) // 3, (i - 1) % 3
      local label = H.STATUS[s]
      self.status_btns[i] = pill(M + c * (sw + 12), y + r * 78, sw, 66, label, status == s, ui.font(22, true))
      self.status_btns[i].s = s
    end
    if u then
      self.remove = pill(M + 2 * (sw + 12), y + 78, sw, 66, tr("Remove"), false, ui.font(22, true))
    else self.remove = nil end
    y = y + 2 * 78 + 16
    -- rating
    S.text(M, y + 10, tr("YOUR RATING"), ui.font(22, true), ui.DARK)
    local rx = M + 260
    stars(rx, y, u and u.rating or 0, 48)
    self.rating = { x = rx, y = y - 10, w = 5 * 54, h = 70 }
    if u and tonumber(u.rating) and u.rating > 0 then S.text(rx + 5 * 54 + 16, y + 10, string.format("%.1f", u.rating), ui.font(26, true)) end
    y = y + 80
    -- progress
    self.prog = nil
    if status == 2 then
      local pg = u.read and u.read.pages or 0
      local total = tonumber(book.pages) or 0
      S.text(M, y + 10, tr("PROGRESS"), ui.font(22, true), ui.DARK)
      S.text(M + 260, y + 6, total > 0 and trf("page %d of %d", pg, total) or (trf("page %s", pg)), ui.font(28, true))
      self.prog = pill(W - M - 220, y - 4, 220, 66, tr("Update"), false, ui.font(24, true))
      y = y + 80
    end
    -- actions
    local aw = (W - 2 * M - 2 * 12) // 3
    self.acts = {
      pill(M, y, aw, 76, tr("Journal"), false, ui.font(24, true)),
      pill(M + aw + 12, y, aw, 76, tr("Add to list"), false, ui.font(24, true), not u),
      pill(M + 2 * (aw + 12), y, aw, 76, tr("Review"), false, ui.font(24, true), not u),
    }
    y = y + 100
    -- linked here?
    local here = local_books_for(book.id)
    if #here > 0 then
      S.text_ellipsis(M, y, trf("On this Kobo: %s · synced", (here[1]:match("([^/]+)$") or here[1])), ui.font(22), W - 2 * M, ui.DARK)
      y = y + 40
    end
    -- description
    local desc = book.description
    if type(desc) == "string" and desc ~= "" then
      desc = desc:gsub("<[^>]+>", ""):gsub("&amp;", "&"):gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("\r", "")
      S.fill(M, y, W - 2 * M, 2, ui.LIGHT)
      local lines = math.max(1, (self.y + self.h - y - 30) // (ui.font(26):height() + 4))
      S.text_wrap(M, y + 16, desc, ui.font(26), W - 2 * M, lines, 4)
    end
  end

  local function need_ub(fn)
    if st.ub then fn(st.ub) return end
    ui.toast(tr("Put it on a shelf first"), 2000)
  end

  function B:on_tap(x, y)
    for _, b in ipairs(self.status_btns or {}) do
      if hit(b, x, y) then
        local s = b.s
        if st.ub and st.ub.status_id == s then return end
        ui.toast(H.STATUS[s] .. "…", 1000)
        H.set_status(book.id, st.ub and st.ub.id, s, function(r, err)
          if not r then ui.toast(trf("Not changed: %s", tostring(err)), 3000) return end
          D.put{ id = r.id or (st.ub and st.ub.id), book_id = book.id, status_id = s, book = book, changed = os.date("!%Y-%m-%dT%H:%M:%S") }
          if s == 3 then D.books[book.id].read = nil end
          for path, l in pairs(Y.state.links) do if l.book_id == book.id and s ~= 2 then l.last_status = s end end
          reload()
        end)
        return
      end
    end
    if hit(self.remove, x, y) then
      ui.confirm{ title = tr("Remove from your shelves?"), text = tr("Your rating, review and reads of this book on Hardcover are deleted."),
        ok = tr("Remove"), on_ok = function()
          H.remove(st.ub.id, function(ok, err)
            if ok then D.remove(book.id); reload() else ui.toast(tostring(err), 3000) end
          end)
        end }
      return
    end
    if hit(self.rating, x, y) then
      need_ub(function(u)
        local r = math.max(0.5, math.min(5, math.floor((x - self.rating.x) / 54 * 2 + 1) / 2))
        if tonumber(u.rating) == r then r = 0 end            -- tap the same rating again: clear it
        H.set_rating(u.id, r, function(res, err)
          if res then u.rating = r > 0 and r or nil; reload() else ui.toast(tostring(err), 3000) end
        end)
      end)
      return
    end
    if hit(self.prog, x, y) then
      local read = st.ub.read
      ui.edit_text{ title = tr("Page you are on"), text = read and tostring(read.pages) or "", placeholder = tr("Page"),
        max_len = 6, done_label = tr("Save"), allow_empty = false, on_done = function(t)
          local p = tonumber(t)
          if not p then ui.toast(tr("A page number, please")) return end
          p = math.floor(p)
          H.set_progress(st.ub.id, read and read.id or nil, p, function(r, err)
            if r then
              st.ub.read = st.ub.read or { id = r.id, started_at = H.today() }
              st.ub.read.pages = p
              reload()
            else ui.toast(tostring(err), 3000) end
          end)
        end }
      return
    end
    local a = self.acts or {}
    if hit(a[1], x, y) then
      H.journal(book.id, function(entries, err)
        local items = {
          { title = tr("+ Add a note"), bold = true, fn = function()
              ui.edit_text{ title = trf("Note about %s", (book.title or tr("this book"))), placeholder = tr("Your thoughts…"), done_label = tr("Save"),
                allow_empty = false, max_len = 2000, on_done = function(t)
                  ui.choose{ title = tr("Who can see it?"), options = { { id = 3, label = tr("Only me") }, { id = 2, label = tr("Followers") }, { id = 1, label = tr("Everyone") } },
                    selected = 3, on_choose = function(p)
                      H.add_entry(book.id, "note", t, p, function(r, e2) ui.toast(r and tr("Note saved") or tostring(e2), 2500) end)
                    end }
                end }
            end },
          { title = tr("+ Add a quote"), bold = true, fn = function()
              ui.edit_text{ title = trf("Quote from %s", (book.title or tr("this book"))), placeholder = tr("The line you want to remember"), done_label = tr("Save"),
                allow_empty = false, max_len = 2000, on_done = function(t)
                  H.add_entry(book.id, "quote", t, Y.state.opt.quote_privacy, function(r, e2) ui.toast(r and tr("Quote saved") or tostring(e2), 2500) end)
                end }
            end },
        }
        for _, e in ipairs(entries or {}) do
          local when = type(e.action_at) == "string" and e.action_at:sub(1, 10) or ""
          local entry = type(e.entry) == "string" and e.entry or ""
          items[#items + 1] = { title = (e.event or ""):gsub("_", " ") .. (entry ~= "" and (": " .. entry) or ""),
                                sub = when .. " · " .. (PRIVACY[e.privacy_setting_id] or "") }
        end
        if not entries and err then items[#items + 1] = { title = tr("Could not load the journal"), sub = tostring(err) } end
        ui.list_screen{ title = tr("Reading journal"), items = items }
      end)
      return
    end
    if hit(a[2], x, y) then
      need_ub(function()
        H.lists(function(lists, err)
          if not lists then ui.toast(tostring(err), 3000) return end
          local items = {}
          for _, l in ipairs(lists) do
            items[#items + 1] = { title = l.name, sub = trf("%s books", (l.books_count or 0)), fn = function()
              ui.pop_screen()
              H.add_to_list(l.id, book.id, function(r, e2) ui.toast(r and (trf("Added to %s", l.name)) or tostring(e2), 2500) end)
            end }
          end
          ui.list_screen{ title = tr("Add to a list"), items = items, empty = tr("You have no lists yet: make one on hardcover.app.") }
        end)
      end)
      return
    end
    if hit(a[3], x, y) then
      need_ub(function(u)
        ui.edit_text{ title = tr("Your review"), text = type(u.review_raw) == "string" and u.review_raw or "",
          placeholder = tr("What did you think?"), done_label = tr("Publish"), allow_empty = true, max_len = 8000,
          on_done = function(t)
            ui.dialog{ title = tr("Spoilers?"), text = tr("Does your review reveal the plot?"), buttons = {
              { label = tr("No"), on_tap = function() H.set_review(u.id, t, false, function(r, e) if r then u.review_raw = t; D.save() end ui.toast(r and tr("Review saved") or tostring(e), 2500) end) end },
              { label = tr("Yes"), on_tap = function() H.set_review(u.id, t, true, function(r, e) if r then u.review_raw = t; D.save() end ui.toast(r and tr("Review saved") or tostring(e), 2500) end) end },
            } }
          end }
      end)
      return
    end
  end
  scr:add(v)
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- Lists

-- Lists and goals change rarely: asked for once a day, or with Refresh.
local kept = json.decode(gx.fs.read("cache.json") or "{}") or {}
local function keep(what, v) kept[what] = { at = gx.time.now(), v = v }; gx.fs.write("cache.json", json.encode(kept)) end
local function kept_value(what)
  local k = kept[what]
  if type(k) == "table" then return k.v, gx.time.now() - (k.at or 0) > 86400 end
  return nil, true
end
--- Draw what we have; ask for it when it is old (once per opening of the tab).
local function load_kept(view, what, ask)
  local v, old = kept_value(what)
  if (old or view.force) and not view.asked and gx.net.online() then
    view.asked, view.force = true, nil
    ask(function(r, err)
      if r then keep(what, r) else view.err = err end
      if content == view then view:redraw("text") end
    end)
  end
  return v
end

local Lists = ui.class(ui.View)
function Lists:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local y = self.y + 24
  S.text(M, y, tr("Your lists"), ui.font(36, true))
  y = y + 70
  self.lists = load_kept(self, "lists", H.lists)
  if not self.lists then
    S.text(M, y, self.err or tr("Loading…"), ui.font(28), ui.DARK)
    return
  end
  self.rows = {}
  if #self.lists == 0 then S.text_wrap(M, y, tr("No lists yet. Lists you make on hardcover.app appear here."), ui.font(28), W - 2 * M, 3, 4, ui.DARK) end
  for i, l in ipairs(self.lists) do
    local ry = y + (i - 1) * 150
    if ry + 150 > self.y + self.h then break end
    local x = M
    for k = 1, math.min(4, #(l.list_books or {})) do
      local b = l.list_books[k].book
      draw_cover(H.cover_url(b), x, ry + 12, 80, 120)
      x = x + 58
    end
    local tx = M + 300
    S.text_ellipsis(tx, ry + 24, l.name or "", ui.font(30, true), W - tx - M)
    S.text(tx, ry + 70, trf("%s books", (l.books_count or 0)), ui.font(24), ui.DARK)
    S.fill(M, ry + 149, W - 2 * M, 1, ui.LIGHT)
    self.rows[#self.rows + 1] = { y = ry, h = 150, l = l }
  end
end
function Lists:on_tap(x, y)
  for _, r in ipairs(self.rows or {}) do
    if y >= r.y and y < r.y + r.h then
      local items = {}
      for _, lb in ipairs(r.l.list_books or {}) do
        local b = lb.book
        items[#items + 1] = { title = b.title, sub = H.authors(b), fn = function() open_book(b) end }
      end
      ui.list_screen{ title = r.l.name, items = items, empty = tr("This list is empty.") }
      return
    end
  end
end
function Lists:on_long_press() self.asked, self.force = nil, true; self:redraw("text"); ui.toast(tr("Refreshing…"), 1000) end

-- ---------------------------------------------------------------- Goals

local Goals = ui.class(ui.View)
function Goals:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local y = self.y + 24
  local u = H.user()
  S.text(M, y, (u and (u.name ~= json.null and u.name or u.username)) or tr("You"), ui.font(36, true))
  if u then S.text(M, y + 54, "@" .. (u.username or "") .. (u.books and u.books ~= json.null and (trf(" · %s books", u.books)) or ""), ui.font(24), ui.DARK) end
  y = y + 120
  S.text(M, y, tr("READING GOALS"), ui.font(22, true), ui.DARK)
  S.fill(M, y + 36, W - 2 * M, 3, ui.BLACK)
  y = y + 56
  self.goals = load_kept(self, "goals", H.goals)
  if not self.goals then
    S.text(M, y, self.err or tr("Loading…"), ui.font(28), ui.DARK)
    return
  end
  if #self.goals == 0 then
    S.text_wrap(M, y, tr("No reading goal yet. Set one on hardcover.app (for example: 24 books this year) and follow it here."), ui.font(28), W - 2 * M, 3, 4, ui.DARK)
  end
  for _, g in ipairs(self.goals) do
    if y + 200 > self.y + self.h then break end
    local goal, prog = tonumber(g.goal) or 0, tonumber(g.progress) or 0
    local unit = g.metric == "pages" and "pages" or "books"
    S.text_ellipsis(M, y, (type(g.description) == "string" and g.description ~= "") and g.description or (goal .. " " .. unit), ui.font(30, true), W - 2 * M)
    S.text(M, y + 50, trf("%d of %d %s · %s to %s", prog, goal, unit, tostring(g.start_date):sub(1, 10), tostring(g.end_date):sub(1, 10)),
           ui.font(24), ui.DARK)
    local frac = goal > 0 and math.min(1, prog / goal) or 0
    S.rrect_outline(M, y + 92, W - 2 * M, 34, 17, 3, ui.BLACK)
    S.rrect(M + 4, y + 96, math.max(26, math.floor((W - 2 * M - 8) * frac)), 26, 13, ui.BLACK)
    S.text(W - M - ui.font(26, true):width(math.floor(frac * 100) .. " %"), y + 140, math.floor(frac * 100) .. " %", ui.font(26, true))
    y = y + 200
  end
end
function Goals:on_long_press() self.asked, self.force = nil, true; self:redraw("text"); ui.toast(tr("Refreshing…"), 1000) end

-- ---------------------------------------------------------------- Sync

local Sync = ui.class(ui.View)
local EVERY = { [15] = tr("while you read, every 15 minutes"), [30] = tr("while you read, every half hour"), [60] = tr("while you read, every hour"),
                [180] = tr("while you read, every 3 hours") }
function Sync:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local st = Y.state
  local y = self.y + 24
  S.text(M, y, tr("Sync from this Kobo"), ui.font(36, true))
  local nlinks = 0
  for _ in pairs(st.links) do nlinks = nlinks + 1 end
  local line = Y.running() and tr("Syncing now…") or (st.last > 0 and (trf("Last sync %s", ago(st.last))) or tr("Not synced yet"))
  S.text(M, y + 56, line .. " · " .. trn("%s book linked", "%s books linked", nlinks), ui.font(24), ui.DARK)
  self.now = pill(W - M - 230, y + 4, 230, 76, tr("Sync now"), true, ui.font(26, true), Y.running())
  y = y + 110
  -- options
  local opts = {
    { "background", tr("Sync in the background"), EVERY[st.opt.minutes] or EVERY[30] },
    { "auto", tr("Link books by themselves"), tr("when the title and an author clearly match") },
    { "finish", tr("Mark books as read"), tr("when you finish them on this Kobo") },
    { "goals", tr("Share reading goals"), tr("yearly goals here and on Hardcover are kept the same") },
    { "quotes", tr("Share highlights as quotes"), trf("new highlights go to your reading journal (%s)", (PRIVACY[st.opt.quote_privacy] or "")) },
  }
  self.opts = {}
  for i, o in ipairs(opts) do
    local ry = y + (i - 1) * 96
    S.text(M, ry + 14, o[2], ui.font(28, true))
    S.text_ellipsis(M, ry + 54, o[3], ui.font(22), W - 2 * M - 150, ui.DARK)
    local on = st.opt[o[1]]
    local tx = W - M - 110
    S.rrect(tx, ry + 18, 110, 60, 30, on and ui.BLACK or ui.WHITE)
    if not on then S.rrect_outline(tx, ry + 18, 110, 60, 30, 3, ui.BLACK) end
    S.circle(on and tx + 80 or tx + 30, ry + 48, 22, on and ui.WHITE or ui.BLACK)
    S.fill(M, ry + 95, W - 2 * M, 1, ui.LIGHT)
    self.opts[i] = { x = 0, y = ry, w = W, h = 96, key = o[1] }
  end
  y = y + #opts * 96 + 14
  -- the monthly limit
  local used, limit, plan = H.usage()
  local t = trf("%d of %d requests used this month", used, limit)
  S.text(M, y, t, ui.font(24), ui.DARK)
  local ch = tr("Change")
  S.text(W - M - ui.font(24, true):width(ch), y, ch, ui.font(24, true))
  S.rrect_outline(M, y + 38, W - 2 * M, 16, 8, 2, ui.BLACK)
  S.rrect(M, y + 38, math.max(16, (W - 2 * M) * math.min(used, limit) // limit), 16, 8, ui.BLACK)
  self.usage = { x = 0, y = y - 8, w = W, h = 70 }
  y = y + 76
  -- books waiting for a match
  local needs = Y.needs_list()
  self.need_rows = {}
  if #needs > 0 then
    S.text(M, y, trf("NEEDS A MATCH (%s)", #needs), ui.font(22, true))
    S.fill(M, y + 36, W - 2 * M, 3, ui.BLACK)
    y = y + 44
    for i, n in ipairs(needs) do
      if i > 3 then break end
      S.text_ellipsis(M, y + 12, n.title, ui.font(28, true), W - 2 * M - 60)
      S.text_ellipsis(M, y + 50, n.author ~= "" and n.author or tr("Tap to choose the Hardcover book"), ui.font(22), W - 2 * M - 60, ui.DARK)
      S.text(W - M - ui.font(40, true):width("›"), y + 20, "›", ui.font(40, true), ui.DARK)
      self.need_rows[#self.need_rows + 1] = { y = y, h = 90, n = n }
      y = y + 90
    end
    y = y + 10
  end
  -- log
  S.text(M, y, tr("WHAT WAS SENT"), ui.font(22, true), ui.DARK)
  S.fill(M, y + 36, W - 2 * M, 2, ui.LIGHT)
  y = y + 46
  for _, e in ipairs(st.log) do
    if y + 40 > self.y + self.h - 110 then break end
    S.text_ellipsis(M, y, ago(e.t) .. " · " .. e.text, ui.font(22), W - 2 * M, ui.DARK)
    y = y + 36
  end
  if #st.log == 0 then S.text(M, y, tr("Nothing yet."), ui.font(22), ui.GRAY) end
  local u = H.user()
  self.out = pill(M, self.y + self.h - 96, W - 2 * M, 80, trf("Sign out%s", (u and (" (@" .. (u.username or "") .. ")") or "")), false, ui.font(26, true))
end

local function choose_match(n)
  local items = {}
  for _, h in ipairs(n.hits or {}) do
    items[#items + 1] = { title = h.title, sub = H.authors(h) .. (h.release_year and h.release_year ~= json.null and (" · " .. h.release_year) or "") ..
                          (tonumber(h.pages) and (trf(" · %s pages", h.pages)) or ""),
      fn = function() ui.pop_screen(); Y.link(n.path, h, true); ui.toast(tr("Linked"), 1500); Y.run("linked") end }
  end
  items[#items + 1] = { title = tr("Search Hardcover…"), bold = true, fn = function()
    ui.edit_text{ title = trf("Search for %s", n.title), text = n.title .. " " .. (n.author or ""), done_label = tr("Search"), allow_empty = false,
      on_done = function(t)
        H.search(t, 1, function(hits, _, err)
          if not hits then ui.toast(tostring(err), 3000) return end
          n.hits = hits
          ui.pop_screen()
          choose_match(n)
        end)
      end }
  end }
  items[#items + 1] = { title = tr("It is not on Hardcover"), sub = tr("Never sync this book"), fn = function() ui.pop_screen(); Y.unlink(n.path, true) end }
  ui.list_screen{ title = trf("Which book is “%s”?", n.title), items = items }
end

function Sync:on_tap(x, y)
  if hit(self.now, x, y) then
    if not gx.net.online() then ui.toast(tr("Connect to Wi-Fi first"), 2500) return end
    Y.run("now", function(r) ui.toast(r == "done" and tr("Synced") or r, 2000) end)
    self:redraw("text")
    return
  end
  if hit(self.usage, x, y) then
    local _, _, plan = H.usage()
    ui.menu{ title = tr("Requests"), w = 760, items = {
      { label = tr("Free member: 5,000 a month"), bold = plan == "free", fn = function() H.set_plan("free"); self:redraw("text") end },
      { label = tr("Supporter: 50,000 a month"), bold = plan == "supporter", fn = function() H.set_plan("supporter"); self:redraw("text") end },
      { label = EVERY[15], bold = Y.state.opt.minutes == 15, fn = function() Y.state.opt.minutes = 15; Y.save(); self:redraw("text") end },
      { label = EVERY[30], bold = Y.state.opt.minutes == 30, fn = function() Y.state.opt.minutes = 30; Y.save(); self:redraw("text") end },
      { label = EVERY[60], bold = Y.state.opt.minutes == 60, fn = function() Y.state.opt.minutes = 60; Y.save(); self:redraw("text") end },
      { label = EVERY[180], bold = Y.state.opt.minutes == 180, fn = function() Y.state.opt.minutes = 180; Y.save(); self:redraw("text") end },
    } }
    return
  end
  for _, o in ipairs(self.opts or {}) do
    if hit(o, x, y) then
      if o.key == "quotes" and not Y.state.opt.quotes then
        ui.choose{ title = tr("Who can see the quotes?"), options = { { id = 3, label = tr("Only me") }, { id = 2, label = tr("Followers") }, { id = 1, label = tr("Everyone") } },
          selected = Y.state.opt.quote_privacy, on_choose = function(p)
            Y.state.opt.quote_privacy = p; Y.state.opt.quotes = true; Y.save(); ui.redraw_all("full") end }
        return
      end
      Y.state.opt[o.key] = not Y.state.opt[o.key]
      Y.save()
      self:redraw("text")
      return
    end
  end
  for _, r in ipairs(self.need_rows or {}) do
    if y >= r.y and y < r.y + r.h then choose_match(r.n) return end
  end
  if hit(self.out, x, y) then
    ui.confirm{ title = tr("Sign out of Hardcover?"), text = tr("This reader stops syncing. Your data on Hardcover stays."), ok = tr("Sign out"),
      on_ok = function() H.sign_out(function() end); D.clear(); gx.fs.remove("cache.json"); show_tab("library") end }
  end
end

-- ---------------------------------------------------------------- tabs

local VIEWS = { library = Library, search = Search, lists = Lists, goals = Goals, sync = Sync }

show_tab = function(id)
  tab = id or tab
  root:clear_children()
  if not H.signed_in() then
    content = SignIn{ x = 0, y = 0, w = W, h = Hh }
    root:add(content)
  else
    content = VIEWS[tab]{ x = 0, y = 0, w = W, h = Hh - TAB_H }
    root:add(content)
    root:add(tabbar)
  end
  ui.set_root(root)
  ui.redraw_all("full")
end

-- a sync ended (or brought something): the shelves and the Sync tab show it
Y.on_change(function()
  if (tab == "sync" or tab == "library") and content and content.redraw and ui.screen_depth() == 0 then redraw_soon() end
end)

schedule_sync()
if not BACKGROUND then show_tab(H.signed_in() and "library" or nil) end
if H.signed_in() then ui.after(BACKGROUND and 20000 or 1500, function() Y.run(BACKGROUND and "start" or "open") end) end

local was_online = gx.net.online()
ui.run{
  root = BACKGROUND and root or nil,
  on_async = function(ev)
    if H.on_async(ev) then return end
    if ev.key == "net" and cover_wait[ev.id] then
      local path = cover_wait[ev.id]
      cover_wait[ev.id], cover_wait[path] = nil, nil
      gx.net.forget(ev.id)
      redraw_soon()
    end
  end,
  on_wake = function() if H.signed_in() then ui.after(15000, function() Y.run("wake") end) end end,
  on_setting = function(ev)
    if ev.key and ev.key:match("^wifi") then
      local now = gx.net.online()
      if now and not was_online and H.signed_in() then ui.after(3000, function() Y.run("wifi") end) end
      was_online = now
    end
  end,
  on_wifi = function()
    local now = gx.net.online()
    if now and not was_online and H.signed_in() then ui.after(3000, function() Y.run("wifi") end) end
    was_online = now
  end,
  on_resume = function(ev)
    if BACKGROUND and ev and (ev.result or ""):match("^launch:") then BACKGROUND = false; Y.run("open") end
    show_tab(tab)
  end,
  on_quit = function() Y.save() end,
}

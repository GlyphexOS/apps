--[[
AniList - your manga lists on GlyphexOS (not affiliated with AniList).

  Lists      Reading, Plan to read, Completed, Paused, Dropped, Rereading;
             change status, chapters, volumes, score and notes
  Discover   trending, popular, top rated, new; by genre or country; search
  Sync       what you read on this reader moves your progress by itself: the
             series of your library are matched to AniList, finished chapters
             and volumes are sent (never backwards), in the background too
]]

local ui = require("ui")
local flow = require("flow")
local A = require("ani")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 30
local opt = A.state.opt

-- ---------------------------------------------------------------- in the background

local function due() return gx.time.now() - (A.state.synced or 0) >= opt.minutes * 60 - 30 end
local home
local function redraw_home() if home and ui.screen_depth() == 0 and not ui.paused and not ui.top_overlay() then home.rebuild(); home:redraw("text") end end
local function sync(quiet)
  if not quiet then ui.toast(tr("Syncing…"), 2000) end
  A.sync("", function(n, err)
    if not quiet then ui.toast(n and (n > 0 and trn("%d change sent", "%d changes sent", n) or tr("Everything is up to date")) or trf("Not synced: %s", err or "?"), 3000) end
    redraw_home()
  end)
end
local function tick() if opt.background and A.signed_in() and due() and gx.net.online() and not A.syncing() then sync(true) end end

-- ---------------------------------------------------------------- a grid of covers

local redraw_at
local function cover_ready(scr)
  return function()
    if redraw_at then return end
    redraw_at = ui.after(700, function() redraw_at = nil; if ui.app.root == scr and not ui.paused and not ui.top_overlay() then scr:redraw("text") end end)
  end
end
local media_screen

-- The box a cover is drawn in: as large as fits into bw x bh with the shape
-- of a manga cover (about 7:10), so placeholders and pictures line up.
local function cover_box(bw, bh)
  local w = math.min(bw, bh * 7 // 10)
  return w, math.min(bh, w * 10 // 7)
end

--- A whole cover (never cropped), centred in the box at x, y (bw x bh);
--- the gray placeholder with the title while it loads.
local function draw_cover(scr, m, x, y, bw, bh, big)
  local img = A.cover(m, bw, bh, cover_ready(scr), big)
  if img then
    local iw, ih = img:width(), img:height()
    local ix, iy = x + (bw - iw) // 2, y + bh - ih       -- standing on the line below
    S.image(img, ix, iy)
    S.rect(ix, iy, iw, ih, 2, ui.BLACK)
    return
  end
  local w, h = cover_box(bw, bh)
  local px, py = x + (bw - w) // 2, y + bh - h
  S.fill(px, py, w, h, ui.LIGHT)
  S.text_wrap(px + 12, py + 16, A.title(m), ui.font(24, true), w - 24, 5, 2, ui.DARK)
  S.rect(px, py, w, h, 2, ui.BLACK)
end

local function draw_cell(scr, m, sub, x, y, w, h)
  S.fill(x, y, w, h, ui.WHITE)
  local cw, ch = w - 24, h - 92
  draw_cover(scr, m, x + 12, y + 8, cw, ch)
  local f, fs = ui.font(22, true), ui.font(20)
  S.text_ellipsis(x + 12, y + ch + 14, A.title(m), f, cw)
  S.text_ellipsis(x + 12, y + ch + 46, sub or "", fs, cw, ui.DARK)
end
local FORMAT = { MANGA = tr("Manga"), NOVEL = tr("Novel"), ONE_SHOT = tr("One-shot") }
local COUNTRY = { JP = tr("Manga"), KR = tr("Manhwa"), CN = tr("Manhua"), TW = tr("Manhua") }
local function kind(m) return m.format == "MANGA" and COUNTRY[m.countryOfOrigin or "JP"] or FORMAT[m.format] or "" end
local function progress_text(e)
  local m = e.media
  local t = tostring(e.progress or 0) .. (m.chapters and (" / " .. m.chapters) or "")
  return (e.progress or 0) == 0 and (e.progressVolumes or 0) > 0 and trf("vol. %s", e.progressVolumes .. (m.volumes and (" / " .. m.volumes) or "")) or trf("ch. %s", t)
end

--- load(page, cb(list of media, more))
local function grid(title, load, subtitle)
  local items, page, more = {}, 0, true
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr.header = scr:add(ui.Header{ title = title, subtitle = subtitle or tr("Loading…") })
  local ch = (H - 112 - 92) // 3
  local pager
  local function next_page()
    if not more then return end
    more = false
    page = page + 1
    load(page, function(list, has)
      if not list then scr.header.subtitle = trf("Not loaded: %s", has or "?"); if ui.app.root == scr then scr:redraw("text") end return end
      for _, m in ipairs(list) do items[#items + 1] = m end
      more = has == true
      scr.header.subtitle = subtitle or (#items == 0 and tr("Nothing found")) or nil
      local keep = pager.page
      pager:set_items(items)
      pager.page = keep
      if ui.app.root == scr then scr:redraw("text") end
    end)
  end
  pager = scr:add(ui.Pager{ x = M - 12, y = 112, w = W - 2 * M + 24, h = H - 112, cols = 4, item_h = ch, items = {}, footer = true,
    draw_item = function(_, m, x, y, w, h)
      local e = A.entries[m.id]
      draw_cell(scr, m, e and (A.STATUS_NAME[e.status] .. " · " .. progress_text(e)) or (kind(m) .. (m.averageScore and ("  ·  " .. m.averageScore .. "%") or "")), x, y, w, h)
    end })
  pager.on_item = function(_, m) media_screen(m) end
  local flip = pager.flip
  function pager:flip(d)
    flip(self, d)
    if d > 0 and self.page >= self:pages() - 1 then next_page() end
  end
  ui.push_screen(scr)
  next_page()
  return scr
end

-- ---------------------------------------------------------------- one manga

local function need_sign_in()
  if A.signed_in() then return false end
  ui.dialog{ title = tr("Sign in first"), text = tr("Changing your lists needs a sign-in: Settings > Account."), buttons = { { label = tr("OK") } } }
  return true
end

local function change(m, fields, after)
  if need_sign_in() then return end
  ui.toast(tr("Saving…"), 1500)
  A.push({ { media = m, fields = fields } }, function(ok, err)
    ui.toast(ok and tr("Saved") or trf("Not saved: %s", err or "?"), ok and 1500 or 3500)
    if after then after() end
  end)
end

local function edit_entry(m, after)
  if need_sign_in() then return end
  local scr
  local items
  local function upd() if ui.app.root == scr then scr:set_items(items()); scr:redraw("text") end if after then after() end end
  local function number(title, v, max, key)
    ui.ask_text{ title = title .. (max and ("  (0–" .. max .. ")") or ""), text = tostring(v or 0), done_label = tr("Save"), allow_empty = false, on_done = function(t)
      local n = tonumber(t)
      if not n or n < 0 then ui.toast(tr("A number, please")) return end
      change(m, { [key] = math.floor(max and math.min(n, max) or n) }, upd)
    end }
  end
  items = function()
    local e = A.entries[m.id] or {}
    local out = {
      { title = tr("Status"), right = e.status and A.STATUS_NAME[e.status] or tr("not in your lists"), fn = function()
        local o = {}
        for _, s in ipairs(A.STATUS) do o[#o + 1] = { id = s, label = A.STATUS_NAME[s] } end
        ui.choose{ title = tr("Status"), options = o, selected = e.status, on_choose = function(id) change(m, { status = id }, upd) end } end },
      { title = tr("Chapters read"), right = tostring(e.progress or 0) .. (m.chapters and (" / " .. m.chapters) or ""), fn = function() number(tr("Chapters read"), e.progress, m.chapters, "progress") end },
      { title = tr("Volumes read"), right = tostring(e.progressVolumes or 0) .. (m.volumes and (" / " .. m.volumes) or ""), fn = function() number(tr("Volumes read"), e.progressVolumes, m.volumes, "progressVolumes") end },
      { title = tr("Score"), right = (e.score or 0) > 0 and (e.score // 1 .. " / 100") or "—", fn = function()
        local o = { { id = 0, label = tr("No score") } }
        for s = 100, 5, -5 do o[#o + 1] = { id = s, label = s .. "  ·  " .. ("%.1f / 10"):format(s / 10) } end
        ui.choose{ title = tr("Score"), options = o, selected = e.score and e.score // 1, on_choose = function(id) change(m, { score = id }, upd) end } end },
      { title = tr("Times reread"), right = tostring(e["repeat"] or 0), fn = function() number(tr("Times reread"), e["repeat"], nil, "repeats") end },
      { title = tr("Notes"), sub = e.notes and e.notes:gsub("\n", " ") or nil, fn = function()
        ui.edit_text{ title = tr("Notes"), text = e.notes or "", done_label = tr("Save"), allow_empty = true, on_done = function(t) change(m, { notes = t }, upd) end } end },
      { title = tr("Private"), sub = tr("Only you see it on AniList"), check = e.private == true, fn = function() change(m, { private = not e.private }, upd) end },
    }
    if e.id then out[#out + 1] = { title = tr("Remove from my lists"), icon = "trash", fn = function()
      ui.confirm{ title = trf("Remove %s?", A.title(m)), text = tr("Progress, score and notes on AniList are deleted."), ok = tr("Remove"), on_ok = function()
        A.delete(e, function(ok, err) ui.toast(ok and tr("Removed") or trf("Not saved: %s", err or "?")); upd() end) end } end } end
    return out
  end
  scr = ui.list_screen{ title = A.title(m), items = items(), item_h = 112 }
end

local RELATION = { ADAPTATION = tr("Adaptation"), PREQUEL = tr("Prequel"), SEQUEL = tr("Sequel"), SIDE_STORY = tr("Side story"), SPIN_OFF = tr("Spin-off"), ALTERNATIVE = tr("Alternative"), PARENT = tr("Main story"), CHARACTER = tr("Same characters"), SOURCE = tr("Source"), OTHER = tr("Related"), SUMMARY = tr("Summary"), COMPILATION = tr("Compilation"), CONTAINS = tr("Contains") }
local PUBLISHING = { FINISHED = tr("Finished"), RELEASING = tr("Still coming out"), NOT_YET_RELEASED = tr("Not out yet"), CANCELLED = tr("Cancelled"), HIATUS = tr("On hiatus") }

media_screen = function(m)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local full, err
  scr.header = scr:add(ui.Header{ title = A.title(m), subtitle = kind(m) .. (m.startDate and m.startDate.year and ("  ·  " .. m.startDate.year) or "") })
  local Top = ui.class(ui.View)
  local edit_btn, plus_btn
  function Top:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local cw, ch = 280, 400
    local img = A.cover(m, cw, ch, cover_ready(scr), true)
    if img then
      local iw, ih = img:width(), img:height()
      S.image(img, M + (cw - iw) // 2, self.y + 20)
      S.rect(M + (cw - iw) // 2, self.y + 20, iw, ih, 2, ui.BLACK)
    else
      S.fill(M, self.y + 20, cw, ch, ui.LIGHT)
      S.rect(M, self.y + 20, cw, ch, 2, ui.BLACK)
    end
    local x, y, w = M + cw + 30, self.y + 20, W - 2 * M - cw - 30
    local f, fb = ui.font(26), ui.font(26, true)
    local function line(l, v)
      if not v or v == "" then return end
      S.text(x, y, l, f, ui.DARK)
      local lw = f:width(l) + 14
      S.text_ellipsis(x + lw, y, v, fb, w - lw)
      y = y + 42
    end
    line(tr("Status"), PUBLISHING[m.status])
    line(tr("Length"), table.concat({ m.volumes and trn("%d volume", "%d volumes", m.volumes) or nil, m.chapters and trn("%d chapter", "%d chapters", m.chapters) or nil }, ", "))
    line(tr("Score"), m.averageScore and (m.averageScore .. "%") or nil)
    if full and full.staff then local n = {}; for _, s in ipairs(full.staff.edges or {}) do if (s.role or ""):find("Story") or (s.role or ""):find("Art") then n[#n + 1] = s.node.name.full end end line(tr("By"), table.concat(n, ", ")) end
    line(tr("Genres"), table.concat(m.genres or {}, ", "))
    local e = A.entries[m.id]
    if e then line(tr("You"), A.STATUS_NAME[e.status] .. "  ·  " .. progress_text(e) .. ((e.score or 0) > 0 and ("  ·  " .. e.score // 1) or "")) end
  end
  scr:add(Top{ x = 0, y = 112, w = W, h = 440 })
  local text = scr:add(flow.View{ x = 0, y = 112 + 440 + 100, w = W, h = H - 112 - 540, margin = M + 6, blocks = { { text = tr("Loading…"), font = ui.font(26), gray = ui.DARK } } })
  local bw = (W - 2 * M - 2 * 16) // 3
  local function btn(i, label, style, fn)
    local b = scr:add(ui.Button{ x = M + (i - 1) * (bw + 16), y = 112 + 440, w = bw, h = 84, label = label, style = style, font = ui.font(26, true) })
    b.on_tap = fn
    return b
  end
  local function labels()
    local e = A.entries[m.id]
    edit_btn.label = e and tr("Change") or tr("Add to a list")
    plus_btn.label = e and trf("Read ch. %d", (e.progress or 0) + 1) or tr("Plan to read")
  end
  local function changed() labels(); if ui.app.root == scr then scr:redraw("text") end end
  edit_btn = btn(1, "", "filled", function() edit_entry(m, labels) end)
  plus_btn = btn(2, "", "outline", function()
    local e = A.entries[m.id]
    if not e then change(m, { status = "PLANNING" }, changed) return end
    local f = { progress = (e.progress or 0) + 1 }
    if m.chapters and f.progress >= m.chapters then f.progress = m.chapters; if m.status == "FINISHED" then f.status = "COMPLETED" end
    elseif e.status ~= "REPEATING" and e.status ~= "CURRENT" then f.status = "CURRENT" end
    change(m, f, changed)
  end)
  btn(3, tr("Download"), "outline", function()
    if not gx.packages.launch("org.glyphex.mangadl", "search " .. (m.title.english or m.title.romaji or A.title(m))) then
      ui.dialog{ title = tr("Download"), text = tr("Install Manga Downloads from the App Store to load chapters onto the reader."), buttons = { { label = tr("OK") } } } end
  end)
  labels()
  local function fill()
    if not full then text:set_blocks({ { text = trf("Not loaded: %s", err or "?"), font = ui.font(26), gray = ui.DARK } }) return end
    local b = {}
    local desc = (full.description or ""):gsub("~!(.-)!~", "[" .. tr("spoiler") .. "]")
    for _, x in ipairs(flow.html(desc, { size = 27 })) do b[#b + 1] = x end
    local tags = {}
    for _, t in ipairs(full.tags or {}) do if not t.isMediaSpoiler and #tags < 8 then tags[#tags + 1] = t.name end end
    if #tags > 0 then b[#b + 1] = { text = table.concat(tags, "  ·  "), font = ui.font(22), gray = ui.DARK, before = 10, after = 12 } end
    local function list(title, l)
      if #l == 0 then return end
      b[#b + 1] = { text = title, font = ui.font(26, true), before = 14, after = 8, keep = true }
      for _, x in ipairs(l) do b[#b + 1] = { runs = { { text = x[1], font = ui.font(27), link = tostring(x[2].id), data = x[2] }, { text = "  " .. x[3], font = ui.font(22), gray = ui.DARK } }, after = 10 } end
    end
    local rel, rec = {}, {}
    for _, r in ipairs(full.relations and full.relations.edges or {}) do if r.node and r.node.type == "MANGA" then rel[#rel + 1] = { A.title(r.node), r.node, RELATION[r.relationType] or r.relationType } end end
    for _, r in ipairs(full.recommendations and full.recommendations.nodes or {}) do local x = r.mediaRecommendation; if x and x.type == "MANGA" then rec[#rec + 1] = { A.title(x), x, (x.averageScore and (x.averageScore .. "%") or "") } end end
    list(tr("Related"), rel)
    list(tr("Readers also like"), rec)
    b[#b + 1] = { text = full.siteUrl or "", font = ui.font(20), gray = ui.DARK, before = 10 }
    text:set_blocks(b)
  end
  text.on_link = function(_, it) if it.data then media_screen(it.data) end end
  ui.push_screen(scr)
  A.details(m.id, function(d, e)
    full, err = d, e
    if d then for k, v in pairs(d) do if m[k] == nil then m[k] = v end end end
    fill()
    if ui.app.root == scr then scr:redraw("text") end
  end)
end

-- ---------------------------------------------------------------- the series on this reader

local function choose_media(name, cb)
  ui.ask_text{ title = tr("Find it on AniList"), text = name, done_label = tr("Search"), allow_empty = false, on_done = function(q)
    ui.toast(tr("Searching…"), 1500)
    A.search(q, 1, function(list, err)
      if not list then ui.toast(trf("Not loaded: %s", err or "?"), 3000) return end
      local items = {}
      for _, m in ipairs(list) do
        items[#items + 1] = { title = A.title(m), sub = kind(m) .. "  ·  " .. (m.startDate and m.startDate.year or "?") .. (m.chapters and ("  ·  " .. trn("%d chapter", "%d chapters", m.chapters)) or "") .. (m.title.romaji and m.title.romaji ~= A.title(m) and ("  ·  " .. m.title.romaji) or ""), fn = function() ui.pop_screen(); cb(m) end }
      end
      ui.list_screen{ title = q, items = items, item_h = 110, empty = tr("Nothing found") }
    end)
  end }
end

local function series_screen()
  local scr
  local items
  local function upd() A.save(); scr:set_items(items()); if ui.app.root == scr then scr:redraw("text") end end
  items = function()
    local out = {}
    for _, s in ipairs(A.local_series()) do
      local m = A.state.matches[s.name]
      local read = s.chapters > 0 and trf("read to chapter %d", s.chapters) or s.volumes > 0 and trf("read to volume %d", s.volumes) or s.started and tr("started") or tr("not read yet")
      out[#out + 1] = { title = s.name, sub = read .. "  ·  " .. (m and m.media and ("AniList: " .. A.title(m.media)) or m and m.id == false and not m.never and tr("not found on AniList, tap to choose") or m and m.never and tr("not synced") or tr("matched at the next sync")),
        icon = m and m.media and "check_circle" or nil, fn = function()
          local it = {}
          if m and m.media then it[#it + 1] = { label = tr("Show on AniList"), fn = function() media_screen(m.media) end } end
          it[#it + 1] = { label = m and m.media and tr("Choose another…") or tr("Choose the manga…"), fn = function() choose_media(s.name, function(x) A.state.matches[s.name] = { id = x.id, media = x }; upd(); if A.signed_in() then sync(true) end end) end }
          it[#it + 1] = { label = m and m.never and tr("Sync this series") or tr("Never sync this series"), fn = function() A.state.matches[s.name] = not (m and m.never) and { id = false, never = true } or nil; upd() end }
          ui.menu{ title = s.name, items = it }
        end }
    end
    return out
  end
  scr = ui.list_screen{ title = tr("Your series"), subtitle = tr("The comics of your library and what they are on AniList"), items = items(), item_h = 112, empty = tr("No comic series in the library yet."), actions = { { label = tr("Sync"), fn = function() if not need_sign_in() then ui.toast(tr("Syncing…")); A.sync("", function(n, err) ui.toast(n and trn("%d change sent", "%d changes sent", n) or trf("Not synced: %s", err or "?")); upd() end) end end } } }
end

-- ---------------------------------------------------------------- account, settings

local function take_token(t)
  ui.toast(tr("Signing in…"), 2500)
  A.sign_in(t, function(u, err)
    if not u then ui.dialog{ title = tr("Not signed in"), text = trf("AniList answered: %s\n\nCopy the whole token; it is about a thousand characters long.", err or "?"), buttons = { { label = tr("OK") } } } return end
    ui.toast(trf("Signed in as %s", u.name), 2500)
    while ui.screen_depth() > 0 do ui.pop_screen() end
    sync(true)
    home.rebuild()
    home:redraw("text")
  end)
end

local function account()
  local id = A.state.client or ""
  local function address() return "https://anilist.co/api/v2/oauth/authorize?client_id=" .. (id ~= "" and id or "ID") .. "&response_type=token" end
  local function copy(text, what)
    gx.clipboard.set(text)
    ui.toast(trf("%s is copied. With KDE Connect it is on your phone or computer too.", what), 4000)
  end
  local DEV = "https://anilist.co/settings/developer"
  local REDIRECT = "https://anilist.co/api/v2/oauth/pin"
  local blocks = {
    { text = tr("Signing in on AniList happens on a phone or computer; only the token it gives you comes onto the reader."), font = ui.font(28), after = 22 },
    { text = tr("1.  Once: open anilist.co/settings/developer and create a new client with any name. As its redirect address paste this one (tap it to copy it):"), font = ui.font(28), after = 8 },
    { runs = { { text = REDIRECT, font = ui.font(26, true), link = "redirect" } }, after = 8 },
    { text = tr("AniList then shows an ID, a short number: type it below."), font = ui.font(28), after = 16 },
    { text = tr("2.  On the phone or computer open:"), font = ui.font(28), after = 8 },
    { runs = { { text = address(), font = ui.font(26, true), link = "sign-in" } }, after = 16 },
    { text = tr("3.  Approve, and copy the long token. Bring it here: copy it while KDE Connect is linked (then Paste), or save it as a text file and put it in Documents with FTP or USB."), font = ui.font(28), after = 22 },
    { text = tr("The token is kept on this reader only and is good for a year."), font = ui.font(24), gray = ui.DARK },
  }
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  scr:add(ui.Header{ title = tr("Account"), subtitle = A.user() and (A.signed_in() and trf("Signed in as %s", A.user().name) or trf("Looking at the public lists of %s", A.user().name)) or nil })
  scr:add(flow.View{ x = 0, y = 112, w = W, h = 780, blocks = blocks, on_link = function(link)
    if link == "redirect" then copy(REDIRECT, tr("The redirect address")) else copy(address(), tr("The sign-in address")) end
  end })
  local function b(i, label, fn, style)
    local x = scr:add(ui.Button{ x = M + ((i - 1) % 2) * ((W - 2 * M + 16) // 2), y = 900 + ((i - 1) // 2) * 100, w = (W - 2 * M - 16) // 2, h = 86, label = label, style = style or "outline", font = ui.font(26, true) })
    x.on_tap = fn
  end
  b(1, tr("Type the client ID"), function() ui.ask_text{ title = tr("Client ID"), text = id, done_label = tr("Save"), on_done = function(t) A.state.client = t:match("%d+"); A.save(); ui.pop_screen(); account() end } end)
  b(2, tr("Copy the redirect address"), function() copy(REDIRECT, tr("The redirect address")) end)
  b(3, tr("Copy the sign-in address"), function()
    if id ~= "" then copy(address(), tr("The sign-in address")) return end
    ui.dialog{ title = tr("The client ID comes first"), text = tr("The sign-in address contains your client ID. Create the client on AniList's developer page, then type its ID here."),
      buttons = { { label = tr("Cancel") }, { label = tr("Copy that page's address"), on_tap = function() copy(DEV, tr("The address")) end } } }
  end)
  b(4, tr("Paste the token"), function() ui.clipboard_picker{ title = tr("Which one is the token?"), on_pick = function(t) take_token(t) end } end, "filled")
  b(5, tr("Token from a file"), function() gx.files.pick{ title = tr("The file with the token"), types = "text" } end)
  b(6, tr("Only a user name"), function() ui.ask_text{ title = tr("AniList user name"), done_label = tr("Show"), allow_empty = false, on_done = function(t)
    A.use_name(t, function(u, err)
      if not u then ui.toast(trf("Not found: %s", err or "?"), 3000) return end
      A.load_lists(function() while ui.screen_depth() > 0 do ui.pop_screen() end home.rebuild(); home:redraw("text") end) end) end } end)
  if A.user() then b(7, tr("Sign out"), function() ui.confirm{ title = tr("Sign out?"), text = tr("The token and the lists are deleted from the reader; AniList keeps everything."), ok = tr("Sign out"), on_ok = function() A.sign_out(); ui.pop_screen(); redraw_home() end } end) end
  ui.push_screen(scr)
end

local function settings()
  local scr
  local items
  local function upd() A.save(); scr:set_items(items()); scr:redraw("text") end
  local T = { userPreferred = tr("As in my AniList settings"), english = tr("English"), romaji = tr("Romaji"), native = tr("Native") }
  items = function()
    return {
      { title = tr("Account"), right = A.user() and A.user().name or tr("not signed in"), icon = "person", fn = account },
      { title = tr("Sync in the background"), sub = tr("What you read moves your progress on AniList by itself"), check = opt.background, fn = function() opt.background = not opt.background; upd() end },
      { title = tr("How often"), right = trf("every %s", ui.duration_text(opt.minutes * 60)), fn = function()
        local o = {}
        for _, n in ipairs({ 30, 60, 180, 720, 1440 }) do o[#o + 1] = { id = n, label = ui.duration_text(n * 60) } end
        ui.choose{ title = tr("How often"), options = o, selected = opt.minutes, on_choose = function(n) opt.minutes = n; upd() end } end },
      { title = tr("Match new series by themselves"), sub = tr("Only when the name fits; otherwise choose under Your series"), check = opt.auto, fn = function() opt.auto = not opt.auto; upd() end },
      { title = tr("Add new entries as private"), check = opt.private, fn = function() opt.private = not opt.private; upd() end },
      { title = tr("Titles"), right = T[opt.title], fn = function()
        ui.choose{ title = tr("Titles"), options = { { id = "userPreferred", label = T.userPreferred }, { id = "english", label = T.english }, { id = "romaji", label = T.romaji }, { id = "native", label = T.native } }, selected = opt.title, on_choose = function(id) opt.title = id; upd() end } end },
      { title = tr("Show adult manga"), check = opt.adult, fn = function() opt.adult = not opt.adult; upd() end },
      { title = tr("What was synced"), icon = "clock", fn = function()
        local D = require("dates")
        local l = {}
        for _, x in ipairs(A.state.log) do l[#l + 1] = { title = x.text, sub = D.ago(x.time), size = 26 } end
        ui.list_screen{ title = tr("What was synced"), items = l, item_h = 96, empty = tr("Nothing yet.") } end },
    }
  end
  scr = ui.list_screen{ title = tr("Settings"), items = items(), item_h = 112, on_back = function() ui.pop_screen(); redraw_home() end }
end

-- ---------------------------------------------------------------- discover

local GENRES = { "Action", "Adventure", "Comedy", "Drama", "Fantasy", "Horror", "Mahou Shoujo", "Mecha", "Music", "Mystery", "Psychological", "Romance", "Sci-Fi", "Slice of Life", "Sports", "Supernatural", "Thriller" }
local function discover()
  local function by(sort, extra) return function(page, cb) A.page("sort: $sort" .. (extra or ""), { sort = { sort } }, page, cb) end end
  local items = {
    { title = tr("Trending now"), icon = "bolt", fn = function() grid(tr("Trending now"), by("TRENDING_DESC")) end },
    { title = tr("Most popular"), icon = "star", fn = function() grid(tr("Most popular"), by("POPULARITY_DESC")) end },
    { title = tr("Top rated"), icon = "check_circle", fn = function() grid(tr("Top rated"), by("SCORE_DESC")) end },
    { title = tr("New this year"), icon = "calendar", fn = function()
      local y = gx.time.localtime().year
      grid(tr("New this year"), by("POPULARITY_DESC", (", startDate_greater: %d0000"):format(y))) end },
    { title = tr("Finished series"), icon = "book", fn = function() grid(tr("Finished series"), by("POPULARITY_DESC", ", status: FINISHED")) end },
    { title = tr("Manhwa (Korea)"), icon = "globe", fn = function() grid(tr("Manhwa (Korea)"), by("POPULARITY_DESC", ', countryOfOrigin: "KR"')) end },
    { title = tr("Manhua (China)"), icon = "globe", fn = function() grid(tr("Manhua (China)"), by("POPULARITY_DESC", ', countryOfOrigin: "CN"')) end },
    { title = tr("Light novels"), icon = "file_text", fn = function() grid(tr("Light novels"), by("POPULARITY_DESC", ", format: NOVEL")) end },
    { title = tr("By genre…"), icon = "tag", fn = function()
      local l = {}
      for _, g in ipairs(GENRES) do l[#l + 1] = { title = tr(g), fn = function() grid(tr(g), by("POPULARITY_DESC", (", genre: %q"):format(g))) end } end
      ui.list_screen{ title = tr("Genres"), items = l, item_h = 92 } end },
  }
  ui.list_screen{ title = tr("Discover"), items = items, item_h = 104 }
end

local function find()
  ui.ask_text{ title = tr("Search manga"), done_label = tr("Search"), allow_empty = false, on_done = function(q)
    grid("“" .. q .. "”", function(page, cb) A.search(q, page, cb) end) end }
end

local function statistics()
  if not A.user() then account() return end
  ui.toast(tr("Loading…"), 1500)
  A.stats(function(s, err)
    if not s then ui.toast(trf("Not loaded: %s", err or "?"), 3000) return end
    local b = { { text = trn("%d manga", "%d manga", s.count), font = ui.font(56, true), after = 4 }, { text = trn("%d chapter", "%d chapters", s.chaptersRead) .. "  ·  " .. trn("%d volume", "%d volumes", s.volumesRead), font = ui.font(34), after = 8 },
      { text = trf("Mean score %s", ("%.1f"):format(s.meanScore or 0)), font = ui.font(28), gray = ui.DARK, after = 24 } }
    b[#b + 1] = { text = tr("Genres"), font = ui.font(28, true), after = 8 }
    for _, g in ipairs(s.genres or {}) do b[#b + 1] = { text = tr(g.genre) .. "   " .. g.count, font = ui.font(28), after = 4 } end
    b[#b + 1] = { text = tr("Years"), font = ui.font(28, true), before = 16, after = 8 }
    for _, g in ipairs(s.releaseYears or {}) do b[#b + 1] = { text = g.releaseYear .. "   " .. g.count, font = ui.font(28), after = 4 } end
    flow.screen{ title = trf("%s on AniList", A.user().name), blocks = b }
  end)
end

-- ---------------------------------------------------------------- home

home = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
local tab = "CURRENT"
local header = home:add(ui.Header{ title = "AniList", back = false, actions = { { icon = "search", fn = find }, { icon = "refresh", fn = function() if A.signed_in() then sync() elseif A.user() then A.load_lists(function(ok, err) ui.toast(ok and tr("Loaded") or err); redraw_home() end) else account() end end }, { icon = "settings", fn = settings } } })
local Tabs = ui.class(ui.View)
function Tabs:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  local f = ui.font(22, true)
  local x = M
  self.z = {}
  for _, s in ipairs(A.STATUS) do
    local n = #A.list(s)
    if s ~= "REPEATING" or n > 0 then
      local t = A.STATUS_NAME[s] .. (n > 0 and (" " .. n) or "")
      local w = f:width(t) + 28
      if x + w > W - 6 then break end
      if s == tab then S.rrect(x, self.y + 14, w, 58, 29, ui.BLACK) else S.rrect_outline(x, self.y + 14, w, 58, 29, 2, ui.BLACK) end
      S.text(x + 14, self.y + 14 + (58 - f:height()) // 2, t, f, s == tab and ui.WHITE or ui.BLACK)
      self.z[#self.z + 1] = { x = x, w = w, s = s }
      x = x + w + 8
    end
  end
end
function Tabs:on_tap(x) for _, z in ipairs(self.z or {}) do if x >= z.x and x < z.x + z.w and z.s ~= tab then tab = z.s; home.rebuild(true); home:redraw("text") end end end
home:add(Tabs{ x = 0, y = 112, w = W, h = 86 })
local TOP, BOTTOM = 112 + 86, 110
local pager = home:add(ui.Pager{ x = M - 12, y = TOP, w = W - 2 * M + 24, h = H - TOP - BOTTOM, cols = 4, item_h = (H - TOP - BOTTOM - 92) // 3, items = {}, footer = true,
  draw_item = function(_, e, x, y, w, h) draw_cell(home, e.media, progress_text(e) .. ((e.score or 0) > 0 and ("  ·  " .. e.score // 1) or ""), x, y, w, h) end })
pager.on_item = function(_, e) media_screen(e.media) end
local Empty = ui.class(ui.View)
function Empty:draw_self()
  S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
  S.text_wrap(80, self.y + 120, A.user() and tr("This list is empty.") or tr("Sign in, or show the public lists of a user name: Settings > Account. Discover and search work without an account."), ui.font(30), W - 160, 6, 6, ui.DARK)
end
local empty = home:add(Empty{ x = 0, y = TOP, w = W, h = H - TOP - BOTTOM })
local bt = { { tr("Discover"), discover }, { tr("Your series"), series_screen }, { tr("Statistics"), statistics } }
local bw = (W - 2 * M - 32) // 3
for i, b in ipairs(bt) do
  local x = home:add(ui.Button{ x = M + (i - 1) * (bw + 16), y = H - 96, w = bw, h = 80, label = b[1], style = "filled", font = ui.font(26, true) })
  x.on_tap = b[2]
end
function home.rebuild(first)
  local l = A.list(tab)
  local p = pager.page
  pager:set_items(l)
  if not first then pager.page = math.min(p or 1, pager:pages()) end
  pager.hidden = #l == 0
  empty.hidden = #l > 0
  local D = require("dates")
  header.subtitle = A.user() and (A.user().name .. (A.state.synced and A.signed_in() and ("  ·  " .. trf("synced %s", D.ago(A.state.synced) or "?")) or not A.signed_in() and ("  ·  " .. tr("only looking")) or "")) or nil
end

local function open_arg(a)
  local q = a and a:match("^search (.+)$")
  if q then grid("“" .. q .. "”", function(page, cb) A.search(q, page, cb) end) end
end

if gx.package.arg == "background" and not (A.signed_in() and opt.background) then gx.exit() end
home.rebuild(true)
ui.set_root(home)
if gx.package.arg ~= "background" then
  open_arg(gx.package.arg)
  ui.after(800, function() if A.signed_in() then if due() and gx.net.online() then sync(true) end end end)
end
ui.every(10 * 60 * 1000, tick)
function ui.on_exit()
  A.save()
  if opt.background and A.signed_in() and gx.system.background() then return false end
end
ui.run{
  on_resume = function(ev)
    local a = ev.result and ev.result:match("^launch:(.*)$")
    if a then open_arg(a) end
    if ev.result == "files:picked" then
      local p = (gx.files.result() or {})[1]
      local t = p and gx.fs.read(p)
      if t then take_token(t) end
    end
    redraw_home()
  end,
  on_wake = function() ui.after(25000, tick) end,
  on_wifi = function() tick() end,
  on_quit = function() A.save() end,
}

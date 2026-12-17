--[[
Greyscale - a GlyphexOS app.

A screen on top of the system's converter (gx.gray, docs/sdk/grayscale.md):
pictures become single-channel JPEG or PNG files, books (EPUB, CBZ, CBR) are
rewritten with grey pictures and everything else untouched.

  start      Pictures, Books & comics, and the choices that apply to both
  pictures   thumbnails, newest first; tap to select, then Convert
  books      the library's EPUB, CBZ and CBR files; tap to select, then Convert
  working    one picture at a time, so the progress shows and Stop works; what
             is finished stays finished, a half-written file is never left
  result     what changed and how much space it saved

Started with a file ("Open with" in the file manager): offers to convert it.

A new file only takes the place of the old one when it is complete (the
system writes next to it and renames), so stopping, sleep or an empty battery
cannot damage a book.
]]

local ui = require("ui")
local json = require("json")
local S = gx.screen
local W, H = ui.W, ui.H
local M = 40
local HOME = gx.paths.home
local OUT = HOME .. "/Pictures/Greyscale"
local CACHE = gx.package.cache_dir

-- ---------------------------------------------------------------- small helpers

local function base(p) return p:match("([^/]+)$") or p end
local function dir_of(p) return p:match("^(.*)/[^/]+$") or "/" end
local function stem(p) local b = base(p); return b:match("^(.+)%.[^%.]+$") or b end
local function ext(p) return (base(p):match("%.([^%.]+)$") or ""):lower() end
local function plural(n, one, many) return n .. " " .. (n == 1 and one or many) end
local function size_of(p) local s = gx.fs.stat(p); return s and s.size or 0 end

-- "name.ext", "name (2).ext", ... : never overwrites anything
local function free_name(dir, name, e)
  local p = dir .. "/" .. name .. "." .. e
  local n = 2
  while gx.fs.stat(p) do p = dir .. "/" .. name .. " (" .. n .. ")." .. e; n = n + 1 end
  return p
end

-- ---------------------------------------------------------------- the choices (kept between starts)

local opts = { replace_pics = false, replace_books = true, fit = false, contrast = false, quality = 85 }
do
  local t = gx.fs.read("options.json")
  local ok, o = pcall(json.decode, t or "")
  if ok and type(o) == "table" then
    for k, v in pairs(opts) do if type(o[k]) == type(v) then opts[k] = o[k] end end
  end
end
local function save_opts() gx.fs.write("options.json", json.encode(opts)) end

local function gray_opts()
  return { max_w = opts.fit and ui.SCREEN_W or 0, max_h = opts.fit and ui.SCREEN_H or 0,
           quality = opts.quality, contrast = opts.contrast }
end

-- ---------------------------------------------------------------- working

--[[ work(tasks): tasks = { { kind = "picture"|"book", path, title, replace }, ... }
     Every step handles one picture; between two steps the app is free to
     answer a tap, which is what makes Stop immediate. ]]
local function work(tasks, done_fn)
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local r = { files = 0, already = 0, pictures = 0, kept = 0, before = 0, after = 0, errors = {}, out = {}, stopped = false }
  local i, job, sub = 1, nil, nil
  local last_draw, over = 0, false

  local Bar = ui.class(ui.View)
  function Bar:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    local t = tasks[math.min(i, #tasks)]
    local f, fs, fb = ui.font(30), ui.font(24), ui.font(34, true)
    local y = self.y
    S.text(M, y, #tasks > 1 and trf("%d of %d", math.min(i, #tasks), #tasks) or tr("One moment"), fb)
    y = y + fb:height() + 24
    S.text_wrap(M, y, t.title or base(t.path), f, W - 2 * M, 2, 4)
    y = y + 2 * (f:height() + 4) + 26
    -- how far: files that are done plus the part of the current one
    local part = sub and sub.total > 0 and sub.done / sub.total or 0
    local done = math.min(1, (i - 1 + part) / #tasks)
    S.rrect_outline(M, y, W - 2 * M, 36, 18, 3, ui.BLACK)
    local bw = math.floor((W - 2 * M - 12) * done)
    if bw >= 24 then S.rrect(M + 6, y + 6, bw, 24, 12, ui.BLACK) end
    y = y + 36 + 26
    if sub then S.text(M, y, trf("Page or file %d of %d", sub.done, sub.total), fs, ui.DARK) end
    y = y + fs:height() + 10
    local saved = r.before - r.after + (sub and sub.bytes_in - sub.bytes_out or 0)
    if saved > 0 then S.text(M, y, trf("%s saved so far", ui.size_text(saved)), fs, ui.DARK) end
  end
  local bar = Bar{ x = 0, y = 260, w = W, h = 460 }

  local function finish()
    if over then return end
    over = true
    if job then job:cancel(); job = nil end
    if r.books then gx.books.scan(); gx.books.changed() end
    ui.pop_screen()
    done_fn(r)
  end
  local function stop() r.stopped = true; finish() end

  scr:add(ui.Header{ title = tr("Making it grey"), back = stop })
  scr:add(bar)
  scr:add(ui.Label{ x = M, y = 780, w = W - 2 * M, h = 120, lines = 3, valign = "top", gray = ui.DARK, font = ui.font(24),
    text = tr("A long comic takes a few minutes. You can stop at any time: what is finished stays, and the file being worked on keeps its colours.") })
  local btn = scr:add(ui.Button{ x = (W - 420) // 2, y = H - 190, w = 420, h = 110, label = tr("Stop") })
  function btn:on_tap() stop() end

  local function progress()
    if gx.uptime() - last_draw < 1500 then return end
    last_draw = gx.uptime()
    bar:redraw("text")
  end
  local function fail(t, err)
    r.errors[#r.errors + 1] = { title = t.title or base(t.path), err = tostring(err) }
  end

  local function next_task() i = i + 1; sub = nil; job = nil end

  local function step()
    if over then return end
    local t = tasks[i]
    if not t then finish(); return end
    if t.kind == "picture" then
      local before = size_of(t.path)
      local dst = t.path
      if not t.replace then gx.fs.mkdir(OUT); dst = free_name(OUT, stem(t.path), ext(t.path) == "png" and "png" or "jpg") end
      local res, err = gx.gray.convert(t.path, dst, gray_opts())
      if not res then fail(t, err)
      elseif res.already and t.replace then r.already = r.already + 1
      else
        -- a WebP becomes a JPEG: the picture has a new name, the old file goes
        if t.replace and res.path ~= t.path then gx.fs.remove(t.path) end
        r.files = r.files + 1
        r.pictures = r.pictures + 1
        r.before, r.after = r.before + before, r.after + res.bytes_out
        r.out[#r.out + 1] = res.path
      end
      next_task()
    else
      if not job then
        local before = size_of(t.path)
        local space = gx.files.space()
        if space and space.free < before + 16 * 1024 * 1024 then
          fail(t, tr("not enough free space on the card"))
          next_task()
          progress()
          ui.after(10, step)
          return
        end
        local e = ext(t.path)
        if e == "cbr" then e = "cbz" end
        t.dst = t.replace and (dir_of(t.path) .. "/" .. stem(t.path) .. "." .. e)
                or free_name(dir_of(t.path), trf("%s (grey)", stem(t.path)), e)
        -- a CBR next to a CBZ of the same name: leave that one alone
        if t.replace and t.dst ~= t.path and gx.fs.stat(t.dst) then t.dst = free_name(dir_of(t.path), stem(t.path), e) end
        local err
        job, err = gx.gray.book(t.path, t.dst, gray_opts())
        if not job then fail(t, err); next_task() end
      end
      if job then
        local p, err = job:step()
        if not p then fail(t, err); next_task()
        else
          sub = p
          if p.finished then
            if p.converted == 0 and p.kept == 0 then
              r.already = r.already + 1
              if not t.replace then gx.fs.remove(t.dst) end
            else
              r.files = r.files + 1
              r.pictures = r.pictures + p.converted
              r.kept = r.kept + p.kept
              r.before, r.after = r.before + p.bytes_in, r.after + p.bytes_out
            end
            if t.replace and t.dst ~= t.path then gx.fs.remove(t.path) end
            r.books = true
            next_task()
          end
        end
      end
    end
    progress()
    ui.after(10, step)
  end
  ui.push_screen(scr)
  ui.after(50, step)
end

-- ---------------------------------------------------------------- the result

local function show_result(r, again)
  local lines = {}
  if r.files > 0 then
    lines[#lines + 1] = trf("%s grey now (%s).", plural(r.files, tr("file is"), tr("files are")), plural(r.pictures, "picture", "pictures"))
    local saved = r.before - r.after
    if saved > 1024 and r.before > 0 then
      lines[#lines + 1] = trf("%s became %s: %s %% less.", ui.size_text(r.before), ui.size_text(r.after), math.floor(saved * 100 / r.before + 0.5))
    end
  end
  if r.already > 0 then lines[#lines + 1] = trf("%s grey already.", plural(r.already, tr("file was"), tr("files were"))) end
  if r.kept > 0 then lines[#lines + 1] = trf("%s left as they are (a format this cannot write, or damaged).", plural(r.kept, tr("picture was"), tr("pictures were"))) end
  if r.stopped then lines[#lines + 1] = tr("Stopped: the rest was not changed.") end
  for n, e in ipairs(r.errors) do
    if n > 3 then lines[#lines + 1] = trf("… and %s more", (#r.errors - 3)); break end
    lines[#lines + 1] = e.title .. ": " .. e.err
  end
  if #lines == 0 then lines[1] = tr("Nothing was changed.") end
  local buttons = {}
  if #r.out > 0 then
    buttons[#buttons + 1] = { label = tr("Show"), on_tap = function()
      ui.image_viewer{ path = r.out[1], paths = r.out, index = 1 } end }
  end
  buttons[#buttons + 1] = { label = tr("OK") }
  if again then again() end
  ui.dialog{ title = #r.errors > 0 and r.files == 0 and tr("Not converted") or r.files > 0 and tr("Done") or tr("Nothing to do"),
             text = table.concat(lines, "\n\n"), buttons = buttons }
end

-- ---------------------------------------------------------------- pictures

local PIC = { png = 1, jpg = 1, jpeg = 1, jpe = 1, jfif = 1, bmp = 1, webp = 1, gif = 1, tga = 1, psd = 1, ppm = 1, qoi = 1 }
local SKIP = { Apps = 1, Homes = 1, Readers = 1, Fonts = 1, Dictionaries = 1, Books = 1 }

local function find_pictures()
  local list = {}
  local function scan(dir, depth)
    if depth > 5 or #list >= 2000 then return end
    for _, e in ipairs(gx.files.list(dir) or {}) do
      local p = dir .. "/" .. e.name
      if e.name:sub(1, 1) == "." then
      elseif e.dir then
        if not SKIP[e.name] and p ~= OUT then scan(p, depth + 1) end
      elseif PIC[ext(e.name)] and e.size > 0 then
        list[#list + 1] = { path = p, name = e.name, size = e.size, mtime = e.mtime }
      end
    end
  end
  scan(HOME, 1)
  table.sort(list, function(a, b) return a.mtime > b.mtime end)
  return list
end

local function thumb_file(pic)
  local h = 5381
  local key = pic.path .. "|" .. pic.size .. "|" .. pic.mtime
  for n = 1, #key do h = (h * 33 + key:byte(n)) % 4294967296 end
  return string.format("%s/%08x-%d.png", CACHE, h, pic.size)
end

local function pictures_screen()
  local pics = find_pictures()
  local sel, nsel = {}, 0
  local cell = W // 3
  local scr = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local header, grid
  local timer

  local function tasks_of()
    local t = {}
    for _, p in ipairs(pics) do if sel[p.path] then t[#t + 1] = { kind = "picture", path = p.path, replace = opts.replace_pics } end end
    return t
  end
  local function update_header()
    header.subtitle = nsel > 0 and (trf("%s selected", nsel)) or (trf("%s · tap to select", plural(#pics, "picture", "pictures")))
    header.actions[2].disabled = nsel == 0
    header.actions[2].filled = nsel > 0
    header:redraw("text")
  end
  local function convert()
    if nsel == 0 then return end
    local where = opts.replace_pics and tr("The originals are replaced: the colours are gone for good.")
                  or tr("The grey copies go to Pictures/Greyscale; the originals stay.")
    ui.confirm{ title = plural(nsel, "picture", "pictures"), text = where, ok = tr("Convert"), on_ok = function()
      work(tasks_of(), function(r)
        show_result(r, function()
          local old = {}                               -- unchanged pictures keep their thumbnails
          for _, p in ipairs(pics) do old[p.path .. p.mtime .. p.size] = p.thumb end
          pics, sel, nsel = find_pictures(), {}, 0
          for _, p in ipairs(pics) do p.thumb = old[p.path .. p.mtime .. p.size] end
          grid:set_items(pics)
          update_header()
          grid:redraw("text")
        end)
      end)
    end }
  end
  header = scr:add(ui.Header{ title = tr("Pictures"), subtitle = "", back = function()
      if timer then ui.cancel(timer); timer = nil end
      ui.pop_screen()
    end,
    actions = { { label = tr("All"), fn = function()
        local all = nsel < #pics
        sel, nsel = {}, 0
        if all then for _, p in ipairs(pics) do sel[p.path] = true end; nsel = #pics end
        update_header(); grid:redraw("text")
      end }, { label = tr("Convert"), fn = convert } } })
  if #pics == 0 then
    header.subtitle = nil
    header.actions = {}
    scr:add(ui.Label{ x = M + 20, y = 320, w = W - 2 * M - 40, h = 300, lines = 6, valign = "top", font = ui.font(30), gray = ui.DARK,
      text = tr("No pictures yet. Download some with the Browser or the Downloads app, or copy them over USB, FTP or KDE Connect, then come back here.") })
    ui.push_screen(scr)
    return
  end

  -- thumbnails are made one at a time after the page is on screen: a large photo takes a second
  local function load_next()
    timer = nil
    local per = grid:per_page()
    for n = 1, per do
      local p = pics[(grid.page - 1) * per + n]
      if p and p.thumb == nil then
        local f = thumb_file(p)
        local t = gx.fs.stat(f) and gx.image.load(f)
        if not t then
          local img = gx.image.load(p.path)
          if img then
            t = img:fit(cell - 28, cell - 28)
            gx.fs.mkdir(CACHE)
            t:save(f)
          end
        end
        p.thumb = t or false
        if ui.app.root == scr then                     -- not under the progress screen or the viewer
          local x, y, w, h = grid:cell(n)
          grid.draw_item(grid, p, x, y, w, h)
          ui.repaint_overlays()                        -- a dialog may be open by now
          ui.request_refresh("text")
        end
        timer = ui.after(20, load_next)
        return
      end
    end
  end
  grid = scr:add(ui.Pager{ x = 0, y = 112, w = W, h = H - 112, cols = 3, item_h = cell + 44, items = pics,
    draw_item = function(_, p, x, y, w, h)
      S.fill(x, y, w, h, ui.WHITE)
      local t = p.thumb
      local s = w - 28
      if t then S.image(t, x + (w - t:width()) // 2, y + 14 + (s - t:height()) // 2)
      else S.rrect_outline(x + 14, y + 14, s, s, 14, 2, ui.GRAY) end
      if sel[p.path] then
        S.rrect_outline(x + 6, y + 6, w - 12, w - 12, 16, 6, ui.BLACK)
        S.circle(x + w - 44, y + 44, 28, ui.WHITE)
        S.circle(x + w - 44, y + 44, 24, ui.BLACK)
        S.line(x + w - 55, y + 45, x + w - 47, y + 54, 5, ui.WHITE)
        S.line(x + w - 47, y + 54, x + w - 32, y + 35, 5, ui.WHITE)
      end
      S.text_ellipsis(x + 14, y + w - 4, p.name, ui.font(20), w - 28, ui.DARK)
      if p.thumb == nil and not timer then timer = ui.after(60, load_next) end
    end })
  function grid.on_item(_, p, index)
    if sel[p.path] then sel[p.path] = nil; nsel = nsel - 1 else sel[p.path] = true; nsel = nsel + 1 end
    local per = grid:per_page()
    local x, y, w, h = grid:cell((index - 1) % per + 1)
    grid.draw_item(grid, p, x, y, w, h)
    update_header()
  end
  function grid:on_long_press(x, y)
    local per = self:per_page()
    for n = 1, per do
      local cx, cy, cw, ch = self:cell(n)
      local p = self.items[(self.page - 1) * per + n]
      if p and x >= cx and x < cx + cw and y >= cy and y < cy + ch then ui.image_viewer{ path = p.path }; return end
    end
  end
  header.subtitle = trf("%s · tap to select", plural(#pics, "picture", "pictures"))
  header.actions[2].disabled = true
  ui.push_screen(scr)
end

-- ---------------------------------------------------------------- books

local function books_screen()
  local all = {}
  for _, b in ipairs(gx.books.list()) do if gx.gray.is_book(b.path) then all[#all + 1] = b end end
  local sel, nsel, filter, query = {}, 0, "all", nil
  local scr
  local shown = {}

  local function matches(b)
    if filter == "comics" and b.kind ~= "comic" then return false end
    if filter == "books" and b.kind == "comic" then return false end
    if query and not ((b.title or "") .. " " .. (b.author or "") .. " " .. (b.series or "")):lower():find(query, 1, true) then return false end
    return true
  end
  local refresh
  local function items()
    local t = {}
    shown = {}
    for _, b in ipairs(all) do
      if matches(b) then
        shown[#shown + 1] = b
        local sub = {}
        if b.author and b.author ~= "" then sub[#sub + 1] = b.author end
        if b.series and b.series ~= "" and b.series ~= b.title then sub[#sub + 1] = b.series end
        sub[#sub + 1] = ext(b.path):upper()
        t[#t + 1] = { title = b.title or base(b.path), sub = table.concat(sub, " · "), check = sel[b.path] == true,
          right = b.size and b.size > 0 and ui.size_text(b.size) or nil,
          fn = function()
            if sel[b.path] then sel[b.path] = nil; nsel = nsel - 1 else sel[b.path] = true; nsel = nsel + 1 end
            refresh()
          end }
      end
    end
    return t
  end
  local function convert()
    if nsel == 0 then return end
    local text = tr("Only the pictures change; text, notes and your place in the book stay.\n\nReplace: the grey version takes the book's place. Keep both: it is added next to it as “… (grey)”.")
    local cbr = 0
    for p in pairs(sel) do if ext(p) == "cbr" then cbr = cbr + 1 end end
    if cbr > 0 then text = trf("%s\n\n%s again at page 1.", text, plural(cbr, tr("CBR file becomes a CBZ file and starts"), tr("CBR files become CBZ files and start"))) end
    local function go(replace)
      opts.replace_books = replace
      save_opts()
      local t = {}
      for _, b in ipairs(all) do if sel[b.path] then t[#t + 1] = { kind = "book", path = b.path, title = b.title, replace = replace } end end
      work(t, function(r)
        show_result(r, function()
          all = {}
          for _, b in ipairs(gx.books.list()) do if gx.gray.is_book(b.path) then all[#all + 1] = b end end
          sel, nsel = {}, 0
          refresh()
        end)
      end)
    end
    ui.dialog{ title = plural(nsel, tr("book or comic"), tr("books and comics")), text = text, buttons = {
      { label = tr("Cancel") },
      { label = tr("Keep both"), on_tap = function() go(false) end },
      { label = tr("Replace"), on_tap = function() go(true) end } } }
  end
  local function more(rect)
    local function set(f) return function() filter = f; refresh(true) end end
    ui.menu{ anchor = rect, w = 560, items = {
      { label = query and (trf("Search: “%s”", query)) or tr("Search…"), sub = tr("Title, author or series"), fn = function()
          ui.ask_text{ title = tr("Search books"), text = query or "", allow_empty = true, done_label = tr("Search"),
            on_done = function(t) query = t ~= "" and t:lower() or nil; refresh(true) end }
        end },
      { label = tr("Show everything"), bold = filter == "all", fn = set("all") },
      { label = tr("Show books only"), bold = filter == "books", fn = set("books") },
      { label = tr("Show comics only"), bold = filter == "comics", fn = set("comics") },
      { label = tr("Select all shown"), sub = tr("For a whole series: search for it first"), fn = function()
          for _, b in ipairs(shown) do if not sel[b.path] then sel[b.path] = true; nsel = nsel + 1 end end
          refresh()
        end },
      { label = tr("Select none"), fn = function() sel, nsel = {}, 0; refresh() end },
    } }
  end
  refresh = function(first_page)
    scr:set_items(items())
    if first_page then scr.pager.page = 1 end
    scr.header.subtitle = nsel > 0 and (trf("%s selected", nsel)) or plural(#shown, tr("book or comic"), tr("books and comics"))
    scr.header.actions[1].disabled = nsel == 0
    scr.header.actions[1].filled = nsel > 0
    scr:redraw("text")
  end
  scr = ui.list_screen{ title = tr("Books & comics"), subtitle = " ", items = items(), item_h = 116,
    empty = #all == 0 and tr("No EPUB, CBZ or CBR files in the library yet. (PDF and MOBI books cannot be changed.)") or tr("Nothing matches."),
    actions = { { label = tr("Convert"), fn = convert, disabled = true }, { icon = "more", fn = more } } }
  scr.header.subtitle = plural(#shown, tr("book or comic"), tr("books and comics"))
  scr.header:redraw("text")
end

-- ---------------------------------------------------------------- start

local root
local refresh_root

local QUALITY = { { id = 92, label = tr("High"), sub = tr("Largest files") }, { id = 85, label = tr("Normal"), sub = tr("No visible difference on this screen") },
                  { id = 70, label = tr("Small"), sub = tr("Smallest files; fine patterns lose a little") } }

local function start_items()
  local q = tr("Normal")
  for _, o in ipairs(QUALITY) do if o.id == opts.quality then q = o.label end end
  local function flip(k) return function() opts[k] = not opts[k]; save_opts(); refresh_root() end end
  return {
    { title = tr("Pictures"), sub = tr("From Downloads, Pictures and your other folders"), icon = "image", bold = true, size = 34, fn = pictures_screen },
    { title = tr("Books & comics"), sub = tr("The pictures inside EPUB, CBZ and CBR files"), icon = "book", bold = true, size = 34, fn = books_screen },
    { title = tr("Keep the original pictures"), sub = opts.replace_pics and tr("Off: the grey picture takes the place of the original")
        or tr("On: grey copies go to Pictures/Greyscale"), check = not opts.replace_pics, fn = flip("replace_pics") },
    { title = tr("Shrink to the screen"), sub = trf("Larger than %s × %s: opens fastest, but less detail to zoom into", ui.SCREEN_W, ui.SCREEN_H),
      check = opts.fit, fn = flip("fit") },
    { title = tr("Stronger contrast"), sub = tr("The darkest grey becomes black, the lightest white"), check = opts.contrast, fn = flip("contrast") },
    { title = tr("Quality of JPEG pictures"), right = q .. "  ›", icon = "settings", fn = function()
        ui.choose{ title = tr("Quality of JPEG pictures"), options = QUALITY, selected = opts.quality,
          on_choose = function(v) opts.quality = v; save_opts(); refresh_root() end }
      end },
  }
end

refresh_root = function()
  root:set_items(start_items())
  if ui.screen_depth() == 0 then root:draw(); ui.request_refresh("text") end
end

-- "Open with" in the file manager, or another app: one file
local function offer(path)
  if not gx.fs.stat(path) then ui.toast(tr("That file is gone")); return end
  if gx.gray.is_book(path) then
    local function go(replace) work({ { kind = "book", path = path, title = base(path), replace = replace } }, show_result) end
    ui.dialog{ title = tr("Make its pictures grey?"), text = base(path) .. " (" .. ui.size_text(size_of(path)) .. ")", buttons = {
      { label = tr("Cancel") }, { label = tr("Keep both"), on_tap = function() go(false) end },
      { label = tr("Replace"), on_tap = function() go(true) end } } }
    return
  end
  local info = gx.gray.info(path)
  if info and info.gray and not opts.fit and not opts.contrast then
    ui.dialog{ title = tr("Grey already"), text = trf("%s has no colour in it. Nothing to do.", base(path)), buttons = { { label = tr("OK") } } }
    return
  end
  local function go(replace) work({ { kind = "picture", path = path, replace = replace } }, show_result) end
  ui.dialog{ title = tr("Make this picture grey?"), text = trf("%s%s · %s\n\nThe copy would go to Pictures/Greyscale.", base(path), (info and ("\n" .. info.w .. " × " .. info.h) or ""), ui.size_text(size_of(path))), buttons = {
    { label = tr("Cancel") }, { label = tr("Make a copy"), on_tap = function() go(false) end },
    { label = tr("Replace"), on_tap = function() go(true) end } } }
end

root = ui.list_screen{ title = tr("Greyscale"), subtitle = tr("This screen shows greys. Without colour, files are smaller and open faster."),
  no_push = true, item_h = 148, items = start_items() }
root.header.back = false          -- the first screen: Back in the top bar closes the app
ui.set_root(root)

local arg = gx.package.arg
if arg and arg:sub(1, 1) == "/" then ui.after(50, function() offer(arg) end) end

ui.run{}

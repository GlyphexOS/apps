--[[
Clipboard - a GlyphexOS app.

The system clipboard's history (gx.clipboard, kept in the user's home): the
newest entry is what the Paste button above the keyboard inserts. Tap an
entry to read all of it and copy it again (it becomes the newest), pin it
(pinned entries are never dropped), edit it or delete it. "New" types a text
to paste later; "Clear" forgets everything that is not pinned. The number of
entries kept is a system setting (Settings > Files & apps > Clipboard), also
reachable here.
]]

local ui = require("ui")
local S = gx.screen
local W, H = ui.W, ui.H

local root
local refresh             -- forward

local function text_of(e) return gx.clipboard.get(e.id) end

-- ---------------------------------------------------------------- one entry

local function open_entry(e)
  local text = text_of(e)
  if not text then ui.toast(tr("That entry is gone")); refresh(); return end
  local screen = ui.View{ x = 0, y = 0, w = W, h = H, bg = ui.WHITE }
  local header
  local function close() ui.pop_screen(); refresh() end
  local actions = {
    { label = tr("Copy"), fn = function()
        gx.clipboard.use(e.id)
        ui.toast(tr("Copied: paste it with the Paste button"), 2000)
        close()
      end },
    { label = e.pinned and tr("Unpin") or tr("Pin"), fn = function()
        gx.clipboard.pin(e.id, not e.pinned)
        e.pinned = not e.pinned
        header.actions[2].label = e.pinned and tr("Unpin") or tr("Pin")
        header:redraw("text")
        ui.toast(e.pinned and tr("Pinned: it stays in the history") or tr("Unpinned"), 1500)
      end },
    { label = tr("Edit"), fn = function()
        ui.edit_text{ title = tr("Edit"), text = text, done_label = tr("Copy"),
          on_done = function(t)
            if t ~= "" then gx.clipboard.set(t); ui.toast(tr("Copied"), 1500) end
            close()
          end }
      end },
    { icon = "trash", fn = function()
        ui.confirm{ title = tr("Delete this entry?"), ok = tr("Delete"), on_ok = function()
          gx.clipboard.remove(e.id); close() end }
      end },
  }
  header = screen:add(ui.Header{ title = tr("Copied text"), back = close, actions = actions })
  local Info = ui.class(ui.View)
  function Info:draw_self()
    S.fill(self.x, self.y, self.w, self.h, ui.WHITE)
    S.text_ellipsis(40, self.y + 14, trf("%s · %s characters", ui.clip_describe(e), utf8.len(text)), ui.font(24), W - 80, ui.DARK)
  end
  screen:add(Info{ x = 0, y = 112, w = W, h = 60 })
  local view = screen:add(ui.TextEdit{ x = 24, y = 180, w = W - 48, h = H - 180 - 24, text = text, multiline = true,
                                       font = ui.font(30), readonly = true, focus = false })
  view.cursor = 0
  view.first = 1
  view.on_tap = function() end
  ui.push_screen(screen)
end

-- ---------------------------------------------------------------- the list

local function settings_menu(anchor)
  local on = gx.settings.get("clipboard.history") ~= false
  local size = gx.settings.get("clipboard.history_size") or 50
  ui.menu{ title = tr("History"), anchor = anchor, items = {
    { label = on and tr("Keep a history: on") or tr("Keep a history: off"),
      sub = on and tr("Older entries stay to paste again") or tr("Only the last copy, forgotten at restart"),
      fn = function() gx.settings.set("clipboard.history", not on); refresh() end },
    { label = trf("Entries to keep: %s", size), sub = tr("Tap to change (pinned ones are kept in addition)"), fn = function()
        local opts = {}
        for _, n in ipairs({ 10, 25, 50, 100, 200 }) do opts[#opts + 1] = { id = n, label = trf("%s entries", n) } end
        ui.choose{ title = tr("Entries to keep"), options = opts, selected = size,
          on_choose = function(n) gx.settings.set("clipboard.history_size", n); refresh() end }
      end },
  } }
end

local function items()
  local list = {}
  for i, e in ipairs(gx.clipboard.history()) do
    list[#list + 1] = {
      title = e.preview ~= "" and e.preview or tr("(only spaces)"),
      sub = (i == 1 and tr("Paste inserts this · ") or "") .. ui.clip_describe(e),
      icon = e.pinned and "star" or (i == 1 and "paste" or nil),
      bold = i == 1,
      fn = function() open_entry(e) end,
      long = function(_, rect)
        ui.menu{ title = e.preview:sub(1, 40), anchor = rect, items = {
          { label = tr("Copy again"), fn = function() gx.clipboard.use(e.id); ui.toast(tr("Copied"), 1500) end },
          { label = e.pinned and tr("Unpin") or tr("Pin"), fn = function() gx.clipboard.pin(e.id, not e.pinned) end },
          { label = tr("Delete"), fn = function() gx.clipboard.remove(e.id) end },
        } }
      end,
    }
  end
  return list
end

local function build()
  root = ui.list_screen{ title = tr("Clipboard"), no_push = true, item_h = 128,
    empty = tr("Nothing copied yet.\n\nCopy text in an app (hold a text field, or select a passage in a book and tap the copy button), or copy on your computer with the KDE Connect app installed. Everything you copy appears here."),
    actions = {
      { label = tr("New"), fn = function()
          ui.edit_text{ title = tr("New clipboard text"), done_label = tr("Copy"), allow_empty = false,
            on_done = function(t) gx.clipboard.set(t); ui.toast(tr("Copied"), 1500); refresh() end }
        end },
      { label = tr("Clear"), fn = function()
          ui.confirm{ title = tr("Clear the history?"), text = tr("Pinned entries stay."), ok = tr("Clear"),
            on_ok = function() gx.clipboard.clear(true); refresh() end }
        end },
      { icon = "settings", fn = function(rect) settings_menu(rect) end },
    },
    items = items() }
  root.header.back = false        -- the first screen: Back in the top bar closes the app
  ui.set_root(root)
end

refresh = function()
  if not root or ui.screen_depth() > 0 then return end
  root:set_items(items())
  root:draw()
  ui.request_refresh("text")
end

build()
local pending
ui.run{
  -- copies from other apps or the computer while this is open (several in a row: one redraw)
  on_clipboard = function()
    if pending then return end
    pending = ui.after(400, function() pending = nil; refresh() end)
  end,
  on_resume = function() refresh() end,
}

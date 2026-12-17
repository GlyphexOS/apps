# Manga Downloads: writing a source

The app comes without sources and without repositories. Extension repositories
that you add (the addresses Mihon and its forks use) bring sites made with Madara, MangaThemesia, or anything plain enough
to guess. For the rest you can write a source in Lua.

Put a file into `~/.local/share/org.glyphex.mangadl/sources/`, for example
`mysite.lua`. It gets a table of helpers and returns the source:

```lua
local kit = ...            -- get, dom, http, json, number, date, engines
local dom = kit.dom

local src = { name = "My Site", lang = "en", url = "https://example.org" }

-- kind: "popular" or "latest"
function src:list(kind, page, cb)
  kit.get(self, self.url .. "/list?page=" .. page, function(html, err)
    if not html then cb(nil, err) return end
    local out = {}
    for _, a in ipairs(dom.all(dom.parse(html), "div.book a.title")) do
      local href = kit.http.resolve(self.url, dom.attr(a, "href"))
      out[#out + 1] = { id = href, url = href, title = dom.line(a) }
    end
    cb(out, #out > 0)      -- the second value: is there another page?
  end)
end

function src:search(text, page, cb) … end

-- fill in about, author, genres, status ("ongoing", "finished", "hiatus",
-- "cancelled"), rtl, and chapters, newest first
function src:details(manga, cb)
  …
  manga.chapters = { { id = url, url = url, name = "Chapter 1", number = 1, time = kit.date("2024-05-01") } }
  cb(manga)
end

-- the addresses of the pages, and headers to ask for them with
function src:pages(chapter, cb) cb({ "https://…/1.jpg" }, { Referer = chapter.url }) end

return src
```

If the site is made with a known system, this is enough:

```lua
return { name = "My Site", lang = "en", url = "https://example.org", engine = "madara" }   -- or "mangathemesia", "generic"
```

Errors are in the log (`/var/log/latest.log`), under `org.glyphex.mangadl`.
`dom.all(node, selector)` knows tags, `.class`, `#id`, `[attr=value]`,
descendants (`div.a img`) and lists (`h1, h2`).

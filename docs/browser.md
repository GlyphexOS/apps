# The web browser

GlyphexOS 0.5.0 introduced **Browser** (`src/browser`), an ordinary app: a
file in `/home/reader/Apps` like any other. Its web engine is the package's
own native library `lib/web.so` (sources in `src/browser/native/`,
loaded by the kernel's native library loader on `require("web")`, see
[native.md](https://github.com/GlyphexOS/GlyphexOS/blob/main/docs/sdk/native.md) and [web.md](web.md)); nothing of the
browser is in the kernel. It is made for reading on E Ink: pages are turned
like a book's, the screen is redrawn only when something changes, and the
default settings favour quiet, private, ad-free pages.

## Why not WPE WebKit (or Chromium, Firefox, NetSurf)

WPE WebKit was the first candidate. It cannot run here, and porting it would
mean writing most of a Linux userland first:

| WPE needs | GlyphexOS has |
|---|---|
| separate processes (UI, WebProcess, NetworkProcess) talking over Unix sockets, `fork`/`exec`, `mmap` | one address space, FreeRTOS tasks |
| GLib, libsoup, ICU (≈30 MB of data), HarfBuzz, FreeType, Cairo or Skia, libxml2, SQLite, GStreamer, EGL / OpenGL ES | newlib, lwIP, stb, our own TrueType and gfx code |
| JavaScriptCore (30–60 MB, a JIT or its slow interpreter) | — |

Size is not the problem (packages live on the card's large ext2 partition);
the missing operating-system layer is. Chromium and Gecko need even more.
NetSurf (small, C) was the closest fit, but it needs a curl-style fetcher
and a POSIX layer of its own and still has no usable JavaScript.

So the engine is written for this device: about 12,000 lines of C plus
mbedTLS and QuickJS, built as `lib/web.so` (≈1 MB) inside the Browser
package. Since 0.6.0 it runs JavaScript (below).

## What works

- **HTTP/1.1 and HTTPS** (TLS 1.3 and 1.2: ECDHE with X25519/P-256/P-384,
  RSA and ECDSA certificates, AES-GCM, ChaCha20-Poly1305), checked against the
  Mozilla CA list in `/etc/ssl/certs/ca-certificates.crt`. Keep-alive,
  session resumption, gzip/deflate, redirects, cookies.
- **HTML**: a tolerant HTML5-style parser (implied tags, entities, legacy
  charsets: windows-1252, ISO-8859-1/15, UTF-16; the implied `<tbody>` and
  `<tr>` of tables). `<noscript>` content is shown only with JavaScript off,
  as in other browsers (1.3: with scripts on it is dropped, so its redirects
  to "no JavaScript" versions are not followed). `<meta http-equiv=refresh>`
  redirects are followed.
- **CSS**: style sheets, `@import`, `@media` (evaluated for a ~430 px wide,
  grayscale touch screen), `@supports`, selectors with combinators,
  attributes, structural pseudo-classes, `:not/:is/:where`, specificity and
  `!important`, custom properties with `var()` (resolved together, in any
  order, any number per rule; a missing one makes the property `unset`),
  `calc/min/max/clamp`, `-webkit-line-clamp`, `text-overflow: ellipsis`,
  `transform: translate()`, colours mapped to gray, fonts mapped to Noto Sans
  / Serif / Liberation Mono. The engine's own defaults are a browser's (1.3:
  no more extra line height or cell padding).
- **Layout**: blocks with margin collapsing, floats, inline text with
  justification, lists, tables (automatic column widths, `border-spacing`,
  `cellspacing`, `border-collapse`, row heights, `valign`, cells centred by
  default), flexbox (row, column, wrap, grow/shrink with the spec's freezing
  of items at their minimum, `align-self`, stretched items), grids (with
  column spans, reduced to readable column counts on this screen), absolute
  positioning, overflow clipping, `::before/::after` as boxes of their own
  (1.4: size, spacing, borders, backgrounds, display; before only their text),
  `order` of flex and grid items. `border-radius` (per corner) and
  `box-shadow` (1.4; a shadow is drawn as a fine gray outline, what sets cards
  apart on E Ink). Whatever is inside `opacity: 0` is not drawn, unless a CSS
  animation (not run here) would fade it in. Pages made for
  phones (`<meta name=viewport content="width=device-width">`) are laid out
  exactly as their CSS says; on desktop-only pages, flex rows that cannot fit
  the screen are stacked so they stay readable. Fixed and sticky bars (cookie
  banners, app headers) are hidden by default.
- **Images**: JPEG, PNG, GIF, BMP, WebP and SVG (1.2: nanosvg, `native/svg.c`; `<img>`,
  `data:image/svg+xml` and inline `<svg>`, written back to markup with the
  names the HTML parser lowercased and `currentColor` as the element's colour),
  including `srcset`, `<picture>` and the usual lazy-loading attributes
  (`data-src`, ...). They load after the text, nearest-to-the-top first.
  CSS `background-image` and `mask-image` pictures of icon-sized boxes (up to
  96 CSS px: menu, search, share buttons) are drawn too, masks in the text
  colour; bigger backgrounds (photos behind text) are left out on purpose.
- **Forms**: text fields, passwords, search boxes, text areas, checkboxes,
  radio buttons, selects, submit buttons; GET and POST. Search fields and
  password fields submit when you press Go. Controls take percentages of
  their own block (1.1 took them of the screen, so `width:100%` ran out of
  forms), follow the page's background, border, text colour and padding, and a
  button without room for its words shows a magnifier (submit) or an arrow.
- **Searching**: DuckDuckGo's HTML pages sometimes answer with a robot check
  (`202`, "anomaly"); the same search is then loaded with a text-browser user
  agent, which gets its plain results (`St.LYNX`, per page: `web.open{user_agent}`).
  Google has answered only browsers that run its scripts since 2025: "Google
  results" use Startpage, and typed Google search addresses go there too.
- **Pages whose scripts crash here** (Next.js "Application error") are loaded
  again without scripts (`web.open{no_js}`), as the server sent them.
- **Downloads**: EPUB, KEPUB, MOBI, AZW3, FB2, PDF, CBZ, CBR, TXT and RTF
  files are saved to `Books/Downloads` and appear in the library at once.
  Other files go to `/home/reader/Downloads`. A notification says when a
  file is saved. With the **Downloads** app installed, the save dialog can
  hand the link over (resumable, in the background), links have "Download
  with Downloads", and `magnet:` links open there.
- **JavaScript** (0.6.0): QuickJS (ES2023) with a DOM over the engine's own
  document tree: elements, events (click, input, submit, load,
  DOMContentLoaded), `innerHTML`, `querySelector`, styles and geometry,
  timers, `fetch` and `XMLHttpRequest` (with cookies, HttpOnly kept from
  scripts), `WebSocket`, `localStorage`/`sessionStorage`, `crypto.subtle.digest`,
  `TextEncoder`, `URL`, `DOMParser`, `MutationObserver` (1.4: real records,
  from a log of the engine's DOM changes), custom elements (1.4: constructed,
  upgraded, connected / disconnected / attributeChanged callbacks, as in
  browsers), module scripts with import maps and `import.meta.url` (1.4),
  a 2D `<canvas>`
  (drawn in software, `toDataURL`), `new Image()`. Scripts run in the page's
  loader task with a time budget, so a busy page never blocks the reader.
  Big scripts are compiled once and kept as bytecode in the browser's cache
  (`~/.cache/org.glyphex.browser/jscache`, at most 32 MB, never in private
  browsing), as browsers keep a code cache: compiling is most of what a
  megabyte of script costs on this processor.
  Settings > JavaScript turns it off. The browser identifies itself truthfully
  (one CPU core, 0.5 GB, a touch screen, not automated) and does not spoof a
  fingerprint.

## Reading features

- **Scrolling** (1.2): the button in the bar at the bottom (or the menu, or the
  settings) switches to dragging pages up and down; the page follows the finger
  with the fast update and is drawn cleanly when it is let go.
- **Page turning**: tap the right two thirds or swipe left for the next
  page, tap the left third or swipe right for the previous one. A line of
  text is never cut in half by a page edge. Tap the status bar to jump
  through the page.
- **Reader view** (menu): only the article, in book typography (serif,
  justified, comfortable margins). The extractor scores paragraphs and their
  containers, like Firefox's Readability.
- **Light mode** (menu, or for every site in Settings): no page styles and no
  pictures. Heavy sites load much faster and fit the screen.
- **Text size**: six steps (menu > Text size).
- **Find in page**, **bookmarks**, **history** (hold the back button for this
  tab's history), **tabs** (up to 8).

## Privacy and blocking

Defaults: ad and tracker blocking on, third-party cookies blocked, Do Not
Track and Global Privacy Control sent, HTTPS tried first, the Referer header
reduced to the site's origin, fixed banners hidden.

- **Blocking**: requests to ~200 known ad, tracking and analytics hosts are
  dropped, and a style sheet hides ad slots, cookie/consent banners and
  pop-ups. Add EasyList-style rules (`||host^`, `||host/path`, `@@||host^`,
  `##selector`, `site.com##selector`) to `/etc/glyphex/adblock.txt` or
  `~/.config/org.glyphex.browser/adblock.txt`, then choose Settings > Reload
  blocking lists. Turn blocking off for one site from the page menu (stored in
  `~/.config/org.glyphex.browser/adblock-off.txt`).
- **Private browsing** (Settings): no history is written, cookies stay in
  memory and are gone when the browser closes.
- **Identify as** (Settings): phone (default, Chrome on Android: phone-sized
  layouts), computer (Chrome on Windows) or honest (GlyphexOS). With the
  Chrome identities, the browser sends the same headers in the same order as
  Chrome (`sec-ch-ua`, `Sec-Fetch-*`). Many bot filters compare these with
  the user agent. DuckDuckGo's HTML search, for example, answers this
  browser and refuses `curl`.

Search engines: DuckDuckGo (default; its JavaScript-free HTML version),
DuckDuckGo Lite, Mojeek, Startpage, Brave Search, Wikipedia, Google (basic
HTML) and Bing.

## What does not work, honestly

- **Heavy web apps** (maps, web mail, video, large single-page apps) are
  still beyond it: no WebGL, no workers, no IndexedDB, layout is not a full
  CSS engine. When a page looks script-only and shows nothing, the browser
  offers reader view or an archived copy from the Wayback Machine.
- **Browser checks** ("checking your browser"): simple JavaScript challenges
  (a computed answer, a cookie, a reload) can pass. Checks that rely on deep
  fingerprinting (Cloudflare Turnstile, some others) may still refuse it.
  Cloudflare's "Just a moment…" page (Stack Overflow, 1.4 investigation): its
  script needs `iframe.contentWindow` (a window of its own for a blank
  iframe), which the engine does not have. With the main window in its place
  (an experiment only, not shipped) the script ran its proof of work (2 s on a
  PC, so tens of seconds on the reader), posted its answer, and then failed one
  of its own checks inside 800 KB of code obfuscated anew for every visit.
  Separate windows for iframes are the next step; passing may still depend on
  the TLS fingerprint below.
- **HTML comments** are kept as nodes when scripts run (1.4): React, Vue,
  Svelte and others mark their server-rendered HTML with them, and without them
  hydration failed and the page was built again (DuckDuckGo lost its lower half).

### DDoS-Guard (e.g. Anna's Archive searches), from the 0.6.1 device logs

What happens: a search gets `403` and DDoS-Guard's JavaScript check
(`/.well-known/ddos-guard/js-challenge/`, `check.ddos-guard.net/check.js`).
On the Kobo it ran completely - fingerprint POST to `/.well-known/ddos-guard/mark/`,
the `mark/ws` WebSocket, the `id` cookies - and the server still answered `403`
and escalated to its picture CAPTCHA (`ddg-captcha-page`). So the server
judged the browser a bot from what it measured, not because a script failed.

Why it thinks so (most likely first; DDoS-Guard does not publish its rules):

1. **TLS and HTTP fingerprint**: the browser says it is Chrome, but its TLS
   handshake is mbedTLS's (no GREASE values, a different set and order of
   extensions) and it speaks only HTTP/1.1, while every real Chrome offers
   HTTP/2. A "Chrome" whose handshake does not look like Chrome is the
   classic bot signal; the same PC with curl got only the JS check.
2. **An old version**: the user agent said Chrome 131 (late 2024); 0.7.0 says 143.
3. **JavaScript fingerprint**: no WebGL, one CPU core, a 1072×1448 screen,
   a simple canvas - plausible for a cheap device, but unusual.

Making the handshake and HTTP/2 look exactly like Chrome would be a large
engine change (and an arms race). Instead, since 0.7.0, the CAPTCHA that
DDoS-Guard offers people is shown in the page itself (its checkbox lives in
an iframe this engine cannot run): the browser fetches the picture from the
site's own `/.well-known/ddos-guard/ddgc`, you type the letters, the answer
goes to `/ddgcr` exactly as the iframe would send it, and the page reloads
(js_prelude.js, "site compatibility"). Tested against a local mock of these
endpoints; not yet against the live site.
- **AVIF images** are not decoded. SVG filters, text on paths and `<use>` of
  other files are not drawn (nanosvg's limits).
- No video, audio, web fonts, rotated or scaled elements (only
  `translate` moves them), animations or `position: sticky` behaviour.
  Rounded corners and shadows are not drawn.

## Testing on the PC

The engine builds into gxsim with host sockets and the same mbedTLS, so real
sites can be loaded and screenshotted:

```bash
make sim && tools/sim/mksysroot.py build/sim/sysroot
build/sim/gxsim build/sim/sysroot build/sim/sysroot/home/reader/Apps/browser.gxa script.txt shots/
```

`GXWEB_DUMP=1` prints every display item (position, size, text) after each
layout. `GXWEB_SAVE=file.html` saves the document as received,
`GXWEB_DOM=file.html` the document as its scripts left it,
`GXWEB_BOXES=file.jsonl` every element's box, `GXWEB_WHY=name` the CSS
declarations that reach elements with that id or class (and the `var()`s
that are missing), `GXWEB_TRACE=text` the request headers of addresses
containing `text`. In gxsim, pages load synchronously (`GXWEB_JS_MS`: how
long scripts run first, 6000 ms).

### How well it shows real sites: `tools/webtest`

`tools/webtest/webtest.py` loads every site of `tools/webtest/sites.txt` in
the engine (gxsim) and in a real Chromium the size of the reader's page
(1072 device px wide at the Browser's zoom, Android Chrome's user agent), and
compares every element's box:

```bash
tools/webtest/webtest.py                         # all sites: a score per site
tools/webtest/webtest.py -v duckduckgo-search    # one site, its differences, causes first
tools/webtest/webtest.py -v --url http://127.0.0.1:8000/test.html
```

`shown` is the share of elements Chromium shows that the engine shows too,
`boxes` the share of those at about the same size and place. Screenshots of
both side by side are in `build/webtest/<site>/compare.png`. Needs `chromium`
and Node 22 or newer. Small test pages for one feature (with a viewport
`<meta>`, as real phone pages have) are the quickest way to fix a difference.

## Reading the device log

The engine logs as `web:`:

- `N certificate authorities loaded`, `HTTPS ready in N ms (clock set|NOT set)`:
  with the clock not set, certificate dates are not checked.
- One line per page: `<url>: N bytes, N elements, N style sheets, N scripts
  not run; styles N ms, layout N ms, ready after N ms`.
- `TLS <host>: ...` for every failed handshake, and `style sheet <url>: ...`
  for every sheet that did not load.

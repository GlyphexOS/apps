# Changelog

## 1.4.3 (2026-12-18)

- Translations: longer explanations rewritten by hand in Indonesian, Vietnamese, Japanese, Chinese, Korean, Greek, Thai, Arabic, Persian, Hebrew and Hindi; wrong button names corrected.

## 1.4.2 (2026-12-18)

- Translations: longer explanations rewritten by hand in Dutch, Polish, Russian, Ukrainian, Czech, Swedish and Turkish.

## 1.4.1 (2026-12-18)

- Translations: longer explanations rewritten by hand in German, French, Spanish, Italian and Portuguese.

## 1.4.0 (2026-12-18)

- **DuckDuckGo**'s home page shows everything below the search box again (the
  sections about the app, the comparison table, questions and answers).
- **GitHub** and other sites built from web components work: their parts are started
  as in other browsers, instead of staying empty or showing a black screen.
- Sites built with React, Vue and similar now take over the page they were sent instead of
  throwing it away and building it again (faster, and nothing goes missing).
- Rounded corners, round pictures and buttons, and soft shadows (drawn as a fine
  outline, so cards and search fields stand out on the gray page).
- Decorations sites put before or after text (badges, separators between links, icons,
  "required" stars) have their own size, spacing, borders and backgrounds.
- Sites that hide their page until it is ready, or that add their styles bit by bit,
  showed nothing or lost styles (only the first 44 style sheets were kept).
- Things made invisible by a site (fully transparent) are no longer drawn.
- Big pages built with React no longer stop with "stack overflow".
- Sites that load parts of themselves later (with their own styles) finish loading
  instead of showing a spinner forever.
- Items a site puts in another order than in its text (`order`) appear in that order.
- More sites that use modern script modules (import maps) run their scripts.
- Pages behind Cloudflare's "Just a moment…" check (Stack Overflow, for example) still
  cannot be opened.

## 1.3.0 (2026-12-18)

- **Scrolling** follows the finger smoothly: only the newest position is drawn, with the quick
  4-gray update, and the page is drawn cleanly when you let go. Before, every small movement
  was drawn one after another and the page kept moving for seconds after your finger.
- **DuckDuckGo** opens its full site, as in a phone's browser: search box, tabs, filters,
  results with site icons. DuckDuckGo Lite is still in the list of search engines.
- Sites built for phones look much closer to a phone's browser:
  - classes on the page's `<html>` and `<body>` were ignored, so many sites lost their layout;
  - rows of buttons and menus stay side by side and share the width as in other browsers;
  - lines are as tall as the page says (they were about a fifth taller);
  - design systems with hundreds of colour and size settings lost most of them;
  - tables: spacing, row heights and alignment as in other browsers;
  - sizes worked out with `calc()` (multiplying and dividing) came out wrong, some text
    tiny;
  - rows that should wrap to a new line (a sidebar below the text) squeezed the text
    into a sliver instead;
  - parts of a page that scroll by themselves are now part of the page: turn the page to
    read them.
- Sites built with Next.js and many others could keep the reader busy for many seconds
  after loading (a script was started again for every picture and script that loaded):
  they are ready at once now.
- Titles and snippets cut to a few lines end in "…", as the site intends.
- Menus and panels a site slides out of sight stay out of sight.
- Long search and shop addresses (over 500 characters) were cut and the site answered with an
  error.
- Big scripts are kept compiled in the browser's cache, so script-heavy sites open faster the
  next time (not in private browsing).
- Pages whose scripts build them no longer show "This page is still building itself" once
  they are built.

## 1.2.0 (2026-12-17)

- **Scrolling**: drag pages up and down instead of turning them, switched with the button in
  the bar at the bottom, from the menu or in the settings.
- SVG pictures are shown: logos, icons and buttons of today's sites, inline ones too.
- Icons the pages draw with CSS (menus, search, share) are shown; WebP pictures in `<picture>`.
- Buttons and text fields look like the page wants them (colours, borders, padding) and fit
  their space; a button with no room for its words shows a magnifier or an arrow.
- Transparent borders and hidden menu checkboxes no longer appear as gray boxes.
- DuckDuckGo: when it asks for a robot check, its plain results are loaded instead.
- Google needs its scripts for searches: "Google results" go through Startpage, and Google
  search addresses open there.
- Sites whose scripts crash here ("Application error") are shown as the server sent them.

## 1.1.1 (2026-12-17)

- Translations: missing texts added and wrong words corrected in all languages.

## 1.1.0 (2026-12-17)

- In 24 languages, right-to-left ones too (Settings > Language & time).

## 1.0.2 (2026-12-11)

- Copy a link (hold it) or the page address (menu) to the clipboard, to paste it anywhere or send it
  to your computer.

## 1.0.1 (2026-12-10)

- Picture CAPTCHAs of some sites show: long embedded pictures are no longer cut short. "Another
  picture" works when the site refuses a refresh.

## 1.0.0 (2026-12-09)

- First version: pages laid out for paper-like reading, search, bookmarks, reader view, JavaScript.

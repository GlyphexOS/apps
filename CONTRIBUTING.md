# Contributing

New apps, better apps, corrected translations and bug reports are all welcome.
You can also publish apps [in a repository of your own](docs/your-own-repository.md);
that needs nobody's approval.

## A new app

Before you write a big one, open an
[issue](https://github.com/GlyphexOS/apps/issues/new?template=new-app.yml) and say what
you plan. It saves you the work if somebody has begun the same thing or if it does not
fit the [policies](POLICIES.md).

1. Fork this repository and clone your fork next to a clone of
   [GlyphexOS](https://github.com/GlyphexOS/GlyphexOS).
2. Make a branch: `git switch -c tides`
3. Make the app: `python3 tools/new_app.py "Tide Table" --id org.example.tides --author "Your Name"`
   and follow [docs/making-an-app.md](docs/making-an-app.md).
4. Check it: `python3 tools/check_apps.py src/tides`
5. Commit, push, open a pull request. The form asks for what we need: what the app
   does, two or three screenshots from the simulator, what you tried it on, and
   whether you used AI.

## A change to an app

1. Change it in `src/<app>`.
2. Raise `version` in its `manifest.ini`: the last number for a fix, the middle one for
   something new. Readers only see higher numbers.
3. Add an entry at the top of its `CHANGELOG.md`. This is what people read in the App
   Store, so write it for them:

   ```markdown
   ## 1.2.0 (2026-01-31)

   - Tides for the whole week on one screen.
   - Stations no longer disappear when Wi-Fi drops during a search.
   ```

   Say what is different for the person using it, not which function you touched.
4. `python3 tools/check_apps.py --base origin/main`, then the pull request.

Leave `index.ini`, `apps/`, `icons/` and `changelogs/` alone. They are generated when
your change is merged.

## A translation

Translations are the `.po` files in `src/<app>/locale`. Open one, search for the wrong
text, change the line `msgstr`. Keep `%s` and `%d`. You can do it in the browser: open
the file on GitHub and press the pencil. No version or changelog entry needed.

Many were made by a machine and corrected by hand, but not by people who grew up with
the language. If you did, an hour of reading helps more than any code.

## What happens to a pull request

A script checks the basics within a minute (manifest, icon, changelog, Lua syntax,
placeholders in translations). Then a person reads the code and tries the app. Expect
questions: that is the review, not a refusal. We look at

- whether it follows the [policies](POLICIES.md),
- whether it does what it says, also without Wi-Fi and after sleep,
- whether it redraws only what changed,
- whether every text is wrapped in `tr()`.

After merging, the catalogue is built and the app appears in everybody's store,
usually the same day. You stay the author: your name is in the manifest, and we ask you
before we change anything but translations and small fixes.

## Licence

By sending a change you agree that it is published under the
[GNU GPL v3](LICENSE), like everything here, and you confirm that you may give it away.
Code from others must allow this and keep its copyright notice.

## Bugs

[Open an issue](https://github.com/GlyphexOS/apps/issues/new/choose). `/var/log/latest.log`
from the reader tells us most of what we need; look through it first, it can contain the
names of your Wi-Fi network and your books. Security problems go
[here](https://github.com/GlyphexOS/.github/blob/main/SECURITY.md), not into an issue.

# Your own app repository

The App Store can show apps from any address. A repository is a folder of plain files
on an HTTPS server, and a GitHub repository does the job. Nobody has to approve it.

## Once

1. Put your apps into one folder, one subfolder each (`tools/new_app.py --out my-apps`
   makes them):

   ```
   my-apps/
   ├── tides/        manifest.ini, main.lua, icon.png, CHANGELOG.md
   └── moon/
   ```

2. Build the catalogue with the tool from GlyphexOS:

   ```bash
   python3 GlyphexOS/tools/mkappsrepo.py --packages my-apps --out my-repo \
       --name "Tide apps" --description "The sea on your reader." \
       --maintainer "Your Name" --homepage https://github.com/you/glyphex-apps
   ```

   `my-repo` now has `index.ini`, `apps/`, `icons/` and `changelogs/`.

3. Push `my-repo` to GitHub as a public repository, for example `you/glyphex-apps`.

## People add it like this

*App Store › Sources › Add*, then type `you/glyphex-apps`. For another server they type
the address of the folder with `index.ini`, beginning with `https://`.

The store tells them that your apps are not checked by GlyphexOS and asks before the
first one is installed. Put a link and one honest sentence about each app into your README.

## A new version

Raise `version` in the app's `manifest.ini`, add an entry at the top of its
`CHANGELOG.md`, run the tool again, push. Readers see it at their next check, usually
within a few hours.

Two things that surprise people: a reader takes updates of an app only from the source
it was installed from, and it only ever goes to a higher version number. To take a bad
version back, publish the old code with a higher number.

All fields of `index.ini` are in the
[reference](https://glyphexos.github.io/docs/app-repositories/).

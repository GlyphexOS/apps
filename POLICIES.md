# Policies for apps in this repository

They apply to the apps you find in the official App Store source. What you publish in
[your own repository](docs/your-own-repository.md) is your own responsibility.

## 1. Open

- The complete source is here, under a licence that fits the GNU GPL v3. No built
  files, no code that only exists in minified or encoded form.
- An app does not load program code from the network and run it. (A browser running the
  scripts of a page the user opened is what a browser is for.)

## 2. Private

- No advertising, no tracking, no statistics sent home. Not even anonymous ones, not
  even switched off by default.
- An app talks only to the servers it needs for what the user asked for, and its
  description or first screen says which service that is.
- Passwords, tokens and keys stay in the app's own folder on the reader and go to
  nobody but the service they belong to. They are never written to the log.
- `permissions` in the manifest lists what the app really uses.

## 3. Legal

- An app contains only content its author may give away. No books, pictures, fonts or
  texts of others without a licence that allows it. The source and licence of data
  files are written down.
- Apps that can load from places of the user's choice come **without any such places
  preset** when those commonly hand out works without permission. The user adds them.
- Nothing that removes copy protection.
- If an app uses the name or the interface of a service it does not belong to, it says
  "not affiliated with", and it keeps to that service's rules for other programs.

## 4. Decent

- Nothing made to harass, deceive or hurt people. Nothing sexual that involves minors, ever.
- Adult content is switched off until the user switches it on.
- Scripture and other texts that matter to people are shown unchanged, with their
  source. They are never made up or rewritten by a machine.
- No gambling for money and no hidden costs.

## 5. Good for the reader

- Runs on a Kobo Clara HD without hurting battery life: no busy waiting, no polling
  faster than needed, background work only with a switch to turn it off.
- Writes only to its own folders and to where the user sent it. Deleting something that
  belongs to the user asks first.
- Works in every language the system has: texts in `tr()`, no assumption that text runs
  left to right.
- Has a changelog people can understand.

## AI

Using AI tools is allowed, and must be said. See [AI.md](AI.md).

## When something is wrong

Anyone can report an app in an
[issue](https://github.com/GlyphexOS/apps/issues/new/choose). We ask the author and give
two weeks to fix it. Apps that put people's data, devices or legal position at risk are
taken out at once and can come back when that is solved. Installed copies stay on the
readers: we cannot remove anything from them, and would not.

If you hold the rights to something in here that should not be here, say so in an issue
and name the file. It is removed while we look into it.

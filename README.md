# swipetype.koplugin

A KOReader plugin that adds swipe typing (gesture typing, like SwiftKey or Gboard) to KOReader's on-screen keyboard, in English and Spanish.

Status: MVP. Built against KOReader v2026.07.1 and v2026.07.2 (`frontend/ui/widget/virtualkeyboard.lua`, `frontend/device/gesturedetector.lua`).

## Install

1. Download `swipetype.koplugin.zip` from the [latest release](https://github.com/dreamtigers/swipetype.koplugin/releases/latest).
2. Unzip it into KOReader's `plugins/` folder (`.adds/koreader/plugins/` on a Kobo), so that `plugins/swipetype.koplugin/_meta.lua` exists.
3. Restart KOReader.

Swipe typing is on by default. To turn it off, untick **Settings → Device → Swipe typing → Swipe typing**.

## Use

- **Choose the language:** swipe typing uses the word list of the keyboard layout on screen. To type Spanish, tick Español in **Settings → Device → Keyboard → Keyboard layouts**, then tap the globe key until the `ñ` key appears at the end of the middle row.
- **Type a word:** slide a finger across its letters on the English or Spanish keyboard layout and lift. The best match is typed, with a space before it when needed. Up to four candidates appear in a bar above the keyboard.
- **Pick another candidate:** tap it in the bar. It replaces the typed word.
- **Delete a swiped word:** tap backspace right after swiping it.
- **Capitals:** tap shift before swiping to capitalise the word. Caps lock types it in capitals.
- **Accents:** swipe the plain letters; `esta` gives `está`, `esta` and `ésta` as candidates.
- **Save swipe paths (debugging):** **Settings → Device → Swipe typing → Save swipe paths** appends each swipe, with its candidates and match time, to `swipetype-paths.jsonl` in KOReader's data directory (`.adds/koreader/` on a Kobo). To summarise that file, run `tools/analyze_paths.py swipetype-paths.jsonl [--words words.txt]`.

While swipe typing is on:

- Taps and holds work as usual. Holding a letter still opens its popup of alternate characters.
- Alternate-character swipes on letter keys are off: a short swipe that stays on its key types that key.
- Swipes on backspace and the globe key work as usual.
- Other keyboard layouts, and the symbol and accent layers, behave as they would without the plugin.

## Develop

- Run the tests: `lua5.1 spec/swipepath_test.lua` and `lua5.1 spec/matcher_test.lua`.
- Score the matcher: `luajit spec/eval_matcher.lua [-v] [--check]`. It reports top-1 and top-4 accuracy on 19 swipes recorded on a Kobo Clara BW (`spec/fixtures/`) and on 200 synthetic swipes per language. `--check` fails below the floors set in the script. KOReader's Linux AppImage includes a `luajit`.
- Rebuild the word lists: see `dict/README.md`.
- Build the release zip: `tools/build_release.sh` writes `dist/swipetype.koplugin.zip`.

GitHub Actions runs the syntax check, the unit tests and `eval_matcher.lua --check` on every push and pull request.

## Release

1. Set `version` in `_meta.lua` to the new version, e.g. `0.2.0`, and commit.
2. Tag the commit with the same version prefixed by `v`, and push the tag to GitHub: `git tag v0.2.0 && git push github v0.2.0`.

The release workflow runs the tests, checks that the tag matches `_meta.lua`, and publishes a GitHub release with `swipetype.koplugin.zip` attached.

## How it works

**Claiming drags.** The plugin wraps `VirtualKeyboard.handleEvent`. KOReader routes each gesture to the keyboard widget, which passes it to the keys before handling it itself. The wrapper sees every gesture first, so the keys don't need patching.

- A `touch` on a letter key starts a path. Each `pan` event adds a point.
- The path is claimed once a point lands in the middle half of another letter key. A drag that only grazes a neighbour's edge stays a tap.
- A claimed path consumes its `swipe`, `multiswipe` or `pan_release`, so the keys never act on it.
- An unclaimed `swipe` or `multiswipe` types its start key. A hold drops the path and goes to KOReader.

**Matching.** A word's template is the line through the centres of its letters' keys. Repeated letters collapse into one point, and accented letters use their base letter's key when they have none of their own.

- **Pruning:** only words whose first key is within 1.3 key widths of the path's start, and whose last key is within 1.3 key widths of its end, are scored.
- **Score:** each remaining word is scored on three things, combined in `Matcher.params`:
  - the mean distance between path and template, both resampled to 32 evenly spaced points;
  - how far the path stays from each of the word's letters;
  - how rare the word is.
- **Weights:** they were tuned on synthetic swipes. Those swipes were calibrated to how closely the real Kobo swipes pass their letters.

Paths are matched by shape, not by the keys they cross, because real swipes skip letters. In the LYF-18 recordings, 6 of 19 never reached one of the word's letters.

**Word lists.** The lists come from subtitles (OpenSubtitles 2018), so they include inflected forms (`mounted`, `montaron`), contractions and frequencies, but not every rare word: `plugin` is missing, for example. Only the current layout's list is in memory: about 8.9 MB for English and 9.3 MB for Spanish. It stays loaded until KOReader exits.

**Startup pause.** The word list is loaded and indexed 1 s after the keyboard first appears, and again after each switch to a layout in another language. This runs on KOReader's only thread, so the keyboard ignores input until it finishes. Input that arrives meanwhile is handled afterwards. On a Kobo Clara BW it takes about 1.2 s: 0.4 s to load the English list and 0.8 s to index it. After that, matching a swipe takes 50–400 ms (median 160 ms).

**Candidate bar.** The bar is a toast widget, so KOReader draws it on top and never lets it block input. The keyboard wrapper handles taps on it, because the keyboard is the top widget that receives gestures. The bar copies the keyboard's tap settings, because KOReader applies the settings of the latest widget shown or closed.

**Gesture detector constraints.**

- The first pan arrives only after the finger moves `scaleByDPI(35)` px (about 65 px on a 300 dpi screen).
- Resting on the first letter for 500 ms fires KOReader's hold, which opens the alternate-character popup and drops the path.

## Licence

The plugin is licensed under the [GNU Affero General Public License v3.0](LICENSE), like KOReader. The word lists in `dict/` are licensed under CC BY-SA 4.0; see `dict/README.md`.

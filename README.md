# swipetype.koplugin

A KOReader plugin that adds swipe typing (gesture typing, like SwiftKey or Gboard) to KOReader's on-screen keyboard.

Status: spike. The plugin records swipe paths drawn across the keyboard. It doesn't match words yet.

Built against KOReader v2026.07.1 (`frontend/ui/widget/virtualkeyboard.lua`, `frontend/device/gesturedetector.lua`).

## Install

1. Copy `_meta.lua`, `main.lua` and `swipepath.lua` to `.adds/koreader/plugins/swipetype.koplugin/` on the device.
2. Restart KOReader.
3. Turn on **Settings → Device → Swipe typing: capture paths**.

## Use

- Drag across letter keys. On release, the plugin shows a toast with the keys crossed (`h-e-l-o`) and types nothing.
- Each drag that starts on a letter key is appended as one JSON line to `swipetype-paths.jsonl` in KOReader's data directory (`.adds/koreader/` on a Kobo). The same line goes to the log at info level.
- To summarise a log, run `tools/analyze_paths.py swipetype-paths.jsonl [--words words.txt]`. `words.txt` lists the swiped words in order, one per line.
- To run the tests: `lua5.1 spec/swipepath_test.lua`.

While capture is on:

- Taps and holds work as usual. Holding a letter still opens its popup of alternate characters.
- Alternate-character swipes on letter keys are off: a short swipe that stays on its key types that key.
- Swipes on backspace and the globe key work as usual.

## How drags are claimed

The plugin wraps `VirtualKeyboard.handleEvent`. KOReader routes each gesture to the keyboard widget, which passes it to the keys before handling it itself. The wrapper sees every gesture first, so the keys don't need patching.

- **Start.** A `touch` on a letter key starts a path.
- **Recording.** Each `pan` event adds a point with its position, timestamp, the key under it and input lag.
- **Claiming.** The path is claimed once a point lands in the middle half of another letter key. A drag that only grazes a neighbour's edge stays a tap.
- **End.** `swipe`, `multiswipe` or `pan_release` ends the path. A claimed path consumes these events, so the keys never act on them. An unclaimed `swipe`/`multiswipe` types the start key.
- **Hold.** If a hold arrives first, the path is dropped and KOReader handles the hold.

Gesture detector constraints that shape the data:

- The first pan arrives only after the finger moves `scaleByDPI(35)` px (about 65 px on a 300 dpi screen). The path has no points between the touch and that pan.
- If the finger stays within that distance for 500 ms, KOReader fires a hold. That opens the alternate-character popup and the path is dropped. A user who rests on the first letter triggers it.
- A lift within 900 ms of the touch is a `swipe`, or a `multiswipe` if the direction changed. A later lift is a `pan_release`.

Alternate-character swipes on letter keys are off because they and swipe typing want the same gesture. A south swipe on `e` that ends on `d` could mean either. Holds still give the same characters.

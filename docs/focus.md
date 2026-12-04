# Focus timer widget (`focus`)

A built-in widget. Add `"focus"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. Notifications need the macOS
permission for FreeDesk; without it the sound plays and the tile flashes.

## Cycle

The same cycle as the Home focus timer:

- A focus phase (25 minutes), then a break (5 minutes).
- After every 4th focus phase finished on the same day, a long break
  (15 minutes) instead of the break.
- After any break, a focus phase.
- When a phase ends, FreeDesk shows a notification, plays the macOS sound
  "Glass", and flashes the tile in the ink color (every half second, for 30
  seconds or until the panel opens). The next phase is set
  up at its full length and waits for Start.
- A button pressed after the end time of the running phase, before
  FreeDesk handled the end, is ignored: the end is reported and counted
  first, so a late Pause or Reset cannot lose a finished session.
- The count of focus phases finished today starts again at zero on each
  new local day. A focus phase counts on the day it ends.

## Configuration

`widgets.focus`, edited in Settings › Widgets › Focus timer:

```json
"focus": { "focus": 25, "short": 5, "long": 15, "longEvery": 4 }
```

- `focus`, `short`, `long`: phase lengths in minutes, 1 to 240.
- `longEvery`: a long break follows every `longEvery`-th focus phase of
  the day, 1 to 20.

A changed length applies at once to a phase that is stopped and has not
been started. A running or paused phase keeps its length; Reset applies the
new one.

## Tile

The phase name in the faint gray of every tile label and the remaining
time. The phase has no color: red means a problem in FreeDesk
(`docs/style.md`), and a focus phase or a break is not one. The time is bright while
the timer runs and faint while it is stopped (paused, or waiting for
Start). The tile width fits "LONG BREAK", so the Dock row does not move when
the phase changes. The tooltip gives the phase, its state and the count of
today.

## Panel

300 × 200 points, as in the approved mock:

- The remaining time in large type.
- Buttons: Start or Pause; Reset (the current phase back to its full
  length, stopped; disabled when the phase has not been started); Skip
  break during a break (the focus phase follows at once, stopped, and the
  skipped break is not counted).
- The phase and its state: `running until 14:25`, `paused`, or
  `waits for Start`.
- The count: `2 done today`.
- When macOS does not show FreeDesk's notifications: "Notifications are
  off" in amber and the button "Open settings", which opens FreeDesk's page
  in System Settings › Notifications. (A binary run outside `FreeDesk.app`
  shows "Notifications need FreeDesk.app".)
- The cycle: `25 / 5 / 15 min · long break after every 4th`.

## Notification permission

macOS asks once per app, at the first request. FreeDesk requests only when
the panel's Start button is clicked and macOS reports the permission as not
determined, and never after FreeDesk began to quit. When FreeDesk exits
while the macOS alert is on screen, macOS removes the alert and can record
the permission as denied; the panel then shows "Notifications are off".
macOS also hides banners while a display is mirrored or shared when System
Settings › Notifications › "when mirroring or sharing the display" is
"Notifications Off".

## State file

`~/Library/Application Support/FreeDesk/focus.json`, written by FreeDesk
after every change (temporary file, then rename):

```json
{ "format": "freedesk.focus/1", "phase": "focus",
  "endsAt": "2026-12-04T17:25:00.000Z", "left": 1500, "length": 1500,
  "done": 2, "day": "2026-12-04" }
```

- `endsAt` is the end time of the running phase and `null` while the timer
  is stopped; `left` is the remaining time in seconds while stopped;
  `length` is the full length of the current phase.
- Because the file holds the end time, a running phase continues while
  FreeDesk is not running. When FreeDesk starts after the end time, it ends
  the phase at once, shows the notification with the end time in its title
  ("Focus session finished at 14:25"), and sets up the next phase, waiting
  for Start.
- A file that cannot be read is renamed `focus.json.unreadable` and the
  timer starts from a stopped focus phase; the log names the problem. This
  includes values out of range: `length` above 240 minutes, `left` above
  `length` or below zero, and an `endsAt` more than the phase length plus
  one day after the current time.

FreeDesk makes the focus timer at start, also when no workspace shows its
tile, so a phase end is reported in every workspace. The quick action
`focus-start` (W7) uses the same timer.

## Rules and tests

`FreeDeskCore/Focus/FocusTimer.swift` (cycle, Start, Pause, Reset, Skip
break, phase end, day change, texts) and `FocusStore.swift` (`focus.json`).
Tests: `Tests/FreeDeskCoreTests/FocusTimerTests.swift`.

## Test setting

With `FREEDESK_MOCK=1`, the state is in `focus.mock.json` (the real
`focus.json` is not changed), and `FREEDESK_MOCK_FOCUS_MINUTE_SECONDS=<n>`
(1 to 60) makes each configured minute last `n` seconds. With `n = 2` the
cycle is 50 s / 10 s / 30 s; the panel shows `(test: 1 min = 2 s)`.

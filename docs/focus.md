# Focus timer widget (`focus`)

A built-in widget. Add `"focus"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. Notifications need the macOS
permission for FreeDesk; without it only the sound plays.

## Cycle

The same cycle as the Home focus timer:

- A focus phase (25 minutes), then a break (5 minutes).
- After every 4th focus phase finished on the same day, a long break
  (15 minutes) instead of the break.
- After any break, a focus phase.
- When a phase ends, FreeDesk shows a notification and plays the macOS
  sound "Glass". The next phase is set up at its full length and waits for
  Start.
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

The phase name in the phase color (red for focus, green for a break, the
colors of the Home timer) and the remaining time. The time is bright while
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
- The cycle: `25 / 5 / 15 min · long break after every 4th`.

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
  timer starts from a stopped focus phase; the log names the problem.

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

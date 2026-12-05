# Demo mode

Demo mode runs FreeDesk for a screen recording that other people may see.
Nothing from the Mac's user shows: every widget and the notch show synthetic
data, and the Dock shows only the apps of the demo configuration.

## Start and stop

```sh
tools/freedesk-demo start   # stop dev.freedesk.app, start the demo job
tools/freedesk-demo step    # next state of the next synthetic meeting
tools/freedesk-demo stop    # stop the demo, restore macOS settings, start dev.freedesk.app
tools/freedesk-demo reset   # delete the demo folder (while no demo runs)
```

`start` runs the installed FreeDesk.app (the path in the
`dev.freedesk.app` plist) as the launchd job `dev.freedesk.demo` with
`FREEDESK_DEMO=1` and `FREEDESK_MOCK_CALENDAR=steps`. launchd starts the
bundle, so macOS applies the bundle's Accessibility and Screen Recording
permissions; started from a shell, macOS would ask for the shell's app
instead. The log is `~/Library/Logs/FreeDesk/freedesk-demo.log`.

## What demo mode changes

`FREEDESK_DEMO=1` (`DemoMode`, `RunMode`):

- All data is synthetic, as with `FREEDESK_MOCK=1`: calendar and notch
  meetings, news, weather, finance, Spotify, controls (no real microphone is
  muted), system status, quick actions, focus timer, and the list widgets
  "Tasks", "Needs me" and "Agents". A list button (Done, Snooze, Clear) does
  not run a command or write an outbox: the item shows the button as running
  for a moment and then leaves the list, as if the producer had answered.
  The "When" button of "Needs me" opens its inline date editor; Save shows
  the button as running and the item stays (the synthetic producer does not
  store the dates).
- FreeDesk reads and writes only `~/Library/Application Support/FreeDesk/demo/`.
  When it has no `config.json`, FreeDesk writes `DemoMode.config`: workspaces
  Work and Personal with apps that every Mac has (Finder, TextEdit, Safari,
  Notes, Calendar, Terminal, System Settings, Music, Photos, Maps), every
  built-in widget, and no command of the user. The normal `config.json`,
  `windows.json`, notes and widget files are not read and not changed.
- The Dock shows synthetic badges in place of the macOS Dock's badges
  (`DemoMode.badges`: Notes 3, Calendar 1, TextEdit 12), so a recording
  shows badges and an app group's total.
- The Dock shows only the apps that the demo configuration names. Other
  running apps have no Dock icon, and workspaces do not record, minimize or
  restore their windows.
- Different from `FREEDESK_MOCK=1`, the Mac is changed as in normal use: the
  macOS Dock is hidden (restored when FreeDesk quits), a workspace switch
  minimizes and restores the windows of the named apps, and the screenshots
  widget makes macOS save screenshots to `demo/Screenshots/` (restored by
  `freedesk-demo stop`). The backups of these macOS settings are in the demo
  folder.

## The meeting states

With `FREEDESK_MOCK_CALENDAR=steps` the next synthetic meeting starts in 2
hours. Each `freedesk-demo step` (SIGUSR1) moves it to the next state: in 12
minutes (amber), in 3 minutes (red, the notch flashes), started, and then back
to 2 hours.

## Preparing a recording

Demo mode cannot hide what other apps show. Before recording, hide the other
apps (⌥⌘H in an app of the demo), use only windows of the demo apps with
invented content, set a plain desktop picture, and check the menu bar: its
right side shows other apps' status items, which FreeDesk cannot hide.

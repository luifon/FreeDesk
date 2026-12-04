# The Dock

FreeDesk's Dock replaces the macOS Dock. This page describes what it shows,
how it behaves, how it hides and restores the macOS Dock, and how to turn
FreeDesk off. The settings are in `config.json` (`workspaces[]` and `dock`,
see [config.md](config.md)) and in Settings → Dock.

## What the Dock shows

One row, in this order, with a separator between non-empty groups:

1. **Apps.** The current workspace's pinned apps (`workspaces[].apps`) in
   configuration order, running or not; then running apps that are not
   pinned, in start order. An app that quits leaves the Dock unless it is
   pinned. A dot below an icon means the app runs. Downloads and Trash are
   never shown.
2. **Folders and links** of the workspace (`folders`, `links`). A click opens
   the folder in Finder or the link in the default browser.
3. **Widget slots**: one tile per id in the workspace's `widgets`. The widget
   host fills them (`DockWidgetSlots` in `FreeDeskApp/Dock/`); a slot without
   a widget shows the id and "not available".

Until workspaces exist (P5), the current workspace is the first one in
`config.json`.

### Instances

An instance rule (`dock.instances`) gives some processes of an app their own
icon: a process whose bundle id matches and one of whose start arguments
contains `argumentContains`. FreeDesk reads start arguments with `sysctl`
`KERN_PROCARGS2` (no permission needed for the user's own processes). The
instance is pinned as `instance:<id>`; a click on a pinned instance that does
not run runs its `start.command` (program and arguments, started in its own
session so it does not stop with FreeDesk). Every other process of the app
belongs to the app's plain icon.

### Hide rules

`dock.hideApps` removes apps from the Dock: a `bundleId` rule matches the
exact bundle id, a `namePattern` rule matches text in the app's name (case
does not matter). A hide rule also removes a pinned entry. Example: test
browsers such as "Google Chrome for Testing" or Chromium.

### Badges

FreeDesk reads badges from the macOS Dock's accessibility tree (the `Dock`
process → `AXList` → each `AXApplicationDockItem`'s `AXStatusLabel`, matched
by `AXURL`, the bundle path). The macOS Dock keeps one item per running
process, so each instance gets its own badge; items of one path are paired
with that path's processes in start order. FreeDesk reads them every 2
seconds and when an app becomes active. Needs Accessibility.

### Clicks and the right-click menu

- Click on a running app: brings it forward. An app with one process gets
  the macOS Dock's behavior (LaunchServices reopens it, so an app without
  windows opens one). With several processes of one app, FreeDesk activates
  the entry's own process, through Accessibility (`AXFrontmost`) when macOS
  refuses the activation.
- Click on an app that does not run: starts it.
- Right-click: New Window, Show in Finder, Keep in Dock (*workspace*), Always
  hide this app, Quit. With Option held: Force Quit instead of Quit, and
  Relaunch for Finder (Finder has no Quit). New Window opens the app's own
  menu on its macOS Dock item (`AXShowMenu`) and presses "New Window"; for
  an app without that item FreeDesk brings the app forward and sends ⌘N.
  Keep in Dock and Always hide write `config.json`.
- Right-click on the Dock outside the items: Dock Settings…, Turn off
  FreeDesk….

### Wider than the display

The Dock is at most the display width minus 16 points. When the row is
wider, it scrolls sideways: a two-finger swipe in any direction or a mouse
wheel moves it. A fade on an edge shows that items are hidden past it. The
Dock posts `DockWidgetSlots.dockDidScroll` so panels can follow their tile.

### Displays, full screen, auto-hide

- `dock.displays` = `one` shows the Dock on `dock.display` (`built-in`,
  `main`, or `uuid:<display UUID>`; if that display is not connected, the
  built-in display, then the main display); `every` shows one Dock per
  display.
- The Dock window is above normal windows (status-bar level) and on every
  Space. On a display that shows a full-screen window, the Dock hides; it
  comes back when the display leaves full screen. (macOS 27.2 shows such a
  window in full-screen Spaces even without `fullScreenAuxiliary`, so
  FreeDesk checks every second and on each Space change.)
- `dock.visibility` = `auto-hide`: the Dock is hidden until the pointer
  reaches the bottom edge of the display.

### Keeping windows off the Dock

macOS has no public API that reserves screen space for a window of another
app. With `dock.keepWindowsOffDock` (and visibility `always-hidden-in-full-screen`),
FreeDesk observes every app's windows (`AXObserver`: moved, resized,
created) and moves a window that reaches into the Dock up, or makes it
shorter when it does not fit above the Dock. A window that refuses the size
is moved up as far as it fits and then left alone; FreeDesk acts at most
twice per frame the user gives a window, so there is no loop. Needs
Accessibility.

## The macOS Dock

While FreeDesk runs, the macOS Dock is hidden: FreeDesk sets
`com.apple.dock` `autohide = true` and `autohide-delay = 1000` and restarts
the Dock. Before the first change it saves the earlier values of `autohide`,
`autohide-delay` and `autohide-time-modifier` (and which were not set) to
`~/Library/Application Support/FreeDesk/macos-dock-backup.json`. The file
exists exactly while FreeDesk's values are in place.

- Every 5 seconds FreeDesk checks the values and sets them again if ⌥⌘D or
  System Settings changed them.
- On a normal quit (menu, SIGTERM from launchd or `freedesk-off`, SIGINT,
  SIGHUP) FreeDesk restores the saved values (deleting keys that were not
  set), restarts the Dock and deletes the backup.
- **After a crash**, `FreeDeskDockGuard` restores them. FreeDesk starts it
  with its own process id, in its own session so that launchd does not stop
  it with FreeDesk; it waits for FreeDesk to exit and restores the backup if
  one is left. launchd then starts FreeDesk again, which hides the macOS
  Dock again.
- If both processes were stopped (for example at logout), the next FreeDesk
  start restores the leftover backup first, then hides the Dock again.
- Only one process manages the settings: the holder of the lock
  `macos-dock.lock`.

`FreeDeskDockGuard restore` restores a leftover backup by hand;
`FreeDeskDockGuard status` says whether one exists. The guard is in
`FreeDesk.app/Contents/MacOS/`.

## Turning FreeDesk off and on

`tools/install-commands.sh` installs two commands to `~/.local/bin`:

- `freedesk-off` disables the launchd job `dev.freedesk.app` (it does not
  start at login) and stops it, stops any other FreeDesk process, makes sure
  the macOS Dock settings are restored, and runs
  `~/Library/Application Support/FreeDesk/hooks/after-off` if it exists.
- `freedesk-on` runs `hooks/before-on` if it exists, then enables and starts
  the job.

"Turn off FreeDesk…" in the notch's right-click menu, the Dock's
right-click menu and Settings → Dock runs the bundle's copy of
`freedesk-off` after a confirmation. The hooks are the operator's own files
(for example to start and stop another notch app while FreeDesk is off); they
are never in this repo. Both commands log to
`~/Library/Logs/FreeDesk/freedesk-onoff.log`.

## Environment variables

- `FREEDESK_MOCK=1`: the Dock shows, but FreeDesk changes neither the macOS
  Dock settings nor other apps' windows.
- `FREEDESK_MACOS_DOCK=keep`: do not hide the macOS Dock.
- `FREEDESK_DOCK=off`: no Dock (the notch only).

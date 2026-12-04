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
session so it does not stop with FreeDesk). An instance without a start
command is not started (opening the app normally would start the plain app);
FreeDesk says so, and also when the command fails or no matching process
appears within 20 seconds. Every other process of the app belongs to the
app's plain icon. Instance rules come before hide rules: a hide rule for the
same app does not hide an instance.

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
with that path's processes in start order. When the numbers of items and
processes of a path differ, the pairing is ambiguous: that path gets no
badge until the next read, and New Window uses ⌘N sent to the entry's own
process. FreeDesk reads them every 2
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

### Window previews

The pointer rests on a running app's item (or on an app widget tile) for
300 ms: a panel opens above it with one card per window of that app. Each
card has the window's image, its title, the display it is on (`built-in`,
or the display's product name; two displays with the same name get `left`
and `right`), and a close and a minimize button (red and yellow; they show
their symbol under the pointer). A click on a card brings that window
forward: it is restored when minimized, made the app's main window, raised,
and the app activated (through `AXFrontmost` when macOS refuses the
activation). The panel closes 250 ms after the pointer leaves both the item
and the panel, on any click in the Dock, when the Dock scrolls sideways and
when the Dock hides. After a click on an item, its preview opens again only
when the pointer leaves the item and comes back. More cards than the display
holds: the cards become smaller (down to 110 points) and the row then
scrolls sideways.

- **Which windows.** Accessibility (`kAXWindowsAttribute`) gives each app's
  standard windows and dialogs, front to back, with title and minimized
  state; minimized windows come last. Each is paired with its window-server
  window (`CGWindowListCopyWindowInfo`) by the window id from the private
  `_AXUIElementGetWindow` (declared in `app/Sources/FreeDeskPrivateApi`,
  copied from AeroSpace with its MIT notice), or by frame and title when that
  call fails. Accessibility lists only windows of the current macOS Space
  and minimized windows, so windows on other Spaces are not shown. Without
  Accessibility (or when the app does not answer within 0.3 s), the cards
  come from the window server's on-screen windows only, without close,
  minimize or window choice; a click activates the app.
- **Images.** ScreenCaptureKit (`SCScreenshotManager.captureImage` with
  `SCContentFilter(desktopIndependentWindow:)`), at the card's size times
  the display scale. FreeDesk captures only when a panel opens, only windows
  that are on screen, and only when its stored image is older than 2
  seconds; nothing captures continuously. Images not shown for 2 minutes
  are removed, at most 40 are kept. A minimized window cannot be captured:
  its card shows the last image FreeDesk captured before it was minimized
  (kept while the window exists), and its display line says `minimized`.
- **Screen Recording.** Without it FreeDesk does not call ScreenCaptureKit
  (that would make macOS ask on every hover); the cards show titles from
  Accessibility, and the panel says "Screen Recording is needed for images";
  a click on that line opens the Privacy & Security pane. macOS shows a
  periodic "continue to allow" confirmation to apps that capture the
  screen; FreeDesk cannot turn it off.
- **Workspaces.** `WindowPreviewSources.workspaces` (set by the workspaces
  part) splits an app's windows into the current workspace's, which get
  cards, and a count of the others, shown as a dimmed entry "*N* in
  *workspace*". Until it is set, every window gets a card.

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
  reaches the bottom edge of the display, and hides again when the pointer
  has been away from it for 0.6 seconds.

### Keeping windows off the Dock

macOS has no public API that reserves screen space for a window of another
app. With `dock.keepWindowsOffDock` (and visibility `always-hidden-in-full-screen`),
FreeDesk observes every app's windows (`AXObserver`: moved, resized,
created) and moves a window that reaches into the Dock up, or makes it
shorter when it does not fit above the Dock. A window that refuses the size
is moved up as far as it fits and then left alone; FreeDesk acts at most
twice per frame the user gives a window and per Dock position, so there is
no loop, and a Dock that moves or changes width is checked again. All
accessibility calls to other apps (window corrections, full-screen checks,
New Window) run on background queues, so a slow app does not delay the
Dock's clicks, menus or quit handling. Needs Accessibility.

## The macOS Dock

While FreeDesk runs, the macOS Dock is hidden: FreeDesk sets
`com.apple.dock` `autohide = true` and `autohide-delay = 1000` and restarts
the Dock. The restart is `launchctl kickstart -k gui/<uid>/com.apple.Dock.agent`
(launchd stops and starts the Dock), with a second plain `kickstart` when no
new Dock process appears within 3 seconds; `killall Dock` is used only when
launchd does not know that job. With `killall Dock` alone, after many
restarts in one night the Dock exited with status 1 and launchd did not
start it again, so the Mac had no Dock process. Before the first change it saves the earlier values of `autohide`,
`autohide-delay` and `autohide-time-modifier` (and which were not set) to
`~/Library/Application Support/FreeDesk/macos-dock-backup.json`:

```json
{ "format": 2, "savedAt": "…", "ownerPid": 123,
  "entries": [ { "key": "autohide", "present": false },
               { "key": "autohide-delay", "present": true, "type": "float", "value": 0.5 },
               { "key": "autohide-time-modifier", "present": false } ] }
```

Each key appears exactly once; `type` is `bool`, `int`, `float` or
`string`. A backup with another format, a missing, duplicate or unknown key,
or a value that does not match its type is refused and kept.

The backup file exists while the settings may be FreeDesk's. It is deleted
only after a restore was checked: every value is read back from the
preferences, and a new Dock process runs after the restart. When any step
fails, the backup stays and the error says which step failed.

Order at start, so the macOS Dock is never hidden without a way back:

1. FreeDesk's own Dock appears.
2. FreeDesk takes the lock `macos-dock.lock` (only the lock holder changes
   the settings). If another process holds it, for example a guard that
   is still restoring after a crash, FreeDesk tries again every 2 seconds.
3. A backup left by a run that ended without restoring is restored first.
4. FreeDesk starts `FreeDeskDockGuard` in its own session (so launchd does
   not stop it with FreeDesk) and waits until the guard reports that its
   exit watcher is registered. Without a ready guard (missing helper, failed
   start) the macOS Dock stays visible and FreeDesk tries again every 30
   seconds.
5. FreeDesk saves the backup, reads it back, and hides the macOS Dock.

While it runs:

- Every 5 seconds FreeDesk sets the values again if ⌥⌘D or System Settings
  changed them.
- If the guard exits, FreeDesk restores the macOS Dock at once, starts a new
  guard, and hides the Dock again when the new guard is ready.
- On a normal quit (menu, SIGTERM from launchd or `freedesk-off`, SIGINT,
  SIGHUP) FreeDesk restores the settings. If that fails, the guard sees
  FreeDesk exit and tries again.
- **After a crash** the guard restores the settings (up to three attempts).
  launchd starts FreeDesk again within about a second; it waits for the lock
  and its own guard before it hides the macOS Dock again.

`FreeDeskDockGuard restore` restores a leftover backup by hand;
`FreeDeskDockGuard status` says whether one exists and whether it is valid.
The guard is in `FreeDesk.app/Contents/MacOS/`.

## Turning FreeDesk off and on

`tools/install-commands.sh` installs two commands to `~/.local/bin`:

- `freedesk-off` disables the launchd job `dev.freedesk.app` (it does not
  start at login) and stops it, stops every FreeDesk process (also a
  stopped or hanging one: SIGCONT and SIGTERM, then SIGKILL after 10
  seconds) and checks that none is left, waits for a guard that is
  restoring, then restores the macOS Dock settings itself from the backup
  file with `defaults` and `plutil`, under the same lock (through
  `lockf`). It needs neither the FreeDesk app nor the guard, so it also works
  while a rebuild replaces the bundle. It reads every value back, restarts
  the Dock, checks that a new Dock process runs, and only then deletes the
  backup. Last it runs `hooks/after-off` if it exists. It exits 0 only when
  every step was checked; otherwise it lists the failed steps, keeps the
  backup, and exits 1.
- `freedesk-on` checks that the app exists (otherwise it changes nothing),
  runs `hooks/before-on` if it exists, enables and starts the job, and
  checks that FreeDesk still runs 3 seconds later. If it does not, it
  disables the job again and runs `hooks/after-off`, so the off state
  (with the fallback notch app) comes back, and exits 1.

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
- `FREEDESK_PREVIEW_TEST=no-screen-recording`: window previews act as if
  Screen Recording were not granted (for checking that state without
  removing the permission).

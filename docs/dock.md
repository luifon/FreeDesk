# The Dock

FreeDesk's Dock replaces the macOS Dock. This page describes what it shows,
how it behaves, how it hides and restores the macOS Dock, and how to turn
FreeDesk off. The settings are in `config.json` (`workspaces[]` and `dock`,
see [config.md](config.md)) and in Settings → Dock.

## What the Dock shows

One row without separators: the current workspace's `items` list
(`docs/config.md`) in order, apps, app groups, widget tiles, folders and
links mixed as arranged.

- **Apps** show running or not. Running apps that the workspace does not
  keep follow the last app or group of the list, in start order; an app
  that quits leaves the Dock unless the workspace keeps it. A dot below an
  icon means the app runs. Downloads and Trash are never shown. Icons have
  no name below them; while the pointer is on an icon its name shows in a
  small label above it (`DockHoverLabel`: the `dock.appLabels` entry, else
  the app's name). A window preview panel opens above that label.
- **App groups** show one tile the size of an app icon with the first four
  app icons in a 2 × 2 grid, a running dot when any app of the group runs,
  and one badge with the total of the apps' badges (numbers add up; a badge
  that is not a number shows only when no app has a number). An app in a
  group shows only in its group, also while it runs. A click on the tile
  opens the group's panel above the Dock (`DockGroupPanel`): the group's
  name, which can be edited there, and its apps, which behave as in the
  Dock (click, window picker, hover previews, right-click menu; an app with
  a widget tile shows the tile, with its click and double click). A click
  outside the panel, Escape or a workspace switch closes it. The tile's
  right-click menu opens, renames or ungroups the group.
- **Folders and links**: a click opens the folder in Finder or the link in
  the default browser.
- **Widget slots**: the widget host fills them (`DockWidgetSlots` in
  `FreeDeskApp/Dock/`); a slot without a widget shows the id and "not
  available".

Until workspaces exist (P5), the current workspace is the first one in
`config.json`.

### Instances

An instance rule (`dock.instances`) gives some processes of an app their own
icon: a process whose bundle id matches and one of whose start arguments
contains `argumentContains`. FreeDesk reads start arguments with `sysctl`
`KERN_PROCARGS2` (no permission needed for the user's own processes). The
instance is kept as `{ "instance": "<id>" }`; a click on a pinned instance that does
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

A badge has the size of the macOS Dock's badge at `tilesize` 62
(`DockBadgeMetrics`): a 23.5-point red circle with a 13-point system font,
its top at the icon tile's top edge and its right edge 1.5 points inside the
tile; longer text makes a capsule that grows to the left.

### Clicks and the right-click menu

- Click on a running app: brings it forward. An app with one process gets
  the macOS Dock's behavior (LaunchServices reopens it, so an app without
  windows opens one). With several processes of one app, FreeDesk activates
  the entry's own process, through Accessibility (`AXFrontmost`) when macOS
  refuses the activation.
- Click on an app that does not run: starts it.
- Right-click: New Window, Show in Finder, Keep in Dock (*workspace*), Always
  hide this app, Move windows to *workspace* (when the app has windows in
  the active workspace; see `docs/workspaces.md`), Quit. With Option held: Force Quit instead of Quit, and
  Relaunch for Finder (Finder has no Quit). New Window opens the app's own
  menu on its macOS Dock item (`AXShowMenu`) and presses "New Window"; for
  an app without that item FreeDesk brings the app forward and sends ⌘N.
  Keep in Dock and Always hide write `config.json`.
- Right-click on the Dock outside the items: Add widgets… (Settings ›
  Widget gallery), Dock Settings…, Turn off
  FreeDesk….
- Hover: every item and widget tile shows a border and the pointer cursor
  while the pointer is on it. AppKit sends no enter or exit event while a
  right-click menu is open, or when the row moves under a pointer that does
  not move. So FreeDesk sets the hover state from the pointer position when
  a menu closes, after the row scrolls and after the row is laid out again.

### Window previews

The pointer rests on a running app's item (or on an app widget tile) for
300 ms: a panel opens above it with one card per window of that app. Each
card has the window's image, its title, the display it is on (`built-in`,
or the display's product name; two displays with the same name get `left`
and `right`), and a close and a minimize button (red and yellow; they show
their symbol under the pointer). A click on a card brings that window
forward: it is restored when minimized, made the app's main window, raised,
and the app activated (through `AXFrontmost` when macOS refuses the
activation). A click on the item of an app with several windows opens the
panel at once, or keeps it open, instead of bringing every window forward;
for an app with one window or none, the click brings the app forward and
closes the panel. The panel closes 250 ms after the pointer leaves both the
item and the panel, on any other click in FreeDesk, when the Dock that holds
the item scrolls sideways, and when that Dock hides (full screen, auto-hide)
or its display goes away; a Dock on another display does not close it. After
a click that brought an app forward, its preview opens again only when the
pointer leaves the item and comes back. More cards than the display
holds: the cards become smaller (down to 110 points) and the row then
scrolls sideways.

- **Which windows.** Accessibility (`kAXWindowsAttribute`) gives each app's
  standard windows and dialogs, front to back, with title and minimized
  state; minimized windows come last. Each is paired with its window-server
  window (`CGWindowListCopyWindowInfo`) by the window id from the private
  `_AXUIElementGetWindow` (declared in `app/Sources/FreeDeskPrivateApi`,
  copied from AeroSpace with its MIT notice), or by frame and title when that
  call fails; ids that a window names exactly are reserved before that
  fallback, so two windows snapped to the same frame never share an image.
  Accessibility lists only windows of the current macOS Space and minimized
  windows, so windows on other Spaces are not shown. Each accessibility call
  waits at most 0.3 s and one listing at most 1 s in total; an app that
  does not answer in time (or no Accessibility permission) gives the cards
  from the window server's on-screen windows only, without close, minimize
  or window choice; a click activates the app. Card actions run on their own
  queue, so a slow listing does not delay them.
- **Images.** ScreenCaptureKit (`SCScreenshotManager.captureImage` with
  `SCContentFilter(desktopIndependentWindow:)`), at the card's size times
  the display scale. FreeDesk captures only when a panel opens (and for
  cards that scroll into view), only the cards inside the panel's visible
  width, only windows that are on screen, only when the stored image is
  older than 2 seconds, and at most 4 at a time; nothing captures
  continuously. One batch runs at a time: opening another item or closing
  the panel cancels it, and a cancelled or older batch stores nothing. Images not shown for 2 minutes
  are removed, at most 40 are kept. A minimized window cannot be captured:
  its card shows the last image FreeDesk captured before it was minimized
  (kept while the window exists), and its display line says `minimized`.
- **Screen Recording.** Read on every opening. Without it FreeDesk does not
  call ScreenCaptureKit (that would make macOS ask on every hover), shows no
  stored image and deletes the stored images; a capture that finishes after
  the permission went away is dropped. The cards show titles from
  Accessibility, and the panel says "Screen Recording is needed for images";
  a click on that line opens the Privacy & Security pane. When macOS refuses
  a capture although the permission reads as granted, images stay off for
  60 seconds and are then tried again; images return as soon as the
  permission does. macOS shows a
  periodic "continue to allow" confirmation to apps that capture the
  screen; FreeDesk cannot turn it off.
- **Workspaces.** `WindowPreviewSources.workspaces` (set by the workspaces
  part) splits an app's windows into the current workspace's, which get
  cards, and a count of the others, shown as a dimmed entry "*N* in
  *workspace*". Until it is set, every window gets a card.

### Size

The bar has the size of the macOS Dock with `tilesize` 62 (the setting
before FreeDesk), measured on macOS 27.2 on 2026-12-04: 82 points high, its
bottom edge 5 points above the display's bottom edge, corner radius 18
points. App, folder and link icons are 62 points; widget tiles are 62 points
high (`DockMetrics`).

### Wider than the display

When the row fits, the bar is exactly as wide as the row. The Dock is at
most the display width minus 16 points. When the row is wider, the bar has
that width and the row scrolls sideways: a two-finger swipe in any direction
or a mouse wheel moves it. A fade on an edge shows that items are past it.
The Dock posts `DockWidgetSlots.dockDidScroll` so panels can follow their
tile.

At rest no item is cut at an edge and no end of the bar is empty. When no
scroll event came for 0.25 seconds (never while fingers are on the
trackpad) and after every change of the row, the scroll position moves to a
rest position: the start of the row, its end, or 10 points (the padding)
before an item. After a scroll it moves on to the next rest position in the
direction of travel, never back, so each wheel step or swipe that moves the
row reaches at least the next item boundary and repeated single steps reach
the last item. After a change of the row without a scroll it goes to the
nearest rest position (`DockScroll.restingOffset`). Then the items that lie
fully inside the bar share the space left over in their gaps, so the first
one starts and the last one ends 10 points from the bar's edges, and the
items past the edges are hidden (`DockScroll.restLayout`). The next scroll
event puts every item back at its normal place.

### Drag to arrange and groups

A press on an app icon, app tile, group tile, folder, link or widget tile
that moves 4 points becomes a drag (`DockArrange`); a press without
movement stays a click, and widget tiles act on the release with the time
of the press, so the double-click rules stay the same. The item follows the
pointer along the whole row; the other items move aside to show where it
lands. Near an edge of the bar the row scrolls during the drag, and a swipe
or wheel scroll also works. On release the change is saved to `config.json`
for the current workspace through the merging save (Settings shows it at
once):

- A moved item takes its new place in `items`. A running app that the
  workspace does not keep is kept from then on, at the place where it is
  dropped. Running apps that are not kept always follow the last app or
  group, so an item dropped among them would not stay there: the Dock
  keeps those of them that the drop leaves out of that place, leftmost
  first, at the place where they are shown. An item that the Dock does not show (a hidden app, a turned-off
  widget, an instance without a rule) keeps its place after the item before
  it. A process without a bundle id does not move.
- A dragged app whose center is over the middle half of another app or of a
  group drops onto it: that item shows the accent border and the others do
  not move aside. Onto an app, a new group with both apps takes the app's
  place; onto a group, the app joins it at the end.
- In a group's panel, an app moves inside the group when released in the
  panel. Released on the Dock, it goes onto an app (a new group), onto a
  group (it joins that group) or between items (an accent line shows the
  place; it leaves the group there). Released anywhere else, it leaves the
  group and follows the group in the Dock. A group left with one app
  becomes that app.
- The right-click menu of an app in a group has "Remove from group".

### Pointer

Every app icon and widget tile shows the pointing-hand cursor on hover,
also while another app is active (FreeDesk almost never is). The window
server applies cursor changes only from the active app unless the app's
connection has the `SetsCursorInBackground` property; FreeDesk sets it at
start (`BackgroundCursor.swift`, from codenotch, MIT). The views use
tracking areas with `.activeAlways` and `.mouseMoved`, because AppKit sends
cursor-update events and applies cursor rectangles only for the active
app.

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
the Dock. Without a Dock process the Mac has no ⌘Tab, Mission Control or
Space switching, so the restart (`LaunchdDockRestarter`, the same rules in
`freedesk-off`) follows these rules:

- A running Dock is stopped only through launchd's own restart,
  `launchctl kickstart -k gui/<uid>/com.apple.Dock.agent`, and only after
  `launchctl print` lists that job. Nothing else stops the Dock.
- When launchd refuses the restart and the old Dock still runs, it is kept,
  and the restart fails with launchctl's message. (If a new Dock runs
  anyway, the restart counts.)
- A restart counts only when a new Dock process runs and still runs 2
  seconds later.
- When no Dock process runs, it is started in this order until one stays
  running: `launchctl kickstart`, `launchctl bootstrap` of
  `/System/Library/LaunchAgents/com.apple.Dock.plist`, `open -a Dock`.
- After a failed restart FreeDesk writes the saved values back without
  another restart (the running Dock still has them in memory), makes sure a
  Dock runs, logs the failure, and does not change the macOS Dock again
  until it starts again (the macOS Dock stays visible). The guard stops
  after the first failed restart. `freedesk-off` exits with status 6.

`FreeDeskDockGuard restart-dock` and `freedesk-off --restart-dock` restart
the Dock alone with these rules. `FREEDESK_TEST_DOCK_RESTART` = `refuse`,
`no-service`, `stop-and-refuse` or `no-dock` simulates launchctl failures
for checks (`DockRestart.swift` says what each does). With `killall Dock`,
on 2026-12-04 after about 65 restarts in one night, the Dock exited with
status 1 and launchd did not start it again. Before the first change it saves the earlier values of `autohide`,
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
  removing the permission). `FREEDESK_PREVIEW_TEST=toggle-file`: the same
  while the file `test-no-screen-recording` exists in the support folder (to
  check the change while FreeDesk runs).
- `FREEDESK_TEST_DOCK_RESTART`: simulated launchctl failures for the macOS
  Dock restart (see "The macOS Dock").
- `FREEDESK_SUPPORT_DIR=<absolute folder>`: FreeDesk reads and writes all its
  files (config.json, widget files, notes) in that folder in place of
  `~/Library/Application Support/FreeDesk/`. A missing `config.json` is
  created with the new-install defaults, so with `FREEDESK_MOCK=1` this
  shows a new install without touching the user's files.
- `FREEDESK_OPEN_WIDGET=<widget id>`: opens the panel of that widget's
  first Dock tile 1.5 seconds after the start, as a click does, for
  screenshots.

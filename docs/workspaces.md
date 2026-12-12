# Workspaces

A workspace is a set of windows and a Dock collection (pinned apps, folders,
links, widget tiles). The defaults are **Work** (⌘⌥1) and **Personal** (⌘⌥2).
Names and shortcuts are edited in Settings → Workspaces or in `config.json`
(`workspaces[].name`, `workspaces[].shortcut`); "Add workspace" adds more.

## Switching

A switch happens only by hand:

- the workspace's shortcut (registered with Carbon `RegisterEventHotKey`; no
  permission needed, and it works while another app holds Secure Input);
- the workspace tile in the Dock (widget id `workspace`): a click opens the
  list of workspaces, a click on a row switches;
- Settings → Workspaces → "Switch to".

A switch does this, in this order:

1. The Dock shows the target workspace's collection, and the tile its name.
2. FreeDesk reads every window once more, so the leaving workspace's record
   has each window's display, position, size and front-to-back order.
3. `windows.json` gets the switch as *pending*, and every window of the two
   workspaces gets a goal: *minimized* (leaving workspace) or *visible*
   (target workspace, except windows minimized by hand). If the file cannot
   be written, the switch does not start, no window changes, and the
   workspace panel says so.
4. Every on-screen window of the leaving workspace is minimized, on every
   display.
5. Every window of the target workspace is un-minimized (except a window that
   was minimized by hand in that workspace) and gets its recorded display,
   position and size. Windows are restored from back to front, and the window
   that was in front is raised and its app activated.
6. The pending mark is removed. A goal stays in `windows.json` until a scan
   sees the window in that state, also across a FreeDesk restart: a window
   that the switch could not reach (another Space, an app that answered
   late or does not list its windows) is minimized or restored when a later
   scan reaches it, with a growing interval between tries (2 s to 60 s). A
   window with an open *minimized* goal never joins the active workspace,
   even when it gets the focus.

Windows are never moved off-screen. A minimized window stays reachable from
its app's Window menu (and Mission Control) whatever happens to FreeDesk, so
nothing needs recovery after a crash. If FreeDesk stops during a switch, it
finishes the pending switch at its next start.

Not touched by a switch: FreeDesk's own windows, panels, sheets and dialogs
(only standard windows take part), windows of apps that a Dock hide rule
removes (test browsers), windows in full screen (they have their own Space),
and windows on another macOS Space (Accessibility lists only the windows of
the current Space; they are counted as "on another Space" in the log).

Every accessibility element gets its own messaging timeout (0.3 s when
reading, 1 s when acting). Apps are read and acted on at the same time, each
app at most 1 second per scan; an app that times out twice gets no further
calls in that switch, in any phase, and a switch stops calling apps after 8
seconds. No accessibility call runs on the main thread. FreeDesk registers
accessibility observers only in the processes that a window rule names (see
"Window rules").

A switch un-minimizes only windows that FreeDesk minimized itself. A window
that its app or the operator minimized stays minimized. An app can hide a
window by minimizing it and then ordering it out; Accessibility still lists
such a window as an ordinary minimized window, and un-minimizing it puts it
back on screen (measured on 2026-12-12). FreeDesk therefore records who
minimized each window (`minimizedByFreeDesk` in `windows.json`).

## Apps whose window list is incomplete

On macOS 27.2 some apps (seen with Chrome and Obsidian on 2026-12-04, after
interrupted window actions and restarts of the macOS Dock) answer the
accessibility window list with an empty list while their windows are on
screen. FreeDesk compares each app's answer with the window server's
on-screen windows. When windows are missing, it tries other ways to reach
them (the app's window children, its main and focused window, the element at
the center of each missing window) and checks each one by process and window
id. If windows are still missing, the app is *degraded*:

- its windows keep their workspace and are not taken as closed;
- it is not left out of the Dock;
- its preview cards come from the window server (no close or minimize);
- the workspace tile shows "SPACE · !" and the panel names the app;
- FreeDesk tries again after 2, 4, 8 … 60 seconds.

Quitting and reopening the app usually makes it list its windows again.

## Which window belongs where

- A new window belongs to the workspace that is active when it appears,
  unless a window rule names another workspace.
- "Move windows to <workspace>" in an app's right-click menu in the Dock moves
  the app's windows of the active workspace; the moved windows are minimized.
- A window of another workspace that is un-minimized by hand (from the app's
  Window menu, for example) joins the active workspace.
- A click on a running app whose windows are all in other workspaces opens a
  new window in the active workspace (macOS would otherwise restore one of
  the other workspace's windows here).
- The Dock of a workspace does not show a running app that is not pinned there
  and whose windows are all in other workspaces. The preview panel shows the
  active workspace's windows as cards and one entry "N in <workspace>" for the
  others.

### Window rules

A window rule (`windowRules` in `config.json`, Settings → Workspaces →
Window rules) names an app, optionally a text that the window title
contains, and a workspace. A window that matches a rule always belongs to
that workspace:

- when it appears, when FreeDesk matches it to the record of a window it
  replaces, and on every scan (a rule added later moves the window);
- while that workspace is not active, the window is minimized as soon as it
  appears, and every time its app un-minimizes it or brings it back on
  screen. The "left alone after 3 times in a minute" loop guard does not
  apply. The first 3 times in a minute are immediate; after that the
  immediate reaction waits 1, 2, 4 … at most 30 seconds, and the scan every
  2 seconds still minimizes the window;
- a ruled window that is un-minimized by hand does not join the active
  workspace; it is minimized again;
- a switch to the rule's workspace restores the window as any other window
  of that workspace. During a switch, neither the rule observer nor the scan
  before the switch minimizes a window of the target workspace; a switch
  that does not start (`windows.json` cannot be written) leaves the rules
  acting for the old workspace only;
- when a rule is removed or no longer matches a window (its app or title
  changed, or the title text was narrowed), the window goes back to the
  workspace it had before the rule moved it (for a window that a rule placed
  when it appeared: the workspace that was active then). If that workspace
  is active and FreeDesk minimized the window for the rule, it is restored;
  otherwise it is minimized.

The app is a bundle id (the app's processes that no instance rule claims) or
an instance rule of `dock.instances`, which names one process of an app by a
start argument. Use an instance rule when the window comes from a helper
process of the app: such a process often has the same bundle id and window
title as the app, and often runs without a Dock icon (an accessory app).
FreeDesk reads the windows of a process that a rule names whatever its
activation policy, and records only its ruled windows. The title text is
compared without case; without it every window of the app matches. An app
that `dock.hideApps` removes takes no part in workspaces, and rules do not
apply to it.

For each process that a rule names, FreeDesk registers an `AXObserver`
(window created, un-minimized, moved, title changed, focused and main window
changed, app shown and activated) from the moment macOS lists the process,
and checks the process's windows at once and again 0.15 and 0.5 seconds
after each notification. Measured on 2026-12-12: a window was minimized 0.1
seconds after the window-created notification (about 0.12 s after the window
was ordered front; the minimize animation of macOS then takes about 0.5 s),
and an un-minimized window was minimized again 3 to 20 ms after the
un-minimize notification. Each such minimize is logged with these times:

```
workspaces: window rule chat-calls: window 35098 of com.example.chat minimized 24 ms after AXWindowCreated, 322 ms after the process started (it belongs to Personal)
```

### Windows that an app recreates

When an app quits and starts again, or closes and reopens a window, macOS
gives the window a new id. FreeDesk keeps the records of closed windows for
30 days and matches a new window to one of them, in this order:

1. same app (bundle id, or instance rule) — always required;
2. same document (`AXDocument`);
3. same title, then same title without digits, punctuation and case;
4. position and size within 8 points;
5. same place in the app's window order (creation order).

When several windows share a document or title, they are paired by the
closest position and size. Step 5 is used only when the app's process has
quit (the app or the Mac restarted); a window that a running app closed is
matched by document, title or position, and only for 10 minutes. Two windows
of one app with identical titles, no document and changed positions can
swap places. A matched window keeps its workspace:
it is minimized at once when that workspace is not active. A window rule
wins over the record's workspace.

## Restarts of the macOS Dock

A restart of the macOS Dock process un-minimizes every minimized window of
every app, also a window that its app had minimized and ordered out to hide
it (measured on 2026-12-12). FreeDesk restarts the Dock when it hides it at
start and when it restores it at stop, so every FreeDesk restart restarts
the Dock twice. FreeDesk minimizes again, in every workspace:

- after a Dock restart while it runs (10 seconds): the windows that were
  minimized at the scan before the restart;
- at a start within 2 minutes of the last write of `windows.json` (a
  FreeDesk restart; 15 seconds): the windows that `windows.json` shows
  minimized and that are on screen.

A window un-minimized by hand during those seconds is minimized again too.
Windows of processes that FreeDesk does not read (apps without a Dock icon
that no window rule names) stay on screen.

## Where windows go back to

The **automatic record** is the frame each window had when its workspace was
last shown; a switch uses it.

The **saved layout** ("Save layout for <workspace>" in Settings → Layout,
stored in `layouts.json`) is used:

- after a FreeDesk restart: the active workspace's windows with a saved
  entry go to it (on the first start, without `windows.json`, nothing is
  moved);
- for a recreated window (after an app or Mac restart): it goes to its saved
  entry when there is one;
- for a new window: it goes to a saved entry of its app that no other window
  of the workspace stands on;
- in a switch, for a window whose recorded display is not connected.

Saved entries are chosen by document, then title, then the first free entry of
the app, on a connected display.

Records and saved entries keep the usable frame of their display when they
were written. When a display is connected again in another place of the
arrangement (same UUID, new position), a window's frame moves with the
display. Every frame FreeDesk sets is kept inside the display's usable area;
an app that keeps another size gets its position corrected for that size.
A window that is on no display (its app moved it off every display, usually
to hide it) is not moved to a saved entry, by a switch, back to its frame
after a switch, or back to a display that is connected again.

## Displays

Displays are told apart by their UUID (`CGDisplayCreateUUIDFromDisplayID`),
so two monitors of the same model are different displays. When a display is
removed, macOS moves its windows to the other displays; the records keep the
frame on the removed display. When the same display is connected again, the
active workspace's windows that are still where macOS put them go back to it;
the other workspaces' windows go back at their next switch. A window of the
target workspace whose display is still missing goes to its saved-layout entry
on a connected display, or stays where macOS put it.

## Files

`~/Library/Application Support/FreeDesk/windows.json` holds the active
workspace, a pending switch (if any) and one record per window: window id,
process id, app, title, document, workspace, display UUID, frame, whether it
was minimized by hand, whether FreeDesk minimized it (`minimizedByFreeDesk`;
a file from before this field gets it once when it is read, marked by
`ownershipRecorded`), the workspace it had before a window rule moved it
(`ruleOrigin`),
front-to-back order, creation order, first and last seen, and when it
closed. Only FreeDesk writes it (temporary file and rename).
A file that cannot be read is renamed to `windows.json.damaged-<time>`;
FreeDesk then starts with no records and every open window joins the active
workspace.

## Log lines

FreeDesk writes one line per switch to `~/Library/Logs/FreeDesk/freedesk.log`,
for example:

```
workspaces: Work → Personal (shortcut ⌥⌘2) in 0.61 s: 6 minimized, 3 restored, 3 frames set (record 3)
```

with additions for windows on another Space, refused minimizes, refused sizes
("position set, size left") and apps that did not answer.

## Permissions

Accessibility (reading, minimizing, moving and raising other apps' windows).
Without it a switch changes only the Dock, and the log says so.

## Mock mode

With `FREEDESK_MOCK=1` a switch changes only the Dock and the tile; other
apps' windows and `windows.json` are not touched.

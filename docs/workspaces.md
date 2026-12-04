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
3. `windows.json` gets the switch as *pending*.
4. Every on-screen window of the leaving workspace is minimized, on every
   display.
5. Every window of the target workspace is un-minimized (except a window that
   was minimized by hand in that workspace) and gets its recorded display,
   position and size. Windows are restored from back to front, and the window
   that was in front is raised and its app activated.
6. The pending mark is removed.

Windows are never moved off-screen. A minimized window stays reachable from
its app's Window menu (and Mission Control) whatever happens to FreeDesk, so
nothing needs recovery after a crash. If FreeDesk stops during a switch, it
finishes the pending switch at its next start.

Not touched by a switch: FreeDesk's own windows, panels, sheets and dialogs
(only standard windows take part), windows of apps that a Dock hide rule
removes (test browsers), windows in full screen (they have their own Space),
and windows on another macOS Space (Accessibility lists only the windows of
the current Space; they are counted as "on another Space" in the log).

An app that does not answer Accessibility gets at most one call that waits
for the 0.3-second timeout; FreeDesk then skips that app's other windows and
the switch finishes for the others. A switch stops calling apps after 8
seconds.

## Which window belongs where

- A new window belongs to the workspace that is active when it appears.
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

### Windows that an app recreates

When an app quits and starts again, or closes and reopens a window, macOS
gives the window a new id. FreeDesk keeps the records of closed windows for
30 days and matches a new window to one of them, in this order:

1. same app (bundle id, or instance rule) — always required;
2. same document (`AXDocument`);
3. same title, then same title without digits, punctuation and case;
4. position and size within 8 points;
5. same place in the app's window order (creation order).

Steps 4 and 5 are used only when the app's process has quit (the app or the
Mac restarted); a window that a running app closed is matched only by document
or title, and only for 10 minutes. Two windows of one app with identical
titles and no document can swap places. A matched window keeps its workspace:
it is minimized at once when that workspace is not active.

## Where windows go back to

The **automatic record** is the frame each window had when its workspace was
last shown; a switch uses it.

The **saved layout** ("Save layout for <workspace>" in Settings → Layout,
stored in `layouts.json`) is used:

- for a recreated window (after an app or Mac restart): it goes to its saved
  entry when there is one;
- for a new window: it goes to a saved entry of its app that no other window
  of the workspace stands on;
- in a switch, for a window whose recorded display is not connected.

Saved entries are chosen by document, then title, then the first free entry of
the app, on a connected display. Windows that were open before FreeDesk
started the first time are not moved.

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
was minimized by hand, front-to-back order, creation order, first and last
seen, and when it closed. Only FreeDesk writes it (temporary file and rename).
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

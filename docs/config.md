# FreeDesk configuration

FreeDesk keeps every setting in one file:

```
~/Library/Application Support/FreeDesk/config.json
```

The Settings window shows and edits the same values. A change in Settings is
written to the file 0.3 seconds after the last change; a change to the file
appears in an open Settings window within a second. The JSON Schema is
`docs/config.schema.json`; `docs/examples/config.example.json` is a complete
example with synthetic values.

## Opening Settings

- Open FreeDesk again while it runs (Finder, Spotlight, or
  `open ~/Development/freedesk/app/FreeDesk.app`).
- Right-click the notch bar → **Settings…** (or **Open config.json**).
- For screenshots: start the binary with `FREEDESK_OPEN_SETTINGS=1`, or with a
  tab name (`widget-gallery`, `workspaces`, `dock`, `widgets`, `quick-actions`, `dictation`,
  `layout`, `permissions`).

The right-hand pane of the window shows the file as FreeDesk read it, with
line numbers, and `layouts.json` on its second tab.

## How the file is read

- **Start.** A missing file is created with the defaults. A file of an older
  `schemaVersion` is migrated: the old text is kept as
  `config.json.v<N>.bak`, and the migrated text is written. A file from a
  newer FreeDesk is refused.
- **Edits.** FreeDesk watches the file (also when an editor saves by writing a
  temporary file and renaming it). Valid text is applied at once.
- **Problems.** Text that is not valid JSON, has a value of the wrong type,
  or a value that breaks a rule below is not applied. FreeDesk
  keeps the last valid settings, logs each problem with its line to
  `~/Library/Logs/FreeDesk/freedesk.log`, and Settings shows the problems at
  the top and marks the lines in the file pane. While the file has problems,
  Settings does not write it; **Replace the file with the settings shown here**
  overwrites it with the values in use.
- Every problem in the file is reported in one pass, not only the first.
- **Unknown keys.** Keys are case-sensitive. A key that this FreeDesk version
  does not know (a key of a newer version or of a part that this build does
  not contain, or a misspelled key) does not stop the file from being
  applied. FreeDesk does not use it, logs it, and Settings shows each such key
  with its line in an amber note at the top and marks its line amber in the
  file pane; the message names the nearest known key. Every write from
  Settings keeps these keys with their values unchanged, in their object. A
  key inside a list item stays with that item by its `id` (in `layouts.json`:
  by its `workspace`) when the list order changes, and is dropped when the
  item is removed. A misspelled key leaves the known key at its default, so
  read the note after a hand edit.

FreeDesk writes the file with two-space indentation, keys in a fixed order,
and short lists on one line. Hand-written formatting is replaced at the next
change from Settings.

## Sections

### `schemaVersion`

Required. This FreeDesk writes version 3 and reads versions 1 to 3; an older
file is migrated at start (see the end of `workspaces` and of `notch`).

### `workspaces`

A list with at least one workspace, in the order of their tiles.

| Key | Meaning |
|---|---|
| `id` | Stable id: `a-z`, `0-9`, `-`. Saved layouts and window records use it, so it does not change when the name changes. Unique. |
| `name` | Shown on the workspace tile and in Settings. Not empty; unique (case-insensitive). |
| `shortcut` | Hotkey that switches to the workspace, for example `cmd+opt+1`. |
| `items` | The workspace's Dock in order, one list of apps, instances, app groups, widget tiles, folders and links (below). |

Each entry of `items` has exactly one of these keys:

| Entry | Meaning |
|---|---|
| `{ "app": "<bundle id>" }` | An app, running or not. |
| `{ "instance": "<id>" }` | An entry of `dock.instances`. |
| `{ "group": "<id>", "name": "…", "apps": [ … ] }` | An app group: `apps` holds at least two `app` or `instance` entries. The id is unique in the workspace (`a-z`, `0-9`, `-`); the name is not empty. |
| `{ "widget": "<id>" }` | A widget tile: a built-in widget id or the id of a `widgets.custom` entry. |
| `{ "folder": "~/…", "label": "…" }` | A folder. |
| `{ "link": "https://…", "label": "…" }` | A link; the URL needs a scheme. |

Built-in widget ids: `calendar`, `system`, `ai-usage`, `clocks`, `focus`, `controls`,
`screenshots`, `quick-note`, `actions`, `workspace`, `spotify`.

Each app is in a workspace at most once (in the list or in one group), and
each widget at most once. The Dock shows the list in order without
separators. Running apps that the workspace does not keep follow the last
app or group of the list. An app in a group shows only in its group's panel,
also while it runs; the group tile shows the first four app icons, a running
dot when any of its apps runs, and one badge with the total of its apps'
badges.

Drag to arrange works across all entries. In the Dock, an app dropped onto
the middle of another app makes a new group (`group-<n>`, named
"Group <n>"); an app dropped onto a group joins it. In a group's panel, an
app dragged out of the panel leaves the group (to the place where it is
dropped in the Dock, or after the group); a group left with one app becomes
that app. Settings → Workspaces edits the same list.

Schema version 3 replaced each workspace's `apps`, `widgets`, `folders` and
`links` with `items`. A version 2 file is migrated at start: the apps come
first, then the folders, the links and the widgets, each in its old order
(the order in which version 2 showed them), and the old text is kept as
`config.json.v2.bak`.

### `windowRules`

Optional; written only when it has entries. A list of rules; a window that
matches a rule always belongs to the rule's workspace, and is minimized as
soon as it appears and every time it comes back while that workspace is not
active. What the rules do is in [workspaces.md](workspaces.md), "Window
rules".

| Key | Meaning |
|---|---|
| `id` | Stable id: `a-z`, `0-9`, `-`. Unique among the rules. |
| `app` or `instance` | Exactly one. `app`: a bundle id (the app's processes that no instance rule claims). `instance`: the id of a `dock.instances` entry (the processes it matches by start argument). |
| `titleContains` | Optional. Text that the window title contains; case does not matter. Not empty; without it every window of the app matches. |
| `workspace` | The id of an existing workspace. |

```json
"windowRules": [
  { "id": "chat-calls", "app": "com.example.chat", "titleContains": "Call", "workspace": "personal" },
  { "id": "helper-window", "instance": "helper", "workspace": "personal" }
]
```

Settings → Workspaces → Window rules adds, edits and removes rules; the app
menu lists running apps (also apps without a Dock icon), instance rules and
installed apps. A new rule, and a change to a rule, stays in its card until
**Add rule** or **Save** is pressed (FreeDesk moves windows as soon as a
rule is saved). `"app"` takes a bundle id only; `"app": "instance:<id>"` is
refused, use `"instance"`. Removing a workspace or an instance rule in Settings removes
the rules that name it. The key needs no migration: a file without it has no
rules.

### Hotkeys

Modifier names and one key joined by `+`: `cmd` (`command`), `ctrl`
(`control`), `opt` (`option`, `alt`), `shift`. Keys: letters, digits,
punctuation, `space`, `return`, `tab`, `escape`, `delete`, `f1`–`f20`, arrows
(`left`, `right`, `up`, `down`), `home`, `end`, `pageup`, `pagedown`. At least
one modifier. An empty string (`""`) means no hotkey; Settings writes it when
the field is cleared. No two settings may use the same hotkey. Settings writes the
canonical order `cmd`, `ctrl`, `opt`, `shift`.

### `dock`

| Key | Values |
|---|---|
| `displays` | `one` or `every` |
| `display` | `built-in`, `main` (the display with the menu bar), or `uuid:<display UUID>`; used when `displays` is `one`. Settings lists the connected displays. |
| `visibility` | `always-hidden-in-full-screen` or `auto-hide` |
| `keepWindowsOffDock` | `true`: other apps' windows are moved or resized to end above the Dock (needs Accessibility). |
| `hideApps` | Entries with exactly one of `bundleId` (exact) or `namePattern` (contained in the app name, case-insensitive). |
| `instances` | Separate Dock entries for processes of one app: `id`, `label`, optional `icon` (PNG or ICNS path), `bundleId`, `argumentContains` (text that one start argument contains), optional `start.command`. |
| `appWidgets` | Object: bundle id → widget id. The app's icon is replaced by the widget tile. |
| `appLabels` | Object: bundle id → the name that shows above the app's icon while the pointer is on it, for example `{ "com.google.Chrome": "Chrome" }`. Without an entry the name is the app's name. Settings suggests the name without a leading vendor word (Google, Microsoft, Apple, Adobe, Amazon, Meta, Mozilla, JetBrains) and without a trailing "Desktop", "Web" or "App" word for a new entry. Optional; written only when it has entries. |

### `widgets`

| Key | Meaning |
|---|---|
| `system.cpu` | `[amber, red]` percent, 1–100, amber lower than red. |
| `system.memory` | `macos-pressure` (the only source). |
| `system.storageFreeGB` | `[amber, red]` free GB, amber higher than red. |
| `clocks` | `{ "city", "short" (up to 4 characters), "timeZone" (IANA id) }`. |
| `calendar.colorsFile` | Optional path to a JSON object: calendar title → `#rrggbb`. |
| `calendar.calendars` | Optional object: calendar title → `{ "name", "color", "hidden" }`. `name` (up to 20 characters) replaces the title in the tile, the legend and the list; calendars with the same name share one legend entry. `color` (`#rrggbb`) wins over the colors file. `hidden` (`true` or `false`, default `false`): `true` leaves every calendar with that title out of the Dock tile, the calendar panel, the notch and the meeting urgency; Settings › Widgets › Calendar lists every calendar with a Show switch that writes and removes it (`docs/calendar.md`). An entry needs at least one of `name`, `color` or `"hidden": true`. |
| `screenshots` | `folder` (absolute or `~/…`; made when missing), `copyToClipboard`, `keep` (1–100), `changeMacOSSettings` (macOS saves screenshots to `folder` with no floating preview; see `docs/screenshots.md`). |
| `quickNote.enabled` | Show the quick-note widget; `false` removes its tile from every Dock. The queue files are in `docs/quick-note.md`. |
| `focus` | `focus`, `short`, `long` minutes (1–240), `longEvery` (1–20). |
| `spotify.showLyrics` | "Lyrics on the Dock tile" (default `false`): the Spotify tile shows the line sung now and the next line in place of the track. The Spotify panel shows lyrics whatever this says. Lyrics come from LRCLIB and are looked up only while the panel is open or this is `true`. See `docs/spotify.md`. |
| `custom` | File-fed widgets: `id` (not a built-in id), `file` (a name ending in `.widget.json`, in `~/Library/Application Support/FreeDesk/widgets/`), `surfaces` (`dock`, `notch`), `dismissUntilChanged`, `tagColors` (an object of row tag to color, for example `{ "Home": "#62dcff" }`: the color of a list item's `tag` and of the panel's filter tags; a tag without a color is gray; set in Settings › Widgets under the widget), `source` (`file`, the default: a producer writes the file; `local-list`: FreeDesk keeps the list itself, `docs/needs-me.md`), `dateGroups` (the date groups of a task list: `ranges`, `hidden`, `collapsed`; absent: the default groups; set in Settings › Widgets › Date groups; `docs/needs-me.md`). The file format is in `docs/widgets.md`. |

### `actions`

An object: action id → `{ "command": ["program", "arg", …] }`. A widget item's
button names an action id; a widget file can never supply a command. `{itemId}`
and `{itemVersion}` in an argument are replaced by the item's values, and
`{field:<key>}` by the value of that field of the button's inline editor (an
empty string for an empty field; see "Inline editors" in `docs/widgets.md`).
Any other `{…}` is an error. The ids `outbox` and `dismiss` are reserved (see
`docs/widgets.md`, "Buttons and actions").

### `quickActions`

Buttons of the quick-actions widget, in order: `label`, `icon` (SF Symbols
name), and exactly one of:

- `builtIn`: `dictate-pt`, `dictate-en`, `focus-start`, `mic-mute`,
  `switch-workspace`, `save-layout`, `dock-settings`
- `command`: program and arguments
- `shell`: one command line, run with `/bin/sh -c`
- `shortcut`: the name of a shortcut in the Shortcuts app

Optional fields:

- `workspace`: only with `"builtIn": "switch-workspace"`; the id of the
  workspace to switch to. Without it, the button switches to the next
  workspace in the order of `workspaces`.
- `timeout`: only with `command`, `shell` or `shortcut`; the time limit in
  seconds (1–600, default 30).

What each action does is in `docs/quick-actions.md`.

### `dictation`

`pt` and `en` hotkeys, and `command`: the program (and arguments) that records
and transcribes. FreeDesk runs `<command> start`, then `<command> stop <lang>`.
An empty list turns dictation off. Details (keys, paste, Secure Input) are in
`docs/controls.md`.

### `notch`

`enabled` (default `true`): `false` turns the notch off. FreeDesk then
draws no bar in the menu bar and no notch panel, and the notch does not read
the calendar. `pages` stays in the file, so `true` brings the bar back with
the same pages, at once. Settings › Widgets › Notch has the same switch. With
the notch off, Settings opens from the Dock's right-click menu or by opening
FreeDesk again.

`pages`: the expanded notch pages in order: `meetings`, or the id of a
`widgets.custom` entry whose `surfaces` include `notch` (news, weather and
finance are such widgets; see `docs/widgets.md`). A widget page is shown once
its file exists. FreeDesk applies a change at once.

Schema version 2 made news, weather and finance file-fed widgets. A version 1
file is migrated at start: each of those pages in `notch.pages` gets a
`widgets.custom` entry `{ "id": "<page>", "file": "<page>.widget.json",
"surfaces": ["notch"] }`, and the old text is kept as `config.json.v1.bak`.

## Commands in the file

Commands are lists (program, then arguments), never one string, except a quick
action marked `shell`. Settings edits a command as one line with shell-style
quoting (`'two words'`, `"x \"y\""`, `a\ b`) and stores the list; FreeDesk
never passes that line to a shell.

## `layouts.json`

Saved window layouts per workspace, in the same folder. FreeDesk writes it when
a layout is saved; Settings → Layout shows each workspace's saved layout and
can delete it.

```json
{
  "schemaVersion": 1,
  "workspaces": [
    {
      "workspace": "work",
      "savedAt": "2026-12-04T09:00:00Z",
      "windows": [
        { "app": "com.apple.mail", "title": "Inbox", "display": "<display UUID>", "frame": [0, 25, 800, 600] }
      ]
    }
  ]
}
```

`frame` is `[x, y, width, height]` in points, in global coordinates with the
origin at the top left of the main display.

Each window may also have `document`, the file URL of its document when the
app gives one; it is compared first when FreeDesk chooses a saved entry for a
window. FreeDesk writes the file when "Save layout for <workspace>" is pressed
in Settings → Layout; how the saved layout is used is described in
[workspaces.md](workspaces.md). The window records of workspaces are in a
separate file, `windows.json`, that only FreeDesk writes.

## Schema changes

A change to the format raises `FreeDeskConfig.currentSchemaVersion` and adds a
`ConfigMigration` step (from the old version to the new one) to
`ConfigMigrator.standard`, with a unit test. Steps work on the JSON document
before it is read, so they can rename, move or drop keys.

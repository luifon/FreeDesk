# FreeDesk widget format (`freedesk.widget/1`)

Any local program (a "producer") can feed a FreeDesk widget by writing one
JSON file. FreeDesk shows the file's tile in the Dock and its panel above the
tile or as a page of the notch. FreeDesk never runs code from a widget file:
a button in a file can only name an action that `config.json` defines.

Synthetic examples of every kind are in `docs/examples/*.widget.example.json`.

## Where the files are

| File | Written by | Read by |
|---|---|---|
| `~/Library/Application Support/FreeDesk/widgets/<id>.widget.json` | the producer | FreeDesk |
| `~/Library/Application Support/FreeDesk/widgets/<id>.actions.jsonl` (outbox) | FreeDesk | the producer |
| `~/Library/Application Support/FreeDesk/widget-dismissals.json` | FreeDesk | FreeDesk |

A widget exists only when `config.json` lists it in `widgets.custom`:

```json
{ "id": "tasks", "file": "tasks.widget.json", "surfaces": ["dock"], "dismissUntilChanged": true,
  "tagColors": { "Home": "#62dcff", "Errands": "#73e9ac" } }
```

`tagColors` gives the color of each row tag of a list (see `tag` below).
The colors belong to the person, not to the producer: they are set in
Settings › Widgets, under the widget, where the tags of the current file
that have no color yet are offered. A tag without a color is drawn gray.

`surfaces`: `dock` (a tile in the Dock row, with a panel above it) and
`notch` (a notch page; list its id in `notch.pages` to show it). A workspace
shows a Dock tile when its `widgets` list names the id.

Write the file to a temporary file in the same folder and rename it over the
widget file. FreeDesk watches the file and shows each new version at once.
When the file is removed, the notch page disappears and the tile says "no
data".

## The document

```json
{
  "format": "freedesk.widget/1",
  "id": "tasks",
  "title": "Tasks",
  "asOf": "2026-12-03T21:00:00-03:00",
  "staleAfter": 300,
  "tile": { "kind": "text", "label": "Tasks", "value": "3 open · 1 urgent", "level": "warn" },
  "panel": { "kind": "list", "groups": [] }
}
```

| Key | Required | Meaning |
|---|---|---|
| `format` | yes | `freedesk.widget/<major>` or `freedesk.widget/<major>.<minor>`. FreeDesk reads every minor version of major 1; a new minor version only adds optional keys. Another major version is rejected with an error on the tile. The current version is `freedesk.widget/1.6`. |
| `id` | yes | Must be the `id` of the `widgets.custom` entry. |
| `title` | yes | The panel header (in capitals) and the tile label when the tile has none. |
| `asOf` | no | ISO 8601 time of the data. |
| `staleAfter` | no | Seconds. When `asOf` is older than this, the tile shows the age in amber and the panel header says "data … old". |
| `tile` | no | What the Dock tile shows. |
| `panel` | no | What the panel shows. |

Levels (`level`): `ok` (blue), `warn` (amber), `bad` (red). No level: the
normal text color.

### Tiles

| `kind` | Keys |
|---|---|
| `text` | `label` (small, in capitals), `value` (one line), `level` |
| `metrics` | `cells`: 1 to 3 of `{ "label", "value", "level" }`; the value is shown in a small square, the labels in the tool tip |
| `icon` | `glyph` (an SF Symbols name, or up to 4 characters), `label`, `level` |
| `item` | `title` (required), `label`, `detail`, `level`. The most pressing item of a list: the label line (for example "Chores · 3") above "title · detail" (for example "Pay the bill · overdue 1 d"). The tile grows up to 240 points to show the whole line. When the line is still too long, the detail is left out; when the title alone is too long, it wraps onto two lines. No text is cut with "…"; only a title that needs more than two lines at 240 points ends after the second line (at a word). The tool tip has the full line (`TileTextFit`; the calendar and Spotify tiles follow the same rule). A level tints the whole tile and colors the line: `warn` amber, `bad` red. |

### Panels

**`list`**: `header` (text at the right of the panel header), `empty` (text
when nothing is listed), `note` (text below the list), `tagFilter`, `tags`, `style`,
`bodyEmpty`, `actions`, and `groups`: each `{ "title", "items": [...] }`.

`actions` (version 1.4): up to 3 buttons above the list that belong to no
item, for example `{ "id": "freedesk.list.add", "label": "+ Add" }`. They
are drawn in amber before the filter badges and run like an item's button,
with an empty `{itemId}` and `{itemVersion}`. FreeDesk shows the groups and
items in the file's order, so the producer decides the grouping and the
order, unless the file has `groupBy`.

`groupBy: "schedule"` (version 1.5): FreeDesk groups and orders the items by
their `schedule`, with the date groups that the person chose in Settings ›
Widgets › Date groups (`docs/needs-me.md`). The file still needs `groups`: an
older FreeDesk shows them, and an item without a `schedule` stays in its
group, after the date groups.

`tagFilter: true` shows filter badges above the list: first `All`, then one
badge per tag in the tag's color, with its number of listed items, for
example `Garden (3)`. The numbers do not depend on the selection. The badges
continue on the next rows; no text is cut. When all rows would leave less
than 200 points for the list (or less than a shorter list needs), the badges
scroll on their own.

`tags` (version 1.6): every tag the producer has, for example
`["Errands", "Garden", "Home"]`. Each one has a badge in this order, also
with no item (`Garden (0)`). The tags of items that are not in `tags` follow
in the order of their first item. A file without `tags` has badges only for
the tags of its items. An older FreeDesk ignores the key.

`All` is selected at first and shows every item. Several tags can be
selected at once; the list then shows the items of all of them (groups
without one are left out). A click on a tag while `All` is selected selects
only that tag; a click on a selected tag removes it, and without a selected
tag `All` is selected again. A selected tag without an item stays selected
and the list says "Nothing in Garden" (or `empty`, when the file has no item
at all); when the tag leaves the file, its badge
stays until it is no longer selected. A selected badge is filled with its
color. FreeDesk keeps the selection per widget while it runs (the Dock panel
and the notch page share it) and forgets it when it quits. The panel above
the Dock keeps its height while a selection leaves out items, so the badges
stay under the pointer.

`style` (version 1.2) selects how the items are drawn:

- `rows` (the default): compact rows. The tag chips form a column at the
  start of the row, the title has at most two lines, and the badge and the
  buttons are at the right. A click on a row does what its `open` says.
- `cards`: one full-width card per item, with a dashed line after each
  group title. The card shows the whole title, wrapped over as many lines as
  it needs. The line below it has the tag chip, the `meta` text, the badge,
  and the buttons at the right; when the tag, the meta text and the badge do
  not fit beside the buttons, they continue on the next line. The card has a
  colored left edge in the tag's color, and its border has the badge's level
  color (`warn` amber, `bad` red). A click on a card (not on a button)
  expands it: the item's `body` is shown below that line, every line
  wrapped and the line breaks kept, or `bodyEmpty` (default "No
  description") when the item has no body. A second click collapses it. An
  expanded card stays expanded while the panel is open, also when the
  producer writes the file again; the Dock panel forgets it when it closes,
  the notch page when the notch collapses. An expanded card whose item has
  an `open` target shows an "Open" button at its bottom right; the click on
  the card itself only expands it. The Dock panel is 520 points wide (460
  for `rows`), grows with expanded cards up to the top of the screen, and
  scrolls when the cards need more height.

An item:

| Key | Meaning |
|---|---|
| `id` | Required; unique in the file. |
| `title` | Required. |
| `meta` | A second, smaller line. |
| `tag` | A short category name (version 1.1), drawn as a chip in the color `tagColors` gives it. In `rows`, the chips of all rows have the width of the widest one, so the titles start at the same position; in `cards`, the chip starts the line below the title and the card's left edge has the tag's color. |
| `body` | A longer text (version 1.2), for example a description; up to 4,000 characters. Shown only by an expanded card (`cards` style). |
| `version` | Passed to actions as `{itemVersion}` (for example the version an edit must match). |
| `changedAt` | ISO 8601; used by "dismiss until changed". |
| `badge` | `{ "text", "level" }` |
| `open` | What a click on the row does. `{ "url" }`: FreeDesk opens the URL; `file:`, `javascript:` and `data:` URLs are not opened. `{ "action" }`: FreeDesk runs that action id from the `actions` section of `config.json`, the same way as a button (see "Buttons and actions"), with the label "Open"; an id that `config.json` does not define makes the row not clickable. With both keys, the URL is used. |
| `actions` | Up to 4 buttons: `{ "id", "label", "dismiss", "edit" }`. `edit` (version 1.3) gives the button an inline editor; see "Inline editors". |
| `schedule` | The task's dates and state (version 1.5), for a panel with `groupBy: "schedule"`; see "Schedule". |

### Schedule

`{ "day": "2026-12-26", "due": "2026-12-27", "urgent": true }`. Every key is
optional; `{}` is a task without a date.

| Key | Meaning |
|---|---|
| `day` | The task's day in local time, `YYYY-MM-DD`: the earlier of the day to do it and the deadline. Default: `due`. |
| `at` | ISO 8601: the time on that day, for the order. Without it the task counts from the start of the day. |
| `due` | The day of the deadline. The task is overdue from the next day. |
| `overdue` | `true`: overdue, whatever `due` is. |
| `urgent` | `true`: first in its group. |
| `state` | `open` (the default), `waiting` or `done`. |
| `deferredUntil` | A day (deferred until it starts) or an ISO 8601 time. |

Inside a group: overdue tasks first, then urgent tasks, then the earliest time, then the file's
order; in Deferred the earliest end of the deferral comes first. Done tasks
keep the file's order. A value that cannot be read is ignored with a warning,
and the item stays in the list.

**`ranked-list`**: items in the producer's order, with up and down votes.
`header` (default: the item count and the time of `asOf`), `brief` (a text
above the list), `caption` (a small title above the list), `reasons` (the
chips offered after a down vote: `{ "key", "label", "freeText" }`; a reason
with `freeText` asks for a note), and `items`: `id`, `title`, `source`,
`open: { "url" }`, `publishedAt`, `why` (why the item ranked here), `vote`
(1, -1, 0), `voteReason`, `voteNote`, `opened`.

**`summary`**: `value` (required), `number` (`{ "currency": "EUR",
"locale": "de-DE", "fractionDigits": 0 }`), `delta` (`{ "abs", "pct" }`),
`lines` (`[{ "label", "value" }]`, shown as "label · value"), `series`
(numbers for the line chart, oldest first), `movers` (`[{ "name",
"deltaAbs", "deltaPct" }]`, the first three are shown), `header`.

**`forecast`**: `current` (required: `temperature`, `condition`, optional
`feelsLike`, `label`), `high`, `low`, `unit` (`C` or `F`), `hourly`
(`[{ "label", "temperature", "condition" }]`, the first five are shown),
`header` (usually the place). Conditions: `clear`, `mostly-clear`,
`partly-cloudy`, `cloudy`, `fog`, `drizzle`, `rain`, `showers`, `snow`,
`thunderstorm`.

## Errors, warnings and limits

FreeDesk does not show a file with an error: a syntax error, a missing or
unknown major `format`, a missing `id` or `title`, an `id` that is not the
configured id, or a `tile`/`panel` without its required values. The tile
then says "file error" (the tool tip and the panel show the message and the
line), and FreeDesk's log has the same text.

Everything else is a warning and the rest of the file is shown: unknown keys
and kinds (from a newer minor version), an item without `id` or `title` (left
out), a wrong type in an optional key (ignored).

Limits: a file over 1 MiB is not read. Reading also stops, with the error
"the file is too large to read", at more than 200 keys in one object, more
than 16 levels of nesting, or more than 100,000 values in the file; these
limits apply before any item or text limit, so an unexpected structure costs
bounded work. FreeDesk reads and checks widget files off its main thread.
Temperatures outside -150 to 150 are refused (the current temperature) or
ignored with a warning (feels-like, high, low, an hour). Over the other
limits FreeDesk keeps
the first values and logs a warning: 500 items, 50 groups, 100 `tags`, 1,000 characters
per text (4,000 for `brief` and `note`), 1,000 `series` values (the latest are
kept), 20 movers, 48 hours, 12 reasons, 4 actions per item.

## Buttons and actions

A button's `id` is one of:

- an id from the `actions` section of `config.json`. FreeDesk runs that
  command (a program and its arguments, never a shell) with `{itemId}`,
  `{itemVersion}` and, for a button with an inline editor, `{field:<key>}`
  replaced. The values are put in one pass, so a value that contains a
  placeholder text is not replaced again. Each placeholder stays inside its
  argument, so an item id cannot add arguments. The program is looked up in `PATH`,
  `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`. The command has
  30 seconds: then it gets SIGTERM, and SIGKILL one second later. FreeDesk
  reads its output and error output at the same time (at most 64 KiB of each
  is kept), and a child process that keeps a pipe open does not delay the
  result. A failure (exit status not 0) shows the first line of its error
  output on the item for 8 seconds. An id that `config.json` does not define
  shows a disabled button.
- `outbox`: FreeDesk appends an `action` record to the outbox.
- `dismiss`: FreeDesk hides the item until it changes.

With `"dismiss": true` on any button, FreeDesk also hides the item when the
button is clicked; if the outbox record cannot be written or the command
fails, the item shows again with the failure. Dismissing works only for widgets with `dismissUntilChanged` in
`config.json`.

### Inline editors

A button with `edit` (version 1.3) opens an editor inside the item's card
(below the line with the buttons), or below the row in the `rows` style,
instead of running its action at once. One editor is open per list.

```json
{ "id": "chores.when", "label": "When", "edit": { "fields": [
  { "key": "planned", "label": "Do on", "kind": "date", "value": "2026-12-05" },
  { "key": "due", "label": "Deadline", "kind": "date", "value": null }
] } }
```

| Key | Meaning |
|---|---|
| `fields` | 1 to 4 fields, one line each, in this order. |
| `key` | Required. The name in the `{field:<key>}` placeholder: 1 to 32 of `A-Z a-z 0-9 _ -`, unique in the editor. |
| `label` | Required. The text before the input. |
| `kind` | `date` (the default and the only kind): a day. |
| `value` | The value when the editor opens: a day `YYYY-MM-DD`, or `null` (or no key) for an empty field. |

A `date` field shows a date input; a click on it opens a calendar, and the
day, month and year can be typed or changed with the arrows. "Clear" empties
the field and shows "none"; "Set" fills an empty field again with the value
the editor opened with, or today. Save runs the button's action with
`{field:<key>}` replaced by each field's day, or by an empty string for an
empty field. Cancel and Esc close the editor and change nothing. Typing in
the date input needs keyboard focus, which the Dock panel takes when it
opens; a notch page does not take keyboard focus.

Save passes the `version` the item had when the editor opened. While the
action runs, the editor is disabled. It closes when the action succeeds. When
the action fails, the failure shows on the item and the editor stays open
with the values, so they can be changed and saved again; but when the
producer wrote the item with another `version` meanwhile (for example after
it refused an edit because the item changed elsewhere), the editor closes and
the card shows the item as the file has it. Before Save, the editor also
closes when the item leaves the list or gets another `version`.

The command in `config.json` names the fields it needs; a command that names
a field the button's editor does not have does not run, and the item shows
the error (an empty value would clear that field):

```json
"chores.when": { "command": ["chores", "when", "{itemId}", "{itemVersion}", "{field:planned}", "{field:due}"] }
```

A field with a problem (no key or label, an invalid or repeated key, an
unknown kind) is left out with a warning; a `value` that is not a day opens
the field empty. An editor without a usable field is left out with a
warning, and the button runs its action at once.

### Dismiss until changed

FreeDesk records `{ item id: time of the dismissal }` per widget. The item
stays hidden while its `changedAt` is not later than the dismissal; when the
producer writes a later `changedAt`, the item shows again. An item without
`changedAt` stays hidden while it is listed. A dismissal is forgotten when
its item changed, or 30 days after the item left the file.

## The outbox

`<id>.actions.jsonl` has one JSON object per line. FreeDesk is its only
writer. Records:

```json
{"at":"2026-12-04T09:12:03.120-03:00","itemId":"42","itemVersion":"7","actionId":"outbox","label":"Snooze","recordId":"…","type":"action","widget":"tasks"}
{"at":"2026-12-04T09:13:44.001-03:00","itemId":"n3","recordId":"…","type":"vote","vote":-1,"reason":"other","note":"…","widget":"news"}
{"at":"2026-12-04T09:14:10.530-03:00","itemId":"n3","recordId":"…","type":"open","url":"https://example.com/3","widget":"news"}
```

`vote` is 1, -1, or 0 (the vote was cleared); a reason is recorded as a new
record for the same item. A vote that cannot be written is not shown as
cast; the panel header says "vote not saved" for 8 seconds. Each record is
one complete line; when an earlier failed write left a partial last line,
the next record starts on a new line and readers skip the partial one. A ranked list shows a recorded vote until the
producer writes a document with a later `asOf`.

FreeDesk removes records older than 14 days by rewriting the file. A
producer must therefore remember the `recordId`s (or the last `at`) it has
handled, not a byte position.

## Widget gallery

Settings › Widget gallery (`WidgetCatalog`, `GalleryTab`) has one card per
built-in widget, Needs me and Agents: a sample of the tile with invented
values, what the widget does, what it needs, and one button per workspace.
A click adds the widget to the end of that workspace's `items`, or removes
it. Adding a file-fed widget also adds its `widgets.custom` entry and the
`actions` its buttons name, only when they are missing; an entry that
exists is never changed. Removing a widget keeps those entries.

"Add widgets…" in the Dock's right-click menu opens the gallery.

### Notch pages in the gallery

Below the widgets, the gallery has a "Notch pages" section
(`WidgetCatalog.notchPages`): Weather, with a sample, what it shows, and
the setup steps (write `weather-config.json` with the place, run
`producers/weather/install.sh`) until its data file exists. "+ Show in the
notch" adds `weather` to `notch.pages` and its `widgets.custom` entry when
missing (an existing entry only gets the `notch` surface); a second click
removes the page and keeps the entry. `FREEDESK_GALLERY_FIRST=notch` shows
the section first, for screenshots.

### The "+ widget" tile

Each Dock ends with a "+ widget" tile (a dashed border; amber on hover),
outside the arranged row: it is not in `config.json`, cannot be dragged,
and stays at the right end while the row scrolls. A click opens the widget
picker above the Dock: the same catalog as the gallery, with **Add** or
**Remove** for the active workspace, and a button that opens the gallery in
Settings. `dock.addWidgetTile: false` (Settings › Dock › Add widgets)
removes the tile. When Accessibility or Screen Recording is not granted
(macOS has no prompt for them), the picker says which, what does not work
without it, and has a button to Settings › Permissions.
`FREEDESK_TEST_MISSING_PERMISSIONS=1` shows that line for screenshots.

### A new install

The first start of a new install (no `config.json`) opens the picker above
the Dock once, with a welcome line (the gallery in Settings when there is
no Dock). A new install's Dock (`FreeDeskConfig.defaults`): Work has
calendar, screenshots, quick note, quick actions, Agents, clocks (London,
New York) and workspaces; Personal has calendar, screenshots, quick note and
workspaces. Needs me is one click away in the picker. The notch shows the
meetings page only. FreeDesk then fits the defaults to the Mac: the
screenshots widget uses the folder where macOS saves screenshots now, and
does not change the macOS setting until it is turned on in Settings ›
Widgets › Screenshots; on a Mac without a notched display the notch bar is
off.

While the file of a gallery widget does not exist (Agents before its
producer is installed), the tile says "set up" and the panel says what to
install, in place of "no data".

## Lists that FreeDesk keeps itself

A `widgets.custom` entry with `"source": "local-list"` has no producer:
FreeDesk keeps the list in `<id>.list.json`, writes the widget file and
answers the buttons `freedesk.list.*` itself. See `docs/needs-me.md`.

## Example producer

`producers/weather/` is a complete producer: it reads Open-Meteo and writes
the `forecast` widget every 20 minutes through a launchd job. Its location is
in `~/Library/Application Support/FreeDesk/weather-config.json`; run
`producers/weather/install.sh` to build and start it.

## Checking tiles without the Dock

`FREEDESK_WIDGET_STRIP=1` shows every `dock` widget as a row of tiles at the
bottom of the main display, with their panels.
`FREEDESK_WIDGET_STRIP_APPS=com.spotify.client=music` adds an app tile (one
click opens the panel, a double click brings the app forward).

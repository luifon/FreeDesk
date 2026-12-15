# Needs me (`needs-me`): a list of things to do

A list widget of tasks with a "Do on" day, a deadline, a tag, a description,
and the states open, waiting, deferred (until a day) and done. The panel
uses the `cards` style of `docs/widgets.md`: one card per task, grouped by
when it is due, with filter tags; a click on a card shows its description.

Click a category heading to hide or show its tasks. The arrow shows whether
the group is open, and the count includes the tasks matching the current
filter. FreeDesk remembers closed categories by name on this Mac across
panel openings and app restarts. Closing a category leaves the tasks and
the Dock count unchanged.

## Two sources

The widget is a `widgets.custom` entry. Its `source` says who keeps the list
and writes `widgets/needs-me.widget.json`:

| `source` | Who keeps the list | Who writes the widget file | Who answers the buttons |
|---|---|---|---|
| `"local-list"` | FreeDesk, in `needs-me.list.json` in the support folder | FreeDesk | FreeDesk (`freedesk.list.*` buttons) |
| `"file"` or no `source` | a program outside FreeDesk (a producer), for example a task system | the producer | the commands in `config.json` `actions` |

A new install uses `"local-list"`: the list needs no other program. A setup
whose tasks are kept in another system keeps its producer: its entry has no
`source` (or `"file"`), FreeDesk only reads the file the producer writes,
and FreeDesk never creates `needs-me.list.json` for it. Nothing changes for
such a setup when FreeDesk is updated.

```json
{ "id": "needs-me", "file": "needs-me.widget.json", "surfaces": ["dock"], "source": "local-list",
  "tagColors": { "Home": "#62dcff", "Errands": "#73e9ac" } }
```

Changing `source` from `"local-list"` to `"file"` leaves `needs-me.list.json`
in place; changing it back shows that list again.

## The local list

### Panel

- **+ Add** above the list opens the item window.
- The groups, in this order: Overdue (the deadline was before today),
  Today (the task's day is today or has passed), Tomorrow, This week (the 7
  days after tomorrow), Later, No date, Waiting, Deferred (until a later
  day), Done. The task's day is the earlier of "Do on" and the deadline. An
  overdue task stays in Overdue also when it waits or is deferred; a
  deferred task whose day came is in its date group again.
- Inside a group: the earliest day first, then the oldest task. Deferred:
  the earliest end of the deferral first. Done: the latest first.
- The line below the title: `do 5 Dec · due 9 Dec`, then `overdue N d`,
  `waiting`, `deferred until <day>` or `done <day>`. An overdue card has the
  red "overdue" badge.
- Buttons of an open task: **✓ Done**, **When** (the inline date editor with
  "Do on" and "Deadline"), **Edit** (the item window). A done task:
  **Reopen**, **Edit**.
- Done tasks stay in the Done group, so a task marked done by mistake can
  be found and reopened. The item window's **Delete…** asks again and then
  removes the task from the file.
- Header: `<open> open · <overdue> overdue`, then the waiting, deferred and
  done counts when there are any.

### Tile

The `item` tile: `Needs me · <open>` and the most pressing task with its
time (`today`, `tomorrow`, `due 7 Dec`, `do 7 Dec`, `overdue 3 d`): the most
days overdue first, then the earliest day; tasks without a day last. Red
when that task is overdue, amber when it is for today. "Nothing needs you"
when no task is open.

### Item window

Title (required, up to 1,000 characters), Description (up to 4,000), Tag
(up to 40; the tags in use are offered as chips), Do on and Deadline (each
can be none), and State: open, waiting, or deferred until a day. **Save**
writes the list; a problem (an empty title, an item that changed or was
deleted meanwhile) is shown in red and the window stays open. **Cancel**
closes it. Esc and Return work as Cancel and Save.

### `needs-me.list.json`

FreeDesk writes a temporary file and renames it over the list. Every change
(a button, Save or Delete in the item window) holds an exclusive lock on
`needs-me.list.json.lock`, reads the file again, applies the change to what
the file has now, checks the item's version against the file, and writes;
so an edit by hand made after FreeDesk last read the file is kept. FreeDesk
also reads the file again when it changes, so a hand edit shows at once.

Only a missing file is an empty list. A file that exists and cannot be read
(permissions, an I/O error) or parsed is never written: the tile and the
panel show the problem, and every button and Save says so, until the file
is corrected or moved away.

The widget file FreeDesk writes must stay under its 1 MiB read limit. An
add or edit whose widget would be larger is not saved, with a message in the
item window or on the card. A list that is already larger (after a hand
edit) is shown without its descriptions, and then also without its done
items, with a note that says so; "+ Add" and each item's buttons stay.

```json
{
  "format": "freedesk.list/1",
  "items": [
    { "id": "4f1c…", "title": "Renew the passport", "body": "Photos first.", "tag": "Home",
      "plannedOn": "2026-12-14", "due": "2026-12-20", "status": "open",
      "createdAt": "2026-12-03T10:00:00.000Z", "updatedAt": "2026-12-03T10:00:00.000Z" },
    { "id": "8a2d…", "title": "Plan the garden", "status": "deferred", "deferredUntil": "2027-02-01",
      "createdAt": "2026-12-05T10:00:00.000Z", "updatedAt": "2026-12-05T10:00:00.000Z" },
    { "id": "c93e…", "title": "Return the books", "status": "done",
      "createdAt": "2026-12-05T10:00:00.000Z", "updatedAt": "2026-12-09T10:00:00.000Z",
      "doneAt": "2026-12-09T10:00:00.000Z" }
  ]
}
```

| Key | Meaning |
|---|---|
| `id` | Unique; FreeDesk uses a lowercase UUID. |
| `title` | Required. |
| `body` | The description. |
| `tag` | The category; its color is in the entry's `tagColors`. |
| `plannedOn`, `due` | Days, `YYYY-MM-DD`. |
| `status` | `open`, `waiting`, `deferred` or `done`. |
| `deferredUntil` | For `deferred`: the first day the task is open again. |
| `createdAt`, `updatedAt`, `doneAt` | ISO 8601 times. `updatedAt` is the task's version: a button or the item window names the version it was made on, and FreeDesk refuses the change when the task changed since. |

At most 500 tasks (open and done together); "+ Add" then asks to delete
done tasks first.

### How FreeDesk writes the widget file

FreeDesk writes `widgets/needs-me.widget.json` (format 1.4) at start, after
every change, and every 5 minutes, so the date groups follow the clock; it
writes only when the content changed. The buttons name the ids
`freedesk.list.add`, `.edit`, `.done`, `.reopen` and `.when`. FreeDesk
answers these ids only for an entry whose `source` is `"local-list"`; in any
other widget file they are not defined, like any id that `config.json` does
not define.

## A producer as the source

A producer writes the same kind of file with its own button ids, defined in
`config.json` `actions` (`docs/widgets.md`, "Buttons and actions"). For
example a producer that reads tasks from another system can offer "✓ Done"
and "When" with an inline editor whose Save runs its own command:

```json
"actions": {
  "needs-me.done": { "command": ["my-tasks", "done", "{itemId}", "{itemVersion}"] },
  "needs-me.when": { "command": ["my-tasks", "when", "{itemId}", "{itemVersion}", "{field:planned}", "{field:due}"] }
}
```

## Code

- `FreeDeskCore/LocalList/LocalList.swift`: the list, its edits and the file
  (unit tests in `LocalListTests.swift`).
- `FreeDeskCore/LocalList/LocalListWidget.swift`: the widget document.
- `FreeDeskApp/Widgets/LocalList/`: the owner of the local lists and the
  item window.

`FREEDESK_OPEN_LIST_ITEM=<widget id>:<item id>` (or `:new`) opens the item
window 1.5 seconds after the start, for screenshots.

# Needs me (`needs-me`): a list of things to do

A list widget of tasks with a "Do on" day, a deadline, a tag, a description,
and the states open, waiting, deferred (until a day) and done. The panel
uses the `cards` style of `docs/widgets.md`: one card per task, grouped by
when it is due, with filter badges (several can be selected); a click on a card shows its description.

## Date groups

FreeDesk groups the tasks itself, the same way for both sources below, by
the settings in Settings › Widgets › Date groups. By default:

| Group | Id | Holds |
|---|---|---|
| Overdue | `overdue` | the deadline was before today, or the producer says so |
| Today | `today` | today, and a "Do on" day that has passed |
| Tomorrow | `tomorrow` | tomorrow |
| Next 7 days | `range-1` | day 2 to day 7 from today |
| Next 14 days | `range-2` | day 8 to day 14 |
| Next 30 days | `range-3` | day 15 to day 30 |
| Next 3 months | `range-4` | day 31 to the same day of the month 3 months from today |
| Beyond 3 months | `beyond` | every later day |
| No date | `no-date` | no "Do on" day and no deadline |
| Waiting | `waiting` | waiting or blocked |
| Deferred | `deferred` | until the deferral ends |

The task's day is the earlier of "Do on" and the deadline. An overdue or
urgent task stays in its date group while it waits or is deferred. Done
tasks of the built-in list, then items without a `schedule`, follow after
these groups. A group without a task is not shown. The heading shows the
count and, for a range, its dates ("NEXT 14 DAYS · 6  1–7 Jan"). The groups
follow the clock: a task changes group at local midnight, and within a minute
after its deferral ends. The badge, the line below the title and the counts
of a producer's file change when the producer writes the file again.

**Ranges.** Settings edits only the end of each range, in days or calendar
months. A range starts on the day after the group before it, so no day is in
two groups or in none. The ends must rise on every day of the year (a month
has 28 to 31 days, so "1 month" cannot follow "30 days"); an end that does
not is shown in red and not saved.

**Turning a group off** never hides a task:

- a group with days gives them to the next group that is on; when no later
  group is on, the last one takes them and its title ends in "and later";
- Overdue: its tasks go to the first group with days ("with overdue"); No
  date: to the last one ("with no date");
- Waiting, Deferred: their tasks go to their date group (a deferred task that
  also waits goes to Waiting while that is on); the card still says "waiting"
  or "deferred until".

One group with days always stays on. The header counts and the tile do not
depend on these settings.

**Folded groups.** A click on a heading folds or opens the group; the count
stays. "Start folded" in Settings sets the state a group has before a click.
FreeDesk remembers the clicks on this Mac (in its preferences) across panel
openings and restarts, until "Start folded" of that group changes to the same
state. Only a list in the `cards` style can be folded. While a group is folded, a line above the list says how many tasks are
folded, and "Show all" opens them.

A change applies at once, also to an open panel. **Reset to the default
groups** restores the table above. `config.json` holds the settings in the
widget's `widgets.custom` entry, only when they are not the defaults:

```json
"dateGroups": {
  "ranges": [{ "days": 7 }, { "days": 14 }, { "days": 30 }, { "months": 3 }],
  "hidden": ["tomorrow"],
  "collapsed": ["beyond", "deferred"]
}
```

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
- The date groups above, then Done. A deferred task whose day came is in its
  date group again.
- Inside a group: the earliest day first, then the oldest task. Deferred:
  the earliest end of the deferral first. Done: the latest first. When a
  group is turned off, its tasks come after the tasks of the same day that
  were in the other group already, or before them when their group is the
  earlier one in the table.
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

FreeDesk writes `widgets/needs-me.widget.json` (format 1.5) at start, after
every change, and every 5 minutes, so the tile and the overdue texts follow
the clock; it writes only when the content changed. The buttons name the ids
`freedesk.list.add`, `.edit`, `.done`, `.reopen` and `.when`. FreeDesk
answers these ids only for an entry whose `source` is `"local-list"`; in any
other widget file they are not defined, like any id that `config.json` does
not define.

## A producer as the source

For the date groups, a producer sets `"groupBy": "schedule"` on the panel and
gives each task a `schedule` (`docs/widgets.md`, "Schedule"). Without
`groupBy`, FreeDesk shows the groups of the file and the date group settings
have no effect.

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
- `FreeDeskCore/DateGroups/`: the settings, the groups of a day
  (`DateGroupPlan`, the only grouping for both sources) and the folded groups
  (unit tests in `DateGroupTests.swift`).
- `FreeDeskApp/Settings/DateGroupsSection.swift`: the section in Settings.
- `FreeDeskApp/Widgets/LocalList/`: the owner of the local lists and the
  item window.

`FREEDESK_OPEN_LIST_ITEM=<widget id>:<item id>` (or `:new`) opens the item
window 1.5 seconds after the start, for screenshots.

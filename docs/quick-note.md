# Quick note widget (`quick-note`) and the quick-note queue

A built-in widget. Add `"quick-note"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. `widgets.quickNote.enabled: false`
(Settings › Widgets › Quick note) removes the tile from every Dock.

The widget writes notes to a queue file. Another program on the same Mac
(a "consumer") can read the queue, do something with each note (for
example sort it into a notes folder), and mark the note as done. FreeDesk
has no consumer of its own; without one, every note stays queued and
visible in the panel.

## Tile

A note icon and the number of queued notes (`3 queued`; `note` when the
queue is empty). The icon is amber while one of the two files has a problem
that the panel describes; it is white otherwise.

## Panel

400 × 330 points, as in the approved mock:

- A three-line text field. It has keyboard focus when the panel opens.
  Return adds a line break; ⌘↩ (or the button "Add to queue (⌘↩)") adds the
  note. White space at both ends is removed; an empty note is not added; a
  note has at most 4,000 characters.
- Text that was typed and not added stays in the field while FreeDesk runs,
  also when the panel closes.
- The queued notes, newest first: the text and the time it was added. A
  note longer than 4 lines shows 4 lines ending with `…`; a click on the row
  shows the whole text, a second click folds it. Only such rows react to the
  pointer (hover background, pointer cursor).
  Times: `14:05` today, `Tue 14:05` in the last 6 days, `28 Nov 14:05`
  earlier this year, `28 Nov 2025` before.
- Each row has a × button at the right (red border and pointer on hover).
  A click asks "Remove this note from the queue?" below the note, with
  **Remove** and **Keep**. Remove deletes the note from
  `quick-notes.jsonl` (see "Removing a note"), so no consumer gets it; Keep
  or a second click on × closes the question. A failed removal shows in red.
- A red line when an add failed (for example a full disk). The text stays
  in the field. When the note's line reached the file but could not be
  flushed to disk, the line says so; ⌘↩ again with the same text uses the
  same note id, finds the line and syncs it again, so the note is never
  added twice.
- An amber line when the queue file has lines FreeDesk cannot read or the
  done file cannot be used.

## Files

Both files are in `~/Library/Application Support/FreeDesk/`. Each file has
exactly one writer.

| File | Written by | Read by |
|---|---|---|
| `quick-notes.jsonl` | FreeDesk only | FreeDesk, the consumer |
| `quick-notes-done.json` | the consumer only | FreeDesk |

A consumer never edits `quick-notes.jsonl`, and FreeDesk never edits
`quick-notes-done.json`. A note leaves the queue only through the done file.

### `quick-notes.jsonl` (the queue)

One JSON object per line (JSON Lines, UTF-8). Every line ends with a
newline. FreeDesk writes the keys in this order:

```json
{"id":"0f8e9a52-3c1d-4b7e-9a10-5d2c7e4b1a90","text":"Call the dentist on Monday","createdAt":"2026-12-04T13:05:00.250Z"}
```

- `id`: a lowercase UUID, unique in the file.
- `text`: the note. Line breaks in the note are written as `\n` inside the
  string, so a note always takes one line of the file.
- `createdAt`: when the note was added, ISO 8601 in UTC with milliseconds.

How FreeDesk writes it:

- A new note is appended with one `write` call to the end of the file
  (`O_APPEND`), then `fsync`. The file is created with mode 0600; when the
  append creates the file, the folder is flushed to disk too. FreeDesk shows a note
  as added only after these syncs.
- FreeDesk rewrites the whole file only to prune done notes and to remove
  a note the user removed in the panel (see below). It
  writes the new content to a new temporary file in the same folder, syncs
  it, renames it over `quick-notes.jsonl`, and syncs the folder.
- If the file does not end with a newline, FreeDesk completes the last line
  with a newline when it starts and after each change of the file, and
  starts its next note with a newline. FreeDesk is the only writer and
  writes each note in one call, so such a line is the rest of a write that
  stopped (a crash, a full disk). A complete note in it is then read like
  any other; a broken line is kept and listed in amber.

Guarantees:

- Concurrent readers: a reader sees the whole file before or after a
  change. During an append it can see the start of the new line without
  its newline (see the reading rules).
- Power loss: a note that FreeDesk showed as added is in the file after a
  restart. A prune leaves the old file or the new file, never a file
  without a note that the prune keeps.

How to read it (FreeDesk follows the same rules):

- Ignore a last line without a newline: it can be a write in progress.
- Skip empty lines.
- Skip a line that is not a JSON object with a non-empty string `id`, a
  string `text` and an ISO 8601 string `createdAt`. FreeDesk keeps such
  lines in the file and shows their count in the panel.
- When two lines have the same `id`, the first one counts; the later one is
  skipped and kept in the file.
- Ignore other keys; a later version of this format can add keys.

### `quick-notes-done.json` (written by the consumer)

```json
{
  "done": {
    "0f8e9a52-3c1d-4b7e-9a10-5d2c7e4b1a90": {
      "at": "2026-12-05T09:12:00Z",
      "result": "Added to the calendar"
    }
  }
}
```

- `done`: an object keyed by note id.
- `at`: when the consumer finished the note, ISO 8601. Optional, but a note
  without a readable `at` is never pruned.
- `result`: a short text about what the consumer did. Optional; FreeDesk
  does not show it.
- Other keys are ignored.

FreeDesk watches the file: a note whose id is in `done` leaves the panel
and the tile count at once.

### Rules for the consumer

- **Writing the done file.** Take an exclusive `flock` on
  `quick-notes-done.json.lock` (same folder) for the whole change: read the
  current done file, add or remove entries, write the result to a temporary
  file in the same folder, `fsync` it, rename it over
  `quick-notes-done.json`, `fsync` the folder, then release the lock. Two
  runs of the consumer at the same time then cannot drop each other's
  entries.
- **Reading a consistent pair.** Read the done file, then the queue, then
  the done file again. When the two done reads differ, start again. A note
  is pending when its id is not in that done file. FreeDesk removes a note
  from the queue only after its id has been in the done file for 30 days,
  so with this order a note that the queue still lists is never missing
  from a done file that once had it.
- **Marking a note done.** Mark it only after its change is applied, in
  the same locked change as above.

When the file is not valid JSON, has no `done` object, or has an entry that
is not an object, FreeDesk does not use any of it: the done list it read
last stays in use (an empty list at start), and the panel shows the problem
in amber.

### Pruning

FreeDesk removes a note from `quick-notes.jsonl` when its `at` in the done
file is more than 30 days in the past. It checks at start, after every
change of either file, and every hour, also when no Dock shows the tile.
Never removed: lines it cannot read, notes that are not done, and every
line of an id that is on more than one line (a restored or repaired file),
so no text is lost.

The done file belongs to the consumer, so FreeDesk does not remove ids from
it. A consumer may remove a done entry only when its id has been absent from
`quick-notes.jsonl` for at least one more day (read the queue under the
lock, record the time the id was first seen absent, remove it on a later
run). Removing an entry while the note is still in the queue brings the
note back into the panel.

### Removing a note

The panel's Remove rewrites `quick-notes.jsonl` without every line of that
note id, in the same way as a prune (new file, flushed, renamed, folder
flushed). Unreadable lines and every other note stay. A consumer that read
the note before the removal can still finish it and write a done entry for
its id; FreeDesk ignores done entries whose id is not in the queue. A
consumer should read the queue again before it acts on a note, so a note
removed in the meantime is not filed.

## Synthetic data

With `FREEDESK_MOCK=1` the widget uses `quick-notes.mock.jsonl` and
`quick-notes-done.mock.json` in the same folder, so the real queue is not
touched.

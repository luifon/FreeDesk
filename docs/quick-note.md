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
- The queued notes, newest first: the text (up to 4 lines) and the time it
  was added (`14:05` today, `Tue 14:05` in the last 6 days, `28 Nov 14:05`
  earlier this year, `28 Nov 2025` before).
- A red line when an add failed (for example a full disk); an amber line
  when the queue file has lines FreeDesk cannot read or the done file
  cannot be used.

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
  (`O_APPEND`), then `fsync`. The file is created with mode 0600.
- FreeDesk rewrites the whole file only to prune done notes (see below). It
  writes a temporary file in the same folder and renames it over
  `quick-notes.jsonl`, so a reader sees either the old or the new file.
- If the file does not end with a newline (an earlier write stopped part
  way), the next note starts with a newline, so it is a line of its own.

How to read it (FreeDesk follows the same rules):

- Ignore a last line without a newline: it can be a write in progress.
- Skip empty lines.
- Skip a line that is not a JSON object with a non-empty string `id`, a
  string `text` and an ISO 8601 string `createdAt`. FreeDesk keeps such
  lines in the file and shows their count in the panel.
- When two lines have the same `id`, the first one counts.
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

Write the file to a temporary file in the same folder and rename it over
`quick-notes-done.json`. FreeDesk watches the file: a note whose id is in
`done` leaves the panel and the tile count at once.

When the file is not valid JSON, has no `done` object, or has an entry that
is not an object, FreeDesk does not use any of it: the done list it read
last stays in use (an empty list at start), and the panel shows the problem
in amber.

### Pruning

FreeDesk removes a note from `quick-notes.jsonl` when its `at` in the done
file is more than 30 days in the past. It checks at start, after every
change of either file, and every hour. Lines it cannot read and notes that
are not done are never removed.

The done file belongs to the consumer, so FreeDesk does not remove ids from
it. A consumer can remove a done entry when its id is no longer in
`quick-notes.jsonl` (the note was pruned); before that, removing the entry
brings the note back into the panel.

## Synthetic data

With `FREEDESK_MOCK=1` the widget uses `quick-notes.mock.jsonl` and
`quick-notes-done.mock.json` in the same folder, so the real queue is not
touched.

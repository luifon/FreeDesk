# Screenshots widget (`screenshots`)

A built-in widget that keeps screenshots in one folder, puts each new
screenshot on the clipboard, and lists the recent ones. Add `screenshots`
to a workspace's `widgets` to use it. Settings › Widgets › Screenshots edits
its section of `config.json`:

```json
"screenshots": { "folder": "~/Pictures/Screenshots", "copyToClipboard": true, "keep": 9, "changeMacOSSettings": true }
```

| Key | Meaning |
|---|---|
| `folder` | The folder FreeDesk watches; absolute or `~/…`. FreeDesk makes it when it is missing. |
| `copyToClipboard` | Copy each new screenshot to the clipboard. |
| `keep` | How many screenshots the panel shows (1–100). |
| `changeMacOSSettings` | macOS saves screenshots to `folder` and shows no floating preview. |

FreeDesk does all of this only while a workspace lists the widget (or
`dock.appWidgets` names it), also while the Dock shows another workspace.

## macOS screenshot settings

With `changeMacOSSettings`, FreeDesk sets three keys of
`com.apple.screencapture`:

| Key | Value | Why |
|---|---|---|
| `location-screenshot` | the folder | the location key that macOS 27 reads |
| `location` | the folder | the location key of earlier macOS versions |
| `show-thumbnail` | `false` | with the floating preview, macOS writes the file only when the preview goes away (6.4 s in a test on macOS 27); without it, 0.4 s after ⇧⌘4 |

macOS reads these keys at each screenshot; no process is restarted.

Before the first change FreeDesk saves the earlier values (and which keys
were not set) to `~/Library/Application Support/FreeDesk/screencapture-backup.json`
(the same format as the macOS Dock backup, `PreferenceBackup`). The settings
stay when FreeDesk quits, so screenshots keep going to the folder. The
earlier values are put back, read back, and only then the backup is deleted,
when:

- `changeMacOSSettings` is turned off (Settings › Widgets › Screenshots ›
  macOS);
- no workspace lists the widget any more;
- `freedesk-off` (or "Turn off FreeDesk…") runs.

A change of `folder` sets the new folder; the backup keeps the values from
before FreeDesk. When something else changes the keys (the Options menu of
⇧⌘5), FreeDesk sets them again when the panel opens. `screencapture.lock`
in the same folder keeps FreeDesk and `freedesk-off` from changing the keys
at the same time.

When a change or a restore fails (another process holds the lock, or macOS
did not write a value), FreeDesk tries again every 15 seconds while the
change is still wanted, also when no Dock shows the widget's tile. Settings
› Widgets › Screenshots shows the current state and the failure in red.

`freedesk-off` checks every entry of the backup (each key once, `present`
a JSON boolean, the value's JSON type equal to the declared type) before it
writes anything; a malformed backup stops the restore and is kept. It reads
each value back with its type. `tools/test-freedesk-off.sh` tests these
cases on test preference domains.

After a crash the settings and the backup stay. At the next start FreeDesk
keeps them (setting on) or restores them (setting off or widget removed).

## Clipboard

FreeDesk watches the folder (a kqueue source on the folder). Folder events
within 50 ms are handled with one listing. A file goes to the clipboard
when all of these are true:

- macOS marked it as a screen capture: macOS writes the extended attribute
  `com.apple.metadata:kMDItemIsScreenCapture` on each screenshot. An image
  exported or saved into the folder by another app has no mark and is only
  listed.
- It was created after the watch started. A screenshot moved in from
  elsewhere keeps its old creation time and is only listed. Screenshots
  taken while FreeDesk did not run are listed at the next start, not
  copied.
- It was not copied before while FreeDesk runs. A file moved out of the
  folder and back, or renamed, is not copied again.
- It is completely written: two readings at least 0.12 s apart show the
  same size and modification time. macOS first writes a hidden file
  (`..Screenshot ….png-XXXXXX`) and renames it; hidden files are never
  listed. While a file is incomplete, FreeDesk reads only that file every
  0.15 s, not the whole folder.

One capture can write several files: ⇧⌘3 writes one per display (`X.png`,
`X (2).png`, …; four files within 0.19 s in a test on macOS 27). Files are
one capture when their names are equal apart from a ` (2)` to ` (999)`
suffix and they were created within 0.5 s of each other. The capture goes
to the clipboard once, as one write with every file, 0.3 s after its newest
file was created and when no file of it is still being written. A file of
the capture that is completed later is added with a second write only
while the clipboard still holds FreeDesk's first write; when anything else
was copied in the meantime, the clipboard is not changed. When two
captures are completed together, only the newer one goes to the clipboard;
both are listed. Separate screenshots each replace the clipboard, also
0.3 s apart.

Each clipboard item holds the file's own image data (`public.png` for a
PNG), a TIFF made only when an app asks for one, and the file URL, so image
apps paste the image and Finder pastes the file. The file data is read on
a background queue.

Screenshots taken to the clipboard (⌃⇧⌘3, ⌃⇧⌘4) write no file. FreeDesk
does not read the clipboard, so they are not listed and the clipboard keeps
macOS's own copy.

## Tile (46 points wide, as high as the Dock icons)

A picture symbol and the number of screenshots taken today in the folder
(`3 today`). The symbol and the text are red, with `problem`, while the
folder cannot be made or read or the macOS settings could not be changed;
the tooltip and the panel say what failed.

## Panel (440 × 320 points)

The header shows the folder. The newest `keep` screenshots, three per row,
newest first, each with the time it was taken (`20:41` today, `Wed 20:41`
this week, `3 Dec 20:41` before). The grid scrolls when it is longer than
the panel.

- Hover: amber border and a pointer cursor; the tooltip is the file name.
- `⌘V` in amber: this screenshot is on the clipboard now (FreeDesk copied
  it and nothing was copied since).
- Click: copies the screenshot to the clipboard again.
- Drag: drops the file into another app (Finder, a chat, a mail). The drag
  offers only a copy, so the file stays in the folder.
- Click and drag take the screenshot that was under the pointer when the
  button went down, also when a new screenshot moved the grid in the
  meantime.

## Synthetic data

`FREEDESK_MOCK=1` shows seven synthetic screenshots and changes nothing on
the Mac.

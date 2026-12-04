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

## Clipboard

FreeDesk watches the folder (a kqueue source on the folder) and lists it
after each change. A file is a new screenshot when it was not in the folder
when watching started, was created after that, has an image extension and
is not hidden. macOS first writes a hidden file (`..Screenshot ….png-XXXXXX`)
and renames it; the rename keeps the file, so it is copied once. FreeDesk
copies a file when two listings 0.12 s apart show the same size, so the
file is completely written. A renamed screenshot is not copied again. A
file moved into the folder from elsewhere keeps its old creation time and
is only listed.

Each clipboard item holds the file's own image data (`public.png` for a
PNG), a TIFF made only when an app asks for one, and the file URL, so image
apps paste the image and Finder pastes the file. ⇧⌘3 on several displays
writes one file per display (`X.png`, `X (2).png`, …); the clipboard then
holds all of them: files with the same name apart from ` (n)`, created
within 1 s of the first one (one ⇧⌘3 on four displays took 0.19 s). Every
other screenshot replaces the clipboard, also 0.3 s after the last one.

Screenshots taken to the clipboard (⌃⇧⌘3, ⌃⇧⌘4) write no file. FreeDesk
does not read the clipboard, so they are not listed and the clipboard keeps
macOS's own copy.

## Tile (46 points)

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

## Synthetic data

`FREEDESK_MOCK=1` shows seven synthetic screenshots and changes nothing on
the Mac.

# System status widget (`system`)

A built-in widget. Add `"system"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. It needs no macOS permission.

The tile has three cells, one above the other: CPU percent, `MEM`, and free
storage (`183G`, `1.2T` from 1000 GB). The cells fill the tile height with
2 points between them, and the text size is the largest whose capital
letters fit a cell. The panel shows one row per value and a legend of the
colors with the current thresholds.

## Colors

| Value | Blue | Amber | Red |
|---|---|---|---|
| CPU, 1-minute average | below the first value | at or above the first value (default 70 %) | at or above the second value (default 90 %) |
| Memory pressure | normal | warning | critical |
| Free storage | at or above the first value | below the first value (default 100 GB) | below the second value (default 50 GB) |

The thresholds are `widgets.system.cpu` and `widgets.system.storageFreeGB`
in `config.json` (Settings › Widgets). A change applies without a restart.
Thresholds compare the measured value: 69.6 % is below a 70 % threshold.
Shown numbers are rounded down (69.6 % shows `69%`, 99.9 GB shows `99 GB`), so
a number at or above a threshold never shows in a lower level's color. When a
query fails, its value shows `–` in gray at once and the panel row says it
cannot be read; the old value is not kept. The next successful query shows
the value again.

FreeDesk reads the values only while a Dock shows the widget. When the last
tile leaves (another workspace, or the widget removed from the list), the
timers and the memory pressure source stop and the values are cleared; when a
tile shows again, a new CPU average starts.

## Where the values come from

- **CPU**: `host_statistics(HOST_CPU_LOAD_INFO)` every 5 seconds. The value
  is the busy share of all CPU ticks of the last 60 seconds (user, system and
  nice ticks divided by all ticks). The start of the 60 seconds rarely falls
  on a sample; the ticks of the interval that spans it are divided in
  proportion to the time on each side, so a late or missed sample does not
  change the length of the average. Until 60 seconds of samples exist, the
  panel says how many seconds the average covers.
- **Memory**: macOS's memory pressure level. FreeDesk reads
  `kern.memorystatus_vm_pressure_level` (readable without root) every 5
  seconds, and again at once on each event of a dispatch memory pressure
  source, so a change and a recovery show without waiting. The event's own
  flags are used only when that read fails, because dispatch can combine the
  flags of several events. The level is
  set by macOS; it is not computed from the amount of free memory.
- **Storage**: `volumeAvailableCapacityForImportantUsage` of the start-up
  volume, read every 60 seconds. It counts purgeable space as free, as Finder
  does, so it is higher than the free space `df` shows.

## Synthetic data

With `FREEDESK_MOCK=1`, `FREEDESK_MOCK_SYSTEM=ok`, `warn` or `bad` shows a
fixed reading where every value is at that level under the default
thresholds. Without `FREEDESK_MOCK_SYSTEM` the mock reading is `ok`.

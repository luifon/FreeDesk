# System status widget (`system`)

A built-in widget. Add `"system"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. It needs no macOS permission.

The tile has three cells: CPU percent, `MEM`, and free storage (`183G`,
`1.2T` from 1000 GB). The panel shows one row per value and a legend of the
colors with the current thresholds.

## Colors

| Value | Blue | Amber | Red |
|---|---|---|---|
| CPU, 1-minute average | below the first value | at or above the first value (default 70 %) | at or above the second value (default 90 %) |
| Memory pressure | normal | warning | critical |
| Free storage | at or above the first value | below the first value (default 100 GB) | below the second value (default 50 GB) |

The thresholds are `widgets.system.cpu` and `widgets.system.storageFreeGB`
in `config.json` (Settings › Widgets). A change applies without a restart.
A value is compared in the form it is shown (whole percent, whole GB, rounded
down for GB), so the color always agrees with the number. A value that
cannot be read shows `–` in gray.

## Where the values come from

- **CPU**: `host_statistics(HOST_CPU_LOAD_INFO)` every 5 seconds. The value
  is the busy share of all CPU ticks of the last 60 seconds (user, system and
  nice ticks divided by all ticks). During the first minute after FreeDesk
  starts, the panel says how many seconds the average covers.
- **Memory**: macOS's memory pressure level. FreeDesk reads
  `kern.memorystatus_vm_pressure_level` at start and every 5 seconds, and a
  dispatch memory pressure source reports a change at once. The level is
  set by macOS; it is not computed from the amount of free memory.
- **Storage**: `volumeAvailableCapacityForImportantUsage` of the start-up
  volume, read every 60 seconds. It counts purgeable space as free, as Finder
  does, so it is higher than the free space `df` shows.

## Synthetic data

With `FREEDESK_MOCK=1`, `FREEDESK_MOCK_SYSTEM=ok`, `warn` or `bad` shows a
fixed reading where every value is at that level under the default
thresholds. Without `FREEDESK_MOCK_SYSTEM` the mock reading is `ok`.

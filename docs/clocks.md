# City clocks widget (`clocks`)

A built-in widget. Add `"clocks"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. It needs no macOS permission.

## Configuration

`widgets.clocks` is a list of cities, edited in Settings › Widgets ›
Clocks:

```json
"clocks": [
  { "city": "New York", "short": "NY", "timeZone": "America/New_York" },
  { "city": "Tokyo", "short": "TYO", "timeZone": "Asia/Tokyo" }
]
```

- `city`: the name shown in the panel.
- `short`: up to 4 characters, shown on the tile. When it is empty, the tile
  shows the first three letters of `city`.
- `timeZone`: a time zone id that macOS knows: an IANA id such as
  `America/New_York`, or an alias such as `US/Eastern` or `GMT+5`.
  Settings shows the current offset from your time next to each city.

## Tile

104 points wide. One line per city for the first two cities in the list:
the short label at the left and the time (24-hour) at the right. The
tooltip lists every city with its time and offset. With no cities the tile
shows "no cities".

## Panel

340 points wide, 240 points high, taller when the list needs more room,
up to the space above the Dock. A longer list scrolls, so every city can be
reached.

- The first row is your own time: "Here (<place>)", where the place comes
  from the Mac's time zone id (for example `America/Sao_Paulo` gives
  "Sao Paulo").
- Then one row per city: the city, its offset from your time (`−1 h`,
  `+8 h 30 min`, `same time`) and the time.
- "yesterday" or "tomorrow" follows the offset when the city is on another
  calendar day.
- When a daylight saving change in the city or in your own time zone will
  change the offset in the next 14 days, the row shows the new offset and
  the moment in your time with your UTC offset from that moment, for
  example `−1 h · −2 h from Sun 1 Nov 03:00 UTC−3`. The UTC offset tells
  which time is meant when your own clock goes back and a time such as
  02:00 happens twice.
- A time zone id that macOS does not know shows `--:--` and the text
  "unknown time zone" in red. Settings marks the same field.

## Updates

The times change at each minute boundary. A change of the system clock, a
change of the Mac's time zone and waking from sleep update them at once.
The tile, the panel and the offsets in Settings read one shared clock
(`LocalClock` in FreeDeskCore), so they always show the same values.

## Calculations

`FreeDeskCore/Clocks/CityClocks.swift`: the offset is the city's UTC offset
minus the local UTC offset at the current moment, so it follows daylight
saving time in both zones. The next offset change is the first daylight
saving transition of either zone at which the offset changes; transitions
of two zones with the same rules at the same moment are skipped. macOS
reports only daylight saving transitions, so a zone that changes its
standard offset is not announced in advance. Tests:
`Tests/FreeDeskCoreTests/CityClocksTests.swift` (US and EU changes in 2026,
half-hour and 45-minute zones, a day difference of two across the date
line, the New Zealand and Lord Howe changes) and
`Tests/FreeDeskCoreTests/LocalClockTests.swift` (time zone change, wake,
panel layout of a long list).

## Synthetic data

With `FREEDESK_MOCK=1`, `FREEDESK_MOCK_CLOCKS_NOW=<ISO 8601 date>` (for
example `2026-10-25T12:00:00Z`) stops the clocks at that moment, for
screenshots of a day difference or a daylight saving change. The cities
come from `config.json`. `FREEDESK_MOCK_CLOCKS_CITIES=<n>` shows `n`
synthetic cities from the macOS time zone list in their place, to check
that a long list scrolls.

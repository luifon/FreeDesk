# Calendar widget

The calendar widget reads the event calendars of the macOS Calendar app
(EventKit; Calendars access is asked on first use) and shows the following.
Birthday calendars, canceled events and events you declined are never
shown (`MeetingFilter`).

- the Dock tile: the next meeting's calendar name, start time and
  countdown above its title, a 3-point line in the calendar's color, and
  the urgency background (amber at 15 minutes or less, red at 5 minutes or
  less and while live, flashing until acknowledged);
- the panel: a week or month grid with an all-day row, a legend of the
  calendars, and the meetings of the picked day as a list ("N events").

The notch bar and its meeting cards use the same events, names and colors
(`docs/notch.md`).

## Names and colors

`widgets.calendar.calendars` in `config.json` (Settings › Widgets ›
Calendar) gives a calendar title a short name and a color; else the colors
file (`widgets.calendar.colorsFile`) gives the color, else the calendar's
own color in the Calendar app (`docs/config.md`).

## Hidden calendars

`"hidden": true` in `widgets.calendar.calendars.<title>` hides every
calendar with that title in all of FreeDesk. Its events are left out where
FreeDesk reads them (`CalendarService`, `CalendarVisibility`), so none of
these show them or count them:

- the Dock calendar tile, and the choice of the next meeting: when every
  nearer meeting is hidden, the next shown one is taken from the whole
  shared window (at least 16 days ahead), else from a search after it of
  up to a year;
- the panel: the grid, the all-day row, the day list, the legend and the
  counts such as "N events";
- the notch bar and the notch meeting cards;
- the urgency: a hidden meeting never turns the tile, the bar or a card
  amber or red, and never flashes.

Settings › Widgets › Calendar › Calendars shown is where hidden calendars
are shown again. It lists every event calendar that macOS reports except
the birthday calendars, which FreeDesk never shows (with synthetic data,
`FREEDESK_MOCK=1`, the mock calendars), sorted by title. Each row has a
swatch of the calendar's color, its title, its short name when one is set,
and a Show switch. Turning Show off writes `"hidden": true` for the title;
turning it on removes only `hidden`, and removes the entry when nothing is
left in it (no name, no color, and no key that this version of FreeDesk
does not know). A hidden calendar stays in the list, marked "hidden"; a
hidden title that macOS does not report at the moment stays in the list
too, so it can always be shown again. Changing a hidden calendar filters
the meetings already read at once; nothing is cleared while macOS is read
again.

A title may have only one entry. When a title typed in the names and
colors rows is already listed (for example a hidden calendar), the new row
is merged into that entry when the field is finished (Return or a click
elsewhere); until then the row is marked and nothing is written.

The panel's legend has its own hide: a click on a calendar in the legend
hides it in the panel only, and another click shows it. That choice is kept
across restarts and does not change the tile or the notch. A calendar
hidden in the configuration is not in the legend.

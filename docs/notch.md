# Notch

The notch bar is one black bar across the top of the built-in display, the
camera cutout included. It shows the next meeting, or the dictation state
while a dictation runs. Hover over it to open the panel below it; the panel has
one page per entry of
`notch.pages` in `config.json` (meetings, news, weather, finance, and any
file-fed widget with the `notch` surface).

`notch.enabled: false` in `config.json` (Settings › Widgets › Notch, "Show
the bar around the camera notch") removes the bar and the panel; `true`
brings them back with the same pages (`docs/config.md`).

The look follows the Nucleus terminal and tiles style of the approved mock:
JetBrains Mono, a near-black panel, amber page dots, and the header of the
panels above the Dock (`┌── TITLE` in the accent amber, the header text at
the right, a divider below; `PanelDrawing.dockHeader`). Colors follow
`docs/style.md`.

## Bar

| State | Left side | Right side | Background |
|---|---|---|---|
| Next meeting more than 15 minutes away | calendar-color line, title | calendar name · countdown, in the calendar color | black |
| 15 minutes or less | same | calendar name in a near-black label, in the calendar color · countdown | amber |
| 5 minutes or less, or live | same | same as amber | red, flashing until acknowledged |
| Dictation recording | `● REC pt` in red | elapsed time `00:12` in red | black |
| Dictation transcribing | `dictation pt` | `transcribing…` | black |
| No meeting in the next 18 hours | `no more meetings` | | black |
| Calendars access refused | `No calendar access` | | black |

The bar is as wide as its text, each side at most 230 points, so it does not
cover the app's menus and the status items. No text is cut with "…": when
"calendar name · countdown" is too wide, the calendar name is left out; a
title too wide for one line goes onto two lines in a smaller font (9.5
points). Only a title longer than two lines ends after the second line, at a
word (`TileTextFit`, the same rule as the Dock tiles). A recording is shown before the meeting, on black, so the
red text stays readable; when the dictation ends, the bar shows the meeting
again.

Meetings of hidden calendars (`widgets.calendar.calendars.<title>.hidden`,
Settings › Widgets › Calendar › Calendars shown) are left out of the bar and
the meeting cards: the next meeting is the next one of a shown calendar,
and a hidden meeting never turns the bar or a card amber or red and never
flashes (`docs/calendar.md`).

## Meetings page

Up to four cards: the next timed meetings that have not ended, within 18
hours. A meeting that is in two calendars has one card per calendar, as in
the calendar widget. Each card shows:

- a 3-point line at the left in the calendar's color;
- the title, and the calendar's name at the right (on amber and red inside
  a near-black label, see "Calendar colors");
- the start and end time and the countdown (`10:00 – 10:30 · in 12m`);
- up to three invited people (`with Ana Example, Ben Sample +2`), the
  organizer first and you left out.

The background is the urgency: dark when calm, amber at 15 minutes or less,
red at 5 minutes or less and while live. A red card flashes (the bright
step of the mock, a 1-second period) together with the bar.

Click a flashing card to acknowledge the meeting: its flash and the bar's
flash stop, and the red background stays. Only red cards can be
acknowledged, so a click on an amber card does not stop the flash that
starts at 5 minutes; only flashing cards react to a click, with an amber
border and the pointer cursor on hover. An acknowledgement belongs to the
occurrence (one per calendar copy) and lasts until that occurrence ends, also
while the meeting is not among the four cards shown.

Acknowledgement is one state for the whole app. A click on a flashing notch
card, on a flashing Dock calendar tile (the panel still opens) or on a red
row or block in the calendar panel stops the flash on the notch bar, the
notch cards, every Dock calendar tile on every display and the panel. The
red or amber background stays. The state is saved in
`meeting-acknowledgements.json` in the support folder after each change, so
it is kept across a FreeDesk restart; entries are removed when their
occurrence ends. Mock mode uses `meeting-acknowledgements.mock.json`.

The flash timer (two steps per second) runs only while a flash is on the
screen: the bar's meeting flashes, or the panel shows the meetings page with
a flashing card. Each step redraws only the bar or the flashing cards.

Every page is 566 points wide (the mock's width), so the panel and the bar
do not change width when the page changes. Every page, the meetings page
included, has a left and a right page-arrow zone (44 points wide) and its
header and content between them. On every page the dots at the bottom also
select a page (hover state and pointer cursor).

## Calendar colors

The bar and the cards take names and colors from the same source as the
calendar widget (`CalendarAppearance`): `widgets.calendar.calendars` in
`config.json`, else the colors file in `widgets.calendar.colorsFile`, else
the calendar's own color in the Calendar app, else blue (`#4d9fff`).

The line uses the calendar's color unchanged in every state. The time text
and the calendar name use the calendar's color too.

The calendar name depends on the state:

- Calm (dark background): plain text in the calendar color.
- Amber (15 minutes or less) and red (5 minutes or less, or live, both
  flash steps): the name is inside a small near-black label (fill
  `#111111`, corner radius 4 points, padding 7 points left and right and 2
  points above and below, the SemiBold face of JetBrains Mono). The text is
  the calendar's own color, so every calendar keeps its hue and can be told
  apart from the others; a calendar color close to amber or red (an orange,
  for example) stays readable. A calendar color with less than 4.5:1
  against the label fill (a near-black or very dark calendar, and the red
  `#d24b3b` itself at 4.4:1) is moved toward the light text color
  `#eeeeee` only as far as needed to reach 4.5:1, so it keeps as much of
  its hue as the contrast allows.

The label is drawn in the same way on the notch bar (only the calendar name
is in the label; " · countdown" follows it as plain text), the notch
meeting cards, the Dock calendar tile and the rows of the calendar panel's
day list (`CalendarNameLabel` in `FreeDeskCore`, drawn by
`CalendarDraw.calendarName`). The fit rules count the label's padding, and
no text is cut with "…":

- Notch bar and Dock tile: when "calendar name · countdown" does not fit,
  the name is left out whole, as before.
- Notch cards: the title and the calendar name share the first line. A
  title too long for one line wraps onto two lines in a smaller font (11
  points) and the card grows by one line; the panel grows with it. The name
  is left out whole when it would take more than half of the line, or when
  the title does not fit on two lines beside it; the title then takes the
  whole line. Only a title longer than two lines at the whole width ends
  after the second line, at a word (`TileTextFit.titleWithName`).
- Calendar panel day list: the calendar name is shown whole while it takes
  at most half of the room after the time column, else it is left out
  whole. The title wraps onto as many lines as it needs; the list scrolls.

Every other text on a meeting (title, time, people) has a contrast ratio of
at least 4.5:1 (WCAG 2 level AA for normal text) against every fill its
state shows; for red that is the red fill and its bright flash step
(`#ff6d56`). A color below 4.5:1 is moved toward the state's main text
color (light on black, dark brown on amber, near-black on red) only as far
as needed. On red the text is dark: white text has 4.2:1 on the red fill and
2.8:1 on the bright step, and black has only 4.8:1 on the red fill, so on
red the title and the time are nearly black. A yellow calendar's time text
on amber is shown as a dark yellow-brown.

| Name | Value |
|---|---|
| amber background | `#e6b72e` |
| red background | `#d24b3b`, bright step `#ff6d56` |
| text on red | `#0d0200` |
| calendar name label (amber and red) | `#111111`, text in the calendar color (at least 4.5:1, else moved toward `#eeeeee`) |
| calm card | `#151517` |
| calm bar | `#000000` |
| recording text | `#ff5b4f` |

## Mock data

`FREEDESK_MOCK=1` shows synthetic meetings (the calendar widget's
`CalendarMockData`) and synthetic news, weather and finance pages.

- `FREEDESK_MOCK_CALENDAR=<later|12m|3m|live>` sets the next meeting to 2
  hours away (calm), 12 minutes (amber), 3 minutes (red) or started 5
  minutes ago (red, live). The default is `12m`. `steps` starts at 2 hours,
  and each SIGUSR1 moves to the next of 12 minutes, 3 minutes and started
  (`demo.md`).
- `FREEDESK_MOCK_LONG_TEXT=1` adds a meeting at the same time as the next
  one, with a long title in a calendar with a long name, to check the text
  fit on the cards, the tile and the panel.
- `FREEDESK_MOCK_CONTROLS=<recording-pt|recording-en|transcribing>` shows a
  dictation state in the bar (see `controls.md`).
- `FREEDESK_MOCK_EXPAND=1` opens the panel; `FREEDESK_MOCK_PAGE=<meetings|news|weather|finance>`
  selects its page.

## Code

- `FreeDeskCore/Notch/NotchMeetings.swift`: the cards, the bar state, the
  palette and the contrast rule (unit tests in `NotchMeetingsTests.swift`).
- `FreeDeskApp/Widgets/Calendar/MeetingSource.swift`: reads the events
  through `CalendarService`.
- `FreeDeskApp/CollapsedBandView.swift`, `CarouselPanelView.swift`: drawing.

# Colors

FreeDesk uses one accent color and a fixed set of state colors, each with
one meaning. Other colors are data: calendar colors, app icons, the macOS
badge red and the window buttons in previews.

## Accent

| Token | Value | Meaning |
|---|---|---|
| `Theme.amber` | `#e6b450` | The control is interactive or selected: the hover border of app icons and widget tiles, the border of a tile whose panel is open, panel header titles (`┌── TITLE`), selected buttons, the current page dot, links on hover, today in the calendar. |

The accent never means a state. `DockStyle.hover`, `CalendarStyle.amber` and
`SettingsStyle.amber` are this same value.

## States

| Token | Value | Meaning |
|---|---|---|
| `Theme.warn` | `#e6b72e` | A warning: a value past its first threshold (`level: warn`), data older than its `staleAfter`, a permission or setup problem, the microphone muted on some devices only, a meeting in 15 minutes or less (the notch and calendar urgency amber). |
| `Theme.down` | `#d24b3b` | A problem, or the last urgency step: a value past its second threshold (`level: bad`), an error, a failed action, a meeting in 5 minutes or less or live, microphones muted by FreeDesk. |
| `Theme.blue` | `#4d9fff` | A value in its normal range (`level: ok`). |
| `Theme.faint` | `#707070` | Labels, and a value that is stopped or not available. |

`Theme.warn` is used only for warning states, never as an accent. Red is
used only for a state that means a problem or the last urgency step; a
normal state (for example a focus phase) has no red.

The approved mock used `#ffca68` for the accent; FreeDesk uses the Nucleus
amber `#e6b450` for every accent use (decision of 2026-12-04).

A new state color needs a meaning that the operator agrees to first.

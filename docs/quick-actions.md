# Quick actions widget (`actions`)

A built-in widget. Add `"actions"` to a workspace's `widgets` list in
`config.json` to show it in the Dock. The tile is a bolt with the word
"actions"; a click opens the panel with one button per `quickActions` entry,
in the configured order, in two columns. Each button has its SF Symbols icon
and its label. Settings › Quick actions edits the same list.

## Kinds of buttons

Each entry has exactly one of these keys (`docs/config.md`, `quickActions`):

| Key | What a click does |
|---|---|
| `builtIn` | Runs a built-in action (table below). |
| `command` | Runs the program with its arguments, without a shell. A plain program name is searched in `PATH`, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`. |
| `shell` | Runs the line with `/bin/sh -c`. |
| `shortcut` | Runs the shortcut with `/usr/bin/shortcuts run "<name>"`. |

Programs, shell lines and shortcuts run through FreeDesk's command runner
(the same one as widget actions): standard input is empty, the output is
read up to 64 KB, and the program gets SIGTERM at its time limit (`timeout`,
default 30 seconds, 1–600) and SIGKILL one second later. The output goes to
FreeDesk's log. FreeDesk never runs a command that comes from a widget file;
quick actions come only from `config.json`.

## Built-in actions

| `builtIn` | What it does |
|---|---|
| `dictate-pt` | The same as the Portuguese dictation key: starts a Portuguese recording when none runs, and stops the recording that runs otherwise. |
| `dictate-en` | The same for English. |
| `focus-start` | Starts the focus timer's current phase (`docs/focus.md`). When it already runs, the result says so. |
| `mic-mute` | Mutes every microphone, or unmutes them when they are muted. |
| `switch-workspace` | Switches to the workspace named in `workspace`, or to the next workspace in the configured order when `workspace` is absent. |
| `save-layout` | Saves the window layout of the active workspace (`docs/workspaces.md`). |

A click on a dictation button closes the panel first, so the app that had
keyboard focus before the panel opened gets it back and receives the paste.
The recording state then shows on the controls tile and in the notch.

Dictation and mic mute are the controls widget's (`docs/controls.md`): a
quick action does the same as its key or button. The transcription and the
paste end after the click; their result shows in the controls widget. With
no dictation command set, the dictation buttons fail with "dictation is off".

## States

A button's border and a second line under its label show its state:

| State | Color | Meaning |
|---|---|---|
| running… | amber | The program runs. A click on it does nothing until it ends. |
| done | green | The action finished. Shown for 10 seconds. |
| failed | red | The action failed. Shown for 5 minutes. |
| recording | red | A dictation button whose language records now. A click stops it. |
| muted | red | The mic-mute button while the microphones are muted. A click unmutes. |

The line under the buttons shows the last result: the first line of the
program's output (or "done"), or the failure: the first line of the error
output, the exit status, "stopped after N s", or "program … not found". For
a shortcut, the generic prefix of the Shortcuts tool ("Error: The operation
couldn’t be completed.") is removed, so the reason shows.

On the tile, the bolt is amber while a program runs. When a button fails
while the panel is closed, the tile turns red and says "failed" until the
panel opens (or the failure is older than 5 minutes).

## Mock mode

With `FREEDESK_MOCK=1` the widget shows six synthetic buttons (one of each
kind and one that fails) and runs nothing; a click shows a synthetic result.

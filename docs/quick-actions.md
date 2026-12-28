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
| `command` | Runs the program with its arguments, without a shell. An absolute path is used as it is; `~/…` and a relative path with a `/` (`bin/backup.sh`) are taken from the home folder; a plain program name is searched in the absolute folders of FreeDesk's `PATH`, then `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`. |
| `shell` | Runs the line with `/bin/sh -c`. |
| `shortcut` | Runs the shortcut with `/usr/bin/shortcuts run "<name>"`. |

Programs, shell lines and shortcuts run through FreeDesk's command runner
(the same one as widget actions):

- Each runs in its own process group. At its time limit (`timeout`, default
  30 seconds, 1–600) the whole group gets SIGTERM, and SIGKILL one second
  later. The button shows "stopped after N s" only when no process of the
  group runs any more; a process that left the group (`setsid`) is not
  stopped. After a normal end, a process that the program started in the
  background keeps running.
- The working directory is the home folder.
- The environment holds only `HOME`, `USER`, `LOGNAME`, `SHELL`, `TMPDIR`,
  `LANG`, `LC_*`, `__CF_USER_TEXT_ENCODING` and `SSH_AUTH_SOCK` from
  FreeDesk's own environment, and `PATH` set to the search path above.
- Standard input is empty. Standard output and standard error are each read
  up to 64 KB. On success, the first line of standard output shows on the
  button, and up to 500 characters of it go to FreeDesk's log (with a note
  when the output was longer); standard error is not kept. On failure, the
  first line of standard error (or the exit status) shows and goes to the
  log; standard output is not kept.
- The log names the button and the program, never its arguments, the shell
  line or the shortcut name, because they can hold private values.

FreeDesk never runs a command that comes from a widget file; quick actions
come only from `config.json`.

A configured command may request macOS Microphone permission if it records audio.

## Built-in actions

Settings › Quick actions shows each built-in action by its name (Start the focus timer, Mute microphones,
Switch workspace, Save window layout, Dock settings) with one line about
what it does below the picker (`BuiltInQuickAction.name`, `.summary`);
`config.json` keeps the id.

| `builtIn` | What it does |
|---|---|
| `focus-start` | Starts the focus timer's current phase (`docs/focus.md`). When it already runs, the result says so. |
| `mic-mute` | Mutes every microphone, or unmutes them when they are muted. |
| `switch-workspace` | Switches to the workspace named in `workspace`, or to the next workspace in the configured order when `workspace` is absent. The button runs until the workspace manager reports the end of the switch: "switched to …" (with the count of windows it could not reach), or a failure: only the Dock changed (no Accessibility), the switch did not start (`windows.json` could not be written), or a later switch replaced it. |
| `save-layout` | Saves the window layout of the active workspace (`docs/workspaces.md`). |
| `dock-settings` | Closes the panel and opens Settings on the Dock tab (the same as "Dock Settings…" in the Dock's right-click menu). |

## States

A button's border and a second line under its label show its state:

| State | Color | Meaning |
|---|---|---|
| running… | amber | The action is running. A click on it does nothing until it ends. A button keeps its run when it moves in Settings. |
| done | green | The action finished. Shown for 10 seconds. |
| failed | red | The action failed. Shown for 5 minutes. |
| muted | red | The mic-mute button while the microphones are muted. A click unmutes. |

The line under the buttons shows the last result: the first line of the
program's output (or "done"), or the failure: the first line of the error
output, the exit status, "stopped after N s", or "program … not found". For
a shortcut, the generic prefix of the Shortcuts tool ("Error: The operation
couldn’t be completed.") is removed, so the reason shows.

On the tile, the bolt is amber while a program runs. When a button fails
while the panel is closed, the tile turns red and says "failed" until the
panel opens, the failure is older than 5 minutes, or its button is removed.

## Mock mode

With `FREEDESK_MOCK=1` the widget shows six synthetic buttons (one of each
kind and one that fails) and runs nothing; a click shows a synthetic result.

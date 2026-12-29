# Agents producer

The producer of FreeDesk's "Agents" widget. It reads the coding-agent sessions
in [Orca](https://orca.dev) through Orca's command-line tool every 10 seconds
and writes `widgets/agents.widget.json` (a `list` widget,
`docs/widgets.md`). The widget lists the main sessions that do not work now
and wait for you:

| Badge | Meaning |
|---|---|
| needs approval (red) | Orca's status is "permission". |
| unread | Orca marks the session unread. |
| interrupted | An agent of the session was interrupted. |
| finished | The producer saw the session work and then stop, and it was not the session shown in Orca then. |

The list excludes child workspaces, including children of folders, and rows
whose agents are all linked to parent panes. When a workspace has both main
and worker agents, the main agents determine its status.

A Bot row looks up the owner's home chat through `orca bot chats` and focuses
it with `orca bot chats open`, including when the Bot lives in a folder.
Other rows activate their workspace. **Clear** marks the workspace read in Orca.
The row returns after a poll started after Clear observes it working and a
later poll observes it stopping. If a poll spans Clear and sees work on the
cleared row, the producer checks again immediately. A turn that ends before
this fresh reading may stay hidden.

## Requirements

- Orca, installed in `/Applications/Orca.app` or `~/Applications/Orca.app`
  (or its `orca` tool in `PATH`, or the path in the `ORCA_BIN` variable of
  the job).
- Node.js 18 or later.

Once Orca responds, a failed poll keeps the list and its original timestamp.
After two consecutive failures the panel says "reconnecting" and FreeDesk shows
the age of the last reading. A successful poll restores the live display.
Until the first reading, the widget shows setup help if the tool is missing
or a brief error if the command failed.

Check `~/Library/Logs/FreeDesk/dev.freedesk.producer.agents.log` for the failure
count, last success, elapsed time, timeout, exit status, signal, error codes and
response sizes where available. After the first two misses, unchanged failures
are logged at most once every five minutes. A change in the failure is logged
immediately. Poll diagnostics omit raw output. Recovery
is logged on the next successful reading.

Clear checks for Orca's tool before recording anything. Several rows can
be cleared while a poll waits for Orca. If marking one workspace read fails,
its row is restored from the latest reading.

## Install

The producer runs separately from FreeDesk. After updating the app, run
the bundled installer to update the producer (adjust the app path if needed).

    bash /Applications/FreeDesk.app/Contents/Resources/agents/install.sh

Or install from a source checkout as follows.

```sh
producers/agents/install.sh
```

It copies the producer to `~/.local/share/freedesk/producers/agents/`,
writes `~/.local/bin/freedesk-agents` (it runs the producer with the Node.js
that install.sh found), and starts the launchd job
`dev.freedesk.producer.agents`. Run it again after an update of this folder.
A job of that name counts as this producer's only when its program is
exactly `~/.local/bin/freedesk-agents`. Any other job of that name, and a
`~/.local/bin/freedesk-agents` that install.sh did not write, are left
unchanged, and install.sh says so and stops; `--replace` first saves them as
`….before-install`, then installs.

Then add the widget in FreeDesk: Settings › Widget gallery › Agents. The
gallery adds these entries to `config.json` when they are missing:

```json
"widgets": { "custom": [
  { "id": "agents", "file": "agents.widget.json", "surfaces": ["dock"], "dismissUntilChanged": true }
] },
"actions": {
  "agents.clear": { "command": ["freedesk-agents", "clear", "{itemId}", "{itemVersion}"] },
  "agents.open": { "command": ["freedesk-agents", "open", "{itemId}"] }
}
```

FreeDesk finds `freedesk-agents` in `~/.local/bin`.

## Settings

`~/Library/Application Support/FreeDesk/agents-config.json` (optional):

```json
{ "hide": ["scratch", "my-repo/experiment"], "pollSeconds": 10 }
```

- `hide`: sessions that are never listed, by name (any project) or by
  `<project>/<name>`. The panel's note lists the hidden ones, so they can be
  found again.
- `pollSeconds`: seconds between polls, at least 3.

## Files

In `~/Library/Application Support/FreeDesk/` (or in `FREEDESK_SUPPORT_DIR`):

| File | Meaning |
|---|---|
| `widgets/agents.widget.json` | The widget; written with a temporary file and a rename. |
| `producers/agents-state.json` | The poll counter, each session's last stop, and the clears. |
| `producers/agents.lock` | Serializes state updates and widget writes. |
| `producers/agents.lock.poll` | Keeps overlapping polls in order while the state lock is free during Orca queries. |
| `agents-config.json` | The settings above. |

How a clear and the ordering of polls work is described at the top of
`freedesk-agents-emit.mjs`.

## Tests

```sh
node --test --test-concurrency=1 producers/agents/*.test.mjs
bash producers/agents/install.test.sh   # install.sh, in temporary home folders with a fake launchctl
```

The tests use synthetic Orca readings and a fake `orca` program in a
temporary folder.

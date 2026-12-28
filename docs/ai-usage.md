# AI usage

Add **AI usage** to a workspace in Settings › Widget gallery, or add
`{ "widget": "ai-usage" }` to its `items` in `config.json`.

The Dock tile shows the weekly percentage remaining for Claude Code in orange
and Codex in monochrome. The gauge changes to amber at 30% remaining and red
at 10%. Click the tile to see both reset times in local time. Click again or
wait five seconds to dismiss the details.

Each gauge is independent. A dash means a weekly quota reading is unavailable.
**OLD** means the sample is at least 30 minutes old or its reset time passed.
The tile labels the last percentage **OLD** until the reset time, then hides
that percentage. The details show the sample age and any known reset time.
A reading can show a percentage while the provider omits the reset time.
FreeDesk checks the local files every five seconds while a tile is visible.

## Set up the local producers

The producer requires Node.js 18 or later. Its two modes use the installed
provider clients and write only normalized quota windows and timestamps.
Set `FREEDESK_SUPPORT_DIR` to the same absolute path for the producers and
FreeDesk if you use a separate support folder.

### Codex

Use a Codex CLI installation that is already signed in with a ChatGPT
account. Install the optional per-user LaunchAgent from the FreeDesk
checkout using absolute executable paths.

```sh
producers/ai-usage/install-codex.sh /path/to/node /path/to/codex
```

It starts a read at load and every five minutes, with an error log at
`~/Library/Logs/FreeDesk/dev.freedesk.producer.codex-usage.log`. The generated
job includes the Node directory in its PATH because a Codex launcher that
uses `#!/usr/bin/env node` still needs Node on PATH when invoked by absolute
path. Include that directory in the job's PATH if you use another scheduler.
Use `install-codex.sh --print-plist /path/to/node /path/to/codex` to inspect
the generated plist without installing it.

The producer starts a short-lived local Codex app server and sends the
documented `account/rateLimits/read` request over stdio. It takes the seven-day
window from the Codex bucket wherever that window appears in the response.
An API-key-only sign-in or a plan without a weekly window may leave the
gauge unavailable. A failed query lets the last sample age out.
[Codex app-server rate limits](https://developers.openai.com/codex/app-server#6-rate-limits-chatgpt)

### Claude Code

To forward quota data alongside your existing status line, put the bundled
wrapper before the existing executable and its arguments in the Claude Code
status-line command. Use absolute paths.

```sh
/path/to/FreeDesk/producers/ai-usage/claude-status-line.sh \
    /path/to/node /path/to/FreeDesk/producers/ai-usage/freedesk-ai-usage.mjs \
    /path/to/current-status-line-command
```

The original command receives the whole JSON input even when forwarding
fails. Claude Code supplies the `rate_limits.seven_day` fields after it
receives quota data. The status line has no quota fetch timestamp, so missing
or repeated values leave the last sample's age in place. It can become stale
while usage remains at the same percentage. A drop in usage is accepted
when a later reset identifies a new window. If the prior sample had no reset
date, a lower value needs a date beyond the prior sample's seven-day horizon.
[Claude Code status-line data](https://code.claude.com/docs/en/statusline#available-data)

To stop updates, restore the original Claude status-line command and unload
the Codex job with
`launchctl bootout "gui/$(id -u)/dev.freedesk.producer.codex-usage"`.
Remove its plist from `~/Library/LaunchAgents/` to keep it unloaded at login.
Remove the widget from the workspace to hide the tile.

## Snapshot files

The producer atomically replaces `claude.json` or `codex.json` in
`~/Library/Application Support/FreeDesk/ai-usage/`. The version 1 envelope has
`version`, `observedAt` (Unix seconds), and `windows`. Each window has
`durationMinutes`, `usedPercent` (0–100), and `resetsAt` (Unix seconds or
`null`). The Dock currently selects the 10,080-minute window. Each
provider's hidden lock file stays in the directory between writes.

# AI usage

Add **AI usage** to a workspace in Settings › Widget gallery, or add
`{ "widget": "ai-usage" }` to its `items` in `config.json`.

The Dock tile shows the weekly percentage remaining for Claude Code in orange
and Codex in monochrome. The gauge changes to amber at 30% remaining and red
at 10%. Click the tile to see both reset times in local time. Click again or
wait five seconds to dismiss the details.

Each gauge is independent. A dash means a weekly quota reading is unavailable.
**OLD** means the sample is at least 30 minutes old or its reset time passed.
The next valid sample restores the gauge. A reading can show a percentage
while the provider omits the reset time. FreeDesk checks the local files
every five seconds while a tile is visible.

## Set up the local producers

The producer requires Node.js 18 or later. Its two modes use the installed
provider clients and write only normalized quota windows and timestamps.
Set `FREEDESK_SUPPORT_DIR` to the same absolute path for the producers and
FreeDesk if you use a separate support folder.

### Codex

Run this with a Codex CLI installation that is already signed in with a
ChatGPT account. For periodic updates, run it every five minutes from your
user scheduler. When the scheduler has a restricted PATH, pass absolute
paths for Node, the producer script and the Codex executable.

```sh
node /path/to/FreeDesk/producers/ai-usage/freedesk-ai-usage.mjs codex /path/to/codex
```

The producer starts a short-lived local Codex app server and sends the
documented `account/rateLimits/read` request over stdio. It takes the seven-day
window from the Codex bucket wherever that window appears in the response.
An API-key-only sign-in or a plan without a weekly window may leave the
gauge unavailable. A failed query lets the last sample age out.
[Codex app-server rate limits](https://developers.openai.com/codex/app-server#6-rate-limits-chatgpt)

### Claude Code

Send the JSON received by your existing Claude Code status-line command to
the producer as well. For example, configure the status line to call a Bash
wrapper that also runs your original command. Use absolute paths.

```bash
#!/bin/bash
/usr/bin/tee >(/path/to/node /path/to/FreeDesk/producers/ai-usage/freedesk-ai-usage.mjs claude) |
    /path/to/current-status-line-command
```

The status line supplies the `rate_limits.seven_day` fields when a supported
Claude Code session receives quota data. Updates depend on those sessions
running and receiving rate-limit data. If the fields are absent, the previous
sample keeps its original age. [Claude Code status-line data](https://code.claude.com/docs/en/statusline#available-data)

## Snapshot files

The producer atomically replaces `claude.json` or `codex.json` in
`~/Library/Application Support/FreeDesk/ai-usage/`. The version 1 envelope has
`version`, `observedAt` (Unix seconds), and `windows`. Each window has
`durationMinutes`, `usedPercent` (0–100), and `resetsAt` (Unix seconds or
`null`). The Dock currently selects the 10,080-minute window.

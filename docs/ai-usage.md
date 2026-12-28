# AI usage

Open **+ Widget** on the Dock and add **AI usage**. FreeDesk reads the
accounts already set up in the local Orca app. You only need Orca running
with a provider that reports a percentage. Existing AI usage tiles switch
automatically. No Node installation, background job, or provider key is
needed for this mode.

FreeDesk checks `orca account list --json` about once a minute while the
tile or its gallery sample is in use. The Dock, gallery and picker share
the result. The app keeps only quota data and provider IDs in memory.
It does not write the account response to a file.

Each provider with a usable percentage gets one gauge. FreeDesk prefers
the weekly limit, then monthly, then session. Cash balances, inactive
accounts and providers without a percentage stay out of the list. A
single provider uses one 68-point slot. Three providers use three slots
side by side. The Dock scrolls horizontally when the row is full.

Click the tile for the provider’s weekly, monthly and session limits. Each
shows its own percentage remaining and reset time when available. Model-specific
subquotas are excluded. A 300-minute session appears as **5h**.
Other session lengths use their actual duration. When a weekly provider
has no session reading, **5h · Not reported** means no five-hour value
was supplied. Click again to close the panel.

The gauge shows the percentage **remaining**, with amber at 30% and red
at 10%. OLD means Orca's observation is at least 30 minutes old or its
reset time has passed. A passed reset hides the old percentage. Checking
again does not change the age of an observation. If Orca cannot refresh,
FreeDesk keeps the last reading in memory with its original time. A successful
response without quotas clears the gauges.

If no quotas appear, check that Orca is open and shows percentage limits
for an active account. FreeDesk looks in the system and user Applications
folders and common Orca CLI locations. A failed Orca read never substitutes
old producer files.

## Standalone use without the Orca CLI

When no Orca executable is installed, FreeDesk can still read local
weekly quota files. These optional legacy helpers are only for that case.
Existing jobs from 0.3.1 can be unloaded if Orca now supplies the data.
For each job you previously installed, use
`launchctl bootout "gui/$(id -u)/dev.freedesk.producer.NAME-usage"`
with `NAME` set to `claude` or `codex`, then move its matching plist out
of `~/Library/LaunchAgents`. Restore the original status-line command
if you previously installed the Claude wrapper.

The producer requires Node.js 18 or later. Its modes use the installed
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
the generated plist without installing it. A failed bootstrap rolls back
the new plist so you can resolve the launchctl error and retry.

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
receives quota data. The status line has no quota fetch timestamp. An
unchanged percentage can refresh when that session's cumulative API time
increases. This indicates API activity. The first counter seen for a
session, an idle replay, or a missing weekly reading leaves the quota age
alone. A private local file tracks at most 128 session hashes and API
counters, expiring records after seven days.

Reset dates within five minutes of the stored date are treated as the
same window. A later reset beyond that range allows a drop in usage. If
the prior sample had no reset date, a lower value needs a date beyond the
prior sample's seven-day horizon. If Claude confirms a reset while its
reported date stays the same, pause forwarding from older sessions and
move `claude.json` aside. The next reading from the current session
repopulates the gauge.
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

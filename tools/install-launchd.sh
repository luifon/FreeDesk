#!/usr/bin/env bash
# Install or reinstall the launchd job that starts FreeDesk at login.
#
# 1. Writes ~/Library/LaunchAgents/dev.freedesk.app.plist from
#    launchd/dev.freedesk.app.plist.example, with the placeholders replaced.
# 2. Unloads the job if it is loaded, loads it again, and waits until FreeDesk
#    runs. A job that does not start stops the script with an error.
# 3. Only after FreeDesk runs: unloads the job of the earlier app name
#    (dev.notchwidget.app) and moves its plist to the Trash, if they exist.
#
# Usage: tools/install-launchd.sh [path to FreeDesk.app]
#        (default: app/FreeDesk.app in this repo; build it with
#        app/tools/build-app.sh first)
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="dev.freedesk.app"
LEGACY_LABEL="dev.notchwidget.app"
DOMAIN="gui/$(id -u)"
AGENTS="$HOME/Library/LaunchAgents"
TEMPLATE="$REPO/launchd/$LABEL.plist.example"
TARGET="$AGENTS/$LABEL.plist"

APP="${1:-$REPO/app/FreeDesk.app}"
APP="$(cd "$APP" && pwd)"   # absolute path, no trailing slash
if [ ! -x "$APP/Contents/MacOS/FreeDesk" ]; then
  echo "error: $APP/Contents/MacOS/FreeDesk not found. Run app/tools/build-app.sh first." >&2
  exit 1
fi

# Escape the characters that sed treats as special in a replacement.
sed_escape() { printf '%s' "$1" | sed -e 's/[\\|&]/\\&/g'; }

mkdir -p "$AGENTS" "$HOME/Library/Logs/FreeDesk"
STAGED="$(mktemp "$AGENTS/.$LABEL.XXXXXX")"
trap 'rm -f "$STAGED"' EXIT
sed -e "s|__FREEDESK_APP__|$(sed_escape "$APP")|g" \
    -e "s|__USER_HOME__|$(sed_escape "$HOME")|g" \
    "$TEMPLATE" > "$STAGED"
if grep -q '__[A-Z_]*__' "$STAGED"; then
  echo "error: a placeholder was not replaced in $STAGED" >&2
  exit 1
fi
plutil -lint "$STAGED" >/dev/null

is_loaded() { launchctl print "$DOMAIN/$1" >/dev/null 2>&1; }

# bootout returns before launchd has removed the job; a bootstrap during that
# time fails with "Input/output error". Wait until the job is gone.
unload() {
  local label="$1"
  is_loaded "$label" || return 0
  launchctl bootout "$DOMAIN/$label" 2>/dev/null || true
  for _ in $(seq 1 50); do
    is_loaded "$label" || return 0
    sleep 0.1
  done
  echo "error: launchd did not unload $label within 5 seconds" >&2
  exit 1
}

job_pid() {
  launchctl print "$DOMAIN/$LABEL" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'
}

unload "$LABEL"
mv "$STAGED" "$TARGET"
trap - EXIT
launchctl bootstrap "$DOMAIN" "$TARGET"

PID=""
for _ in $(seq 1 100); do
  PID="$(job_pid)"
  [ -n "$PID" ] && break
  sleep 0.1
done
if [ -z "$PID" ]; then
  echo "error: $LABEL is loaded but FreeDesk is not running after 10 seconds." >&2
  echo "       See ~/Library/Logs/FreeDesk/freedesk.log and: launchctl print $DOMAIN/$LABEL" >&2
  exit 1
fi
# A process that exits at once would still show a pid for a moment.
sleep 2
if [ "$(job_pid)" != "$PID" ]; then
  echo "error: FreeDesk (pid $PID) did not stay running. See ~/Library/Logs/FreeDesk/freedesk.log" >&2
  exit 1
fi
echo "$LABEL running (pid $PID) from $APP"

# The job of the earlier app name, removed only now that FreeDesk runs.
LEGACY_PLIST="$AGENTS/$LEGACY_LABEL.plist"
if is_loaded "$LEGACY_LABEL"; then
  unload "$LEGACY_LABEL"
  echo "unloaded $LEGACY_LABEL"
fi
if [ -f "$LEGACY_PLIST" ]; then
  TRASHED="$HOME/.Trash/$LEGACY_LABEL.plist"
  [ -e "$TRASHED" ] && TRASHED="$HOME/.Trash/$LEGACY_LABEL $(date +%Y-%m-%d-%H%M%S).plist"
  mv "$LEGACY_PLIST" "$TRASHED"
  echo "moved $LEGACY_PLIST to the Trash"
fi

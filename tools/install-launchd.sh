#!/usr/bin/env bash
# Install or reinstall the launchd job that starts FreeDesk at login.
#
# Steps:
# 1. Writes the job plist from launchd/dev.freedesk.app.plist.example. The
#    values are set with plutil, which writes valid XML for any path (for
#    example a folder named "Tools & Widgets").
# 2. Keeps a copy of the installed FreeDesk plist, if there is one.
# 3. Stops the earlier notch app, so two notch panels never run at once and
#    two apps never write the news outboxes at the same time: unloads the job
#    dev.notchwidget.app and stops every other running NotchWidget.app copy
#    (for example the fallback copy or one started by hand).
# 4. Loads the new FreeDesk job and waits until FreeDesk runs and stays
#    running for a few seconds.
# 5. On failure in step 4: unloads the new job, restores the previous
#    FreeDesk plist and job (or removes the new plist when there was none),
#    loads dev.notchwidget.app again if step 3 unloaded it, starts again each
#    NotchWidget.app that step 3 stopped, and exits with an error.
# 6. On success: deletes the copy from step 2 and moves the plist of
#    dev.notchwidget.app to the Trash.
#
# Usage: tools/install-launchd.sh [path to FreeDesk.app]
#        (default: app/FreeDesk.app in this repo; build it with
#        app/tools/build-app.sh first)
#
# Environment (for tests with a separate label; the defaults are the real jobs):
#   FREEDESK_LAUNCHD_LABEL   job label (default dev.freedesk.app)
#   FREEDESK_LEGACY_LABEL    label of the earlier app's job (default dev.notchwidget.app)
#   FREEDESK_LEGACY_PROCESS  extended regex for the executable path of the
#                            earlier app (default: any NotchWidget.app copy)
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="${FREEDESK_LAUNCHD_LABEL:-dev.freedesk.app}"
LEGACY_LABEL="${FREEDESK_LEGACY_LABEL:-dev.notchwidget.app}"
LEGACY_PROCESS="${FREEDESK_LEGACY_PROCESS:-/NotchWidget\.app/Contents/MacOS/NotchWidget$}"
DOMAIN="gui/$(id -u)"
AGENTS="$HOME/Library/LaunchAgents"
TEMPLATE="$REPO/launchd/dev.freedesk.app.plist.example"
TARGET="$AGENTS/$LABEL.plist"
LEGACY_PLIST="$AGENTS/$LEGACY_LABEL.plist"
LOG_DIR="$HOME/Library/Logs/FreeDesk"
READY_SECONDS=3

APP="${1:-$REPO/app/FreeDesk.app}"
APP="$(cd "$APP" && pwd)"   # absolute path, no trailing slash
BIN="$APP/Contents/MacOS/FreeDesk"
if [ ! -x "$BIN" ]; then
  echo "error: $BIN not found. Run app/tools/build-app.sh first." >&2
  exit 1
fi

mkdir -p "$AGENTS" "$LOG_DIR"
STAGED="$(mktemp "$AGENTS/.$LABEL.new.XXXXXX")"
BACKUP=""
cleanup() { rm -f "$STAGED"; [ -n "$BACKUP" ] && rm -f "$BACKUP"; return 0; }
trap cleanup EXIT

# 1. Write the plist. The conversion drops the template's comment, which
# names the placeholders.
plutil -convert xml1 -o "$STAGED" "$TEMPLATE"
plutil -replace Label -string "$LABEL" "$STAGED"
# "-replace ProgramArguments.0" would insert a second element, so the array
# is replaced by an empty one first.
plutil -replace ProgramArguments -array "$STAGED"
plutil -insert ProgramArguments.0 -string "$BIN" "$STAGED"
plutil -replace StandardErrorPath -string "$LOG_DIR/freedesk.log" "$STAGED"
plutil -lint "$STAGED" >/dev/null
if grep -q '__[A-Z_]*__' "$STAGED"; then
  echo "error: a placeholder was not replaced in $STAGED" >&2
  exit 1
fi
if [ "$(plutil -extract ProgramArguments.0 raw "$STAGED")" != "$BIN" ] \
   || plutil -extract ProgramArguments.1 raw "$STAGED" >/dev/null 2>&1; then
  echo "error: the program path in $STAGED does not match $BIN" >&2
  exit 1
fi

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
  return 1
}

job_pid() {
  launchctl print "$DOMAIN/$1" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { print $3; exit }'
}

# Waits until the job has a process, then checks that the same process still
# runs after READY_SECONDS. A process that exits or crashes at start has no
# pid or a new pid by then (launchd restarts a crashed job).
wait_until_running() {
  local label="$1" pid=""
  for _ in $(seq 1 100); do
    pid="$(job_pid "$label")"
    [ -n "$pid" ] && break
    sleep 0.1
  done
  [ -n "$pid" ] || return 1
  sleep "$READY_SECONDS"
  [ "$(job_pid "$label")" = "$pid" ] || return 1
  echo "$pid"
}

# Executable paths of running copies of the earlier app.
legacy_processes() {
  ps -axo pid=,comm= | while read -r pid exe; do
    [[ "$exe" =~ $LEGACY_PROCESS ]] && printf '%s\t%s\n' "$pid" "$exe"
  done
  return 0
}

# 2. Keep the installed FreeDesk plist.
if [ -f "$TARGET" ]; then
  BACKUP="$(mktemp "$AGENTS/.$LABEL.previous.XXXXXX")"
  cp "$TARGET" "$BACKUP"
fi

# 3. Stop the earlier app.
LEGACY_UNLOADED=no
if is_loaded "$LEGACY_LABEL"; then
  unload "$LEGACY_LABEL"
  LEGACY_UNLOADED=yes
  echo "unloaded $LEGACY_LABEL"
fi
STOPPED_BUNDLES=()
while IFS=$'\t' read -r pid exe; do
  [ -n "$pid" ] || continue
  kill -TERM "$pid" 2>/dev/null || continue
  for _ in $(seq 1 50); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
  STOPPED_BUNDLES+=("${exe%/Contents/MacOS/*}")
  echo "stopped $exe (pid $pid)"
done < <(legacy_processes)

restore_and_exit() {
  echo "error: $1" >&2
  unload "$LABEL" || true
  if [ -n "$BACKUP" ]; then
    mv "$BACKUP" "$TARGET"
    BACKUP=""
    if launchctl bootstrap "$DOMAIN" "$TARGET" && wait_until_running "$LABEL" >/dev/null; then
      echo "restored the previous $LABEL job" >&2
    else
      echo "error: the previous $LABEL job did not start again either" >&2
    fi
  else
    rm -f "$TARGET"
    echo "removed the new $LABEL plist" >&2
  fi
  if [ "$LEGACY_UNLOADED" = yes ] && [ -f "$LEGACY_PLIST" ]; then
    launchctl bootstrap "$DOMAIN" "$LEGACY_PLIST" && echo "loaded $LEGACY_LABEL again" >&2
  fi
  for bundle in ${STOPPED_BUNDLES[@]+"${STOPPED_BUNDLES[@]}"}; do
    open "$bundle" && echo "started $bundle again" >&2
  done
  echo "       See $LOG_DIR/freedesk.log and: launchctl print $DOMAIN/$LABEL" >&2
  exit 1
}

# 4. Load the new job.
unload "$LABEL" || restore_and_exit "could not unload the running $LABEL job"
mv "$STAGED" "$TARGET"
launchctl bootstrap "$DOMAIN" "$TARGET" || restore_and_exit "launchctl bootstrap failed for $TARGET"
PID="$(wait_until_running "$LABEL")" \
  || restore_and_exit "FreeDesk from $APP did not start or did not stay running"
echo "$LABEL running (pid $PID) from $APP"

# 6. Success.
if [ -n "$BACKUP" ]; then rm -f "$BACKUP"; BACKUP=""; fi
if [ -f "$LEGACY_PLIST" ]; then
  TRASHED="$HOME/.Trash/$LEGACY_LABEL.plist"
  [ -e "$TRASHED" ] && TRASHED="$HOME/.Trash/$LEGACY_LABEL $(date +%Y-%m-%d-%H%M%S).plist"
  mv "$LEGACY_PLIST" "$TRASHED"
  echo "moved $LEGACY_PLIST to the Trash"
fi

#!/usr/bin/env bash
# Tests of the restore steps in tools/freedesk-off, on test preference
# domains (dev.freedesk.test.*) and a temporary support folder. Nothing of
# the real com.apple.dock or com.apple.screencapture settings is read or
# changed, and no process is restarted.
#
#   tools/test-freedesk-off.sh        exit 0 when every case passes
set -uo pipefail
cd "$(dirname "$0")"
OFF="$PWD/freedesk-off"
SUPPORT="$(mktemp -d -t freedesk-off-test)"
SHOT=dev.freedesk.test.screencapture
DOCK=dev.freedesk.test.dock
FAILS=0
trap 'defaults delete "$SHOT" >/dev/null 2>&1; defaults delete "$DOCK" >/dev/null 2>&1; rm -rf "$SUPPORT"' EXIT

shot() { FREEDESK_SUPPORT_DIR="$SUPPORT" FREEDESK_SCREENCAPTURE_DOMAIN="$SHOT" bash "$OFF" --restore-screencapture-locked >/dev/null 2>&1; }
dock() { FREEDESK_SUPPORT_DIR="$SUPPORT" FREEDESK_DOCK_DOMAIN="$DOCK" bash "$OFF" --restore-locked >/dev/null 2>&1; }
seed() {
  defaults delete "$SHOT" >/dev/null 2>&1
  defaults write "$SHOT" location-screenshot /freedesk/folder
  defaults write "$SHOT" location /freedesk/folder
  defaults write "$SHOT" show-thumbnail -bool false
}
check() { # name, condition result (0 = pass)
  if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; FAILS=$((FAILS + 1)); fi
}
backup() { printf '%s' "$1" > "$SUPPORT/screencapture-backup.json"; }
unchanged() { [ "$(defaults read "$SHOT" location-screenshot)" = /freedesk/folder ] && [ -f "$SUPPORT/screencapture-backup.json" ]; }

seed; backup '{"format":2,"entries":[{"key":"location-screenshot","present":"invalid","type":"string","value":"/custom"},{"key":"location","present":false},{"key":"show-thumbnail","present":false}]}'
shot; rc=$?; [ $rc = 4 ] && unchanged; check "present that is not a boolean: refused, nothing written, backup kept" $?

seed; backup '{"format":2,"entries":[{"key":"location-screenshot","present":"true","type":"string","value":"/custom"},{"key":"location","present":false},{"key":"show-thumbnail","present":false}]}'
shot; rc=$?; [ $rc = 4 ] && unchanged; check "present as the text \"true\": refused" $?

seed; backup '{"format":2,"entries":[{"key":"location-screenshot","present":false},{"key":"location","present":false},{"key":"show-thumbnail","present":true,"type":"bool","value":"yes"}]}'
shot; rc=$?; [ $rc = 4 ] && unchanged; check "value type differs from the declared type: refused" $?

seed; backup '{"format":2,"entries":[{"key":"location-screenshot","present":false,"value":"/x"},{"key":"location","present":false},{"key":"show-thumbnail","present":false}]}'
shot; rc=$?; [ $rc = 4 ] && unchanged; check "a value for a key that was not set: refused" $?

seed; backup '{"format":2,"entries":[{"key":"location","present":false},{"key":"show-thumbnail","present":false}]}'
shot; rc=$?; [ $rc = 4 ] && unchanged; check "a saved key is missing: refused" $?

seed; backup 'not json'
shot; rc=$?; [ $rc = 4 ] && unchanged; check "not JSON: refused" $?

seed; backup '{"format":2,"entries":[{"key":"location-screenshot","present":true,"type":"string","value":"/tmp/Shots dir\n"},{"key":"location","present":false},{"key":"show-thumbnail","present":true,"type":"bool","value":true}]}'
shot; rc=$?
v="$(defaults read "$SHOT" location-screenshot; printf x)"; v="${v%x}"
[ $rc = 0 ] && [ "$v" = $'/tmp/Shots dir\n\n' ] && ! defaults read "$SHOT" location >/dev/null 2>&1 \
  && [ "$(defaults read-type "$SHOT" show-thumbnail)" = "Type is boolean" ] && [ "$(defaults read "$SHOT" show-thumbnail)" = 1 ] \
  && [ ! -e "$SUPPORT/screencapture-backup.json" ]
check "valid backup: exact string (trailing newline kept), absent key deleted, bool type, backup deleted" $?

rm -f "$SUPPORT/screencapture-backup.json"; shot; check "no backup: nothing to do" $?

defaults write "$DOCK" autohide -bool true; defaults write "$DOCK" autohide-delay -float 1000
printf '%s' '{"format":2,"entries":[{"key":"autohide","present":false},{"key":"autohide-delay","present":true,"type":"float","value":0.5},{"key":"autohide-time-modifier","present":true,"type":"float","value":1}]}' > "$SUPPORT/macos-dock-backup.json"
dock; rc=$?
[ $rc = 0 ] && ! defaults read "$DOCK" autohide >/dev/null 2>&1 && [ "$(defaults read "$DOCK" autohide-delay)" = 0.5 ]
check "macOS Dock backup format 2 (test domain)" $?

defaults write "$DOCK" autohide -bool true
printf '%s' '{"format":1,"entries":[{"key":"autohide","value":{"bool":{"_0":false}}},{"key":"autohide-delay"},{"key":"autohide-time-modifier"}]}' > "$SUPPORT/macos-dock-backup.json"
dock; rc=$?
[ $rc = 0 ] && [ "$(defaults read "$DOCK" autohide)" = 0 ] && ! defaults read "$DOCK" autohide-delay >/dev/null 2>&1
check "macOS Dock backup format 1 (test domain)" $?

[ "$FAILS" = 0 ] && echo "all freedesk-off restore cases pass" || echo "$FAILS case(s) failed"
exit $(( FAILS > 0 ))

#!/usr/bin/env bash
# Build the release binary and wrap it in a minimal FreeDesk.app bundle, so
# macOS shows and remembers the permission prompts (EventKit needs a bundle with
# a usage-description string; a bare binary is denied without a prompt). Signed
# with a stable identity so the privacy (TCC) grants survive rebuilds.
#
# The installed FreeDesk.app is replaced only by a bundle that was built,
# signed and verified completely. The new bundle is assembled as
# FreeDesk.staging.app next to it; any failure before the replacement leaves
# FreeDesk.app as it was. The replacement renames the old bundle to
# FreeDesk.previous.app, renames the new one into place, and renames the old
# one back if that fails.
#
# Environment:
#   FREEDESK_SWIFT               swift executable to build with (default: swift)
#   FREEDESK_BUNDLE_ID           bundle id (default below)
#   FREEDESK_CODESIGN_IDENTITY   signing identity name (default: search below)
set -euo pipefail
cd "$(dirname "$0")/.."   # -> app/
VERSION="${FREEDESK_VERSION:-0.3.4}"
[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || exit 2
export PATH="/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin:$PATH"

# Bundle id and signing identity. Both stay at the values the operator's macOS
# privacy grants (Accessibility, Screen Recording, Calendars) are recorded for:
# a new bundle id or certificate makes macOS ask for every grant again. The
# change to dev.freedesk.app and "FreeDesk Code Signing" is a separate step,
# done when the operator can grant the permissions again.
BUNDLE_ID="${FREEDESK_BUNDLE_ID:-com.notchwidget.dev}"

# Sign with a STABLE self-signed identity so the privacy grants key on the
# certificate, not the binary hash, and survive rebuilds. Order: an explicit
# override, then the identity the current grants use, then the identity that
# app/tools/codesign/create-identity.sh creates. With none of them the build stops
# before it changes anything: an ad-hoc signature would make macOS drop the
# grants on every rebuild.
resolve_identity() {
  if [ -n "${FREEDESK_CODESIGN_IDENTITY:-}" ]; then echo "$FREEDESK_CODESIGN_IDENTITY"; return; fi
  for cn in "Nucleus Code Signing" "FreeDesk Code Signing"; do
    if security find-identity -p codesigning | grep -qF "\"$cn\""; then echo "$cn"; return; fi
  done
}
IDENTITY="$(resolve_identity)"
if [ -z "$IDENTITY" ]; then
  echo "error: no code-signing identity found. Run app/tools/codesign/create-identity.sh once," >&2
  echo "       or set FREEDESK_CODESIGN_IDENTITY to the name of an existing identity." >&2
  exit 1
fi

"${FREEDESK_SWIFT:-swift}" build -c release --product FreeDesk
# Restores the macOS Dock settings when FreeDesk exits without doing it; it
# must be next to the FreeDesk executable.
"${FREEDESK_SWIFT:-swift}" build -c release --product FreeDeskDockGuard

APP="FreeDesk.app"
STAGE="FreeDesk.staging.app"
PREVIOUS="FreeDesk.previous.app"
rm -rf "$STAGE" "$PREVIOUS"
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/Contents/Frameworks"
ditto .build/release/Sparkle.framework "$STAGE/Contents/Frameworks/Sparkle.framework"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp .build/checkouts/Sparkle/LICENSE "$STAGE/Contents/Resources/Sparkle-LICENSE.txt"
cp .build/release/FreeDesk "$STAGE/Contents/MacOS/FreeDesk"
cp .build/release/FreeDeskDockGuard "$STAGE/Contents/MacOS/FreeDeskDockGuard"
# "Turn off FreeDesk…" runs the bundle's copy of freedesk-off.
# Ship the optional Agents installer with the signed release.
agents="$STAGE/Contents/Resources/agents"
mkdir -p "$agents"
install -m 0644 ../producers/agents/{freedesk-agents-emit.mjs,freedesk-producer-lock.mjs,dev.freedesk.producer.agents.plist.example,README.md} "$agents/"
install -m 0755 ../producers/agents/install.sh "$agents/"
install -m 0755 ../tools/freedesk-off "$STAGE/Contents/Resources/freedesk-off"
install -m 0755 ../tools/freedesk-on "$STAGE/Contents/Resources/freedesk-on"

# Bundle usage strings for Calendars, custom audio commands, and Spotify control.
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>FreeDesk</string>
  <key>CFBundleDisplayName</key><string>FreeDesk</string>
  <key>CFBundleExecutable</key><string>FreeDesk</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>SUFeedURL</key><string>https://github.com/luifon/FreeDesk/releases/latest/download/appcast.xml</string>
  <key>SUPublicEDKey</key><string>Fq31wg3iUjs+MXxj8Iafl3jPG0N5pr905koedmwacio=</string>
  <key>SURequireSignedFeed</key><true/>
  <key>SURequireFeedBundleIdentifier</key><true/>
  <key>SUVerifyUpdateBeforeExtraction</key><true/>
  <key>SUEnableAutomaticChecks</key><false/>
  <key>SUAutomaticallyUpdate</key><false/>
  <key>SUAllowsAutomaticUpdates</key><false/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSCalendarsUsageDescription</key>
  <string>FreeDesk shows your next meetings in the notch and the Dock.</string>
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>FreeDesk shows your next meetings in the notch and the Dock.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>A quick action you configure may use your microphone to record audio.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>FreeDesk controls Spotify playback from its Dock widget.</string>
</dict>
</plist>
PLIST
plutil -lint "$STAGE/Contents/Info.plist" >/dev/null

# The helper executable is signed on its own first, then the bundle.
codesign --force --sign "$IDENTITY" --identifier dev.freedesk.dockguard "$STAGE/Contents/MacOS/FreeDeskDockGuard"
codesign --force --sign "$IDENTITY" "$STAGE"
codesign --verify --deep --strict "$STAGE"

# A different designated requirement (bundle id or certificate) than the
# installed bundle means macOS will ask for every privacy grant again.
requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^designated => //p'; }
if [ -d "$APP" ]; then
  OLD_REQ="$(requirement "$APP")"
  NEW_REQ="$(requirement "$STAGE")"
  if [ "$OLD_REQ" != "$NEW_REQ" ]; then
    echo "warning: the signing requirement changed; macOS will ask for the privacy grants again." >&2
    echo "         before: ${OLD_REQ:-none}" >&2
    echo "         after:  $NEW_REQ" >&2
  fi
fi

# Replace the installed bundle. A running FreeDesk keeps its open executable
# through both renames.
if [ -e "$APP" ]; then
  mv "$APP" "$PREVIOUS"
fi
if ! mv "$STAGE" "$APP"; then
  [ -e "$PREVIOUS" ] && mv "$PREVIOUS" "$APP"
  echo "error: could not move the new bundle into place; the previous FreeDesk.app is restored." >&2
  exit 1
fi
rm -rf "$PREVIOUS"
trap - EXIT

echo "signed with: $IDENTITY (bundle id $BUNDLE_ID)"
echo "built $(pwd)/$APP"

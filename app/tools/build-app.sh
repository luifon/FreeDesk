#!/usr/bin/env bash
# Build the release binary and wrap it in a minimal FreeDesk.app bundle, so
# macOS shows and remembers the permission prompts (EventKit needs a bundle with
# a usage-description string; a bare binary is denied without a prompt). Signed
# with a stable identity so the privacy (TCC) grants survive rebuilds.
set -euo pipefail
cd "$(dirname "$0")/.."   # -> app/
export PATH="/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin:$PATH"

swift build -c release --product FreeDesk

# Bundle id and signing identity. Both stay at the values the operator's macOS
# privacy grants (Accessibility, Screen Recording, Calendars) are recorded for:
# a new bundle id or certificate makes macOS ask for every grant again. The
# change to dev.freedesk.app and "FreeDesk Code Signing" is a separate step,
# done when the operator can grant the permissions again.
BUNDLE_ID="${FREEDESK_BUNDLE_ID:-com.notchwidget.dev}"

APP="FreeDesk.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/FreeDesk "$APP/Contents/MacOS/FreeDesk"

# Every usage string the later parts need is written now, so the bundle keeps
# one shape: Calendars (meetings), Microphone (the dictation recorder runs as a
# child process of FreeDesk, so macOS attributes the microphone to FreeDesk),
# Apple Events (Spotify control). Accessibility and Screen Recording have no
# Info.plist string; the app asks for them at runtime.
cat > "$APP/Contents/Info.plist" <<PLIST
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
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSCalendarsUsageDescription</key>
  <string>FreeDesk shows your next meetings in the notch and the Dock.</string>
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>FreeDesk shows your next meetings in the notch and the Dock.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>FreeDesk records audio for dictation while you hold the dictation key.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>FreeDesk controls Spotify playback from its Dock widget.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# Sign with a STABLE self-signed identity so the privacy grants key on the
# certificate, not the binary hash, and survive rebuilds. Order: an explicit
# override, then the identity the current grants use, then the identity that
# tools/codesign/create-identity.sh creates. With none of them the build stops:
# an ad-hoc signature would make macOS drop the grants on every rebuild.
resolve_identity() {
  if [ -n "${FREEDESK_CODESIGN_IDENTITY:-}" ]; then echo "$FREEDESK_CODESIGN_IDENTITY"; return; fi
  for cn in "Nucleus Code Signing" "FreeDesk Code Signing"; do
    if security find-identity -p codesigning | grep -qF "\"$cn\""; then echo "$cn"; return; fi
  done
}
IDENTITY="$(resolve_identity)"
if [ -z "$IDENTITY" ]; then
  echo "error: no code-signing identity found. Run tools/codesign/create-identity.sh once," >&2
  echo "       or set FREEDESK_CODESIGN_IDENTITY to the name of an existing identity." >&2
  exit 1
fi
codesign --force --sign "$IDENTITY" "$APP"
echo "signed with: $IDENTITY (bundle id $BUNDLE_ID)"
echo "built $(pwd)/$APP"

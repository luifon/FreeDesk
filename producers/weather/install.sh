#!/bin/bash
# Builds the weather producer, installs it as ~/.local/bin/freedesk-weather and
# starts the launchd job dev.freedesk.producer.weather (every 20 minutes).
# The location is read from
# ~/Library/Application Support/FreeDesk/weather-config.json:
#   { "latitude": 52.52, "longitude": 13.41, "place": "Berlin" }
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
label="dev.freedesk.producer.weather"
plist="$HOME/Library/LaunchAgents/$label.plist"
config="$HOME/Library/Application Support/FreeDesk/weather-config.json"

if [[ ! -f "$config" ]]; then
    echo "No $config. Write it first, for example:" >&2
    echo '  { "latitude": 52.52, "longitude": 13.41, "place": "Berlin" }' >&2
    exit 1
fi

swift build -c release --package-path "$here"
mkdir -p "$HOME/.local/bin" "$HOME/Library/Logs/FreeDesk" "$HOME/Library/LaunchAgents"
install -m 0755 "$here/.build/release/freedesk-weather" "$HOME/.local/bin/freedesk-weather"

sed "s|__USER_HOME__|$HOME|g" "$here/$label.plist.example" > "$plist.tmp"
plutil -lint "$plist.tmp" >/dev/null
mv "$plist.tmp" "$plist"

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Installed $label; it runs now and every 20 minutes."
echo "Log: ~/Library/Logs/FreeDesk/producer-weather.log"

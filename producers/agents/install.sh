#!/bin/bash
# Installs the agents producer and starts its launchd job
# dev.freedesk.producer.agents (a poll of Orca every 10 seconds).
#
#   producers/agents/install.sh            install, or update an install made by this script
#   producers/agents/install.sh --replace  also replace a job of the same name that
#                                          runs another program
#
# Files:
#   ~/.local/share/freedesk/producers/agents/   the producer (copied from here)
#   ~/.local/bin/freedesk-agents                runs the producer with node; the
#                                               widget's actions call it
#   ~/Library/LaunchAgents/dev.freedesk.producer.agents.plist
# Needs Node.js 18 or later. Orca (orca.dev) can be installed before or after.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
label="dev.freedesk.producer.agents"
plist="$HOME/Library/LaunchAgents/$label.plist"
share="$HOME/.local/share/freedesk/producers/agents"
wrapper="$HOME/.local/bin/freedesk-agents"
replace=0
[[ "${1:-}" == "--replace" ]] && replace=1

node=""
for candidate in "$(command -v node 2>/dev/null || true)" /opt/homebrew/bin/node /usr/local/bin/node; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then node="$candidate"; break; fi
done
if [[ -z "$node" ]]; then
    echo "Node.js was not found. Install Node.js 18 or later (for example: brew install node), then run this again." >&2
    exit 1
fi
major="$("$node" -p 'process.versions.node.split(".")[0]')"
if (( major < 18 )); then
    echo "$node is Node.js $major; the producer needs 18 or later." >&2
    exit 1
fi

# A job of the same name that runs another program is kept unless --replace.
if [[ -f "$plist" ]] && ! grep -qF "$wrapper" "$plist"; then
    if (( replace == 0 )); then
        echo "$plist exists and runs another program:" >&2
        plutil -extract ProgramArguments json -o - "$plist" >&2 || true
        echo >&2
        echo "It is left unchanged. Run with --replace to install this producer in its place." >&2
        exit 1
    fi
    cp "$plist" "$plist.before-install"
    echo "Saved the earlier job as $plist.before-install"
fi

mkdir -p "$share" "$HOME/.local/bin" "$HOME/Library/Logs/FreeDesk" "$HOME/Library/LaunchAgents"
install -m 0644 "$here/freedesk-agents-emit.mjs" "$here/freedesk-producer-lock.mjs" "$share/"

printf '#!/bin/sh\n# Installed by FreeDesk producers/agents/install.sh\nexec "%s" "%s/freedesk-agents-emit.mjs" "$@"\n' "$node" "$share" > "$wrapper.tmp"
chmod 0755 "$wrapper.tmp"
mv "$wrapper.tmp" "$wrapper"

sed "s|__USER_HOME__|$HOME|g" "$here/$label.plist.example" > "$plist.tmp"
plutil -lint "$plist.tmp" >/dev/null
mv "$plist.tmp" "$plist"

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"

echo "Installed $label; it polls Orca every 10 seconds."
echo "Log: ~/Library/Logs/FreeDesk/dev.freedesk.producer.agents.log"
echo "Add the widget in FreeDesk: Settings > Widget gallery > Agents."

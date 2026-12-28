#!/bin/bash
set -euo pipefail

print_only=0
if [[ ${1:-} == --print-plist ]]; then
    print_only=1
    shift
fi
label=dev.freedesk.producer.codex-usage
if [[ ${1:-} == --orca-claude ]]; then
    label=dev.freedesk.producer.claude-usage
    shift
fi
if (( $# != 2 )); then
    printf '%s\n' 'Usage: install-codex.sh [--print-plist] /absolute/node /absolute/codex' >&2
    exit 64
fi
node=$1
cli=$2
for executable in "$node" "$cli"; do
    if [[ "$executable" != /* || ! -f "$executable" || ! -x "$executable" ]]; then
        printf 'Expected an absolute executable path: %s\n' "$executable" >&2
        exit 1
    fi
done
if ! "$node" -e 'process.exit(Number(process.versions.node.split(".")[0]) < 18 ? 1 : 0)'; then
    printf '%s\n' 'The usage producer needs Node.js 18 or later.' >&2
    exit 1
fi

here=$(cd "$(dirname "$0")" && pwd)
share="$HOME/.local/share/freedesk/producers/ai-usage"
log_dir="$HOME/Library/Logs/FreeDesk"
agent_dir="$HOME/Library/LaunchAgents"
plist="$agent_dir/$label.plist"
support=${FREEDESK_SUPPORT_DIR:-"$HOME/Library/Application Support/FreeDesk"}
if [[ "$support" != /* ]]; then
    printf '%s\n' 'FREEDESK_SUPPORT_DIR must be an absolute path.' >&2
    exit 1
fi

render_plist() {
    "$node" -e '
        const fs = require("node:fs");
        const [template, NODE, PRODUCER, CODEX, SCHEDULER_PATH, SUPPORT_DIR, ERROR_LOG] = process.argv.slice(1);
        const values = { NODE, PRODUCER, CLI: CODEX, CODEX, SCHEDULER_PATH, SUPPORT_DIR, ERROR_LOG };
        const entities = { "&": "&amp;", "<": "&lt;", ">": "&gt;" };
        process.stdout.write(fs.readFileSync(template, "utf8").replace(
            /__([A-Z_]+)__/g, (_, key) => values[key].replace(/[&<>]/g, char => entities[char])
        ));
    ' "$here/$label.plist.example" "$node" "$share/freedesk-ai-usage.mjs" "$cli" \
        "${node%/*}:${cli%/*}:/usr/bin:/bin:/usr/sbin:/sbin" "$support" "$log_dir/$label.log"
}

if (( print_only )); then
    render_plist
    exit
fi

domain="gui/$(id -u)"
if [[ -e "$plist" || -L "$plist" ]] || /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
    printf 'The job already exists. Unload it and set aside its plist before installing.\n' >&2
    exit 1
fi

umask 077
mkdir -p "$share" "$agent_dir" "$log_dir"
temp=$(mktemp "$agent_dir/.$label.XXXXXX")
trap 'rm -f "$temp"' EXIT
render_plist > "$temp"
/usr/bin/plutil -lint "$temp" >/dev/null
install -m 0644 "$here/freedesk-ai-usage.mjs" "$share/freedesk-ai-usage.mjs"
# A concurrent installer must not replace our plist between checks.
ln "$temp" "$plist"
if ! /bin/launchctl bootstrap "$domain" "$plist"; then
    # Only roll back the file this invocation linked into place.
    if [[ "$plist" -ef "$temp" ]]; then rm -f "$plist"; fi
    printf 'LaunchAgent bootstrap failed. Resolve the launchctl error and retry.\n' >&2
    exit 1
fi
printf 'Installed %s. Log: %s/%s.log\n' "$label" "$log_dir" "$label"

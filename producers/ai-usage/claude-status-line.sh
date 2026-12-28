#!/bin/bash
# Usage: claude-status-line.sh /absolute/node /absolute/producer.mjs original-command [args...]
set -u

if (( $# < 3 )); then
    printf '%s\n' 'Usage: claude-status-line.sh NODE PRODUCER ORIGINAL_COMMAND [ARGS...]' >&2
    exit 64
fi

node=$1
producer=$2
shift 2

# Command substitution strips newlines at EOF. A sentinel keeps them so the
# original command receives the same JSON stream, including its final newline.
input=$(/bin/cat && printf '.') || exit 1
input=${input%.}
if [[ -x "$node" && -r "$producer" ]]; then
    (printf '%s' "$input" | "$node" "$producer" claude) </dev/null >/dev/null 2>&1 &
fi
printf '%s' "$input" | "$@"

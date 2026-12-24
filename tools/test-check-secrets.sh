#!/usr/bin/env bash
# Tests the skill-name layer of tools/check-secrets.sh with synthetic skill
# folders in a temporary home folder. Usage: tools/test-check-secrets.sh
set -euo pipefail
cd "$(dirname "$0")/.."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
failed=0
n=0

# expect <pass|block> <skill name> <text> <case>
expect() {
  n=$((n + 1))
  local home="$TMP/home$n" got=pass out
  mkdir -p "$home/.claude/skills/$2"
  if ! out="$(printf '%s\n' "$3" | HOME="$home" tools/check-secrets.sh 2>&1)"; then
    got=error
    # Blocked for this name, not for another reason.
    if printf '%s\n' "$out" | grep -qF -- "- denylist/skill:$2"; then got=block; fi
  fi
  if [ "$got" = "$1" ]; then
    echo "ok   $4"
  else
    echo "FAIL $4: expected $1, got $got"
    failed=1
  fi
}

expect pass  needs-me        'the widget needs-me'            "the public widget id"
expect pass  needs-me        '"file": "needs-me.widget.json"' "the public widget id in a file name"
expect pass  test-skill      'uses test-skill'                "the generic marker"
expect block sample-private  'run sample-private now'         "an unrelated skill name"
expect block needs           'it needs a value'               "the first part of an allowed name"
expect block me              'tell me'                        "the last part of an allowed name"
expect block skill           'one skill'                      "a part of the generic marker"
expect block needs-me-sample 'open needs-me-sample'           "a longer name that starts with an allowed name"
expect block my-needs-me     'open my-needs-me'               "a longer name that ends with an allowed name"

[ "$failed" = 0 ] && echo "all $n cases pass"
exit "$failed"

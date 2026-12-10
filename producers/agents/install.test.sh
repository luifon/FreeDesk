#!/bin/bash
# Tests for install.sh. Run: bash producers/agents/install.test.sh
# Every case runs with HOME set to a new temporary folder and a fake
# launchctl in PATH, so nothing outside that folder is read or changed.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
label="dev.freedesk.producer.agents"
failures=0

fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
pass() { echo "ok: $1"; }

# new_home: prints a new temporary home with a fake launchctl.
new_home() {
    local h
    h="$(mktemp -d "${TMPDIR:-/tmp}/fd-agents-install-test.XXXXXX")"
    mkdir -p "$h/fakebin" "$h/Library/LaunchAgents" "$h/.local/bin"
    printf '#!/bin/sh\necho "$@" >> "%s/launchctl.log"\n' "$h" > "$h/fakebin/launchctl"
    chmod 0755 "$h/fakebin/launchctl"
    echo "$h"
}

run_install() { # home, args...
    local h="$1"; shift
    HOME="$h" PATH="$h/fakebin:$PATH" bash "$here/install.sh" "$@" >"$h/out.log" 2>&1
}

write_plist() { # home, program arguments...
    local h="$1"; shift
    local p="$h/Library/LaunchAgents/$label.plist"
    plutil -create xml1 "$p"
    plutil -insert Label -string "$label" "$p"
    plutil -insert ProgramArguments -array "$p"
    local i=0
    for a in "$@"; do plutil -insert "ProgramArguments.$i" -string "$a" "$p"; i=$((i + 1)); done
}

# 1. A job that runs another program whose path starts with the wrapper's
#    path (~/.local/bin/freedesk-agents-emit.mjs) is left alone.
h="$(new_home)"
write_plist "$h" /usr/local/bin/node "$h/.local/bin/freedesk-agents-emit.mjs" watch
before="$(cat "$h/Library/LaunchAgents/$label.plist")"
if run_install "$h"; then fail "1: install.sh succeeded over another job"; else pass "1: refused without --replace"; fi
[[ "$(cat "$h/Library/LaunchAgents/$label.plist")" == "$before" ]] && pass "1: job unchanged" || fail "1: job changed"
[[ ! -e "$h/launchctl.log" ]] && pass "1: launchctl not called" || fail "1: launchctl was called"
[[ ! -e "$h/.local/bin/freedesk-agents" ]] && pass "1: no wrapper written" || fail "1: wrapper written"

# 2. --replace backs the job up first, then installs.
if run_install "$h" --replace; then pass "2: --replace installs"; else fail "2: --replace failed: $(cat "$h/out.log")"; fi
[[ "$(cat "$h/Library/LaunchAgents/$label.plist.before-install" 2>/dev/null)" == "$before" ]] \
    && pass "2: backup has the earlier job" || fail "2: no backup of the earlier job"
first="$(plutil -extract ProgramArguments.0 raw -o - "$h/Library/LaunchAgents/$label.plist")"
[[ "$first" == "$h/.local/bin/freedesk-agents" ]] && pass "2: job runs the wrapper" || fail "2: job runs $first"

# 3. A job installed by install.sh is updated without --replace.
if run_install "$h"; then pass "3: reinstall over its own job"; else fail "3: reinstall refused: $(cat "$h/out.log")"; fi

# 4. Another file at the wrapper's path is left alone.
h="$(new_home)"
printf '#!/bin/sh\necho mine\n' > "$h/.local/bin/freedesk-agents"
if run_install "$h"; then fail "4: install.sh replaced another freedesk-agents"; else pass "4: refused"; fi
grep -q "echo mine" "$h/.local/bin/freedesk-agents" && pass "4: file unchanged" || fail "4: file changed"

if (( failures > 0 )); then echo "$failures failure(s)"; exit 1; fi
echo "all passed"

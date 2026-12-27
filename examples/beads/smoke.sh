#!/usr/bin/env bash
# The beads recipe's own checks, run in-cage by `rc test` (run-recipe-smokes.sh).
#
# First the install: bd is the root-owned wrapper, nothing shadows it, and it blocks
# `bd dolt start` in server mode only. Then, when the project has a .beads/: this bd
# opens it, and a create/list/update/close roundtrip works against a tmpdir copy (no
# `bd init` — it would pollute or conflict with the mounted store). The roundtrip
# catches CLI flag renames, stdout changes and schema migrations (rip-cage-9jz).
# Note: no `pipefail` — `grep -q` exits early on match, which SIGPIPEs the
# upstream `bd` process; pipefail would then surface bd's SIGPIPE exit and
# invert the test's success/failure condition.
set -eu
PASS=0
FAIL=0
TOTAL=0

check() {
    local name="$1" result="$2" detail="${3:-}"
    TOTAL=$((TOTAL + 1))
    if [[ "$result" == "pass" ]]; then
        echo "PASS  [$TOTAL] $name${detail:+ — $detail}"
        PASS=$((PASS + 1))
    else
        echo "FAIL  [$TOTAL] $name${detail:+ — $detail}"
        FAIL=$((FAIL + 1))
    fi
}

echo "=== beads recipe: install ==="
echo ""

for f in /usr/local/bin/bd /usr/local/bin/bd-real /etc/claude-code/managed-settings.d/40-beads.json; do
    if [[ -f "$f" && ! -w "$f" && "$(stat -c '%U' "$f")" == root ]]; then
        check "$f is root-owned and not agent-writable" "pass"
    else
        check "$f is root-owned and not agent-writable" "fail" "$(stat -c '%U:%G %a' "$f" 2>&1 || true)"
    fi
done

# The agent's shell puts ~/.local/bin and ~/go/bin ahead of /usr/local/bin.
bd_path=$(PATH="$HOME/.local/bin:$HOME/go/bin:$PATH" command -v bd || true)
if [[ "$bd_path" == /usr/local/bin/bd && "$(head -c 2 /usr/local/bin/bd)" == '#!' ]]; then
    check "bd runs the wrapper" "pass"
else
    check "bd runs the wrapper" "fail" "bd is '${bd_path:-nothing}'"
fi

if out=$(bd --version 2>&1); then check "bd answers" "pass" "$out"; else check "bd answers" "fail" "$out"; fi
# Delete this line if you deleted the Dolt lines from the snippet.
if out=$(dolt version 2>&1); then check "dolt answers" "pass" "$(head -1 <<<"$out")"; else check "dolt answers" "fail" "$out"; fi

# ADR-007 D2: `bd dolt start` is blocked in server mode, a global flag does not get
# past the block, and `bd dolt stop` stays allowed.
out=$(BEADS_DOLT_SERVER_MODE=1 /usr/local/bin/bd dolt start 2>&1 || true)
if grep -q "BLOCKED" <<<"$out"; then check "bd dolt start is blocked in server mode" "pass"; else check "bd dolt start is blocked in server mode" "fail" "$out"; fi
out=$(BEADS_DOLT_SERVER_MODE=1 /usr/local/bin/bd --verbose dolt start 2>&1 || true)
if grep -q "BLOCKED" <<<"$out"; then check "bd --verbose dolt start is blocked too" "pass"; else check "bd --verbose dolt start is blocked too" "fail" "$out"; fi
out=$(BEADS_DOLT_SERVER_MODE=1 /usr/local/bin/bd dolt stop 2>&1 || true)
if grep -q "BLOCKED" <<<"$out"; then check "bd dolt stop is not blocked" "fail" "$out"; else check "bd dolt stop is not blocked" "pass"; fi

if [[ ! -d /workspace/.beads ]]; then
    echo "SKIP: /workspace/.beads not present (no store to open)"
    echo "=== beads recipe: $PASS passed, $FAIL failed (of $TOTAL) ==="
    [[ "$FAIL" -eq 0 ]] || exit 1
    exit 0
fi

echo ""
echo "=== beads recipe: the project's store ==="
echo ""

# `bd status`, not `bd ready`: only status runs the query that shows a store written by
# a bd release this one cannot read (rip-cage-aq70).
if out=$(cd /workspace && bd status 2>&1); then
    check "bd status opens the project's store" "pass"
else
    check "bd status opens the project's store" "fail" "$(head -1 <<<"$out")"
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
cp -r /workspace/.beads "$tmpdir/.beads"
cd "$tmpdir"

sentinel="rc-roundtrip-$(date +%s)-$$"

# 1. bd create returns an ID
create_out=$(bd create --title="$sentinel" --description="harness roundtrip probe" --type=task --priority=3 2>&1 || true)
# bd prints "✓ Created issue: <prefix>-<id> — <title>"; pull the ID after that marker.
issue_id=$(echo "$create_out" | sed -n 's/.*Created issue: \([A-Za-z0-9-]*\).*/\1/p' | head -1)
if [[ -n "$issue_id" ]]; then
    check "bd create returns issue id" "pass" "$issue_id"
else
    check "bd create returns issue id" "fail" "$create_out"
    echo "=== beads recipe: $PASS passed, $FAIL failed (of $TOTAL) ==="
    exit 1
fi

# 2. bd list shows the new issue ID
if grep -qF "$issue_id" <<<"$(bd list 2>&1)"; then
    check "bd list shows new issue" "pass"
else
    check "bd list shows new issue" "fail" "issue id '$issue_id' not found in bd list"
fi

# 3. bd update --claim succeeds
if bd update "$issue_id" --claim >/dev/null 2>&1; then
    check "bd update --claim succeeds" "pass"
else
    check "bd update --claim succeeds" "fail"
fi

# 4. bd show reflects in_progress status (matches 'in_progress' text or ◐ symbol)
show_out=$(bd show "$issue_id" 2>&1 || true)
if grep -qiE 'in[_ -]?progress' <<<"$show_out"; then
    check "bd show reflects in_progress" "pass"
else
    check "bd show reflects in_progress" "fail" "status line: $(echo "$show_out" | head -1)"
fi

# 5. bd close succeeds
if bd close "$issue_id" >/dev/null 2>&1; then
    check "bd close succeeds" "pass"
else
    check "bd close succeeds" "fail"
fi

# 6. bd show reflects closed status (bd list --status=closed has a display
#    --limit default that can hide recently-closed issues in large DBs).
if grep -qE 'CLOSED|closed' <<<"$(bd show "$issue_id" 2>&1)"; then
    check "bd show reflects closed" "pass"
else
    check "bd show reflects closed" "fail" "'$issue_id' status not CLOSED"
fi

echo ""
echo "=== beads recipe: $PASS passed, $FAIL failed (of $TOTAL) ==="
[[ "$FAIL" -eq 0 ]] || exit 1

#!/usr/bin/env bash
# tests/test-claude-wrapper-seed-warning-once.sh -- HOST-ONLY test for the claude
# recipe's "no .claude.json.seed" warning (rip-cage-n7kw.11.2, ruling (a) condition 3):
# it fires once per cage boot, not on every claude launch. A whole-~/.claude mount
# with no seed in it is a legitimate shape, and a warning on each launch is noise.
#
# Method mirrors tests/test-claude-session-name.sh: the real wrapper copied to a
# tmp file with REAL_CLAUDE sed-patched to a stub, scratch HOME, and the boot id
# given through the RC_P1P_BOOT_ID test hook (the wrapper reads
# /proc/sys/kernel/random/boot_id otherwise).
#
# Cases:
#   W1  no seed, first launch of a boot -> the warning, and claude still runs
#   W2  no seed, second launch in the same boot -> no warning, claude runs
#   W3  no seed, a new boot -> the warning again
#   W4  a seed present -> no warning
#   W5  the marker cannot be written -> the warning still fires, claude runs

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER="${RC_WRAPPER_UNDER_TEST:-${SCRIPT_DIR}/../examples/claude/claude-session-wrapper.sh}"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1${2:+ -- $2}"; }

echo "=== test-claude-wrapper-seed-warning-once.sh ==="

WORK=$(mktemp -d "${TMPDIR:-/tmp}/rc-seedwarn-XXXXXX")
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub-claude"
RAN="$WORK/ran"
printf '#!/usr/bin/env bash\n: > "%s"\n' "$RAN" > "$STUB"
chmod +x "$STUB"
W="$WORK/wrapper.sh"
cp "$WRAPPER" "$W"
sed -i.bak "s#^REAL_CLAUDE=.*#REAL_CLAUDE=${STUB}#" "$W"
chmod +x "$W"

WARN='no ~/.claude/.claude.json.seed found'

# run_wrapper HOME BOOT_ID: prints the wrapper's stderr; leaves $RAN when claude ran.
run_wrapper() {
  rm -f "$RAN"
  # shellcheck disable=SC2069  # deliberate: stderr to the caller, stdout dropped
  env -i PATH="$PATH" HOME="$1" RC_P1P_BOOT_ID="$2" "$W" --version 2>&1 >/dev/null
}

H="$WORK/h1"; mkdir -p "$H/.claude"
out=$(run_wrapper "$H" boot-a)
if grep -qF "$WARN" <<<"$out" && [ -e "$RAN" ]; then pass "W1 no seed, first launch: warns and runs claude"
else fail "W1 first launch" "out=$out ran=$([ -e "$RAN" ] && echo yes || echo no)"; fi

out=$(run_wrapper "$H" boot-a)
if ! grep -qF "$WARN" <<<"$out" && [ -e "$RAN" ]; then pass "W2 same boot, second launch: no warning, claude runs"
else fail "W2 second launch warned again or did not run" "$out"; fi

out=$(run_wrapper "$H" boot-b)
if grep -qF "$WARN" <<<"$out"; then pass "W3 a new boot warns again"
else fail "W3 new boot did not warn" "$out"; fi

H2="$WORK/h2"; mkdir -p "$H2/.claude"
printf '{"hasCompletedOnboarding": true}\n' > "$H2/.claude/.claude.json.seed"
out=$(run_wrapper "$H2" boot-a)
if ! grep -qF "$WARN" <<<"$out"; then pass "W4 seed present: no warning"
else fail "W4 warned with a seed present" "$out"; fi

# W5: the sessions base exists but is read-only, so neither the session dir nor the
# marker can be written. The warning must still fire; the wrapper's own exit is
# not this test's concern (an unwritable sessions base fails the seeding anyway).
H3="$WORK/h3"; mkdir -p "$H3/.claude" "$H3/.claude-sessions/default"
printf '{}\n' > "$H3/.claude-sessions/default/.claude.json"
chmod a-w "$H3/.claude-sessions"
out=$(run_wrapper "$H3" boot-a)
if grep -qF "$WARN" <<<"$out" && [ -e "$RAN" ]; then pass "W5 unwritable marker: still warns, claude runs"
else fail "W5 unwritable marker" "out=$out ran=$([ -e "$RAN" ] && echo yes || echo no)"; fi

echo ""
echo "=== $((TOTAL - FAILURES)) passed, $FAILURES failed (of $TOTAL) ==="
[ "$FAILURES" -eq 0 ]

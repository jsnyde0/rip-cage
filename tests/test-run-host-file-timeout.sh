#!/usr/bin/env bash
# MANUAL-ONLY PROBE -- marker: manual-only-probe(run-host.sh). It runs the driver itself, so it is
# NOT wired into run-host.sh (a nested driver run contaminates the shared msb daemon); run it by hand.
# rip-cage-1as6.21: run-host.sh bounds every test file (RC_TEST_FILE_TIMEOUT seconds). A file that
# runs past the bound is killed with its whole process group (children included), ledgered
# FAIL|...|timeout (never SKIP), and the run continues to the next file and exits non-zero.
# Hermetic: a COPY of the driver runs two fixtures (a hang that leaves a child, then a PASS) under a
# 2-second bound; nothing else is run, no container or msb is touched.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

W="$(mktemp -d "${TMPDIR:-/tmp}/rh-timeout-probe.XXXXXX")"
trap 'pkill -f "sleep 3141[5]" 2>/dev/null; rm -rf "$W"' EXIT

printf '%s\n' '#!/usr/bin/env bash' 'echo "hang fixture start"' 'sleep 31415 &' 'sleep 31415' > "$W/test-rh-hang.sh"
printf '%s\n' '#!/usr/bin/env bash' 'echo "PASS: after fixture ran"' > "$W/test-rh-after.sh"

# Driver copy: resolve libs from the real tests dir; replace the test list with the two fixtures.
sed -e "s|^SCRIPT_DIR=.*|SCRIPT_DIR=\"$HERE\"|" -e '/^  run_test "[$]{SCRIPT_DIR}\//d' -e '/^  run_pytest /d' \
  -e "s|^_run_all_tests() {|_run_all_tests() {\n  run_test \"$W/test-rh-hang.sh\"\n  run_test \"$W/test-rh-after.sh\"|" \
  "$HERE/run-host.sh" > "$W/run-host.sh"

t0=$SECONDS
out=$(RC_TEST_FILE_TIMEOUT=2 timeout -k 5 60 bash "$W/run-host.sh" --host-only --ledger "$W/ledger" 2>&1); rc=$?
elapsed=$((SECONDS - t0))

if [[ "$rc" -eq 1 ]]; then pass "run exits 1"; else fail "exit was $rc, want 1"; fi
if [[ "$elapsed" -lt 30 ]]; then pass "driver returned in ${elapsed}s (bound 2s)"; else fail "driver took ${elapsed}s"; fi
if grep -q '^test-rh-hang.sh|FAIL|[0-9]*|timeout|' "$W/ledger"; then pass "hang ledgered FAIL|...|timeout"; else fail "no FAIL|timeout row: $(cat "$W/ledger" 2>/dev/null)"; fi
if grep -q '^test-rh-after.sh|PASS|' "$W/ledger"; then pass "run continued to the next file"; else fail "next file not run"; fi
if pgrep -f 'sleep 3141[5]' >/dev/null; then fail "child process survived the timeout"; else pass "no child survived"; fi
if [[ "$out" == *"FAILED: test-rh-hang.sh"* ]]; then pass "summary names the hung file"; else fail "summary lacks the hung file"; fi

echo "failures: $FAILURES"
[[ "$FAILURES" -eq 0 ]]

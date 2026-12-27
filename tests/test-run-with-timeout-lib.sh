#!/usr/bin/env bash
# tests/test-run-with-timeout-lib.sh -- run_with_timeout leaves no watchdog
# sleep behind (rip-cage-1u2c; the leak was fixed in rip-cage-34in.22).
#
# The race: a command that ends at once makes run_with_timeout TERM its
# watchdog before the watchdog has recorded its sleep's pid. Without the _stop
# flag that sleep outlives the call by the whole timeout and holds the suite's
# stdout open. 60 calls hit the window about 15 times on the old code.
#
#   R0  control: the count below sees a watchdog's sleep while it runs
#   R1  60 instant commands leave no sleep
#   R2  the timeout still fires: a slow command ends with RWT_EXIT=124
#   R3  a command's own exit code comes through
#
# Host-only, no cage, a few seconds.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# RC_RWT_LIB points at another copy of the lib, to show R1 going red on it.
# shellcheck source=tests/_run-with-timeout-lib.sh
source "${RC_RWT_LIB:-${SCRIPT_DIR}/_run-with-timeout-lib.sh}"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 -- $2"; FAILURES=$((FAILURES + 1)); }

# A duration no other process uses, so the count and the cleanup below match
# this run's own sleeps and nothing else.
SECS="86400.$$"
leftover() { pgrep -xf "sleep ${SECS}"; }

run_with_timeout "$SECS" /dev/null sleep 1 &
_probe=$!
sleep 0.4
if [[ -n "$(leftover)" ]]; then pass "R0 the count sees a watchdog's sleep while it runs"
else fail "R0 the count sees a watchdog's sleep while it runs" "none found, so R1 would prove nothing"; fi
wait "$_probe"

for (( i = 0; i < 60; i++ )); do run_with_timeout "$SECS" /dev/null true; done
sleep 0.5   # a TERMed sleep needs a moment to leave the process table
_left=$(leftover)
if [[ -z "$_left" ]]; then pass "R1 60 instant calls leave no sleep"
else
  fail "R1 60 instant calls leave no sleep" "$(wc -l <<<"$_left") left"
  while read -r _pid; do kill "$_pid" 2>/dev/null; done <<<"$_left"
fi

run_with_timeout 1 /dev/null sleep 30
if [[ "$RWT_EXIT" -eq 124 ]]; then pass "R2 a slow command times out with 124"
else fail "R2 a slow command times out with 124" "RWT_EXIT=$RWT_EXIT"; fi
run_with_timeout 10 /dev/null sh -c 'exit 7'
if [[ "$RWT_EXIT" -eq 7 ]]; then pass "R3 the command's own exit code comes through"
else fail "R3 the command's own exit code comes through" "RWT_EXIT=$RWT_EXIT"; fi

echo
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed"; exit 0; fi
echo "${FAILURES} test(s) failed"
exit 1

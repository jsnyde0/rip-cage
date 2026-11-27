#!/usr/bin/env bash
# MANUAL-ONLY PROBE -- marker: manual-only-probe(run-host.sh). It runs the driver itself, so it is
# NOT wired into run-host.sh (a nested driver run contaminates the shared msb daemon); run it by hand.
# rip-cage-56gf: run-host.sh's final summary prints the tail of each failing
# file's output. Deterministic failure: the always-self-skip fixture declared
# expected-to-run (--expect-no-skip) FAILs. Host-only, hermetic.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

out=$(bash "${HERE}/run-host.sh" --host-only --only 'test-rh-expected-skip-fixture.sh' \
  --expect-no-skip 'test-rh-expected-skip-fixture.sh' 2>&1); rc=$?
summary=${out##*TEST FILE(S) FAILED ===}

[[ "$rc" -eq 1 ]] && pass "run exits 1 on the failing fixture" || fail "exit was $rc, want 1"
[[ "$summary" == *"FAILED: test-rh-expected-skip-fixture.sh"* ]] && pass "summary names the failing file" || fail "no FAILED line in summary"
[[ "$summary" == *"| SKIP: this fixture has no precondition"* ]] && pass "summary carries the failing file's output tail" || fail "summary lacks output tail: $summary"

echo "failures: $FAILURES"
[[ "$FAILURES" -eq 0 ]]

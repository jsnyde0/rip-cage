#!/usr/bin/env bash
# rip-cage-brws: tests/golden-master/self-check.sh refuses an empty, non-existent
# or rc-less REPO_ROOT before any rsync/mktemp (an empty one once rsynced "//" and
# hung the gate ~24 min). Host-only, hermetic: the guard exits before any work.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SC="${HERE}/golden-master/self-check.sh"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

NORC=$(mktemp -d "${TMPDIR:-/tmp}/rc-t-gm-guard-XXXXXX")
trap 'rmdir "$NORC"' EXIT

expect_refusal() { # label value
  local out rc
  out=$(GM_REPO_ROOT_OVERRIDE="$2" timeout 20 bash "$SC" 2>&1); rc=$?
  if [[ "$rc" -ne 0 && "$rc" -ne 124 && "$out" == *"REPO_ROOT"* && "$out" != *"PASS:"* ]]; then
    pass "$1 refused (exit $rc)"
  else
    fail "$1 not refused (exit $rc): $out"
  fi
}
expect_refusal "empty REPO_ROOT" ""
expect_refusal "non-existent REPO_ROOT" "/nonexistent-rc-gm-$$"
expect_refusal "dir without ./rc" "$NORC"

echo "failures: $FAILURES"
[[ "$FAILURES" -eq 0 ]]

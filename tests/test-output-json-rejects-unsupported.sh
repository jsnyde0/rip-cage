#!/usr/bin/env bash
# rip-cage-ymf7: --output json on a verb outside the supported set (the retired
# `reload` verb, an unknown verb) is rejected with the shared message, exit 1,
# before any docker/msb call. Host-only, hermetic.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${HERE}/../rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

for verb in reload frobnicate; do
  out=$("$RC" "$verb" --output json 2>&1 >/dev/null); rc=$?
  if [[ "$rc" -eq 1 && "$out" == *"Error: --output json is not supported for '${verb}'"* ]]; then
    pass "rc ${verb} --output json rejected (exit 1)"
  else
    fail "rc ${verb} --output json: exit ${rc}, stderr: ${out}"
  fi
done

echo "failures: $FAILURES"
[[ "$FAILURES" -eq 0 ]]

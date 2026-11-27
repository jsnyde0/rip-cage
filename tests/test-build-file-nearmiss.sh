#!/usr/bin/env bash
# rip-cage-ib4y: rc build's refusal of a near-miss --file spelling (--file=x, -f x)
# says "use --file PATH" and omits the put-it-in-the-Dockerfile advice; any other
# disallowed arg keeps that advice. Rejection happens before any docker call.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${HERE}/../rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

advice='INTO the Dockerfile'
for args in "--file=x" "-f x"; do
  # shellcheck disable=SC2086 # intentional word split of the arg spelling
  out=$("$RC" build $args 2>&1 >/dev/null); rc=$?
  if [[ "$rc" -ne 0 && "$out" == *"use --file PATH"* && "$out" != *"$advice"* ]]; then
    pass "'rc build ${args}' says use --file PATH, no Dockerfile advice"
  else
    fail "'rc build ${args}' (exit ${rc}): ${out}"
  fi
done

out=$("$RC" build --tag x 2>&1 >/dev/null); rc=$?
if [[ "$rc" -ne 0 && "$out" == *"$advice"* && "$out" == *"RC_IMAGE"* ]]; then
  pass "'rc build --tag x' keeps the Dockerfile advice"
else
  fail "'rc build --tag x' (exit ${rc}): ${out}"
fi

echo "failures: $FAILURES"
[[ "$FAILURES" -eq 0 ]]

#!/usr/bin/env bash
# tests/test-dcg-guard-failclosed.sh -- rip-cage-2csy: examples/dcg/dcg-guard
# fails CLOSED when dcg is missing, not executable, or exits unexpectedly.
# A Claude hook exit other than 0/2 is non-blocking, so the wrapper must emit
# a deny decision itself. Hermetic: wrapper copied with baked paths rewritten.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD_SRC="${SCRIPT_DIR}/../examples/dcg/dcg-guard"
FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/lib/dcg" "$T/bin"
sed -e "s#/usr/local/bin/dcg#$T/bin/dcg#g" -e "s#/usr/local/lib/rip-cage#$T/lib#g" \
  "$GUARD_SRC" >"$T/guard"
chmod +x "$T/guard"
IN='{"tool_name":"Bash","tool_input":{"command":"ls"}}'
is_deny() { jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 <<<"$1"; }
set_dcg() { printf '#!/bin/sh\n%s\n' "$1" >"$T/bin/dcg"; chmod 0755 "$T/bin/dcg"; }

# expect_deny <label>: wrapper output is a deny JSON (exit 0) or exit 2
expect_deny() {
  local out rc
  out="$("$T/guard" <<<"$IN")"; rc=$?
  if { [ "$rc" = 0 ] && is_deny "$out"; } || [ "$rc" = 2 ]; then
    pass "$1 -> deny (rc=$rc)"
  else
    fail "$1 not denied" "rc=$rc out=$out"
  fi
}

rm -f "$T/bin/dcg"
expect_deny "dcg absent"
set_dcg 'exit 0'; chmod 0644 "$T/bin/dcg"
expect_deny "dcg not executable"
set_dcg 'cat >/dev/null; exit 3'
expect_deny "dcg exits 3"
set_dcg 'cat >/dev/null; kill -9 $$'
expect_deny "dcg killed by signal"
printf '#!/nonexistent/interp\n' >"$T/bin/dcg"; chmod 0755 "$T/bin/dcg"
expect_deny "dcg with bad interpreter (126/127)"

# controls: normal dcg outcomes still pass through
set_dcg 'cat >/dev/null; exit 0'
out="$("$T/guard" <<<"$IN")"; rc=$?
if [ "$rc" = 0 ] && [ -z "$out" ]; then pass "control: dcg allow (silent exit 0) stays allow"; else fail "control allow" "rc=$rc out=$out"; fi
set_dcg 'cat >/dev/null; printf "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"fake\"}}\n"; exit 0'
out="$("$T/guard" <<<"$IN")"; rc=$?
if [ "$rc" = 0 ] && is_deny "$out" && grep -q fake <<<"$out"; then pass "control: dcg's own deny passes through"; else fail "control deny" "rc=$rc out=$out"; fi

# rip-cage-acl2: exit 0 with non-empty stdout that is not a hook decision is a
# fault, not an allow (Claude treats exit 0 + non-JSON stdout as allow); match
# the pi gate (dcg-gate.ts), which blocks non-JSON output.
set_dcg 'cat >/dev/null; echo "{not json"; exit 0'
expect_deny "dcg exit 0 with non-JSON stdout"
set_dcg 'cat >/dev/null; echo "{\"x\":1}"; exit 0'
expect_deny "dcg exit 0 with schema-less JSON stdout"
set_dcg 'cat >/dev/null; echo "[1,2]"; exit 0'
expect_deny "dcg exit 0 with non-object JSON stdout"

# rip-cage-acl2: a hung dcg is bounded by the wrapper and denied on expiry.
set_dcg 'cat >/dev/null; sleep 30'
start=$(date +%s)
out="$("$T/guard" <<<"$IN")"; rc=$?
elapsed=$(( $(date +%s) - start ))
if [ "$rc" = 0 ] && is_deny "$out" && [ "$elapsed" -lt 15 ]; then
  pass "hung dcg -> deny after ${elapsed}s (rc=$rc)"
else
  fail "hung dcg not bounded/denied" "rc=$rc elapsed=${elapsed}s out=$out"
fi

echo ""; echo "$((TOTAL - FAILURES))/$TOTAL passed"
[ "$FAILURES" -eq 0 ]

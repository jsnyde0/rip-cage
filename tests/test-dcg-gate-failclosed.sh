#!/usr/bin/env bash
# tests/test-dcg-gate-failclosed.sh -- rip-cage-rsh9.12: pi's dcg-gate.ts fails
# CLOSED when dcg-guard errors (spawn failure, unexpected exit status, signal,
# garbage output), and still passes through normal allow/deny verdicts.
# Hermetic, host-only: the gate is copied with its baked dcg-guard path
# rewritten to a stub, loaded by node, and driven through a fake pi.
# GATE_SRC overrides the gate under test (used to show red on the old gate).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE_SRC="${GATE_SRC:-${SCRIPT_DIR}/../examples/dcg/dcg-gate.ts}"
FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }
if ! command -v node >/dev/null 2>&1; then echo "SKIP: node not found"; exit 0; fi
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
STUB="$T/dcg-guard"
sed -e "s#/usr/local/lib/rip-cage/bin/dcg-guard#$STUB#g" "$GATE_SRC" >"$T/gate.ts"
cat >"$T/run.mjs" <<EOF
const mod = await import("$T/gate.ts");
let handler;
mod.default({ on: (_n, h) => { handler = h; } });
const r = await handler({ toolName: process.argv[2] ?? "bash", input: JSON.parse(process.argv[3] ?? '{"command":"ls"}') });
console.log(JSON.stringify(r ?? null));
EOF

# run_gate <stub-body|ABSENT> [toolName] [input-json]  -> prints handler result
run_gate() {
  if [ "$1" = ABSENT ]; then rm -f "$STUB"; else printf '#!/bin/sh\n%s\n' "$1" >"$STUB"; chmod 0755 "$STUB"; fi
  node "$T/run.mjs" "${2:-bash}" "${3:-{\"command\":\"ls\"\}}" 2>/dev/null | tail -1
}
blocked() { jq -e '.block == true' >/dev/null 2>&1 <<<"$1"; }

expect_block() { local out; out="$(run_gate "$2")"; if blocked "$out"; then pass "$1 -> block"; else fail "$1 not blocked" "$out"; fi; }

expect_block "dcg-guard absent" ABSENT
expect_block "dcg-guard exits 3" 'cat >/dev/null; exit 3'
expect_block "dcg-guard exits 127-style failure" 'exit 127'
expect_block "dcg-guard killed by signal" 'cat >/dev/null; kill -9 $$'
expect_block "dcg-guard prints garbage, exit 0" 'cat >/dev/null; echo "not json"'
expect_block "dcg-guard exit 2, no output" 'cat >/dev/null; exit 2'
out="$(run_gate 'cat >/dev/null; sleep 20' 2>&1)"
if blocked "$out"; then pass "dcg-guard hangs (5 s timeout) -> block"; else fail "hang not blocked" "$out"; fi

# controls
out="$(run_gate 'cat >/dev/null; exit 0')"
if [ "$out" = null ]; then pass "control: silent exit 0 -> allow"; else fail "control allow" "$out"; fi
out="$(run_gate 'cat >/dev/null; printf "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"fake-reason\"}}"')"
if blocked "$out" && grep -q fake-reason <<<"$out"; then pass "control: dcg deny passes through with reason"; else fail "control deny" "$out"; fi
out="$(run_gate 'exit 3' bash '{"nocommand":1}')"
if [ "$out" = null ]; then pass "control: input without a command field is not gated"; else fail "control no-command" "$out"; fi

echo ""; echo "$((TOTAL - FAILURES))/$TOTAL passed"
[ "$FAILURES" -eq 0 ]

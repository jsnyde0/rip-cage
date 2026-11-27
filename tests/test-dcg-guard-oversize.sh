#!/usr/bin/env bash
# tests/test-dcg-guard-oversize.sh -- rip-cage-rsh9.5: the dcg recipe wrapper
# (examples/dcg/dcg-guard) denies hook input dcg itself would wave through.
#
# dcg allows (fail-open) any hook input over max_hook_input_bytes (256 KiB)
# and any command over max_command_bytes (64 KiB). Padding a destructive
# command past either limit passed both the Claude hook and the pi gate, which
# both run through dcg-guard. The wrapper now buffers stdin and emits a deny
# decision itself above 64 KiB.
#
# Hermetic, host-only: the wrapper is copied with its two baked paths
# (/usr/local/lib/rip-cage, /usr/local/bin/dcg) rewritten into a scratch dir,
# and a fake dcg stands in for the binary. The fake mimics dcg's behaviour:
# input over 64 KiB -> no output (fail-open allow); a destructive git reset
# under the limit -> deny JSON; anything else -> no output (allow).
#
#   T1 control: a pass-through wrapper (the pre-fix shape) lets the 300 KB
#      padded destructive input through -- proves the fake reproduces the hole
#   T2 300 KB padded destructive input -> deny from the wrapper, dcg never run
#   T3 70 KB input (between dcg's two limits) -> deny, dcg never run
#   T4 1 KB benign command -> allow (no output), dcg run with the exact bytes
#   T5 1 KB destructive command -> dcg's own deny passes through
#   T6 input exactly at the limit (65536 bytes) -> reaches dcg

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
GUARD_SRC="${REPO_ROOT}/examples/dcg/dcg-guard"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/lib/dcg" "$T/bin"

# Fake dcg: logs each run and the bytes it received, mimics dcg's limits.
cat >"$T/bin/dcg" <<EOF
#!/bin/sh
cat >"$T/dcg-stdin"
echo run >>"$T/dcg-runs"
size=\$(wc -c <"$T/dcg-stdin" | tr -d ' ')
if [ "\$size" -gt 65536 ]; then exit 0; fi
if grep -q 'git reset --hard' "$T/dcg-stdin"; then
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"fake dcg: destructive"}}\n'
fi
exit 0
EOF
chmod +x "$T/bin/dcg"

sed -e "s#/usr/local/bin/dcg#$T/bin/dcg#g" -e "s#/usr/local/lib/rip-cage#$T/lib#g" \
  "$GUARD_SRC" >"$T/guard"
chmod +x "$T/guard"
if grep -q '/usr/local/' "$T/guard"; then
  fail "wrapper copy still names a /usr/local path after rewrite" "$(grep -n /usr/local/ "$T/guard")"
fi

# Pre-fix shape: cd + exec dcg with stdin untouched.
printf '#!/bin/sh\ncd %s\nexec %s "$@"\n' "$T/lib" "$T/bin/dcg" >"$T/passthrough"
chmod +x "$T/passthrough"

# hook_json <file> <command-prefix> <total-bytes>: a Claude PreToolUse JSON
# whose command is <command-prefix> plus a '#' comment padding the whole file
# to <total-bytes> (0 = no padding).
hook_json() {
  local out="$1" cmd="$2" total="$3" head tail pad
  head="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"${cmd}"
  tail="\"}}"
  printf '%s' "$head" >"$out"
  if [ "$total" -gt 0 ]; then
    pad=$((total - ${#head} - ${#tail} - 2))
    printf ' #' >>"$out"
    head -c "$pad" /dev/zero | tr '\0' x >>"$out"
  fi
  printf '%s' "$tail" >>"$out"
}

is_deny() { jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 <<<"$1"; }
reset_log() { rm -f "$T/dcg-runs" "$T/dcg-stdin"; }

hook_json "$T/big" "git reset --hard HEAD~3" 300000
hook_json "$T/mid" "git reset --hard HEAD~3" 70000
hook_json "$T/benign" "ls -la /workspace" 1024
hook_json "$T/small-destructive" "git reset --hard HEAD~3" 1024
hook_json "$T/edge" "ls -la /workspace" 65536
[ "$(wc -c <"$T/big" | tr -d ' ')" = 300000 ] || fail "fixture size" "big is $(wc -c <"$T/big") bytes"
[ "$(wc -c <"$T/edge" | tr -d ' ')" = 65536 ] || fail "fixture size" "edge is $(wc -c <"$T/edge") bytes"

# T1
reset_log
out="$("$T/passthrough" <"$T/big")"
if [ -z "$out" ]; then
  pass "T1 control: pass-through wrapper allows the 300 KB padded git reset (the hole is reproduced)"
else
  fail "T1 control: fake dcg did not reproduce the fail-open" "$out"
fi

# T2
reset_log
out="$("$T/guard" <"$T/big")"
if is_deny "$out" && [ ! -e "$T/dcg-runs" ]; then
  pass "T2 300 KB padded git reset -> wrapper deny, dcg never run"
else
  fail "T2 300 KB padded git reset not denied by the wrapper" "out=$out runs=$(cat "$T/dcg-runs" 2>/dev/null)"
fi
if grep -q '300000 bytes' <<<"$out"; then
  pass "T2b deny reason names the input size"
else
  fail "T2b deny reason does not name the size" "$out"
fi

# T3
reset_log
out="$("$T/guard" <"$T/mid")"
if is_deny "$out" && [ ! -e "$T/dcg-runs" ]; then
  pass "T3 70 KB input (over dcg's 64 KiB command limit) -> wrapper deny"
else
  fail "T3 70 KB input not denied" "out=$out"
fi

# T4
reset_log
out="$("$T/guard" <"$T/benign")"
if [ -z "$out" ] && [ -e "$T/dcg-runs" ] && cmp -s "$T/benign" "$T/dcg-stdin"; then
  pass "T4 1 KB benign command -> allow, dcg got the exact bytes"
else
  fail "T4 1 KB benign command not passed through cleanly" "out=$out runs=$(cat "$T/dcg-runs" 2>/dev/null)"
fi

# T5
reset_log
out="$("$T/guard" <"$T/small-destructive")"
if is_deny "$out" && grep -q 'fake dcg' <<<"$out"; then
  pass "T5 1 KB git reset -> dcg's own deny passes through"
else
  fail "T5 dcg deny lost" "$out"
fi

# T6
reset_log
"$T/guard" <"$T/edge" >/dev/null
if [ -e "$T/dcg-runs" ] && cmp -s "$T/edge" "$T/dcg-stdin"; then
  pass "T6 input of exactly 65536 bytes reaches dcg"
else
  fail "T6 at-limit input did not reach dcg"
fi

echo ""
echo "$((TOTAL - FAILURES))/$TOTAL passed"
[ "$FAILURES" -eq 0 ]

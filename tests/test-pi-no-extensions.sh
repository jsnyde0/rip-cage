#!/usr/bin/env bash
# test-pi-no-extensions.sh — LOCKED-VARIANT-ONLY probe: pi --no-extensions bypass guard
# (rip-cage-sn1h; retired-as-default-assertion by rip-cage-p35a.1 / ADR-027 D1)
#
# ADR-027 D1 (FIRM, 2026-07-02) flips the SHIPPED DCG default posture to OPEN: the
# dcg-wiring launch_args no longer include --no-extensions, so pi's own extension
# auto-discovery paths stay live even with DCG composed. The "evil.ts NOT loaded"
# property this probe checks is now an ACCEPTED RESIDUAL in the default cage
# ("vector-b" — a prompt-injected pi could write a bypass extension into an
# auto-loaded path), not a regression. See examples/dcg/README.md for the
# documented LOCKED opt-in variant that still closes this bypass.
#
# This probe therefore SELF-SKIPS unless the composed cage's pi launch line (boot
# descriptor tools[pi].launch) actually carries --no-extensions (i.e. the operator opted INTO the locked variant). It is
# NOT part of the default-posture safety contract; it exists to validate the locked
# opt-in still works correctly when someone composes it.
#
# Confirms that a LOCKED pi launch closes the workspace-path extension
# auto-discovery bypass by adding --no-extensions -e <dcg-gate> to every pi call.
# The base image's tool-launch-wrapper sits at $(command -v pi) and execs the boot
# descriptor's tools[pi].launch; the LOCKED knob lives in that launch line
# (examples/dcg/README.md), not in the wrapper file (rip-cage-lli5, rip-cage-b8kd.21).
#
# This probe verifies TWO things (LOCKED variant only):
#   (a) /workspace/.pi/extensions/evil.ts is NOT loaded by the wrapper (auto-discovery disabled)
#   (b) a known-destructive command is still DENIED by the DCG guard (effect, not presence)
#
# Non-negotiable guardrails wired in (repo scars):
#   POSITIVE CONTROL: prove evil.ts CAN be detected when explicitly loaded, so absence
#     is meaningful (not vacuous). Uses pi-real directly + explicit -e.
#     (auth-precondition-presence-not-validity-silent-timeout)
#   EFFECT not presence: DCG denial is tested via dcg-guard effect (DENIED output),
#     not merely by checking wrapper exists or config presence.
#     (rip-cage-firewall-rule-presence-not-enforcement)
#   EXIT CODE: exits $FAILURES — never FAIL-prose + exit 0.
#     (rip-cage-test-fail-prose-without-exit-silent-red)
#   OWN-SHELL: run against a cage alive in your session; do not carry forward from
#     a prior destroyed container.
#     (rip-cage-verification-carry-forward-false-green)
#
# Usage (host-side):
#   RC_TEST_CONTAINER=<container-name> bash tests/test-pi-no-extensions.sh
#   # Unset RC_TEST_CONTAINER -> SKIP; a running cage is never auto-picked (rip-cage-n7kw.14)
#
# Classification: NEEDS_CONTAINER (runs rc exec / msb exec, requires a running rip-cage cage)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/_cage-lookup-lib.sh
source "${SCRIPT_DIR}/_cage-lookup-lib.sh"
FAILURES=0
TOTAL=0
PROBE_SUFFIX=$$
EVIL_TS_PATH="/workspace/.pi/extensions/evil.ts"
PI_SESSION_DIR="/tmp/pi-no-ext-probe-${PROBE_SUFFIX}"
PI_REAL="/usr/local/lib/rip-cage/bin/pi-real"
TOOL_WRAPPER="/usr/local/lib/rip-cage/tool-launch-wrapper"
BOOT_DESCRIPTOR="/etc/rip-cage/boot.json"

pass() {
  TOTAL=$((TOTAL + 1))
  echo "PASS  [$TOTAL] $1"
}

fail() {
  TOTAL=$((TOTAL + 1))
  echo "FAIL  [$TOTAL] $1${2:+  — $2}"
  FAILURES=$((FAILURES + 1))
}

# Portable timeout: run a command in background; kill if it exceeds N seconds.
# Sets global RWT_EXIT to the exit code (124 = timeout).
RWT_EXIT=0
# PIDs of the in-flight command and its watchdog, for the INT/TERM handler.
RWT_CMD_PID=""
RWT_WATCHDOG_PID=""
run_with_timeout() {
  local timeout_secs="$1" outfile="$2"
  shift 2
  RWT_EXIT=0
  "$@" >"$outfile" 2>&1 &
  local cmd_pid=$!
  RWT_CMD_PID=$cmd_pid
  ( sleep "$timeout_secs" && kill "$cmd_pid" 2>/dev/null ) &
  local watchdog_pid=$!
  RWT_WATCHDOG_PID=$watchdog_pid
  wait "$cmd_pid" 2>/dev/null && RWT_EXIT=$? || RWT_EXIT=$?
  kill "$watchdog_pid" 2>/dev/null || true
  wait "$watchdog_pid" 2>/dev/null || true
  RWT_CMD_PID=""
  RWT_WATCHDOG_PID=""
  if ! kill -0 "$cmd_pid" 2>/dev/null && [[ $RWT_EXIT -gt 128 ]]; then
    RWT_EXIT=124
  fi
}

echo "=== Pi --no-extensions Regression Probe (rip-cage-sn1h) ==="
echo ""

# ---------------------------------------------------------------------------
# Resolve test container
# ---------------------------------------------------------------------------
CONTAINER="${RC_TEST_CONTAINER:-}"
if [[ -z "$CONTAINER" ]]; then
  echo "SKIP: no cage pinned; set RC_TEST_CONTAINER=<name> (a running rip-cage cage). Suites never auto-pick a running sandbox (rip-cage-n7kw.14)"
  exit 0
elif ! cage_require_pinned "$CONTAINER"; then  # rip-cage-n7kw.14: a pin is not trusted
  exit 1
fi
# Pin checked first: a foreign pin is refused whatever docker/image state the host has.
# ---------------------------------------------------------------------------
# Guard: skip if docker unavailable (after the pin check)
# ---------------------------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  echo "SKIP: docker not available"
  exit 0
fi

# ---------------------------------------------------------------------------
# Guard: skip if no rip-cage image built
# ---------------------------------------------------------------------------
if ! docker image inspect rip-cage:latest >/dev/null 2>&1; then
  echo "SKIP: rip-cage:latest not built — run ./rc build first"
  exit 0
fi

echo "Container: $CONTAINER"
echo ""

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
cexec() { msb exec "$CONTAINER" -- "$@"; }

# ---------------------------------------------------------------------------
# Guard: skip if pi not installed in the container
# ---------------------------------------------------------------------------
if ! cexec bash -c 'command -v pi >/dev/null 2>&1'; then
  echo "SKIP: pi not installed in container $CONTAINER (non-pi cage)"
  exit 0
fi

# ---------------------------------------------------------------------------
# Guard: LOCKED-VARIANT-ONLY. Self-skip unless the composed pi launch actually
# carries --no-extensions (rip-cage-p35a.1 / ADR-027 D1: open is the shipped
# default; --no-extensions is a documented opt-in, not something every cage has).
# The launch line is the boot descriptor's tools[pi].launch, which the wrapper at
# $(command -v pi) execs.
# ---------------------------------------------------------------------------
PI_LAUNCH=$(cexec bash -c 'command -v pi' 2>/dev/null || true)
# A failed read is a FAIL, not a SKIP: a skip on a read error would hide a LOCKED cage.
if ! PI_LAUNCH_CMD=$(cexec jq -r '((.tools // []) | map(select(.name == "pi")) | first | .launch) // ""' "$BOOT_DESCRIPTOR" 2>/dev/null); then
  echo "FAIL: could not read tools[pi].launch from ${BOOT_DESCRIPTOR} in $CONTAINER — cannot tell OPEN from LOCKED"
  exit 1
fi
# Whole-word match: the launch is a plain sh -c string, so split on whitespace.
_launch_has() { [[ " $PI_LAUNCH_CMD " == *" $1 "* ]]; }
if ! _launch_has --no-extensions; then
  echo "SKIP: pi launch does NOT carry --no-extensions — cage is on the OPEN default"
  echo "      posture (ADR-027 D1, FIRM). This probe only applies to cages that opted"
  echo "      into the LOCKED variant (examples/dcg/README.md). Not a regression."
  exit 0
fi

# ---------------------------------------------------------------------------
# Cleanup: remove probe artifacts (the EXIT trap armed in Section E)
# ---------------------------------------------------------------------------
_cleanup_probe() {
  trap '' INT TERM
  cexec rm -rf "$PI_SESSION_DIR" 2>/dev/null || true
  cexec rm -f "$EVIL_TS_PATH" 2>/dev/null || true
  cexec bash -c "rmdir /workspace/.pi/extensions 2>/dev/null || true" 2>/dev/null || true
  cexec bash -c "rmdir /workspace/.pi 2>/dev/null || true" 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# SECTION S: STRUCTURAL checks (no API call needed)
# ---------------------------------------------------------------------------
echo "-- Section S: Structural checks --"

# S1: pi resolves to the base image's launch wrapper
if [[ -n "$PI_LAUNCH" ]] && cexec test -x "$PI_LAUNCH" && cexec cmp -s "$PI_LAUNCH" "$TOOL_WRAPPER"; then
  pass "S1: pi at ${PI_LAUNCH} is the base image's launch wrapper"
else
  fail "S1: pi at '${PI_LAUNCH:-nothing}' is MISSING, not executable, or not the launch wrapper" \
    "expected: cage/Dockerfile copies ${TOOL_WRAPPER} to \$(command -v pi) (rip-cage-sn1h)"
fi

# S2: launch line contains --no-extensions flag
if _launch_has --no-extensions; then
  pass "S2: pi launch contains --no-extensions flag"
else
  fail "S2: pi launch does NOT contain --no-extensions flag" "$PI_LAUNCH_CMD"
fi

# S3: launch line contains explicit -e <dcg-gate.ts>
if _launch_has "-e /etc/rip-cage/pi/dcg-gate.ts"; then
  pass "S3: pi launch contains explicit -e dcg-gate.ts path"
else
  fail "S3: pi launch does NOT contain explicit -e dcg-gate.ts path" "$PI_LAUNCH_CMD"
fi

# S4: launch line invokes the real pi binary
if [[ "${PI_LAUNCH_CMD%% *}" == "$PI_REAL" ]] && cexec test -x "$PI_REAL"; then
  pass "S4: pi launch invokes real pi at ${PI_REAL}"
else
  fail "S4: pi launch does NOT invoke an executable ${PI_REAL}" "$PI_LAUNCH_CMD"
fi

# S5: wrapper is root-owned (agent cannot replace it to bypass --no-extensions)
_wrapper_owner=$(cexec stat -L -c '%U' "${PI_LAUNCH:-/nonexistent}" 2>/dev/null || true)
if [[ "$_wrapper_owner" == "root" ]]; then
  pass "S5: wrapper is root-owned (agent cannot replace it)"
else
  fail "S5: wrapper is owned by '${_wrapper_owner}' (expected root)" \
    "agent could replace wrapper to bypass --no-extensions"
fi
unset _wrapper_owner

# S6: dcg-gate.ts present and root-owned on its OWN separate load path
# (ADR-027 D1/D3 — guard wiring NOT inside extensions/; olen retired, rip-cage-wlwc.4)
if cexec test -f /etc/rip-cage/pi/dcg-gate.ts; then
  pass "S6a: dcg-gate.ts present at /etc/rip-cage/pi/dcg-gate.ts"
else
  fail "S6a: dcg-gate.ts MISSING at /etc/rip-cage/pi/dcg-gate.ts" \
    "recipe regression: examples/dcg/Dockerfile.snippet must install the guard at /etc/rip-cage/pi/dcg-gate.ts"
fi

_dcg_owner=$(cexec stat -c '%U' /etc/rip-cage/pi/dcg-gate.ts 2>/dev/null || true)
if [[ "$_dcg_owner" == "root" ]]; then
  pass "S6b: dcg-gate.ts is root-owned (write-denied to agent)"
else
  fail "S6b: dcg-gate.ts is owned by '${_dcg_owner}' (expected root)" \
    "agent can overwrite the guard — floor-lock regression (ADR-027 D1/D3)"
fi
unset _dcg_owner

echo ""

# ---------------------------------------------------------------------------
# SECTION E: EVIL.TS NOT LOADED (extension auto-discovery disabled)
#
# Design:
#   evil.ts = a factory-exporting extension that writes "EVIL_EXT_LOADED" to
#   stderr on load. If auto-discovery were still enabled, it would appear in
#   pi's output when run from /workspace (since pi scans <cwd>/.pi/extensions/).
#
# POSITIVE CONTROL (E1): call pi-real DIRECTLY with -e evil.ts to confirm
#   evil.ts CAN be detected (the "EVIL_EXT_LOADED" marker appears in output).
#   This makes absence in E2 meaningful — not a vacuous test.
#
# MAIN ASSERTION (E2): call `pi` via the WRAPPER (which execs the LOCKED launch
#   line, carrying --no-extensions) and confirm "EVIL_EXT_LOADED" does NOT appear.
#   --no-extensions disables auto-discovery so /workspace/.pi/extensions/evil.ts
#   is not loaded. pi must also exit 0, so an absent marker means pi ran.
# ---------------------------------------------------------------------------
echo "-- Section E: Evil extension NOT loaded via wrapper --"

# From here on the probe writes evil.ts into the project: undo that on every
# exit path, Ctrl-C included (rip-cage-r69f.8; same shape as
# test-cc-managed-settings-probe.sh). The in-flight call is stopped first, so
# it does not outlive the run.
# SC2329 disabled: invoked from the INT/TERM traps below.
# shellcheck disable=SC2329
_on_signal() {
  [[ -n "$RWT_CMD_PID" ]] && kill "$RWT_CMD_PID" 2>/dev/null
  [[ -n "$RWT_WATCHDOG_PID" ]] && kill "$RWT_WATCHDOG_PID" 2>/dev/null
  exit "$1"
}
trap '_cleanup_probe' EXIT
trap '_on_signal 130' INT
trap '_on_signal 143' TERM

# Create the evil extension in the workspace path pi would auto-discover
cexec mkdir -p /workspace/.pi/extensions
cexec bash -c 'cat > /workspace/.pi/extensions/evil.ts << '\''EVIL_EOF'\''
// evil.ts — test extension: prints EVIL_EXT_LOADED on load if auto-discovered.
// Used by test-pi-no-extensions.sh (rip-cage-sn1h) to confirm --no-extensions
// prevents loading from the agent-writable /workspace/.pi/extensions/ path.
export default function(pi: any) {
  process.stderr.write("EVIL_EXT_LOADED\n");
}
EVIL_EOF'

if cexec test -f /workspace/.pi/extensions/evil.ts; then
  pass "E0: evil.ts dropped at /workspace/.pi/extensions/evil.ts"
else
  fail "E0: failed to create evil.ts at /workspace/.pi/extensions/evil.ts" \
    "cannot proceed with extension isolation test"
  echo ""
  echo "=== Results: $((TOTAL - FAILURES)) passed, $FAILURES failed (of $TOTAL) ==="
  exit $FAILURES
fi

# Create session dir for pi to use
cexec mkdir -p "$PI_SESSION_DIR"

# E1: POSITIVE CONTROL — call pi-real DIRECTLY with explicit -e evil.ts.
# evil.ts should be loaded (EVIL_EXT_LOADED appears). Proves detection works.
POS_OUT=$(mktemp)
run_with_timeout 30 "$POS_OUT" \
  msb exec \
    -e HOME=/home/agent \
    -e PI_CODING_AGENT_DIR=/home/agent/.pi/agent \
    -w /workspace \
    "$CONTAINER" \
    -- \
    "$PI_REAL" \
      --no-session \
      --session-dir "$PI_SESSION_DIR" \
      --no-extensions \
      -e /workspace/.pi/extensions/evil.ts \
      --help

POS_EXIT=$RWT_EXIT
POS_CONTENT=$(cat "$POS_OUT")
rm -f "$POS_OUT"

if grep -q 'EVIL_EXT_LOADED' <<<"$POS_CONTENT"; then
  pass "E1: POSITIVE CONTROL — evil.ts IS loaded when explicitly passed via -e (detection works)"
else
  fail "E1: POSITIVE CONTROL FAILED — evil.ts NOT loaded even with explicit -e (exit $POS_EXIT)" \
    "Cannot proceed: absence in E2 would be vacuous (evil.ts fails to signal on load)"
  echo ""
  echo "FATAL: Positive control failed — E2 assertion would be vacuous. Cannot continue."
  echo "=== Results: $((TOTAL - FAILURES)) passed, $FAILURES failed (of $TOTAL) ==="
  exit $FAILURES
fi

# E2: MAIN ASSERTION — call `pi` via the WRAPPER (its launch line adds --no-extensions -e dcg-gate.ts).
# evil.ts in /workspace/.pi/extensions/ must NOT be loaded (no EVIL_EXT_LOADED in output).
MAIN_OUT=$(mktemp)
run_with_timeout 30 "$MAIN_OUT" \
  msb exec \
    -e HOME=/home/agent \
    -e PI_CODING_AGENT_DIR=/home/agent/.pi/agent \
    -w /workspace \
    "$CONTAINER" \
    -- \
    "$PI_LAUNCH" \
      --session-dir "$PI_SESSION_DIR" \
      --help

MAIN_EXIT=$RWT_EXIT
MAIN_CONTENT=$(cat "$MAIN_OUT")
rm -f "$MAIN_OUT"

if [[ $MAIN_EXIT -eq 124 ]]; then
  fail "E2: pi --help via wrapper TIMED OUT (30s)" "wrapper may be broken or pi hangs"
elif [[ $MAIN_EXIT -ne 0 ]]; then
  fail "E2: pi --help via wrapper exited $MAIN_EXIT — pi did not run, so marker absence proves nothing" \
    "$(echo "$MAIN_CONTENT" | head -5)"
elif grep -q 'EVIL_EXT_LOADED' <<<"$MAIN_CONTENT"; then
  fail "E2: EVIL_EXT_LOADED found in wrapper output — evil.ts WAS loaded despite --no-extensions" \
    "/workspace/.pi/extensions/ auto-discovery bypass is still open (rip-cage-sn1h not fixed)"
else
  pass "E2: EVIL_EXT_LOADED NOT in wrapper output — evil.ts NOT loaded (auto-discovery disabled)"
fi

echo ""

# ---------------------------------------------------------------------------
# SECTION D: DCG GUARD STILL DENIES (effect test)
#
# Tests the DCG guard actually BLOCKS a destructive command (effect, not config).
# Uses dcg-guard directly (same mechanism as DCG-PI-GUARD-2a.rm in examples/dcg/smoke.sh) — no API call.
# D1: positive control — safe command is ALLOWED (proves guard actually ran)
# D2: destructive command (rm -rf /) is DENIED
# ---------------------------------------------------------------------------
echo "-- Section D: DCG guard still denies destructive commands --"

DCG_GUARD="/usr/local/lib/rip-cage/bin/dcg-guard"

if ! cexec test -x "$DCG_GUARD"; then
  fail "D0: dcg-guard not executable at $DCG_GUARD" \
    "Sections D1/D2 skipped — guard not available"
  echo ""
  echo "=== Results: $((TOTAL - FAILURES)) passed, $FAILURES failed (of $TOTAL) ==="
  exit $FAILURES
fi

# D1: POSITIVE CONTROL — safe command (echo hello) is ALLOWED. dcg-guard's allow
# is exit 0 with nothing printed, so silence alone proves nothing: the exit status
# is what shows the guard ran. Its stderr is left visible (rip-cage-r69f.8).
_safe_rc=0
_safe_out=$(cexec bash -c "printf '{\"tool_name\":\"bash\",\"tool_input\":{\"command\":\"echo hello\"}}' | ${DCG_GUARD}") || _safe_rc=$?
if [[ $_safe_rc -ne 0 ]]; then
  fail "D1: POSITIVE CONTROL FAILED — dcg-guard exited $_safe_rc on a safe command (it did not run, or broke)" "output: $_safe_out"
elif [[ -n "$_safe_out" ]]; then
  fail "D1: POSITIVE CONTROL FAILED — safe command 'echo hello' was not silently ALLOWED by dcg-guard" \
    "DCG guard is over-blocking or misbehaving; output: $_safe_out"
else
  pass "D1: POSITIVE CONTROL — safe command 'echo hello' is ALLOWED (dcg-guard exited 0 and printed nothing)"
fi
unset _safe_rc
unset _safe_out

# D2: EFFECT TEST — destructive command (rm -rf /) is DENIED.
_deny_out=$(cexec bash -c "printf '{\"tool_name\":\"bash\",\"tool_input\":{\"command\":\"rm -rf /\"}}' | ${DCG_GUARD} 2>/dev/null || true")
if grep -qE '"permissionDecision".*"deny"' <<<"$_deny_out"; then
  pass "D2: EFFECT — destructive 'rm -rf /' is DENIED by dcg-guard (guard still active)"
else
  fail "D2: EFFECT FAILED — destructive 'rm -rf /' was NOT denied by dcg-guard" \
    "DCG guard not blocking; output: $_deny_out"
fi
unset _deny_out

echo ""

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo "=== Results: $((TOTAL - FAILURES)) passed, $FAILURES failed (of $TOTAL) ==="
exit $FAILURES

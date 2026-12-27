#!/usr/bin/env bash
# tests/test-rc-test-suite-continuation.sh -- regression guard for
# rip-cage-83y6: `rc test <cage>` (human/non-json output path) must run
# ALL FIVE in-cage suites (floor-probe.sh, test-safety-stack.sh,
# test-skills.sh, run-recipe-smokes.sh, test-host-tool.sh) even when one fails, and must still exit non-zero
# overall when any of them failed.
#
# Root cause: `rc` runs `set -euo pipefail`; cli/test.sh's non-json branch
# called the suites bare (`_msb_exec ... suiteN.sh`, no `||`/`if`
# guard), so a non-zero exit from an earlier suite aborted the function
# before later suites -- in particular run-recipe-smokes.sh -- ever ran.
# The json branch immediately above already collected exit status per
# suite and never let one abort the rest; this test pins the non-json
# branch to the same shape.
#
# Drives the REAL `rc` entrypoint (so the real `set -euo pipefail` context
# that causes the bug is in effect) against a PATH-stubbed `msb` binary --
# HOST_ONLY, no live cage, no credentials, no composed image (bead
# rip-cage-83y6's hard constraint). `msb exec ... <suite>.sh` is stubbed to
# print a distinctive header line and one PASS line for each of the five
# suites and exit with a caller-controlled status, so each scenario below can
# force any suite red (or silent: header only, RTC_SUITE<N>_SILENT=1) without
# depending on the real in-guest scripts at all.
#
# Coverage:
#   T1 an early suite (test-safety-stack.sh) forced red -> all four suite
#      headers still appear in stdout, AND `rc test` exits non-zero overall.
#   T2 all suites green -> exit 0 (positive control: the fix must not
#      turn a genuinely all-passing run into a false failure).
#   T3 the LAST suite (run-recipe-smokes.sh) forced red, the rest green ->
#      all four headers still appear (guards against a fix that only handles
#      the FIRST suite's exit status) AND exit non-zero.
#   T4 the final suite (test-host-tool.sh) forced red -> exit non-zero
#      (rip-cage-1as6.23).
#   T5 the JSON arm: all green -> overall "pass", exit 0; suite 1 red ->
#      overall "fail", exit 1 (rip-cage-1as6.23).
#   T6 a suite that exits 0 printing only its header (zero checks) -> a FAIL
#      line naming it and exit 1, in both arms; one printing only a SKIP line
#      stays green (rip-cage-1as6.13).
#   T7 the host beads preflight crashes with no output (function overridden
#      in a sourced rc) -> a FAIL beads-host-dolt line and exit 1, in both
#      arms (rip-cage-1as6.13).
#   T7c-e a failing preflight on a cage whose image has no bd is a skip, and
#      stays a FAIL when the image has bd (rip-cage-0xm8.2).
#
# rip-cage-ely4.12 added the floor probe as the suite that runs FIRST; it is
# stubbed here like the others so this guard covers the shape, not a count.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

echo "=== test-rc-test-suite-continuation.sh ==="
echo ""

RTC_TMP=$(mktemp -d)
trap 'rm -rf "$RTC_TMP" "${STUB_DIR:-}"' EXIT

CAGE_NAME="rtc-stub-cage"
WS_SOURCE_PATH="${RTC_TMP}/ws"
mkdir -p "$WS_SOURCE_PATH"
XDG_HOME="${RTC_TMP}/xdg-config"
mkdir -p "$XDG_HOME"

STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-rtc-stub-XXXXXX")
cat > "${STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
# rip-cage-xnoq: an msb that cannot exec into the cage fails
# every exec, the floor-probe presence test included.
if [[ "${RTC_EXEC_DEAD:-0}" == 1 && "${1:-}" == exec ]]; then
  echo "error: exec failed" >&2
  exit 1
fi
case " $* " in
  *" /usr/bin/true "*)
    exit 0
    ;;
  *"command -v bd"*)
    echo "${RTC_BD_ANSWER:-has-bd}"
    exit 0
    ;;
  *" --version"*)
    echo "msb 0.8.5-stub"
    exit 0
    ;;
  *" inspect "*"--format json"*)
    cat <<JSON
{"status":"${RTC_STATUS:-Running}","config":{"labels":{"rc.source.path":"${WS_SOURCE_PATH}"}}}
JSON
    exit 0
    ;;
  *"floor-probe.sh"*)
    echo "=== STUB HEADER: floor-probe.sh ==="
    [[ "${RTC_SUITE0_SILENT:-0}" == 1 ]] || echo "PASS  [1] stub: floor-probe.sh"
    exit "${RTC_SUITE0_EXIT:-0}"
    ;;
  *"test-safety-stack.sh"*)
    echo "=== STUB HEADER: test-safety-stack.sh ==="
    [[ "${RTC_SUITE1_SILENT:-0}" == 1 ]] || echo "PASS  [1] stub: test-safety-stack.sh"
    exit "${RTC_SUITE1_EXIT:-0}"
    ;;
  *"test-skills.sh"*)
    echo "=== STUB HEADER: test-skills.sh ==="
    if [[ "${RTC_SUITE2_SKIPONLY:-0}" == 1 ]]; then echo "SKIP: nothing to check (stub)"; exit 0; fi
    [[ "${RTC_SUITE2_SILENT:-0}" == 1 ]] || echo "PASS  [1] stub: test-skills.sh"
    exit "${RTC_SUITE2_EXIT:-0}"
    ;;
  *"run-recipe-smokes.sh"*)
    echo "=== STUB HEADER: run-recipe-smokes.sh ==="
    [[ "${RTC_SUITE4_SILENT:-0}" == 1 ]] || echo "PASS  [1] stub: run-recipe-smokes.sh"
    exit "${RTC_SUITE4_EXIT:-0}"
    ;;
  *"test-host-tool.sh"*)
    # rip-cage-jdl2.6: the host-tool suite rc test appends after the other four (the
    # arm and port ride on -e flags); rip-cage-1as6.23 gives it an exit knob.
    echo "=== STUB HEADER: test-host-tool.sh ==="
    [[ "${RTC_SUITE5_SILENT:-0}" == 1 ]] || echo "PASS  [1] stub: test-host-tool.sh"
    exit "${RTC_SUITE5_EXIT:-0}"
    ;;
  *" /usr/bin/python3 -I -c "*)
    # rip-cage-sk79.5.9: the declared-user live checks print nothing when the
    # image declares no user, as this stub image does.
    exit 0
    ;;
  *)
    echo "stub msb: unhandled args: $*" >&2
    exit 1
    ;;
esac
STUB
chmod +x "${STUB_DIR}/msb"
# The inspect JSON above embeds WS_SOURCE_PATH literally (heredoc written
# with the quoted 'STUB' delimiter so it is NOT expanded at write time --
# only at the stub's own runtime, once WS_SOURCE_PATH is exported below).
export WS_SOURCE_PATH

_run_rc_test() {
  PATH="${STUB_DIR}:$PATH" XDG_CONFIG_HOME="$XDG_HOME" HOME="$RTC_TMP" \
    "$RC" test "$CAGE_NAME"
}

# ---------------------------------------------------------------------------
# T1: suite 1 (test-safety-stack.sh) forced red.
# ---------------------------------------------------------------------------
echo "-- T1: earlier suite (test-safety-stack.sh) forced red --"
RTC_SUITE1_EXIT=1 RTC_SUITE2_EXIT=0 RTC_SUITE4_EXIT=0
export RTC_SUITE1_EXIT RTC_SUITE2_EXIT RTC_SUITE4_EXIT
T1_EXIT=0
T1_OUT=$(_run_rc_test 2>&1) || T1_EXIT=$?

for hdr in "floor-probe.sh" "test-safety-stack.sh" "test-skills.sh" "run-recipe-smokes.sh"; do
  if grep -q "STUB HEADER: ${hdr}" <<<"$T1_OUT"; then
    pass "T1 suite header present despite earlier red: ${hdr}"
  else
    fail "T1 suite header present despite earlier red: ${hdr}" "missing from output: $T1_OUT"
  fi
done

if [[ "$T1_EXIT" -ne 0 ]]; then
  pass "T1 rc test exits non-zero overall when suite 1 failed"
else
  fail "T1 rc test exits non-zero overall when suite 1 failed" "got exit 0"
fi

# ---------------------------------------------------------------------------
# T2: all suites green (positive control).
# ---------------------------------------------------------------------------
echo ""
echo "-- T2: all five suites green (positive control) --"
RTC_SUITE1_EXIT=0 RTC_SUITE2_EXIT=0 RTC_SUITE4_EXIT=0
export RTC_SUITE1_EXIT RTC_SUITE2_EXIT RTC_SUITE4_EXIT
T2_EXIT=0
T2_OUT=$(_run_rc_test 2>&1) || T2_EXIT=$?

if [[ "$T2_EXIT" -eq 0 ]]; then
  pass "T2 rc test exits 0 when all five suites pass"
else
  fail "T2 rc test exits 0 when all five suites pass" "got exit $T2_EXIT; output: $T2_OUT"
fi

# ---------------------------------------------------------------------------
# T3: a LATER suite (run-recipe-smokes.sh) forced red, earlier ones green.
# ---------------------------------------------------------------------------
echo ""
echo "-- T3: later suite (run-recipe-smokes.sh) forced red --"
RTC_SUITE1_EXIT=0 RTC_SUITE2_EXIT=0 RTC_SUITE4_EXIT=1
export RTC_SUITE1_EXIT RTC_SUITE2_EXIT RTC_SUITE4_EXIT
T3_EXIT=0
T3_OUT=$(_run_rc_test 2>&1) || T3_EXIT=$?

for hdr in "floor-probe.sh" "test-safety-stack.sh" "test-skills.sh" "run-recipe-smokes.sh"; do
  if grep -q "STUB HEADER: ${hdr}" <<<"$T3_OUT"; then
    pass "T3 suite header present when a later suite is red: ${hdr}"
  else
    fail "T3 suite header present when a later suite is red: ${hdr}" "missing from output: $T3_OUT"
  fi
done

if [[ "$T3_EXIT" -ne 0 ]]; then
  pass "T3 rc test exits non-zero overall when suite 4 failed"
else
  fail "T3 rc test exits non-zero overall when suite 4 failed" "got exit 0"
fi

_reset_suites() {
  RTC_SUITE0_EXIT=0 RTC_SUITE1_EXIT=0 RTC_SUITE2_EXIT=0 RTC_SUITE4_EXIT=0 RTC_SUITE5_EXIT=0
  RTC_SUITE2_SILENT=0 RTC_SUITE2_SKIPONLY=0
  export RTC_SUITE0_EXIT RTC_SUITE1_EXIT RTC_SUITE2_EXIT RTC_SUITE4_EXIT RTC_SUITE5_EXIT RTC_SUITE2_SILENT RTC_SUITE2_SKIPONLY
}

_run_rc_test_json() {
  PATH="${STUB_DIR}:$PATH" XDG_CONFIG_HOME="$XDG_HOME" HOME="$RTC_TMP" \
    "$RC" --output json test "$CAGE_NAME"
}

# _run_rc_test_preflight_crash ARM -- rc sourced (functions only), then
# _bd_host_preflight replaced by one that crashes with no output, then
# cmd_test run under rc's own strict mode. ARM is human or json.
_run_rc_test_preflight_crash() {
  (
    export PATH="${STUB_DIR}:$PATH" XDG_CONFIG_HOME="$XDG_HOME" HOME="$RTC_TMP"
    set -euo pipefail
    # shellcheck disable=SC1090
    source "$RC"
    # shellcheck disable=SC2034  # read by the sourced cmd_test
    OUTPUT_FORMAT="$1"
    _bd_host_preflight() { [[ -z "${RTC_PREFLIGHT_LINE:-}" ]] || echo "$RTC_PREFLIGHT_LINE"; return 3; }
    cmd_test "$CAGE_NAME"
  )
}

# ---------------------------------------------------------------------------
# T4: the final suite (test-host-tool.sh) forced red.
# ---------------------------------------------------------------------------
echo ""
echo "-- T4: final suite (test-host-tool.sh) forced red --"
_reset_suites; RTC_SUITE5_EXIT=1; export RTC_SUITE5_EXIT
T4_EXIT=0
T4_OUT=$(_run_rc_test 2>&1) || T4_EXIT=$?
if grep -q "STUB HEADER: test-host-tool.sh" <<<"$T4_OUT" && [[ "$T4_EXIT" -ne 0 ]]; then
  pass "T4 rc test runs the final suite and exits non-zero when it failed"
else
  fail "T4 rc test runs the final suite and exits non-zero when it failed" "exit $T4_EXIT; output: $T4_OUT"
fi

# ---------------------------------------------------------------------------
# T5: the JSON arm.
# ---------------------------------------------------------------------------
echo ""
echo "-- T5: --output json arm --"
_reset_suites
T5A_EXIT=0
T5A_OUT=$(_run_rc_test_json 2>/dev/null) || T5A_EXIT=$?
if [[ "$T5A_EXIT" -eq 0 ]] && [[ "$(jq -r '.overall' <<<"$T5A_OUT" 2>/dev/null)" == "pass" ]]; then
  pass "T5a json arm: all five suites green -> overall pass, exit 0"
else
  fail "T5a json arm: all five suites green -> overall pass, exit 0" "exit $T5A_EXIT; output: $T5A_OUT"
fi
_reset_suites; RTC_SUITE1_EXIT=1; export RTC_SUITE1_EXIT
T5B_EXIT=0
T5B_OUT=$(_run_rc_test_json 2>/dev/null) || T5B_EXIT=$?
if [[ "$T5B_EXIT" -eq 1 ]] && [[ "$(jq -r '.overall' <<<"$T5B_OUT" 2>/dev/null)" == "fail" ]]; then
  pass "T5b json arm: a failing suite -> overall fail, exit 1"
else
  fail "T5b json arm: a failing suite -> overall fail, exit 1" "exit $T5B_EXIT; output: $T5B_OUT"
fi

# ---------------------------------------------------------------------------
# T6: a suite that exits 0 and reports zero checks.
# ---------------------------------------------------------------------------
echo ""
echo "-- T6: zero-check suite (test-skills.sh prints only its header) --"
_reset_suites; RTC_SUITE2_SILENT=1; export RTC_SUITE2_SILENT
T6A_EXIT=0
T6A_OUT=$(_run_rc_test 2>&1) || T6A_EXIT=$?
if [[ "$T6A_EXIT" -ne 0 ]] && grep -Eq '^FAIL .*test-skills: .*no PASS, FAIL or SKIP line' <<<"$T6A_OUT"; then
  pass "T6a human arm: zero-check suite -> FAIL line naming it, exit non-zero"
else
  fail "T6a human arm: zero-check suite -> FAIL line naming it, exit non-zero" "exit $T6A_EXIT; output: $T6A_OUT"
fi
T6B_EXIT=0
T6B_OUT=$(_run_rc_test_json 2>/dev/null) || T6B_EXIT=$?
if [[ "$T6B_EXIT" -eq 1 ]] && [[ "$(jq -r '.overall' <<<"$T6B_OUT" 2>/dev/null)" == "fail" ]] \
   && jq -e '.checks[] | select(.status == "fail" and (.name | test("test-skills")))' <<<"$T6B_OUT" >/dev/null 2>&1; then
  pass "T6b json arm: zero-check suite -> fail check naming it, overall fail, exit 1"
else
  fail "T6b json arm: zero-check suite -> fail check naming it, overall fail, exit 1" "exit $T6B_EXIT; output: $T6B_OUT"
fi

_reset_suites; RTC_SUITE2_SKIPONLY=1; export RTC_SUITE2_SKIPONLY
T6C_EXIT=0
T6C_OUT=$(_run_rc_test 2>&1) || T6C_EXIT=$?
if [[ "$T6C_EXIT" -eq 0 ]] && ! grep -q 'test-skills: suite exited 0' <<<"$T6C_OUT"; then
  pass "T6c a suite that reports only a SKIP line is not failed (skip status is rip-cage-ig22's)"
else
  fail "T6c a suite that reports only a SKIP line is not failed" "exit $T6C_EXIT; output: $T6C_OUT"
fi

# ---------------------------------------------------------------------------
# T7: the host beads preflight crashes with no output.
# ---------------------------------------------------------------------------
echo ""
echo "-- T7: crashed host beads preflight --"
_reset_suites
T7A_EXIT=0
T7A_OUT=$(_run_rc_test_preflight_crash human 2>&1) || T7A_EXIT=$?
if [[ "$T7A_EXIT" -ne 0 ]] && grep -Eq '^FAIL .*beads-host-dolt .*no result line' <<<"$T7A_OUT"; then
  pass "T7a human arm: crashed preflight -> FAIL beads-host-dolt line, exit non-zero"
else
  fail "T7a human arm: crashed preflight -> FAIL beads-host-dolt line, exit non-zero" "exit $T7A_EXIT; output: $T7A_OUT"
fi
T7B_EXIT=0
T7B_OUT=$(_run_rc_test_preflight_crash json 2>/dev/null) || T7B_EXIT=$?
if [[ "$T7B_EXIT" -ne 0 ]] && [[ "$(jq -r '.overall' <<<"$T7B_OUT" 2>/dev/null)" == "fail" ]] \
   && jq -e '.checks[] | select(.status == "fail" and .name == "beads-host-dolt")' <<<"$T7B_OUT" >/dev/null 2>&1; then
  pass "T7b json arm: crashed preflight -> fail beads-host-dolt check, overall fail"
else
  fail "T7b json arm: crashed preflight -> fail beads-host-dolt check, overall fail" "exit $T7B_EXIT; output: $T7B_OUT"
fi
export RTC_PREFLIGHT_LINE="FAIL  [0] beads-host-dolt — host Dolt server is not running"
T7C_EXIT=0
T7C_OUT=$(RTC_BD_ANSWER=no-bd _run_rc_test_preflight_crash human 2>&1) || T7C_EXIT=$?
if [[ "$T7C_EXIT" -eq 0 ]] && grep -Eq '^PASS .*beads-host-dolt .*no bd' <<<"$T7C_OUT"; then
  pass "T7c no bd in the image: a failing host preflight is a skip, exit 0"
else
  fail "T7c no bd in the image: a failing host preflight is a skip, exit 0" "exit $T7C_EXIT; output: $T7C_OUT"
fi
T7D_EXIT=0
T7D_OUT=$(RTC_BD_ANSWER=has-bd _run_rc_test_preflight_crash human 2>&1) || T7D_EXIT=$?
if [[ "$T7D_EXIT" -ne 0 ]] && grep -Eq '^FAIL .*beads-host-dolt .*not running' <<<"$T7D_OUT"; then
  pass "T7d bd in the image: the failing host preflight still fails rc test"
else
  fail "T7d bd in the image: the failing host preflight still fails rc test" "exit $T7D_EXIT; output: $T7D_OUT"
fi
T7E_EXIT=0
T7E_OUT=$(RTC_BD_ANSWER=no-bd _run_rc_test_preflight_crash json 2>/dev/null) || T7E_EXIT=$?
if [[ "$T7E_EXIT" -eq 0 ]] && [[ "$(jq -r '.overall' <<<"$T7E_OUT" 2>/dev/null)" == "pass" ]] \
   && jq -e '.checks[] | select(.status == "pass" and .name == "beads-host-dolt")' <<<"$T7E_OUT" >/dev/null 2>&1; then
  pass "T7e json arm: no bd in the image is a skip, overall pass"
else
  fail "T7e json arm: no bd in the image is a skip, overall pass" "exit $T7E_EXIT; output: $T7E_OUT"
fi
unset RTC_PREFLIGHT_LINE

# ---------------------------------------------------------------------------
# T8 (rip-cage-xnoq): a cage that cannot be exec'd into is not an image without
# the floor probe. Both FAIL; only the named cause differs.
# ---------------------------------------------------------------------------
echo ""
echo "-- T8: the guest answers no (probe absent) vs the exec itself fails --"
unset RTC_SUITE1_EXIT RTC_SUITE2_EXIT RTC_SUITE4_EXIT RTC_SUITE5_EXIT
T8_EXIT=0
T8_OUT=$(RTC_SUITE0_EXIT=1 _run_rc_test 2>&1) || T8_EXIT=$?
T8_LINE=$(grep 'floor: probe-present' <<<"$T8_OUT" || true)
if [[ "$T8_EXIT" -ne 0 && "$T8_LINE" == FAIL*"has no /usr/local/lib/rip-cage/floor-probe.sh"*"rc build"* ]]; then
  pass "T8a probe absent: FAIL names the image and rc build, exit non-zero"
else
  fail "T8a probe absent: FAIL names the image and rc build, exit non-zero" "exit=$T8_EXIT line=$T8_LINE"
fi
T8_EXIT=0
T8_OUT=$(RTC_EXEC_DEAD=1 _run_rc_test 2>&1) || T8_EXIT=$?
T8_LINE=$(grep 'floor: probe-present' <<<"$T8_OUT" || true)
if [[ "$T8_EXIT" -ne 0 && "$T8_LINE" == FAIL*"could not be reached"*"unverified"*"rc up <project>"* ]]; then
  pass "T8b exec fails: FAIL says the cage was not reached and names rc up, exit non-zero"
else
  fail "T8b exec fails: FAIL says the cage was not reached and names rc up, exit non-zero" "exit=$T8_EXIT line=$T8_LINE"
fi
if [[ -n "$T8_LINE" && "$T8_LINE" != *"rc build"* && "$T8_LINE" != *"this cage's image has no"* ]]; then
  pass "T8c exec fails: the line blames neither the image nor asks for a rebuild"
else
  fail "T8c exec fails: the line blames neither the image nor asks for a rebuild" "$T8_LINE"
fi
# A stopped sandbox: msb exec boots a throwaway guest and exits 0, so every suite
# would pass. The state is what fails the run.
T8_EXIT=0
T8_OUT=$(RTC_STATUS=Stopped _run_rc_test 2>&1) || T8_EXIT=$?
T8_LINE=$(grep 'floor: probe-present' <<<"$T8_OUT" || true)
if [[ "$T8_EXIT" -ne 0 && "$T8_LINE" == FAIL*"not running (state: exited)"*"rc up <project>"* ]]; then
  pass "T8d stopped cage whose execs succeed: FAIL says it is not running, exit non-zero"
else
  fail "T8d stopped cage whose execs succeed: FAIL says it is not running, exit non-zero" "exit=$T8_EXIT line=$T8_LINE"
fi

echo ""
echo "=== $((TOTAL - FAILURES))/$TOTAL passed ==="
if [[ "$FAILURES" -gt 0 ]]; then
  exit 1
fi
exit 0

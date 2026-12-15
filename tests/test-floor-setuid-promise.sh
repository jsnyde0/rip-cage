#!/usr/bin/env bash
# tests/test-floor-setuid-promise.sh -- host-tier proof for rip-cage-sk79.4:
# the floor probe's setuid-promise checks, driven on fixture text.
#
# The three properties (NoNewPrivs 0, / not nosuid, /proc without hidepid) are
# runtime state, not image content, so no broken image can carry them. This
# runs the probe's own _rc_floor_setuid_promise function, cut out of the REPO
# copy of cage/floor/floor-probe.sh, on fixture /proc/<pid>/status and mounts
# text, and asserts each refusal names its property. It also pins the one call
# line test-floor-probe-source.sh rewrites to fixtures.
#
# No docker, no msb, no bwrap.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROBE="${SCRIPT_DIR}/../cage/floor/floor-probe.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

[ -f "$PROBE" ] || { echo "FAIL: probe not found at $PROBE"; exit 1; }

FN=$(awk '/^_rc_floor_setuid_promise\(\) \{$/,/^}$/' "$PROBE")
if [ -n "$FN" ]; then pass "the probe defines _rc_floor_setuid_promise"
else fail "the probe has no _rc_floor_setuid_promise function"; echo "=== 1 FAILED ==="; exit 1; fi
if [ "$(grep -cx '_rc_floor_setuid_promise /proc/self/status /proc/self/mounts' "$PROBE")" = "1" ]; then
  pass "the probe calls it once, on its own /proc/self/status and /proc/self/mounts"
else fail "the probe's call line is not exactly '_rc_floor_setuid_promise /proc/self/status /proc/self/mounts' (once)"; fi

T=$(mktemp -d /tmp/rc-setuidpromise-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

# Measured in a live msb 0.8.5 cage (rip-cage-sk79.4 spike, 2026-12-15).
STATUS_OK='Name:	bash
Umask:	0022
State:	R (running)
NoNewPrivs:	0
Seccomp:	0'
ROOT_OK='overlay / overlay rw,relatime,lowerdir=/.msb/rootfs/lower,upperdir=/.msb/rootfs/upperfs/upper,workdir=/.msb/rootfs/upperfs/work,uuid=on 0 0'
PROC_OK='proc /proc proc rw,nosuid,nodev,noexec,relatime 0 0'
OTHER='tmpfs /tmp tmpfs rw,nosuid,nodev 0 0'

# run STATUS_TEXT MOUNTS_TEXT: run the function in a fresh shell; sets OUT.
run() {
  printf '%s\n' "$1" > "$T/status"
  printf '%s\n' "$2" > "$T/mounts"
  OUT=$(bash -c '
    check() { echo "$2 $1${3:+ — $3}"; }
    eval "$1"
    _rc_floor_setuid_promise "$2" "$3"' rc-fixture "$FN" "$T/status" "$T/mounts" 2>/dev/null)
}
# expect pass|fail PROP [DETAIL] -- exactly one line for PROP, of that verdict.
expect() {
  local _want="$1" _prop="$2" _detail="${3:-}" _lines
  _lines=$(printf '%s\n' "$OUT" | grep -F " ${_prop}")
  if [ "$(printf '%s\n' "$_lines" | grep -c .)" = "1" ] && printf '%s' "$_lines" | grep -q "^${_want} " \
     && { [ -z "$_detail" ] || printf '%s' "$_lines" | grep -qF -- "$_detail"; }; then
    pass "${CASE}: ${_prop} → ${_want}${_detail:+ (${_detail})}"
  else
    # shellcheck disable=SC2016 # the single quotes are literal text in a message
    fail "${CASE}: expected ${_prop} to ${_want}${_detail:+ naming '${_detail}'}; got: ${_lines:-<no line>}"
  fi
}

CASE="measured cage"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK" "$OTHER")"
expect pass "setuid-promise NoNewPrivs"
expect pass "setuid-promise / not nosuid"
expect pass "setuid-promise /proc no hidepid"

CASE="NoNewPrivs 1"
run "${STATUS_OK/NoNewPrivs:	0/NoNewPrivs:	1}" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK")"
expect fail "setuid-promise NoNewPrivs" "NoNewPrivs is 1"
expect pass "setuid-promise / not nosuid"

CASE="no NoNewPrivs line"
run "$(printf '%s\n' "$STATUS_OK" | grep -v NoNewPrivs)" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK")"
expect fail "setuid-promise NoNewPrivs" "no NoNewPrivs line"

CASE="/ nosuid"
run "$STATUS_OK" "$(printf '%s\n' 'overlay / overlay rw,nosuid,relatime 0 0' "$PROC_OK")"
expect fail "setuid-promise / not nosuid" "/ is mounted nosuid"
expect pass "setuid-promise NoNewPrivs"

CASE="/ nosuid as the last option"
run "$STATUS_OK" "$(printf '%s\n' 'overlay / overlay rw,relatime,nosuid 0 0' "$PROC_OK")"
expect fail "setuid-promise / not nosuid" "/ is mounted nosuid"

CASE="/ remounted nosuid on top"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK" 'overlay / overlay ro,nosuid 0 0')"
expect fail "setuid-promise / not nosuid" "/ is mounted nosuid"

CASE="a nosuid / underneath, covered by a suid /"
run "$STATUS_OK" "$(printf '%s\n' 'rootfs / rootfs rw,nosuid 0 0' "$ROOT_OK" "$PROC_OK")"
expect pass "setuid-promise / not nosuid"

CASE="nosuid elsewhere only"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK" 'tmpfs /run tmpfs rw,nosuid 0 0' 'x /root2 ext4 rw,nosuid 0 0')"
expect pass "setuid-promise / not nosuid"

CASE="no / entry"
run "$STATUS_OK" "$(printf '%s\n' "$PROC_OK" "$OTHER")"
expect fail "setuid-promise / not nosuid" "no / entry"

CASE="/proc hidepid=2"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" 'proc /proc proc rw,nosuid,nodev,noexec,relatime,hidepid=2 0 0')"
expect fail "setuid-promise /proc no hidepid" "hidepid=2"
expect pass "setuid-promise / not nosuid"

CASE="/proc hidepid=invisible first"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" 'proc /proc proc hidepid=invisible,rw 0 0')"
expect fail "setuid-promise /proc no hidepid" "hidepid=invisible"

CASE="/proc remounted with hidepid on top"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK" 'proc /proc proc rw,hidepid=ptraceable 0 0')"
expect fail "setuid-promise /proc no hidepid" "hidepid=ptraceable"

CASE="hidepid on another proc mount only"
run "$STATUS_OK" "$(printf '%s\n' "$ROOT_OK" "$PROC_OK" 'proc /run/p proc rw,hidepid=2 0 0')"
expect pass "setuid-promise /proc no hidepid"

CASE="no /proc entry"
run "$STATUS_OK" "$ROOT_OK"
expect fail "setuid-promise /proc no hidepid" "no /proc entry"

CASE="unreadable inputs"
OUT=$(bash -c '
  check() { echo "$2 $1${3:+ — $3}"; }
  eval "$1"
  _rc_floor_setuid_promise /nonexistent/status /nonexistent/mounts' rc-fixture "$FN" 2>/dev/null)
expect fail "setuid-promise NoNewPrivs"
expect fail "setuid-promise / not nosuid"
expect fail "setuid-promise /proc no hidepid"

if [ "$FAILURES" -eq 0 ]; then echo "=== all setuid-promise fixture cases PASS ==="; exit 0; fi
echo "=== ${FAILURES} setuid-promise fixture case(s) FAILED ==="; exit 1

#!/usr/bin/env bash
# tests/test-launch-declared.sh -- host-tier proof for rip-cage-sk79.5.7
# (rip-cage-sk79 D1, D2): rc up starts declared-user entries after init, as
# guest root dropping straight to each user.
#   L1 the launcher's refusals, start-nothing-on-a-bad-declaration, and its
#      exact privilege-drop argv (tests/launch-declared-check.py)
#   L2 rc up runs it after a successful init, as root, PATH-proof, with msb's
#      environment kept; a failed init skips it; a failed launch fails the boot
#   L3 run-declared is baked root-owned 0555 and guard-pinned
# The in-cage half (uid, capabilities, restart, relaunch) is the fresh-cage
# drive in the bead's ship-record (rip-cage-sk79.5.7 / .9).
# shellcheck disable=SC2016  # single-quoted literals are deliberate
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LAUNCHER="${REPO_ROOT}/share/rip-cage/guest-launch-declared.py"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-launch-XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

echo "=== L1: the launcher's refusals and privilege drop ==="
if out=$(python3 -I "${SCRIPT_DIR}/launch-declared-check.py" "$LAUNCHER" 2>&1); then
  pass "L1: $(printf '%s\n' "$out" | tail -1)"
else fail "L1: $out"; fi

echo "=== L2: rc up runs the launcher after a successful init ==="
_drive() {
  FAIL_STEP="$1" bash -c '
    source "$1" >/dev/null 2>&1
    LOG="$2"
    OUTPUT_FORMAT=text
    _UP_GUEST_FILE_COVERS=()
    log() { :; }
    msb() {
      printf "%s\n" "$*" | tr "\n" " " >> "$LOG"; printf "\n" >> "$LOG"
      local step=""
      case "$*" in
        *guest-launch-declared.py*) step=launch ;;
        *"-- /bin/bash /usr/local/bin/init-rip-cage.sh"*) step=init ;;
      esac
      [[ -n "$step" && "$step" == "${FAIL_STEP:-}" ]] && return 1
      return 0
    }
    _up_init_container cage
    echo "INIT_OK=$_UP_INIT_OK" >> "$LOG"
  ' _ "${REPO_ROOT}/rc" "$T/calls.log" >/dev/null 2>"$T/drive.err"
}
_steps() {
  local l
  while IFS= read -r l; do
    case "$l" in
      *guest-launch-declared.py*) echo launch ;;
      *"-- /bin/bash /usr/local/bin/init-rip-cage.sh"*) echo init ;;
      INIT_OK=*) echo "$l" ;;
    esac
  done < "$T/calls.log" | tr '\n' ' '
}
: > "$T/calls.log"; _drive ""
got=$(_steps)
if [[ "$got" == "init launch INIT_OK=true " ]]; then pass "L2: init, then the launcher"
else fail "L2: order was: $got ($(cat "$T/drive.err"))"; fi
line=$(grep -F 'guest-launch-declared.py' "$T/calls.log" | head -1)
want='exec cage -u root -w / -- /usr/bin/env PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/python3 -I -c '
if [[ "$line" == "$want"* ]]; then
  pass "L2: the launcher runs as root, cwd /, fixed PATH, /usr/bin/python3 -I -c, environment kept"
else fail "L2: launcher argv: ${line:0:200}"; fi
: > "$T/calls.log"; _drive init
got=$(_steps)
if [[ "$got" == "init INIT_OK=false " ]]; then pass "L2: a failed init starts no declared-user entry"
else fail "L2: after a failed init: $got"; fi
: > "$T/calls.log"; _drive launch
got=$(_steps)
if [[ "$got" == "init launch INIT_OK=false " ]] && grep -q 'declared-user' "$T/drive.err"; then
  pass "L2: a failed launch fails the boot, named"
else fail "L2: after a failed launch: $got ($(cat "$T/drive.err"))"; fi

echo "=== L3: run-declared is baked root-owned and guard-pinned ==="
if grep -qE '^COPY --chmod=0555 cage/init/run-declared /usr/local/lib/rip-cage/run-declared' "${REPO_ROOT}/cage/Dockerfile"; then
  pass "L3: Dockerfile bakes run-declared 0555"
else fail "L3: no Dockerfile COPY of run-declared"; fi
if grep -qx '  /usr/local/lib/rip-cage/run-declared' <<<"$(sed -n '/^_rc_floor_guard_paths=(/,/^)/p' "${REPO_ROOT}/cage/floor/floor-probe.sh")"; then
  pass "L3: floor probe guard-pins run-declared"
else fail "L3: run-declared not in _rc_floor_guard_paths"; fi
if bash -n "${REPO_ROOT}/cage/init/run-declared" && grep -q '_rc_start_daemons "\$_desc" "\$_name"' "${REPO_ROOT}/cage/init/run-declared"; then
  pass "L3: run-declared parses and starts only its named entry from daemon-lib"
else fail "L3: run-declared does not parse or does not call _rc_start_daemons with its name"; fi

echo "=== L4: rc test runs the declared-user live checks (rip-cage-sk79.5.9) ==="
TS="${REPO_ROOT}/cli/test.sh"
if grep -qF '_msb_exec_root "$name" -- /usr/bin/python3 -I -c "$dl_text" root' "$TS" \
   && grep -qF '_msb_exec -w / "$name" -- /usr/bin/python3 -I -c "$dl_text" agent' "$TS"; then
  pass "L4: once as guest root PATH-proof, once as agent from /, both /usr/bin/python3 -I"
else fail "L4: cli/test.sh does not run guest-declared-checks.py as root and as agent"; fi
if python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "${REPO_ROOT}/share/rip-cage/guest-declared-checks.py"; then
  pass "L4: share/rip-cage/guest-declared-checks.py parses"
else fail "L4: guest-declared-checks.py does not parse"; fi

echo "=== test-launch-declared.sh: ${FAILURES} failure(s) ==="
[ "$FAILURES" -eq 0 ]

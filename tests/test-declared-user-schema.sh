#!/usr/bin/env bash
# tests/test-declared-user-schema.sh -- host-tier proof for rip-cage-sk79.5.4
# (rip-cage-sk79 D1, D2): the boot descriptor's optional `user` key on
# daemons[] and multiplexers[], and init's half of it.
#   S1 rc-boot-merge refuses tools[].user (a tool runs as agent, never another user)
#   S2 rc-boot-merge refuses a non-string or empty user on daemons/multiplexers
#   S3 rc-boot-merge carries daemons[].user and multiplexers[].user through
#   S4 init's daemon block starts no entry carrying user, and says so
#   S5 the shared library started for ONE named entry starts only that entry
#      (the run-declared supervisor's call shape)
#   S6 init's multiplexer start skips a selected multiplexer carrying user
#   S7 the library is its own file, baked root-owned, and guard-pinned
# The in-cage halves (who starts the entry, as which uid) are rip-cage-sk79.5.7's.
# shellcheck disable=SC2016  # single-quoted literals are deliberate
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
MERGE="${REPO_ROOT}/cage/boot/rc-boot-merge"
INIT_SCRIPT="${REPO_ROOT}/cage/init/init-rip-cage.sh"
LIB="${REPO_ROOT}/cage/init/daemon-lib.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

if ! command -v jq >/dev/null 2>&1; then echo "SKIP: jq not on PATH"; exit 0; fi

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-dusr-XXXXXX") || exit 1
cleanup() {
  local _f
  for _f in "$T"/run*/*.supervisor.pid "$T"/run*/*.pid; do
    [ -f "$_f" ] && kill "$(cat "$_f")" 2>/dev/null
  done
  rm -rf "$T"
}
trap cleanup EXIT

_m() { printf '%s\n' "$1" > "$T/frag.json"; rm -f "$T/boot.json"; cp "${REPO_ROOT}/cage/boot/boot.json" "$T/boot.json"
       RC_BOOT_DESCRIPTOR="$T/boot.json" sh "$MERGE" "$T/frag.json" >/dev/null 2>"$T/merge.err"; echo $?; }

echo "=== S1/S2/S3: rc-boot-merge and the user key ==="
r=$(_m '{"tools":[{"name":"x","user":"svc"}]}')
if [ "$r" -ne 0 ] && grep -q 'tools\[\].user' "$T/merge.err"; then pass "S1: tools[].user refused, naming the field"
else fail "S1: tools[].user not refused (rc=$r): $(cat "$T/merge.err")"; fi
for bad in '{"daemons":[{"name":"d","start":"s","health":"h","user":""}]}' \
           '{"daemons":[{"name":"d","start":"s","health":"h","user":7}]}' \
           '{"multiplexers":[{"name":"m","start":"s","attach":"a","user":["svc"]}]}'; do
  r=$(_m "$bad")
  if [ "$r" -ne 0 ] && grep -q 'user' "$T/merge.err"; then pass "S2: refused $bad"
  else fail "S2: not refused (rc=$r): $bad"; fi
done
r=$(_m '{"daemons":[{"name":"d","start":"s","health":"h","user":"svc"}],"multiplexers":[{"name":"m","start":"s","attach":"a","user":"svc"}]}')
if [ "$r" -eq 0 ] && [ "$(jq -r '.daemons[0].user + "," + .multiplexers[0].user' "$T/boot.json")" = "svc,svc" ]; then
  pass "S3: daemons[].user and multiplexers[].user carried through"
else fail "S3: user not carried (rc=$r): $(cat "$T/merge.err")"; fi

# A fake daemon: records one line per start and sleeps.
mkdir -p "$T/bin"
printf '#!/bin/sh\necho start >> "$1"\nexec sleep 30\n' > "$T/bin/fake-daemon"
chmod +x "$T/bin/fake-daemon"
if ! command -v timeout >/dev/null 2>&1; then
  printf '#!/bin/sh\nexec perl -e '"'"'alarm shift; exec @ARGV or exit 127'"'"' "$@"\n' > "$T/bin/timeout"
  chmod +x "$T/bin/timeout"
fi
jq -n --arg d "$T/bin/fake-daemon" --arg w "$T" '{
  daemons: [
    { name: "plain", start: "exec \($d) \($w)/plain.count", health: "test -f \($w)/plain.count" },
    { name: "owned", user: "svc", start: "exec \($d) \($w)/owned.count", health: "test -f \($w)/owned.count" }
  ],
  multiplexers: [
    { name: "plainmux", start: "echo started > \($w)/plainmux.mark", attach: "true" },
    { name: "ownedmux", user: "svc", start: "echo started > \($w)/ownedmux.mark", attach: "true" }
  ]
}' > "$T/desc.json"

# _drive RUN_DIR [ONLY] -- the daemon block, in its own bash, like init runs it.
_drive() {
  mkdir -p "$1"
  bash -c '
    set -euo pipefail
    export PATH="$1/bin:$PATH" RC_DAEMON_RUN_DIR="$2"
    RC_INIT_LIB_ONLY=1 source "$3"
    _rc_start_daemons "$4" ${5:+"$5"}
  ' _ "$T" "$1" "$INIT_SCRIPT" "$T/desc.json" "${2:-}" >"$1.log" 2>&1
}

echo "=== S4: init's daemon block skips entries carrying user ==="
_drive "$T/run1"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$T/plain.count" ] && [ ! -f "$T/owned.count" ] \
   && grep -q "daemon 'owned'.*user svc" "$T/run1.log"; then
  pass "S4: plain started, owned skipped and named"
else fail "S4: rc=$rc plain=$([ -f "$T/plain.count" ] && echo y) owned=$([ -f "$T/owned.count" ] && echo y): $(cat "$T/run1.log")"; fi
for _f in "$T"/run1/*.pid; do [ -f "$_f" ] && kill "$(cat "$_f")" 2>/dev/null; done
rm -f "$T/plain.count" "$T/owned.count"

echo "=== S5: the library started for one named entry starts only that one ==="
_drive "$T/run2" owned; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$T/owned.count" ] && [ ! -f "$T/plain.count" ] \
   && [ -f "$T/run2/rip-cage-daemon-owned.pid" ]; then
  pass "S5: only 'owned' started, pidfile in the given run dir"
else fail "S5: rc=$rc: $(cat "$T/run2.log")"; fi
_drive "$T/run3" nosuch; rc=$?
if [ "$rc" -ne 0 ] && grep -q "nosuch" "$T/run3.log"; then pass "S5: an undeclared name fails loud"
else fail "S5: undeclared name rc=$rc: $(cat "$T/run3.log")"; fi

echo "=== S6: init's multiplexer start skips a multiplexer carrying user ==="
_mux() {
  bash -c '
    set -euo pipefail
    RC_INIT_LIB_ONLY=1 source "$1"
    _rc_start_multiplexer "$2" "$3"
  ' _ "$INIT_SCRIPT" "$T/desc.json" "$1" >"$T/mux-$1.log" 2>&1
}
_mux plainmux; r1=$?
_mux ownedmux; r2=$?
if [ "$r1" -eq 0 ] && [ -f "$T/plainmux.mark" ]; then pass "S6: a plain multiplexer still starts"
else fail "S6: plainmux rc=$r1: $(cat "$T/mux-plainmux.log")"; fi
if [ "$r2" -eq 0 ] && [ ! -f "$T/ownedmux.mark" ] && grep -q "user svc" "$T/mux-ownedmux.log"; then
  pass "S6: a user multiplexer is left to rc up, and init says so"
else fail "S6: ownedmux rc=$r2 mark=$([ -f "$T/ownedmux.mark" ] && echo y): $(cat "$T/mux-ownedmux.log")"; fi

echo "=== S7: the library is baked root-owned and guard-pinned ==="
if [ -f "$LIB" ] && grep -q '^_rc_start_daemons()' "$LIB" && ! grep -q '^_rc_start_daemons()' "$INIT_SCRIPT"; then
  pass "S7: daemon code lives in cage/init/daemon-lib.sh, not copied into init"
else fail "S7: cage/init/daemon-lib.sh missing or init still defines _rc_start_daemons"; fi
if grep -qE '^COPY --chmod=0444 cage/init/daemon-lib.sh /usr/local/lib/rip-cage/daemon-lib.sh' "${REPO_ROOT}/cage/Dockerfile"; then
  pass "S7: Dockerfile bakes it at /usr/local/lib/rip-cage/daemon-lib.sh 0444"
else fail "S7: no Dockerfile COPY of daemon-lib.sh"; fi
if grep -qx '  /usr/local/lib/rip-cage/daemon-lib.sh' <<<"$(sed -n '/^_rc_floor_guard_paths=(/,/^)/p' "${REPO_ROOT}/cage/floor/floor-probe.sh")"; then
  pass "S7: floor probe guard-pins it"
else fail "S7: daemon-lib.sh not in _rc_floor_guard_paths"; fi

echo ""
if [ "$FAILURES" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$FAILURES FAILURE(S)"; exit 1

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

echo "=== S8: rc-boot-merge appends users[] (rip-cage-sk79.19) ==="
# _m2 FIRST SECOND -- two fragments merged in turn onto a fresh base descriptor;
# prints the exit status of the second merge.
_m2() {
  printf '%s\n' "$1" > "$T/frag1.json"; printf '%s\n' "$2" > "$T/frag2.json"
  rm -f "$T/boot.json"; cp "${REPO_ROOT}/cage/boot/boot.json" "$T/boot.json"
  RC_BOOT_DESCRIPTOR="$T/boot.json" sh "$MERGE" "$T/frag1.json" >/dev/null 2>"$T/merge.err" || { echo first-failed; return; }
  RC_BOOT_DESCRIPTOR="$T/boot.json" sh "$MERGE" "$T/frag2.json" >/dev/null 2>"$T/merge.err"; echo $?
}
_users() { jq -c '.users' "$T/boot.json"; }
r=$(_m2 '{"users":[{"name":"owner","paths":["/usr/local/bin/door"]}]}' '{"users":[{"name":"second"}]}')
if [ "$r" = 0 ] && [ "$(_users)" = '[{"name":"owner","paths":["/usr/local/bin/door"]},{"name":"second"}]' ]; then
  pass "S8: two fragments' users[] entries are both carried"
else fail "S8: rc=$r users=$(_users): $(cat "$T/merge.err")"; fi
r=$(_m2 '{"daemons":[]}' '{"tools":[]}')
if [ "$r" = 0 ] && [ "$(_users)" = '[]' ]; then pass "S8: fragments without users[] leave it empty"
else fail "S8: rc=$r users=$(_users): $(cat "$T/merge.err")"; fi

echo "=== S9: rc-boot-merge refuses a malformed users[] ==="
for bad in '{"users":{"name":"owner"}}' \
           '{"users":null}' \
           '{"users":["owner"]}' \
           '{"users":[{}]}' \
           '{"users":[{"paths":["/a"]}]}' \
           '{"users":[{"name":""}]}' \
           '{"users":[{"name":7}]}' \
           '{"users":[{"name":"Owner X"}]}' \
           '{"users":[{"name":"owner\n"}]}' \
           '{"users":[{"name":"owner","path":["/a"]}]}' \
           '{"users":[{"name":"owner","paths":"/a"}]}' \
           '{"users":[{"name":"owner","paths":null}]}' \
           '{"users":[{"name":"owner","paths":[7]}]}' \
           '{"users":[{"name":"owner","paths":[""]}]}' \
           '{"users":[{"name":"owner","paths":["rel/x"]}]}' \
           '{"users":[{"name":"owner","paths":["/"]}]}' \
           '{"users":[{"name":"owner","paths":["/a/"]}]}' \
           '{"users":[{"name":"owner","paths":["/a//b"]}]}' \
           '{"users":[{"name":"owner","paths":["/a/./b"]}]}' \
           '{"users":[{"name":"owner","paths":["/a/.."]}]}' \
           '{"users":[{"name":"owner","paths":["/a\nb"]}]}'; do
  r=$(_m "$bad")
  if [ "$r" -ne 0 ] && grep -q 'users' "$T/merge.err"; then pass "S9: refused $bad"
  else fail "S9: not refused (rc=$r): $bad: $(cat "$T/merge.err")"; fi
done
r=$(_m '{"users":[{"name":"owner","paths":["/opt/a..b/.hidden","/usr/local/bin/door"]}]}')
if [ "$r" -eq 0 ]; then pass "S9: dots inside a component are fine"
else fail "S9: a sound paths list was refused: $(cat "$T/merge.err")"; fi

echo "=== S10/S11: a name declared twice ==="
r=$(_m2 '{"users":[{"name":"owner","paths":["/a"]}]}' '{"users":[{"name":"owner","paths":["/b"]}]}')
if [ "$r" != 0 ] && [ "$r" != first-failed ] && grep -q 'owner' "$T/merge.err" \
   && [ "$(_users)" = '[{"name":"owner","paths":["/a"]}]' ]; then
  pass "S10: different paths across fragments refused, descriptor untouched"
else fail "S10: rc=$r users=$(_users): $(cat "$T/merge.err")"; fi
r=$(_m '{"users":[{"name":"owner","paths":["/a"]},{"name":"owner"}]}')
if [ "$r" -ne 0 ] && grep -q 'owner' "$T/merge.err"; then pass "S10: different paths within one fragment refused"
else fail "S10: in-fragment conflict not refused (rc=$r)"; fi
r=$(_m2 '{"users":[{"name":"owner","paths":["/a"]}]}' '{"users":[{"name":"owner","paths":["/a"]}]}')
if [ "$r" = 0 ] && [ "$(_users)" = '[{"name":"owner","paths":["/a"]}]' ]; then
  pass "S11: the identical entry twice merges into one"
else fail "S11: rc=$r users=$(_users): $(cat "$T/merge.err")"; fi

echo "=== S12: rc test's live checks cover users[] (guest-declared-checks.py) ==="
# _dc MODE DESCRIPTOR_JSON -- run the checks with no process for any user and a
# locked shadow entry for 'owner'; sets OUT, DRC.
_dc() {
  printf '%s\n' "$2" > "$T/dc.json"
  OUT=$(python3 -I - "${REPO_ROOT}/share/rip-cage/guest-declared-checks.py" "$T/dc.json" "$1" 2>&1 <<'PY'
import io, pwd, sys, types
g = {"__name__": "dc"}
with open(sys.argv[1]) as f:
    exec(compile(f.read(), "dc", "exec"), g)
g["DESCRIPTOR"] = sys.argv[2]
pwd.getpwnam = lambda u: types.SimpleNamespace(pw_uid=1000 if u == "agent" else 4242, pw_gid=1000 if u == "agent" else 4242)
g["procs"] = lambda uid: []
g["open"] = lambda p, *a: io.StringIO("owner:!:1::::::\n") if p == "/etc/shadow" else open(p, *a)
sys.argv = ["dc", sys.argv[3]]
sys.exit(g["main"]())
PY
  )
  DRC=$?
}
_dc root '{"users":[{"name":"owner"}]}'
if [ "$DRC" -eq 0 ] && grep -q '^SKIP .*declared-live: owner processes — .*users\[\]' <<<"$OUT" \
   && grep -q '^PASS .*declared-live: owner password locked' <<<"$OUT" && ! grep -q '^FAIL' <<<"$OUT"; then
  pass "S12: root mode checks a users[]-only owner's password and says why it skips processes"
else fail "S12: root mode rc=$DRC: $OUT"; fi
_dc agent '{"users":[{"name":"owner"}]}'
if [ "$DRC" -eq 0 ] && grep -q '^SKIP .*declared-live: owner isolation.*users\[\]' <<<"$OUT" && ! grep -q '^FAIL' <<<"$OUT"; then
  pass "S12: agent mode says why it skips a users[]-only owner"
else fail "S12: agent mode rc=$DRC: $OUT"; fi
_dc root '{"users":[{"name":"owner"}],"daemons":[{"name":"d","user":"owner"}]}'
if [ "$DRC" -eq 1 ] && grep -q '^FAIL .*declared-live: owner running' <<<"$OUT" \
   && [ "$(grep -c 'password locked' <<<"$OUT")" = 1 ]; then
  pass "S12: an owner an entry also names still needs a process, and is checked once"
else fail "S12: entry-named owner rc=$DRC: $OUT"; fi
_dc root '{"users":[]}'
if [ "$DRC" -eq 0 ] && [ -z "$OUT" ]; then pass "S12: no declared user, no output"
else fail "S12: empty users[] rc=$DRC: $OUT"; fi

echo ""
if [ "$FAILURES" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$FAILURES FAILURE(S)"; exit 1

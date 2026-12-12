#!/usr/bin/env bash
# test-cage-lookup-foreign.sh -- rip-cage-n7kw.14. Host-tier, stubbed msb, no VM.
#
# Live tests exec and `rm -rf` inside the cage they resolve. They used to
# auto-pick the first running sandbox, and took a switch-desk `desk-*` one. No
# marker can tell a TEST cage from an operator's real cage, so suites now
# resolve a cage ONLY from an explicit pin (RC_TEST_CONTAINER / RC_TEST_CAGE):
# unset SKIPs naming the variable, and a pin naming a non-rip-cage sandbox
# (rip-cage* image + rc.source.path label, see cage_is_rip_cage) is refused.
#
#   L1  cage_is_rip_cage: foreign (labelled, rc.managed) desk sandbox refused
#   L2  scratch images (rip-cage-release:live, ghcr.io/x/rip-cage:1.0) accepted
#   L3  rip-cage image WITHOUT rc.source.path refused; non-rip repo basename refused
#   L4  cage_require_pinned: foreign pin refused (rc 1, clear stderr); cage ok
#   L5  real callers, no pin, a running rip-cage cage present -> SKIP, exit 0
#   L6  real callers, pin = desk-x -> REFUSED, exit 1
#   L7  no `msb exec` was ever issued (the stub logs any)

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/rc-n7kw14-XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
export STUB_DIR="$WORK/stub"; mkdir -p "$STUB_DIR"
: > "$STUB_DIR/exec.log"

# Stub msb: `list` and `inspect <n>` answer from $STUB_DIR; anything else
# (exec in particular) is logged and fails.
cat > "$WORK/bin/msb" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  list) cat "$STUB_DIR/list.json" ;;
  inspect) f="$STUB_DIR/inspect-$2.json"; [[ -f "$f" ]] && cat "$f" || exit 1 ;;
  *) echo "$*" >> "$STUB_DIR/exec.log"; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin/msb"
# Stub docker as absent/failing, so L5/L6 prove the pin check runs before any
# docker or image guard and the result never depends on the host's images.
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/docker"; chmod +x "$WORK/bin/docker"
export PATH="$WORK/bin:$PATH"

# sbx <name> <image> <status> <labelled:yes|no> -- one list row + inspect file
ROWS=()
sbx() {
  ROWS+=("{\"name\":\"$1\",\"image\":\"$2\",\"status\":\"$3\",\"created_at\":\"x\"}")
  if [[ "$4" == yes ]]; then
    echo "{\"config\":{\"labels\":{\"rc.source.path\":\"/h/$1\",\"rc.managed\":\"true\"}}}" > "$STUB_DIR/inspect-$1.json"
  else
    echo '{"config":{"labels":{}}}' > "$STUB_DIR/inspect-$1.json"
  fi
}
publish() { (IFS=,; echo "[${ROWS[*]}]") > "$STUB_DIR/list.json"; ROWS=(); }

is_cage() { bash -c 'source "$1/_cage-lookup-lib.sh"; cage_is_rip_cage "$2"' _ "$SCRIPT_DIR" "$1"; }

sbx desk-sd48af98 switch-desk:9d5a56b86e5b5085 Running yes
sbx mycage rip-cage:latest Running yes
sbx rel rip-cage-release:live Running yes
sbx pub ghcr.io/jsnyde0/rip-cage:1.2.3 Running yes
sbx other myreg/notrip-cage:1 Running yes
sbx bare rip-cage:latest Running no
publish

if is_cage desk-sd48af98; then fail "L1: foreign desk sandbox accepted"; else pass "L1: foreign desk-* sandbox (all rc.* labels) refused"; fi
for n in mycage rel pub; do
  if is_cage "$n"; then pass "L2: $n accepted"; else fail "L2: $n refused"; fi
done
for n in bare other ghost; do
  if is_cage "$n"; then fail "L3: $n accepted"; else pass "L3: $n refused"; fi
done

out=$(bash -c 'source "$1/_cage-lookup-lib.sh"; cage_require_pinned desk-x' _ "$SCRIPT_DIR" 2>&1); rc=$?
if [[ $rc -ne 0 && "$out" == *"REFUSED"* && "$out" == *"desk-x"* && "$out" == *"not a rip-cage cage"* ]]; then
  pass "L4: pinned desk-x refused with a clear message"
else fail "L4: foreign pin" "rc=$rc $out"; fi
out=$(bash -c 'source "$1/_cage-lookup-lib.sh"; cage_require_pinned mycage' _ "$SCRIPT_DIR" 2>&1); rc=$?
if [[ $rc -eq 0 && -z "$out" ]]; then pass "L4: pinned rip-cage cage accepted"; else fail "L4: good pin" "rc=$rc $out"; fi

# L5/L6: the real suites against the stub fleet. mycage (a rip-cage cage) is
# running, so a suite that still auto-picked would resolve it and call msb exec.
for f in test-cc-dcg-managed-settings test-cc-managed-settings-probe test-pi-no-extensions; do
  out=$(RC_TEST_CONTAINER="" bash "$SCRIPT_DIR/$f.sh" 2>&1); rc=$?
  if [[ $rc -eq 0 && "$out" == *"SKIP: no cage pinned"* && "$out" == *"RC_TEST_CONTAINER"* ]]; then
    pass "L5: $f.sh with no pin SKIPs (exit 0) naming RC_TEST_CONTAINER"
  else fail "L5: $f.sh" "rc=$rc $(printf '%s' "$out" | tail -3)"; fi
  out=$(RC_TEST_CONTAINER=desk-sd48af98 bash "$SCRIPT_DIR/$f.sh" 2>&1); rc=$?
  if [[ $rc -eq 1 && "$out" == *"REFUSED"* ]]; then
    pass "L6: $f.sh with RC_TEST_CONTAINER=desk-sd48af98 refused (exit 1)"
  else fail "L6: $f.sh" "rc=$rc $(printf '%s' "$out" | tail -3)"; fi
done
# test-claude-concurrency gates on a docker image before it resolves a cage, and
# the other two need more fixture, so those are checked statically: no
# auto-pick, and the pin goes through the lib.
for f in test-claude-concurrency test-pi-install test-security-hardening; do
  if ! grep -q 'cage_names_running' "$SCRIPT_DIR/$f.sh" && grep -q 'cage_require_pinned\|cage_is_rip_cage' "$SCRIPT_DIR/$f.sh"; then
    pass "L5/L6: $f.sh has no auto-pick and checks its pin through the lib"
  else fail "L5/L6: $f.sh" "auto-pick or unchecked pin"; fi
done
if ! grep -q 'cage_names_running()' "$SCRIPT_DIR/_cage-lookup-lib.sh"; then pass "L5: cage_names_running is gone from the lib"; else fail "L5: cage_names_running still defined"; fi

if [[ ! -s "$STUB_DIR/exec.log" ]]; then pass "L7: no msb exec issued"; else fail "L7: stub saw non-list/inspect call" "$(cat "$STUB_DIR/exec.log")"; fi

echo ""
echo "Results: $((TOTAL - FAILURES))/$TOTAL passed"
[[ $FAILURES -eq 0 ]]

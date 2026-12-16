#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && pass || fail is the file idiom; single-quoted stub bodies expand at stub run time
# tests/test-doctor-transcript-persistence.sh -- unit tests for `rc doctor`'s
# transcript-persistence probe, _doctor_format_transcript_persistence_probe
# NAME (cli/doctor.sh; rip-cage-aa4t, generic since rip-cage-n7kw.16.3).
#
# Reports whether every state dir the cage's image declares (boot descriptor
# tools[].state; here the claude recipe's, as the stock image carries it in
# cage/boot/boot.json) is host-bound on the live cage. Non-fatal either way:
# OK when bound, WARN (never FAIL) when not, INFO when it cannot tell.
#
# `msb` is stubbed via a PATH shim and the descriptor read via a function
# override -- host-only, no live cage, no image.
#
# Coverage:
#   T1  the template's narrowed rows -> OK, names the dirs
#   T2  only /workspace bound -> WARN (not FAIL), names both dirs, the
#       `rc up` recreate remedy, and that the recreate would lose state
#   T3  msb inspect fails -> INFO, not WARN/FAIL
#   T4  projects/<other key> -> OK: the wrong-key shape is the claude hook's to
#       name at boot now (examples/claude/init.d/10-claude), not rc's
#   T5  whole ~/.claude -> OK (persisted); the UNSUPPORTED-shape warning moved
#       to the claude hook's boot output (rip-cage-n7kw.16.3, stamped)
#   T6  descriptor unreadable -> INFO
#   T7  image declares tools but no tool has a state key -> WARN naming rc
#       build (an image built before tools[].state: its boot step may keep
#       state on the overlay; rip-cage-n7kw.16.3 review R1)
#   T8  no tools at all -> OK, says nothing is declared
#   T9  a tool declares "state": [] (keeps none) -> OK
#   T10 malformed descriptor -> INFO, never "declares nothing" (review R3)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${RC_UNDER_TEST:-${SCRIPT_DIR}/../rc}"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

echo "=== test-doctor-transcript-persistence.sh ==="

STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dtp-stub-XXXXXX")
trap 'rm -rf "$STUB_DIR"' EXIT
# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
DESC="$STUB_DIR/default-boot.json"
rc_default_descriptor "$DESC" || exit 1
printf '{"tools":[{"name":"claude"}]}\n' > "${STUB_DIR}/nostate.json"
printf '{"daemons":[]}\n' > "${STUB_DIR}/notools.json"
printf '{"tools":[{"name":"faketool","state":[]}]}\n' > "${STUB_DIR}/emptystate.json"
printf '{"tools":[{"name":"claude","state":["/home/agent/.claude/projects"\n' > "${STUB_DIR}/malformed.json"

# probe MOUNTS_JSON|FAIL [DESC_FILE] -> OUT
probe() {
  if [[ "$1" == FAIL ]]; then
    printf '#!/usr/bin/env bash\nexit 1\n' > "${STUB_DIR}/msb"
  else
    printf '#!/usr/bin/env bash\n[[ "$1" == inspect ]] && { cat <<'"'"'J'"'"'\n{"status":"Running","config":{"mounts":[%s]}}\nJ\nexit 0; }\nexit 1\n' "$1" > "${STUB_DIR}/msb"
  fi
  chmod +x "${STUB_DIR}/msb"
  OUT=$(PATH="${STUB_DIR}:$PATH" D="${2:-$DESC}" bash -c '
    source "$1"
    _up_read_boot_descriptor() { [[ -r "$D" ]] && cat "$D"; }
    _doctor_format_transcript_persistence_probe c' _ "$RC" 2>/dev/null)
}

P=/home/agent/.claude/projects
S=/home/agent/.claude/sessions
PI=/home/agent/.pi/agent/sessions
# pi's sessions row (rip-cage-78m3): the stock image declares it too, so every
# case that tests a claude shape carries it.
PIROW='{"type":"bind","host":"/h/.pi/agent/sessions/--ws--","guest":"'"$PI"'/--workspace--"}'
NARROW='{"type":"bind","host":"/h/.claude/projects/-ws","guest":"'"$P"'/-ws"},{"type":"bind","host":"/h/.claude/sessions/c","guest":"'"$S"'"},'"$PIROW"
WS='{"type":"bind","host":"/some/workspace","guest":"/workspace"}'

probe "$NARROW"
[[ "$OUT" == OK* && "$OUT" == *"$P"* && "$OUT" == *"$S"* ]] && pass "T1 narrowed rows -> OK naming both dirs" || fail "T1" "got: $OUT"

probe "$WS"
[[ "$OUT" == WARN* ]] && pass "T2a not host-bound -> WARN (never FAIL)" || fail "T2a" "got: $OUT"
[[ "$OUT" == *"$P (claude)"* && "$OUT" == *"$S (claude)"* && "$OUT" == *"$PI (pi)"* ]] && pass "T2b names every declared dir and its tool" || fail "T2b" "got: $OUT"
[[ "$OUT" == *"rc up"* ]] && pass "T2c names the 'rc up' recreate remedy" || fail "T2c" "got: $OUT"
# rc reload's --allow-transcript-loss retired (rip-cage-ely4.10 / ADR-031 D3);
# the probe must still say the recreate would COST something.
[[ "$OUT" == *"lose"* ]] && pass "T2d says the recreate would lose state" || fail "T2d" "got: $OUT"

probe FAIL
[[ "$OUT" == INFO* ]] && pass "T3 inspect failure -> INFO (not WARN/FAIL)" || fail "T3" "got: $OUT"

probe '{"type":"bind","host":"/h/.claude/projects/-tmp-WRONG","guest":"'"$P"'/-tmp-WRONG"},{"type":"bind","host":"/h/.claude/sessions/c","guest":"'"$S"'"},'"$PIROW"
[[ "$OUT" == OK* ]] && pass "T4 projects/<other key> -> OK (the claude hook names the wrong key at boot)" || fail "T4" "got: $OUT"

probe '{"type":"bind","host":"/h/.claude","guest":"/home/agent/.claude"},'"$PIROW"
[[ "$OUT" == OK* && "$OUT" != *"NOT host-bound"* ]] && pass "T5 whole ~/.claude -> OK (persisted; the shape warning is the hook's)" || fail "T5" "got: $OUT"

probe "$WS" "${STUB_DIR}/absent.json"
[[ "$OUT" == INFO* ]] && pass "T6 descriptor unreadable -> INFO" || fail "T6" "got: $OUT"

probe "$NARROW" "${STUB_DIR}/nostate.json"
[[ "$OUT" == WARN* && "$OUT" == *"rc build"* && "$OUT" != *"NOT host-bound"* ]] && pass "T7 tools but no state key (an image built before tools[].state) -> WARN naming rc build, even with the rows present" || fail "T7" "got: $OUT"

probe "$WS" "${STUB_DIR}/notools.json"
[[ "$OUT" == OK* && "$OUT" == *"declares no agent state"* ]] && pass "T8 no tools at all -> OK, says nothing is declared" || fail "T8" "got: $OUT"

probe "$WS" "${STUB_DIR}/emptystate.json"
[[ "$OUT" == OK* && "$OUT" == *"declares no agent state"* ]] && pass "T9 a tool declaring \"state\": [] -> OK (keeps no state, says so)" || fail "T9" "got: $OUT"

probe "$WS" "${STUB_DIR}/malformed.json"
[[ "$OUT" == INFO* ]] && pass "T10 malformed descriptor -> INFO (could not check), not OK" || fail "T10" "got: $OUT"

echo ""
if [[ "$FAILURES" -gt 0 ]]; then
  echo "FAILED: $FAILURES of $TOTAL tests"
  exit 1
fi
echo "All $TOTAL tests passed."

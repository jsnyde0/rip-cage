#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && pass || fail is the file idiom; single-quoted stub bodies expand at stub run time
# tests/test-cage-claude-projects-host-bound.sh -- unit tests for
# _cage_state_host_bound (cli/up.sh), the pre-recreate state-persistence
# predicate (rip-cage-aa4t; generic since rip-cage-n7kw.16.3), run against the
# stock image's declarations (claude: ~/.claude/projects and ~/.claude/sessions;
# pi: ~/.pi/agent/sessions, rip-cage-78m3).
#
# `rc up --replace` cold-recreates a cage (stop -> remove -> create). Declared
# state the live cage does not host-bind lives only on the ephemeral overlay and
# is DESTROYED by the recreate. This predicate distinguishes "host-bound" (0)
# from "not host-bound" (1, the unbound dirs in _RC_STATE_UNBOUND) from
# "couldn't check" (2: msb inspect or the descriptor read failed -- callers must
# not treat it as 1, or a flaky inspect would cry data loss).
#
# `msb` is stubbed via a PATH shim and the descriptor read via a function
# override -- host-only, no live cage, no image. tests/test-state-seam.sh covers
# a made-up tool declared only in data.
#
# Coverage (claude declaration):
#   R1  the template's narrowed rows (projects/<key>, sessions/<cage>, pi's
#       sessions/<pi key>) -> 0
#   R2  only /workspace host-bound -> 1, all three dirs named
#   R3  mounts[] empty -> 1
#   R4  msb inspect fails -> 2
#   R5  sessions only -> 1, names projects (and pi's sessions)
#   R6  legacy whole projects + sessions dirs -> 0
#   R7  projects/<other key> + sessions -> 0 (below the declared dir counts; the
#       claude hook warns at boot that this key is not the project's)
#   R8  whole ~/.claude -> 0 (an ancestor counts; the hook warns about the shape)
#   R9  descriptor unreadable -> 2
#   R10 the two claude rows without pi's -> 1, names pi's sessions dir
#   (R6-R8 carry pi's row so they isolate the claude shape.)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${RC_UNDER_TEST:-${SCRIPT_DIR}/../rc}"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

echo "=== test-cage-claude-projects-host-bound.sh ==="

STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-stub-XXXXXX")
trap 'rm -rf "$STUB_DIR"' EXIT
# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
DESC="$STUB_DIR/default-boot.json"
rc_default_descriptor "$DESC" || exit 1

# run_case MOUNTS_JSON|FAIL [DESC_FILE] -> GOT (exit), UNBOUND (dirs named)
run_case() {
  if [[ "$1" == FAIL ]]; then
    printf '#!/usr/bin/env bash\n[[ "$1" == inspect ]] && exit 1\nexit 1\n' > "${STUB_DIR}/msb"
  else
    printf '#!/usr/bin/env bash\n[[ "$1" == inspect ]] && { cat <<'"'"'J'"'"'\n{"status":"Running","config":{"image":{"Oci":{"reference":"rip-cage:latest"}},"mounts":[%s]}}\nJ\nexit 0; }\nexit 1\n' "$1" > "${STUB_DIR}/msb"
  fi
  chmod +x "${STUB_DIR}/msb"
  local _out
  _out=$(PATH="${STUB_DIR}:$PATH" DESC_FILE="${2:-$DESC}" bash -c '
    source "$1"
    _up_read_boot_descriptor() { [[ -r "$DESC_FILE" ]] && cat "$DESC_FILE"; }
    rc=0; _cage_state_host_bound c || rc=$?
    printf "%s\n" "$rc"; cut -f2 <<<"$_RC_STATE_UNBOUND"' _ "$RC" 2>/dev/null)
  GOT=$(head -1 <<<"$_out")
  UNBOUND=$(tail -n +2 <<<"$_out" | paste -sd' ' -)
}

P='/home/agent/.claude/projects'
S='/home/agent/.claude/sessions'
WS='{"type":"bind","host":"/h/ws","guest":"/workspace"}'
NARROW_P='{"type":"bind","host":"/h/.claude/projects/-h-ws","guest":"'"$P"'/-h-ws"}'
NARROW_S='{"type":"bind","host":"/h/.claude/sessions/c","guest":"'"$S"'"}'
PI='/home/agent/.pi/agent/sessions'
NARROW_PI='{"type":"bind","host":"/h/.pi/agent/sessions/--h-ws--","guest":"'"$PI"'/--workspace--"}'

check() { # ID WANT_RC WANT_UNBOUND DESCRIPTION
  if [[ "$GOT" == "$2" && "$UNBOUND" == "$3" ]]; then pass "$1 $4 -> $2"; else fail "$1 $4" "got rc=${GOT} unbound='${UNBOUND}' want rc=$2 unbound='$3'"; fi
}

run_case "${WS},${NARROW_P},${NARROW_S},${NARROW_PI}";       check R1 0 "" "template narrowed rows"
run_case "${WS}";                                             check R2 1 "$P $S $PI" "workspace only"
run_case "";                                                  check R3 1 "$P $S $PI" "no mounts"
run_case FAIL;                                                check R4 2 "" "msb inspect fails"
run_case "${NARROW_S}";                                       check R5 1 "$P $PI" "sessions only"
run_case '{"type":"bind","host":"/h/.claude/projects","guest":"'"$P"'"},{"type":"bind","host":"/h/.claude/sessions","guest":"'"$S"'"},'"${NARROW_PI}"
                                                              check R6 0 "" "legacy whole projects + sessions dirs"
run_case '{"type":"bind","host":"/h/.claude/projects/-other","guest":"'"$P"'/-other"},'"${NARROW_S},${NARROW_PI}"
                                                              check R7 0 "" "projects/<other key> + sessions"
run_case '{"type":"bind","host":"/h/.claude","guest":"/home/agent/.claude"},'"${NARROW_PI}"
                                                              check R8 0 "" "whole ~/.claude"
run_case "${WS}" "${STUB_DIR}/absent.json";                   check R9 2 "" "descriptor unreadable"
run_case "${WS},${NARROW_P},${NARROW_S}";                    check R10 1 "$PI" "claude rows without pi's"

echo ""
if [[ "$FAILURES" -gt 0 ]]; then
  echo "FAILED: $FAILURES of $TOTAL tests"
  exit 1
fi
echo "All $TOTAL tests passed."

#!/usr/bin/env bash
# tests/test-claude-home-dir-seed.sh -- the host Claude-home dirs a cage config
# mounts exist BEFORE the cage's first mount (rip-cage-xuy8, S3 of the msb
# migration epic rip-cage-tsf2), now through the generic state-source
# pre-create, _up_precreate_state_sources (rip-cage-n7kw.16.3), driven by the
# claude recipe's declaration as the stock image carries it (cage/boot/boot.json
# tools[].state).
#
# ADR-029 D4 resume-path corollary / rip-cage-1ujn footgun: a bind source that
# does not exist at create time breaks the boot (msb) or, under the legacy
# whole-dir shape, makes the in-guest session wrapper seed EPHEMERAL copies, so
# session state never lands on the host and a later resume finds nothing.
#
# Unit-level, host-side, no docker/msb. T3 (a structural grep for the retired
# _seed_claude_home_dirs call site in cli/up.sh) retired by design with that
# helper: rc names no agent's dirs now; S2 of tests/test-state-seam.sh proves
# the create path runs the pre-create (rc up --dry-run makes the source).
# The real plant->recreate->resume effect lives in
# tests/test-msb-claude-home-resume.sh.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${RC_UNDER_TEST:-${REPO_ROOT}/rc}"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

TMPROOT=$(mktemp -d)
TMPROOT=$(cd "$TMPROOT" && pwd -P)
cleanup() { rm -rf "$TMPROOT"; }
trap cleanup EXIT
# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
DESC="$TMPROOT/default-boot.json"
rc_default_descriptor "$DESC" || exit 1
H="${TMPROOT}/home"
mkdir -p "$H"

# precreate CONF -> rc in PC_RC, stderr in PC_ERR
precreate() {
  PC_ERR=$(HOME="$H" XDG_CONFIG_HOME="${TMPROOT}/xdg" bash -c 'source "$1"
    _UP_STATE_DECLS=$(_rc_state_decls "$(cat "$3")")
    _up_precreate_state_sources "$2" "$(_protected_paths_conf_bind_mounts "$2")"' _ "$RC" "$1" "$DESC" 2>&1 >/dev/null)
  PC_RC=$?
}

# T1: a fresh HOME (no ~/.claude at all) and the template's two narrowed rows:
# both sources, and their parents, exist after the pre-create.
cat > "${TMPROOT}/t1.yaml" <<EOF
mounts:
  - "${H}/.claude/projects/-ws-key:/home/agent/.claude/projects/-ws-key"
  - "${H}/.claude/sessions/cage-a:/home/agent/.claude/sessions"
  - "${H}/elsewhere:/home/agent/elsewhere"
EOF
precreate "${TMPROOT}/t1.yaml"
if [[ "$PC_RC" -eq 0 && -z "$PC_ERR" ]]; then pass "T1: exits 0, no warning, on a fresh HOME"; else fail "T1: rc=${PC_RC}" "$PC_ERR"; fi
if [[ -d "${H}/.claude/projects/-ws-key" && -d "${H}/.claude/sessions/cage-a" ]]; then
  pass "T1b: the project-key dir and the per-cage sessions dir exist"
else
  fail "T1b: a session source is missing" "$(find "$H" 2>&1 | tr '\n' ' ')"
fi
# T4: a row outside any declared state dir is never created for the operator.
if [[ ! -e "${H}/elsewhere" ]]; then pass "T4: a row outside declared state is not created"; else fail "T4: rc created ${H}/elsewhere"; fi

# T2: idempotent -- real content inside a source survives a second call.
echo "PLANTED-MARKER-CONTENT" > "${H}/.claude/projects/-ws-key/marker.jsonl"
precreate "${TMPROOT}/t1.yaml"
if [[ "$PC_RC" -eq 0 ]]; then pass "T2: idempotent (exits 0 on a pre-seeded HOME)"; else fail "T2: second call exited ${PC_RC}" "$PC_ERR"; fi
if [[ "$(cat "${H}/.claude/projects/-ws-key/marker.jsonl" 2>/dev/null)" == "PLANTED-MARKER-CONTENT" ]]; then
  pass "T2b: existing content survives a second call"
else
  fail "T2b: existing content was clobbered by a second call"
fi

# T5: the legacy whole-dir rows: the whole projects and sessions dirs exist.
H2="${TMPROOT}/home2"; mkdir -p "$H2"
cat > "${TMPROOT}/t5.yaml" <<EOF
mounts:
  - "${H2}/.claude/projects:/home/agent/.claude/projects"
  - "${H2}/.claude/sessions:/home/agent/.claude/sessions"
EOF
precreate "${TMPROOT}/t5.yaml"
if [[ "$PC_RC" -eq 0 && -d "${H2}/.claude/projects" && -d "${H2}/.claude/sessions" ]]; then
  pass "T5: legacy whole-dir rows: both dirs created"
else
  fail "T5: rc=${PC_RC}" "$PC_ERR"
fi

# T6: a whole ~/.claude row (above both declared dirs): rc creates projects/ and
# sessions/ inside its source, so the in-guest session wrapper finds them on the
# host from first boot (the rip-cage-1ujn footgun the old seeder closed).
H3="${TMPROOT}/home3"; mkdir -p "$H3"
cat > "${TMPROOT}/t6.yaml" <<EOF
mounts:
  - "${H3}/.claude:/home/agent/.claude"
EOF
precreate "${TMPROOT}/t6.yaml"
if [[ "$PC_RC" -eq 0 && -d "${H3}/.claude/projects" && -d "${H3}/.claude/sessions" ]]; then
  pass "T6: whole ~/.claude row: projects/ and sessions/ created inside it"
else
  fail "T6: rc=${PC_RC}" "$(find "$H3" 2>&1 | tr '\n' ' ') ${PC_ERR}"
fi

echo ""
if (( FAILURES > 0 )); then
  echo "=== test-claude-home-dir-seed.sh: ${FAILURES}/${TOTAL} failure(s) ==="
  exit 1
fi
echo "=== test-claude-home-dir-seed.sh: all ${TOTAL} tests passed ==="

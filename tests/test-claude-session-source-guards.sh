#!/usr/bin/env bash
# tests/test-claude-session-source-guards.sh -- the guards of the generic
# state-source pre-create, _up_precreate_state_sources (rip-cage-glef from the
# p4ss.7 non-author QA; generic since rip-cage-n7kw.16.3), run with the claude
# recipe's declaration as the stock image carries it (cage/boot/boot.json):
#   G1 a clean config seeds its two source dirs and warns about nothing
#   G2 two cage configs naming one ~/.claude/sessions/<name> make rc warn,
#      naming the other config; distinct names do not
#   G3 a host-planted symlink at a config-named source is not created through
#      (a dangling link keeps its target absent) and is named in a warning
#   G4 the same for a symlink at an intermediate component
# Host-only, no msb: sources rc and calls the function in a throwaway HOME.
# RC_UNDER_TEST points the same checks at another rc tree (red-check).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${RC_UNDER_TEST:-${SCRIPT_DIR}/../rc}"
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not installed"; exit 0; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
DESC="$T/default-boot.json"
rc_default_descriptor "$DESC" || exit 1
H="${T}/home"
XDG="${T}/xdg"
CD="${XDG}/rip-cage/projects"
mkdir -p "$H/.claude/projects" "$H/.claude/sessions" "$CD"
H=$(cd "$H/.." && pwd -P)/home   # resolved, so the seeder's two HOME forms agree

mkconf() { # NAME SESSIONS_NAME PROJECT_KEY
  cat > "${CD}/$1.yaml" <<EOF
mounts:
  - "${H}/.claude/projects/$3:/home/agent/.claude/projects/$3"
  - "${H}/.claude/sessions/$2:/home/agent/.claude/sessions"
EOF
}
seed() { # CONF -> stderr in ERR, rc in SEED_RC
  ERR="${T}/err"
  HOME="$H" XDG_CONFIG_HOME="$XDG" bash -c 'source "$1"
    _UP_STATE_DECLS=$(_rc_state_decls "$(cat "$3")")
    _up_precreate_state_sources "$2" "$(_protected_paths_conf_bind_mounts "$2")"' _ "$RC" "$1" "$DESC" > /dev/null 2> "$ERR"
  SEED_RC=$?
}

# G1
mkconf a sess-a key-a
seed "${CD}/a.yaml"
if [[ "$SEED_RC" -eq 0 && -d "$H/.claude/sessions/sess-a" && -d "$H/.claude/projects/key-a" && ! -s "$ERR" ]]; then
  pass "G1 a clean config seeds both source dirs, no warning"
else
  fail "G1 (rc=${SEED_RC})" "$(tr '\n' '|' < "$ERR")"
fi

# G2
mkconf b sess-a key-b   # same sessions name as cage a
seed "${CD}/b.yaml"
if grep -qF "${CD}/a.yaml" "$ERR" && grep -qi 'mix' "$ERR" && [[ "$SEED_RC" -eq 0 ]]; then
  pass "G2 two configs naming one sessions dir: warns, names the other config"
else
  fail "G2 (rc=${SEED_RC})" "$(tr '\n' '|' < "$ERR")"
fi
mkconf c sess-c key-c
seed "${CD}/c.yaml"
if [[ ! -s "$ERR" ]]; then pass "G2b distinct sessions names: no warning"; else fail "G2b" "$(tr '\n' '|' < "$ERR")"; fi

# G3: a planted dangling symlink at the sessions source
mkconf d sess-d key-d
mkdir -p "${T}/victim-parent"
ln -s "${T}/victim-parent/created-through-link" "$H/.claude/sessions/sess-d"
seed "${CD}/d.yaml"
if [[ ! -e "${T}/victim-parent/created-through-link" ]] && grep -qF "$H/.claude/sessions/sess-d" "$ERR" && grep -qi 'symlink' "$ERR"; then
  pass "G3 a symlink at the sessions source is not created through, and is named"
else
  fail "G3" "target-exists=$([[ -e ${T}/victim-parent/created-through-link ]] && echo yes || echo no) err=$(tr '\n' '|' < "$ERR")"
fi

# G4: a symlink at an intermediate component of a deeper source
mkdir -p "${T}/elsewhere"
ln -s "${T}/elsewhere" "$H/.claude/projects/linked"
cat > "${CD}/e.yaml" <<EOF
mounts:
  - "${H}/.claude/projects/linked/sub:/home/agent/.claude/projects/linked/sub"
EOF
seed "${CD}/e.yaml"
if [[ ! -e "${T}/elsewhere/sub" ]] && grep -qi 'symlink' "$ERR"; then
  pass "G4 a symlink at an intermediate component is not created through"
else
  fail "G4" "sub-exists=$([[ -e ${T}/elsewhere/sub ]] && echo yes || echo no) err=$(tr '\n' '|' < "$ERR")"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All ${TOTAL} checks passed"; exit 0; fi
echo "${FAILURES} of ${TOTAL} checks FAILED"; exit 1

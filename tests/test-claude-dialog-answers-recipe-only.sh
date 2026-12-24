#!/usr/bin/env bash
# tests/test-claude-dialog-answers-recipe-only.sh -- HOST-ONLY test that Claude's
# two startup-dialog answers (the auto-mode nudge, the /workspace trust dialog)
# live ONLY in the claude recipe, and that the recipe's session wrapper answers
# them on the launch paths a cage takes (rip-cage-n7kw.5, folds rip-cage-x2p1.11;
# ADR-027 D3 "Evolved in place 2026-12-09").
#
# Cases:
#   G0  positive sentinel -- the recipe wrapper carries both keys
#   G1  init and rc name neither key (grep cage/ cli/ is empty)
#   G2  the recipe wrapper is the only non-doc file under examples/ naming them
#   W1  no-multiplexer launch (no RC_SESSION_NAME): fresh ~/.claude-sessions/default
#       built from an init-shaped seed (no answers) gets both answers
#   W2  RC_SESSION_NAME launch: a fresh session dir gets both answers
#   W3  a session dir written BEFORE this change (answer-less .claude.json, other
#       keys present) is retrofitted on the next launch and keeps its other keys
#       -- the pre-change-session-dir case (x2p1.11's invalidation clause)
#   W4  an already-answered session file is left byte-identical (no rewrite churn)
#
# ROOT=<tree> points the test at another checkout (red-run against a HEAD export).
# Hard rules: FAILURES counter + exit $FAILURES; absences gated on a sentinel.

# shellcheck disable=SC2015  # pass/fail lines use A && pass || fail; pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${ROOT:-${SCRIPT_DIR}/..}"
WRAPPER="${ROOT}/examples/claude/claude-session-wrapper.sh"

FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1${2:+ -- $2}"; }

echo "=== test-claude-dialog-answers-recipe-only.sh ==="
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not available"; exit 0; }
[[ -f "$WRAPPER" ]] || { echo "FAIL: wrapper not found at $WRAPPER"; exit 1; }

KEYS='hasSeenAutoDefaultNudge|hasTrustDialogAccepted'

# G0/G1/G2: where the answers live
if grep -qE 'hasSeenAutoDefaultNudge' "$WRAPPER" && grep -qE 'hasTrustDialogAccepted' "$WRAPPER"; then
  pass "G0 the recipe wrapper carries both keys (positive sentinel)"
else
  fail "G0 the recipe wrapper lacks a key -- G1 would be vacuous"
fi
_hits=$(grep -rnE "$KEYS" "${ROOT}/cage" "${ROOT}/cli" 2>/dev/null)
if [[ -z "$_hits" && -d "${ROOT}/cage" && -d "${ROOT}/cli" ]]; then
  pass "G1 grep cage/ cli/ for the dialog-answer keys is empty"
else
  fail "G1 init or rc still names a dialog-answer key, or cage/ or cli/ is missing" "$(printf '%s' "$_hits" | head -3 | tr '\n' ' ')"
fi
_files=$(grep -rlE "$KEYS" --exclude="*.md" "${ROOT}/examples" 2>/dev/null | sed "s#^${ROOT}/##" | tr '\n' ' ')
if [[ "$_files" == "examples/claude/claude-session-wrapper.sh " ]]; then
  pass "G2 examples/ holds the one copy (examples/claude/claude-session-wrapper.sh)"
else
  fail "G2 examples/ names the keys in other files" "$_files"
fi

# Wrapper harness: copy with REAL_CLAUDE patched to a stub; scratch HOME holding
# an init-shaped seed (no answers).
WORK=$(mktemp -d "${TMPDIR:-/tmp}/rc-n7kw5-XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/.claude"
STUB="$WORK/stub-claude"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB"; chmod +x "$STUB"
W="$WORK/wrapper.sh"
cp "$WRAPPER" "$W"
sed -i.bak "s#^REAL_CLAUDE=.*#REAL_CLAUDE=${STUB}#" "$W"; chmod +x "$W"
grep -q "^REAL_CLAUDE=${STUB}$" "$W" || { echo "FAIL: REAL_CLAUDE line not found in the wrapper"; exit 1; }
echo '{"hasCompletedOnboarding": true, "theme": "dark"}' > "$WORK/.claude/.claude.json.seed"

launch() { # launch [RC_SESSION_NAME]
  HOME="$WORK" CLAUDE_CONFIG_DIR="" RC_SESSION_NAME="${1:-}" RC_P1P_JSON_BASE="" "$W" --version >/dev/null 2>&1
}
both() { jq -r '(.hasSeenAutoDefaultNudge == true) and (.projects["/workspace"].hasTrustDialogAccepted == true)' "$1" 2>/dev/null; }

if [[ "$(jq -r '.hasSeenAutoDefaultNudge // "ABSENT"' "$WORK/.claude/.claude.json.seed")" == "ABSENT" ]]; then
  pass "W0 the init-shaped seed carries no answers (positive sentinel for W1-W3)"
else
  fail "W0 seed already answered -- W1-W3 vacuous"
fi

launch ""
D="$WORK/.claude-sessions/default/.claude.json"
[[ "$(both "$D")" == "true" ]] && pass "W1 no-multiplexer launch: session 'default' answers both dialogs" \
  || fail "W1 default session not answered" "$(cat "$D" 2>/dev/null)"

launch "sess-a"
A="$WORK/.claude-sessions/sess-a/.claude.json"
[[ "$(both "$A")" == "true" ]] && pass "W2 RC_SESSION_NAME launch: fresh session dir answers both dialogs" \
  || fail "W2 named session not answered" "$(cat "$A" 2>/dev/null)"

mkdir -p "$WORK/.claude-sessions/old"
echo '{"hasCompletedOnboarding": true, "theme": "dark", "projects": {"/other": {"x": 1}}, "keepMe": "yes"}' > "$WORK/.claude-sessions/old/.claude.json"
O="$WORK/.claude-sessions/old/.claude.json"
if [[ "$(both "$O")" != "true" ]]; then
  launch "old"
  if [[ "$(both "$O")" == "true" ]] && [[ "$(jq -r '.keepMe' "$O")" == "yes" ]] && [[ "$(jq -r '.projects["/other"].x' "$O")" == "1" ]]; then
    pass "W3 pre-change session dir retrofitted on next launch; other keys kept"
  else
    fail "W3 retrofit failed or clobbered" "$(cat "$O")"
  fi
else
  fail "W3 setup: old session file already answered"
fi

_before=$(cksum < "$A"); launch "sess-a"; _after=$(cksum < "$A")
[[ "$_before" == "$_after" ]] && pass "W4 an answered session file is left untouched" \
  || fail "W4 answered file rewritten"

echo "--- ${TOTAL} checks, ${FAILURES} failed"
exit "$FAILURES"

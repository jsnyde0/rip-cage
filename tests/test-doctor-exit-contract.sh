#!/usr/bin/env bash
# tests/test-doctor-exit-contract.sh -- rip-cage-1as6.12 (human ruling
# 2026-11-30, Q3 option A): `rc doctor <cage>` exits non-zero when any probe
# row is FAIL; WARN, INFO and n/a rows keep exit 0. Same status in text and
# --output json. A failed exec is a FAIL row, not "no skills mount".
#   X1  exec returns a wrong cwd (cwd row FAIL): non-zero, text and JSON
#   X2  WARN-only cage (skills WARN, no FAIL row): exit 0, text and JSON
#   X3  every exec fails: skills row says FAIL (not INFO), non-zero, text and JSON
#   X4  workspace-resolution row: git status works OK, fails FAIL and non-zero;
#       no row names an optional tool (rip-cage-x2p1.7)
# Host-tier: real rc against a fake msb on PATH; no docker, no live cage.
# RC_UNDER_TEST = another rc tree (red-check against the pre-change doctor).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${RC_UNDER_TEST:-${SCRIPT_DIR}/..}"
RC="${ROOT}/rc"
FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAKE_BIN="${T}/bin"; mkdir -p "$FAKE_BIN" "${T}/home/.config/rip-cage"

# Running cage. exec is answered by argv: pwd -> FAKE_CWD; `true` -> 0; the
# auth env check -> 0; the skills dir -> one entry, one broken link (WARN);
# git -> a repo whose `git status` exits FAKE_GIT_ST; everything else fails. FAKE_EXEC_ALL_FAIL=1 fails every exec.
cat > "${FAKE_BIN}/msb" <<'FAKEEOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "msb 0.8.5-fake"; exit 0 ;;
  inspect)
    jq -nc '{status: "Running", updated_at: null, config: {manifest_digest: "sha256:fake", labels: {"rc.source.path": "'"${FAKE_WS}"'"}, mounts: []}}'
    exit 0 ;;
  exec)
    [[ -n "${FAKE_EXEC_ALL_FAIL:-}" ]] && exit 1
    args="$*"
    case "$args" in
      *" pwd") echo "${FAKE_CWD:-/workspace}"; exit 0 ;;
      *" true") exit 0 ;;
      *CLAUDE_CODE_OAUTH_TOKEN*) exit 0 ;;
      *"test -d /home/agent/.rc-context/skills"|*" rev-parse "*) exit 0 ;;
      *"/home/agent/.rc-context/skills"*) echo 1; exit 0 ;;
      *" git status") echo "git says no"; exit "${FAKE_GIT_ST:-0}" ;;
    esac
    exit 1 ;;
  *) exit 0 ;;
esac
FAKEEOF
chmod +x "${FAKE_BIN}/msb"

mkdir -p "${T}/ws"
run_rc() { FAKE_WS="${T}/ws" PATH="${FAKE_BIN}:${PATH}" HOME="${T}/home" XDG_CONFIG_HOME="${T}/home/.config" "$RC" "$@"; }

# doctor ARGS... -- sets OUT (stdout+stderr) and RC_CODE.
doctor() { OUT=$(run_rc "$@" 2>&1); RC_CODE=$?; }
json_only() { sed -n '/^{/,$p' <<<"$OUT"; }
probe() { jq -r ".probes.$1" <<<"$(json_only)" 2>/dev/null; }

# X1: wrong cwd -> FAIL row -> non-zero
FAKE_CWD=/home/agent doctor doctor x1-cage
if [[ "$RC_CODE" -ne 0 ]] && grep -q 'cwd  *: FAIL' <<<"$OUT"; then
  pass "X1a wrong cwd: text exits non-zero ($RC_CODE) with a FAIL cwd row"
else fail "X1a" "rc=$RC_CODE $OUT"; fi
FAKE_CWD=/home/agent doctor --output json doctor x1-cage
if [[ "$RC_CODE" -ne 0 && "$(probe cwd)" == FAIL* ]]; then
  pass "X1b wrong cwd: JSON exits non-zero ($RC_CODE), cwd probe FAIL, document still emitted"
else fail "X1b" "rc=$RC_CODE $OUT"; fi

# X2: WARN-only -> exit 0
doctor doctor x2-cage
if [[ "$RC_CODE" -eq 0 ]] && grep -q 'skills-mount   : WARN' <<<"$OUT" && ! grep -q ': FAIL' <<<"$OUT"; then
  pass "X2a WARN-only cage: text exits 0"
else fail "X2a" "rc=$RC_CODE $OUT"; fi
doctor --output json doctor x2-cage
if [[ "$RC_CODE" -eq 0 && "$(probe skills_mount)" == WARN* ]] \
    && ! jq -e '[.probes[] | select(startswith("FAIL"))] | length > 0' <<<"$(json_only)" >/dev/null; then
  pass "X2b WARN-only cage: JSON exits 0"
else fail "X2b" "rc=$RC_CODE $OUT"; fi

# X3: failed exec -> skills row FAIL, non-zero
FAKE_EXEC_ALL_FAIL=1 doctor doctor x3-cage
if [[ "$RC_CODE" -ne 0 ]] && grep -q 'skills-mount   : FAIL' <<<"$OUT"; then
  pass "X3a failed exec: skills row FAIL, text exits non-zero ($RC_CODE)"
else fail "X3a" "rc=$RC_CODE $OUT"; fi
FAKE_EXEC_ALL_FAIL=1 doctor --output json doctor x3-cage
if [[ "$RC_CODE" -ne 0 && "$(probe skills_mount)" == FAIL* ]]; then
  pass "X3b failed exec: skills_mount FAIL, JSON exits non-zero ($RC_CODE)"
else fail "X3b" "rc=$RC_CODE $OUT"; fi

# X4: the workspace row is git's alone
doctor --output json doctor x4-cage
if [[ "$RC_CODE" -eq 0 && "$(probe workspace_resolution)" == "OK — git status OK" ]]; then
  pass "X4a git status works: workspace_resolution OK"
else fail "X4a" "rc=$RC_CODE $OUT"; fi
if ! grep -qiE 'beads|dolt|bd_' <<<"$OUT"; then
  pass "X4b no probe row names bd, beads or Dolt"
else fail "X4b" "$OUT"; fi
FAKE_GIT_ST=128 doctor --output json doctor x4-cage
if [[ "$RC_CODE" -ne 0 && "$(probe workspace_resolution)" == "FAIL — git status failed: git says no" ]]; then
  pass "X4c git status fails: workspace_resolution FAIL, exits non-zero ($RC_CODE)"
else fail "X4c" "rc=$RC_CODE $OUT"; fi

echo ""
echo "=== test-doctor-exit-contract.sh: ${FAILURES}/${TOTAL} failure(s) ==="
exit "$FAILURES"

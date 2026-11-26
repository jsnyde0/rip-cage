#!/usr/bin/env bash
# tests/test-argv-ratchet.sh -- rip-cage-vgtv.7: a launch argument rc adds must
# be named in docs/reference/config.md's list ("What `rc up` adds to the `msb
# create` argv"), or the host gate goes red naming it. ADR-005 D12's test is
# "can the person see it in a file"; this is the ratchet that keeps the answer
# yes. It reads the LIVE argv (the real cmd_up behind the fake msb, empty HOME
# and populated HOME), never the recorded golden snapshots, so an argument added
# to cli/ is named before anyone re-records.
#
#   A1  the list parses clean: every Kind is floor, mechanic or `default <bead>`
#       (a default entry without a bead fails), a D5 row is `default`, and an
#       entry mounting an ADR-027 D5 projection guest path is `default` whatever
#       its D5 column says (tests/lib/config-list-match.py)
#   A2  every token of both live argvs matches a row: an added -v/-e/--label/
#       flag, or a deleted row whose argument still appears, is a MISS naming it
#   A3  fixture honesty: every ${HOME}/... path cli/ names in code has a fixture
#       line in test-up-run-args-e2e.sh's populated HOME, or an EXEMPT reason
#       (tests/lib/home-fixture-check.py)
#   A4  negative controls: A3 goes red on a synthetic cli/ naming an unplanted
#       path; A1 goes red on a synthetic relabelled D5 row (the six mutation
#       runs on the real tree are recorded on the bead)
#
# Host-only; needs uv and the fake docker+msb the e2e test already uses.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
MATCH="${SCRIPT_DIR}/lib/config-list-match.py"
HOMECHECK="${SCRIPT_DIR}/lib/home-fixture-check.py"
LIST="${REPO_ROOT}/docs/reference/config.md"
E2E="${SCRIPT_DIR}/test-up-run-args-e2e.sh"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 -- $2"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-argv-ratchet-XXXXXX")
trap 'rm -rf "$T"' EXIT

OUT="" EX=0
run_py() { # SCRIPT ARGS...
  local _s="$1"; shift
  OUT=$(uv run --no-project python -I "$_s" "$@" 2>&1)
  EX=$?
}

echo "=== A1: the list parses clean ==="
run_py "$MATCH" --list "$LIST"
if [[ "$EX" -eq 0 && "$OUT" != *"LIST-ERROR"* ]]; then pass "A1 config.md list: Kinds valid, D5 rows default, no bare default"; else fail "A1 (ex=${EX})" "$OUT"; fi

echo "=== A2: every token of the live argv is named in the list ==="
mkdir -p "$T/dump"
RC_ARGV_DUMP_DIR="$T/dump" bash "$E2E" >"$T/e2e.out" 2>&1
if [[ -s "$T/dump/empty-home.argv" && -s "$T/dump/populated-home.argv" ]]; then
  run_py "$MATCH" --list "$LIST" --argv "$T/dump/empty-home.argv" --argv "$T/dump/populated-home.argv"
  if [[ "$EX" -eq 0 && "$OUT" == *"0 misses"* && "$OUT" != *"MISS"* ]]; then
    pass "A2 zero misses over the live empty-HOME and populated-HOME argv"
  else
    fail "A2 (ex=${EX})" "$(printf '%s\n' "$OUT" | sed -e "s|$T/dump/||g")
An rc-added argument above is not named in docs/reference/config.md: add a row (Kind floor, mechanic or default <bead>), or remove the argument."
  fi
  _n=$(grep -c '' "$T/dump/populated-home.argv")
  if [[ "$_n" -ge 40 ]]; then pass "A2b the live populated argv has ${_n} lines (not vacuous)"; else fail "A2b" "live populated argv has ${_n} lines"; fi
else
  fail "A2 live argv captured" "test-up-run-args-e2e.sh wrote no dump: $(tail -5 "$T/e2e.out")"
fi

echo "=== A3: the populated-HOME fixture plants every host path cli/ tests ==="
run_py "$HOMECHECK" --cli "${REPO_ROOT}/cli" --fixture "$E2E"
if [[ "$EX" -eq 0 ]]; then pass "A3 ${OUT##*$'\n'}"; else fail "A3 (ex=${EX})" "$OUT"; fi

echo "=== A4: negative controls ==="
mkdir -p "$T/cli"
# shellcheck disable=SC2016  # literal text of a synthetic cli/ file
printf '%s\n' '_x() { [[ -e "${HOME}/.zz-unplanted/thing" ]] && args+=(-v a:b); }' > "$T/cli/a.sh"
run_py "$HOMECHECK" --cli "$T/cli" --fixture "$E2E"
if [[ "$EX" -ne 0 && "$OUT" == *"NO-FIXTURE-LINE"*".zz-unplanted/thing"* ]]; then pass "A4a an unplanted \${HOME} path in cli/ is named"; else fail "A4a (ex=${EX})" "$OUT"; fi
# shellcheck disable=SC2016
printf '%s\n' '# a comment naming ${HOME}/.zz-comment is not code' > "$T/cli/a.sh"
run_py "$HOMECHECK" --cli "$T/cli" --fixture "$E2E"
if [[ "$EX" -eq 0 ]]; then pass "A4b a comment naming a path is not code"; else fail "A4b (ex=${EX})" "$OUT"; fi
# shellcheck disable=SC2016
{ printf '%s\n' '## What `rc up` adds to the `msb create` argv' '' '| Token | Kind | D5 row | When it appears |' '|---|---|---|---|' \
  '| `-v /home/agent/.rc-context/skills:ro` | mechanic | - | relabelled |'; printf '\n%s\n' '## Next'; } > "$T/relabel.md"
run_py "$MATCH" --list "$T/relabel.md"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"/home/agent/.rc-context/skills"*"default"* ]]; then pass "A4c a D5 projection path labelled mechanic with a '-' D5 cell is refused"; else fail "A4c (ex=${EX})" "$OUT"; fi

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
exit "$FAILURES"

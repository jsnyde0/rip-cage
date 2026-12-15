#!/usr/bin/env bash
# tests/test-default-stage-recipe-drift.sh -- cage/Dockerfile's floor stage installs no
# agent, and its default stage carries the claude and pi recipes as byte-for-byte pastes
# of their examples/<r>/Dockerfile.snippet (rip-cage-n7kw.11.2, ADR-031 D4).
#
# Host-only, static. The pasted blocks sit between
#   # BEGIN recipe examples/<r>/Dockerfile.snippet
#   # END recipe examples/<r>/Dockerfile.snippet
# A snippet edited without re-pasting it (or a paste edited in place) fails D1.
# R-cases prove the checker goes red on a drifted copy, so a green D1 means something.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

RECIPES=(claude pi)

# _block FILE RECIPE -> the lines between that recipe's BEGIN and END markers.
_block() {
  awk -v b="# BEGIN recipe examples/$2/Dockerfile.snippet" -v e="# END recipe examples/$2/Dockerfile.snippet" '
    $0 == e { inside = 0 } inside { print } $0 == b { inside = 1 }' "$1"
}

# _drift FILE -> one line per recipe whose block is missing or differs; empty when clean.
_drift() {
  local f="$1" r n
  for r in "${RECIPES[@]}"; do
    n=$(grep -cxF "# BEGIN recipe examples/${r}/Dockerfile.snippet" "$f")
    [[ "$n" == 1 ]] || { echo "${r}: ${n} BEGIN markers (want 1)"; continue; }
    grep -qxF "# END recipe examples/${r}/Dockerfile.snippet" "$f" || { echo "${r}: no END marker"; continue; }
    diff -q <(_block "$f" "$r") "${REPO}/examples/${r}/Dockerfile.snippet" >/dev/null \
      || echo "${r}: block differs from examples/${r}/Dockerfile.snippet: $(diff <(_block "$f" "$r") "${REPO}/examples/${r}/Dockerfile.snippet" | head -n 3 | tr '\n' ' ')"
  done
}

DF="${REPO}/cage/Dockerfile"

# --- D: the shipped Dockerfile ---------------------------------------------------------
_d=$(_drift "$DF")
[[ -z "$_d" ]] && pass "D1 every recipe block in the default stage is its snippet, byte for byte" || fail "D1 drift" "$_d"

_froms=$(grep -E '^FROM ' "$DF")
grep -qxE 'FROM debian:trixie AS floor' <<<"$_froms" && pass "D2 a named floor stage exists" || fail "D2 floor stage" "$_froms"
[[ "$(tail -n1 <<<"$_froms")" == "FROM floor AS default" ]] \
  && pass "D3 the last stage (what rc build's argv builds, no --target) is FROM floor" || fail "D3 last stage" "$(tail -n1 <<<"$_froms")"

floor_stage() { awk '/^FROM debian:trixie AS floor$/ { on = 1 } /^FROM floor AS default$/ { on = 0 } on' "$1"; }
default_stage() { awk '/^FROM floor AS default$/ { on = 1 } on' "$1"; }

# The floor names no agent in any instruction. One allowlisted line: the sudoers grant's
# own-agent-dir targets, pending the sudo-pin design (rip-cage-sk79).
_agent_re='\b(claude|pi)\b|claude-code|pi-coding-agent|CLAUDE_|PI_CODING|nodesource|npm |\bbun\b|settings\.json|preference-keys|skill-server|init\.d/[0-9]+-'
_hits=$(floor_stage "$DF" | grep -n -i -E "$_agent_re" | grep -v -E '^[0-9]+:[[:space:]]*#' | grep -v 'own-agent-dir' || true)
[[ -z "$_hits" ]] && pass "D4 the floor stage has no agent, node or bun instruction (sudoers targets allowlisted)" || fail "D4 floor names an agent" "$_hits"

# Outside the pasted blocks, the default stage adds only bun and the version label: an
# agent line written there instead of in its snippet escapes D1, so it fails here.
_outside=$(default_stage "$DF" | awk '/^# BEGIN recipe / { skip = 1 } !skip { print } /^# END recipe / { skip = 0 }' \
  | grep -v -E '^[[:space:]]*(#|$)' | grep -i -E '\b(claude|pi)\b|claude-code|pi-coding-agent|CLAUDE_|PI_CODING' || true)
[[ -z "$_outside" ]] && pass "D5 no agent instruction in the default stage outside a recipe block" || fail "D5 unpasted agent line" "$_outside"

# --- R: the checker goes red ------------------------------------------------------------
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-drift-XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
# One recipe line changed inside the pasted block.
sed 's/^RUN rc-wrap-tool claude$/RUN rc-wrap-tool claude \&\& true/' "$DF" > "${WORK}/edited"
! cmp -s "$DF" "${WORK}/edited" && [[ -n "$(_drift "${WORK}/edited")" ]] && pass "R1 an edited line in the claude block is reported" || fail "R1 checker" "no drift reported for an edited block"
# A block missing its END marker.
grep -vxF '# END recipe examples/pi/Dockerfile.snippet' "$DF" > "${WORK}/unterminated"
[[ -n "$(_drift "${WORK}/unterminated")" ]] && pass "R2 a block without its END marker is reported" || fail "R2 checker" "missing END not reported"
# A snippet that moved on without a re-paste: compare against a changed snippet copy.
mkdir -p "${WORK}/repo/examples/pi" "${WORK}/repo/examples/claude"
cp "${REPO}/examples/claude/Dockerfile.snippet" "${WORK}/repo/examples/claude/"
{ cat "${REPO}/examples/pi/Dockerfile.snippet"; echo 'RUN true'; } > "${WORK}/repo/examples/pi/Dockerfile.snippet"
[[ -n "$(REPO="${WORK}/repo" _drift "$DF")" ]] && pass "R3 a snippet changed without a re-paste is reported" || fail "R3 checker" "snippet drift not reported"
# D4's grep catches an agent install put back into the floor.
awk '{ print } /^FROM debian:trixie AS floor$/ { print "RUN npm install -g @anthropic-ai/claude-code" }' "$DF" > "${WORK}/agent-in-floor"
[[ -n "$(floor_stage "${WORK}/agent-in-floor" | grep -i -E "$_agent_re" | grep -v -E '^[[:space:]]*#' | grep -v own-agent-dir)" ]] \
  && pass "R4 an agent install in the floor stage is caught" || fail "R4 floor grep" "agent install not caught"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

#!/usr/bin/env bash
# tests/test-default-stage-recipe-drift.sh -- cage/Dockerfile's floor stage installs no
# agent and no optional tool, and its default stage carries the dev-tools, claude and pi
# recipes as byte-for-byte pastes of their examples/<r>/Dockerfile.snippet
# (rip-cage-n7kw.11.2, rip-cage-0xm8.1.2, ADR-031 D4).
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

RECIPES=(dev-tools claude pi)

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
# shellcheck disable=SC2016  # the literal Dockerfile text, ${DEBIAN_IMAGE} unexpanded
grep -qxF 'FROM ${DEBIAN_IMAGE} AS floor-base' <<<"$_froms" && grep -qxE 'FROM floor-base AS floor' <<<"$_froms" \
  && pass "D2 named floor-base and floor stages exist" || fail "D2 floor stages" "$_froms"
# rip-cage-dsmm: the base is one digest-pinned value, and no stage names debian past it.
_base=$(grep -E '^ARG DEBIAN_IMAGE=' "$DF")
[[ "$_base" =~ ^ARG\ DEBIAN_IMAGE=debian:trixie@sha256:[0-9a-f]{64}$ ]] && ! grep -q '^FROM debian' <<<"$_froms" \
  && pass "D2b the Debian base is pinned by digest in one place" || fail "D2b base pin" "${_base:-no ARG DEBIAN_IMAGE}"
[[ "$(tail -n1 <<<"$_froms")" == "FROM floor-base AS default" ]] \
  && pass "D3 the last stage (what rc build's argv builds, no --target) is FROM floor-base" || fail "D3 last stage" "$(tail -n1 <<<"$_froms")"

# floor_stage spans floor-base and the floor label stage; default_stage is the rest.
floor_stage() { awk '/^FROM \$\{DEBIAN_IMAGE\} AS floor-base$/ { on = 1 } /^FROM floor-base AS default$/ { on = 0 } on' "$1"; }
default_stage() { awk '/^FROM floor-base AS default$/ { on = 1 } on' "$1"; }
# _label_stage FILE -> the floor stage's instructions (comments and blanks dropped).
_label_stage() { awk '/^FROM floor-base AS floor$/ { on = 1; next } /^FROM / { on = 0 } on' "$1" | grep -v -E '^[[:space:]]*(#|$)'; }
# shellcheck disable=SC2016  # the literal Dockerfile text, ${RC_VERSION} unexpanded
_LABEL_LINES='ARG RC_VERSION=""
LABEL org.opencontainers.image.version="${RC_VERSION}"'

# The floor names no agent in any instruction, with no allowlisted line: the sudoers
# grant names no agent folder since rip-cage-sk79.3. mise and bun are
# test-mise-bun-recipes.sh A1's, over the whole Dockerfile.
_agent_re='\b(claude|pi)\b|claude-code|pi-coding-agent|CLAUDE_|PI_CODING|nodesource|nodejs|NODE_|npm |settings\.json|preference-keys|skill-server|init\.d/[0-9]+-'
_hits=$(floor_stage "$DF" | grep -n -i -E "$_agent_re" | grep -v -E '^[0-9]+:[[:space:]]*#' || true)
[[ -z "$_hits" ]] && pass "D4 the floor stage has no agent or node instruction" || fail "D4 floor names an agent" "$_hits"

# D4b: nor any tool that lives in a recipe (rip-cage-0xm8.2, rip-cage-0xm8.1.2). gcc in
# the as-agent builder stage is outside floor_stage: it never reaches an image.
_tool_re='\b(bd|dolt|beads|gh|uvx?|gcc|wget|gnupg|xxd|python3-venv|pkg-config|build-essential)\b|go-builder|libicu|github-cli|astral\.sh'
_tools_in() { grep -v -E '^[[:space:]]*#' | grep -i -E "$_tool_re" || true; }
_hits=$(floor_stage "$DF" | _tools_in)
[[ -z "$_hits" ]] && pass "D4b the floor stage installs no recipe-only tool" || fail "D4b floor installs a recipe tool" "$_hits"
_hits=$(sed -n '/^FROM floor-base AS default$/,$p' "$DF" | awk '/^# BEGIN recipe / { skip = 1 } !skip { print } /^# END recipe / { skip = 0 }' | _tools_in)
[[ -z "$_hits" ]] && pass "D4c no recipe-only tool in the default stage outside a recipe block" || fail "D4c unpasted tool line" "$_hits"

# Outside the pasted blocks, the default stage adds only the version label: a tool
# line written there instead of in its snippet escapes D1, so it fails here.
_outside=$(default_stage "$DF" | awk '/^# BEGIN recipe / { skip = 1 } !skip { print } /^# END recipe / { skip = 0 }' \
  | grep -v -E '^[[:space:]]*(#|$)' | grep -i -E '\b(claude|pi)\b|claude-code|pi-coding-agent|CLAUDE_|PI_CODING' || true)
[[ -z "$_outside" ]] && pass "D5 no agent instruction in the default stage outside a recipe block" || fail "D5 unpasted agent line" "$_outside"

# D6 (rip-cage-n7kw.11.7): floor and default share floor-base. The floor stage is
# floor-base plus the version label and nothing else, so the published :floor and the
# default image cannot fork; the label stays out of floor-base, whose ARG would leak into
# every default-stage step's cache key and rebuild the agent layers on each release.
_d6() { # FILE -> one line per broken property
  [[ "$(_label_stage "$1")" == "$_LABEL_LINES" ]] || echo "floor stage is not exactly the ARG RC_VERSION + version LABEL lines: $(_label_stage "$1" | tr '\n' ';')"
  # Instructions only (the floor stage's own comment sits above its FROM); no grep -q, which
  # would exit early and, under pipefail, turn a match into a failed pipeline.
  awk '/^FROM \$\{DEBIAN_IMAGE\} AS floor-base$/ { on = 1 } /^FROM floor-base AS floor$/ { on = 0 } on' "$1" \
    | grep -v -E '^[[:space:]]*#' | grep 'RC_VERSION' >/dev/null \
    && echo "floor-base mentions RC_VERSION (its ARG would reach every default-stage step)"
  [[ "$(default_stage "$1" | grep -v -E '^[[:space:]]*(#|$)' | tail -n3)" == "${_LABEL_LINES}"$'\n''CMD ["zsh"]' ]] \
    || echo "the default stage does not end on its own ARG RC_VERSION + version LABEL + CMD"
  return 0
}
_p=$(_d6 "$DF")
[[ -z "$_p" ]] && pass "D6 floor = floor-base + version label only; default FROM floor-base labels itself" || fail "D6 shared floor-base" "$_p"

# --- R: the checker goes red ------------------------------------------------------------
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-drift-XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
# One recipe line changed inside the pasted block.
sed 's/^RUN rc-wrap-tool claude$/RUN rc-wrap-tool claude \&\& true/' "$DF" > "${WORK}/edited"
! cmp -s "$DF" "${WORK}/edited" && [[ -n "$(_drift "${WORK}/edited")" ]] && pass "R1 an edited line in the claude block is reported" || fail "R1 checker" "no drift reported for an edited block"
# A block missing its END marker.
grep -vxF '# END recipe examples/pi/Dockerfile.snippet' "$DF" > "${WORK}/unterminated"
[[ -n "$(_drift "${WORK}/unterminated")" ]] && pass "R2 a block without its END marker is reported" || fail "R2 checker" "missing END not reported"
# A snippet that moved on without a re-paste: compare against a changed snippet copy.
mkdir -p "${WORK}/repo/examples/pi" "${WORK}/repo/examples/claude" "${WORK}/repo/examples/dev-tools"
cp "${REPO}/examples/claude/Dockerfile.snippet" "${WORK}/repo/examples/claude/"
cp "${REPO}/examples/dev-tools/Dockerfile.snippet" "${WORK}/repo/examples/dev-tools/"
{ cat "${REPO}/examples/pi/Dockerfile.snippet"; echo 'RUN true'; } > "${WORK}/repo/examples/pi/Dockerfile.snippet"
[[ -n "$(REPO="${WORK}/repo" _drift "$DF")" ]] && pass "R3 a snippet changed without a re-paste is reported" || fail "R3 checker" "snippet drift not reported"
# D4's grep catches an agent install put back into the floor.
awk '{ print } /^FROM \$\{DEBIAN_IMAGE\} AS floor-base$/ { print "RUN npm install -g @anthropic-ai/claude-code" }' "$DF" > "${WORK}/agent-in-floor"
# shellcheck disable=SC2143 # a quiet grep at the end of a pipe can fail on a match (rip-cage-b8kd.71)
[[ -n "$(floor_stage "${WORK}/agent-in-floor" | grep -i -E "$_agent_re" | grep -v -E '^[[:space:]]*#')" ]] \
  && pass "R4 an agent install in the floor stage is caught" || fail "R4 floor grep" "agent install not caught"
for l in 'RUN apt-get install -y build-essential' 'COPY --from=go-builder /go/bin/bd /usr/local/bin/bd-real' 'RUN apt-get install -y gh'; do
  # shellcheck disable=SC2143 # a quiet grep at the end of a pipe can fail on a match (rip-cage-b8kd.71)
  [[ -n "$(awk -v l="$l" '{ print } /^FROM \$\{DEBIAN_IMAGE\} AS floor-base$/ { print l }' "$DF" | sed -n '/AS floor-base$/,/AS default$/p' | _tools_in)" ]] \
    && pass "R4b caught in the floor stage: ${l}" || fail "R4b floor tool grep" "not caught: ${l}"
done
# D6 goes red: a RUN added to the floor label stage, the label moved into floor-base
# (the pre-rip-cage-n7kw.11.7 cost shape), and a default stage that drops its own label.
awk '{ print } /^FROM floor-base AS floor$/ { print "RUN true" }' "$DF" > "${WORK}/floor-extra"
[[ -n "$(_d6 "${WORK}/floor-extra")" ]] && pass "R5 an extra instruction in the floor stage is caught" || fail "R5 D6" "extra floor line not caught"
awk '{ print } /^FROM \$\{DEBIAN_IMAGE\} AS floor-base$/ { print "ARG RC_VERSION=\"\"" }' "$DF" > "${WORK}/arg-in-base"
[[ -n "$(_d6 "${WORK}/arg-in-base")" ]] && pass "R6 RC_VERSION in floor-base is caught" || fail "R6 D6" "ARG in floor-base not caught"
grep -v -F 'LABEL org.opencontainers.image.version=' "$DF" > "${WORK}/no-label"
[[ -n "$(_d6 "${WORK}/no-label")" ]] && pass "R7 a missing version label is caught" || fail "R7 D6" "missing label not caught"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

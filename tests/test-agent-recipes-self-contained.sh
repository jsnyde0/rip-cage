#!/usr/bin/env bash
# tests/test-agent-recipes-self-contained.sh -- the claude and pi recipes carry their own
# install, env, wrap and config lines, and the floor's generic rc-wrap-tool helper puts the
# launch wrapper in front of each (rip-cage-n7kw.11.1).
#
# S-cases (host-only, always): the helper names no agent; cage/Dockerfile installs it and
# its wrap loop calls it; each snippet installs, sets its env, wraps through the helper,
# merges its boot fragment and COPYs only paths that exist from the repo root.
#
# B-cases (docker build, self-skip without docker or under RC_HOST_ONLY=1): builds a
# floor from cage/Dockerfile with every claude/pi/node/bun instruction removed, then
# floor + each snippet on its own, under scratch tags only (rip-cage-scratch:n7kw11-1-*,
# never rip-cage:latest). Proves the floor has no claude, pi or node (so a passing
# snippet cannot lean on the base: the bead's invalidation clause), that each binary
# resolves to a byte copy of the launch wrapper with an absolute <tool>-real behind it,
# that `<tool> --version` runs through it as the agent, and that a second rc-wrap-tool
# run is a no-op. Removes its scratch images on exit unless RC_KEEP_SCRATCH_IMAGES=1.
#
# NEEDS_CONTAINER for the B-cases only; they self-skip, the S-cases always run.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
DOCKERFILE="${REPO}/cage/Dockerfile"
HELPER="${REPO}/cage/boot/rc-wrap-tool"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }
finish() { echo "--- Results: ${FAILURES} failure(s) ---"; [[ $FAILURES -eq 0 ]]; exit $?; }

# --- S: static ---------------------------------------------------------------------------
[[ -f "$HELPER" ]] && sh -n "$HELPER" && pass "S1 rc-wrap-tool exists and parses" || fail "S1 helper" "missing or sh -n failed"
_named=$(grep -n -i -E '\b(claude|pi|codex)\b' "$HELPER" || true)
[[ -z "$_named" ]] && pass "S2 rc-wrap-tool names no agent" || fail "S2 helper names an agent" "$_named"
grep -qE '^COPY --chmod=0755 cage/boot/rc-wrap-tool /usr/local/bin/rc-wrap-tool$' "$DOCKERFILE" \
  && pass "S3 cage/Dockerfile installs rc-wrap-tool 0755" || fail "S3 cage/Dockerfile" "no COPY of rc-wrap-tool"
# shellcheck disable=SC2016  # literal Dockerfile text
grep -qF 'for _t in claude pi; do rc-wrap-tool "${_t}"; done' "$DOCKERFILE" \
  && pass "S4 cage/Dockerfile's wrap loop body is the helper" || fail "S4 wrap loop" "loop does not call rc-wrap-tool"

_snippet_checks() { # TOOL PACKAGE ENVVAR
  local t="$1" pkg="$2" env="$3" s="${REPO}/examples/$1/Dockerfile.snippet" code
  code=$(grep -v '^[[:space:]]*#' "$s")
  grep -qF "npm install -g ${pkg}@" <<<"$code" && pass "S5 ${t} snippet installs ${pkg}" || fail "S5 ${t}" "no npm install -g ${pkg}@"
  grep -qF 'deb.nodesource.com' <<<"$code" && grep -qE 'command -v npm .*\|\|' <<<"$code" \
    && pass "S6 ${t} snippet installs node behind a guard" || fail "S6 ${t}" "no guarded node install"
  grep -qE "^ENV ${env}=" <<<"$code" && pass "S7 ${t} snippet sets ${env}" || fail "S7 ${t}" "no ENV ${env}"
  grep -qE "^RUN rc-wrap-tool ${t}$" <<<"$code" && pass "S8 ${t} snippet wraps through rc-wrap-tool" || fail "S8 ${t}" "no RUN rc-wrap-tool ${t}"
  grep -qF "COPY examples/${t}/boot-fragment.json" <<<"$code" && grep -qF 'rc-boot-merge' <<<"$code" \
    && pass "S9 ${t} snippet merges its boot fragment" || fail "S9 ${t}" "no boot-fragment merge"
  jq -e --arg n "$t" '[.tools[] | select(.name == $n)] | length == 1' "${REPO}/examples/${t}/boot-fragment.json" >/dev/null 2>&1 \
    && pass "S10 ${t} boot fragment declares tools[] ${t}" || fail "S10 ${t}" "fragment lacks a ${t} entry"
  [[ "$(grep -E '^USER ' <<<"$code" | tail -n1)" == "USER agent" ]] && pass "S11 ${t} snippet's last USER is agent" || fail "S11 ${t}" "does not end on USER agent"
  local src missing=""
  while read -r src; do [[ -e "${REPO}/${src}" ]] || missing+=" ${src}"; done \
    < <(grep -E '^COPY ' <<<"$code" | grep -v -- '--from=' | awk '{ for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i }')
  [[ -z "$missing" ]] && pass "S12 ${t} snippet COPYs only repo-root paths that exist" || fail "S12 ${t}" "missing from repo root:${missing}"
}
_snippet_checks claude @anthropic-ai/claude-code CLAUDE_CONFIG_DIR
_snippet_checks pi @mariozechner/pi-coding-agent PI_CODING_AGENT_DIR

# --- B: build ----------------------------------------------------------------------------
if [[ "${RC_HOST_ONLY:-}" == 1 ]]; then echo "SKIP  B-cases: RC_HOST_ONLY=1 (NEEDS_CONTAINER)"; finish; fi
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "SKIP  B-cases: no reachable docker daemon (NEEDS_CONTAINER)"; finish
fi

TAG=rip-cage-scratch:n7kw11-1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-agent-recipes-XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  [[ "${RC_KEEP_SCRATCH_IMAGES:-}" == 1 ]] || docker rmi -f "${TAG}-floor" "${TAG}-claude" "${TAG}-pi" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# The floor: cage/Dockerfile minus every logical instruction (continuation lines joined)
# that installs or configures an agent, node or bun. debt: a filter over today's single-
# stage file; rip-cage-n7kw.11.2 gives cage/Dockerfile a real floor stage, and this
# becomes `--target floor`.
_drop='^ARG (CLAUDE_CODE_VERSION|PI_VERSION|BUN_VERSION)|^ENV CLAUDE_CONFIG_DIR|deb\.nodesource\.com|npm config set|npm install -g|for _t in claude pi|cage/agent/settings\.json|preference-keys|init\.d/(10-claude|20-pi)|skill-server\.py|/home/agent/\.claude '
RC_DROP="$_drop" awk '
  BEGIN { drop = ENVIRON["RC_DROP"] }
  { buf = buf $0 "\n"; joined = joined $0 " " }
  /\\$/ { next }
  { if (joined !~ drop) printf "%s", buf; buf = ""; joined = "" }
' "$DOCKERFILE" > "${WORK}/Dockerfile"
sed -i -E '0,/^FROM debian:trixie$/s//FROM debian:trixie AS floor/' "${WORK}/Dockerfile"
grep -q '^FROM debian:trixie AS floor$' "${WORK}/Dockerfile" && pass "B0 floor stage generated from cage/Dockerfile" \
  || { fail "B0 floor" "no runtime FROM line to name"; finish; }
_left=$(grep -n -E 'claude-code|pi-coding|nodesource|npm |CLAUDE_CONFIG_DIR|init\.d/(10-claude|20-pi)' "${WORK}/Dockerfile" | grep -v -E '^[0-9]+:\s*#' || true)
[[ -z "$_left" ]] && pass "B0b generated floor has no agent, node or npm instruction" || fail "B0b floor" "$_left"
for t in claude pi; do
  { echo; echo "FROM floor AS with-${t}"; cat "${REPO}/examples/${t}/Dockerfile.snippet"; } >> "${WORK}/Dockerfile"
done

_build() { # TARGET TAG
  local log="${WORK}/build-$1.log"
  if docker build -f "${WORK}/Dockerfile" --target "$1" -t "$2" "$REPO" >"$log" 2>&1; then return 0; fi
  echo "--- tail of $log ---"; tail -n 30 "$log"; return 1
}
_build floor "${TAG}-floor" && pass "B1 floor builds" || { fail "B1 floor" "docker build failed"; finish; }
_absent=$(docker run --rm --entrypoint /bin/sh "${TAG}-floor" -c 'for c in claude pi node npm; do command -v $c; done; true')
[[ -z "$_absent" ]] && pass "B2 floor has no claude, pi, node or npm (snippets cannot lean on the base)" \
  || fail "B2 floor" "still has: ${_absent}"

for t in claude pi; do
  _build "with-${t}" "${TAG}-${t}" && pass "B3 floor + ${t} snippet builds" || { fail "B3 ${t}" "docker build failed"; continue; }
  # shellcheck disable=SC2016  # expanded inside the container
  _out=$(docker run --rm --user agent --entrypoint /bin/bash "${TAG}-${t}" -c '
    t=$1; p=$(command -v "$t") || { echo "NOT-ON-PATH"; exit 1; }
    cmp -s "$p" /usr/local/lib/rip-cage/tool-launch-wrapper && echo "WRAPPED $p" || echo "NOT-WRAPPED $p"
    r=$(readlink "/usr/local/lib/rip-cage/bin/${t}-real"); case "$r" in /*) echo "REAL-ABS $r";; *) echo "REAL-REL $r";; esac
    v=$("$t" --version 2>/dev/null) && echo "VERSION-OK $(printf "%s\n" "$v" | tail -n1)" || echo "VERSION-FAIL $("$t" --version 2>&1)"
  ' _ "$t" 2>&1)
  grep -q '^WRAPPED ' <<<"$_out" && pass "B4 ${t} resolves to the floor launch wrapper ($(grep '^WRAPPED ' <<<"$_out" | cut -d' ' -f2))" \
    || fail "B4 ${t}" "$_out"
  grep -q '^REAL-ABS /' <<<"$_out" && pass "B5 ${t}-real is an absolute symlink" || fail "B5 ${t}-real" "$_out"
  grep -q '^VERSION-OK ' <<<"$_out" && pass "B6 ${t} --version runs through the wrapper as agent: $(grep '^VERSION-OK ' <<<"$_out" | cut -d' ' -f2- | head -n1)" \
    || fail "B6 ${t} --version" "$_out"
  _again=$(docker run --rm --user root --entrypoint /bin/sh "${TAG}-${t}" -c \
    "rc-wrap-tool ${t} && cmp -s \"\$(command -v ${t})\" /usr/local/lib/rip-cage/tool-launch-wrapper && ${t} --version >/dev/null 2>&1 && echo IDEMPOTENT" 2>&1)
  [[ "$_again" == *IDEMPOTENT* ]] && pass "B7 a second rc-wrap-tool ${t} is a no-op" || fail "B7 ${t} re-wrap" "$_again"
done
_bad=$(docker run --rm --user root --entrypoint /bin/sh "${TAG}-pi" -c 'rc-wrap-tool no-such-tool; echo "rc=$?"' 2>&1)
[[ "$_bad" == *"not on PATH"* && "$_bad" == *"rc=1"* ]] && pass "B8 rc-wrap-tool refuses a tool that is not installed" || fail "B8 refusal" "$_bad"
finish

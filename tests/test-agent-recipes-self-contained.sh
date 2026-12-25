#!/usr/bin/env bash
# tests/test-agent-recipes-self-contained.sh -- the claude, pi and codex recipes carry their
# own install, env, wrap and config lines, and the floor's generic rc-wrap-tool helper puts
# the launch wrapper in front of each (rip-cage-n7kw.11.1; codex rip-cage-n7kw.11.8).
#
# S-cases (host-only, always): the helper names no agent; cage/Dockerfile's floor stage
# installs it; each snippet installs, sets its env, wraps through the helper,
# merges its boot fragment and COPYs only paths that exist from the repo root.
#
# B-cases (docker build, self-skip without docker or under RC_HOST_ONLY=1): builds
# cage/Dockerfile's floor stage (`--target floor`, rip-cage-n7kw.11.2), then
# floor + each snippet on its own, under scratch tags only (rip-cage-scratch:n7kw11-1-*,
# never rip-cage:latest). Proves the floor has no claude, pi or node (so a passing
# snippet cannot lean on the base: the bead's invalidation clause), that each binary
# resolves to a byte copy of the launch wrapper with an absolute <tool>-real behind it,
# that `<tool> --version` runs through it as the agent and prints a version, and that a second rc-wrap-tool
# run is a no-op. The codex snippet builds on the bare floor too, and on floor + claude its
# node step adds no node (B9-B10). Removes its scratch images on exit unless
# RC_KEEP_SCRATCH_IMAGES=1.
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
_floor_wraps=$(awk '/^FROM \$\{DEBIAN_IMAGE\} AS floor-base$/ { on = 1 } /^FROM floor-base AS default$/ { on = 0 } on' "$DOCKERFILE" | grep -n 'rc-wrap-tool [a-z]' | grep -v -E '^[0-9]+:[[:space:]]*#' || true)
# shellcheck disable=SC2016  # the literal Dockerfile text, ${DEBIAN_IMAGE} unexpanded
grep -qxF 'FROM ${DEBIAN_IMAGE} AS floor-base' "$DOCKERFILE" && grep -q '^FROM floor-base AS default$' "$DOCKERFILE" \
  || _floor_wraps="floor stage start or end line not found in cage/Dockerfile"
[[ -z "$_floor_wraps" ]] && pass "S4 the floor stage wraps no tool itself (each snippet does)" || fail "S4 floor wraps" "$_floor_wraps"

_snippet_checks() { # TOOL PACKAGE ENVVAR ("-": the recipe sets no ENV) CONTEXT
  # CONTEXT is the build context the snippet's COPY paths resolve against: the repo root
  # for claude and pi, the recipe's own directory for codex (its files sit beside it).
  local t="$1" pkg="$2" env="$3" ctx="$4" s="${REPO}/examples/$1/Dockerfile.snippet" code
  code=$(grep -v '^[[:space:]]*#' "$s")
  grep -qF "npm install -g ${pkg}@" <<<"$code" && pass "S5 ${t} snippet installs ${pkg}" || fail "S5 ${t}" "no npm install -g ${pkg}@"
  grep -qF 'deb.nodesource.com' <<<"$code" && grep -qE 'command -v npm .*\|\|' <<<"$code" \
    && pass "S6 ${t} snippet installs node behind a guard" || fail "S6 ${t}" "no guarded node install"
  if [[ "$env" != - ]]; then
    grep -qE "^ENV ${env}=" <<<"$code" && pass "S7 ${t} snippet sets ${env}" || fail "S7 ${t}" "no ENV ${env}"
  fi
  grep -qE "^RUN rc-wrap-tool ${t}$" <<<"$code" && pass "S8 ${t} snippet wraps through rc-wrap-tool" || fail "S8 ${t}" "no RUN rc-wrap-tool ${t}"
  grep -qE "^COPY (examples/${t}/)?boot-fragment.json " <<<"$code" && grep -qF 'rc-boot-merge' <<<"$code" \
    && pass "S9 ${t} snippet merges its boot fragment" || fail "S9 ${t}" "no boot-fragment merge"
  jq -e --arg n "$t" '[.tools[] | select(.name == $n)] | length == 1' "${REPO}/examples/${t}/boot-fragment.json" >/dev/null 2>&1 \
    && pass "S10 ${t} boot fragment declares tools[] ${t}" || fail "S10 ${t}" "fragment lacks a ${t} entry"
  [[ "$(grep -E '^USER ' <<<"$code" | tail -n1)" == "USER agent" ]] && pass "S11 ${t} snippet's last USER is agent" || fail "S11 ${t}" "does not end on USER agent"
  local src missing=""
  while read -r src; do [[ -e "${ctx}/${src}" ]] || missing+=" ${src}"; done \
    < <(grep -E '^COPY ' <<<"$code" | grep -v -- '--from=' | awk '{ for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i }')
  [[ -z "$missing" ]] && pass "S12 ${t} snippet COPYs only paths that exist in its build context" || fail "S12 ${t}" "missing from ${ctx}:${missing}"
}
_snippet_checks claude @anthropic-ai/claude-code CLAUDE_CONFIG_DIR "$REPO"
_snippet_checks pi @earendil-works/pi-coding-agent PI_CODING_AGENT_DIR "$REPO"
_snippet_checks codex @openai/codex - "${REPO}/examples/codex"
# S13: one node install block, byte-identical in every npm recipe, so floor + any
# set of them installs node once (rip-cage-n7kw.11.8).
_node_block() { sed -n '/^# Node 22 LTS/,/fetch-retry-maxtimeout/p' "${REPO}/examples/$1/Dockerfile.snippet"; }
_ref=$(_node_block claude)
for t in pi codex; do
  [[ -n "$_ref" && "$(_node_block "$t")" == "$_ref" ]] && pass "S13 ${t} node block is byte-identical to claude's" \
    || fail "S13 ${t} node block" "differs from examples/claude's or is missing"
done

# --- B: build ----------------------------------------------------------------------------
if [[ "${RC_HOST_ONLY:-}" == 1 ]]; then echo "SKIP  B-cases: RC_HOST_ONLY=1 (NEEDS_CONTAINER)"; finish; fi
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "SKIP  B-cases: no reachable docker daemon (NEEDS_CONTAINER)"; finish
fi

TAG=rip-cage-scratch:n7kw11-1
LABEL_VERSION=0.0.0-recipes-test   # a scratch version; B11 reads it back off the floor image
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-agent-recipes-XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  [[ "${RC_KEEP_SCRATCH_IMAGES:-}" == 1 ]] || docker rmi -f "${TAG}-floor" "${TAG}-claude" "${TAG}-pi" \
    "${TAG}-codex" "${TAG}-claude-codex" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# The floor is cage/Dockerfile's own floor stage. Its later stages stay in the generated
# file; --target never builds them.
cp "$DOCKERFILE" "${WORK}/Dockerfile"
grep -q '^FROM floor-base AS floor$' "${WORK}/Dockerfile" && pass "B0 cage/Dockerfile has a floor stage" \
  || { fail "B0 floor" "no 'FROM floor-base AS floor' line"; finish; }
for t in claude pi; do
  { echo; echo "FROM floor AS with-${t}"; cat "${REPO}/examples/${t}/Dockerfile.snippet"; } >> "${WORK}/Dockerfile"
done

_build() { # TARGET TAG
  local log="${WORK}/build-$1.log"
  if docker build -f "${WORK}/Dockerfile" --target "$1" --build-arg "RC_VERSION=${LABEL_VERSION}" -t "$2" "$REPO" >"$log" 2>&1; then return 0; fi
  echo "--- tail of $log ---"; tail -n 30 "$log"; return 1
}
# _build_codex BASE TAG: BASE + the codex snippet verbatim, built the way its README says
# (files beside the Dockerfile, so the recipe's own directory is the context).
_build_codex() {
  local log="${WORK}/build-$2.log" df="${WORK}/Dockerfile.$2"
  { echo "FROM $1"; cat "${REPO}/examples/codex/Dockerfile.snippet"; } > "$df"
  if docker build -f "$df" -t "$2" "${REPO}/examples/codex" >"$log" 2>&1; then return 0; fi
  echo "--- tail of $log ---"; tail -n 30 "$log"; return 1
}
# _probe_wrapped IMAGE TOOL -> B4..B6 for TOOL in IMAGE (wrapper, absolute -real, --version as agent).
_probe_wrapped() {
  local img="$1" t="$2" _out
  # shellcheck disable=SC2016  # expanded inside the container
  _out=$(docker run --rm --user agent --entrypoint /bin/bash "$img" -c '
    t=$1; p=$(command -v "$t") || { echo "NOT-ON-PATH"; exit 1; }
    cmp -s "$p" /usr/local/lib/rip-cage/tool-launch-wrapper && echo "WRAPPED $p" || echo "NOT-WRAPPED $p"
    r=$(readlink "/usr/local/lib/rip-cage/bin/${t}-real"); case "$r" in /*) echo "REAL-ABS $r";; *) echo "REAL-REL $r";; esac
    # pi prints its version on stderr, the others on stdout. Exit 0 with no version is a miss (rip-cage-pznj).
    e=$(mktemp); rc=0; v=$("$t" --version 2>"$e") || rc=$?; [ -n "$v" ] || v=$(cat "$e"); v=$(printf "%s\n" "$v" | tail -n1)
    case "$rc:$v" in 0:*[0-9].[0-9]*) echo "VERSION-OK $v";; *) echo "VERSION-FAIL rc=$rc version=\"$v\" stderr: $(cat "$e")";; esac
  ' _ "$t" 2>&1)
  grep -q '^WRAPPED ' <<<"$_out" && pass "B4 ${t} resolves to the floor launch wrapper ($(grep '^WRAPPED ' <<<"$_out" | cut -d' ' -f2))" \
    || fail "B4 ${t}" "$_out"
  grep -q '^REAL-ABS /' <<<"$_out" && pass "B5 ${t}-real is an absolute symlink" || fail "B5 ${t}-real" "$_out"
  grep -q '^VERSION-OK ' <<<"$_out" && pass "B6 ${t} --version runs through the wrapper as agent: $(grep '^VERSION-OK ' <<<"$_out" | cut -d' ' -f2- | head -n1)" \
    || fail "B6 ${t} --version" "$_out"
}
_build floor "${TAG}-floor" && pass "B1 floor builds" || { fail "B1 floor" "docker build failed"; finish; }
_lbl=$(docker inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' "${TAG}-floor" 2>&1)
[[ "$_lbl" == "$LABEL_VERSION" ]] && pass "B11 --target floor carries the version label (${_lbl})" \
  || fail "B11 floor version label" "got '${_lbl}', want ${LABEL_VERSION} (rip-cage-n7kw.11.7)"
_absent=$(docker run --rm --entrypoint /bin/sh "${TAG}-floor" -c 'for c in claude pi node npm; do command -v $c; done; echo PROBED')
[[ "$_absent" == PROBED ]] && pass "B2 floor has no claude, pi, node or npm (snippets cannot lean on the base)" \
  || fail "B2 floor" "probe did not complete, or the floor still has: ${_absent}"

for t in claude pi; do
  _build "with-${t}" "${TAG}-${t}" && pass "B3 floor + ${t} snippet builds" || { fail "B3 ${t}" "docker build failed"; continue; }
  _probe_wrapped "${TAG}-${t}" "$t"
  _again=$(docker run --rm --user root --entrypoint /bin/sh "${TAG}-${t}" -c \
    "rc-wrap-tool ${t} && cmp -s \"\$(command -v ${t})\" /usr/local/lib/rip-cage/tool-launch-wrapper && ${t} --version >/dev/null 2>&1 && echo IDEMPOTENT" 2>&1)
  [[ "$_again" == *IDEMPOTENT* ]] && pass "B7 a second rc-wrap-tool ${t} is a no-op" || fail "B7 ${t} re-wrap" "$_again"
done
_bad=$(docker run --rm --user root --entrypoint /bin/sh "${TAG}-pi" -c 'rc-wrap-tool no-such-tool; echo "rc=$?"' 2>&1)
[[ "$_bad" == *"not on PATH"* && "$_bad" == *"rc=1"* ]] && pass "B8 rc-wrap-tool refuses a tool that is not installed" || fail "B8 refusal" "$_bad"

# B9-B10 (rip-cage-n7kw.11.8): the codex snippet builds on a bare floor (it brings node
# itself) and runs through the wrapper; on floor + claude its node step is a no-op.
if _build_codex "${TAG}-floor" "${TAG}-codex"; then
  pass "B9 floor + codex snippet builds"
  _probe_wrapped "${TAG}-codex" codex
else
  fail "B9 codex" "docker build failed"
fi
if [[ -n "$(docker images -q "${TAG}-claude")" ]] && _build_codex "${TAG}-claude" "${TAG}-claude-codex"; then
  # Both recipes' node steps show in the history; node installs once when only the first
  # (claude's) adds the nodejs package and codex's adds just npm config (well under 1 MB).
  _node_layers=$(docker history --no-trunc --format '{{.Size}}\t{{.CreatedBy}}' "${TAG}-claude-codex" | grep -F 'command -v npm' | cut -f1)
  _n=$(grep -c . <<<"$_node_layers"); _codex_layer=$(head -n1 <<<"$_node_layers")
  [[ "$_n" == 2 && "$_codex_layer" =~ ^[0-9.]+(B|kB)$ ]] \
    && pass "B10 floor + claude + codex installs node once (codex's node step adds ${_codex_layer})" \
    || fail "B10 node twice?" "node-step layer sizes, newest first: $(tr '\n' ' ' <<<"$_node_layers")"
else
  fail "B10 claude + codex" "floor + claude image missing or the codex build on it failed"
fi
finish

#!/usr/bin/env bash
# tests/test-floor-descriptor-names-no-tool.sh -- the floor's boot descriptor
# names no tool; the default image's composed descriptor carries claude and pi;
# a recipe that declares pi or codex carries a state key (rip-cage-n7kw.11.6);
# pi's is its sessions dir (rip-cage-78m3).
#
#   D1 cage/boot/boot.json (the floor stage's /etc/rip-cage/boot.json) has an
#      empty tools[]: a floor-only image names no agent, so rc up on it warns
#      about no agent's state dirs (ADR-005 D12: the floor names no tool).
#   D2 the composed default descriptor (tests/_default-descriptor.sh, the same
#      rc-boot-merge run the Dockerfile's default stage does) carries claude with
#      its launch and two state dirs, and pi with its sessions dir as state.
#   D3 every shipped fragment that declares pi or codex carries a state key:
#      rc-boot-merge replaces a tools[] entry wholesale by name, so a fragment
#      without the key drops it.
#   D4 rc's own "lists tools but declares no state" check stays quiet on floor +
#      each pi/codex recipe fragment, and still fires on a stateless entry.
#
# Host-only: jq and the real rc-boot-merge and rc; no docker, no msb.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${RC_UNDER_TEST:-${REPO_ROOT}/rc}"
FLOOR="${REPO_ROOT}/cage/boot/boot.json"
MERGE="${REPO_ROOT}/cage/boot/rc-boot-merge"
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

echo "=== test-floor-descriptor-names-no-tool.sh ==="

T=$(mktemp -d /tmp/rc-floordesc-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
cleanup() { rm -rf "$T"; }
trap cleanup EXIT

# D1
if jq -e '.tools == []' "$FLOOR" >/dev/null 2>&1; then
  pass "D1 the floor descriptor's tools[] is empty"
else
  fail "D1 floor tools[]" "$(jq -c '.tools' "$FLOOR" 2>&1)"
fi

# D2
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
if rc_default_descriptor "$T/default.json" 2>"$T/compose.err" \
   && jq -e '
        (.tools | map(.name)) == ["claude", "pi"]
        and (.tools[0].launch | type) == "string" and (.tools[0].launch | length) > 0
        and .tools[0].state == ["/home/agent/.claude/projects", "/home/agent/.claude/sessions"]
        and .tools[1] == {"name": "pi", "state": ["/home/agent/.pi/agent/sessions"]}' "$T/default.json" >/dev/null 2>&1; then
  pass "D2 the composed default descriptor carries claude (launch + state) and pi"
else
  fail "D2 composed default" "$(cat "$T/compose.err" 2>/dev/null) $(jq -c '.tools' "$T/default.json" 2>&1)"
fi

# D3
_missing=""
for _f in "${REPO_ROOT}"/examples/*/boot-fragment.json; do
  _bad=$(jq -r '(.tools // [])[] | select(.name == "pi" or .name == "codex") | select(has("state") | not) | .name' "$_f" 2>&1)
  [[ -n "$_bad" ]] && _missing+="${_f#"${REPO_ROOT}"/}:${_bad} "
done
if [[ -z "$_missing" ]]; then
  pass "D3 every fragment declaring pi or codex carries a state key"
else
  fail "D3 fragments without state" "$_missing"
fi

# D4
_undeclared() { bash -c 'source "$1"; _rc_state_undeclared "$(cat "$2")"' _ "$RC" "$1"; }
_loud=""
for _r in pi codex dcg herdr-pi; do
  _d="$T/floor-${_r}.json"; cp "$FLOOR" "$_d"; chmod u+w "$_d"
  if ! RC_BOOT_DESCRIPTOR="$_d" sh "$MERGE" "${REPO_ROOT}/examples/${_r}/boot-fragment.json" >/dev/null 2>"$T/merge.err"; then
    _loud+="${_r}(merge failed: $(cat "$T/merge.err")) "; continue
  fi
  _undeclared "$_d" && _loud+="${_r} "
done
printf '{"tools":[{"name":"faketool"}]}\n' > "$T/stateless.json"
if [[ -z "$_loud" ]] && _undeclared "$T/stateless.json"; then
  pass "D4 floor + pi/codex/dcg/herdr-pi declares state; a stateless entry still warns"
else
  fail "D4 undeclared-state check" "warned on: ${_loud:-none}; stateless control fired: $(_undeclared "$T/stateless.json" && echo yes || echo no)"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All ${TOTAL} checks passed."
  exit 0
fi
echo "${FAILURES} of ${TOTAL} checks FAILED."
exit 1

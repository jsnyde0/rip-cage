#!/usr/bin/env bash
# tests/test-up-image-provenance.sh -- rip-cage-i66t: an image loaded into
# msb's cache by msb < 0.8.2 carries no record of how it entered the cache,
# so msb >= 0.8.2 checks a registry before creating a NEW sandbox from it and
# fails with "Not authorized" (upstream docs/migrations/v0.8.mdx, "Images
# loaded from local archives"; reproduced on 0.7.8 -> 0.8.4, 2026-12-10).
# Existing sandboxes still resume. `msb create --pull never` does not help;
# a fresh `msb load` of the same image does. rc's create-failure message must
# name that one-time reload, not just echo msb's registry error.
#
# Host tier: fake msb (tests/_fake-runtime-lib.sh), no live cage.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

T=$(mktemp -d /tmp/rc-provenance-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
LOG="${T}/calls.log"
: > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
cleanup() { rm -rf "$T" "$FAKE_BIN"; }
trap cleanup EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
export PATH="${FAKE_BIN}:${PATH}"
unset RC_STATE_DIR RC_PYTHON3 RC_CAGE_CONF FAKE_MSB_INSPECT_FILE

mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" \
  "$T/ws/.git/hooks" "$T/ws/.git/info" "$T/conf" "$T/cwd"
: > "$T/ws/.git/config"

CONF="$T/conf/cage.yaml"
{
  printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$T/ws"
  printf "  - \"%s/.claude/projects:/home/agent/.claude/projects\"\n  - \"%s/.claude/sessions:/home/agent/.claude/sessions\"\n" "$HOME" "$HOME"
  printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
} > "$CONF"

NOAUTH='error: image error: registry error: Not authorized: url https://index.docker.io/v2/library/rip-cage/manifests/latest'

OUT=''; EX=0
run_up() { # [VAR=val ...] -- ARGS...
  local -a _envs=()
  while [[ "$1" != -- ]]; do _envs+=("$1"); shift; done
  shift
  : > "$LOG"
  OUT=$(cd "$T/cwd" && env ${_envs[@]+"${_envs[@]}"} "$RC" "$@" 2>&1 </dev/null)
  EX=$?
}

echo "=== P1: a 'Not authorized' create failure names the one-time reload ==="
run_up "FAKE_MSB_CREATE_EXIT=1" "FAKE_MSB_CREATE_STDERR=${NOAUTH}" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && grep -q '^msb create' "$LOG"; then pass "P1a: create was attempted and rc exits non-zero (${EX})"; else fail "P1a: ex=${EX} ${OUT}"; fi
if [[ "$OUT" == *"Not authorized"* ]]; then pass "P1b: msb's own error is still shown"; else fail "P1b: ${OUT}"; fi
if [[ "$OUT" == *"docker save rip-cage:latest | msb load --tag rip-cage:latest"* && "$OUT" == *"rc build"* && "$OUT" == *"0.8.2"* ]]; then
  pass "P1c: the reload command, rc build and the msb 0.8.2 cause are named"
else
  fail "P1c: ${OUT}"
fi

echo "=== P2: JSON output carries a distinct code ==="
run_up "FAKE_MSB_CREATE_EXIT=1" "FAKE_MSB_CREATE_STDERR=${NOAUTH}" -- --output json up --conf "$CONF" "$T/ws"
_code=$(printf '%s\n' "$OUT" | grep '^{' | jq -r '.code // empty' 2>/dev/null | head -1)
if [[ "$EX" -ne 0 && "$_code" == "IMAGE_RELOAD_NEEDED" ]]; then pass "P2: code IMAGE_RELOAD_NEEDED"; else fail "P2: ex=${EX} code=${_code} ${OUT}"; fi

echo "=== P3: any other create failure keeps the generic message ==="
run_up "FAKE_MSB_CREATE_EXIT=1" "FAKE_MSB_CREATE_STDERR=error: something else broke" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 && "$OUT" == *"failed to create container"* && "$OUT" == *"something else broke"* && "$OUT" != *"msb load --tag"* ]]; then
  pass "P3: generic failure, no reload hint"
else
  fail "P3: ex=${EX} ${OUT}"
fi

echo ""
[[ "$FAILURES" -eq 0 ]] && echo "All checks passed" || echo "${FAILURES} check(s) failed"
exit "$FAILURES"

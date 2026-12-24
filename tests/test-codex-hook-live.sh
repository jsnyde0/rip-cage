#!/usr/bin/env bash
# test-codex-hook-live.sh -- the codex recipe's init hook (examples/codex/init.d/50-codex) in a
# LIVE cage booted from a codex-composed image (rip-cage-n7kw.12.7).
#
# WHY LIVE. What matters is the file the booted cage ends up with: ~/.codex/auth.json, mode
# 0600, owned by the agent, copied from a :ro mounted placeholder directory that makes ~/.codex
# parents root-owned. A host run proves the script, not the boot (the bead's invalidation
# clause). The image is the recipe's own Dockerfile.snippet verbatim, FROM the base, with the
# recipe's boot-fragment.json and init.d/ beside it, exactly as an operator composes it.
#
#   C1  the composed image boots; init prints "init hook 50-codex: completed"; the entry for
#       codex in the descriptor carries no init field; ~/.codex/auth.json is mode 0600 and
#       holds the placeholder's bytes.
#   C2  a second init run (resume) re-copies: a changed placeholder lands, mode stays 0600.
#
# Tier: NEEDS_CONTAINER. Self-skips when docker or msb is absent, or when there is no base
# image. RC_CODEXHOOK_BASE_TAG (default: RC_IMAGE, else rip-cage:latest) names the base, which
# must be built from this tree. Needs network for the snippet's `npm install -g @openai/codex`.
#
# SCRATCH-TAG DISCIPLINE: builds only under a scratch tag and NEVER rebuilds or msb-loads the
# base. ONE cage is up at a time and destroyed at the end.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
RECIPE="${SCRIPT_DIR}/../examples/codex"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1" >&2; FAILURES=$((FAILURES + 1)); }

BASE_TAG="${RC_CODEXHOOK_BASE_TAG:-${RC_IMAGE:-rip-cage:latest}}"
if ! command -v docker >/dev/null 2>&1 || ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: docker and msb are both required for the codex hook's live proof (NEEDS_CONTAINER)."
  exit 0
fi
if ! docker image inspect "$BASE_TAG" >/dev/null 2>&1; then
  echo "SKIP: no ${BASE_TAG} to extend -- run 'rc build' first (NEEDS_CONTAINER)."
  exit 0
fi

WORK=$(_host_scratch_mktemp_d codexhook)
TAG="rip-cage-x-codexhook:1"
LIVE_CAGE=""
cleanup() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1
  docker image rm -f "$TAG" >/dev/null 2>&1
  msb image remove -f "$TAG" >/dev/null 2>&1
  rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

# The recipe, composed the way its README says: snippet between FROM and the end, files beside it.
D="${WORK}/img"
mkdir -p "$D/init.d"
cp "$RECIPE/boot-fragment.json" "$D/"
cp "$RECIPE/init.d/50-codex" "$D/init.d/"
# RED CONTROL: RC_CODEXHOOK_OMIT_HOOK=1 drops the snippet's 50-codex COPY line, which is what an
# image built from a snippet without the hook looks like; C1 and C2 must then go red.
{ echo "FROM ${BASE_TAG}"
  if [[ "${RC_CODEXHOOK_OMIT_HOOK:-}" == 1 ]]; then grep -v '^COPY --chmod=0555 init.d/50-codex' "$RECIPE/Dockerfile.snippet"
  else cat "$RECIPE/Dockerfile.snippet"; fi; } > "$D/Dockerfile"

echo "=== C1: codex-composed image boots; placeholder lands as mode 0600 ==="
if ! RC_IMAGE="$TAG" "$RC" build --file "$D/Dockerfile" >"${WORK}/build.log" 2>&1 \
   || ! docker save "$TAG" -o "${WORK}/img.tar" >/dev/null 2>&1 \
   || ! msb load --tag "$TAG" -i "${WORK}/img.tar" >/dev/null 2>&1; then
  fail "building/loading the codex-composed image failed"
  tail -20 "${WORK}/build.log" >&2
else
  rm -f "${WORK}/img.tar"
  # The placeholder directory is mounted :ro at ~/rc-codex-placeholder, as the README's config lines do.
  PH="${WORK}/placeholder"
  mkdir -p "$PH"
  printf '{"tokens":{"access_token":"PLACEHOLDER-ONE"}}\n' > "$PH/auth.json"
  chmod 0444 "$PH/auth.json"
  PROJ="${WORK}/proj"
  mkdir -p "$PROJ"
  CONF=$(cage_conf_for "$PROJ" "$TAG")
  PH_REAL=$(cd "$PH" && pwd -P)
  sed -i "0,/^mounts:/s||mounts:\n  - \"${PH_REAL}:/home/agent/rc-codex-placeholder:ro\"|" "$CONF"
  LIVE_CAGE="$(basename "$(dirname "$PROJ")")-$(basename "$PROJ")"
  scratch_cage_register "$LIVE_CAGE"
  UP_RC=0
  RC_CAGE_CONF="$CONF" "$RC" up "$PROJ" </dev/null >"${WORK}/up.log" 2>&1 || UP_RC=$?
  if [[ "$UP_RC" -eq 0 ]] && grep -q 'init hook 50-codex: completed' "${WORK}/up.log"; then
    pass "rc up exit 0 and the 50-codex hook completed"
  else
    fail "rc up exit ${UP_RC}; no 'init hook 50-codex: completed'"
    grep -E 'ERROR|FAIL|WARNING|50-codex' "${WORK}/up.log" | head -10 >&2
  fi
  MODE=$(msb exec "$LIVE_CAGE" -- stat -c '%a %U' /home/agent/.codex/auth.json 2>/dev/null | tr -d '\r')
  if [[ "$MODE" == "600 agent" ]]; then
    pass "the guest's .codex/auth.json is mode 0600, owned by agent"
  else
    fail "the guest's .codex/auth.json is '${MODE:-absent}', expected '600 agent'"
  fi
  if grep -q 'PLACEHOLDER-ONE' <<<"$(msb exec "$LIVE_CAGE" -- cat /home/agent/.codex/auth.json 2>/dev/null)"; then
    pass "auth.json holds the placeholder's bytes"
  else
    fail "auth.json does not hold the placeholder"
  fi
  if msb exec "$LIVE_CAGE" -- jq -e '[.tools[] | select(.name=="codex")] | length == 1 and (.[0] | has("init") | not)' /etc/rip-cage/boot.json >/dev/null 2>&1; then
    pass "the descriptor has one codex entry and it carries no init field"
  else
    fail "the descriptor's codex entry is missing or carries init"
  fi

  echo "=== C2: a second init run re-copies a changed placeholder, mode stays 0600 ==="
  rm -f "$PH/auth.json"
  printf '{"tokens":{"access_token":"PLACEHOLDER-TWO"}}\n' > "$PH/auth.json"
  chmod 0444 "$PH/auth.json"
  msb exec "$LIVE_CAGE" -- /usr/local/bin/init-rip-cage.sh >"${WORK}/init2.log" 2>&1
  INIT2=$?
  MODE2=$(msb exec "$LIVE_CAGE" -- stat -c '%a' /home/agent/.codex/auth.json 2>/dev/null | tr -d '\r')
  if [[ "$INIT2" -eq 0 && "$MODE2" == "600" ]] \
     && grep -q 'PLACEHOLDER-TWO' <<<"$(msb exec "$LIVE_CAGE" -- cat /home/agent/.codex/auth.json 2>/dev/null)"; then
    pass "second init exit 0, new placeholder landed, mode ${MODE2}"
  else
    fail "second init exit ${INIT2}, mode '${MODE2}', or the changed placeholder did not land"
    tail -5 "${WORK}/init2.log" >&2
  fi
fi

echo
if [[ "$FAILURES" -eq 0 ]]; then echo "All codex hook live cases passed."; exit 0; fi
echo "${FAILURES} codex hook live case(s) FAILED." >&2
exit 1

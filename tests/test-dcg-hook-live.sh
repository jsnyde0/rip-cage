#!/usr/bin/env bash
# test-dcg-hook-live.sh -- the dcg recipe's init hook (examples/dcg/init.d/80-dcg-guard): its refusals,
# proven in LIVE cages booted from real built images through
# the real init-rip-cage.sh (rip-cage-n7kw.12.6).
#
# WHY LIVE. The hook is the fail-closed guard: what it must do is read the REAL file owners,
# modes, descriptor and PATH of a booted cage and refuse the boot. A host run with stubbed
# stat / command -v proves nothing about that (the bead's invalidation clause), so every case
# builds a dcg composition FROM the base, boots a cage on it with `rc up`, and reads what init
# did. The composition uses the recipe's own files (dcg-guard, config.toml, dcg-gate.ts,
# boot-fragment.json, the hook) installed the way examples/dcg/Dockerfile.snippet installs
# them; the ONE substitution is a stub /usr/local/bin/dcg (an executable that exits 0), because
# compiling dcg from source costs minutes and the hook only tests that the binary is
# executable. The guard's own blocking is proven by examples/dcg/smoke.sh under `rc test`.
#
#   D1  healthy composition: boots, prints the three "verified" lines, the hook completes; a second
#       init run (resume) is stable.
#   D2  dcg-guard wrapper missing        -> boot refused, hook exit 100, message names the wrapper.
#   D3  pi launch line without -e gate   -> boot refused, hook exit 100, message names tools[pi].launch.
#   D4  malformed config.toml            -> boot refused, hook exit 100, message says malformed TOML.
#   D5  managed-settings.json missing    -> boot refused, hook exit 100, message names the file.
#   D6  managed-settings.json without the dcg-guard hook -> boot refused, says it does not run it.
#   D7  managed-settings.json agent-owned -> boot refused, names the owner (D5-D7: rip-cage-rsh9.9).
#       The FLOOR PROBE refuses this one: it checks a guard file's owner before any hook runs. The
#       hook's own owner check is the second layer; tests/test-dcg-hook-moved.sh covers it.
#
# RED CONTROL. RC_DCGHOOK_OMIT_HOOK=1 leaves the 80-dcg-guard COPY out of every composition,
# which is what an image built from the old snippet looks like (the guard files, no boot-time
# check; the floor does not require a recipe's piece, ADR-025 D2). D1-D6 then go red: the
# healthy image prints no verified lines and the faulty ones boot (D7 stays green: the floor's). Run it once to see the suite fail.
#
# Tier: NEEDS_CONTAINER. Self-skips when docker or msb is absent, or when there is no base
# image to extend. RC_DCGHOOK_BASE_TAG (default: RC_IMAGE, else rip-cage:latest) names the
# base, which must be built from this tree .
#
# SCRATCH-TAG DISCIPLINE: builds only under scratch tags and NEVER rebuilds or msb-loads the
# base. ONE cage is up at a time; each is destroyed before the next is created.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
RECIPE="${SCRIPT_DIR}/../examples/dcg"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1" >&2; FAILURES=$((FAILURES + 1)); }

BASE_TAG="${RC_DCGHOOK_BASE_TAG:-${RC_IMAGE:-rip-cage:latest}}"
if ! command -v docker >/dev/null 2>&1 || ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: docker and msb are both required for the dcg hook's live proof (NEEDS_CONTAINER)."
  exit 0
fi
if ! docker image inspect "$BASE_TAG" >/dev/null 2>&1; then
  echo "SKIP: no ${BASE_TAG} to extend -- run 'rc build' first (NEEDS_CONTAINER)."
  exit 0
fi

WORK=$(_host_scratch_mktemp_d dcghook)
BUILT_TAGS=()
LIVE_CAGE=""

cleanup() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1
  if [[ "${#BUILT_TAGS[@]}" -gt 0 ]]; then
    docker image rm -f "${BUILT_TAGS[@]}" >/dev/null 2>&1
    msb image remove -f "${BUILT_TAGS[@]}" >/dev/null 2>&1
  fi
  rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

# compose <slug> <fault> -- write $WORK/<slug>/ (Dockerfile + the recipe's files). <fault> is
# one of: none, nowrap, nolaunch, badtoml, noccset, unwired, ccowner.
compose() {
  local _slug="$1" _fault="$2" _d="${WORK}/$1" _hookcopy="" _fix=""
  mkdir -p "$_d/init.d"
  cp "$RECIPE/dcg-guard" "$RECIPE/config.toml" "$RECIPE/ripcage-testsentinel-rule.yaml" \
     "$RECIPE/rip-cage-extra-rules.yaml" "$RECIPE/dcg-gate.ts" "$RECIPE/boot-fragment.json" \
     "$RECIPE/managed-settings.json" "$_d/"
  cp "$RECIPE/init.d/80-dcg-guard" "$_d/init.d/"
  if [[ "${RC_DCGHOOK_OMIT_HOOK:-}" != 1 ]]; then
    _hookcopy='COPY --chmod=0555 init.d/80-dcg-guard /etc/rip-cage/init.d/80-dcg-guard'
  fi
  case "$_fault" in
    nowrap)   _fix='RUN rm -f /usr/local/lib/rip-cage/bin/dcg-guard' ;;
    nolaunch) _fix='RUN jq '"'"'(.tools[] | select(.name=="pi") | .launch) = "/usr/local/lib/rip-cage/bin/pi-real"'"'"' /etc/rip-cage/boot.json > /tmp/b.json && cat /tmp/b.json > /etc/rip-cage/boot.json && rm -f /tmp/b.json' ;;
    badtoml)  _fix='RUN printf "= = not toml" > /usr/local/lib/rip-cage/dcg/config.toml' ;;
    noccset)  _fix='RUN rm -f /etc/claude-code/managed-settings.json' ;;
    unwired)  _fix='RUN echo "{}" > /etc/claude-code/managed-settings.json' ;;
    ccowner)  _fix='RUN chown agent /etc/claude-code/managed-settings.json' ;;
  esac
  cat > "$_d/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
RUN printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/dcg && chown root:root /usr/local/bin/dcg && chmod 0755 /usr/local/bin/dcg
COPY dcg-guard /usr/local/lib/rip-cage/bin/dcg-guard
RUN chown root:root /usr/local/lib/rip-cage/bin/dcg-guard && chmod 0755 /usr/local/lib/rip-cage/bin/dcg-guard
COPY config.toml /usr/local/lib/rip-cage/dcg/config.toml
COPY ripcage-testsentinel-rule.yaml /usr/local/lib/rip-cage/dcg/fixtures/ripcage-testsentinel-rule.yaml
COPY rip-cage-extra-rules.yaml /usr/local/lib/rip-cage/dcg/rip-cage-extra-rules.yaml
RUN chown -R root:root /usr/local/lib/rip-cage/dcg && chmod 0644 /usr/local/lib/rip-cage/dcg/config.toml
COPY dcg-gate.ts /etc/rip-cage/pi/dcg-gate.ts
RUN chown root:root /etc/rip-cage/pi /etc/rip-cage/pi/dcg-gate.ts && chmod 0755 /etc/rip-cage/pi && chmod 0644 /etc/rip-cage/pi/dcg-gate.ts
RUN mkdir -p /etc/claude-code && chown root:root /etc/claude-code && chmod 0755 /etc/claude-code
COPY managed-settings.json /etc/claude-code/managed-settings.json
RUN chown root:root /etc/claude-code/managed-settings.json && chmod 0644 /etc/claude-code/managed-settings.json
COPY boot-fragment.json /tmp/dcg-boot.json
RUN rc-boot-merge /tmp/dcg-boot.json && rm -f /tmp/dcg-boot.json
${_hookcopy}
${_fix}
USER agent
DOCKER
}

# build_extension <slug> <tag> -- build $WORK/<slug>/Dockerfile under <tag>, load it into msb.
build_extension() {
  local _slug="$1" _tag="$2"
  BUILT_TAGS+=("$_tag")
  RC_IMAGE="$_tag" "$RC" build --file "${WORK}/${_slug}/Dockerfile" >"${WORK}/${_slug}-build.log" 2>&1 || return 1
  docker save "$_tag" -o "${WORK}/${_slug}.tar" >/dev/null 2>&1 || return 1
  msb load --tag "$_tag" -i "${WORK}/${_slug}.tar" >/dev/null 2>&1 || return 1
  rm -f "${WORK}/${_slug}.tar"
  return 0
}

UP_RC=0
boot_cage() {
  local _slug="$1" _tag="$2"
  local _proj="${WORK}/${_slug}-proj"
  mkdir -p "$_proj"
  local _conf
  _conf=$(cage_conf_for "$_proj" "$_tag")
  LIVE_CAGE="$(basename "$(dirname "$_proj")")-$(basename "$_proj")"
  scratch_cage_register "$LIVE_CAGE"
  UP_RC=0
  RC_CAGE_CONF="$_conf" "$RC" up "$_proj" </dev/null >"${WORK}/${_slug}-up.log" 2>&1 || UP_RC=$?
}

drop_cage() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1 && scratch_cage_deregister "$LIVE_CAGE"
  LIVE_CAGE=""
  return 0
}

# case_run <slug> <fault> -- compose, build and boot; return 1 (with a FAIL) if the image cannot be built.
case_run() {
  compose "$1" "$2"
  if ! build_extension "$1" "rip-cage-x-dcghook-$1:1"; then
    fail "$1: building/loading the image failed"; tail -20 "${WORK}/$1-build.log" >&2; return 1
  fi
  boot_cage "$1" "rip-cage-x-dcghook-$1:1"
}

# expect_hook_refusal <slug> <message-fragment> <what>
expect_hook_refusal() {
  local _log="${WORK}/$1-up.log"
  if [[ "$UP_RC" -ne 0 ]] && grep -q 'init hook 80-dcg-guard refused the boot (exit 100)' "$_log" \
     && grep -qF -- "$2" "$_log"; then
    pass "$3: rc up refused (exit ${UP_RC}), hook 80-dcg-guard exit 100, naming '$2'"
  else
    fail "$3: expected a refusal by the hook naming '$2' (rc up exit ${UP_RC})"
    grep -E 'ERROR|FAIL|80-dcg-guard|Initialization complete' "$_log" | head -8 >&2
  fi
}

echo "=== D1: healthy composition boots and verifies ==="
if case_run healthy none; then
  L="${WORK}/healthy-up.log"
  if [[ "$UP_RC" -eq 0 ]] && grep -q 'dcg-guard wrapper verified' "$L" \
     && grep -q 'Claude Code guard verified' "$L" && grep -q 'pi-cage guard verified' "$L"; then
    pass "healthy: rc up exit 0 and all three verified lines printed"
  else
    fail "healthy: rc up exit ${UP_RC}; expected all three verified lines"; grep -E 'ERROR|FAIL|verified|80-dcg-guard' "$L" | head -12 >&2
  fi
  msb exec "$LIVE_CAGE" -- /usr/local/bin/init-rip-cage.sh >"${WORK}/healthy-init2.log" 2>&1
  _r2=$?
  if [[ "$_r2" -eq 0 ]] && grep -q 'pi-cage guard verified' "${WORK}/healthy-init2.log"; then
    pass "a second init run (resume) is stable: exit 0, guard verified again"
  else
    fail "second init run exit ${_r2}"; tail -5 "${WORK}/healthy-init2.log" >&2
  fi
  drop_cage
fi

echo "=== D2: missing dcg-guard wrapper ==="
case_run nowrap nowrap && { expect_hook_refusal nowrap 'dcg-guard wrapper not found' D2; drop_cage; }
echo "=== D3: pi launch line without -e gate ==="
case_run nolaunch nolaunch && { expect_hook_refusal nolaunch "does not carry '-e /etc/rip-cage/pi/dcg-gate.ts'" D3; drop_cage; }
echo "=== D4: malformed config.toml ==="
case_run badtoml badtoml && { expect_hook_refusal badtoml 'malformed TOML' D4; drop_cage; }
echo "=== D5: Claude Code managed-settings.json missing ==="
case_run noccset noccset && { expect_hook_refusal noccset '/etc/claude-code/managed-settings.json not found' D5; drop_cage; }
echo "=== D6: managed-settings.json does not run dcg-guard ==="
case_run unwired unwired && { expect_hook_refusal unwired 'does not run /usr/local/lib/rip-cage/bin/dcg-guard' D6; drop_cage; }
echo "=== D7: managed-settings.json owned by the agent ==="
if case_run ccowner ccowner; then
  L="${WORK}/ccowner-up.log"
  if [[ "$UP_RC" -ne 0 ]] && grep -qE 'FAIL.*guard-file /etc/claude-code/managed-settings\.json .*owned by agent:' "$L" \
     && grep -q 'the containment floor probe failed in the cage' "$L"; then
    pass "D7: rc up refused (exit ${UP_RC}), floor probe naming the agent-owned managed-settings.json"
  else
    fail "D7: expected the floor probe to refuse the agent-owned managed-settings.json (rc up exit ${UP_RC})"
    grep -E 'ERROR|FAIL|80-dcg-guard|Initialization complete' "$L" | head -8 >&2
  fi
  drop_cage
fi

echo
if [[ "$FAILURES" -eq 0 ]]; then echo "All dcg hook live cases passed."; exit 0; fi
echo "${FAILURES} dcg hook live case(s) FAILED." >&2
exit 1

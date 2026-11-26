#!/usr/bin/env bash
# test-claude-json-seed-synthesis.sh — NEEDS_CONTAINER host-tier test
#
# Verifies init-rip-cage.sh's R4 seed synthesis (rip-cage-vwka, rip-cage-p4ss.8):
# the host ~/.claude.json is never mounted (ADR-027 D5 floor row), so init
# writes a minimal synthesized seed carrying hasCompletedOnboarding:true --
# interactive claude then skips the theme+login onboarding screens instead of
# hitting an unusable-in-cage browser OAuth login wall (proven manually
# 2026-07-06). The seed is rewritten on every boot, so a cage whose seed was
# once copied from the host file (a pre-p4ss.8 cage) holds the synthesized one
# after its first boot without the mount.
#
# rc adds no Claude-config mount of its own and `rc up` refuses a config that
# mounts the host file, so no cage here has one.
#
# Coverage, across two cages: NP (a plain cage) and LG (a cage seeded the way a
# pre-p4ss.8 init did, with a marker key planted in the seed and in
# ~/.claude/.claude.json, then stopped and resumed).
#   V1  -- seed synthesized (NP)
#   V1b -- synthesized seed carries no oauthAccount / credential-shaped fields
#   V2  -- a sentinel written into the seed is replaced by the synthesized seed
#          on resume (real msb-stop + rc-up): the seed is never host-derived
#   V4  -- claude-wrapper 'no seed' WARNING does not fire once a seed is
#          present. Copies the UNMODIFIED canonical wrapper
#          (examples/claude/claude-session-wrapper.sh) into the cage and stubs
#          only REAL_CLAUDE (so exec doesn't spend a real model call) -- the
#          wrapper source itself is never edited, only a container-local copy.
#   V5  -- genuinely-broken case: the WARNING still fires when no seed exists
#          at all (keeps the wrapper's fail-loud fallback alive)
#   V7  -- LG: after resume, the planted marker is gone from the seed and from
#          ~/.claude/.claude.json, and absent from everywhere under /home/agent
#   V8  -- NP: nothing is mounted at /home/agent/.claude.json
#
# CRITICAL: run-host.sh exports RC_CONFIG_GLOBAL pointing to a benign fixture
# for the whole suite. Standalone runs must not inherit a dev machine's real
# global config (e.g. a promoted network.egress.mediator that requires
# egress=on — see rip-cage-u2ro). unset here and sandbox HOME/XDG_CONFIG_HOME
# per cage, matching the test-auto-seed.sh pattern.
unset RC_CONFIG_GLOBAL

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/_cage-lookup-lib.sh
source "${SCRIPT_DIR}/_cage-lookup-lib.sh"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

# This suite sandboxes HOME so rc reads a fixture tree. Docker resolves its
# CONTEXT through $HOME/.docker, so a sandboxed HOME makes `docker info` fail
# and cases report a daemon error instead of their own subject. Point
# DOCKER_CONFIG at the real one: the isolation needed is over rip-cage's own
# config, not over the container runtime.
RC_TEST_REAL_DOCKER_CONFIG="${DOCKER_CONFIG:-${HOME}/.docker}"
export RC_TEST_REAL_DOCKER_CONFIG

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

WRAPPER_SRC="${REPO_ROOT}/examples/claude/claude-session-wrapper.sh"

# REAL_MSB_HOME (msb-port note, rip-cage-neu7.14 Batch E — mirrors
# test-mount-mode-e2e.sh / test-multiplexer-lifecycle.sh /
# test-agent-mail-concurrent.sh): each cage setup below overrides HOME to a
# throwaway mktemp dir to isolate that cage's ~/.claude.json fixture. msb
# keys its own sandbox-relay-socket state dir off $HOME at `rc up` call
# time; with HOME pointed at a deep mktemp path, the derived AF_UNIX relay
# socket path overflows the 104-byte Unix socket path limit ("agent relay
# socket path is too long"), and `rc up` fails to create the container
# outright (verified live during this port). Pinning MSB_HOME to the real,
# unmodified microsandbox home for every `rc up` call below sidesteps it.
REAL_MSB_HOME="${HOME}/.microsandbox"

FAILURES=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s%s\n' "$1" "${2:+: $2}"; FAILURES=$((FAILURES + 1)); }

# ---------------------------------------------------------------------------
# Guards
#
# msb-port note (rip-cage-neu7.14, Batch E): `rc up` now creates msb
# sandboxes invisible to docker ps/exec/cp/stop -- cage resolution, exec,
# stdin-file transfer, and stop/resume below are rewired onto the msb-native
# surface (canonical pattern: /tmp/msb-port-canonical.md). `docker image
# inspect <image>` stays: it is an image-level check (the image is
# still `docker build`-produced), not a cage-runtime check.
#
# Image under test (rip-cage-1r5u): the exported RC_IMAGE when set (the
# stamp gate's scratch tag), else rip-cage:latest. Every cage config below
# names it, so the cages rc creates and the image rc resolves on resume are
# the same one.
# ---------------------------------------------------------------------------
TEST_IMAGE="${RC_IMAGE:-rip-cage:latest}"
if ! command -v docker >/dev/null 2>&1; then
  echo "SKIP: docker not available"
  exit 0
fi
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not available"
  exit 0
fi
if ! docker image inspect "$TEST_IMAGE" >/dev/null 2>&1; then
  echo "SKIP: ${TEST_IMAGE} not built — run ./rc build first"
  exit 0
fi

echo "=== test-claude-json-seed-synthesis.sh ==="
echo "image under test: ${TEST_IMAGE}"

NP_HOME=""; NP_WS_ROOT=""; NP_NAME=""
LG_HOME=""; LG_WS_ROOT=""

# HARDENED CLEANUP SHAPE (rip-cage-neu7.14, Batch E msb port; incident
# guardrail — see /tmp/msb-port-canonical.md). CREATED_CAGES holds ONLY the
# cage names this run actually created, appended via _track in THIS (parent)
# shell right after each cage's name is resolved below — never inside a
# $(...) subshell (rip-cage-neu7.12 lesson: array mutations inside a
# captured subshell never propagate to the trap). cleanup() destroys ONLY
# these tracked names via a single `rc destroy --force` each (replaces the
# separate `docker rm -f` + `docker volume rm rc-state-*` pair — rc destroy
# removes the sandbox AND its rc-state/rc-history volumes together). NEVER
# an `rc ls`/`msb list` enumeration matched by pattern/glob.
CREATED_CAGES=()
_track() { [[ -n "${1:-}" ]] && CREATED_CAGES+=("$1"); }

cleanup() {
  local c _d_out _d_rc
  for c in "${CREATED_CAGES[@]:-}"; do
    if [[ -n "$c" ]]; then
      _d_out=$("$RC" destroy "$c" 2>&1)
      _d_rc=$?
      if [[ "$_d_rc" -ne 0 ]]; then
        echo "WARNING: failed to destroy '$c' (exit ${_d_rc}): ${_d_out}" >&2
      fi
    fi
  done
  [[ -n "$NP_HOME" && -d "$NP_HOME" ]] && rm -rf "$NP_HOME"
  [[ -n "$NP_WS_ROOT" && -d "$NP_WS_ROOT" ]] && rm -rf "$NP_WS_ROOT"
  [[ -n "$LG_HOME" && -d "$LG_HOME" ]] && rm -rf "$LG_HOME"
  [[ -n "$LG_WS_ROOT" && -d "$LG_WS_ROOT" ]] && rm -rf "$LG_WS_ROOT"
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
# Setup: NP cage — fixture HOME has no Claude config file, so its cage config
# carries no mount line for one and the cage boots without it. A
# CLAUDE_CODE_OAUTH_TOKEN placeholder rides in via --env-file.
# ---------------------------------------------------------------------------
echo ""
echo "=== Setup: NP cage (cage config carries no Claude-config mount) ==="
NP_WS_ROOT=$(mktemp -d)
NP_HOME=$(mktemp -d)
NP_WS="${NP_WS_ROOT}/np-cage"
mkdir -p "$NP_WS"
git -C "$NP_WS" init -q
NP_ENVFILE="${NP_WS_ROOT}/np.env"
printf 'CLAUDE_CODE_OAUTH_TOKEN=placeholder-token-vwka\n' > "$NP_ENVFILE"
chmod 600 "$NP_ENVFILE"
NP_UP_OUT="${NP_WS_ROOT}/np-up.out"
# Generate the config in its own statement, with HOME pointed at the fixture:
# the generator reads HOME to decide whether to carry the template's
# host-Claude-config mount line, and burying that dependency in the env prefix
# of the `rc up` call below hides it behind bash's assignment ordering. This
# HOME has no such file, so the cage boots without the mount — the input V1
# needs.
NP_CONF=$(HOME="$NP_HOME" cage_conf_for "$NP_WS" "$TEST_IMAGE")
HOME="$NP_HOME" DOCKER_CONFIG="$RC_TEST_REAL_DOCKER_CONFIG" MSB_HOME="$REAL_MSB_HOME" \
  ANTHROPIC_API_KEY="" \
  RC_CAGE_CONF="$NP_CONF" \
  RIP_CAGE_EGRESS=off \
  "$RC" up "$NP_WS" --env-file "$NP_ENVFILE" </dev/null >"$NP_UP_OUT" 2>&1 || true
NP_NAME=$(cage_name_for_source "$NP_WS")

NP_LIVE=false
if [[ -z "$NP_NAME" ]]; then
  fail "NP cage did not start (see $NP_UP_OUT)"
else
  _track "$NP_NAME"
  NP_LOG=$(cat "$NP_UP_OUT" 2>/dev/null || true)
  # Gate on the init sentinel so an absence assertion below can't pass
  # vacuously against an empty capture (rip-cage-igm discipline).
  if printf '%s\n' "$NP_LOG" | grep -q '\[rip-cage\] pi '; then
    NP_LIVE=true
    pass "NP cage booted (init sentinel present)"
  else
    fail "NP cage init sentinel absent — init output not captured" "(see $NP_UP_OUT)"
  fi
fi

# ---------------------------------------------------------------------------
# V1 / V1b
# ---------------------------------------------------------------------------
if [[ "$NP_LIVE" == "true" ]]; then
  echo ""
  echo "=== V1: seed synthesized when mount absent ==="
  NP_SEED=$(msb exec "$NP_NAME" -- cat /home/agent/.claude/.claude.json.seed 2>/dev/null || true)
  if [[ -z "$NP_SEED" ]]; then
    fail "V1: /home/agent/.claude/.claude.json.seed missing or empty in the NP cage"
  else
    pass "V1: /home/agent/.claude/.claude.json.seed present and non-empty"
    if echo "$NP_SEED" | jq -e '.hasCompletedOnboarding == true' >/dev/null 2>&1; then
      pass "V1: synthesized seed has hasCompletedOnboarding:true"
    else
      fail "V1: synthesized seed missing hasCompletedOnboarding:true" "content: $NP_SEED"
    fi

    echo ""
    echo "=== V1b: synthesized seed carries no credential-shaped fields ==="
    if echo "$NP_SEED" | jq -e 'has("oauthAccount")' >/dev/null 2>&1; then
      fail "V1b: synthesized seed unexpectedly has oauthAccount" "content: $NP_SEED"
    else
      pass "V1b: synthesized seed has no oauthAccount key"
    fi
    if echo "$NP_SEED" | jq -e 'has("claudeAiOauth")' >/dev/null 2>&1; then
      fail "V1b: synthesized seed unexpectedly has claudeAiOauth" "content: $NP_SEED"
    else
      pass "V1b: synthesized seed has no claudeAiOauth key"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# V2: the seed is never host-derived: overwrite it with a sentinel, then drive
# a REAL resume (msb stop + rc up) and confirm init replaced it with the
# synthesized seed (rewritten on every boot, rip-cage-p4ss.8).
# ---------------------------------------------------------------------------
if [[ "$NP_LIVE" == "true" ]]; then
  echo ""
  echo "=== V2: a seed sentinel is replaced by the synthesized seed on resume ==="
  V2_SENTINEL='{"sentinel-vwka":"host-derived","hasCompletedOnboarding":true}'
  msb exec "$NP_NAME" -- sh -c "printf '%s' '${V2_SENTINEL}' > /home/agent/.claude/.claude.json.seed"
  msb stop "$NP_NAME" >/dev/null 2>&1
  NP_RESUME_OUT="${NP_WS_ROOT}/np-resume.out"
  HOME="$NP_HOME" DOCKER_CONFIG="$RC_TEST_REAL_DOCKER_CONFIG" MSB_HOME="$REAL_MSB_HOME" \
    ANTHROPIC_API_KEY="" \
    RC_CAGE_CONF="$NP_CONF" \
    RIP_CAGE_EGRESS=off \
    "$RC" up "$NP_WS" </dev/null >"$NP_RESUME_OUT" 2>&1 || true
  NP_RESUME_LOG=$(cat "$NP_RESUME_OUT" 2>/dev/null || true)
  if ! printf '%s\n' "$NP_RESUME_LOG" | grep -q '\[rip-cage\] pi '; then
    fail "V2: resume init sentinel absent -- cannot trust post-resume seed state" "(see $NP_RESUME_OUT)"
  else
    NP_SEED_AFTER=$(msb exec "$NP_NAME" -- cat /home/agent/.claude/.claude.json.seed 2>/dev/null || true)
    if echo "$NP_SEED_AFTER" | jq -e '.hasCompletedOnboarding == true and (has("sentinel-vwka") | not)' >/dev/null 2>&1; then
      pass "V2: the seed sentinel was replaced by the synthesized seed on resume"
    else
      fail "V2: the seed sentinel survived a resume" "after=$NP_SEED_AFTER"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# V4 / V5: claude-wrapper WARNING behavior. Reuses the NP cage
# (a seed is present after V1/V2). Copies the real, unmodified canonical
# wrapper into the container and stubs only REAL_CLAUDE so exec is harmless.
# ---------------------------------------------------------------------------
if [[ "$NP_LIVE" == "true" ]]; then
  echo ""
  echo "=== V4: claude-wrapper WARNING does not fire when a seed is present ==="
  # msb-port note (rip-cage-neu7.14, Batch E): `docker cp` has no msb
  # equivalent. Routed via `msb exec ... tee <dst> < <src>` (msb exec
  # forwards stdin) instead. Bonus simplification over the docker-cp path:
  # `docker cp` always wrote as root regardless of the container's default
  # user (hence the old `docker exec -u root chown` step below it); `msb
  # exec` with no `-u` runs as the sandbox's own default user, which is
  # already `agent` (verified live: a probe file written this way lands
  # `-rw-r--r-- agent agent`) — so the chown workaround is dropped, not
  # forced-ported.
  if msb exec "$NP_NAME" -- tee /tmp/wrapper-under-test.sh < "$WRAPPER_SRC" >/dev/null 2>&1; then
    msb exec "$NP_NAME" -- sed -i 's#^REAL_CLAUDE=/usr/bin/claude#REAL_CLAUDE=/bin/true#' /tmp/wrapper-under-test.sh
    msb exec "$NP_NAME" -- chmod +x /tmp/wrapper-under-test.sh
    msb exec "$NP_NAME" -- rm -rf /home/agent/.claude-sessions/vwka-v4-test
    V4_OUT=$(msb exec -e CLAUDE_CONFIG_DIR=/home/agent/.claude-sessions/vwka-v4-test "$NP_NAME" -- /tmp/wrapper-under-test.sh --version 2>&1)
    V4_EXIT=$?
    if [[ $V4_EXIT -ne 0 ]]; then
      fail "V4: patched wrapper invocation failed (exit $V4_EXIT)" "$V4_OUT"
    elif echo "$V4_OUT" | grep -q 'no ~/.claude/.claude.json.seed found'; then
      fail "V4: WARNING fired despite a seed being present" "$V4_OUT"
    else
      pass "V4: no 'no seed' WARNING when a seed is present"
    fi

    echo ""
    echo "=== V5: genuinely-broken case — WARNING still fires when no seed exists ==="
    msb exec "$NP_NAME" -- sh -c "mv /home/agent/.claude/.claude.json.seed /tmp/seed-moved-aside-vwka.json"
    msb exec "$NP_NAME" -- rm -rf /home/agent/.claude-sessions/vwka-v5-test
    V5_OUT=$(msb exec -e CLAUDE_CONFIG_DIR=/home/agent/.claude-sessions/vwka-v5-test "$NP_NAME" -- /tmp/wrapper-under-test.sh --version 2>&1)
    V5_EXIT=$?
    if [[ $V5_EXIT -ne 0 ]]; then
      fail "V5: patched wrapper invocation failed (exit $V5_EXIT)" "$V5_OUT"
    elif echo "$V5_OUT" | grep -q 'no ~/.claude/.claude.json.seed found'; then
      pass "V5: WARNING still fires when no seed exists (genuinely-broken case preserved)"
    else
      fail "V5: WARNING did not fire despite no seed existing" "$V5_OUT"
    fi
  else
    fail "V4/V5: msb exec tee of the canonical wrapper into the cage failed"
  fi
fi

# ---------------------------------------------------------------------------
# V8: nothing is mounted at the in-cage Claude config path (NP cage).
# ---------------------------------------------------------------------------
if [[ "$NP_LIVE" == "true" ]]; then
  echo ""
  echo "=== V8: no mount at /home/agent/.claude.json ==="
  if msb exec "$NP_NAME" -- sh -c 'grep -q " /home/agent/.claude.json " /proc/mounts' >/dev/null 2>&1; then
    fail "V8: the cage mounts something at /home/agent/.claude.json"
  else
    pass "V8: no mount at /home/agent/.claude.json"
  fi
fi

# ---------------------------------------------------------------------------
# LG cage: a pre-p4ss.8 cage. A fresh cage is booted, then a marker key is
# planted in the seed AND ~/.claude/.claude.json exactly as the old init left a
# host-derived copy there; the cage is stopped and resumed without any config
# change, so init (not a recreate) is what must drop the marker.
# ---------------------------------------------------------------------------
echo ""
echo "=== Setup: LG cage (host-derived seed planted) ==="
LG_WS_ROOT=$(mktemp -d)
LG_HOME=$(mktemp -d)
LG_WS="${LG_WS_ROOT}/lg-cage"
mkdir -p "$LG_WS"
git -C "$LG_WS" init -q
LG_MARKER='MARKER_p4ss8_host_derived'
LG_PLANT='{"'"$LG_MARKER"'":"x","hasCompletedOnboarding":true,"mcpServers":{"s":{"env":{"T":"tok"}}}}'
LG_UP_OUT="${LG_WS_ROOT}/lg-up.out"
LG_CONF=$(HOME="$LG_HOME" cage_conf_for "$LG_WS" "$TEST_IMAGE")
HOME="$LG_HOME" DOCKER_CONFIG="$RC_TEST_REAL_DOCKER_CONFIG" MSB_HOME="$REAL_MSB_HOME" \
  RC_CAGE_CONF="$LG_CONF" \
  RIP_CAGE_EGRESS=off \
  "$RC" up "$LG_WS" </dev/null >"$LG_UP_OUT" 2>&1 || true
LG_NAME=$(cage_name_for_source "$LG_WS")

LG_LIVE=false
if [[ -z "$LG_NAME" ]]; then
  fail "LG cage did not start (see $LG_UP_OUT)"
else
  _track "$LG_NAME"
  if grep -q '\[rip-cage\] pi ' "$LG_UP_OUT" 2>/dev/null; then
    LG_LIVE=true
    pass "LG cage booted (init sentinel present)"
  else
    fail "LG cage init sentinel absent" "(see $LG_UP_OUT)"
  fi
fi

if [[ "$LG_LIVE" == "true" ]]; then
  echo ""
  echo "=== V7: a host-derived seed does not survive the first boot after p4ss.8 ==="
  msb exec "$LG_NAME" -- sh -c "printf '%s' '${LG_PLANT}' > /home/agent/.claude/.claude.json.seed && printf '%s' '${LG_PLANT}' > /home/agent/.claude/.claude.json"
  if [[ "$(msb exec "$LG_NAME" -- sh -c "grep -l ${LG_MARKER} /home/agent/.claude/.claude.json.seed /home/agent/.claude/.claude.json | wc -l" 2>/dev/null | tr -d '[:space:]')" != "2" ]]; then
    fail "V7: precondition -- could not plant the marker in the LG cage"
  else
    msb stop "$LG_NAME" >/dev/null 2>&1
    LG_RESUME_OUT="${LG_WS_ROOT}/lg-resume.out"
    HOME="$LG_HOME" DOCKER_CONFIG="$RC_TEST_REAL_DOCKER_CONFIG" MSB_HOME="$REAL_MSB_HOME" \
      RC_CAGE_CONF="$LG_CONF" \
      RIP_CAGE_EGRESS=off \
      "$RC" up "$LG_WS" </dev/null >"$LG_RESUME_OUT" 2>&1 || true
    if ! grep -q '\[rip-cage\] pi ' "$LG_RESUME_OUT" 2>/dev/null; then
      fail "V7: resume init sentinel absent -- cannot trust post-resume state" "(see $LG_RESUME_OUT)"
    else
      LG_HITS=$(msb exec "$LG_NAME" -- sh -c "grep -rl ${LG_MARKER} /home/agent 2>/dev/null | head -5" 2>/dev/null | tr '\n' ' ')
      if [[ -z "${LG_HITS// /}" ]]; then
        pass "V7: the planted marker is gone from the seed, ~/.claude/.claude.json and all of /home/agent"
      else
        fail "V7: the planted marker survived the resume" "files: $LG_HITS"
      fi
      LG_SEED=$(msb exec "$LG_NAME" -- cat /home/agent/.claude/.claude.json.seed 2>/dev/null || true)
      if echo "$LG_SEED" | jq -e '.hasCompletedOnboarding == true and (has("mcpServers") | not)' >/dev/null 2>&1; then
        pass "V7: the seed after resume is the synthesized one"
      else
        fail "V7: the seed after resume is not the synthesized one" "seed: $LG_SEED"
      fi
    fi
  fi
fi

echo ""
echo "=== Summary: $FAILURES failure(s) ==="
exit $FAILURES

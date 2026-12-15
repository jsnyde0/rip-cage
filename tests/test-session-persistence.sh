#!/usr/bin/env bash
# Test: Claude Code session JSONL logs persist to host (rip-cage-dn2)
#
# Validates the CLI (rc up) path for session persistence:
#   1. `rc --dry-run up` advertises the projects/sessions bind-mounts + RC_HOST_WORKSPACE
#      (the host project path; the claude recipe's hook derives the key from it,
#      rip-cage-n7kw.16.3) for the CLI path.
#   2. End-to-end: a file written inside the container at
#      ~/.claude/projects/-workspace/ lands on the host under
#      ~/.claude/projects/<encoded-host-path>/ and survives `rc destroy`.
#
# The host-key encoding matches Claude Code's convention: tr -c 'A-Za-z0-9' '-'.
#
# Note: Phase 1 (rc init devcontainer.json) was removed in rip-cage-kt25.
# The VS Code devcontainer path is no longer supported.
#
# Runtime: <5s for phase 1 (dry-run); ~30-60s for phase 2 (warm image).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=tests/_cage-lookup-lib.sh
source "${SCRIPT_DIR}/_cage-lookup-lib.sh"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"


PASS=0; FAIL=0; TOTAL=0
check() {
  local name="$1" result="$2" detail="${3:-}"
  TOTAL=$((TOTAL + 1))
  if [[ "$result" == "pass" ]]; then
    echo "PASS  [$TOTAL] $name${detail:+ -- $detail}"
    PASS=$((PASS + 1))
  else
    echo "FAIL  [$TOTAL] $name${detail:+ -- $detail}"
    FAIL=$((FAIL + 1))
  fi
}

# Per-phase tmp dirs so cleanup is straightforward
DRY_TMP=""
E2E_TMP=""
CONTAINER_NAME=""
HOST_PROJECTS_DIR=""

# Register-array cleanup shape (incident-hardened, rip-cage-neu7.12): every
# cage this test creates is tracked here and destroyed via `rc destroy`
# -- never enumerated/pattern-matched (see /tmp/msb-port-canonical.md).
CREATED_CAGES=()
_track() { CREATED_CAGES+=("$1"); }
# _untrack <name> — after this suite's OWN destroy has verifiably removed the
# cage, so the exit trap does not destroy it again and print "failed to
# destroy ... not found" for a cage already gone (rip-cage-wft7; same shape as
# test-pi-cage-context.sh, rip-cage-sygz.7.7).
_untrack() {
  local _c _keep=()
  for _c in "${CREATED_CAGES[@]+"${CREATED_CAGES[@]}"}"; do
    [[ "$_c" == "$1" ]] || _keep+=("$_c")
  done
  CREATED_CAGES=("${_keep[@]+"${_keep[@]}"}")
}

CLEANUP() {
  local _d_out _d_rc
  for c in "${CREATED_CAGES[@]:-}"; do
    if [[ -n "$c" ]]; then
      _d_out=$("$RC" destroy "$c" 2>&1)
      _d_rc=$?
      if [[ "$_d_rc" -ne 0 ]]; then
        echo "WARNING: failed to destroy '$c' (exit ${_d_rc}): ${_d_out}" >&2
      fi
    fi
  done
  [[ -n "$HOST_PROJECTS_DIR" && "$HOST_PROJECTS_DIR" == "$HOME/.claude/projects/"*"-rc-dn2-test"* ]] && rm -rf "$HOST_PROJECTS_DIR"
  [[ -n "$DRY_TMP"  ]] && rm -rf "$DRY_TMP"
  [[ -n "$E2E_TMP"  ]] && rm -rf "$E2E_TMP"
}
trap CLEANUP EXIT

echo "=== Phase 1: rc up --dry-run ==="
DRY_TMP=$(mktemp -d)
DRY_PROJECT="$DRY_TMP/dryrun-fixture"
mkdir -p "$DRY_PROJECT"
DRY_OUT=$(RC_CAGE_CONF="$(cage_conf_for "$DRY_PROJECT")" "$RC" --dry-run up "$DRY_PROJECT" 2>&1 || true)
DRY_PROJECT_RESOLVED=$(cd "$DRY_PROJECT" && pwd -P)
EXPECTED_DRY_KEY=$(printf '%s' "$DRY_PROJECT_RESOLVED" | tr -c 'A-Za-z0-9' '-')

# rip-cage-mxr8: the CONFIG owns the projects/sessions mounts (cage_conf_for
# writes the template's two lines); rc appends neither and warns when a config
# persists none of the state dirs the image declares (rip-cage-n7kw.16.3). No
# warning here means the fixture config carries both.
# The "Would run:" argv line is required too, so an rc that errored out before
# the plan (DRY_OUT is captured with || true) cannot pass by printing nothing.
if echo "$DRY_OUT" | grep -q "^Would run: msb create" \
    && ! echo "$DRY_OUT" | grep -q "mounts nothing there from the host"; then
  check "dry-run: plan printed, fixture config carries the projects/sessions mounts (no warning)" pass
else
  check "dry-run: plan printed, fixture config carries the projects/sessions mounts (no warning)" fail
fi
if echo "$DRY_OUT" | grep -qF "RC_HOST_WORKSPACE=$DRY_PROJECT_RESOLVED"; then
  check "dry-run sets RC_HOST_WORKSPACE=$DRY_PROJECT_RESOLVED (hook key: $EXPECTED_DRY_KEY)" pass
else
  check "dry-run sets RC_HOST_WORKSPACE" fail "(actual output below)\n$DRY_OUT"
fi

echo ""
echo "=== Phase 2: E2E lifecycle ==="
# docker still builds/holds the image (image-level check below is kept as-is,
# rip-cage:latest is docker-built); msb is the cage runtime rc up drives now.
if ! command -v docker >/dev/null 2>&1; then
  echo "SKIP: Docker not available"
  echo ""
  echo "$PASS/$TOTAL passed, $FAIL failed"
  exit $FAIL
fi
if ! docker image inspect rip-cage:latest >/dev/null 2>&1; then
  echo "SKIP: rip-cage:latest not present (run ./rc build)"
  echo ""
  echo "$PASS/$TOTAL passed, $FAIL failed"
  exit $FAIL
fi
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not available"
  echo ""
  echo "$PASS/$TOTAL passed, $FAIL failed"
  exit $FAIL
fi

# container_name() derives from parent + basename. Stage as <tmp>/rc/dn2-test
# so we get the deterministic name "rc-dn2-test".
E2E_TMP=$(mktemp -d)
mkdir -p "$E2E_TMP/rc"
E2E_PROJECT="$E2E_TMP/rc/dn2-test"
mkdir -p "$E2E_PROJECT"
CONTAINER_NAME="rc-dn2-test"
E2E_PROJECT_RESOLVED=$(cd "$E2E_PROJECT" && pwd -P)
HOST_KEY=$(printf '%s' "$E2E_PROJECT_RESOLVED" | tr -c 'A-Za-z0-9' '-')
HOST_PROJECTS_DIR="$HOME/.claude/projects/$HOST_KEY"

# Pre-clean any leftover cage from a prior run of this exact deterministic name.
# swallow-ok(rip-cage-54q3.6.5): pre-emptive stale-cage cleanup; non-zero means there was nothing to destroy.
"$RC" destroy "$CONTAINER_NAME" >/dev/null 2>&1 || true
rm -rf "$HOST_PROJECTS_DIR"

UP_OUT=$(mktemp)
RC_CAGE_CONF="$(cage_conf_for "$E2E_PROJECT")" "$RC" up "$E2E_PROJECT" </dev/null >"$UP_OUT" 2>&1 || true
_track "$CONTAINER_NAME"

if cage_is_running "$CONTAINER_NAME"; then
  check "rc up brings container up" pass
else
  check "rc up brings container up" fail "(see $UP_OUT)"
  cat "$UP_OUT"
  echo ""
  echo "$PASS/$TOTAL passed, $FAIL failed"
  exit 1
fi

# Bind-mount check via /proc/mounts (mountpoint(1) not guaranteed inside image)
# shellcheck disable=SC2016,SC2088  # $2 is awk's; ~ is label text, not a path
# rip-cage-p4ss.7: the cage mounts only its own project key, not the whole dir.
if msb exec "$CONTAINER_NAME" -- awk -v p="/home/agent/.claude/projects/$HOST_KEY" '$2 == p { found=1; exit } END { exit !found }' /proc/mounts; then
  check "~/.claude/projects/<key> is a mountpoint inside container" pass
else
  check "~/.claude/projects/<key> is a mountpoint inside container" fail
fi
# Probe (2): ls ~/.claude/projects from the guest lists this cage's key (plus
# init's -workspace link) and no other project's.
PROJ_LS=$(msb exec "$CONTAINER_NAME" -- ls -A /home/agent/.claude/projects 2>/dev/null </dev/null | grep -vxF -e "$HOST_KEY" -e "-workspace" || true)
if [[ -z "$PROJ_LS" ]]; then
  check "guest projects dir lists only this cage's key" pass
else
  check "guest projects dir lists only this cage's key" fail "also lists: $PROJ_LS"
fi
# shellcheck disable=SC2016,SC2088  # $2 is awk's; ~ is label text, not a path
if msb exec "$CONTAINER_NAME" -- awk '$2 == "/home/agent/.claude/sessions" { found=1; exit } END { exit !found }' /proc/mounts; then
  check "~/.claude/sessions is a mountpoint inside container" pass
else
  check "~/.claude/sessions is a mountpoint inside container" fail
fi

# Symlink target check
LINK_TARGET=$(msb exec "$CONTAINER_NAME" -- readlink /home/agent/.claude/projects/-workspace 2>/dev/null || true)
if [[ "$LINK_TARGET" == "$HOST_KEY" ]]; then
  check "-workspace symlink resolves to host project key" pass "$HOST_KEY"
else
  check "-workspace symlink resolves to host project key" fail "got '$LINK_TARGET' expected '$HOST_KEY'"
fi

# RC_HOST_WORKSPACE env propagated (the hook derived HOST_KEY from it, above)
ENV_WS=$(msb exec "$CONTAINER_NAME" -- printenv RC_HOST_WORKSPACE 2>/dev/null || true)
if [[ "$ENV_WS" == "$E2E_PROJECT_RESOLVED" ]]; then
  check "RC_HOST_WORKSPACE env set in container" pass
else
  check "RC_HOST_WORKSPACE env set in container" fail "got '$ENV_WS' expected '$E2E_PROJECT_RESOLVED'"
fi

# Write a session-like file from inside the container, via the -workspace symlink.
# This simulates Claude Code writing a session keyed by the container's cwd (/workspace).
# shellcheck disable=SC2015  # check never fails
msb exec "$CONTAINER_NAME" -- sh -c \
  'echo "{\"type\":\"test\",\"msg\":\"rip-cage-dn2 persistence\"}" \
     > /home/agent/.claude/projects/-workspace/dn2-probe.jsonl' \
  >/dev/null 2>&1 \
  && check "write inside container via -workspace symlink" pass \
  || check "write inside container via -workspace symlink" fail

if [[ -f "$HOST_PROJECTS_DIR/dn2-probe.jsonl" ]]; then
  check "host sees session file at unified project key path" pass
else
  check "host sees session file at unified project key path" fail "missing $HOST_PROJECTS_DIR/dn2-probe.jsonl"
fi

# Now destroy and verify file survives
# This line spelled the flag `-f`, which the old ratchet pattern never matched;
# normalising it away (rip-cage-ely4.10, the flag retired with the prompt) is
# what let the scan finally see it.
# swallow-ok(rip-cage-ely4.10): the exit code is redundant -- the next line asserts the POST-CONDITION (the cage is gone from the fleet), which is the stronger claim.
"$RC" destroy "$CONTAINER_NAME" >/dev/null 2>&1 || true

if cage_exists "$CONTAINER_NAME"; then
  check "rc destroy removes container" fail
else
  check "rc destroy removes container" pass
  _untrack "$CONTAINER_NAME"
fi
if [[ -f "$HOST_PROJECTS_DIR/dn2-probe.jsonl" ]]; then
  check "session file survives rc destroy" pass
else
  check "session file survives rc destroy" fail "lost $HOST_PROJECTS_DIR/dn2-probe.jsonl"
fi

# On a verified destroy the cage was untracked above, so the CLEANUP trap does
# not destroy it a second time; on a failed one it stays tracked as the backstop.
rm -f "$UP_OUT"

echo ""
echo "$PASS/$TOTAL passed, $FAIL failed"
exit $FAIL

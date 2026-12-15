#!/usr/bin/env bash
if ! command -v docker > /dev/null 2>&1; then
  echo "SKIP: Docker not available -- skipping $(basename "$0")"
  exit 0
fi
set -euo pipefail
PASS=0; FAIL=0
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
# shellcheck source=tests/_cage-lookup-lib.sh
source "${SCRIPT_DIR}/_cage-lookup-lib.sh"


pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# Create isolated temp directories
ALLOWED_DIR=$(mktemp -d)
OUTSIDE_DIR=$(mktemp -d)
PROJECT_DIR="$ALLOWED_DIR/myproject"
mkdir -p "$PROJECT_DIR"
echo "test" > "$PROJECT_DIR/README.md"

# A credential store outside the project, and a symlink inside it that
# resolves there. Realpath-first matching (ADR-023 D7) is what makes the
# symlink irrelevant: the check sees the RESOLVED path, so a .aws/credentials
# reached through an innocuous-looking name is refused exactly as the literal
# path would be.
mkdir -p "$OUTSIDE_DIR/.aws"
echo "FOO=bar" > "$OUTSIDE_DIR/.aws/credentials"
ln -s "$OUTSIDE_DIR/.aws/credentials" "$PROJECT_DIR/.env"

# rip-cage-47gy: the three `rc up --dry-run` calls below run behind fake
# docker + msb (tests/_fake-runtime-lib.sh); the live-container checks further
# down keep the real docker on PATH.
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
_FAKE_RT=$(fake_runtime_bin)

cleanup() {
  rm -rf "$ALLOWED_DIR" "$OUTSIDE_DIR" "$_FAKE_RT"
}
trap cleanup EXIT

# The scratch project needs a native cage config or rc refuses before it
# reaches the env-file surface these cases are about (ADR-031 D2).
export RC_CAGE_CONF
RC_CAGE_CONF="$(cage_conf_for "$PROJECT_DIR")"

echo "=== Security Hardening Tests ==="
echo ""

# --- Test 1: env-file symlink resolving to a protected path is rejected ---
# RE-POINTED by rip-cage-ely4.9. This case used to assert the allowed-roots
# guard, which ADR-031 D2 deletes: every mount is an explicit line in the
# project's own config now, so there is no surrounding root for a path to be
# "outside" of. The protection that DID survive, and that this surface still
# needs, is the protected-paths rule (ADR-023 D2 evolved in place) — so the
# case keeps its shape and changes its subject rather than being deleted for
# convenience or, worse, kept as a vacuous pass.
echo "-- Test 1: env-file symlink to a protected path is blocked --"
# $PROJECT_DIR/.env resolves to $OUTSIDE_DIR/.aws/credentials. Both '.aws' and
# 'credentials' are on the shipped protected-paths list.
OUTPUT=$(PATH="${_FAKE_RT}:${PATH}" "$RC" --dry-run up "$PROJECT_DIR" --env-file "$PROJECT_DIR/.env" 2>&1) || EXIT_CODE=$?
EXIT_CODE=${EXIT_CODE:-0}

if [[ "$EXIT_CODE" -ne 0 ]]; then
  pass "env-file symlink to a protected path rejected (exit $EXIT_CODE)"
else
  fail "env-file symlink to a protected path was NOT rejected (exit 0)"
  echo "  Output: $OUTPUT"
fi

# --- Test 2: Legitimate env-file inside allowed roots is accepted ---
echo ""
echo "-- Test 2: env-file inside allowed roots is accepted --"
echo "BAR=baz" > "$PROJECT_DIR/legit.env"
OUTPUT=$(PATH="${_FAKE_RT}:${PATH}" "$RC" --dry-run up "$PROJECT_DIR" --env-file "$PROJECT_DIR/legit.env" 2>&1) || EXIT_CODE2=$?
EXIT_CODE2=${EXIT_CODE2:-0}

if [[ "$EXIT_CODE2" -eq 0 ]]; then
  pass "legitimate env-file accepted"
else
  fail "legitimate env-file rejected (exit $EXIT_CODE2)"
  echo "  Output: $OUTPUT"
fi

# --- Test 3: Non-existent env-file is rejected ---
echo ""
echo "-- Test 3: non-existent env-file is rejected --"
OUTPUT=$(PATH="${_FAKE_RT}:${PATH}" "$RC" --dry-run up "$PROJECT_DIR" --env-file "$PROJECT_DIR/nonexistent.env" 2>&1) || EXIT_CODE3=$?
EXIT_CODE3=${EXIT_CODE3:-0}

if [[ "$EXIT_CODE3" -ne 0 ]]; then
  pass "non-existent env-file rejected"
else
  fail "non-existent env-file was NOT rejected"
fi

# --- Test 4: Dockerfile sudoers grants no raw chown ---
# A raw chown grant follows a symlink at the granted path (rip-cage-rsh9.1).
# The agent holds no ownership grant at all: rc hands declared folders over as
# guest root before init (rip-cage-sk79.3); the grant is the three sysctl argvs.
echo ""
echo "-- Test 4: Dockerfile sudoers grants no ownership command --"
SUDOERS_LINE=$(grep 'sudoers.d/agent' "${REPO_ROOT}/cage/Dockerfile")
if echo "$SUDOERS_LINE" | grep -q '/usr/bin/chown'; then
  fail "sudoers still grants a raw /usr/bin/chown"
elif echo "$SUDOERS_LINE" | grep -q '/usr/local/lib/rip-cage/'; then
  fail "sudoers still grants a rip-cage helper: $SUDOERS_LINE"
else
  pass "sudoers grants no ownership command (static check)"
fi
if echo "$SUDOERS_LINE" | grep -q 'npm install'; then
  fail "sudoers still contains npm install"
fi

# --- Test 5: Runtime sudoers verification (requires a running cage) ---
# Cages are msb sandboxes: find one with msb and drive it with `msb exec`.
# RC_TEST_CAGE pins the cage; unset SKIPs, a running sandbox is never auto-picked
# and a non-rip-cage pin is refused (rip-cage-n7kw.14). Skipped under --host-only (RC_HOST_ONLY),
# which must not exec into whatever cage happens to be up on the host.
echo ""
echo "-- Test 5: runtime sudoers denies unsafe chown (skip if no running cage) --"
if [[ -n "${RC_HOST_ONLY:-}" ]]; then
  echo "  SKIP (host-only): runtime sudoers check needs a live cage"
else
  CONTAINER="${RC_TEST_CAGE:-}"
  # A pinned cage is the operator asserting it is the subject: every reason
  # the runtime assertions cannot run is a FAIL naming the cage. Unpinned, every
  # not-run reason is a SKIP: no running cage, exec failure, no sudo, stale
  # image (and host-only, above).
  _pinned_status="" _not_run_reason=""
  if [[ -n "${RC_TEST_CAGE:-}" ]]; then
    _pinned_status=$(msb inspect "$CONTAINER" --format json 2>/dev/null | jq -r '.status // empty' 2>/dev/null || true)
  fi
  if [[ -n "${RC_TEST_CAGE:-}" ]] && ! cage_is_rip_cage "$CONTAINER"; then  # rip-cage-n7kw.14
    _not_run_reason="is not a rip-cage cage (needs a rip-cage* image and an rc.source.path label); refused"
  elif [[ -n "${RC_TEST_CAGE:-}" && "$_pinned_status" != "Running" ]]; then
    _not_run_reason="is ${_pinned_status:-absent (msb inspect failed)}, not Running"
  elif [[ -z "$CONTAINER" ]]; then
    echo "  SKIP: no cage pinned; set RC_TEST_CAGE=<name> (a running rip-cage cage)"
  else
    _sudo_path=$(msb exec "$CONTAINER" -- which sudo </dev/null 2>/dev/null) && _sudo_rc=0 || _sudo_rc=$?
    CONTAINER_IMAGE=$(msb inspect "$CONTAINER" --format json 2>/dev/null | jq -r '.config.manifest_digest // empty' 2>/dev/null)
    LATEST_IMAGE=$(msb image list --format json 2>/dev/null | jq -r '.[] | select(.reference == "rip-cage:latest") | .digest' 2>/dev/null | head -1)
    if [[ "$_sudo_rc" -ne 0 ]]; then
      _not_run_reason="msb exec 'which sudo' exited $_sudo_rc (exec failed, or no sudo)"
    elif [[ -z "$_sudo_path" ]]; then
      _not_run_reason="has no sudo (not fully initialized)"
    elif [[ -n "$LATEST_IMAGE" ]] && [[ "$CONTAINER_IMAGE" != "$LATEST_IMAGE" ]]; then
      _not_run_reason="does not run msb's current rip-cage:latest (image ${CONTAINER_IMAGE:-unknown} vs ${LATEST_IMAGE}; rebuild with: rc build && rc up --replace)"
    fi
  fi
  if [[ -n "$_not_run_reason" ]]; then
    if [[ -n "${RC_TEST_CAGE:-}" ]]; then
      fail "runtime: pinned RC_TEST_CAGE=$CONTAINER $_not_run_reason"
    else
      echo "  SKIP: container $CONTAINER $_not_run_reason"
    fi
  elif [[ -n "$CONTAINER" ]]; then
    echo "  Testing against container: $CONTAINER"
    # Should be denied: chown on a path outside the NOPASSWD allowlist (sudoers
    # denies by path, so the file need not exist; /usr/local/bin/dcg is the
    # opt-in guard binary the base image no longer ships).
    # Denial manifests as either an explicit sudoers rejection or a password
    # prompt (since the path is outside the NOPASSWD allowlist). Either way
    # sudo exits non-zero without performing the chown — use -n (non-interactive)
    # so a password prompt is surfaced as a clean refusal rather than hanging.
    dcg_out=$(msb exec "$CONTAINER" -- sudo -n chown agent:agent /usr/local/bin/dcg </dev/null 2>&1) && dcg_rc=0 || dcg_rc=$?
    if [[ "$dcg_rc" -ne 0 ]] && echo "$dcg_out" | grep -qi 'not allowed\|sorry\|permission\|password\|terminal'; then
      pass "runtime: sudo chown on /usr/local/bin/dcg denied"
    else
      fail "runtime: sudo chown on /usr/local/bin/dcg was NOT denied (rc=$dcg_rc, out=$dcg_out)"
    fi
    # The agent's whole grant is the three sysctl argvs (rip-cage-sk79.3).
    _sl=$(msb exec "$CONTAINER" -- sudo -n -l </dev/null 2>/dev/null | sed -n '/may run the following/,$p' | grep -o '/usr/[^,]*' | sed 's/[[:space:]]*$//' | sort)
    _want=$(printf '%s\n' '/usr/sbin/sysctl -w dev.tty.legacy_tiocsti\=0' '/usr/sbin/sysctl -w vm.compact_memory\=1' '/usr/sbin/sysctl -w vm.drop_caches\=3' | sort)
    if [[ "$_sl" == "$_want" ]]; then
      pass "runtime: sudo -n -l lists exactly the three sysctl argvs"
    else
      fail "runtime: sudo -n -l is not the three sysctl argvs: $(echo "$_sl" | tr '\n' '|')"
    fi
  fi
fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi

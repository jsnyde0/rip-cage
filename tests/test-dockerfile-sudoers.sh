#!/usr/bin/env bash
# Verification test for bead rip-cage-tha:
#   - sudoers has no chown wildcard and no ownership command at all: the grant is
#     the three sysctl argvs; rc hands folders over as guest root (Test 8, rip-cage-sk79.3)
#   - .claude and .claude-state dirs are pre-created after USER agent
set -euo pipefail
PASS=0; FAIL=0
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
DOCKERFILE="${REPO_ROOT}/cage/Dockerfile"

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

echo "=== Dockerfile Sudoers & Pre-Created Dirs Tests ==="
echo ""

# --- Test 1: sudoers does NOT use chown wildcard ---
echo "-- Test 1: sudoers does not use chown wildcard --"
SUDOERS_LINE=$(grep 'sudoers.d/agent' "$DOCKERFILE")
if echo "$SUDOERS_LINE" | grep -q 'chown \*'; then
  fail "sudoers still uses chown wildcard"
  echo "  Line: $SUDOERS_LINE"
else
  pass "sudoers does not use chown wildcard"
fi

# Tests 2-3 (raw chown pinned to .claude / .claude-state) retired: a raw chown
# grant follows symlinks; Test 8 asserts the grant holds no ownership command.

# --- Test 4: Dockerfile pre-creates .claude and .claude-state dirs ---
echo ""
echo "-- Test 4: Dockerfile pre-creates .claude and .claude-state after USER agent --"
# Check that mkdir appears after USER agent line
AFTER_USER=$(sed -n '/^USER agent/,$ p' "$DOCKERFILE")
if echo "$AFTER_USER" | grep -q 'mkdir.*\.claude.*\.claude-state'; then
  pass "Dockerfile pre-creates .claude and .claude-state dirs after USER agent"
else
  fail "Dockerfile does not pre-create .claude and .claude-state after USER agent"
fi

# --- Test 5: the floor probe's expected sudo grant IS the Dockerfile's grant ---
# The probe runs as the agent, which cannot read /etc/sudoers.d/agent (0440
# root:root, by design), so it carries the expected command list literally. That
# literal is only trustworthy while it matches what the Dockerfile bakes, and
# nothing inside a cage can compare the two. This is that comparison, host-side:
# change one and this goes red. rip-cage-ely4.12.
echo ""
echo "-- Test 5: floor probe's expected sudo grant matches the Dockerfile --"
PROBE="${REPO_ROOT}/cage/floor/floor-probe.sh"
# Both sides normalized the same way the probe normalizes `sudo -n -l` output:
# split the comma list, drop sudoers' backslash escaping, trim, sort.
DOCKERFILE_GRANT=$(echo "$SUDOERS_LINE" \
  | sed -n 's/.*NOPASSWD:[[:space:]]*\(.*\)" > \/etc\/sudoers.d\/agent.*/\1/p' \
  | tr ',' '\n' | sed 's/\\//g; s/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$' | sort)
PROBE_GRANT=$(sed -n "/^_rc_floor_sudo_expected='/,/'$/p" "$PROBE" \
  | sed "s/^_rc_floor_sudo_expected='//; s/'$//" | grep -v '^$' | sort)
if [[ -z "$DOCKERFILE_GRANT" ]]; then
  fail "could not parse the sudoers grant out of the Dockerfile — this guard is vacuous, fix the parse"
elif [[ -z "$PROBE_GRANT" ]]; then
  fail "could not parse _rc_floor_sudo_expected out of ${PROBE} — this guard is vacuous, fix the parse"
elif [[ "$DOCKERFILE_GRANT" == "$PROBE_GRANT" ]]; then
  pass "floor probe's expected sudo grant matches the Dockerfile ($(echo "$PROBE_GRANT" | grep -c .) commands)"
else
  fail "floor probe's expected sudo grant has drifted from the Dockerfile"
  echo "  Dockerfile: $(echo "$DOCKERFILE_GRANT" | tr '\n' '|')"
  echo "  Probe:      $(echo "$PROBE_GRANT" | tr '\n' '|')"
fi

# --- Test 5b: the probe's runas + tag spec IS the Dockerfile's ---
# The probe compares whole "<runas> <tags> <command>" grants (rip-cage-3s3b), so
# the runas and tag it pairs with the literal list must be what the Dockerfile
# line grants, as `sudo -n -l` prints it: `agent ALL=(ALL) NOPASSWD:` prints
# as `(ALL) NOPASSWD:`.
echo ""
echo "-- Test 5b: floor probe's runas + tag spec matches the Dockerfile --"
DOCKERFILE_SPEC=$(echo "$SUDOERS_LINE" \
  | sed -n 's/.*"agent ALL=\(([^)]*)\)[[:space:]]*\(NOPASSWD:\).*/\1 \2/p')
PROBE_SPEC=$(sed -n "s/^_rc_floor_sudo_spec='\(.*\)'$/\1/p" "$PROBE")
if [[ -z "$DOCKERFILE_SPEC" ]]; then
  fail "could not parse 'agent ALL=(<runas>) NOPASSWD:' out of the Dockerfile — Test 5b is vacuous"
elif [[ -z "$PROBE_SPEC" ]]; then
  fail "could not parse _rc_floor_sudo_spec out of ${PROBE} — Test 5b is vacuous"
elif [[ "$DOCKERFILE_SPEC" == "$PROBE_SPEC" ]]; then
  pass "floor probe's runas + tag spec matches the Dockerfile (${PROBE_SPEC})"
else
  fail "floor probe's runas + tag spec '${PROBE_SPEC}' is not the Dockerfile's '${DOCKERFILE_SPEC}'"
fi

# --- Test 6: the grant carries no root-code-execution path ---
# apt-get (-o APT::Update::Pre-Invoke::=<cmd>) and dpkg (-i <deb with a
# maintainer script>, --root) each run arbitrary commands as root, which hands a
# steered agent every root-owned guard. ADR-002 D12, evolved 2026-11-09
# (rip-cage-rsh9.1): installs happen at build time in the FROM-extension
# Dockerfile (ADR-031 D4), never through runtime sudo.
echo ""
echo "-- Test 6: sudoers grants no package manager (root-code-execution path) --"
_t6_hits=$(echo "$DOCKERFILE_GRANT" | grep -E '(^|/)(apt|apt-get|dpkg|aptitude|npm|pip|pip3)( |$)' || true)
if [[ -z "$DOCKERFILE_GRANT" ]]; then
  fail "could not parse the sudoers grant — Test 6 is vacuous"
elif [[ -n "$_t6_hits" ]]; then
  fail "sudoers still grants a package manager: $(echo "$_t6_hits" | tr '\n' '|')"
else
  pass "sudoers grants no package manager"
fi

# --- Test 7: TIOCSTI is closed at boot through one exact-argument grant ---
# dev.tty.legacy_tiocsti=1 lets a process push keystrokes into a tty it holds.
# The guest boots with it on; init lowers it each boot via sudo. The grant is
# pinned to the exact argv, so it can only ever LOWER the value.
echo ""
echo "-- Test 7: sudoers pins sysctl to legacy_tiocsti=0 and init runs it --"
INIT="${REPO_ROOT}/cage/init/init-rip-cage.sh"
if ! echo "$DOCKERFILE_GRANT" | grep -qx '/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0'; then
  fail "sudoers lacks the exact '/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0' grant"
elif echo "$DOCKERFILE_GRANT" | grep 'sysctl' \
    | grep -vxF -e '/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0' \
      -e '/usr/sbin/sysctl -w vm.drop_caches=3' -e '/usr/sbin/sysctl -w vm.compact_memory=1' | grep -q .; then
  # The two vm.* lines are init's drop-init-cache step (rip-cage-ky99,
  # tests/test-guest-memory-reclaim.sh); each exact argv only frees memory.
  fail "sudoers grants sysctl beyond the three pinned argvs"
elif ! grep -q 'sudo -n /usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0' "$INIT"; then
  fail "init-rip-cage.sh does not run the pinned sysctl grant"
else
  pass "sysctl grant pinned to legacy_tiocsti=0 and init runs it"
fi

# --- Test 8: no ownership grant at all, never raw chown ---
# A raw `chown agent:agent /home/agent/X` grant follows a symlink (GNU chown
# dereferences by default): the agent replaces X with a symlink to any root file,
# runs the grant, and owns that file. `chown -h` is not enough either: it still
# follows symlinks in the intermediate components (~/.pi, ~/.local), and the
# guest boots with fs.protected_hardlinks=0, so a hardlinked root file is chowned
# through its inode. Measured live on the pre-fix image (rip-cage-rsh9.1 round 2).
echo ""
echo "-- Test 8: the grant is exactly the three sysctl argvs; no ownership command --"
# rip-cage-sk79.3 (ADR-002 D12 as evolved by sk79 D7): folders msb creates
# root-owned are handed to their users by rc's own-dir step, as guest root before
# init, so the agent holds no chown and no ownership helper.
_t8_expected=$(printf '%s\n' '/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0' \
  '/usr/sbin/sysctl -w vm.compact_memory=1' '/usr/sbin/sysctl -w vm.drop_caches=3' | sort)
if echo "$DOCKERFILE_GRANT" | grep -qE '(^|/)chown( |$)'; then
  fail "sudoers still grants a raw chown: $(echo "$DOCKERFILE_GRANT" | grep -E 'chown' | tr '\n' '|')"
elif [[ "$DOCKERFILE_GRANT" != "$_t8_expected" ]]; then
  fail "sudoers grant is not exactly the three sysctl argvs: $(echo "$DOCKERFILE_GRANT" | tr '\n' '|')"
elif grep -qE '^COPY[^#]*cage/substrate/own-' "$DOCKERFILE"; then
  fail "Dockerfile still installs a sudo ownership helper from cage/substrate"
elif grep -nE 'sudo[^|;]*(chown|/usr/local/lib/rip-cage/own)' "${REPO_ROOT}/cage/init/init-rip-cage.sh" \
       "${REPO_ROOT}"/examples/*/init.d/* | grep -v ':[0-9]*:[[:space:]]*#' | grep -q .; then
  fail "init or a recipe hook still calls sudo for ownership"
else
  pass "the grant is the three sysctl argvs; no chown, no ownership helper"
fi

# --- Test 9: own-dir refuses substitution and bad entries ---
# Host-side behavior test of the host-side own-dir text on a scratch root.
echo ""
echo "-- Test 9: own-dir refuses symlinks, hardlinks and bad owned_dirs entries --"
_t9_out=$(python3 -I "${SCRIPT_DIR}/own-dir-check.py" "${REPO_ROOT}/share/rip-cage/guest-own-dir.py" 2>&1) && _t9_rc=0 || _t9_rc=$?
if [[ "$_t9_rc" -eq 0 ]]; then
  pass "own-dir: $(echo "$_t9_out" | tail -1)"
else
  fail "own-dir behavior: $(echo "$_t9_out" | tr '\n' '|')"
fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi

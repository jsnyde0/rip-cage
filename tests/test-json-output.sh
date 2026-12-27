#!/usr/bin/env bash
set -uo pipefail

# Tests for --output json flag on the rc CLI
# These tests validate JSON output without requiring Docker containers.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# --- Test 1: rc script is valid bash ---
echo "=== Test 1: rc script is valid bash ==="
if bash -n "$RC" 2>&1; then
  pass "rc is valid bash"
else
  fail "rc has syntax errors"
fi

# --- Test 2: Usage text documents --output flag ---
echo ""
echo "=== Test 2: Usage text documents --output json ==="
usage_output=$("$RC" 2>&1 || true)
if grep -q "\-\-output" <<<"$usage_output"; then
  pass "usage mentions --output"
else
  fail "usage does not mention --output"
fi

# --- Tests 3 + 4 + 6: RETIRED with `rc ls` (rip-cage-ely4.10 / ADR-031 D3) ---
# These asserted that `--output json ls` returns a JSON array, that bare `rc ls`
# returns the human table instead, and that a global flag placed before the
# subcommand reaches it. The verb is deleted -- listing cages is `msb list`.
# The surviving half, "a global flag before the subcommand reaches it", is
# re-homed onto `rc up` in Test 7 just below, which already passes
# `--dry-run --output json` in exactly that position.

# --- Test 5: --output requires 'json' argument ---
echo ""
echo "=== Test 5: --output without json argument errors ==="
bad_output=$("$RC" --output foo doctor 2>&1) || true
# Its own message: `doctor` with no cage prints an error too.
if grep -qxF "Error: --output requires 'json'" <<<"$bad_output"; then
  pass "--output foo produces error"
else
  fail "--output foo did not produce error. Got: $bad_output"
fi

# --- Test 7: rc up with no path defaults to current directory (dry-run) ---
echo ""
echo "=== Test 7: --output json up with no path defaults to current directory ==="
# rc up with no path should default to '.' — verify via dry-run (no Docker needed)
TEST_ALLOWED_DIR=$(mktemp -d)
TEST_GLOBAL_CFG_DIR=$(mktemp -d)
# The cage config must be resolved for the directory rc will default to,
# which is the cwd -- that IS what this case is checking (ADR-031 D2).
TEST_CAGE_CONF=$(cage_conf_for "$TEST_ALLOWED_DIR")
cd "$TEST_ALLOWED_DIR" || exit 1
# rip-cage-47gy: behind fake docker + msb, never the host's real binaries.
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
_T7_FAKE_RT=$(fake_runtime_bin)
# Report the image present and current in both stores, so rc up takes the
# branch whose JSON comes from _up_json_output and carries source_path. (The
# image-absent branch emits no source_path, so a wrong default directory would
# pass unseen.)
_T7_VER=$(tr -d '[:space:]' < "${REPO_ROOT}/VERSION")
cat > "${_T7_FAKE_RT}/docker" <<FAKE
#!/usr/bin/env bash
[[ "\${1:-}" == "image" && "\${2:-}" == "inspect" ]] && echo '${_T7_VER}'
exit 0
FAKE
cat > "${_T7_FAKE_RT}/msb" <<'FAKE'
#!/usr/bin/env bash
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }  # rip-cage-iq8m: rc up's backend check
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
[[ "${1:-}" == "--version" ]] && echo "msb ${FAKE_MSB_VERSION:-0.8.5}"
[[ "${1:-}" == "image" && "${2:-}" == "list" ]] && echo '[{"reference":"rip-cage:latest"}]'
exit 0
FAKE
chmod +x "${_T7_FAKE_RT}/docker" "${_T7_FAKE_RT}/msb"
up_default=$(PATH="${_T7_FAKE_RT}:${PATH}" RC_CAGE_CONF="$TEST_CAGE_CONF" "$RC" --dry-run --output json up 2>/dev/null) || true
rm -rf "$_T7_FAKE_RT"
up_action=$(echo "$up_default" | jq -r '.action // empty' 2>/dev/null || true)
up_source=$(echo "$up_default" | jq -r '.source_path // empty' 2>/dev/null || true)
_t7_expected=$(cd "$TEST_ALLOWED_DIR" && pwd -P)
if [[ "$up_action" == would_* && "$up_source" == "$_t7_expected" ]]; then
  pass "--output json up with no path defaults to '.' (dry_run action=$up_action, source_path=$up_source)"
else
  fail "--output json up with no path did not default to '.' (want would_* and source_path=$_t7_expected). Got: $up_default"
fi
rm -rf "$TEST_ALLOWED_DIR" "$TEST_GLOBAL_CFG_DIR"
cd "$SCRIPT_DIR" || exit 1

# --- Test 8: check_docker surfaces JSON error when daemon is unreachable ---
echo ""
echo "=== Test 8: check_docker emits DOCKER_DAEMON_UNREACHABLE in JSON ==="
# Codes emitted by check_docker (rip-cage-3t1):
#   DOCKER_NOT_INSTALLED       — docker CLI absent
#   DOCKER_DAEMON_UNREACHABLE  — daemon not responsive (down OR wedged)
# `rc build` is the one verb that always runs check_docker (rip-cage-sygz.4). A
# fake docker stands in for the CLI with its daemon down, so this always runs.
_T8_FAKE_RT=$(fake_runtime_bin)
cat > "${_T8_FAKE_RT}/docker" <<'FAKE'
#!/usr/bin/env bash
exit 1
FAKE
build_docker_err=$(PATH="${_T8_FAKE_RT}:${PATH}" "$RC" --output json build 2>/dev/null) || true
rm -rf "$_T8_FAKE_RT"
if jq -e '.code == "DOCKER_DAEMON_UNREACHABLE"' <<<"$build_docker_err" >/dev/null 2>&1; then
  pass "daemon-unreachable returns JSON error with DOCKER_DAEMON_UNREACHABLE code"
else
  fail "daemon-unreachable did not return correct JSON error. Got: $build_docker_err"
fi

# --- Test 9: log function sends to stderr in JSON mode ---
echo ""
echo "=== Test 9: log sends to stderr in JSON mode ==="
# For cmd_build, in JSON mode the log message should go to stderr.
# Use a fake docker shim that returns immediately so this test completes in <5s
# even in CI where no image cache exists. rc's cmd_build emits `log "Building…"`
# to stderr BEFORE calling docker build, so the fake shim is sufficient to
# prevent the real 7-minute build while still exercising the log path.
_T9_FAKE_BIN=$(mktemp -d)
_t9_cleanup() { rm -rf "$_T9_FAKE_BIN"; }
trap '_t9_cleanup' EXIT
cat > "$_T9_FAKE_BIN/docker" <<'FAKEEOF'
#!/usr/bin/env bash
# Fake docker: accept any args and exit 0 immediately.
exit 0
FAKEEOF
chmod +x "$_T9_FAKE_BIN/docker"
build_stderr=$(PATH="$_T9_FAKE_BIN:$PATH" "$RC" --output json build 2>&1 1>/dev/null) || true
# In JSON mode, "Building..." should appear on stderr
if grep -q "Building" <<<"$build_stderr"; then
  pass "log message goes to stderr in JSON mode"
else
  # Docker may not be running, so build may fail, but the log should still appear
  fail "log message not found on stderr in JSON mode. stderr: $build_stderr"
fi
_t9_cleanup
trap - EXIT

# --- Test 10: --dry-run is refused on a verb that does not support it ---
echo ""
echo "=== Test 10: --dry-run is refused for doctor ==="
# --dry-run is supported on up and destroy only; every other verb rejects it.
# `ls` was this case's subject until it retired (rip-cage-ely4.10); `doctor` is
# a surviving verb on the same rejecting side of that split.
dryrun_exit=0
dryrun_err=$("$RC" --dry-run doctor 2>&1) || dryrun_exit=$?
# Its own message: `doctor` with no cage exits non-zero too.
if [[ $dryrun_exit -ne 0 ]] && grep -qF -- "--dry-run is only supported for 'up' and 'destroy'" <<<"$dryrun_err"; then
  pass "--dry-run correctly rejected for the doctor command"
else
  fail "--dry-run should be rejected for doctor by name (exit $dryrun_exit). Got: $dryrun_err"
fi

# --- Test 11: RETIRED with `rc ls` (rip-cage-ely4.10 / ADR-031 D3) ---
# Asserted that every row of `rc ls --output json` carries a `mode` key. The
# verb is deleted; the per-cage depth it summarised is `rc doctor`, whose own
# JSON schema is pinned by tests/test-doctor-json-doc.sh.

# --- Test 12: --output json doctor labels carry rc.egress.config-override
# (rip-cage-hhh.6 D1 evolved by rip-cage-3vj2 / S4, ADR-029 D2) ---
# The doctor JSON's top-level "egress" object (mode/allowed_hosts/
# recent_blocks/ssh_allowed_hosts) probed the in-cage egress router, deleted
# per ADR-029 D2 (engine-deletion sweep). The ADR-024 D1 workspace
# base-URL-override posture (unrelated to the deleted engine) survives under
# its legacy label name in "labels".
echo ""
echo "=== Test 12: --output json doctor labels include rc.egress.config-override ==="
# A stopped fake cage, so the case always runs and never probes a real one. Its
# label reads "true" because rc prints "false" for a cage without the label.
_T12_FAKE_RT=$(fake_runtime_bin)
_T12_INSPECT="${_T12_FAKE_RT}/inspect.json"
printf '%s\n' '{"status":"Stopped","config":{"labels":{"rc.source.path":"/tmp","rc.egress.config-override":"true"}}}' > "$_T12_INSPECT"
doctor12_output=$(PATH="${_T12_FAKE_RT}:${PATH}" FAKE_MSB_INSPECT_FILE="$_T12_INSPECT" "$RC" --output json doctor t12-cage 2>/dev/null) || true
rm -rf "$_T12_FAKE_RT"
if jq -e '.labels["rc.egress.config-override"] | tostring == "true"' <<<"$doctor12_output" >/dev/null 2>&1; then
  pass "doctor --output json: labels carry the cage's rc.egress.config-override"
else
  fail "doctor --output json: labels missing the cage's rc.egress.config-override. Got: $doctor12_output"
fi

# --- Test 13: RETIRED by rip-cage-1spv ---
# Asserted the resume symlink-fingerprint mismatch emitted a stable
# {code: SYMLINK_FINGERPRINT_MOUNT_SHAPE_CHANGED} under --output json. The
# fingerprint label, its resume guard and that code went with rc's pi
# symlink-follow pass (the config's rows carry the mounts now). The new
# json-mode refusal, MOUNT_SOURCE_ABSENT, is test-up-projection-rows.sh A2.

# --- Cleanup ---
echo ""
echo "=== Results ==="
if [[ $FAILURES -eq 0 ]]; then
  echo "All tests passed!"
  exit 0
else
  echo "$FAILURES test(s) failed"
  exit 1
fi

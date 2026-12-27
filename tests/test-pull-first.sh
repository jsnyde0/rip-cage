#!/usr/bin/env bash
set -uo pipefail

# rip-cage-6n4.1 — verify rc up's auto-build branch pulls from GHCR before
# falling back to docker build, and honors RIP_CAGE_IMAGE_REGISTRY="" as
# explicit opt-out. ADR-008 D6.
#
# Strategy: use --dry-run with a fake docker on PATH that reports "image
# missing" via `docker image inspect`. The dry-run JSON tells us which branch
# would fire (would_pull vs would_build) without actually pulling/building.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 — got: ${2:-}"; FAILURES=$((FAILURES + 1)); }

# Fake docker sandbox. Reports "image missing" so the auto-provisioning branch
# fires. Returns success for `info` so rc's preflight passes.
FAKE_BIN=$(mktemp -d)
cleanup() { rm -rf "$FAKE_BIN"; }
trap cleanup EXIT

cat > "$FAKE_BIN/docker" <<'FAKEEOF'
#!/usr/bin/env bash
case "${1:-}" in
  info)
    echo "Server Version: fake"
    exit 0
    ;;
  image)
    if [[ "${2:-}" == "inspect" ]]; then
      # Image missing — trigger the auto-provisioning branch.
      exit 1
    fi
    exit 0
    ;;
  inspect)
    # Container absent — simulate "no such object" so state-check falls through
    # to the new-container path (where _pull_or_build fires after the reorder).
    exit 1
    ;;
  *)
    exit 0
    ;;
esac
FAKEEOF
chmod +x "$FAKE_BIN/docker"

# rip-cage-47gy: a fake msb beside it, so no case here reaches the host's real
# msb. `--version` passes rc's preflight; everything else is empty/absent.
cat > "$FAKE_BIN/msb" <<'FAKEEOF'
#!/usr/bin/env bash
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }  # rip-cage-iq8m: rc up's backend check
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
case "${1:-}" in
  --version) echo "msb 0.8.5-fake"; exit 0 ;;
  inspect) exit 1 ;;
  *) exit 0 ;;
esac
FAKEEOF
chmod +x "$FAKE_BIN/msb"

# Need a real path inside an allowed root for rc up to accept. Use a temp dir
# under $HOME (the default allowed root in test contexts).
TARGET=$(mktemp -d -t "rc-pull-test.XXXXXX")
cleanup_target() { rm -rf "$TARGET"; }
trap 'cleanup; cleanup_target' EXIT

# -----------------------------------------------------------------------------
# Test 1: default RIP_CAGE_IMAGE_REGISTRY → dry-run says "would_pull"
# -----------------------------------------------------------------------------
echo ""
echo "=== Test 1: --dry-run with default registry → would_pull ==="
output=$(PATH="$FAKE_BIN:$PATH" RC_CAGE_CONF="$(cage_conf_for "$TARGET")" \
  "$RC" --output json --dry-run up "$TARGET" 2>&1 || true)

if grep -q '"would_pull":true' <<<"$output"; then
  pass "default registry: would_pull is true"
else
  fail "default registry: expected would_pull:true" "$output"
fi
if grep -q '"would_build_on_fail":true' <<<"$output"; then
  pass "default registry: would_build_on_fail is true (fallback documented)"
else
  fail "default registry: expected would_build_on_fail:true" "$output"
fi
if grep -q 'ghcr.io/jsnyde0/rip-cage' <<<"$output"; then
  pass "default registry: pull ref names ghcr.io/jsnyde0/rip-cage"
else
  fail "default registry: expected ghcr.io/jsnyde0/rip-cage in image field" "$output"
fi

# -----------------------------------------------------------------------------
# Test 2: RIP_CAGE_IMAGE_REGISTRY="" → dry-run says "would_build"
# -----------------------------------------------------------------------------
echo ""
echo "=== Test 2: --dry-run with RIP_CAGE_IMAGE_REGISTRY='' → would_build ==="
output=$(PATH="$FAKE_BIN:$PATH" RC_CAGE_CONF="$(cage_conf_for "$TARGET")" \
  RIP_CAGE_IMAGE_REGISTRY="" \
  "$RC" --output json --dry-run up "$TARGET" 2>&1 || true)

if grep -q '"would_build":true' <<<"$output"; then
  pass "empty registry: would_build is true (opt-out honored)"
else
  fail "empty registry: expected would_build:true" "$output"
fi
if grep -q '"would_pull"' <<<"$output"; then
  fail "empty registry: should NOT mention would_pull" "$output"
else
  pass "empty registry: dry-run does not mention would_pull"
fi

# -----------------------------------------------------------------------------
# Test 3: human-mode dry-run with default registry mentions "pull"
# -----------------------------------------------------------------------------
echo ""
echo "=== Test 3: --dry-run human-mode with default registry ==="
output=$(PATH="$FAKE_BIN:$PATH" RC_CAGE_CONF="$(cage_conf_for "$TARGET")" \
  "$RC" --dry-run up "$TARGET" 2>&1 || true)

if grep -qi "would pull" <<<"$output"; then
  pass "human dry-run: names the pull"
else
  fail "human dry-run: expected 'would pull' in output" "$output"
fi
if grep -qi "local-build fallback" <<<"$output"; then
  pass "human dry-run: names the local-build fallback"
else
  fail "human dry-run: expected 'local-build fallback' in output" "$output"
fi

# -----------------------------------------------------------------------------
# Test 4: human-mode dry-run with empty registry mentions "build" only
# -----------------------------------------------------------------------------
echo ""
echo "=== Test 4: --dry-run human-mode with empty registry ==="
output=$(PATH="$FAKE_BIN:$PATH" RC_CAGE_CONF="$(cage_conf_for "$TARGET")" \
  RIP_CAGE_IMAGE_REGISTRY="" \
  "$RC" --dry-run up "$TARGET" 2>&1 || true)

if grep -qi "would build" <<<"$output"; then
  pass "human dry-run, opt-out: names the build"
else
  fail "human dry-run, opt-out: expected 'would build' in output" "$output"
fi
if grep -qi "would pull" <<<"$output"; then
  fail "human dry-run, opt-out: should NOT mention 'would pull'" "$output"
else
  pass "human dry-run, opt-out: does not mention pull"
fi

# -----------------------------------------------------------------------------
# Test 5: the shipped _pull_or_build, not its preview (rip-cage-b8kd.56). It
# runs with a docker that logs each call and a local build that logs "build",
# so the log is the order rc really used.
# -----------------------------------------------------------------------------
echo ""
echo "=== Test 5: _pull_or_build pulls before it builds ==="
CALLS="$FAKE_BIN/calls"
mkdir -p "$FAKE_BIN/logging"
cat > "$FAKE_BIN/logging/docker" <<'FAKEEOF'
#!/usr/bin/env bash
echo "$1" >> "$CALLS"
[[ "$1" != "${FAIL_ON:-}" ]]
FAKEEOF
chmod +x "$FAKE_BIN/logging/docker"

# provision REGISTRY FAIL_ON -> the calls made, space-separated, then rc=<exit>
provision() {
  rm -f "$CALLS"
  PATH="$FAKE_BIN/logging:$PATH" CALLS="$CALLS" FAIL_ON="$2" RIP_CAGE_IMAGE_REGISTRY="$1" \
    bash -c 'source "$1" || exit 99
      OUTPUT_FORMAT=""; IMAGE=rip-cage:latest
      _pull_or_build_local() { echo build >> "$CALLS"; }
      _pull_or_build' _ "$RC" >/dev/null 2>&1
  local _rc=$?
  echo "$(tr '\n' ' ' < "$CALLS" 2>/dev/null)rc=${_rc}"
}
expect_calls() { # LABEL WANT GOT
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1: expected '$2'" "$3"; fi
}
expect_calls "pull works: pull, tag, no build" "pull tag rc=0" "$(provision example.invalid/rc "")"
expect_calls "pull fails: pull first, then build" "pull build rc=0" "$(provision example.invalid/rc pull)"
expect_calls "retag fails: build after the pull" "pull tag build rc=0" "$(provision example.invalid/rc tag)"
expect_calls "empty registry: build, never pull" "build rc=0" "$(provision "" "")"

# rip-cage-xnoq: this branch runs only for the variable SET to the empty string
# (unset takes the default registry), so the message must not say "unset".
opt_out_message() { # OUTPUT_FORMAT
  PATH="$FAKE_BIN/logging:$PATH" CALLS="$CALLS" RIP_CAGE_IMAGE_REGISTRY="" \
    bash -c 'source "$1" || exit 99
      OUTPUT_FORMAT="$2"
      _pull_or_build_local() { :; }
      _pull_or_build' _ "$RC" "$1" 2>&1
}
msg=$(opt_out_message "")
if [[ "$msg" == *"RIP_CAGE_IMAGE_REGISTRY is set to the empty string"* && "$msg" != *unset* ]]; then
  pass "empty registry, human message: says set to the empty string"
else
  fail "empty registry, human message: expected 'set to the empty string'" "$msg"
fi
msg=$(opt_out_message json)
if jq -e '.status == "building" and .reason == "registry_opt_out"
    and (.message | contains("RIP_CAGE_IMAGE_REGISTRY is set to the empty string"))
    and (.message | contains("unset") | not)' <<<"$msg" >/dev/null 2>&1; then
  pass "empty registry, JSON message: says set to the empty string, other fields kept"
else
  fail "empty registry, JSON message: expected 'set to the empty string'" "$msg"
fi

# -----------------------------------------------------------------------------
# Results
# -----------------------------------------------------------------------------
echo ""
if (( FAILURES > 0 )); then
  echo "=== test-pull-first.sh: ${FAILURES} failure(s) ==="
  exit 1
fi
echo "=== test-pull-first.sh: all tests passed ==="

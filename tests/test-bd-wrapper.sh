#!/usr/bin/env bash
# Host-side unit tests for bd-wrapper.sh
# Run: bash test-bd-wrapper.sh
set -euo pipefail

PASS=0
FAIL=0
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
WRAPPER="${REPO_ROOT}/cage/substrate/bd-wrapper.sh"

check() {
  local name="$1" result="$2" detail="${3:-}"
  if [[ "$result" == "pass" ]]; then
    echo "PASS  $name${detail:+ — $detail}"
    PASS=$((PASS + 1))
  else
    echo "FAIL  $name${detail:+ — $detail}"
    FAIL=$((FAIL + 1))
  fi
}

# 1. Syntax check
if bash -n "$WRAPPER" 2>/dev/null; then
  check "syntax check" "pass"
else
  check "syntax check" "fail"
fi

# 2. bd dolt start is blocked when BEADS_DOLT_SERVER_MODE=1
output=$(BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" dolt start 2>&1 || true)
# Use a subshell approach
if BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" dolt start 2>/dev/null; then
  check "dolt start blocked (BEADS_DOLT_SERVER_MODE=1)" "fail" "expected exit 1"
else
  if grep -q "BLOCKED" <<<"$output"; then
    check "dolt start blocked (BEADS_DOLT_SERVER_MODE=1)" "pass" "exited non-zero with BLOCKED message"
  else
    check "dolt start blocked (BEADS_DOLT_SERVER_MODE=1)" "fail" "exited non-zero but no BLOCKED in output: $output"
  fi
fi

# 3. --verbose flag bypass prevented
output2=$(BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" --verbose dolt start 2>&1 || true)
if BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" --verbose dolt start 2>/dev/null; then
  check "--verbose dolt start blocked" "fail" "expected exit 1"
else
  if grep -q "BLOCKED" <<<"$output2"; then
    check "--verbose dolt start blocked" "pass"
  else
    check "--verbose dolt start blocked" "fail" "no BLOCKED in output: $output2"
  fi
fi

# 4. dolt stop is NOT blocked (even with BEADS_DOLT_SERVER_MODE=1)
# Since bd-real doesn't exist on host, it will fail with "not found" — but it
# must NOT fail with "BLOCKED". We check that the exit is NOT due to BLOCKED.
output3=$(BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" dolt stop 2>&1 || true)
if grep -q "BLOCKED" <<<"$output3"; then
  check "dolt stop NOT blocked" "fail" "got BLOCKED: $output3"
else
  check "dolt stop NOT blocked" "pass" "passed through (no BLOCKED)"
fi

# 5. Without BEADS_DOLT_SERVER_MODE, dolt start passes through
output4=$(bash "$WRAPPER" dolt start 2>&1 || true)
if grep -q "BLOCKED" <<<"$output4"; then
  check "dolt start not blocked without env var" "fail" "got BLOCKED unexpectedly"
else
  check "dolt start not blocked without env var" "pass" "passed through (no BLOCKED)"
fi

# 6. Port re-read uses correct env var name BEADS_DOLT_SERVER_PORT (not BEADS_DOLT_PORT)
if grep -q 'BEADS_DOLT_SERVER_PORT' "$WRAPPER" && ! grep -qE 'BEADS_DOLT_PORT[^_]' "$WRAPPER"; then
  check "port re-read uses correct env var BEADS_DOLT_SERVER_PORT" "pass"
else
  check "port re-read uses correct env var BEADS_DOLT_SERVER_PORT" "fail" "wrapper exports wrong env var name (should be BEADS_DOLT_SERVER_PORT, not BEADS_DOLT_PORT)"
fi

# 7. Port re-read runtime test: wrapper exports BEADS_DOLT_SERVER_PORT from port file
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

# Create a mock bd-real that prints the env var value
cat > "$tmpdir/bd-real" << 'EOF'
#!/usr/bin/env bash
echo "$BEADS_DOLT_SERVER_PORT"
EOF
chmod +x "$tmpdir/bd-real"

# Write a test port value to a temp port file
echo "54321" > "$tmpdir/dolt-server.port"

# Create a modified copy of the wrapper using temp paths
sed \
  -e "s|/usr/local/bin/bd-real|$tmpdir/bd-real|g" \
  -e "s|/workspace/.beads/dolt-server.port|$tmpdir/dolt-server.port|g" \
  "$WRAPPER" > "$tmpdir/bd-wrapper-test.sh"
chmod +x "$tmpdir/bd-wrapper-test.sh"

port_output=$(bash "$tmpdir/bd-wrapper-test.sh" 2>/dev/null || true)
if [[ "$port_output" == "54321" ]]; then
  check "port re-read runtime: wrapper exports BEADS_DOLT_SERVER_PORT from port file" "pass" "got $port_output"
else
  check "port re-read runtime: wrapper exports BEADS_DOLT_SERVER_PORT from port file" "fail" "expected 54321, got '$port_output'"
fi

# 8. ADR-007 D7: server mode + missing port → diagnostic emitted to stderr
diag_output=$(BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" ready 2>&1 1>/dev/null || true)
if grep -q "BEADS_DOLT_SERVER_MODE=1 but no Dolt port is available" <<<"$diag_output"; then
  check "D7: diagnostic on missing port in server mode" "pass"
else
  check "D7: diagnostic on missing port in server mode" "fail" "no diagnostic in stderr: $diag_output"
fi

# 9. ADR-007 D7: no diagnostic when port is valid
diag_ok=$(BEADS_DOLT_SERVER_MODE=1 BEADS_DOLT_SERVER_PORT=54321 bash "$WRAPPER" ready 2>&1 1>/dev/null || true)
if grep -q "no Dolt port is available" <<<"$diag_ok"; then
  check "D7: no diagnostic when port valid" "fail" "got diagnostic: $diag_ok"
else
  check "D7: no diagnostic when port valid" "pass"
fi

# 10. ADR-007 D7: no diagnostic for --version (skip safe commands)
diag_ver=$(BEADS_DOLT_SERVER_MODE=1 bash "$WRAPPER" --version 2>&1 1>/dev/null || true)
if grep -q "no Dolt port is available" <<<"$diag_ver"; then
  check "D7: no diagnostic for --version" "fail" "got diagnostic: $diag_ver"
else
  check "D7: no diagnostic for --version" "pass"
fi

# 11. A global flag's value is not the subcommand (rip-cage-r69f.23). Runs the
# temp-path copy against a stub, so "passed through" means the stub was reached.
cat > "$tmpdir/bd-real" << 'EOF'
#!/usr/bin/env bash
echo "REACHED-REAL $*"
EOF

run_stubbed() {
  rc=0
  out=$(BEADS_DOLT_SERVER_MODE=1 BEADS_DOLT_SERVER_PORT=54321 bash "$tmpdir/bd-wrapper-test.sh" "$@" 2>&1) || rc=$?
}

expect_blocked() {
  run_stubbed "$@"
  if [[ "$rc" -eq 1 ]] && grep -q "BLOCKED" <<<"$out" && ! grep -q "REACHED-REAL" <<<"$out"; then
    check "blocked: bd $*" "pass"
  else
    check "blocked: bd $*" "fail" "rc=$rc out=$out"
  fi
}

expect_passed() {
  run_stubbed "$@"
  if [[ "$rc" -eq 0 ]] && [[ "$out" == "REACHED-REAL $*" ]]; then
    check "passed through: bd $*" "pass"
  else
    check "passed through: bd $*" "fail" "rc=$rc out=$out"
  fi
}

expect_blocked -C /workspace dolt start
expect_blocked --directory /workspace dolt start
expect_blocked --db /tmp/x.db dolt start
expect_blocked --database other dolt start
expect_blocked --actor someone dolt start
expect_blocked --dolt-auto-commit off dolt start
expect_blocked --format json dolt start
expect_blocked --mem-profile /tmp/heap dolt start
expect_blocked dolt -C /workspace start
expect_blocked dolt --db /tmp/x.db start
expect_blocked --db=/tmp/x.db dolt start
expect_blocked --directory=/workspace dolt start
expect_blocked -C/workspace dolt start
expect_blocked -C dolt dolt start
expect_blocked -q --json dolt start

expect_passed list dolt start
expect_passed -C /workspace list dolt start
expect_passed --db=/tmp/x.db list dolt start
expect_passed --actor dolt start
expect_passed -C dolt list
expect_passed -C /workspace dolt status

echo ""
echo "Results: $PASS passed, $((PASS + FAIL)) total"
[[ "$FAIL" -eq 0 ]] || exit 1

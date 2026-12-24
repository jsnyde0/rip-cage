#!/usr/bin/env bash
set -uo pipefail

# tests/test-live-suites-can-fail.sh -- host-tier proof that live-cage suites
# fail when they should and leave the operator's cage as they found it. Each
# suite runs whole against a stub msb that logs every call; no real cage, no
# docker, no API call.
#
#   C   tests/test-claude-concurrency.sh (rip-cage-r69f.9)
#       C1  never removes the cage's real ~/.claude-sessions/default
#       C2  Step 4 fails when the ~/.claude listing cannot be read
#       C3  Step 5b fails when the mount table cannot be read
#       C0  control: both readable -> Steps 4 and 5b pass

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-can-fail) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
CALLS="$T/calls.log"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/docker"

# The guest: every exec works and prints nothing, but for the cases below.
# LIST_FAILS / MOUNTS_FAIL: that one read exits 1, as a dead exec would.
cat > "$T/bin/msb" <<STUB
#!/usr/bin/env bash
printf 'msb %s\n' "\$*" | tr '\n' ' ' >> "$CALLS"; echo >> "$CALLS"
if [[ "\${1:-}" == list ]]; then
  echo '[{"name":"stub-cage","image":"rip-cage:latest","status":"Running"}]'
  exit 0
fi
if [[ "\${1:-}" == inspect ]]; then
  echo '{"status":"Running","config":{"image":"rip-cage:latest","labels":{"rc.source.path":"/x"}}}'
  exit 0
fi
[[ "\${1:-}" == exec ]] || exit 0
while [[ \$# -gt 0 && "\$1" != "--" ]]; do shift; done
shift
case "\$*" in
  *"command -v claude"*) echo /usr/bin/claude ;;
  *"/etc/rip-cage/boot.json"*) echo /usr/local/lib/rip-cage/claude-session-wrapper.sh ;;
  "find /home/agent/.claude "*) [[ -z "\${LIST_FAILS:-}" ]] || exit 1; echo /home/agent/.claude ;;
  *"/proc/mounts"*)
    [[ -z "\${MOUNTS_FAIL:-}" ]] || exit 1
    [[ "\$1" == cat ]] || exit 1
    echo "overlay / overlay rw 0 0" ;;
  *"claude -p"*) echo READY ;;
esac
exit 0
STUB
chmod +x "$T/bin/msb" "$T/bin/docker"

# _suite FILE [ENV=VAL...] -> OUT, and CALLS
_suite() {
  local _f="$1"; shift
  : > "$CALLS"
  OUT=$(env PATH="$T/bin:$PATH" RC_TEST_CONTAINER=stub-cage "$@" bash "${SCRIPT_DIR}/${_f}" 2>&1 </dev/null)
}
_step() { grep -E "^(PASS|FAIL).*($1)" <<<"$OUT"; }

echo "=== C: test-claude-concurrency.sh ==="
_suite test-claude-concurrency.sh
if grep -q 'complete ===' <<<"$OUT" && grep -q 'conctest-a' "$CALLS"; then pass "C the suite ran to its end against the stub"; else fail "C the suite did not run to its end: $(tail -3 <<<"$OUT")"; fi
if ! grep -qE 'rm .*/home/agent/\.claude-sessions(/default)?/?( |$)' "$CALLS"; then
  pass "C1 the real ~/.claude-sessions/default is never removed"
else
  fail "C1 removed the cage's own session dir: $(grep -m1 -E 'rm .*\.claude-sessions(/default)?/?( |$)' "$CALLS")"
fi
if grep -q '^PASS' <<<"$(_step 'No unexpected files')" && grep -q '^PASS' <<<"$(_step 'no mount at')"; then pass "C0 both reads work: Steps 4 and 5b pass"; else fail "C0 control: $(_step 'Step 4|shared ~/.claude root|no mount at|Step 5b')"; fi
_suite test-claude-concurrency.sh LIST_FAILS=1
if grep -q '^FAIL' <<<"$(_step 'Step 4')"; then pass "C2 Step 4 fails when the listing cannot be read"; else fail "C2 Step 4 did not fail: $(_step 'No unexpected files')"; fi
_suite test-claude-concurrency.sh MOUNTS_FAIL=1
if grep -q '^FAIL' <<<"$(_step 'Step 5b')"; then pass "C3 Step 5b fails when the mount table cannot be read"; else fail "C3 Step 5b did not fail: $(_step 'no mount at')"; fi

echo
if [[ $FAILURES -gt 0 ]]; then echo "FAILED: $FAILURES check(s)"; exit 1; fi
echo "All checks passed."

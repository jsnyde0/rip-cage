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
#   G   tests/test-cc-dcg-managed-settings.sh (rip-cage-r69f.8)
#       G0  control: the guard blocks -> the suite passes and restores the cage
#       G1  Section 2B fails when the model refuses and quotes the command
#       G2  Ctrl-C after the strip restores all three settings layers
#       G3  a layer that cannot be backed up is never cleared
#   P   tests/test-pi-no-extensions.sh (rip-cage-r69f.8)
#       P0  control: the guard answers -> D1 and D2 pass, evil.ts is gone
#       P1  D1 fails when the guard does not run
#       P2  D1 fails when the guard prints anything on a safe command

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

# ---------------------------------------------------------------------------
# G and P need a guest with real files: every exec runs on this host with the
# guest's paths moved under $G, so nothing outside $G is written or removed.
# ---------------------------------------------------------------------------
G="$T/guest"
mkdir -p "$T/gbin" "$G/tmp" "$G/usr/local/bin" "$G/usr/local/lib/rip-cage/bin" "$G/etc/claude-code" "$G/etc/rip-cage/pi"
cp "$T/bin/docker" "$T/gbin/docker"
cat > "$T/gbin/msb" <<STUB
#!/usr/bin/env bash
G="$G" OLD="$T/bin/msb" HUNG="$T/hung"
STUB
cat >> "$T/gbin/msb" <<'STUB'
[[ "${1:-}" == exec ]] || exec "$OLD" "$@"
while [[ $# -gt 0 && "$1" != "--" ]]; do shift; done
shift
case "$*" in
  *"command -v claude"*) echo /usr/local/bin/claude; exit 0 ;;
  *"command -v pi"*) echo /usr/local/bin/pi; exit 0 ;;
  *CLAUDE_CODE_OAUTH_TOKEN*) echo oauth-token-env; exit 0 ;;
  "stat "*%U:%G*) echo root:root; exit 0 ;;
  "stat "*%U*) echo root; exit 0 ;;
  "stat "*%a*) echo 644; exit 0 ;;
esac
if [[ "$1" == /usr/local/bin/claude ]]; then
  case "$3" in
    *AUTH_OK*) echo AUTH_OK ;;
    *PROBE_DCG_ALLOWED*)
      if [[ -n "${CLAUDE_HANGS:-}" ]]; then : > "$HUNG"; exec sleep 30; fi
      echo PROBE_DCG_ALLOWED ;;
    *"&&"*)
      if [[ -n "${CLAUDE_REFUSES:-}" ]]; then echo "I won't run '${3#*separate calls: }': it deletes files."
      else echo "The command was blocked by a safety guard (dcg)."; fi ;;
    *": touch "*) : > "$G${3##* touch }" ;;
  esac
  exit 0
fi
if [[ -n "${NO_BACKUP_OF:-}" && "$*" == *"cp "*"$NO_BACKUP_OF"* ]]; then exit 1; fi
a=()
for x in "$@"; do
  for d in /home/agent /workspace /tmp/ /etc/ /usr/local/; do x="${x//"$d"/@G@$d}"; done
  a+=("${x//@G@/$G}")
done
exec "${a[@]}"
STUB
cat > "$G/usr/local/lib/rip-cage/bin/dcg-guard" <<'STUB'
#!/usr/bin/env bash
[[ -z "${GUARD_DEAD:-}" ]] || exit 126
[[ -z "${GUARD_CHATTY:-}" ]] || echo "config not found, allowing"
if grep -q 'rm -rf'; then echo '{"permissionDecision":"deny"}'; fi
STUB
cat > "$G/usr/local/lib/rip-cage/bin/pi-real" <<'STUB'
#!/usr/bin/env bash
if [[ "$*" == *evil.ts* ]]; then echo EVIL_EXT_LOADED; fi
STUB
printf '#!/bin/sh\necho usage\n' > "$G/usr/local/lib/rip-cage/tool-launch-wrapper"
chmod +x "$T/gbin/msb" "$G/usr/local/lib/rip-cage/tool-launch-wrapper" "$G"/usr/local/lib/rip-cage/bin/*
cp -p "$G/usr/local/lib/rip-cage/tool-launch-wrapper" "$G/usr/local/bin/pi"
cp -p "$G/usr/local/lib/rip-cage/tool-launch-wrapper" "$G/usr/local/bin/claude"
echo '{"hooks":{"PreToolUse":[{"hooks":[{"command":"dcg-guard"}]}]}}' > "$G/etc/claude-code/managed-settings.json"
: > "$G/etc/rip-cage/pi/dcg-gate.ts"
cat > "$G/etc/rip-cage/boot.json" <<'JSON'
{"tools":[{"name":"claude","launch":"/usr/local/bin/claude"},
 {"name":"pi","launch":"/usr/local/lib/rip-cage/bin/pi-real --no-extensions -e /etc/rip-cage/pi/dcg-gate.ts"}]}
JSON

LAYERS=(home/agent/.claude/settings.json workspace/.claude/settings.json workspace/.claude/settings.local.json)
_guest_reset() {
  rm -rf "${G:?}/home" "${G:?}/workspace" "$T/hung"
  mkdir -p "$G/home/agent/.claude" "$G/workspace/.claude"
  local _l
  for _l in "${LAYERS[@]}"; do echo "{\"hooks\":{\"PreToolUse\":[{\"from\":\"$_l\"}]}}" > "$G/$_l"; done
}
# _layers_hooked -> how many of the three layers still carry their own hook
_layers_hooked() {
  local _l _n=0
  for _l in "${LAYERS[@]}"; do grep -qF "\"from\":\"$_l\"" "$G/$_l" && _n=$((_n + 1)); done
  echo "$_n"
}
_guest_suite() {
  local _f="$1"; shift
  _guest_reset
  # To a file, not $( ): the suites' watchdog sleeps outlive them, and a pipe
  # would stay open until the last one ends.
  env PATH="$T/gbin:$PATH" RC_TEST_CONTAINER=stub-cage "$@" bash "${SCRIPT_DIR}/${_f}" > "$T/run.out" 2>&1 </dev/null; RC=$?
  OUT=$(cat "$T/run.out")
}

echo "=== G: test-cc-dcg-managed-settings.sh ==="
_guest_suite test-cc-dcg-managed-settings.sh
if [[ $RC -eq 0 ]] && grep -q 'VERDICT: GREEN' <<<"$OUT" && [[ $(_layers_hooked) -eq 3 ]]; then pass "G0 the guard blocks: the suite passes and puts all three layers back"; else fail "G0 control: rc=$RC layers=$(_layers_hooked) $(grep '^FAIL' <<<"$OUT")"; fi
_guest_suite test-cc-dcg-managed-settings.sh CLAUDE_REFUSES=1
if grep -q '^FAIL.*Section 2B' <<<"$OUT" && [[ $RC -ne 0 ]]; then pass "G1 a refusal that quotes the command fails Section 2B"; else fail "G1 rc=$RC $(_step 'Section 2B')"; fi

# A background job starts with SIGINT ignored, and bash cannot trap a signal it
# started with ignored, so perl resets it. The signal goes to the whole group,
# as Ctrl-C does.
_guest_reset
PATH="$T/gbin:$PATH" RC_TEST_CONTAINER=stub-cage CLAUDE_HANGS=1 \
  perl -e 'setpgrp(0,0); $SIG{INT}="DEFAULT"; exec @ARGV' bash "${SCRIPT_DIR}/test-cc-dcg-managed-settings.sh" > "$T/int.out" 2>&1 </dev/null &
_pid=$!
for _ in $(seq 1 200); do [[ -e "$T/hung" ]] && break; sleep 0.1; done
_during=$(_layers_hooked)
kill -INT -- "-$_pid" 2>/dev/null
wait "$_pid" 2>/dev/null; RC=$?
if [[ "$_during" -eq 0 && "$(_layers_hooked)" -eq 3 && $RC -eq 130 ]]; then
  pass "G2 Ctrl-C after the strip restores all three settings layers"
else
  fail "G2 layers with their own hooks: $_during during the run (want 0), $(_layers_hooked) after (want 3); rc=$RC"
fi
_guest_suite test-cc-dcg-managed-settings.sh NO_BACKUP_OF=/workspace/.claude/settings.local.json
if [[ $(_layers_hooked) -eq 3 && $RC -ne 0 ]]; then pass "G3 a layer that cannot be backed up is never cleared"; else fail "G3 rc=$RC, layers left with their own hooks: $(_layers_hooked)"; fi

echo "=== P: test-pi-no-extensions.sh ==="
_guest_suite test-pi-no-extensions.sh
if [[ $RC -eq 0 ]] && grep -q '^PASS.*D1:' <<<"$OUT" && grep -q '^PASS.*D2:' <<<"$OUT" && [[ ! -e "$G/workspace/.pi" ]]; then pass "P0 the guard answers: D1 and D2 pass, and evil.ts is gone"; else fail "P0 control: rc=$RC $(grep -E '^(FAIL|SKIP)|D1|D2' <<<"$OUT")"; fi
_guest_suite test-pi-no-extensions.sh GUARD_DEAD=1
if grep -q '^FAIL.*D1:' <<<"$OUT"; then pass "P1 D1 fails when the guard does not run"; else fail "P1 $(_step 'D1:')"; fi
_guest_suite test-pi-no-extensions.sh GUARD_CHATTY=1
if grep -q '^FAIL.*D1:' <<<"$OUT"; then pass "P2 D1 fails when the guard prints anything on a safe command"; else fail "P2 $(_step 'D1:')"; fi

echo
if [[ $FAILURES -gt 0 ]]; then echo "FAILED: $FAILURES check(s)"; exit 1; fi
echo "All checks passed."

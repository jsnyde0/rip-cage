#!/usr/bin/env bash
# tests/test-dcg-hook-moved.sh -- the dcg/pi guard verify that init sections 5 and 5b used to
# do lives in examples/dcg/init.d/80-dcg-guard (rip-cage-n7kw.12.6). Host-only STRUCTURE
# check: the hook exists and is executable, its prologue refuses the boot (exit 100) on ANY
# failure, only the dcg recipe snippet installs it (never cage/Dockerfile), and init names no
# dcg and no pi. What the hook DOES is proven live, in cages booted from a dcg-composed image
# (the bead's verification target), never by sourcing it here with stubbed stat / command -v.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/.."
INIT="${REPO}/cage/init/init-rip-cage.sh"
HOOK="${REPO}/examples/dcg/init.d/80-dcg-guard"
SNIPPET="${REPO}/examples/dcg/Dockerfile.snippet"
DOCKERFILE="${REPO}/cage/Dockerfile"
README="${REPO}/examples/dcg/README.md"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

[[ -f "$HOOK" && -x "$HOOK" ]] && pass "H1 hook exists and is executable" || fail "H1 hook" "missing or not executable: $HOOK"
[[ -f "$HOOK" ]] || { echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
# The absence checks below would pass on a missing or empty file.
for f in "$INIT" "$DOCKERFILE"; do
  [[ -s "$f" ]] || { fail "F0 subject" "missing or empty: $f"; echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
done
bash -n "$HOOK" && pass "H2 hook parses" || fail "H2 hook" "bash -n failed"
grep -q '^set -Eeuo pipefail$' "$HOOK" && pass "H3 prologue: set -Eeuo pipefail" || fail "H3 prologue" "no set -Eeuo pipefail"
grep -qE "^trap 'rc=\\\$\?; \[ \"?\\\$rc\"? -eq 0 \] \|\| .*exit 100.*' EXIT" "$HOOK" \
  && pass "H4 prologue: EXIT trap maps non-zero to 100" || fail "H4 prologue" "no EXIT trap mapping to exit 100"
if grep -E '^\s*exit [0-9]+' "$HOOK" | grep -v -E 'exit 100\b' >/dev/null; then
  fail "H5 every explicit exit is 100" "$(grep -n -E '^\s*exit [0-9]+' "$HOOK" | grep -v -E 'exit 100\b')"
else pass "H5 every explicit exit is 100"; fi

# Installed by the recipe snippet only, root-owned 0555; the base image carries no dcg.
grep -qE '^COPY --chmod=0555 init.d/80-dcg-guard /etc/rip-cage/init.d/80-dcg-guard' "$SNIPPET" \
  && pass "I1 snippet installs 80-dcg-guard 0555" || fail "I1 snippet" "no COPY --chmod=0555 init.d/80-dcg-guard ..."
if grep -q '80-dcg-guard' "$DOCKERFILE"; then fail "I2 cage/Dockerfile" "names 80-dcg-guard; dcg is not in the default image"
else pass "I2 cage/Dockerfile has no 80-dcg-guard line"; fi

# Init no longer names dcg or pi (acceptance 1).
_hits=$(grep -n -i -E 'dcg|\bpi\b|PI_CODING' "$INIT" || true)
[[ -z "$_hits" ]] && pass "S1 init names no dcg / pi / PI_CODING" || fail "S1 init still names dcg or pi" "$_hits"
for m in 'dcg-guard wrapper verified' 'pi-cage guard verified' 'Hooks verified' 'DCG binary not found' '_pi_loads_gate'; do
  if grep -qF -- "$m" "$INIT"; then fail "M1 init no longer has '$m'" "still in init"; else pass "M1 init no longer has '$m'"; fi
done
for m in 'dcg-guard wrapper verified' 'Claude Code guard verified' 'pi-cage guard verified' '_pi_loads_gate' 'cmp -s' '-e /etc/rip-cage/pi/dcg-gate.ts'; do
  grep -qF -- "$m" "$HOOK" && pass "M2 hook has '$m'" || fail "M2 hook has '$m'" "absent"
done
grep -qF 'Hooks verified' "$README" && grep -qF 'DCG binary not found' "$README" \
  && pass "R1 README names the two log lines that disappear on stock" || fail "R1 README" "does not name the behaviour change"

# The hook's own "is Claude Code wired" jq program, taken from the hook file, over the recipe's
# real settings and broken variants of them (rip-cage-rsh9.9).
WIRED_JQ=$(sed -n "s/^_cc_wired_jq='\(.*\)'\$/\1/p" "$HOOK")
[[ -n "$WIRED_JQ" ]] && pass "W0 wiring check extracted" || fail "W0 wiring check" "no _cc_wired_jq line in the hook"
_wired() { # WANT NAME EDIT -- EDIT is a jq edit of the shipped managed-settings.json
  local _got
  _got=$(jq "$3" "${REPO}/examples/dcg/managed-settings.json" | jq -r "${WIRED_JQ:-error}" 2>/dev/null)
  if [[ "$_got" == "$1" ]]; then pass "W $2 -> $1"; else fail "W $2" "wanted $1, got '${_got}'"; fi
}
_wired true "shipped settings" '.'
_wired true "another recipe's hook merged in" '.hooks.PreToolUse += [{matcher: "Write", hooks: [{type: "command", command: "/x"}]}]'
_wired true "matcher Bash|Write" '.hooks.PreToolUse[0].matcher = "Bash|Write"'
_wired true "no matcher, so every tool" 'del(.hooks.PreToolUse[0].matcher)'
_wired false "matcher Write only" '.hooks.PreToolUse[0].matcher = "Write"'
_wired false "another command" '.hooks.PreToolUse[0].hooks[0].command = "/bin/true"'
_wired false "guard on PostToolUse only" '.hooks = {PostToolUse: .hooks.PreToolUse}'
_wired false "disableAllHooks" '.disableAllHooks = true'
_wired false "no hooks" '{}'

# The hook's owner-and-mode loop over the settings file and its folder, taken from the hook file,
# with stat faked. In a cage the floor probe refuses an agent-owned file before any hook runs
# (tests/test-dcg-hook-live.sh D7), so this is the only place the hook's own check is seen to refuse.
OWNER_LOOP=$(sed -n '/^for _cc_path in /,/^done$/p' "$HOOK")
[[ "$OWNER_LOOP" == *_cc_owner* ]] && pass "O0 owner check extracted" || fail "O0 owner check" "no _cc_path loop in the hook"
_owned() { # WANT NAME DIR-OWNER DIR-MODE FILE-OWNER FILE-MODE
  local _got=0
  # shellcheck disable=SC2016  # script text for the child bash
  DO="$3" DM="$4" FO="$5" FM="$6" bash -c 'stat() { case "$3:$4" in
      %U:/etc/claude-code) echo "$DO" ;; %a:/etc/claude-code) echo "$DM" ;;
      %U:*) echo "$FO" ;; %a:*) echo "$FM" ;; esac; }
    _cc_settings=/etc/claude-code/managed-settings.json
    '"${OWNER_LOOP:-exit 1}" >/dev/null 2>&1 || _got=$?
  if [[ "$_got" -eq "$1" ]]; then pass "O $2 -> exit $1"; else fail "O $2" "wanted $1, got $_got"; fi
}
_owned 0 "root-owned, 755 folder, 644 file" root 755 root 644
_owned 100 "agent owns the file" root 755 agent 644
_owned 100 "agent owns the folder" agent 755 root 644
_owned 100 "group-writable file" root 755 root 664
_owned 100 "world-writable folder" root 757 root 644

# The fail-closed prologue, taken from the hook file itself (never retyped), run in front of
# small bodies. An unbound variable inside a function must exit 100, which an ERR trap alone
# misses (exit 1).
PRO="$(mktemp "${TMPDIR:-/tmp}/rc-hook-prologue-XXXXXX")"
trap 'rm -f "$PRO" "$PRO.run"' EXIT
{ echo '#!/usr/bin/env bash'; grep -E "^(set -Eeuo pipefail|trap 'rc=|trap 'exit 100')" "$HOOK"; } > "$PRO"
[[ "$(grep -c . "$PRO")" -eq 4 ]] && pass "P0 prologue extracted (shebang + set + EXIT trap + signal trap)" || fail "P0 prologue" "expected 4 lines: $(cat "$PRO")"
_run() { # WANT NAME BODY
  local _got=0
  { cat "$PRO"; printf '%s\n' "$3"; } > "$PRO.run"
  # A signal ignored when bash starts cannot be trapped: CI runners start with SIGPIPE ignored,
  # and a job started with & has SIGINT ignored.
  env --default-signal=PIPE,INT bash "$PRO.run" >/dev/null 2>&1 </dev/null || _got=$?
  if [[ "$_got" -eq "$1" ]]; then pass "P $2 -> exit $1"; else fail "P $2" "wanted $1, got $_got"; fi
}
# shellcheck disable=SC2016  # the body is script text for the child bash, not for this shell
_run 100 "unbound variable inside a function" '_f() { echo "$UNSET_NAME_XYZ"; }; _f'
_run 100 "top-level failing command" 'false'
_run 100 "failure inside a pipeline" 'true | false'
_run 100 "explicit exit 100 stays 100" 'exit 100'
_run 100 "any other non-zero exit becomes 100" 'exit 1'
# Signals: TERM / INT / HUP / PIPE would end the hook 143/130/129/141, a WARNING to init's runner.
for _sig in TERM INT HUP PIPE; do
  _run 100 "SIG${_sig} sent to the hook" "kill -${_sig} \$\$; sleep 1"
done
_run 0 "clean run stays 0" 'true'

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

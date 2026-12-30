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

# The hook's Claude Code block, taken from the hook file and run on a scratch folder in place of
# /etc/claude-code (rip-cage-rsh9.9): each broken state must exit 100 with its message, so
# deleting a refusal turns a case red. Only stat is faked, because the scratch files are the
# caller's: everything reads root 755 except the one path a case names. DCG_HOOK_SRC: red-run
# against a mutant.
CC=$(mktemp -d "${TMPDIR:-/tmp}/rc-hook-cc-XXXXXX")
PRO="$(mktemp "${TMPDIR:-/tmp}/rc-hook-prologue-XXXXXX")"
trap 'rm -rf "$CC" "$PRO" "$PRO.run"' EXIT
CC_BLOCK=$(sed -n '/^_cc_dir=\/etc\/claude-code$/,/^echo .*Claude Code guard verified/p' "${DCG_HOOK_SRC:-$HOOK}")
[[ "$CC_BLOCK" == '_cc_dir=/etc/claude-code'*'Claude Code guard verified'* ]] && pass "C0 Claude Code block extracted" \
  || fail "C0 Claude Code block" "no _cc_dir=/etc/claude-code ... 'guard verified' block in the hook"
SHIPPED="${REPO}/examples/dcg/managed-settings.json"
{
  cat <<'STAT'
set -Eeuo pipefail
stat() { # -L -c FORMAT PATH
  local owner=root mode=755
  if [ "$4" = "${ODD%%:*}" ]; then owner=${ODD#*:}; owner=${owner%:*}; mode=${ODD##*:}; fi
  case "$3" in %U) echo "$owner" ;; %a) echo "$mode" ;; esac
}
STAT
  # shellcheck disable=SC2016  # $CC_SCRATCH is for the child bash
  printf '%s\n' "${CC_BLOCK:-exit 1}" | sed '1s|^_cc_dir=.*|_cc_dir=$CC_SCRATCH|'
} > "$CC/block.sh"
CASE=0
_fresh() { CASE=$((CASE + 1)); D="$CC/case$CASE"; mkdir "$D"; }
_fresh
_cc_run() { # WANT NAME MESSAGE [PATH:OWNER:MODE] -- over what is in $D, then starts a fresh $D
  local _got=0 _out
  _out=$(ODD="${4:-}" CC_SCRATCH="$D" bash "$CC/block.sh" 2>&1) || _got=$?
  if [[ "$_got" -eq "$1" && "$_out" == *"$3"* ]]; then pass "C $2 -> exit $1"
  else fail "C $2" "wanted exit $1 and '$3', got $_got: $_out"; fi
  _fresh
}
_wired() { # yes|no NAME EDIT -- EDIT is a jq edit of the shipped managed-settings.json
  jq "$3" "$SHIPPED" > "$D/managed-settings.json"
  if [[ "$1" == yes ]]; then _cc_run 0 "$2" 'guard verified'; else _cc_run 100 "$2" 'does not run'; fi
}
_wired yes "shipped settings" '.'
_wired yes "another recipe's hook merged in" '.hooks.PreToolUse += [{matcher: "Write", hooks: [{type: "command", command: "/x"}]}]'
_wired yes "no matcher, so every tool" 'del(.hooks.PreToolUse[0].matcher)'
for _m in '*' 'Bash|Write' 'Bash, Write' 'Write | Bash' '^Bash$' 'Ba.*' '^B'; do
  _wired yes "matcher '$_m'" ".hooks.PreToolUse[0].matcher = \"$_m\""
done
for _m in 'Write' 'Bas' 'BashOutput, Write' 'Ba sh' '^Bash.+' '('; do
  _wired no "matcher '$_m'" ".hooks.PreToolUse[0].matcher = \"$_m\""
done
# Matchers that jq accepts though JavaScript rejects them or reads them another way, so Claude
# Code would not run the guard (rip-cage-rsh9.21). Each is spelled as a jq string.
for _m in '(?i)bash' '\\ABash\\z' 'Ba**' '[[:alpha:]]' '.\\K'; do
  _wired no "matcher '$_m'" ".hooks.PreToolUse[0].matcher = \"$_m\""
done
for _m in '^(?:Bash|mcp__.*)$' '^(?!Write)' '[A-Z]a\\w+?'; do
  _wired yes "matcher '$_m'" ".hooks.PreToolUse[0].matcher = \"$_m\""
done
_wired yes "shell bash" '.hooks.PreToolUse[0].hooks[0].shell = "bash"'
_wired no "shell powershell" '.hooks.PreToolUse[0].hooks[0].shell = "powershell"'
_wired yes "short timeout" '.hooks.PreToolUse[0].hooks[0].timeout = 1'
_wired no "async" '.hooks.PreToolUse[0].hooks[0].async = true'
_wired no "asyncRewake" '.hooks.PreToolUse[0].hooks[0].asyncRewake = true'
_wired no "if" '.hooks.PreToolUse[0].hooks[0].if = "Bash(git *)"'
_wired no "another command" '.hooks.PreToolUse[0].hooks[0].command = "/bin/true"'
_wired no "guard on PostToolUse only" '.hooks = {PostToolUse: .hooks.PreToolUse}'
_wired no "disableAllHooks" '.disableAllHooks = true'
_wired no "no hooks" '{}'
{ cat "$SHIPPED"; echo '}'; } > "$D/managed-settings.json"; _cc_run 100 "good document, then a stray }" 'does not run'
: > "$D/managed-settings.json"; _cc_run 100 "empty settings file" 'does not run'
_cc_run 100 "settings file missing" 'managed-settings.json not found'

_dropin() { # WANT NAME MESSAGE JSON [ODD-SUFFIX] -- shipped settings plus one drop-in file
  cp "$SHIPPED" "$D/managed-settings.json"; mkdir "$D/managed-settings.d"
  printf '%s' "$4" > "$D/managed-settings.d/10-x.json"
  _cc_run "$1" "$2" "$3" "${5:+$D/$5}"
}
_dropin 0 "harmless drop-in" 'guard verified' '{"model": "x"}'
_dropin 100 "drop-in sets disableAllHooks" 'sets disableAllHooks' '{"disableAllHooks": true}'
# Measured on Claude Code 2.1.358: an empty or blank drop-in reads as {}, and null stops the start.
_dropin 0 "empty drop-in" 'guard verified' ''
_dropin 0 "blank drop-in" 'guard verified' $' \n'
_dropin 100 "null drop-in" 'not one valid JSON' 'null'
_dropin 100 "two documents in a drop-in" 'not one valid JSON' '{} {}'
_dropin 100 "drop-in with a stray }" 'not one valid JSON' '{"model": "x"}}'
_dropin 100 "agent owns a drop-in" "owned by 'agent'" '{}' managed-settings.d/10-x.json:agent:644
_dropin 100 "agent owns the drop-in folder" "owned by 'agent'" '{}' managed-settings.d:agent:755
mkdir "$D/managed-settings.d"; cp "$SHIPPED" "$D/managed-settings.d/10-dcg.json"
_cc_run 100 "guard wired only in a drop-in" 'managed-settings.json not found'

# In a cage the floor probe refuses an agent-owned settings file before any hook runs
# (tests/test-dcg-hook-live.sh D7), so only here is the hook's own check seen to refuse.
_owned() { cp "$SHIPPED" "$D/managed-settings.json"; _cc_run 100 "$1" "$2" "$D$3"; }
_owned "agent owns the file" "owned by 'agent'" /managed-settings.json:agent:644
_owned "agent owns the folder" "owned by 'agent'" :agent:755
_owned "group-writable file" "with mode 664" /managed-settings.json:root:664
_owned "world-writable folder" "with mode 757" :root:757

# The hook's check of pi's launch line, on a scratch boot descriptor (rip-cage-rsh9.21). jq prints
# true for a good first document and then fails on what follows, so its exit status must count.
PI_BLOCK=$(sed -n '/^    _pi_desc=\/etc\/rip-cage\/boot.json$/,/^    fi$/p' "${DCG_HOOK_SRC:-$HOOK}")
[[ "$PI_BLOCK" == *'_pi_loads_gate='*'exit 100'* ]] && pass "L0 pi launch check extracted" \
  || fail "L0 pi launch check" "no _pi_desc=/etc/rip-cage/boot.json ... fi block in the hook"
{
  echo 'set -Eeuo pipefail'
  # shellcheck disable=SC2016  # $PI_SCRATCH is for the child bash
  printf '%s\n' "${PI_BLOCK:-exit 1}" | sed '1s|=.*|=$PI_SCRATCH|'
} > "$CC/pi-block.sh"
_pi_launch() { # WANT NAME DESCRIPTOR
  local _got=0 _out
  printf '%s' "$3" > "$CC/boot.json"
  _out=$(PI_SCRATCH="$CC/boot.json" bash "$CC/pi-block.sh" 2>&1) || _got=$?
  if [[ "$_got" -eq "$1" && ( "$1" -eq 0 || "$_out" == *"does not carry"* ) ]]; then pass "L $2 -> exit $1"
  else fail "L $2" "wanted exit $1, got $_got: $_out"; fi
}
PI_GOOD='{"tools": [{"name": "pi", "launch": "pi -e /etc/rip-cage/pi/dcg-gate.ts"}]}'
_pi_launch 0 "launch line loads the guard" "$PI_GOOD"
_pi_launch 100 "good descriptor, then a stray }" "$PI_GOOD}"
_pi_launch 100 "launch line without the guard" '{"tools": [{"name": "pi", "launch": "pi"}]}'
_pi_launch 100 "empty descriptor" ''

# The fail-closed prologue, taken from the hook file itself (never retyped), run in front of
# small bodies. An unbound variable inside a function must exit 100, which an ERR trap alone
# misses (exit 1).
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

#!/usr/bin/env bash
# tests/test-agent-env.sh -- host-tier proof for rip-cage-sk79.5.6 (rip-cage-sk79
# D1): rc up writes the sandbox environment to /etc/rip-cage/agent-env as guest
# root, and agent's zshrc sources it.
#   E1 round trip: a value with $, ', a space and a newline sources back
#      byte-identical; the fixed exclusions and non-identifier names are absent
#   E2 the file is 0440 and nothing in it expands when sourced
#   E3 rc up's order: covers -> cage-env -> agent-env -> probe -> own-dir -> init,
#      agent-env as root with msb's environment kept, fixed PATH, cwd /,
#      /usr/bin/python3 -I -c and the host-side text; a failure stops init
#   E4 agent's zshrc sources it
# The live half (root:agent 0440 in a cage) is rip-cage-sk79.5.9's drive.
# shellcheck disable=SC2016  # single-quoted literals are deliberate
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
AGENT_ENV="${REPO_ROOT}/share/rip-cage/guest-agent-env.py"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-agentenv-XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

echo "=== E1/E2: the file round-trips every value and expands nothing ==="
NASTY=$'a $HOME `id` \'q\' "dq" b\nsecond line\\ $(touch '"$T"'/expanded)'
/usr/bin/env -i PATH=/usr/bin:/bin HOME=/x USER=u LOGNAME=u SHELL=/bin/sh HOSTNAME=h PWD=/ SHLVL=3 \
  NASTY="$NASTY" PLACEHOLDER='$MSB_CCTOK' 'BAD-NAME=1' EMPTY= \
  python3 -I -c "$(cat "$AGENT_ENV")" "$T/agent-env" 2>"$T/err"
rc=$?
if [ "$rc" -eq 0 ] && [ -f "$T/agent-env" ]; then pass "E1: the script writes the file (exit 0)"
else fail "E1: exit $rc: $(cat "$T/err")"; fi
got=$(/usr/bin/env -i /bin/bash -c '. "$1"; printf "%s" "$NASTY"' _ "$T/agent-env")
if [ "$got" = "$NASTY" ]; then pass "E1: NASTY sources back byte-identical"
else fail "E1: NASTY differs: $(printf '%q' "$got")"; fi
got=$(/usr/bin/env -i /bin/bash -c '. "$1"; printf "%s|%s" "$PLACEHOLDER" "${EMPTY-unset}"' _ "$T/agent-env")
if [ "$got" = '$MSB_CCTOK|' ]; then pass "E1: a placeholder stays literal; an empty value stays set and empty"
else fail "E1: placeholder/empty: $got"; fi
if command -v zsh >/dev/null 2>&1; then
  got=$(/usr/bin/env -i zsh -fc '. "$1"; printf "%s" "$NASTY"' _ "$T/agent-env")
  if [ "$got" = "$NASTY" ]; then pass "E1: zsh sources it byte-identical too"
  else fail "E1: zsh differs: $(printf '%q' "$got")"; fi
fi
if ! grep -Eq '^export (PATH|HOME|USER|LOGNAME|SHELL|HOSTNAME|PWD|SHLVL|_)=' "$T/agent-env" \
   && ! grep -q 'BAD-NAME' "$T/agent-env"; then
  pass "E1: the fixed exclusions and a non-identifier name are absent"
else fail "E1: excluded or bad names present: $(grep -E '^export' "$T/agent-env" | cut -d= -f1 | tr '\n' ' ')"; fi
if [ ! -e "$T/expanded" ]; then pass "E2: sourcing expanded no command substitution"
else fail "E2: sourcing ran a command substitution"; fi
mode=$(stat -c '%a' "$T/agent-env" 2>/dev/null || stat -f '%Lp' "$T/agent-env")
if [ "$mode" = "440" ]; then pass "E2: mode 0440"; else fail "E2: mode $mode"; fi
if [ ! -e "$T/.agent-env.tmp" ]; then pass "E2: no temp file left behind"; else fail "E2: temp file left"; fi

echo "=== E3: rc up's boot order, against a shimmed msb ==="
_drive() {
  FAIL_STEP="$1" bash -c '
    source "$1" >/dev/null 2>&1
    LOG="$2"
    OUTPUT_FORMAT=text
    _UP_GUEST_FILE_COVERS=()
    log() { :; }
    msb() {
      printf "%s\n" "$*" | tr "\n" " " >> "$LOG"; printf "\n" >> "$LOG"
      local step=""
      case "$*" in
        *rc-cover*) step=covers ;;
        *rc-cage-env*) step=cage-env ;;
        *guest-agent-env.py*) step=agent-env ;;
        *guest-launch-declared.py*) step=launch ;;
        *floor-probe.sh*) step=probe ;;
        *python3*) step=own-dir ;;
        *init-rip-cage.sh*) step=init ;;
      esac
      [[ -n "$step" && "$step" == "${FAIL_STEP:-}" ]] && return 1
      return 0
    }
    _up_init_container cage
    echo "INIT_OK=$_UP_INIT_OK" >> "$LOG"
  ' _ "${REPO_ROOT}/rc" "$T/calls.log" >/dev/null 2>"$T/drive.err"
}
_steps() {
  local l
  while IFS= read -r l; do
    case "$l" in
      *rc-cover*) echo covers ;;
      *rc-cage-env*) echo cage-env ;;
      *guest-agent-env.py*) echo agent-env ;;
      *guest-launch-declared.py*) echo launch ;;
      *floor-probe.sh*) echo probe ;;
      *python3*) echo own-dir ;;
      *init-rip-cage.sh*) echo init ;;
      INIT_OK=*) echo "$l" ;;
    esac
  done < "$T/calls.log" | tr '\n' ' '
}
: > "$T/calls.log"; _drive ""
got=$(_steps)
if [[ "$got" == "covers cage-env agent-env probe own-dir init launch INIT_OK=true " ]]; then
  pass "E3: covers -> cage-env -> agent-env -> probe -> own-dir -> init"
else fail "E3: order was: $got ($(cat "$T/drive.err"))"; fi
ae_line=$(grep -F 'guest-agent-env.py' "$T/calls.log" | head -1)
want='exec cage -u root -w / -- /usr/bin/env PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/python3 -I -c '
if [[ "$ae_line" == "$want"* ]]; then
  pass "E3: agent-env runs as root, environment kept, fixed PATH, cwd /, /usr/bin/python3 -I -c"
else fail "E3: agent-env argv: ${ae_line:0:200}"; fi
: > "$T/calls.log"; _drive agent-env
got=$(_steps)
if [[ "$got" == "covers cage-env agent-env INIT_OK=false " ]] && grep -q 'agent-env' "$T/drive.err"; then
  pass "E3: a failed agent-env write stops the cage before the probe and init, named"
else fail "E3: after an agent-env failure: $got ($(cat "$T/drive.err"))"; fi

echo "=== E4: agent's zshrc sources it ==="
if grep -qx '\[ -r /etc/rip-cage/agent-env \] && source /etc/rip-cage/agent-env' "${REPO_ROOT}/cage/agent/zshrc"; then
  pass "E4: cage/agent/zshrc sources /etc/rip-cage/agent-env"
else fail "E4: cage/agent/zshrc does not source /etc/rip-cage/agent-env"; fi

echo "=== test-agent-env.sh: ${FAILURES} failure(s) ==="
[ "$FAILURES" -eq 0 ]

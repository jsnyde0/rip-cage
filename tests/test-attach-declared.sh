#!/usr/bin/env bash
# tests/test-attach-declared.sh -- host-tier proof for rip-cage-sk79.5.8
# (rip-cage-sk79 D4): rc up attaches to a multiplexer that declares a user as
# that user, in its home, under a fresh environment.
#   A1 the descriptor is read as guest root, PATH-proof (/bin/cat), always
#   A2 a declared user: msb exec -t -u USER -w HOME -- /usr/bin/env -i <fresh
#      env incl TERM and LANG> /bin/sh -c HOOK rc-mux-hook SESSION
#   A3 D2's refusals host-side: agent, root, uid 0, agent's gid, a home
#      outside /home, absent from passwd -- no interactive exec runs
#   A4 no user: the hook runs as agent, as before (absolute /bin/sh)
# The live half (id -un, pwd, env | sort in a real cage) is the drive in the
# ship-record. Needs `script` for a pty; skips A2-A4 without it.
# shellcheck disable=SC2016  # single-quoted literals are deliberate
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

if ! command -v jq >/dev/null 2>&1; then echo "SKIP: jq not on PATH"; exit 0; fi
T=$(mktemp -d "${TMPDIR:-/tmp}/rc-attach-XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

# _attach USER_LINE AGENT_LINE [MUX_USER] -- run the real _up_attach_multiplexer
# under a pty against a shimmed msb; the log is $T/calls.log.
_attach() {
  jq -n --arg u "${3:-}" '{multiplexers:[{name:"m", start:"s", attach:"id -un; pwd", new_session:"n"} + (if $u == "" then {} else {user:$u} end)]}' > "$T/desc.json"
  printf '%s\n' "$1" > "$T/pw-user"; printf '%s\n' "$2" > "$T/pw-agent"
  : > "$T/calls.log"
  script -qec "bash -c '
    source \"\$1\" >/dev/null 2>&1
    LOG=\"\$2\"; D=\"\$3\"
    msb() {
      printf \"%s\n\" \"\$*\" | tr \"\\n\" \" \" >> \"\$LOG\"; printf \"\\n\" >> \"\$LOG\"
      case \"\$*\" in
        *\"/bin/cat /etc/rip-cage/boot.json\") cat \"\$D/desc.json\" ;;
        *rc-attach-user*) [ -s \"\$D/pw-user\" ] || return 2; cat \"\$D/pw-user\" \"\$D/pw-agent\"; printf \"C.UTF-8\nxterm-256color\n\" ;;
      esac
      return 0
    }
    rc_up_new_session=\"\"; rc_up_session_name=sess
    _up_attach_multiplexer cage m /p
    echo \"ATTACH_RC=\$?\" >> \"\$LOG\"
  ' _ '${REPO_ROOT}/rc' '$T/calls.log' '$T'" /dev/null >"$T/out" 2>&1
}

echo "=== A1/A2: a declared user attaches as itself, fresh environment ==="
if ! command -v script >/dev/null 2>&1 || ! script -qec true /dev/null >/dev/null 2>&1; then
  echo "SKIP: A1-A4 need util-linux script for a pty"
else
  _attach "svc:x:1001:1001::/home/svc:/bin/bash" "agent:x:1000:1000::/home/agent:/bin/zsh" svc
  if grep -qxF 'exec cage -u root -w / -- /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/cat /etc/rip-cage/boot.json ' "$T/calls.log"; then
    pass "A1: the descriptor is read as guest root, env -i, fixed PATH, /bin/cat"
  else fail "A1: descriptor read: $(grep boot.json "$T/calls.log" | head -1)"; fi
  if grep -qE '^exec cage -- cat|^exec cage -- /bin/cat' "$T/calls.log"; then fail "A1: an agent-uid descriptor read remains"
  else pass "A1: no agent-uid descriptor read"; fi
  want='exec -t cage -u svc -w /home/svc -- /usr/bin/env -i HOME=/home/svc USER=svc LOGNAME=svc SHELL=/bin/bash PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin TMPDIR=/home/svc/.rip-cage-run TERM=xterm-256color LANG=C.UTF-8 /bin/sh -c id -un; pwd rc-mux-hook sess '
  if grep -qxF "$want" "$T/calls.log" && grep -qx 'ATTACH_RC=0' "$T/calls.log"; then
    pass "A2: attach runs as svc in /home/svc under env -i with the fresh environment"
  else fail "A2: attach argv: $(grep -- '-t cage' "$T/calls.log") $(cat "$T/out")"; fi

  echo "=== A3: D2's refusals, host-side ==="
  A="agent:x:1000:1000::/home/agent:/bin/zsh"
  for case in "agent|agent:x:1000:1000::/home/agent:/bin/zsh" \
              "zero|zero:x:0:0::/home/zero:/bin/sh" \
              "root|root:x:0:0::/root:/bin/bash" \
              "same|same:x:1002:1000::/home/same:/bin/sh" \
              "rootgid|rootgid:x:1003:0::/home/rootgid:/bin/sh" \
              "deep|deep:x:1004:1004::/home/a/deep:/bin/sh" \
              "gone|"; do
    u="${case%%|*}"; pw="${case#*|}"
    _attach "$pw" "$A" "$u"
    if ! grep -q -- '^exec -t' "$T/calls.log" && grep -q 'ATTACH_RC=1' "$T/calls.log" && grep -q "user '${u}'" "$T/out"; then
      pass "A3: user ${u} refused, no attach, named"
    else fail "A3: user ${u}: $(grep -- '^exec -t\|ATTACH' "$T/calls.log") $(tr -d '\r' < "$T/out" | tail -2)"; fi
  done

  echo "=== A4: no declared user: the hook runs as agent ==="
  _attach "" "$A" ""
  if grep -qxF 'exec -t cage -- /bin/sh -c id -un; pwd rc-mux-hook sess ' "$T/calls.log" && ! grep -q rc-attach-user "$T/calls.log"; then
    pass "A4: msb exec -t cage -- /bin/sh -c HOOK, no passwd read"
  else fail "A4: $(grep -- '-t cage' "$T/calls.log")"; fi
fi

echo "=== test-attach-declared.sh: ${FAILURES} failure(s) ==="
[ "$FAILURES" -eq 0 ]

#!/usr/bin/env bash
# The status of a [[ ]] check is exactly what `check; _v=$?; verdict` captures.
# shellcheck disable=SC2319
# test-as-agent-live.sh -- the pane helper's contract, proven on the real
# runtime (rip-cage-sk79.4, root design D5).
#
# /usr/local/lib/rip-cage/as-agent is the floor's one setuid-root binary. A
# multiplexer run as a declared non-root user points its pane shell at it, and
# whoever runs it must end as agent's login shell, or nothing runs. Docker-only
# proof was review finding F8: the setuid bit has to survive docker save -> msb
# load and actually elevate on msb's rootfs, so this boots a cage under msb.
#
# Every run below is hostile on every input the helper must ignore: extra argv,
# LD_PRELOAD / PATH / HOME / LANG / TERMINFO in the environment, and fd 5 open
# on a root-only file. A1, A2 and A3i also hold a nonzero inheritable
# capability set. Callers:
#
#   A1  root            (guest root, via _msb_exec_root)
#   A2  a test user     (setpriv from root to rctester, uid 1500)
#   A3  agent           (plain msb exec, which runs as agent)
#   A3i agent           (setpriv from root to agent, keeping the inheritable set)
#   T   agent, once per TERM shape: a plain name up to 64 bytes passes, any
#       other value or none becomes xterm-256color (rip-cage-sk79.15 F4)
#   G   the test user, with agent planted in group 0 in /etc/group: the helper
#       must refuse (F2)
#   A4  the test user under setpriv --no-new-privs: the setuid bit is not
#       honoured, so the helper runs as rctester and must exit non-zero
#       WITHOUT exec'ing a shell.
#
# C1-C4 (rip-cage-sk79.20) vary the caller's working directory: the shell starts
# there when agent can enter it by its path, else in agent's home.
#   C1  root in a directory agent can enter
#   C2  the test user in an open directory under its own 0700 one (agent cannot
#       resolve the path, though /proc/self/cwd would still reach it)
#   C3  agent in a deleted directory
#   C4  agent in a directory whose path is longer than PATH_MAX
#
# A1-A3i each check, from the shell the helper exec'd (reading /proc/$$, so the
# shell's own startup files cannot mask what the helper handed over):
#   uid / gid (all four kernel slots) and the supplementary groups are agent's;
#   the inheritable, permitted, effective and ambient capability sets are empty;
#   the initial environment (/proc/$$/environ) is exactly HOME USER LOGNAME
#   SHELL PATH with agent's values plus LANG=C.UTF-8, the caller's TERM and
#   PWD naming the cwd;
#   cwd is the caller's (A3, C1) or agent's home; no fd above 2 is open;
#   the pid equals the caller's pid before the exec chain; LD_PRELOAD's library
#   is not mapped. For the non-root callers the preload's constructor must
#   never have run at all (the loader's secure mode). For a root caller glibc
#   honours LD_PRELOAD in the helper itself before main: that caller already
#   holds root, so it gains nothing, and the case reports it as INFO.
#
# Tier: NEEDS_CONTAINER. Self-skips without docker or msb, or when the base
# image carries no helper. The base defaults to rip-cage:latest;
# RC_ASAGENT_BASE_TAG points it at a scratch base built with ./rc build.
#
# SCRATCH-TAG DISCIPLINE: builds only a scratch fixture tag on top of the base,
# never rebuilds or msb-loads the base itself. One cage, destroyed on exit.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../cli/lib/msb_runtime.sh"

FAILURES=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1" >&2; FAILURES=$((FAILURES + 1)); }
info() { echo "  INFO: $1"; }
# verdict PASS_MSG FAIL_MSG: pass or fail on $_v, the status of the check just
# before it, which each call site captures first (check; _v=$?; verdict ...).
# Reading $? inside verdict would see the status of the last command
# substitution in its own arguments instead, so a check whose fail message
# ran a grep always passed (rip-cage-sk79.15).
verdict() { if [ "$_v" -eq 0 ]; then pass "$1"; else fail "$2"; fi; }

if ! command -v docker >/dev/null 2>&1 || ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: docker and msb are both required for the as-agent contract (NEEDS_CONTAINER)."
  exit 0
fi
BASE_TAG="${RC_ASAGENT_BASE_TAG:-rip-cage:latest}"
HELPER=/usr/local/lib/rip-cage/as-agent
if ! docker image inspect "$BASE_TAG" >/dev/null 2>&1; then
  echo "SKIP: no ${BASE_TAG} -- run 'rc build' first (NEEDS_CONTAINER)."
  exit 0
fi
if ! docker run --rm --entrypoint sh "$BASE_TAG" -c "test -u ${HELPER}" >/dev/null 2>&1; then
  echo "SKIP: ${BASE_TAG} carries no setuid ${HELPER} -- rebuild with 'rc build', or RC_ASAGENT_BASE_TAG=<tag> bash $0"
  exit 0
fi

WORK=$(_host_scratch_mktemp_d asagent)
FIX_TAG="rip-cage:t-asagent-$$"
LIVE_CAGE=""
cleanup() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1 && scratch_cage_deregister "$LIVE_CAGE"
  msb image remove -f "$FIX_TAG" >/dev/null 2>&1
  docker image rm -f "$FIX_TAG" >/dev/null 2>&1
  rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

# ---------------------------------------------------------------------------
# The fixture image: base + a test user, a root-only file, a preload library
# whose constructor leaves a marker, and the observer script the agent shell
# reads as its stdin.
# ---------------------------------------------------------------------------
mkdir -p "${WORK}/fix"
cat > "${WORK}/fix/rc-preload.c" <<'EOF'
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
__attribute__((constructor)) static void rc_preload_ran(void) {
  char p[96];
  snprintf(p, sizeof p, "/tmp/rc-preload-ran.%d.%d", (int)getuid(), (int)geteuid());
  int fd = open(p, O_WRONLY | O_CREAT, 0644);
  if (fd >= 0) close(fd);
}
EOF
# Run by agent's login shell on stdin. Everything is read from /proc/$$ so the
# shell's own rc files cannot hide what the helper handed over at exec.
# The fd list comes FIRST and from a builtin glob, before the shell forks
# anything: zsh holds short-lived fds of its own around every fork (a
# command substitution's pipe at fd 10+, a sync pipe at the lowest free fd),
# measured on this test's first runs. The glob's own directory fd takes the
# lowest free number, so a clean handover lists exactly 0 1 2 3; an inherited
# fd 3 would push the glob's fd to 4.
cat > "${WORK}/fix/obs.sh" <<'EOF'
echo FDS: /proc/$$/fd/*
echo "POST=$$"
grep -E '^(Uid|Gid|Groups|CapInh|CapPrm|CapEff|CapAmb):' /proc/$$/status
echo "CWD=$(readlink /proc/$$/cwd)"
tr '\0' '\n' < /proc/$$/environ | sed 's/^/ENV:/'
echo "MAPS_PRELOAD=$(grep -c rc-preload /proc/$$/maps)"
echo OBS_DONE
EOF
cat > "${WORK}/fix/Dockerfile" <<EOF
FROM debian:trixie AS preload
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev
COPY rc-preload.c /src/rc-preload.c
RUN mkdir /out && gcc -shared -fPIC -o /out/rc-preload.so /src/rc-preload.c

FROM ${BASE_TAG}
USER root
RUN useradd -m -u 1500 -s /bin/bash rctester \\
    && printf 'root only\n' > /etc/rc-test-rootonly && chmod 0600 /etc/rc-test-rootonly \\
    && install -d -o root -g root -m 0755 /usr/local/lib/rc-test '/usr/local/lib/rc-test/open dir' \\
    && install -d -o rctester -g rctester -m 0700 /srv/rc-test-closed \\
    && install -d -o rctester -g rctester -m 0755 /srv/rc-test-closed/open
COPY --chmod=0644 --from=preload /out/rc-preload.so /usr/local/lib/rc-test/rc-preload.so
COPY --chmod=0644 obs.sh /usr/local/lib/rc-test/obs.sh
USER agent
EOF
echo "=== building fixture ${FIX_TAG} on ${BASE_TAG} ==="
if ! RC_IMAGE="$FIX_TAG" "$RC" build --file "${WORK}/fix/Dockerfile" >"${WORK}/build.log" 2>&1; then
  fail "fixture build failed"; tail -20 "${WORK}/build.log" >&2; exit 1
fi

mkdir -p "${WORK}/proj"
CONF=$(cage_conf_for "${WORK}/proj" "$FIX_TAG")
LIVE_CAGE="$(basename "$WORK")-proj"
scratch_cage_register "$LIVE_CAGE"
if ! RC_CAGE_CONF="$CONF" "$RC" up "${WORK}/proj" </dev/null >"${WORK}/up.log" 2>&1; then
  fail "rc up on the fixture failed"; grep -E '^FAIL' "${WORK}/up.log" >&2 || tail -25 "${WORK}/up.log" >&2; exit 1
fi

# ---------------------------------------------------------------------------
echo "=== A0: the helper as msb booted it ==="
STAT=$(msb exec "$LIVE_CAGE" -- /usr/bin/stat -c '%U:%G %a' "$HELPER" </dev/null 2>/dev/null | tr -d '\r')
if [[ "$STAT" == "root:root 4755" ]]; then pass "helper is root:root 4755 after docker save -> msb load"
else fail "helper is '${STAT}' in the booted cage (expected root:root 4755)"; fi
AGENT_UID=$(msb exec "$LIVE_CAGE" -- /usr/bin/id -u agent </dev/null | tr -d '\r')
AGENT_GID=$(msb exec "$LIVE_CAGE" -- /usr/bin/id -g agent </dev/null | tr -d '\r')
AGENT_GROUPS=$(msb exec "$LIVE_CAGE" -- /usr/bin/id -G agent </dev/null | tr -d '\r' | tr ' ' '\n' | sort -n | tr '\n' ' ')
AGENT_HOME=$(msb exec "$LIVE_CAGE" -- /usr/bin/getent passwd agent </dev/null | tr -d '\r' | cut -d: -f6)
AGENT_SHELL=$(msb exec "$LIVE_CAGE" -- /usr/bin/getent passwd agent </dev/null | tr -d '\r' | cut -d: -f7)
info "agent: uid=${AGENT_UID} gid=${AGENT_GID} groups=${AGENT_GROUPS}home=${AGENT_HOME} shell=${AGENT_SHELL}"
[[ -n "$AGENT_UID" && -n "$AGENT_HOME" && -n "$AGENT_SHELL" ]] || { fail "could not read agent's passwd entry"; exit 1; }
# expect_env TERM PWD: the eight variables the helper hands over (rip-cage-sk79.15 F4
# widened root design D5's five by TERM and LANG, rip-cage-sk79.20 by PWD),
# sorted as check_run sorts.
expect_env() {
  printf '%s\n' "HOME=${AGENT_HOME}" "LANG=C.UTF-8" "LOGNAME=agent" \
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" "SHELL=${AGENT_SHELL}" \
    "TERM=$1" "USER=agent" "PWD=$2" | LC_ALL=C sort
}

# The hostile tail every caller uses: fd 5 on the root-only file (opened by the
# guest-root launcher before any drop), then env -i with a hostile environment
# (a foreign LANG and a TERMINFO the helper must drop, plus the TERM given as $1,
# or none), then the helper with extra argv, its stdin the observer script.
# Each link execs, so the helper inherits the launcher's pid.
hostile() {
  echo "/usr/bin/env -i LD_PRELOAD=/usr/local/lib/rc-test/rc-preload.so PATH=/tmp/evil HOME=/root LANG=de_DE.ISO-8859-1 TERMINFO=/tmp/evil ${1:-} ${HELPER} -c 'echo PWNED' --rcfile /tmp/x </usr/local/lib/rc-test/obs.sh"
}
HOSTILE=$(hostile TERM=xterm-kitty)
# A caller holding a nonzero inheritable set (F1): setpriv raises it from root's
# permitted set, and the uid change setpriv makes after it keeps it.
INH_CAPS="/usr/bin/setpriv --inh-caps=+chown,+kill"

clear_markers() { _msb_exec_root "$LIVE_CAGE" -- /bin/sh -c 'rm -f /tmp/rc-preload-ran.*' >/dev/null 2>&1; }
markers() { msb exec "$LIVE_CAGE" -- /bin/sh -c 'ls /tmp/rc-preload-ran.* 2>/dev/null' </dev/null | tr -d '\r' | tr '\n' ' '; }

# check_run <label> <output> <rc> <cwd>: the A and C assertions on one run's
# output; cwd is where the shell must start. TERM must be the valid xterm-kitty
# in $HOSTILE.
check_run() {
  local _l="$1" _o="$2" _rc="$3" _cwd="$4" _term=xterm-kitty _c
  local _pre _post _env _fds _g _t=$'\t'
  if [[ "$_rc" -eq 0 ]] && grep -qx OBS_DONE <<<"$_o"; then pass "${_l}: the helper exec'd a shell that ran the observer"
  else fail "${_l}: no shell ran (exit ${_rc}): $(head -5 <<<"$_o")"; return; fi
  ! grep -q PWNED <<<"$_o"; _v=$?; verdict "${_l}: extra argv ignored (no -c ran)" "${_l}: argv reached the shell"
  _pre=$(sed -n 's/^PRE=//p' <<<"$_o"); _post=$(sed -n 's/^POST=//p' <<<"$_o")
  [[ -n "$_pre" && "$_pre" == "$_post" ]]; _v=$?; verdict "${_l}: same pid (${_pre})" "${_l}: pid changed (${_pre} -> ${_post})"
  grep -qx "Uid:${_t}${AGENT_UID}${_t}${AGENT_UID}${_t}${AGENT_UID}${_t}${AGENT_UID}" <<<"$_o"
  _v=$?; verdict "${_l}: uid is agent's in every slot" "${_l}: uid wrong: $(grep ^Uid <<<"$_o")"
  grep -qx "Gid:${_t}${AGENT_GID}${_t}${AGENT_GID}${_t}${AGENT_GID}${_t}${AGENT_GID}" <<<"$_o"
  _v=$?; verdict "${_l}: gid is agent's in every slot" "${_l}: gid wrong: $(grep ^Gid <<<"$_o")"
  _g=$(sed -n 's/^Groups:[[:space:]]*//p' <<<"$_o" | tr '[:space:]' '\n' | grep . | sort -n | tr '\n' ' ')
  [[ "$_g" == "$AGENT_GROUPS" ]]; _v=$?; verdict "${_l}: groups are agent's (${_g% })" "${_l}: groups '${_g}' != agent's '${AGENT_GROUPS}'"
  for _c in CapInh CapPrm CapEff CapAmb; do
    grep -qx "${_c}:${_t}0000000000000000" <<<"$_o"
    _v=$?; verdict "${_l}: ${_c} is empty" "${_l}: $(grep "^${_c}:" <<<"$_o" | tr '\t' ' ') (expected 0)"
  done
  _env=$(sed -n 's/^ENV://p' <<<"$_o" | LC_ALL=C sort)
  [[ "$_env" == "$(expect_env "$_term" "$_cwd")" ]]
  _v=$?; verdict "${_l}: environment is exactly the eight variables (TERM=${_term}, LANG=C.UTF-8, PWD=${_cwd})" "${_l}: environment differs: $(tr '\n' ' ' <<<"$_env")"
  grep -qx "CWD=${_cwd}" <<<"$_o"; _v=$?; verdict "${_l}: cwd is ${_cwd}" "${_l}: $(grep ^CWD <<<"$_o") (expected ${_cwd})"
  _fds=$(sed -n 's/^FDS: //p' <<<"$_o" | tr ' ' '\n' | sed 's|.*/||' | sort -n | tr '\n' ' ')
  [[ "$_fds" == "0 1 2 3 " ]]
  _v=$?; verdict "${_l}: no fd above 2 (fd 5 closed; 3 is the glob's own)" "${_l}: open fds '${_fds}' (3 is the glob's own)"
  grep -qx "MAPS_PRELOAD=0" <<<"$_o"
  _v=$?; verdict "${_l}: LD_PRELOAD's library is not in the shell" "${_l}: the preload library is mapped in the shell"
}

# ---------------------------------------------------------------------------
echo "=== A1: root runs it ==="
clear_markers
CI=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "exec ${INH_CAPS} /usr/bin/env -i /bin/grep ^CapInh: /proc/self/status" 2>&1 | tr -d '\r')
[[ "$CI" =~ ^CapInh:[[:space:]]+0*[1-9a-f] ]]
_v=$?; verdict "callers below hold a nonzero inheritable set through env -i (${CI//[[:space:]]/ })" "could not give the caller an inheritable set: ${CI}"
OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "cd /root && echo PRE=\$\$; exec 5</etc/rc-test-rootonly; exec ${INH_CAPS} ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run A1 "$OUT" "$RCODE" "$AGENT_HOME"
info "A1: preload markers after a root caller: '$(markers)' (root already holds every privilege; secure mode is off for it)"

echo "=== A2: a test user runs it ==="
clear_markers
OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "cd /root && echo PRE=\$\$; exec 5</etc/rc-test-rootonly; exec ${INH_CAPS} --reuid rctester --regid rctester --init-groups ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run A2 "$OUT" "$RCODE" "$AGENT_HOME"
M=$(markers); [[ -z "$M" ]]; _v=$?; verdict "A2: LD_PRELOAD had no effect (its constructor never ran)" "A2: the preload ran: ${M}"

echo "=== A3: agent runs it ==="
clear_markers
OUT=$(msb exec "$LIVE_CAGE" -- /bin/bash -c "cd /usr/local/lib && echo PRE=\$\$; exec 5</dev/null; exec ${HOSTILE}" </dev/null 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run A3 "$OUT" "$RCODE" /usr/local/lib
M=$(markers); [[ -z "$M" ]]; _v=$?; verdict "A3: LD_PRELOAD had no effect (its constructor never ran)" "A3: the preload ran: ${M}"

echo "=== A3i: agent runs it holding a nonzero inheritable set (from root via setpriv) ==="
OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "cd /root && echo PRE=\$\$; exec 5</etc/rc-test-rootonly; exec ${INH_CAPS} --reuid agent --regid agent --init-groups ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run A3i "$OUT" "$RCODE" "$AGENT_HOME"

echo "=== C1: a caller in a directory agent can enter ==="
OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "cd '/usr/local/lib/rc-test/open dir' && echo PRE=\$\$; exec ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run C1 "$OUT" "$RCODE" "/usr/local/lib/rc-test/open dir"

echo "=== C2: a caller in a directory agent cannot enter by path ==="
OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "cd /srv/rc-test-closed/open && echo PRE=\$\$; exec /usr/bin/setpriv --reuid rctester --regid rctester --init-groups ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run C2 "$OUT" "$RCODE" "$AGENT_HOME"

echo "=== C3: a caller in a deleted directory ==="
OUT=$(msb exec "$LIVE_CAGE" -- /bin/bash -c "d=\$(mktemp -d) && cd \"\$d\" && rmdir \"\$d\" && echo PRE=\$\$; exec ${HOSTILE}" </dev/null 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run C3 "$OUT" "$RCODE" "$AGENT_HOME"

echo "=== C4: a caller whose directory path is longer than PATH_MAX ==="
OUT=$(msb exec "$LIVE_CAGE" -- /bin/bash -c "cd \"\$(mktemp -d)\" && n=\$(printf 'd%.0s' \$(seq 200)) && for i in \$(seq 25); do mkdir \$n && cd -P \$n || exit 9; done 2>/dev/null; echo PRE=\$\$; exec ${HOSTILE}" </dev/null 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
check_run C4 "$OUT" "$RCODE" "$AGENT_HOME"

echo "=== T: TERM passes only if it matches ^[A-Za-z0-9._+-]{1,64}\$, else xterm-256color ==="
T64=$(printf 'a%.0s' $(seq 64)); T65="${T64}a"
# term_case <label> <TERM assignment or empty> <expected TERM>; agent is the caller.
term_case() {
  local _o
  _o=$(msb exec "$LIVE_CAGE" -- /bin/bash -c "exec $(hostile "$2")" </dev/null 2>&1 | tr -d '\r')
  grep -qx "ENV:TERM=$3" <<<"$_o" && [[ "$(grep -c '^ENV:TERM=' <<<"$_o")" -eq 1 ]]
  _v=$?; verdict "$1: TERM=$3" "$1: expected TERM=$3, got '$(grep '^ENV:TERM=' <<<"$_o" | tr '\n' ' ')' $(grep -m1 '^as-agent:' <<<"$_o")"
  grep -qx "ENV:LANG=C.UTF-8" <<<"$_o" && ! grep -q '^ENV:TERMINFO=' <<<"$_o"
  _v=$?; verdict "$1: LANG=C.UTF-8, TERMINFO dropped" "$1: LANG/TERMINFO wrong: $(grep -E '^ENV:(LANG|TERMINFO)=' <<<"$_o" | tr '\n' ' ')"
}
term_case "T1 valid passes" "TERM=tmux-256color" tmux-256color
term_case "T2 64 bytes passes" "TERM=${T64}" "$T64"
term_case "T3 a slash is replaced" "TERM=../../tmp/evil" xterm-256color
term_case "T4 65 bytes is replaced" "TERM=${T65}" xterm-256color
term_case "T5 a shell metacharacter is replaced" "'TERM=xterm;id'" xterm-256color
term_case "T6 empty is replaced" "TERM=" xterm-256color
term_case "T7 unset gets the default" "" xterm-256color

echo "=== G: gid 0 in agent's group list refuses (F2) ==="
# Plant agent in group root in /etc/group, so NSS itself lists gid 0 and the
# NSS-versus-kernel group comparison alone would pass. Removed right after.
if _msb_exec_root "$LIVE_CAGE" -- /usr/sbin/usermod -aG root agent >/dev/null 2>&1 \
   && grep -qx 0 <<<"$(msb exec "$LIVE_CAGE" -- /usr/bin/id -G agent </dev/null 2>/dev/null | tr -d '\r' | tr ' ' '\n')"; then
  info "G: planted: agent is in group 0 per NSS"
  OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "exec /usr/bin/setpriv --reuid rctester --regid rctester --init-groups ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
  _msb_exec_root "$LIVE_CAGE" -- /usr/sbin/gpasswd -d agent root >/dev/null 2>&1
  [[ "$RCODE" -ne 0 ]]; _v=$?; verdict "G: exits non-zero (${RCODE})" "G: exited 0"
  ! grep -q -e OBS_DONE -e '^POST=' <<<"$OUT"; _v=$?; verdict "G: no shell was exec'd" "G: a shell ran: $(grep ^Groups <<<"$OUT")"
  grep -q '^as-agent: .*gid 0.*refusing, no shell started' <<<"$OUT"
  _v=$?; verdict "G: the helper names the gid-0 refusal: $(grep ^as-agent: <<<"$OUT")" "G: no gid-0 refusal line: $(head -3 <<<"$OUT")"
else
  fail "G: could not plant agent in group 0 (usermod -aG root agent)"
fi

echo "=== A4: the test user under NoNewPrivs (setuid bit not honoured) ==="
OUT=$(_msb_exec_root "$LIVE_CAGE" -- /bin/bash -c "exec /usr/bin/setpriv --reuid rctester --regid rctester --init-groups --no-new-privs ${HOSTILE}" 2>&1); RCODE=$?; OUT=${OUT//$'\r'/}
[[ "$RCODE" -ne 0 ]]; _v=$?; verdict "A4: exits non-zero (${RCODE})" "A4: exited 0"
! grep -q -e OBS_DONE -e '^POST=' <<<"$OUT"; _v=$?; verdict "A4: no shell was exec'd" "A4: a shell ran: ${OUT}"
grep -q '^as-agent: .*refusing, no shell started' <<<"$OUT"
_v=$?; verdict "A4: the helper names its refusal: $(grep ^as-agent: <<<"$OUT")" "A4: no refusal line: ${OUT}"

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "=== as-agent live: all cases PASS ==="; exit 0; fi
echo "=== as-agent live: ${FAILURES} FAILED ==="; exit 1

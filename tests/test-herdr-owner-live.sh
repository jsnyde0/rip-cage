#!/usr/bin/env bash
# tests/test-herdr-owner-live.sh -- the fresh-cage drive for examples/herdr-owner
# (rip-cage-sk79.6): builds base + the recipe, boots a cage from the shipped
# config template, and checks, before and after a stop and start:
#   L1 herdr runs as `owner` with CapEff/CapPrm/CapAmb 0 and NoNewPrivs 0
#   L2 every pane process is a direct child of herdr, runs as agent, NoNewPrivs 0
#      (fresh tab, split, a client-requested command, the restored panes)
#   L3 agent cannot open herdr's socket, nor read or write its state
#   L4 pi and claude reach interactive_ready in a pane
#   L5 a pane's `claude -p` makes a real API call (needs the host's CCTOK file)
#   L6 rc up on a terminal attaches as owner; the client leaves panes running
#   L7 rc test passes
#   L8 a command given to the raw API's layout.apply runs as OWNER: the reason
#      the socket is closed to agent (README "The socket"). If this turns to
#      agent on a herdr bump, revisit that choice.
#   L9 the start hook warns when the project directory is 0700 on the host
# Re-run on every herdr pin bump.
#
# Tier: NEEDS_CONTAINER (docker + msb). RC_HERDR_OWNER_BASE_TAG picks the base
# (default rip-cage:latest). Scratch tag only; one cage, destroyed at exit.
# The token is copied into a 0600 scratch file, never printed.
# shellcheck disable=SC2016  # single-quoted literals expand in the guest
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
REAL_HOME="$HOME"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1${2:+ -- $2}"; FAILURES=$((FAILURES + 1)); }

for _t in docker msb script python3; do
  command -v "$_t" >/dev/null 2>&1 || { echo "SKIP: ${_t} is required (NEEDS_CONTAINER)."; exit 0; }
done
BASE_TAG="${RC_HERDR_OWNER_BASE_TAG:-rip-cage:latest}"
if ! docker run --rm --entrypoint sh "$BASE_TAG" -c 'test -u /usr/local/lib/rip-cage/as-agent' >/dev/null 2>&1; then
  echo "SKIP: ${BASE_TAG} has no pane helper -- rc build first (NEEDS_CONTAINER)."; exit 0
fi

T=$(_host_scratch_mktemp_d rc-live-howner)
T=$(cd "$T" && pwd -P)
TAG="rip-cage-x-herdr-owner:$$"
VOLS=""
cleanup() {
  local _v
  for _v in $VOLS; do msb volume remove "$_v" >/dev/null 2>&1; done
  msb image remove -f "$TAG" >/dev/null 2>&1
  docker image rm -f "$TAG" >/dev/null 2>&1
  rm -rf "$T"
}
trap cleanup EXIT

mkdir -p "$T/img"
cp "${REPO_ROOT}"/examples/herdr-owner/* "${REPO_ROOT}/examples/herdr/scripted-attach.py" "$T/img/"
{ echo "FROM ${BASE_TAG}"; cat "${REPO_ROOT}/examples/herdr-owner/Dockerfile.snippet"; } > "$T/img/Dockerfile"
if ! RC_IMAGE="$TAG" "$RC" build --file "$T/img/Dockerfile" >"$T/build.log" 2>&1; then
  fail "build" "$(tail -5 "$T/build.log")"; exit 1
fi
export RC_IMAGE="$TAG"

export HOME="$T/home" XDG_CONFIG_HOME="$T/xdg" MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
WS="$T/ws"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$WS" "$T/herdr-state" \
  "$XDG_CONFIG_HOME/rip-cage/projects" "$XDG_CONFIG_HOME/rip-cage/secrets"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
chmod 0755 "$WS"
git -C "$WS" init -q
unset CCTOK
NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { fail "could not derive the cage name"; exit 1; }
VOLS="rc-state-${NAME} rc-history-${NAME} rc-mise-cache-${NAME}"
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#<HOST_PROJECT_KEY>#$(printf '%s' "$WS" | tr -c 'A-Za-z0-9' '-')#g" \
    -e "s#^image: rip-cage:latest#image: ${TAG}#" \
    -e "s#^mounts:#mounts:\n  - \"${T}/herdr-state:/home/owner/.config/herdr\"#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$XDG_CONFIG_HOME/rip-cage/projects/${NAME}.yaml"
TOKFILE="$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"
HAVE_TOKEN=""
if [[ -f "${REAL_HOME}/.config/rip-cage/secrets/CCTOK" ]]; then
  cp -p "${REAL_HOME}/.config/rip-cage/secrets/CCTOK" "$TOKFILE"; HAVE_TOKEN=1
else
  ( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "$TOKFILE" )
fi
scratch_cage_register "$NAME"
echo "cage=${NAME} image=${TAG}"

rexec() { timeout 90 msb exec "$NAME" -u root -w / -- /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin "$@" </dev/null; }
aexec() { timeout 90 msb exec "$NAME" -w / -- "$@" </dev/null; }
oherdr() { timeout 90 msb exec "$NAME" -u owner -w / -- /usr/local/bin/herdr-owner "$@" </dev/null; }
# jget EXPR: one value out of the JSON reply on stdin
jget() {
  python3 -I -c 'import json,sys
try:
    print(eval(sys.argv[1], {"r": json.load(sys.stdin)["result"], "len": len}))
except Exception as e:
    print("ERR", type(e).__name__)' "$1"
}
# One raw request on herdr's API socket, run in the guest.
API='import socket,sys
s=socket.socket(socket.AF_UNIX); s.settimeout(8); s.connect("/home/owner/.rip-cage-run/herdr.sock")
s.sendall((sys.argv[1]+"\n").encode()); print(s.recv(65536).decode()[:400])'
# One line for the herdr server, one per direct child: user, argv, then the
# capability sets and NoNewPrivs from /proc.
TREE='h=$(pgrep -o -u owner -x herdr) || { echo NOHERDR; exit; }
st() { awk "/^(CapPrm|CapEff|CapAmb|NoNewPrivs):/{v=v\" \"\$1\$2} END{print v}" "/proc/$1/status"; }
echo "herdr $(ps -o user= -p "$h")$(st "$h")"
for c in $(pgrep -P "$h"); do echo "pane $(ps -o user=,args= -p "$c")$(st "$c")"; done'
ZERO='CapPrm:0+ CapEff:0+ CapAmb:0+ NoNewPrivs:0$'

# check_tree LABEL MIN-PANES -- L1, L2
check_tree() {
  local _l="$1" _min="$2" _out _n _all
  _out=$(rexec /bin/sh -c "$TREE" 2>&1)
  printf '%s\n' "$_out" | sed 's/^/    /'
  if grep -qE "^herdr owner +${ZERO}" <<<"$_out"; then
    pass "${_l}: herdr runs as owner, no capabilities, NoNewPrivs 0"
  else fail "${_l}: herdr's user, capabilities or NoNewPrivs"; fi
  _n=$(grep -cE "^pane agent +-zsh +${ZERO}" <<<"$_out")
  _all=$(grep -c '^pane' <<<"$_out")
  if [[ "$_n" -ge "$_min" && "$_n" -eq "$_all" ]]; then
    pass "${_l}: all ${_n} pane shells are herdr's children and run as agent, no capabilities, NoNewPrivs 0"
  else fail "${_l}: want at least ${_min} pane shells, every one agent; ${_n} of ${_all} are"; fi
}

# check_closed LABEL -- L3
check_closed() {
  local _o
  _o=$(aexec /usr/bin/python3 -I -c "$API" '{"id":"x","method":"pane.list","params":{}}' 2>&1)
  if grep -q 'PermissionError' <<<"$_o"; then pass "$1: agent cannot connect to herdr's socket"
  else fail "$1: agent was not refused by the socket" "$_o"; fi
  _o=$(aexec /bin/sh -c 'for p in /home/owner /home/owner/.config/herdr; do ls "$p" >/dev/null 2>&1 && echo "read $p"; done; touch /home/owner/.config/herdr/x 2>/dev/null && echo wrote; echo checked' 2>&1)
  if [[ "$_o" == checked ]]; then pass "$1: agent can neither read nor write herdr's state"
  else fail "$1: agent reaches herdr's state" "$_o"; fi
}

# check_agent KIND PANE -- L4
check_agent() {
  local _o
  _o=$(oherdr agent start "$1-one" --kind "$1" --pane "$2" --timeout 60000 2>&1)
  if grep -q '"interactive_ready":true' <<<"$_o"; then pass "L4: $1 reached interactive_ready in pane $2"
  else fail "L4: $1 did not reach interactive_ready" "${_o:0:400} | $(oherdr pane read "$2" --source visible | tail -15)"; fi
}

new_pane() { oherdr tab create --workspace w1 | jget 'r["root_pane"]["pane_id"]'; }

echo "=== first boot ==="
if RC_MULTIPLEXER=herdr timeout 600 "$RC" up "$WS" </dev/null >"$T/up1.log" 2>&1; then pass "rc up created the cage"
else fail "rc up" "$(tail -15 "$T/up1.log")"; exit 1; fi
grep -iE 'herdr|WARNING' "$T/up1.log" | sed 's/^/    /'
P1=$(new_pane); P2=$(new_pane); P3=$(new_pane)
oherdr pane split "$P1" --direction right >/dev/null
oherdr pane run "$P1" 'clear; echo "ME=$(id -un) AT=$PWD S=$RC_SESSION_NAME TOK=$CLAUDE_CODE_OAUTH_TOKEN"' >/dev/null
sleep 2
SCREEN=$(oherdr pane read "$P1" --source visible | tr -d '\n')
if grep -qF 'ME=agent AT=/workspace S=default TOK=$MSB_CCTOK' <<<"$SCREEN"; then
  pass "L2: a client-requested command runs as agent, in /workspace, with the token placeholder"
else fail "L2: client-requested command" "$SCREEN"; fi
check_tree "first boot" 5
check_closed "first boot"
check_agent pi "$P2"
check_agent claude "$P3"

if [[ -n "$HAVE_TOKEN" ]]; then
  oherdr pane run "$P1" "clear; claude -p 'Reply with exactly the word: PINEAPPLE' > /tmp/howner-api.txt 2>&1" >/dev/null
  _o=""
  for _ in $(seq 1 30); do
    _o=$(aexec /bin/cat /tmp/howner-api.txt 2>/dev/null)
    grep -q PINEAPPLE <<<"$_o" && break
    sleep 2
  done
  if grep -q PINEAPPLE <<<"$_o"; then pass "L5: claude -p in a pane made a real API call"
  else fail "L5: claude -p" "${_o:0:300}"; fi
else
  echo "SKIP  L5: no host CCTOK file, so no real API call"
fi

echo "=== L6 attach ==="
# script's terminal starts at 0x0 when stdin is no terminal; herdr refuses that.
timeout 15 script -qec "stty rows 40 cols 120; '$RC' up '$WS'" /dev/null </dev/null >"$T/attach.raw" 2>&1 &
APID=$!
CLIENT=""
for _ in $(seq 1 24); do
  # The client has a terminal; the server has none (tty "?").
  CLIENT=$(rexec /bin/ps -C herdr -o user=,tty=,args= 2>/dev/null | awk '$2 != "?"')
  [[ -n "$CLIENT" ]] && break
  sleep 0.5
done
if grep -q '^owner ' <<<"$CLIENT"; then pass "L6: rc up attached a herdr client as owner (${CLIENT})"
else fail "L6: no herdr client as owner" "$(tail -c 300 "$T/attach.raw")"; fi
wait "$APID" 2>/dev/null
check_tree "after detach" 5

echo "=== L7 rc test ==="
if timeout 600 "$RC" test "$NAME" >"$T/rctest.log" 2>&1; then
  pass "L7: rc test passes ($(grep -c '^PASS.*declared-live' "$T/rctest.log") declared-user checks)"
else fail "L7: rc test" "$(grep -E '^FAIL' "$T/rctest.log" | head -8)"; fi

echo "=== stop and start ==="
timeout 120 msb stop "$NAME" >/dev/null 2>&1
if timeout 600 "$RC" up "$WS" </dev/null >"$T/up2.log" 2>&1; then pass "rc up resumed the cage"
else fail "resume" "$(tail -15 "$T/up2.log")"; fi
check_tree "restored" 5
_o=$(oherdr pane list)
if [[ "$(jget 'len(r["panes"])' <<<"$_o")" == 5 ]]; then pass "restored: all 5 panes are back"
else fail "restored: pane count" "${_o:0:600}"; fi
check_closed "restored"

echo "=== L8 the raw API spawns as owner ==="
_o=$(timeout 60 msb exec "$NAME" -u owner -w / -- /usr/bin/python3 -I -c "$API" '{"id":"x","method":"layout.apply","params":{"workspace_id":"w1","root":{"type":"pane","command":["/usr/bin/sleep","4321"]}}}' </dev/null 2>&1)
sleep 1
if [[ "$(rexec /bin/ps -C sleep -o user=,args= | awk '/sleep 4321/{print $1; exit}')" == owner ]]; then
  pass "L8: layout.apply's command runs as owner, as the README says"
else fail "L8: layout.apply's command did not run as owner: re-read the README's socket choice" "$_o"; fi

echo "=== L9 a project directory owner cannot enter ==="
# The guest keeps a mount's mode until it restarts (measured 2026-12-24).
timeout 120 msb stop "$NAME" >/dev/null 2>&1
chmod 0700 "$WS"
timeout 600 "$RC" up "$WS" </dev/null >"$T/up3.log" 2>&1; _rc=$?
echo "    rc up exit ${_rc}; panes: $(oherdr pane list | jget 'len(r["panes"])')"
if grep -q "WARNING: user 'owner' cannot enter /workspace" "$T/up3.log"; then pass "L9: rc up warns about a 0700 project directory"
else fail "L9: no warning on a 0700 project directory" "$(tail -5 "$T/up3.log")"; fi

echo ""
echo "=== test-herdr-owner-live.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

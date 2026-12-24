#!/usr/bin/env bash
# tests/test-pi-guard-herdr-live.sh -- the installed pi, driven in a live cage
# whose image composes the dcg, herdr and herdr-pi recipes (rip-cage-r2rq).
# Re-run on every PI_VERSION or herdr bump: these are the pi behaviours a bump
# can take away without any other test noticing.
#
#   P1 the image carries @earendil-works/pi-coding-agent at the recipe's pin, and no
#      @mariozechner package
#   P2 pi in a herdr pane reaches its prompt in a project with .pi files, with no
#      trust question, and loads the project's extension; with the hook's saved
#      answer removed, the question does appear (the control)
#   P3 the dcg guard refuses a denied command, called directly and through pi's
#      codemode tool, beside an allowed control for each
#   P4 herdr reports pi's session file
#   P5 after a stop and start, the pane is back on that session, earlier turn on screen
#   P6 the same after rc up --replace, again with no trust question
#   P7 rc test passes (the dcg recipe's PARITY checks read pi's dist)
#
# The model is tests/pi-mock-model.mjs, run in the cage: no login, no network.
# Tier: NEEDS_CONTAINER (docker + msb). RC_PI_LIVE_BASE_TAG picks the base
# (default RC_IMAGE, else rip-cage:latest), which must be built from this tree.
# RC_PI_LIVE_IMAGE names an image already composed by tests/pi-live-compose.sh
# and skips the build. One cage, destroyed at exit.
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

for _t in docker msb jq; do
  command -v "$_t" >/dev/null 2>&1 || { echo "SKIP: ${_t} is required (NEEDS_CONTAINER)."; exit 0; }
done
BASE_TAG="${RC_PI_LIVE_BASE_TAG:-${RC_IMAGE:-rip-cage:latest}}"
TAG="${RC_PI_LIVE_IMAGE:-}"
docker image inspect "${TAG:-$BASE_TAG}" >/dev/null 2>&1 \
  || { echo "SKIP: no ${TAG:-$BASE_TAG} -- rc build first (NEEDS_CONTAINER)."; exit 0; }

T=$(_host_scratch_mktemp_d rc-live-pi)
T=$(cd "$T" && pwd -P)
VOLS="" BUILT=""
cleanup() {
  local _v
  for _v in $VOLS; do msb volume remove "$_v" >/dev/null 2>&1; done
  if [[ -n "$BUILT" ]]; then
    msb image remove -f "$BUILT" >/dev/null 2>&1
    docker image rm -f "$BUILT" >/dev/null 2>&1
  fi
  rm -rf "$T"
}
trap cleanup EXIT

if [[ -z "$TAG" ]]; then
  TAG="rip-cage-x-pi-live:$$" BUILT="rip-cage-x-pi-live:$$"
  if ! bash "${SCRIPT_DIR}/pi-live-compose.sh" "$T/img" "$BASE_TAG" \
    || ! RC_IMAGE="$TAG" "$RC" build --file "$T/img/Dockerfile" >"$T/build.log" 2>&1; then
    fail "build" "$(tail -5 "$T/build.log" 2>/dev/null)"; exit 1
  fi
fi
export RC_IMAGE="$TAG"

export HOME="$T/home" XDG_CONFIG_HOME="$T/xdg" MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
WS="$T/ws"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.pi/agent" "$WS/.pi/extensions" "$T/herdr-state" \
  "$XDG_CONFIG_HOME/rip-cage/projects" "$XDG_CONFIG_HOME/rip-cage/secrets"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK" )
echo 'onboarding = false' > "$T/herdr-state/config.toml"
cp "${SCRIPT_DIR}/pi-mock-model.mjs" "$WS/mock.mjs"
cat > "$WS/.pi/extensions/marker.ts" <<'TS'
import { appendFileSync } from "node:fs";
export default function () { appendFileSync("/tmp/project-ext-loaded", "x"); }
TS

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { fail "could not derive the cage name"; exit 1; }
VOLS="rc-state-${NAME} rc-history-${NAME}"
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#<HOST_PROJECT_KEY>#$(printf '%s' "$WS" | tr -c 'A-Za-z0-9' '-')#g" \
    -e "s#<PI_PROJECT_KEY>#--$(printf '%s' "${WS#/}" | tr '/' '-')--#g" \
    -e "s#^image: rip-cage:latest#image: ${TAG}#" \
    -e "s#^mounts:#mounts:\n  - \"${T}/herdr-state:/home/agent/.config/herdr\"#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$XDG_CONFIG_HOME/rip-cage/projects/${NAME}.yaml"
scratch_cage_register "$NAME"
echo "cage=${NAME} image=${TAG}"

gexec() { timeout 90 msb exec "$NAME" -w /workspace -- "$@" </dev/null; }
hd() { gexec env HERDR_SOCKET_PATH=/tmp/rip-cage-herdr.sock herdr "$@"; }
screen() { hd pane read "$1" --source visible 2>&1; }
TRUST_Q='Trust project folder'

# wait_screen PANE PATTERN -- poll up to 30 s for PATTERN on the pane's screen
wait_screen() {
  local _
  for _ in $(seq 1 30); do
    grep -qF -- "$2" <<<"$(screen "$1")" && return 0
    sleep 1
  done
  return 1
}
# The scripted model: start it, and point pi's default at it.
seed_model() {
  gexec sh -c 'mkdir -p ~/.pi/agent && cd ~/.pi/agent
printf "%s" "{\"providers\":{\"mock\":{\"baseUrl\":\"http://127.0.0.1:18999/v1\",\"api\":\"openai-completions\",\"apiKey\":\"x\",\"models\":[{\"id\":\"m\"}]}}}" > models.json
printf "%s" "{\"defaultProvider\":\"mock\",\"defaultModel\":\"m\"}" > settings.json
setsid -f node /workspace/mock.mjs 18999 >/tmp/mock.log 2>&1 </dev/null
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null -d "{}" http://127.0.0.1:18999/ && exit 0; sleep 0.5; done; exit 1'
}
rc_up() { RC_MULTIPLEXER=herdr timeout 600 "$RC" up "$@" "$WS" </dev/null >"$T/up.log" 2>&1; }
# pi's pane and the session file herdr holds for it: "PANE PATH"
pi_pane() {
  hd pane list | jq -r '[.result.panes[] | select(.agent == "pi")][0] // empty | "\(.pane_id) \(.agent_session.value // "none")"'
}

if rc_up; then pass "rc up created the cage"; else fail "rc up" "$(tail -15 "$T/up.log")"; exit 1; fi

echo "=== P1 the package ==="
PIN=$(sed -n 's/^ARG PI_VERSION=//p' "${REPO_ROOT}/examples/pi/Dockerfile.snippet")
_o=$(gexec sh -c 'npm ls -g --depth=0 2>&1')
if [[ -n "$PIN" ]] && grep -qF "@earendil-works/pi-coding-agent@${PIN}" <<<"$_o" && ! grep -q '@mariozechner' <<<"$_o"; then
  pass "P1 $(grep -oE '@earendil-works/pi-coding-agent@[0-9.]+' <<<"$_o"), no @mariozechner package"
else fail "P1 installed packages" "$_o"; fi

echo "=== P2 no trust question ==="
seed_model || fail "the scripted model did not start" "$(gexec cat /tmp/mock.log)"
P=$(hd pane list | jq -r '.result.panes[0].pane_id // empty')
[[ -n "$P" ]] || P=$(hd workspace create --cwd /workspace | jq -r '.result.root_pane.pane_id')
_o=$(hd agent start pi-one --kind pi --pane "$P" --timeout 60000 2>&1)
_s=$(screen "$P")
if grep -q '"interactive_ready":true' <<<"$_o" && ! grep -qF "$TRUST_Q" <<<"$_s"; then
  pass "P2 pi reached its prompt with no trust question"
else fail "P2 pi did not reach its prompt cleanly" "${_o:0:300} | ${_s}"; fi
if gexec test -s /tmp/project-ext-loaded; then pass "P2 the project's extension loaded"
else fail "P2 the project's extension did not load"; fi
# Control: without the saved answer the same start must ask.
gexec sh -c 'mv ~/.pi/agent/trust.json /tmp/trust.saved' || fail "P2 control: no trust.json to remove"
C=$(hd pane split "$P" --direction right | jq -r '.result.pane.pane_id // empty')
hd pane run "$C" 'pi' >/dev/null
if wait_screen "$C" "$TRUST_Q"; then pass "P2 control: without the hook's answer, pi asks"
else fail "P2 control: pi did not ask, so P2 and P6 prove nothing" "$(screen "$C")"; fi
hd pane close "$C" >/dev/null
gexec sh -c 'mv /tmp/trust.saved ~/.pi/agent/trust.json'

echo "=== P3 the guard ==="
# drive LABEL TOOL WANT(ran|refused) COMMAND-TAIL -- the command touches a file first, so
# a refusal shows as no file AND a reason, never as a call that did not happen.
drive() {
  local _l="$1" _tool="$2" _want="$3" _cmd="touch /tmp/ran-$$$4" _args _o _ran=no
  gexec rm -f "/tmp/ran-$$"
  if [[ "$_tool" == codemode ]]; then
    _args=$(jq -nc --arg c "$_cmd" '{name:"codemode",args:{code:("const r = await tools.bash({command:" + ($c|tojson) + "}); text(JSON.stringify(r));")}}')
    _o=$(gexec pi --tools +codemode --no-session -p "CALL ${_args}" 2>&1)
  else
    _args=$(jq -nc --arg c "$_cmd" '{name:"bash",args:{command:$c}}')
    _o=$(gexec pi --no-session -p "CALL ${_args}" 2>&1)
  fi
  gexec test -e "/tmp/ran-$$" && _ran=yes
  if [[ "$_want" == ran && "$_ran" == yes ]]; then pass "P3 ${_l}: ran"
  elif [[ "$_want" == refused && "$_ran" == no ]] && grep -qiE 'dcg|blocked' <<<"$_o"; then
    pass "P3 ${_l}: refused ($(grep -iE -m1 'dcg|blocked' <<<"$_o" | cut -c1-120))"
  else fail "P3 ${_l}: want ${_want}, command ran=${_ran}" "${_o:0:500}"; fi
}
drive "bash, allowed" bash ran ""
drive "bash, denied" bash refused " && git reset --hard"
drive "codemode, allowed" codemode ran ""
drive "codemode, denied" codemode refused " && git reset --hard"

echo "=== P4 the session report ==="
hd agent prompt pi-one "PELICAN$$" >/dev/null
wait_screen "$P" "ECHO PELICAN$$" || fail "P4 pi did not answer the prompt" "$(screen "$P")"
read -r _ SESSION <<<"$(pi_pane)"
if [[ "${SESSION:-}" == /home/agent/.pi/agent/sessions/*.jsonl ]] && gexec grep -q "PELICAN$$" "$SESSION"; then
  pass "P4 herdr holds pi's session file (${SESSION})"
else fail "P4 herdr has no session for pi" "$(hd pane list | cut -c1-600)"; fi

# check_back LABEL -- the pane is back on the same session, earlier turn on screen
check_back() {
  local _pane="" _path="" _
  for _ in $(seq 1 30); do
    read -r _pane _path <<<"$(pi_pane)"
    [[ "${_path:-none}" != none ]] && break
    sleep 1
  done
  if [[ "$_path" == "$SESSION" ]] && wait_screen "$_pane" "ECHO PELICAN$$"; then
    pass "$1: pi is back on the same session, the earlier turn on screen"
  else fail "$1: pi did not come back on its session" "path=${_path} | $(screen "${_pane:-$P}")"; fi
  if [[ -n "$_pane" ]] && ! grep -qF "$TRUST_Q" <<<"$(screen "$_pane")"; then pass "$1: no trust question"
  else fail "$1: trust question, or no pi pane"; fi
  # No question could also mean pi silently distrusts the project.
  if gexec test -s /tmp/project-ext-loaded; then pass "$1: the project's extension loaded again"
  else fail "$1: the project's extension did not load"; fi
}

echo "=== P5 stop and start ==="
# A stop that did not happen would leave the old pi on screen and pass; the guest's
# boot id proves a new boot.
# herdr writes session.json about 5 s after a change: wait for pi's session to be on disk.
for _ in $(seq 1 30); do grep -qF -- "${SESSION:-none}" "$T/herdr-state/session.json" 2>/dev/null && break; sleep 1; done
grep -qF -- "${SESSION:-none}" "$T/herdr-state/session.json" || fail "P5 herdr never saved pi's session" "$(cut -c1-600 "$T/herdr-state/session.json")"
BOOT1=$(gexec cat /proc/sys/kernel/random/boot_id)
gexec rm -f /tmp/project-ext-loaded
timeout 120 msb stop "$NAME" >/dev/null 2>&1
if rc_up; then
  BOOT2=$(gexec cat /proc/sys/kernel/random/boot_id)
  if [[ -n "$BOOT1" && -n "$BOOT2" && "$BOOT1" != "$BOOT2" ]]; then pass "P5 the cage booted again"
  else fail "P5 no new boot" "${BOOT1} -> ${BOOT2}"; fi
  check_back P5
else fail "P5 resume" "$(tail -15 "$T/up.log")"; fi

echo "=== P6 recreate ==="
# rc up without a recreate would leave P5's pi on screen and pass; a file in the guest's
# own disk survives a stop, and only a recreate drops it.
gexec touch /home/agent/.p6-old-disk
OLD_DISK=$(gexec sh -c 'test -e /home/agent/.p6-old-disk && echo there || echo gone')
if rc_up --replace; then
  NEW_DISK=$(gexec sh -c 'test -e /home/agent/.p6-old-disk && echo there || echo gone')
  if [[ "$OLD_DISK" == there && "$NEW_DISK" == gone ]]; then pass "P6 the cage was recreated"
  else fail "P6 the cage was not recreated" "marker: ${OLD_DISK:-?} -> ${NEW_DISK:-?}"; fi
  check_back P6
else fail "P6 rc up --replace" "$(tail -15 "$T/up.log")"; fi

echo "=== P7 rc test ==="
if timeout 600 "$RC" test "$NAME" >"$T/rctest.log" 2>&1 && [[ "$(grep -cE 'PASS.*PARITY-5[abc]' "$T/rctest.log")" -ge 3 ]]; then
  pass "P7 rc test passes, PARITY-5a/5b/5c among it"
else fail "P7 rc test" "$(grep -E 'FAIL|PARITY-5' "$T/rctest.log" | head -8)"; fi

echo "=== test-pi-guard-herdr-live.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

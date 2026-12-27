#!/usr/bin/env bash
# tests/test-secret-not-in-msb-logs-live.sh -- container-tier regression for
# rip-cage-rsh9.13 item 4: a secret's real value never lands in msb's trace log
# or `msb inspect` output. rc always creates cages with --log-level trace; the
# non-possession spike grepped these once, on one msb version. Re-run this
# after every msb bump (the floor is RC_MSB_MIN_VERSION in cli/lib/msb_runtime.sh).
#
# One scratch cage from the shipped template with FAKE CCTOK and OPENROUTER
# secret files (no real credential):
#   T1  rc up exits 0
#   T2  positive control: `msb logs` returns lines (so the grep sees a log at all)
#   T3  no fake secret value in `msb logs --source system` output
#   T4  no fake secret value in `msb inspect` output
#   T5  the template's pinned violation mode reached msb (rip-cage-rsh9.11)
#   T6  the placeholder sent to an allowed but unbound host (github.com) gets
#       msb's 403, and the log names the block under block-and-log
#   T7  Claude Code starts and never asks for the metrics host (rip-cage-rsh9.6)
#
# Image: RC_IMAGE, REQUIRED to be an explicit scratch tag, never
# rip-cage:latest. Build one: RC_IMAGE=<tag> rc build --file cage/Dockerfile
#
# NEEDS_CONTAINER.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
REAL_HOME="$HOME"

FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ -- $2}"; FAILS=$((FAILS + 1)); }

# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
if [[ -z "${RC_IMAGE:-}" ]]; then
  echo "SKIP: RC_IMAGE must be set to an explicit scratch tag other than rip-cage:latest. Build one: RC_IMAGE=<tag> rc build --file cage/Dockerfile"
  exit 0
fi
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it. Build a scratch tag: RC_IMAGE=<tag> rc build --file cage/Dockerfile"
  exit 1
fi
IMAGE="$RC_IMAGE"
command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
msb image inspect "$IMAGE" --format json >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in msb's cache"; exit 0; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in docker's store (refusing to let rc up pull)"; exit 0; }
if ! ( RC_IMAGE="$IMAGE" bash -c "source '${RC}' 2>/dev/null; _image_is_current" ); then
  echo "SKIP: ${IMAGE} is not current per rc's own _image_is_current check. Rebuild: RC_IMAGE=${IMAGE} rc build --file cage/Dockerfile"
  exit 0
fi

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-seclog)
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/skills"
echo '{}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK

WS="${T}/ws"
mkdir -p "$WS"
git -C "$WS" init -q -b main

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
SECRETS="${XDG_CONFIG_HOME}/rip-cage/secrets"
CONF="${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "$SECRETS"
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$CONF"
# shellcheck disable=SC2016  # $MSB_OPENROUTER is the literal placeholder text
yq -i '.secrets.OPENROUTER.allow = ["openrouter.ai"]
       | .env.OPENROUTER_API_KEY = "$MSB_OPENROUTER"
       | .network.allow += ["openrouter.ai:tcp:443"]' "$CONF"
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${SECRETS}/CCTOK" )
( umask 077; printf 'fake-openrouter-secret-rsh913' > "${SECRETS}/OPENROUTER" )

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE}"

if "$RC" up "$WS" < /dev/null > "${T}/up.log" 2>&1; then
  pass "T1 rc up exit 0"
else
  fail "T1 rc up" "log tail: $(tail -5 "${T}/up.log" | tr '\n' ' ')"
  echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1
fi

CCTOK_VAL=$(cat "${SECRETS}/CCTOK")
OR_VAL=$(cat "${SECRETS}/OPENROUTER")

LOGS="${T}/system.log"
perl -e 'alarm shift; exec @ARGV' 60 msb logs "$NAME" --source system < /dev/null > "$LOGS" 2>&1
logs_rc=$?
if [[ $logs_rc -eq 0 && -s "$LOGS" ]]; then
  pass "T2 positive control: msb logs returned $(wc -l < "$LOGS" | tr -d ' ') lines"
else
  fail "T2 positive control" "msb logs exit ${logs_rc} or returned nothing, so T3 would pass vacuously"
fi

if grep -qF -e "$CCTOK_VAL" -e "$OR_VAL" "$LOGS"; then
  fail "T3 a fake secret value is in the msb system log" "$(grep -cF -e "$CCTOK_VAL" -e "$OR_VAL" "$LOGS") line(s)"
elif [[ $logs_rc -ne 0 || ! -s "$LOGS" ]]; then
  fail "T3 absence not proven" "msb logs exit ${logs_rc} or returned nothing"
else
  pass "T3 no fake secret value in the msb system log"
fi

INSPECT="${T}/inspect.json"
perl -e 'alarm shift; exec @ARGV' 60 msb inspect "$NAME" < /dev/null > "$INSPECT" 2>&1
insp_rc=$?
if grep -qF -e "$CCTOK_VAL" -e "$OR_VAL" "$INSPECT"; then
  fail "T4 msb inspect" "a fake secret value present"
elif [[ $insp_rc -ne 0 ]] || ! grep -qF "$NAME" "$INSPECT"; then
  fail "T4 msb inspect" "exit ${insp_rc} or output does not name the cage, so absence is not proven"
else
  pass "T4 no fake secret value in msb inspect output"
fi

va=$(perl -e 'alarm shift; exec @ARGV' 60 msb inspect "$NAME" --format json < /dev/null 2>/dev/null \
  | jq -r '[.. | objects | .violation_action? // empty] | unique | join(",") | if . == "" then "absent" else . end' 2>/dev/null)
if [[ "$va" == "block-and-log" ]]; then pass "T5 msb runs violation_action block-and-log"; else fail "T5 violation_action" "got '${va}'"; fi

# shellcheck disable=SC2016  # expanded in the guest, where it is the placeholder
_v=$(perl -e 'alarm shift; exec @ARGV' 60 msb exec "$NAME" -- sh -c 'curl -s -m 15 -H "Authorization: Bearer $CLAUDE_CODE_OAUTH_TOKEN" https://github.com/' < /dev/null 2>&1)
# The token is fake, so the call is refused; by then Claude Code has started and
# sent whatever it sends at startup.
_c=$(perl -e 'alarm shift; exec @ARGV' 90 msb exec "$NAME" -u agent -w /workspace -- claude -p hi < /dev/null 2>&1 | tail -3)
perl -e 'alarm shift; exec @ARGV' 60 msb logs "$NAME" --source system < /dev/null > "$LOGS" 2>&1
if [[ "$_v" == *secret_policy_denied* ]] && grep -q 'secret violation: placeholder detected .*action=block-and-log.*host=github.com' "$LOGS"; then
  pass "T6 placeholder toward github.com blocked (secret_policy_denied) and logged"
else
  fail "T6 placeholder toward an unbound host" "guest saw: ${_v:0:200}; violation lines: $(grep -c 'secret violation: placeholder' "$LOGS")"
fi
if ! grep -qiE '401|authenticat' <<<"$_c"; then
  fail "T7 Claude Code did not reach the API, so its startup traffic is not proven" "$_c"
elif grep -q 'domain=[^ ]*datadoghq' "$LOGS"; then
  fail "T7 Claude Code asked for the metrics host although DISABLE_TELEMETRY is set"
else
  pass "T7 Claude Code ran (fake token refused) and never asked for a datadoghq host"
fi

echo ""
if [[ "$FAILS" -eq 0 ]]; then echo "All live checks passed"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1

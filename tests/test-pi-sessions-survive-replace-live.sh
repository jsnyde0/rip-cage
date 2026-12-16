#!/usr/bin/env bash
# shellcheck disable=SC2016  # the literal $MSB_OPENROUTER placeholder is intended
# tests/test-pi-sessions-survive-replace-live.sh -- a pi conversation started in
# a cage from the shipped template survives `rc up --replace` (rip-cage-78m3).
#
# One scratch cage, the template verbatim with its placeholders filled (pi's
# <PI_PROJECT_KEY> included) plus the documented OpenRouter deltas:
#   L1 `rc up` prints no unpersisted-state warning (the image declares pi's
#      sessions dir, the template's row persists it)
#   L2 a pi conversation writes its session file to the host dir the row names
#   L3 after `rc up --replace` (a cold recreate) `pi --continue` resumes that
#      conversation: the model repeats a word only the first turn carried
#
# Needs msb, yq, a built image (RC_IMAGE, default rip-cage:latest) and an
# OpenRouter key at ${XDG_CONFIG_HOME:-~/.config}/rip-cage/secrets/OPENROUTER;
# SKIPs without one. Scratch HOME/XDG: the real ~/.pi is never written.
# Env: RC_IMAGE, RC_PI_OPENROUTER_MODEL (default openai/gpt-4o-mini).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
REAL_HOME="$HOME"
REAL_XDG="${XDG_CONFIG_HOME:-${HOME}/.config}"
IMAGE="${RC_IMAGE:-rip-cage:latest}"
OR_MODEL="${RC_PI_OPENROUTER_MODEL:-openai/gpt-4o-mini}"
WORD="PELICAN$$"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1${2:+ -- $2}"; FAILURES=$((FAILURES + 1)); }

command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "SKIP: ${IMAGE} not built — run ./rc build first"; exit 0; }
[[ -s "${REAL_XDG}/rip-cage/secrets/OPENROUTER" ]] || { echo "SKIP: no OpenRouter key at ${REAL_XDG}/rip-cage/secrets/OPENROUTER"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
T=$(_host_scratch_mktemp_d rc-pi-sess)
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.pi/agent"
echo '{"hasCompletedOnboarding": true}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK OPENROUTER CODEX OPENROUTER_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY

SECRETS="${XDG_CONFIG_HOME}/rip-cage/secrets"
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "$SECRETS"
# The template binds CCTOK; claude is not exercised, so a well-shaped fake does.
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${SECRETS}/CCTOK" )
( umask 077; cp "${REAL_XDG}/rip-cage/secrets/OPENROUTER" "${SECRETS}/OPENROUTER" )

WS="${T}/ws"
mkdir -p "$WS"
echo "# pi sessions test" > "$WS/README"
NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
KEY=$(printf '%s' "$WS" | tr -c 'A-Za-z0-9' '-')
PIKEY="--$(printf '%s' "${WS#/}" | tr '/' '-')--"
CONF="${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<HOST_PROJECT_KEY>#${KEY}#g" \
    -e "s#<PI_PROJECT_KEY>#${PIKEY}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$CONF"
yq -i '.secrets.OPENROUTER.allow = ["openrouter.ai"]
       | .secrets.OPENROUTER.substitution = {"headers": true, "header_fields": ["authorization"]}
       | .env.OPENROUTER_API_KEY = "$MSB_OPENROUTER"
       | .network.allow += ["openrouter.ai:tcp:443"]' "$CONF"

scratch_cage_register "$NAME"
gexec() { local _s="$1"; shift; msb exec "$NAME" -- timeout "$_s" "$@" </dev/null 2>&1; }

# --- L1 -----------------------------------------------------------------------
if ! "$RC" up "$WS" </dev/null >"${T}/up.log" 2>&1; then
  fail "rc up exited non-zero" "$(tail -8 "${T}/up.log" | tr '\n' ' ')"
  exit "$FAILURES"
fi
if grep -q 'keeps state at' "${T}/up.log"; then
  fail "L1 rc up warned about unpersisted state" "$(grep 'keeps state at' "${T}/up.log")"
else
  pass "L1 rc up on the template prints no unpersisted-state warning"
fi

# --- L2 -----------------------------------------------------------------------
_out=$(gexec 120 sh -c "cd /workspace && pi -p --provider openrouter --model '$OR_MODEL' 'Remember this word: ${WORD}. Reply with only OK.'")
HOSTDIR="${HOME}/.pi/agent/sessions/${PIKEY}"
_n=$(find "$HOSTDIR" -maxdepth 1 -name '*.jsonl' 2>/dev/null | wc -l)
if [[ "$_n" -ge 1 ]] && grep -qF "$WORD" "$HOSTDIR"/*.jsonl; then
  pass "L2 the pi conversation landed on the host at ${HOSTDIR} (${_n} session file(s))"
else
  fail "L2 no session file carrying the word in ${HOSTDIR}" "pi said: $(tail -3 <<<"$_out" | tr '\n' ' ')"
fi

# --- L3 -----------------------------------------------------------------------
if ! "$RC" up --replace "$WS" </dev/null >"${T}/replace.log" 2>&1; then
  fail "rc up --replace exited non-zero" "$(tail -8 "${T}/replace.log" | tr '\n' ' ')"
  exit "$FAILURES"
fi
_out=$(gexec 120 sh -c "cd /workspace && pi -c -p --provider openrouter --model '$OR_MODEL' 'Which word did I ask you to remember? Reply with only that word.'")
if grep -qF "$WORD" <<<"$_out"; then
  pass "L3 after rc up --replace, pi --continue resumed the conversation (replied ${WORD})"
else
  fail "L3 pi --continue did not recall the word after the recreate" "$(tail -3 <<<"$_out" | tr '\n' ' ')"
fi

echo "--- Results: ${FAILURES} failure(s) ---"
exit "$FAILURES"

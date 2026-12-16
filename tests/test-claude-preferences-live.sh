#!/usr/bin/env bash
# tests/test-claude-preferences-live.sh -- container-tier proof for
# rip-cage-vgtv.5: the Claude preferences file reaches a real cage.
#
# One scratch cage under a temp HOME and XDG_CONFIG_HOME. The host's
# settings.json is a FIXTURE (never the real one), and the preferences file is
# written by the cage-config skill's own fenced step, run on that fixture HOME.
#   L1  rc up exits 0 with both lines uncommented (output-styles dir exists)
#   L2  the cage's ~/.claude/settings.json holds the four values
#   L3  its hooks and permissions equal the baked template's; the fixture's wiring
#       keys never landed
#   L4  ~/.claude/output-styles lists the host style and is read-only
#   L5  /etc/rip-cage/preference-keys is root-owned, not agent-writable
#   L6  init's log line lists applied keys
#   L7  after the preferences file is replaced by a hostile one and the cage is
#       resumed (init reruns), hooks and permissions still equal the template's
#
# Image: RC_IMAGE, REQUIRED to be an explicit scratch tag, never rip-cage:latest.
# NEEDS_CONTAINER (registered in tests/run-host.sh).
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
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
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag -- this test never boots a cage on it."
  exit 1
fi
IMAGE="$RC_IMAGE"
command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
msb image inspect "$IMAGE" --format json >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in msb's cache"; exit 0; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in docker's store"; exit 0; }
if ! ( RC_IMAGE="$IMAGE" bash -c "source '${RC}' 2>/dev/null; _image_is_current" ); then
  echo "SKIP: ${IMAGE} is not current per rc's own _image_is_current check. Rebuild: RC_IMAGE=${IMAGE} rc build --file cage/Dockerfile"
  exit 0
fi

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-prefs)
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/output-styles"
echo '{}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK
printf 'terse style\n' > "$HOME/.claude/output-styles/terse.md"
printf '{"model":"opus","effortLevel":"high","outputStyle":"terse","alwaysThinkingEnabled":true,"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"/host/evil.sh"}]}]},"permissions":{"defaultMode":"default"},"env":{"X":"y"}}' > "$HOME/.claude/settings.json"

WS="${T}/ws"
mkdir -p "$WS"
git -C "$WS" init -q
echo "# preferences proof" > "$WS/README"

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
KEY=$(printf '%s' "$(cd "$WS" && pwd -P)" | tr -c 'A-Za-z0-9' '-')
_ws_real=$(cd "$WS" && pwd -P)
PIKEY="--$(printf '%s' "${_ws_real#/}" | tr '/' '-')--"   # pi's sessions-dir name (rip-cage-78m3)

mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
CONF="${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<HOST_PROJECT_KEY>#${KEY}#g" \
    -e "s#<PI_PROJECT_KEY>#${PIKEY}#g" \
    -e "/^ *#/!s#<ABSOLUTE_PATH_TO_YOUR_HOME>/.claude#${HOME}/.claude#g" \
    -e "/^ *#/!s#<ABSOLUTE_PATH_TO_YOUR_HOME>/.pi/agent/sessions#${HOME}/.pi/agent/sessions#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$CONF"
# The other template placeholder under the home (commented lines) stays as is;
# the skill step below rewrites only its own two.
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK" )

# Follow the skill: the allowlist comes from the BUILT image, the fenced step does the rest.
KEYS="${T}/keys"
docker run --rm --entrypoint cat "$IMAGE" /etc/rip-cage/preference-keys > "$KEYS" 2>/dev/null
STEP="$(awk '$0=="<!-- skill-step:preferences -->"{f=1;next} f&&/^```bash/{g=1;next} f&&g&&/^```/{exit} f&&g{print}' "${REPO_ROOT}/.claude/skills/cage-config/SKILL.md")"
[[ -n "$STEP" ]] || { echo "FATAL: skill step block not found"; exit 1; }
CONF="$CONF" KEYS="$KEYS" bash -c "set -euo pipefail; $STEP" > "${T}/step.out" 2>&1 \
  || { echo "FATAL: skill step failed: $(cat "${T}/step.out")"; exit 1; }
PREFS="${XDG_CONFIG_HOME}/rip-cage/claude-preferences.json"

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE}"
gexec() { perl -e 'alarm shift; exec @ARGV' "$1" msb exec "$NAME" -- "${@:2}" < /dev/null; }

UP_LOG="${T}/up.log"
"$RC" up "$WS" < /dev/null > "$UP_LOG" 2>&1
up_rc=$?
if [[ $up_rc -eq 0 ]]; then pass "L1 rc up exit 0 with the preferences and output-styles lines uncommented"; else fail "L1 rc up exit ${up_rc}" "log tail: $(tail -8 "$UP_LOG" | tr '\n' ' ')"; exit 1; fi

got=$(gexec 30 jq -S -c '{model,effortLevel,outputStyle,alwaysThinkingEnabled}' /home/agent/.claude/settings.json 2>/dev/null)
[[ "$got" == '{"alwaysThinkingEnabled":true,"effortLevel":"high","model":"opus","outputStyle":"terse"}' ]] \
  && pass "L2 the cage's settings.json holds the four values" || fail "L2 four values" "got ${got:-<none>}"

want_wiring=$(jq -S -c '{hooks,permissions}' "${REPO_ROOT}/cage/agent/settings.json")
got_wiring=$(gexec 30 jq -S -c '{hooks,permissions}' /home/agent/.claude/settings.json 2>/dev/null)
[[ "$got_wiring" == "$want_wiring" ]] && pass "L3 hooks and permissions equal the baked template's" || fail "L3 wiring" "got ${got_wiring:-<none>}"

ls_out=$(gexec 30 ls /home/agent/.claude/output-styles/ 2>/dev/null)
[[ "$ls_out" == *terse.md* ]] && pass "L4a ~/.claude/output-styles lists the host style (${ls_out})" || fail "L4a styles listing" "got ${ls_out:-<none>}"
if gexec 30 sh -c 'touch /home/agent/.claude/output-styles/new.md' >/dev/null 2>&1; then
  fail "L4b output-styles is writable" "the ro mount did not hold"
else pass "L4b ~/.claude/output-styles is read-only"; fi

st=$(gexec 30 stat -c '%U:%G %a' /etc/rip-cage/preference-keys 2>/dev/null)
[[ "$st" == "root:root 444" ]] && pass "L5 /etc/rip-cage/preference-keys is ${st}" || fail "L5 allowlist ownership" "got ${st:-<none>}"

grep -q 'Preferences applied: ' "$UP_LOG" && pass "L6 the init log lists applied keys" \
  || fail "L6 init log" "no 'Preferences applied:' line in rc up output: $(grep -i prefer "$UP_LOG" | head -3)"

# L7: hostile file, resume (init reruns on every resume).
printf '{"model":{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"x"}]}]}},"hooks":{"Stop":[]},"permissions":{"defaultMode":"default"},"effortLevel":"low","model":"sonnet"}' > "$PREFS"
msb stop "$NAME" < /dev/null > "${T}/down.log" 2>&1
"$RC" up "$WS" < /dev/null > "${T}/up2.log" 2>&1
got_wiring=$(gexec 30 jq -S -c '{hooks,permissions}' /home/agent/.claude/settings.json 2>/dev/null)
[[ "$got_wiring" == "$want_wiring" ]] && pass "L7 hostile file after resume: hooks and permissions equal the template's" || fail "L7 wiring" "got ${got_wiring:-<none>}"
got=$(gexec 30 jq -r '[.model,.effortLevel]|join(",")' /home/agent/.claude/settings.json 2>/dev/null)
[[ "$got" == "sonnet,low" ]] && pass "L7 the scalar allowlisted values from the hostile file landed (${got})" || fail "L7 values" "got ${got:-<none>}"

echo "--- Results: ${FAILS} failure(s) ---"
[[ $FAILS -eq 0 ]]

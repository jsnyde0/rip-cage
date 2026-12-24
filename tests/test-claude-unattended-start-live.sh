#!/usr/bin/env bash
# tests/test-claude-unattended-start-live.sh -- container-tier proof that
# claude clears the bypass-permissions accept dialog on every cold boot of a
# template-shaped cage (rip-cage-jimf), and that init leaves the auto-mode
# nudge and the /workspace trust dialog open. Since rip-cage-n7kw.5 those two
# are the claude recipe's session wrapper's to answer (see
# tests/test-claude-recipe-dialogs-live.sh), so claude-real launched past the
# wrapper stops at the trust dialog. Since rip-cage-n7kw.11.2 the default image
# carries the claude recipe, wrapper included. Each check tests ONE dialog: the bypass-accept legs run in a
# guest config dir the test itself pre-answers for trust and nudge, so the
# accept dialog is reachable whatever order claude shows its dialogs in.
#
# One scratch cage from the shipped template (which mounts no host
# ~/.claude.json, rip-cage-p4ss.8), under a temp HOME holding a fixture
# .claude.json that the cage must never see. Claude runs from init's
# synthesized seed. tests/fixtures/claude-pty-probe.py spawns a
# bare `claude` in a pseudo-terminal inside the guest, answers nothing, and
# prints what rendered. Two boots (create, then stop + resume):
#   U1/U6  rc up exit 0
#   U2/U7  positive sentinel: the probe captured claude's own screen
#   U3/U8  in the pre-answered config dir (init's .claude.json + both answers,
#          the cage's settings.json): no bypass-permissions accept dialog
#   U4/U9  mechanism leg: in the guest CLAUDE_CONFIG_DIR is /home/agent/.claude
#          (image ENV) and /home/agent/.claude/.claude.json is init's copy of
#          the seed, carrying NO hasSeenAutoDefaultNudge (the recipe's to answer,
#          rip-cage-n7kw.5)
#   U5/U10 in that same dir, the prompt rendered (the bypass-permissions status line)
#   U11    the host ~/.claude.json fixture is absent in the guest (floor row)
#   U12    control: the pre-answered dir minus skipDangerousModePermissionPrompt
#          DOES show the accept dialog -- proves U3/U8 can catch it
#   U13    control through the image ENV, no pre-answer: claude-real, launched
#          past the recipe's wrapper, DOES stop at the workspace-trust dialog
#          (init's file is first checked to lack the key) -- the answer is the
#          recipe's, not init's
#   U14    third boot (stop + resume): init's rewritten ~/.claude/.claude.json
#          carries neither dialog answer
#
# The CCTOK secret is a fake of the setup-token shape; nothing here reaches the
# API. The auto-mode nudge renders only under a real login (measured
# 2026-09-29), so this test never checks its screen; it is pre-answered in the
# U3-U5/U12 dir and its init-side absence is the U4/U9 mechanism leg. The
# recipe's own nudge check lives in tests/test-claude-recipe-dialogs-live.sh.
# Probe transcripts land in $RC_JIMF_LOG_DIR (default: the temp dir, removed at
# exit) for the ship-record.
#
# Image: RC_IMAGE, REQUIRED to be an explicit scratch tag, never
# rip-cage:latest (same guards as tests/test-init-mount-guard-live.sh).
# Build one: RC_IMAGE=<tag> rc build --file cage/Dockerfile
#
# NEEDS_CONTAINER (registered in tests/run-host.sh).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
PROBE="${SCRIPT_DIR}/fixtures/claude-pty-probe.py"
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
# rip-cage-b8kd.44: every spelling of the production tag, not just the literal.
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it. Build a scratch tag: RC_IMAGE=<tag> rc build --file cage/Dockerfile"
  exit 1
fi
IMAGE="$RC_IMAGE"
command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
msb image inspect "$IMAGE" --format json >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in msb's cache"; exit 0; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in docker's store (refusing to let rc up pull)"; exit 0; }
if ! ( RC_IMAGE="$IMAGE" bash -c "source '${RC}' 2>/dev/null; _image_is_current" ); then
  echo "SKIP: ${IMAGE} is not current per rc's own _image_is_current check -- rc up would pull/tag/load onto it. Rebuild: RC_IMAGE=${IMAGE} rc build --file cage/Dockerfile"
  exit 0
fi

# The short scratch root (symlink-resolved: msb does not follow a host-side
# symlink in a mount source), so the cage name is "rc-live-jimf.XXXXXX-<subdir>",
# a shape the scratch-cage registry persists and sweeps (rip-cage-znws).
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-jimf)
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
LOG_DIR="${RC_JIMF_LOG_DIR:-$T}"
mkdir -p "$LOG_DIR"

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/skills"
# A host file the cage must never see (marker key planted for U11).
echo '{"hasCompletedOnboarding_hostfixture": true, "theme": "dark", "projects": {"/workspace": {"hasTrustDialogAccepted": true}}}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK

WS="${T}/ws"
mkdir -p "$WS"
git -C "$WS" init -q
echo "# unattended claude start proof" > "$WS/README"

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }

mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
CONF="${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$CONF"
if grep -qF '.claude.json' <<<"$(grep -v '^[[:space:]]*#' "$CONF")"; then
  echo "FATAL: the template mounts ~/.claude.json again; this test's premise (rip-cage-p4ss.8) moved"
  exit 1
fi
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK" )

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE} logs=${LOG_DIR}"

gexec() {
  local _secs="$1"; shift
  perl -e 'alarm shift; exec @ARGV' "$_secs" msb exec "$NAME" -- "$@" < /dev/null
}

# prep_answered_dir <guest-dir> <jq filter on the cage's settings.json>
# A guest config dir holding the cage's settings.json (through the filter) and
# init's .claude.json plus BOTH dialog answers, so only the bypass-accept dialog
# can still stop claude there. Rebuilt per call (the rootfs overlay is ephemeral).
prep_answered_dir() {
  # shellcheck disable=SC2016  # $1/$2 expand in the guest sh
  gexec 30 sh -c 'mkdir -p "$1" && jq "$2" /home/agent/.claude/settings.json > "$1/settings.json" && jq ".hasSeenAutoDefaultNudge = true | .projects[\"/workspace\"].hasTrustDialogAccepted = true" /home/agent/.claude/.claude.json > "$1/.claude.json" && test -s "$1/.claude.json" && test -s "$1/settings.json"' _ "$1" "$2" >/dev/null 2>&1
}
# probe_in <guest-dir>: the pty probe with CLAUDE_CONFIG_DIR=<guest-dir>
probe_in() {
  # shellcheck disable=SC2016  # $1/$2 expand in the guest sh
  gexec 60 sh -c 'CLAUDE_CONFIG_DIR="$1" exec python3 -c "$2" 25 /workspace' _ "$1" "$(cat "$PROBE")"
}

# probe_boot <label> <n-up> <n-sentinel> <n-accept> <n-nudge> <n-prompt> <up-log>
probe_boot() {
  local _label="$1" _up="$2" _sen="$3" _acc="$4" _nud="$5" _pr="$6" _uplog="$7" _rc
  _rc=$(cat "${_uplog}.rc")
  if [[ "$_rc" -eq 0 ]]; then pass "${_up} ${_label}: rc up (init included) exit 0"; else fail "${_up} ${_label}: rc up exit ${_rc}" "log tail: $(tail -5 "$_uplog" | tr '\n' ' ')"; return; fi
  local _out="${LOG_DIR}/probe-${_label}.txt"
  # The probe runs in a guest dir the test pre-answers (trust + nudge), so the
  # bypass-accept dialog is reachable in either dialog order.
  prep_answered_dir /tmp/jimf-ok '.' || { fail "${_sen} ${_label}: could not prepare the pre-answered config dir"; return; }
  probe_in /tmp/jimf-ok > "$_out" 2>&1
  # Positive sentinel first: every absence below is only meaningful if the
  # probe captured claude's own screen.
  if grep -qE "Claude Code|Bypass Permissions mode|bypass permissions on" "$_out"; then pass "${_sen} ${_label}: probe captured claude's screen ($(wc -c < "$_out" | tr -d ' ') bytes)"; else fail "${_sen} ${_label}: probe captured no claude output" "$(head -c 300 "$_out" | tr '\n' ' ')"; return; fi
  if grep -qF "Yes, I accept" "$_out"; then fail "${_acc} ${_label}: bypass-permissions accept dialog appeared" "$_out"; else pass "${_acc} ${_label}: no bypass-permissions accept dialog"; fi
  local _cd _nf
  _cd=$(gexec 30 printenv CLAUDE_CONFIG_DIR 2>/dev/null | tr -d '\r\n')
  _nf=$(gexec 30 jq -r ".hasSeenAutoDefaultNudge // \"absent\"" /home/agent/.claude/.claude.json 2>/dev/null | tr -d "\r\n")
  if [[ "$_cd" == "/home/agent/.claude" && "$_nf" == "absent" ]]; then
    pass "${_nud}m ${_label}: mechanism -- CLAUDE_CONFIG_DIR=${_cd}, init's ~/.claude/.claude.json carries no hasSeenAutoDefaultNudge (the recipe answers it)"
  else
    fail "${_nud}m ${_label}: mechanism leg" "CLAUDE_CONFIG_DIR='${_cd}' hasSeenAutoDefaultNudge='${_nf}'"
  fi
  if grep -qiE "bypass permissions on" "$_out"; then pass "${_pr} ${_label}: prompt rendered (bypass permissions on)"; else fail "${_pr} ${_label}: prompt status line not seen" "$_out"; fi
}

# --- boot 1: create -------------------------------------------------------
"$RC" up "$WS" < /dev/null > "${LOG_DIR}/up-create.log" 2>&1; echo $? > "${LOG_DIR}/up-create.log.rc"
probe_boot create U1 U2 U3 U4 U5 "${LOG_DIR}/up-create.log"

# --- boot 2: stop, then resume (a fresh kernel boot under msb) ------------
perl -e 'alarm shift; exec @ARGV' 120 msb stop "$NAME" > "${LOG_DIR}/stop.log" 2>&1
"$RC" up "$WS" < /dev/null > "${LOG_DIR}/up-resume.log" 2>&1; echo $? > "${LOG_DIR}/up-resume.log.rc"
probe_boot resume U6 U7 U8 U9 U10 "${LOG_DIR}/up-resume.log"

# --- U11: the floor row (ADR-027 D5): the host ~/.claude.json never reaches the guest
# Probes by existence and by content: the fixture's marker key must be nowhere
# under /home/agent.
if gexec 30 sh -c 'test ! -e /home/agent/.claude.json && ! grep -rqs hasCompletedOnboarding_hostfixture /home/agent'; then
  pass "U11 host ~/.claude.json is absent in the guest"
else
  fail "U11 host ~/.claude.json (or its marker) is visible in the guest"
fi

# --- U12: control -- the probe catches the dialog when the key is absent ---
# A second claude config dir in the guest: the cage's own settings.json with
# the key deleted, and the guest's .claude.json. (--settings '{"...": false}'
# does not override a true from settings.json, measured 2026-09-29.)
CTRL="${LOG_DIR}/probe-control.txt"
# Trust and nudge are pre-answered here too, so the accept dialog is the only
# one that can show -- whichever order claude would show them in.
if ! prep_answered_dir /tmp/jimf-ctrl 'del(.skipDangerousModePermissionPrompt)'; then
  fail "U12 control: could not prepare the control config dir"
else
  probe_in /tmp/jimf-ctrl > "$CTRL" 2>&1
fi
if grep -qF "Yes, I accept" "$CTRL" 2>/dev/null; then
  pass "U12 control: with skipDangerousModePermissionPrompt absent, the accept dialog appears"
else
  fail "U12 control: the probe did not catch the accept dialog with the key absent -- U3/U8 prove nothing" "$CTRL"
fi

# --- U13: control -- past the recipe's wrapper, the trust dialog shows ------
# init's ~/.claude/.claude.json no longer carries the /workspace answer
# (rip-cage-n7kw.5). claude-real with the inherited env, no launch wrapper, must
# therefore render the workspace-trust dialog: proves the probe catches it, and
# that claude reads $CLAUDE_CONFIG_DIR/.claude.json (the file init wrote). The
# pre-check makes the absence real before the screen is read. The probe execs
# `claude` from PATH, so a guest dir holding a `claude` link to claude-real goes
# first (rip-cage-n7kw.11.2: the default image routes `claude` through the
# wrapper, which answers the dialog).
CTRL2="${LOG_DIR}/probe-control-trust.txt"
_u13_pre=$(gexec 30 jq -r '(.projects // {}) | has("/workspace")' /home/agent/.claude/.claude.json 2>/dev/null | tr -d '\r\n')
if [[ "$_u13_pre" != "false" ]]; then
  fail "U13 control: init's ~/.claude/.claude.json already names /workspace" "has=${_u13_pre:-<none>}"
else
  # shellcheck disable=SC2016  # $1 expands in the guest sh
  gexec 60 sh -c 'mkdir -p /tmp/rc-u13-bin && ln -sf /usr/local/lib/rip-cage/bin/claude-real /tmp/rc-u13-bin/claude && PATH=/tmp/rc-u13-bin:$PATH python3 -c "$1" 25 /workspace' _ "$(cat "$PROBE")" > "$CTRL2" 2>&1
  if ! grep -qE "Claude Code|trust this folder|Quick safety check|bypass permissions on" "$CTRL2"; then
    fail "U13 control: probe captured no claude screen (no positive sentinel)" "$(head -c 200 "$CTRL2" | tr '\n' ' ')"
  elif grep -qiE "trust this folder|Quick safety check|trust the files" "$CTRL2"; then
    pass "U13 control: claude-real past the wrapper renders the workspace-trust dialog -- the answer is the recipe's"
  else
    fail "U13 control: no workspace-trust dialog from claude-real with no /workspace answer" "$CTRL2"
  fi
fi

# --- U14: boot 3 -- init's rewrite carries neither answer ------------------
perl -e 'alarm shift; exec @ARGV' 120 msb stop "$NAME" > "${LOG_DIR}/stop-notrust.log" 2>&1
"$RC" up "$WS" < /dev/null > "${LOG_DIR}/up-notrust.log" 2>&1; _u14_rc=$?
if [[ "$_u14_rc" -ne 0 ]]; then
  fail "U14 resume: rc up exit ${_u14_rc}" "log tail: $(tail -5 "${LOG_DIR}/up-notrust.log" | tr '\n' ' ')"
else
  _u14_seed=$(gexec 30 jq -c '(.projects // {}) | has("/workspace")' /home/agent/.claude/.claude.json.seed 2>/dev/null | tr -d '\r\n')
  _u14_cj=$(gexec 30 jq -c '[.hasSeenAutoDefaultNudge, (.projects // {})["/workspace"]] | map(. == null) | all' /home/agent/.claude/.claude.json 2>/dev/null | tr -d '\r\n')
  _u14_wrote=no
  grep -qF "Wrote ~/.claude/.claude.json from the seed (" "${LOG_DIR}/up-notrust.log" && _u14_wrote=yes
  if [[ "$_u14_seed" == "false" && "$_u14_cj" == "true" && "$_u14_wrote" == "yes" ]]; then
    pass "U14 resume: the seed has no /workspace key; this boot's init rewrote ~/.claude/.claude.json with neither dialog answer"
  else
    fail "U14 resume: init's rewrite" "seed has /workspace='${_u14_seed}' file-answer-free='${_u14_cj}' rewritten-this-boot='${_u14_wrote}'"
  fi
fi

echo ""
if [[ $FAILS -eq 0 ]]; then echo "ALL LIVE CHECKS PASSED"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"
exit 1

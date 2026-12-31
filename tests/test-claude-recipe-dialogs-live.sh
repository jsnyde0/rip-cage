#!/usr/bin/env bash
# tests/test-claude-recipe-dialogs-live.sh -- container-tier proof that the claude
# RECIPE's session wrapper answers Claude's two startup dialogs (the auto-mode
# nudge and the /workspace trust dialog) in its session dirs (rip-cage-n7kw.5, folds
# rip-cage-x2p1.11; ADR-027 D3 "Evolved in place 2026-12-09"). The recipe's init
# hook answers them for a launch past the wrapper (rip-cage-ps30), proved in
# tests/test-claude-unattended-start-live.sh.
#
# Needs a RUNNING cage booted from an image built with `./rc build` and composed
# with examples/claude (its Dockerfile.snippet + boot-fragment, so `claude` on
# PATH runs the session wrapper). Named by an explicit pin; never auto-picked:
#   RC_TEST_CONTAINER=<cage> bash tests/test-claude-recipe-dialogs-live.sh
# Unset -> SKIP. The pin must be a rip-cage cage (cage_require_pinned).
#
# It uses three scratch session dirs under the guest's ~/.claude-sessions
# (n7kw5-fresh, n7kw5-old, n7kw5-ctl) and removes them on exit; it touches nothing else.
# tests/fixtures/claude-pty-probe.py drives a bare `claude` in a pty, answers
# nothing, and prints what rendered. Cases:
#   R0  positive sentinel: the recipe's wrapper is baked and wired as claude's launch
#   R1  fresh session dir (RC_SESSION_NAME=n7kw5-fresh): the probe captured
#       claude's screen, no trust dialog, no auto-mode nudge; the session file
#       carries both answers (mechanism leg)
#   R2  a session dir that lacks both answers (built by the wrapper, then the
#       two answers stripped by this test; it stands in for a dir whose file never
#       got them; init does not touch session dirs): same probe, neither dialog;
#       the file is retrofitted
#   R3  control: a stripped copy of that dir, with the wrapper bypassed (claude-real on
#       PATH), DOES render the trust dialog -- proves R1/R2 can catch it
# LIMIT (measured 2026-09-29): the auto-mode nudge renders only under a real
# login. The test asks `claude auth status` whether the cage is logged in and says
# so in the nudge pass line ("screen-verified" vs "mechanism only"); a placeholder
# token cannot be told from a real one inside the guest, so "logged in" is what
# claude reports, not proof of a valid credential. The mechanism legs and R3 bite
# either way.
#
# NEEDS_CONTAINER (registered in tests/run-host.sh).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROBE="${SCRIPT_DIR}/fixtures/claude-pty-probe.py"
# shellcheck source=tests/_cage-lookup-lib.sh
source "${SCRIPT_DIR}/_cage-lookup-lib.sh"

FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ -- $2}"; FAILS=$((FAILS + 1)); }

CAGE="${RC_TEST_CONTAINER:-}"
if [[ -z "$CAGE" ]]; then
  echo "SKIP: no cage pinned; set RC_TEST_CONTAINER=<name> (a running cage whose image composes examples/claude). Suites never auto-pick a running sandbox (rip-cage-n7kw.14)"
  exit 0
fi
command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
cage_require_pinned "$CAGE" || exit 1
[[ -f "$PROBE" ]] || { echo "FAIL: probe fixture missing: $PROBE"; exit 1; }

gexec() { local _s="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$_s" msb exec "$CAGE" -- "$@" < /dev/null; }
probe() { # probe <out-file> <env-prefix words for sh -c>
  local _out="$1" _pre="$2"
  # shellcheck disable=SC2016  # $1 expands in the guest sh
  gexec 60 sh -c "${_pre} exec python3 -c \"\$1\" 25 /workspace" _ "$(cat "$PROBE")" > "$_out" 2>&1
}

if ! gexec 30 true >/dev/null 2>&1; then
  echo "SKIP: cage ${CAGE} is not running (msb exec -- true failed)"; exit 0
fi

LOG_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-n7kw5-live-XXXXXX")
S=/home/agent/.claude-sessions
cleanup() { gexec 30 sh -c "rm -rf ${S}/n7kw5-fresh ${S}/n7kw5-old ${S}/n7kw5-ctl /tmp/n7kw5-bin" >/dev/null 2>&1; rm -rf "$LOG_DIR"; }
trap cleanup EXIT
cleanup_guest="rm -rf ${S}/n7kw5-fresh ${S}/n7kw5-old ${S}/n7kw5-ctl /tmp/n7kw5-bin"
gexec 30 sh -c "$cleanup_guest" >/dev/null 2>&1

SCREEN_RE="Claude Code|trust this folder|Quick safety check|bypass permissions on"
TRUST_RE="trust this folder|Quick safety check|trust the files"
NUDGE_RE="auto mode your default"
both_answers='(.hasSeenAutoDefaultNudge == true) and (.projects["/workspace"].hasTrustDialogAccepted == true)'

# R0 -- the recipe is composed
if gexec 30 sh -c 'test -x /usr/local/lib/rip-cage/claude-session-wrapper.sh && jq -e ".tools[] | select(.name==\"claude\" and (.launch|test(\"claude-session-wrapper\")))" /etc/rip-cage/boot.json >/dev/null'; then
  pass "R0 the claude recipe is composed (wrapper baked, wired as claude's launch)"
else
  echo "SKIP: cage ${CAGE}'s image does not compose examples/claude (no wrapper / no tools[].launch); rebuild per tests/test-claude-recipe-dialogs-live.sh header"
  exit 0
fi

# Does claude report a login? (decides how strong the nudge pass line may be)
_auth_json=$(gexec 60 claude auth status 2>/dev/null)
if printf '%s' "$_auth_json" | jq -e '.loggedIn == true' >/dev/null 2>&1; then
  NUDGE_NOTE="screen-verified (claude auth status: logged in)"
else
  NUDGE_NOTE="mechanism only (no real login: claude auth status does not report loggedIn)"
fi
echo "auth: ${NUDGE_NOTE}"

# check_screen <label> <out> -- sentinel first, then the two absences
check_screen() {
  local _l="$1" _o="$2"
  if ! grep -qE "$SCREEN_RE" "$_o"; then
    fail "${_l}: probe captured no claude screen (no positive sentinel)" "$(head -c 300 "$_o" | tr '\n' ' ')"; return 1
  fi
  if grep -qiE "$TRUST_RE" "$_o"; then fail "${_l}: workspace-trust dialog appeared" "$_o"; else pass "${_l}: no workspace-trust dialog"; fi
  if grep -qiE "$NUDGE_RE" "$_o"; then fail "${_l}: auto-mode nudge appeared" "$_o"; else pass "${_l}: no auto-mode-default nudge, ${NUDGE_NOTE}"; fi
}

# R1 -- fresh session dir
probe "${LOG_DIR}/r1.txt" "RC_SESSION_NAME=n7kw5-fresh"
check_screen "R1 fresh session dir" "${LOG_DIR}/r1.txt"
if gexec 30 jq -e "$both_answers" "${S}/n7kw5-fresh/.claude.json" >/dev/null 2>&1; then
  pass "R1m fresh session .claude.json carries both answers"
else
  fail "R1m fresh session .claude.json lacks an answer"
fi

# R2 -- a pre-change session dir: built by the wrapper, answers stripped
if gexec 60 sh -c "RC_SESSION_NAME=n7kw5-old claude --version >/dev/null 2>&1; f=${S}/n7kw5-old/.claude.json; test -s \$f && jq 'del(.hasSeenAutoDefaultNudge) | del(.projects[\"/workspace\"])' \$f > \$f.tmp && cp \$f.tmp \$f && rm -f \$f.tmp && jq -e '(.hasSeenAutoDefaultNudge == null) and ((.projects // {})[\"/workspace\"] == null)' \$f >/dev/null"; then
  pass "R2 setup: a pre-change session dir with neither answer exists"
  probe "${LOG_DIR}/r2.txt" "RC_SESSION_NAME=n7kw5-old"
  check_screen "R2 pre-change session dir" "${LOG_DIR}/r2.txt"
  if gexec 30 jq -e "$both_answers" "${S}/n7kw5-old/.claude.json" >/dev/null 2>&1; then
    pass "R2m pre-change session .claude.json retrofitted with both answers"
  else
    fail "R2m pre-change session .claude.json not retrofitted"
  fi

  # R3 -- control: the answers stripped, the wrapper bypassed, the dialog must show. In its own
  # dir: the claude R2 killed can still save n7kw5-old/.claude.json, answers included, after a
  # strip there (measured, rip-cage-9v34).
  if gexec 60 sh -c "f=${S}/n7kw5-old/.claude.json; mkdir -p ${S}/n7kw5-ctl && jq 'del(.hasSeenAutoDefaultNudge) | del(.projects[\"/workspace\"])' \$f > ${S}/n7kw5-ctl/.claude.json && mkdir -p /tmp/n7kw5-bin && ln -sf /usr/local/lib/rip-cage/bin/claude-real /tmp/n7kw5-bin/claude"; then
    probe "${LOG_DIR}/r3.txt" "PATH=/tmp/n7kw5-bin:\$PATH CLAUDE_CONFIG_DIR=${S}/n7kw5-ctl"
    if ! grep -qE "$SCREEN_RE" "${LOG_DIR}/r3.txt"; then
      fail "R3 control: probe captured no claude screen (no positive sentinel)" "$(head -c 300 "${LOG_DIR}/r3.txt" | tr '\n' ' ')"
    elif grep -qiE "$TRUST_RE" "${LOG_DIR}/r3.txt"; then
      pass "R3 control: without the wrapper the answer-less dir renders the trust dialog -- R1/R2 can catch it"
    else
      fail "R3 control: no trust dialog with the wrapper bypassed -- R1/R2 prove nothing" "${LOG_DIR}/r3.txt"
    fi
  else
    fail "R3 control: could not set up the wrapper-bypass control"
  fi
else
  fail "R2 setup: could not build a pre-change session dir (wrapper run or strip failed)"
fi

echo ""
if [[ $FAILS -eq 0 ]]; then echo "ALL LIVE CHECKS PASSED"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"
exit 1

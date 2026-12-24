#!/usr/bin/env bash
# tests/test-herdr-owner-recipe.sh -- host-only checks on examples/herdr-owner
# (rip-cage-sk79.6): the properties that decide who runs what, read from the
# recipe's own files. The live half is tests/test-herdr-owner-live.sh.
#   R1 the herdr pin and both checksums equal examples/herdr's
#   R2 rc-boot-merge accepts the fragment; every multiplexer entry and owned dir
#      names the user the snippet creates; no hook names /tmp
#   R3 the config opens panes through the floor's pane helper, and turns off the
#      two keys that run a program as the owner
#   R4 herdr-owner refuses any other user, and gives herdr a fixed environment:
#      nothing inherited, no program on PATH, the pane helper as SHELL, the
#      socket in the user's run dir
#   R5 the snippet installs every file it names and ends on USER agent
#   R6 pane-login.zsh sets the session name and moves a pane to /workspace
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
D="${REPO_ROOT}/examples/herdr-owner"
HELPER=/usr/local/lib/rip-cage/as-agent

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1${2:+ -- $2}"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

pins() { grep -oE 'EXPECTED_SHA=[0-9a-f]{64}|releases/download/v[0-9.]+' "$1" | sort; }
if [[ -n "$(pins "$D/Dockerfile.snippet")" && "$(pins "$D/Dockerfile.snippet")" == "$(pins "${REPO_ROOT}/examples/herdr/Dockerfile.snippet")" ]]; then
  pass "R1: herdr pin and checksums equal examples/herdr's"
else fail "R1: herdr pin or checksums differ from examples/herdr's -- bump both"; fi

echo '{"daemons":[],"multiplexers":[],"tools":[],"owned_dirs":[]}' > "$T/boot.json"
if RC_BOOT_DESCRIPTOR="$T/boot.json" sh "${REPO_ROOT}/cage/boot/rc-boot-merge" "$D/boot-fragment.json" >"$T/merge.log" 2>&1; then
  pass "R2: rc-boot-merge accepts the fragment"
else fail "R2: rc-boot-merge refused the fragment" "$(cat "$T/merge.log")"; fi
U=$(sed -n 's/^RUN useradd .* \([a-z_][a-z0-9_-]*\) \\$/\1/p' "$D/Dockerfile.snippet")
if [[ -n "$U" ]] && jq -e --arg u "$U" '(.multiplexers | length) == 1 and (.owned_dirs | length) >= 1
    and all(.multiplexers[], .owned_dirs[]; .user == $u)
    and all(.owned_dirs[]; .path | startswith("/home/" + $u + "/"))' "$T/boot.json" >/dev/null; then
  pass "R2: the multiplexer and the owned dir name the created user (${U})"
else fail "R2: an entry does not name the user the snippet creates ('${U}')"; fi
if jq -e 'all(.multiplexers[]; [.start, .attach] | all(type == "string" and (contains("/tmp") | not)))' "$T/boot.json" >/dev/null; then
  pass "R2: no hook names /tmp"
else fail "R2: a hook names /tmp, which the floor probe refuses"; fi
if grep -nE '(^|[^A-Za-z])/tmp' "$D/start.sh" "$D/herdr-owner.sh"; then fail "R2: a script the hooks run names /tmp"
else pass "R2: the scripts the hooks run name no /tmp path"; fi

if grep -qxF "default_shell = \"${HELPER}\"" "$D/config.toml"; then pass "R3: panes open through the pane helper"
else fail "R3: default_shell is not ${HELPER}"; fi
for k in edit_scrollback new_worktree; do
  if grep -qxF "${k} = \"\"" "$D/config.toml"; then pass "R3: ${k} is unbound"; else fail "R3: ${k} is bound; it runs a program as the owner"; fi
done

# R4 runs the real wrapper with only its two absolute programs swapped: `id`
# answers from a variable, and `herdr` prints its environment.
# shellcheck disable=SC2016  # the fake id expands it
printf '#!/bin/sh\necho "$FAKE_USER"\n' > "$T/id"
printf '#!/bin/sh\n/usr/bin/env\necho "ARGS=$*"\n' > "$T/herdr"
chmod +x "$T/id" "$T/herdr"
sed -e "s#/usr/bin/id#$T/id#" -e "s#/usr/local/bin/herdr #$T/herdr #" "$D/herdr-owner.sh" > "$T/wrapper"
OUT=$(FAKE_USER=agent sh "$T/wrapper" pane list 2>&1); RC=$?
if [[ "$RC" -ne 0 ]] && ! grep -q 'ARGS=' <<<"$OUT"; then pass "R4: another user is refused before herdr starts"
else fail "R4: another user reached herdr" "$OUT"; fi
OUT=$(FAKE_USER="$U" HERDR_SESSION=leak LEAK=1 SHELL=/bin/bash sh "$T/wrapper" pane list 2>&1)
if grep -qxF 'ARGS=pane list' <<<"$OUT" && ! grep -qE '^(LEAK|HERDR_SESSION|FAKE_USER)=' <<<"$OUT"; then
  pass "R4: arguments pass through, the caller's variables do not"
else fail "R4: arguments lost or environment inherited" "$OUT"; fi
_path=$(sed -n 's/^PATH=//p' <<<"$OUT")
if [[ -n "$_path" && ! -e "$_path" ]]; then pass "R4: herdr's PATH holds no program (${_path})"
else fail "R4: herdr's PATH could resolve a program" "$_path"; fi
for want in "SHELL=${HELPER}" "HERDR_SOCKET_PATH=/home/${U}/.rip-cage-run/herdr.sock" "HERDR_CONFIG_PATH=/etc/rip-cage/herdr-owner/config.toml"; do
  if grep -qxF "$want" <<<"$OUT"; then pass "R4: ${want}"; else fail "R4: herdr does not get ${want}"; fi
done

while read -r f; do
  if [[ -f "$D/$f" ]]; then pass "R5: ${f} is in the recipe"
  elif [[ "$f" == scripted-attach.py && -f "${REPO_ROOT}/examples/herdr/$f" ]]; then pass "R5: ${f} is in examples/herdr"
  else fail "R5: the snippet copies ${f}, which does not exist"; fi
done < <(sed -nE 's/^COPY (--chmod=[0-9]+ )?([^ ]+) .*/\2/p' "$D/Dockerfile.snippet")
if [[ "$(grep -E '^USER ' "$D/Dockerfile.snippet" | tail -1)" == "USER agent" ]]; then pass "R5: the snippet ends on USER agent"
else fail "R5: the snippet does not end on USER agent"; fi

if command -v zsh >/dev/null 2>&1; then
  mkdir -p "$T/h" "$T/w" "$T/other"
  sed "s#/workspace#$T/w#g" "$D/pane-login.zsh" > "$T/login.zsh"
  # shellcheck disable=SC2016  # the inner zsh expands these
  run_login() { (cd "$1" && HOME="$T/h" env -u RC_SESSION_NAME zsh -f -c '. "$1"; echo "$PWD $RC_SESSION_NAME"' _ "$T/login.zsh"); }
  if [[ "$(run_login "$T/h")" == "$T/w default" ]]; then pass "R6: a pane moves from home to the project, session default"
  else fail "R6: pane login" "$(run_login "$T/h")"; fi
  if [[ "$(run_login "$T/other")" == "$T/other default" ]]; then pass "R6: a login shell started elsewhere stays there"
  else fail "R6: moved a shell that was not in home" "$(run_login "$T/other")"; fi
else
  echo "SKIP  R6: zsh is not installed"
fi

echo ""
echo "=== test-herdr-owner-recipe.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

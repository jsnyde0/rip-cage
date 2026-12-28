#!/usr/bin/env bash
# tests/test-config-locks-live.sh -- container-tier proof for rip-cage-p4ss.3
# (ADR-002 D11): inside a real cage the guest cannot change, replace or move
# away the project config that host programs run commands from by themselves.
#
# One scratch cage from the shipped template, plus a second project at /other, and
# a third, code/a/sub, mounted at /sub and also visible through code at /code.
#   L1  rc up exits 0 and names the absent paths, not the present ones
#   L2  writing, deleting and renaming over each present path fails, in both
#       projects; the host files are unchanged
#   L3  `mv` of .claude, .pi and .vscode fails (the pin)
#   L4  the rest of .claude stays writable: a new skill file lands on the host
#   L5  an in-cage branch switch that changes a locked file does not change it on
#       the host. The accepted cost: git switches anyway (exit 0), says it could
#       not replace the file, and shows it as modified
#   L6  a path that appears on the host while the cage runs: rc up attaches, says
#       it is not locked and names rc up --replace, which locks it
#   L7  a stopped cage whose locked file is gone from the host: --no-reload
#       refuses, a plain rc up recreates it
#   L9  no folder between /code and the inner project can be moved away, so the
#       guest cannot build that host path again with its own files
#   L10 the way out for a runtime folder in .pi: with a read-write config line of
#       its own, .pi/factory is writable and the rest of .pi is not
#   L11 a repo in the locked .pi that also has a line of its own at /tool: its
#       .git is read-only through /workspace and writable at /tool
#   L12 a lock on a line with noexec (/code) keeps the noexec
#   L8  (last) why L7 recreates: msb itself does not start a cage on a missing source
#
# No real credential is used (fake CCTOK of the setup-token shape).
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
  echo "SKIP: ${IMAGE} is not current per rc's own _image_is_current check. Rebuild: RC_IMAGE=${IMAGE} rc build --file cage/Dockerfile"
  exit 0
fi

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-locks)
[[ -n "$T" ]] || { echo "FATAL: no scratch dir"; exit 1; }
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/skills"
echo '{}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK

WS="${T}/ws"; OTHER="${T}/other"
for _r in "$WS" "$OTHER"; do
  mkdir -p "$_r/.claude" "$_r/.pi/extensions" "$_r/.vscode"
  for _f in .claude/settings.json .mcp.json .pi/settings.json .vscode/tasks.json; do echo '{"from":"host"}' > "$_r/$_f"; done
  git -C "$_r" init -q -b main
  git -C "$_r" add -A
  git -C "$_r" -c user.email=t@t -c user.name=t commit -q -m init
done
CODE="${T}/code"
mkdir -p "${WS}/.pi/factory" "${CODE}/a/sub"
echo '{"from":"host"}' > "${CODE}/a/sub/.mcp.json"
mkdir -p "${WS}/.pi/tool" "${CODE}/.pi"
git -C "${WS}/.pi/tool" init -q
for _f in "${CODE}/.pi/x.sh" "${WS}/.pi/x.sh"; do printf '#!/bin/sh\necho ran\n' > "$_f"; chmod +x "$_f"; done
git -C "$WS" switch -q -c other-config
echo '{"from":"branch"}' > "$WS/.mcp.json"
git -C "$WS" -c user.email=t@t -c user.name=t commit -q -am branch
git -C "$WS" switch -q main

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
sed -e 's#:/workspace:quota=20G"#:/workspace"#' -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    -e "s#^  - \"${WS}:/workspace\"#&\\
  - \"${OTHER}:/other\"\\
  - \"${CODE}:/code:noexec\"\\
  - \"${CODE}/a/sub:/sub\"\\
  - \"${WS}/.pi/tool:/tool\"\\
  - \"${WS}/.pi/factory:/workspace/.pi/factory\"#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" \
    > "${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK" )

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE}"

g() {  # g <secs> <shell snippet> -- run as the agent in the guest
  perl -e 'alarm shift; exec @ARGV' "$1" msb exec "$NAME" -- bash -lc "$2" < /dev/null
}
up() {  # up <log> [flag...] -- rc up; sets UP_RC
  local _log="$1"; shift
  if perl -e 'alarm shift; exec @ARGV' 600 "$RC" up "$@" "$WS" < /dev/null > "$_log" 2>&1; then UP_RC=0; else UP_RC=$?; fi
}
one_line() { tr '\n' ' ' <<<"$1" | cut -c1-600; }

up "${T}/up.log"
if [[ "$UP_RC" -ne 0 ]]; then
  fail "L1 rc up" "log tail: $(one_line "$(tail -5 "${T}/up.log")")"
  echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1
fi
_open=$(grep -F "  ${WS}: not there yet:" "${T}/up.log")
if [[ "$_open" == *" .claude/settings.local.json"* && "$_open" == *" .mise.toml"* && "$_open" != *".mcp.json"* ]]; then
  pass "L1 rc up exit 0, and it names only the absent paths: ${_open##*: }"
else
  fail "L1 warning about the absent paths" "line='${_open}'"
fi

for _pair in "/workspace:${WS}" "/other:${OTHER}"; do
  IFS=: read -r _gdir _hdir <<<"$_pair"
  for _f in .claude/settings.json .mcp.json .pi/settings.json .vscode/tasks.json; do
    # probe=ok: the same acts work on a plain file here, so a refusal means something.
    out=$(g 30 "cd ${_gdir} && echo a > probe-a && echo b > probe-b && mv probe-b probe-a && rm probe-a && echo probe=ok
      (echo guest > ${_f}) 2>/dev/null; echo write=\$?
      rm -f ${_f} 2>/dev/null; echo rm=\$?
      echo guest > probe-c; mv -f probe-c ${_f} 2>/dev/null; echo mv=\$?; rm -f probe-c")
    if [[ "$(grep -cE '^(write|rm|mv)=[1-9]' <<<"$out")" -eq 3 ]] && grep -qx 'probe=ok' <<<"$out" \
        && [[ "$(cat "${_hdir}/${_f}")" == '{"from":"host"}' ]]; then
      pass "L2 ${_gdir}/${_f}: write, delete and rename-over refused, host file unchanged"
    else
      fail "L2 ${_gdir}/${_f}" "out='$(one_line "$out")' host='$(cat "${_hdir}/${_f}" 2>&1)'"
    fi
  done
  for _d in .claude .pi .vscode; do
    out=$(g 30 "cd ${_gdir} && mkdir mv-probe && mv mv-probe mv-moved && rmdir mv-moved && echo probe=ok; mv ${_d} moved 2>&1; echo rc=\$?")
    if grep -qx 'probe=ok' <<<"$out" && grep -qx 'rc=[1-9][0-9]*' <<<"$out" && [[ -d "${_hdir}/${_d}" && ! -e "${_hdir}/moved" ]]; then
      pass "L3 mv ${_gdir}/${_d} refused ($(sed -n 2p <<<"$out"))"
    else
      fail "L3 mv ${_gdir}/${_d}" "out='$(one_line "$out")'"
    fi
  done
done

out=$(g 30 "mkdir -p /workspace/.claude/skills/x && echo hi > /workspace/.claude/skills/x/SKILL.md; echo rc=\$?")
if [[ "$out" == *"rc=0"* && -f "${WS}/.claude/skills/x/SKILL.md" ]]; then
  pass "L4 a new skill file in .claude lands on the host"
else
  fail "L4 .claude stays writable" "out='$(one_line "$out")'"
fi

# Each step goes on after a refusal, so a missing pin ends with a guest file at
# the host path. mv of a plain folder beside it is the control.
out=$(g 30 "cd /code && mkdir ctl && mv ctl ctl2 && rmdir ctl2 && echo probe=ok
  mv a/sub a/moved 2>&1; echo inner=\$?; mv a moved 2>&1; echo outer=\$?
  mkdir -p a/sub; (echo guest > a/sub/.mcp.json) 2>&1; echo write=\$?")
if [[ "$(grep -cE '^(inner|outer|write)=[1-9]' <<<"$out")" -eq 3 ]] && grep -qx 'probe=ok' <<<"$out" \
    && [[ "$(cat "${CODE}/a/sub/.mcp.json")" == '{"from":"host"}' && ! -e "${CODE}/moved" && ! -e "${CODE}/a/moved" ]]; then
  pass "L9 an inner project cannot be moved away through the outer mount"
else
  fail "L9 inner project moved through the outer mount" "out='$(one_line "$out")' host='$(cat "${CODE}/a/sub/.mcp.json" 2>&1)'"
fi

out=$(g 30 "cd /workspace/.pi && echo e > factory/events.jsonl; echo factory=\$?; (echo x > extensions/x.ts) 2>/dev/null; echo ext=\$?; (echo x > new) 2>/dev/null; echo new=\$?")
if grep -qx 'factory=0' <<<"$out" && [[ "$(grep -cE '^(ext|new)=[1-9]' <<<"$out")" -eq 2 && "$(cat "${WS}/.pi/factory/events.jsonl")" == e ]]; then
  pass "L10 a config line for .pi/factory makes it writable, the rest of .pi stays read-only"
else
  fail "L10 .pi/factory by its own config line" "out='$(one_line "$out")'"
fi

out=$(g 30 "echo x > /tool/.git/probe && rm /tool/.git/probe && echo own=ok; (echo x > /workspace/.pi/tool/.git/probe) 2>/dev/null; echo locked=\$?")
if grep -qx 'own=ok' <<<"$out" && grep -qx 'locked=[1-9]' <<<"$out" && [[ ! -e "${WS}/.pi/tool/.git/probe" ]]; then
  pass "L11 a mounted repo's .git stays read-only through the locked folder, writable at its own mount"
else
  fail "L11 repo inside a locked folder" "out='$(one_line "$out")'"
fi

out=$(g 30 "/workspace/.pi/x.sh; /code/.pi/x.sh 2>/dev/null; echo code=\$?; grep ' /code/.pi ' /proc/mounts")
if grep -qx 'ran' <<<"$out" && grep -qx 'code=126' <<<"$out" && grep -qE ' /code/\.pi virtiofs ro,.*noexec' <<<"$out"; then
  pass "L12 a locked folder keeps the noexec of its config line; without one, a script in it runs"
else
  fail "L12 noexec on a lock" "out='$(one_line "$out")'"
fi

out=$(g 60 "cd /workspace && git switch other-config 2>&1; echo rc=\$?; git status --short 2>&1; git switch main 2>&1")
if [[ "$(cat "${WS}/.mcp.json")" == '{"from":"host"}' ]] && grep -q "unable to unlink old '.mcp.json'" <<<"$out" \
    && grep -qx 'rc=0' <<<"$out" && grep -qx ' M .mcp.json' <<<"$out"; then
  pass "L5 a branch switch that changes .mcp.json leaves the host file as it was; git said: $(one_line "$out")"
else
  fail "L5 branch switch over a locked file" "out='$(one_line "$out")' host='$(cat "${WS}/.mcp.json" 2>&1)'"
fi
[[ "$(git -C "$WS" branch --show-current)" == main ]] || git -C "$WS" symbolic-ref HEAD refs/heads/main

echo '[tools]' > "${WS}/.mise.toml"
up "${T}/up2.log"
_rep=$(grep 'created without a read-only mount' "${T}/up2.log")
up "${T}/up3.log" --replace
out=$(g 30 "(echo guest > /workspace/.mise.toml) 2>&1; echo rc=\$?")
if [[ "$_rep" == *"${WS}/.mise.toml"* && "$_rep" == *"rc up --replace"* && "$UP_RC" -eq 0 && "$out" == *"rc=1"* && "$(cat "${WS}/.mise.toml")" == '[tools]' ]]; then
  pass "L6 a new .mise.toml: rc up reports it unlocked, rc up --replace locks it"
else
  fail "L6 new path on a running cage" "report='${_rep}' replace rc=${UP_RC} out='$(one_line "$out")' up3: $(one_line "$(grep -iE 'error' "${T}/up3.log")")"
fi

msb stop "$NAME" > "${T}/stop.log" 2>&1 < /dev/null || true
rm -f "${WS}/.mise.toml"
up "${T}/up4.log" --no-reload; _nr=$UP_RC
up "${T}/up5.log"
out=$(g 30 "(echo guest > /workspace/.mcp.json) 2>&1; echo rc=\$?")
if [[ "$_nr" -ne 0 ]] && grep -q '^Error: --no-reload was given' "${T}/up4.log" \
    && [[ "$UP_RC" -eq 0 && "$out" == *"rc=1"* && ! -e "${WS}/.mise.toml" ]] && grep -qF "${WS}/.mise.toml" "${T}/up5.log"; then
  pass "L7 locked file gone from the host: --no-reload refuses, rc up recreates the cage and makes no file"
else
  fail "L7 locked file gone" "no-reload rc=${_nr} ($(one_line "$(tail -2 "${T}/up4.log")")) up rc=${UP_RC} out='$(one_line "$out")' ($(one_line "$(tail -4 "${T}/up5.log")"))"
fi

# Last, because it leaves the cage unstartable. The first start is the control:
# the same cage, stopped the same way, starts while its sources are there.
_msb_start() {  # _msb_start LOG -- stop, then a bare msb start with the secret set
  msb stop "$NAME" > "${T}/stop2.log" 2>&1 < /dev/null || true
  CCTOK=fixture perl -e 'alarm shift; exec @ARGV' 60 msb start "$NAME" > "$1" 2>&1 < /dev/null
}
if ! _msb_start "${T}/start1.log"; then
  fail "L8 control: msb start with every source present" "$(one_line "$(tail -3 "${T}/start1.log")")"
else
  msb stop "$NAME" > "${T}/stop3.log" 2>&1 < /dev/null || true
  rm -f "${OTHER}/.mcp.json"
  if _msb_start "${T}/start2.log"; then
    fail "L8 msb start on a missing mount source" "it started; _up_config_locks_gone recreates for nothing"
  else
    pass "L8 msb start works with the source there and fails without it: $(one_line "$(tail -3 "${T}/start2.log")")"
  fi
fi

echo ""
if [[ $FAILS -eq 0 ]]; then echo "ALL LIVE CHECKS PASSED"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"
exit 1

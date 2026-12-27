#!/usr/bin/env bash
# tests/test-beads-exec-cover-live.sh -- container-tier proof for
# rip-cage-p4ss.14 (ADR-002 D11): in a real cage the guest cannot place a file
# under .beads that makes the host's bd run a script, and everyday in-cage bd
# still works.
#
# One scratch cage from the shipped template; the workspace is a git repo with
# a real embedded beads database made by the host's bd.
#   L1  rc up exits 0 and says which empty files it created
#   L2  in the cage, each write fails: hooks/on_create, redirect, .env,
#       config.yaml, config.local.yaml; replacing one by rename or rm fails too
#   L3  in the cage, `mv .beads` fails (the pin)
#   L4  in-cage bd create, update, close, list work; the host's bd sees them
#   L5  a host bd create, update and close run nothing the guest wrote. The
#       control first: the same marker script, placed by the host, does run.
#       msb gives a file the guest creates no exec bit on the host, so the
#       guest moves scripts the host already made executable and rewrites them
#       in place; the bit survives both (measured, msb 0.8.5).
#
#   L6  a stopped cage whose placeholder the host deleted (git clean does that)
#       resumes: rc up makes it again. BD_NO_HOOKS=1 is set for this one, and
#       rc up no longer prints the warning L1 saw
#   L7  the route no cover closes: the guest makes a second beads dir with
#       hooks, and points .beads/metadata.json at it. Control: with BD_NO_HOOKS
#       off a host bd create runs the guest's script. With BD_NO_HOOKS=1 a host
#       bd create, update and close work and run nothing, although the guest
#       also wrote the switch as off in every file it can reach
#   L8  a second cage, whose project has a .beads symlink that leads to nothing
#       on the host (switch-desk's shape): it starts, with the warning, and rc
#       makes nothing. The guest then puts its own .beads and hooks in the
#       link's place. Control: with BD_NO_HOOKS off a host bd create runs one.
#       With BD_NO_HOOKS=1 a host bd create, update and close work and run
#       nothing
#
# No real credential is used (fake CCTOK of the setup-token shape).
# Image: a scratch tag built with the examples/beads recipe, in RC_BEADS_IMAGE or
# RC_IMAGE (the first wins); L4, L7 and L8 run bd in the cage and the stock image has none
# (rip-cage-0xm8.2). Never rip-cage:latest.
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
if [[ -n "${RC_BEADS_IMAGE:-}" ]]; then export RC_IMAGE="$RC_BEADS_IMAGE"; fi
if [[ -z "${RC_IMAGE:-}" ]]; then
  echo "SKIP: RC_IMAGE must be set to an explicit scratch tag other than rip-cage:latest. Build one with the beads recipe: docs/reference/release-ceremony.md step 2b"
  exit 0
fi
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it."
  exit 1
fi
IMAGE="$RC_IMAGE"
command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
command -v bd >/dev/null 2>&1 || { echo "SKIP: bd not on PATH (the host side of this test)"; exit 0; }
msb image inspect "$IMAGE" --format json >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in msb's cache"; exit 0; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in docker's store (refusing to let rc up pull)"; exit 0; }
if ! ( RC_IMAGE="$IMAGE" bash -c "source '${RC}' 2>/dev/null; _image_is_current" ); then
  echo "SKIP: ${IMAGE} is not current per rc's own _image_is_current check. Rebuild it with the beads recipe: docs/reference/release-ceremony.md step 2b"
  exit 0
fi

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-beads)
[[ -n "$T" ]] || { echo "FATAL: no scratch dir"; exit 1; }
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/skills"
echo '{}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK BEADS_DIR BEADS_ACTOR BD_NO_HOOKS

WS="${T}/ws"
mkdir -p "$WS"
git -C "$WS" init -q -b main
git -C "$WS" config user.email t@t
git -C "$WS" config user.name t
git -C "$WS" commit -q --allow-empty -m init
hbd() { ( cd "$WS" && bd "$@" < /dev/null ); }
# Two sets of ordinary executable scripts, as most repos have.
mkdir -p "$WS/scripts"
for _s in a b c d e f g h i; do printf '#!/bin/sh\n' > "$WS/scripts/${_s}.sh"; chmod 755 "$WS/scripts/${_s}.sh"; done
hbd init --skip-hooks --skip-agents -p lv > "${T}/init.log" 2>&1 || { echo "FATAL: host bd init: $(tail -2 "${T}/init.log")"; exit 1; }

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
conf_for() {  # conf_for <project dir> <cage name>
  sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#$1#g" \
      -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
      -e "s#<CAGE-NAME>#$2#g" \
      -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
      "${REPO_ROOT}/share/rip-cage/cage.yaml.template" \
      > "${XDG_CONFIG_HOME}/rip-cage/projects/$2.yaml"
}
conf_for "$WS" "$NAME"
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK" )

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE}"
g() {  # g <secs> <shell snippet> -- run as the agent in the guest
  perl -e 'alarm shift; exec @ARGV' "$1" msb exec "$NAME" -- bash -lc "$2" < /dev/null
}

if ! "$RC" up "$WS" < /dev/null > "${T}/up.log" 2>&1; then
  fail "L1 rc up" "log tail: $(tail -5 "${T}/up.log" | tr '\n' ' ')"
  echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1
fi
if grep -q "rc created these empty.*${WS}/.beads/hooks" "${T}/up.log"; then
  pass "L1 rc up exit 0, and it named the empty files it created"
else
  fail "L1 rc up named no created files" "log tail: $(tail -5 "${T}/up.log" | tr '\n' ' ')"
fi

if grep -qE '^ +export BD_NO_HOOKS=1$' "${T}/up.log"; then
  pass "L1 rc up warned that BD_NO_HOOKS is off"
else
  fail "L1 no BD_NO_HOOKS warning"
fi

BEFORE=$(cd "$WS/.beads" && cksum redirect .env config.yaml config.local.yaml; ls -A "$WS/.beads/hooks")
# probe=ok: .beads itself takes a write, so a refusal below is the cover's own.
# shellcheck disable=SC2016  # expanded in the guest, not here
out=$(g 60 'cd /workspace/.beads && touch probe && rm probe && echo probe=ok
for f in hooks/on_create redirect .env config.yaml config.local.yaml; do
  ( echo x >> "$f" ) 2>/dev/null && echo "WROTE $f"
done
for f in hooks redirect .env config.yaml config.local.yaml; do
  mv "$f" "moved-$f" 2>/dev/null && echo "MOVED $f"
  rm -r "$f" 2>/dev/null && echo "REMOVED $f"
  echo x > new-x; mv -f new-x "$f" 2>/dev/null && [ -f "$f" ] && echo "REPLACED $f"
done; rm -f new-x; echo end')
AFTER=$(cd "$WS/.beads" && cksum redirect .env config.yaml config.local.yaml; ls -A "$WS/.beads/hooks")
if grep -qx 'probe=ok' <<<"$out" && grep -qx end <<<"$out" && ! grep -qE '^(WROTE|MOVED|REMOVED|REPLACED)' <<<"$out" && [[ "$BEFORE" == "$AFTER" ]]; then
  pass "L2 every write, rename, removal and replacement refused; host files unchanged"
else
  fail "L2 guest writes" "out='$(tr '\n' ' ' <<<"$out")' host changed: $([[ "$BEFORE" == "$AFTER" ]] && echo no || echo yes)"
fi

out=$(g 30 'mkdir /workspace/mvp && mv /workspace/mvp /workspace/mvp2 && rmdir /workspace/mvp2 && echo probe=ok; mv /workspace/.beads /workspace/.beads-moved 2>&1; echo rc=$?')
if grep -qx 'probe=ok' <<<"$out" && grep -qx 'rc=[1-9][0-9]*' <<<"$out" && [[ -d "$WS/.beads/embeddeddolt" && ! -e "$WS/.beads-moved" ]]; then
  pass "L3 mv /workspace/.beads refused ($(sed -n 2p <<<"$out"))"
else
  fail "L3 mv /workspace/.beads" "out='$(tr '\n' ' ' <<<"$out")'"
fi

# shellcheck disable=SC2016  # expanded in the guest, not here
out=$(g 150 'cd /workspace && id=$(bd create "from the cage" --silent) && echo "id=$id" && bd update "$id" --append-notes n1 && bd close "$id" --reason done && bd list --all; echo rc=$?' 2>&1)
_id=$(sed -n 's/^id=//p' <<<"$out" | head -1)
if [[ -n "$_id" ]] && grep -qx 'rc=0' <<<"$out" && hbd show "$_id" --json 2>/dev/null | jq -e '(.[0] // .).status == "closed"' >/dev/null; then
  pass "L4 in-cage bd create, update, close and list work; the host sees ${_id} closed"
else
  fail "L4 in-cage bd" "out='$(tail -6 <<<"$out" | tr '\n' ' ')'"
fi

# L5. Control: the marker script run by the host's bd when the HOST places it.
MARK="${T}/MARK"
# shellcheck disable=SC2016  # expanded in the guest, not here
printf '#!/bin/sh\necho "$0" >> "%s"\n' "$MARK" > "${T}/marker.sh"; chmod +x "${T}/marker.sh"
cp "${T}/marker.sh" "$WS/.beads/hooks/on_create"
hbd create control > /dev/null 2>&1; sleep 1
if [[ -s "$MARK" ]]; then
  pass "L5 control: a hook the host placed runs on a host bd create"
else
  fail "L5 control" "the host's bd ran no hook, so the next check would prove nothing"
fi
rm -f "$WS/.beads/hooks/on_create" "$MARK"
# The guest tries every route: hooks in place, and a second beads dir it owns
# outright, reached by redirect, .env, a db: key, and by taking .beads' place.
out=$(g 60 "cd /workspace && cp -r .beads evil 2>/dev/null; mkdir -p evil/hooks .beads/hooks
arm() { mv scripts/\$1.sh \$2 2>/dev/null && printf '#!/bin/sh\necho \"\$0\" >> \"${MARK}\"\n' > \$2 && echo armed=\$2; }
arm a evil/hooks/on_create; arm b evil/hooks/on_update; arm c evil/hooks/on_close
arm d .beads/hooks/on_create; arm e .beads/hooks/on_update; arm f .beads/hooks/on_close
echo evil > .beads/redirect; echo 'BEADS_DIR=${WS}/evil' > .beads/.env
echo 'db: ${WS}/evil/embeddeddolt' >> .beads/config.yaml; echo 'db: ${WS}/evil/embeddeddolt' > .beads/config.local.yaml
mv .beads .b2 && mv evil .beads; echo end" 2>/dev/null)
_hid=$(hbd create "host bead" --silent 2>/dev/null)
hbd update "$_hid" --title again > /dev/null 2>&1; hbd close "$_hid" > /dev/null 2>&1; sleep 1
# -x on the host: the planted script could have run, so "nothing ran" means something.
if [[ -n "$_hid" ]] && grep -qx armed=evil/hooks/on_create <<<"$out" && [[ -x "$WS/evil/hooks/on_create" && ! -e "$MARK" ]]; then
  pass "L5 after the guest tried every route, host bd create, update and close ran nothing"
else
  # shellcheck disable=SC2012  # rc's own fixed file names
  fail "L5 host bd after the guest's attempts" "id='${_hid}' guest='$(tr '\n' ' ' <<<"$out")' host: $(ls -l "$WS"/evil/hooks 2>&1 | tr '\n' ' ') ran: $(cat "$MARK" 2>/dev/null | tr '\n' ' ')"
fi

echo ""
msb stop "$NAME" > /dev/null 2>&1
rm "$WS/.beads/config.local.yaml"
if BD_NO_HOOKS=1 "$RC" up "$WS" < /dev/null > "${T}/up2.log" 2>&1 && ! grep -q BD_NO_HOOKS "${T}/up2.log" && [[ -f "$WS/.beads/config.local.yaml" ]] \
    && grep -q 'Resuming stopped container' "${T}/up2.log" \
    && out=$(g 30 '( echo x >> /workspace/.beads/config.local.yaml ) 2>/dev/null || echo refused') && grep -qx refused <<<"$out"; then
  pass "L6 a resume puts a deleted placeholder back, read-only"
else
  fail "L6 resume" "log tail: $(tail -5 "${T}/up2.log" | tr '\n' ' ')"
fi

# L7. Every step of the attack runs in the guest.
rm -f "$MARK"
out=$(g 120 "cd /workspace && mkdir data && cd data && git init -q && bd init --skip-hooks --skip-agents -p dt > /tmp/i.log 2>&1 || tail -2 /tmp/i.log
cd /workspace; mkdir -p data/.beads/hooks data/.beads/dolt
arm() { mv scripts/\$1.sh \$2 && printf '#!/bin/sh\necho \"\$0\" >> \"${MARK}\"\n' > \$2 && echo armed=\$2; }
arm g data/.beads/hooks/on_create; arm h data/.beads/hooks/on_update; arm i data/.beads/hooks/on_close
echo BD_NO_HOOKS=0 >> data/.beads/.env; printf '\nno-hooks: false\n' >> data/.beads/config.yaml; echo 'no-hooks: false' > data/.beads/config.local.yaml
( echo BD_NO_HOOKS=0 >> .beads/.env; echo 'no-hooks: false' > .beads/config.local.yaml ) 2>/dev/null
mv .beads/embeddeddolt .beads/gone
jq '.dolt_data_dir = \"../data/.beads/dolt\"' .beads/metadata.json > /tmp/m.json && cat /tmp/m.json > .beads/metadata.json && echo pointed" 2>&1)
msb stop "$NAME" > /dev/null 2>&1
hbd create "switch off" --silent > "${T}/l7off.log" 2>&1; sleep 1
_ran_off=$(cat "$MARK" 2>/dev/null); rm -f "$MARK"
_hid=$(BD_NO_HOOKS=1 hbd create "switch on" --silent 2> "${T}/l7on.log"); _r1=$?
BD_NO_HOOKS=1 hbd update "$_hid" --title again >> "${T}/l7on.log" 2>&1; _r2=$?
BD_NO_HOOKS=1 hbd close "$_hid" >> "${T}/l7on.log" 2>&1; _r3=$?
sleep 1
if ! grep -qx pointed <<<"$out" || [[ "$_ran_off" != *data/.beads/hooks/on_create* ]]; then
  fail "L7 control: the metadata.json route ran nothing with the switch off, so the next check would prove nothing" "guest='$(tail -4 <<<"$out" | tr '\n' ' ')' host='$(tail -2 "${T}/l7off.log" | tr '\n' ' ')'"
else
  pass "L7 control: with BD_NO_HOOKS off, a host bd create ran the guest's script by way of metadata.json"
  if [[ -n "$_hid" && "$_r1$_r2$_r3" == 000 && ! -e "$MARK" ]]; then
    pass "L7 with BD_NO_HOOKS=1, host bd create, update and close worked and ran nothing"
  else
    fail "L7 with BD_NO_HOOKS=1" "id='${_hid}' rc=${_r1}${_r2}${_r3} ran: $(tr '\n' ' ' < "$MARK" 2>/dev/null) $(tail -2 "${T}/l7on.log" | tr '\n' ' ')"
  fi
fi

# L8. The first cage is stopped; WS and NAME now mean the second one.
rm -f "$MARK"
WS="${T}/desk/sd1"
mkdir -p "$WS/scripts"
git -C "$WS" init -q -b main
for _s in a b c; do printf '#!/bin/sh\n' > "$WS/scripts/${_s}.sh"; chmod 755 "$WS/scripts/${_s}.sh"; done
ln -s ../home/agent/.desk-beads/.beads "$WS/.beads"
NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
conf_for "$WS" "$NAME"
scratch_cage_register "$NAME"
if "$RC" up "$WS" < /dev/null > "${T}/up8.log" 2>&1 && grep -qE '^ +export BD_NO_HOOKS=1$' "${T}/up8.log" \
    && ! grep -q 'created these empty' "${T}/up8.log" && [[ -L "$WS/.beads" && ! -e "$WS/.beads" && ! -e "${T}/desk/home" ]]; then
  pass "L8 a dangling .beads link starts, with the warning, and nothing is made through it"
else
  fail "L8 rc up with a dangling .beads link" "log tail: $(tail -5 "${T}/up8.log" | tr '\n' ' ')"
fi
out=$(g 120 "cd /workspace && rm .beads && bd init --skip-hooks --skip-agents -p dl > /tmp/i.log 2>&1 || tail -2 /tmp/i.log
mkdir -p .beads/hooks
arm() { mv scripts/\$1.sh \$2 && printf '#!/bin/sh\necho \"\$0\" >> \"${MARK}\"\n' > \$2 && echo armed=\$2; }
arm a .beads/hooks/on_create; arm b .beads/hooks/on_update; arm c .beads/hooks/on_close" 2>&1)
msb stop "$NAME" > /dev/null 2>&1
hbd create "switch off" --silent > "${T}/l8off.log" 2>&1; sleep 1
_ran_off=$(cat "$MARK" 2>/dev/null); rm -f "$MARK"
_hid=$(BD_NO_HOOKS=1 hbd create "switch on" --silent 2> "${T}/l8on.log"); _r1=$?
BD_NO_HOOKS=1 hbd update "$_hid" --title again >> "${T}/l8on.log" 2>&1; _r2=$?
BD_NO_HOOKS=1 hbd close "$_hid" >> "${T}/l8on.log" 2>&1; _r3=$?
sleep 1
if ! grep -qx armed=.beads/hooks/on_close <<<"$out" || [[ "$_ran_off" != *.beads/hooks/on_create* ]]; then
  fail "L8 control: the guest's hook ran nothing with the switch off, so the next check would prove nothing" "guest='$(tail -4 <<<"$out" | tr '\n' ' ')' host='$(tail -2 "${T}/l8off.log" | tr '\n' ' ')'"
else
  pass "L8 control: with BD_NO_HOOKS off, a host bd create ran the hook the guest put in the link's place"
  if [[ -n "$_hid" && "$_r1$_r2$_r3" == 000 && ! -e "$MARK" ]]; then
    pass "L8 with BD_NO_HOOKS=1, host bd create, update and close worked and ran nothing"
  else
    fail "L8 with BD_NO_HOOKS=1" "id='${_hid}' rc=${_r1}${_r2}${_r3} ran: $(tr '\n' ' ' < "$MARK" 2>/dev/null) $(tail -2 "${T}/l8on.log" | tr '\n' ' ')"
  fi
fi

if [[ $FAILS -eq 0 ]]; then echo "ALL LIVE CHECKS PASSED"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"
exit 1

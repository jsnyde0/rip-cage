#!/usr/bin/env bash
# test-init-hooks.sh -- the init hook folder's contract, proven in live cages
# booted from real built images through the real init-rip-cage.sh
# (rip-cage-n7kw.3, ADR-027 D3 "Evolved in place 2026-12-09").
#
# WHY LIVE. The contract is what init does at boot with files a recipe COPYed
# into /etc/rip-cage/init.d. A host-side loop that imitates init proves nothing
# about the boot path (the bead's invalidation clause), so every case here
# builds an extension image FROM the base, boots a cage on it with `rc up`, and
# reads what init did.
#
#   H0  host-side, runs without docker: the boot transcript keeps a stdout
#       line whole when stderr writes in the middle of it (rip-cage-n7kw.11.2).
#   H1  two executable hooks run in file-name order, as the agent, after the
#       floor probe, each seeing the shared variables; a non-executable file is
#       skipped; a failing hook warns and init continues (fail-warn); a hook
#       may use the floor's own exact-argv sudo grants and no other root path;
#       a second init run (resume) runs both hooks again.
#   H2  a hook that exits 100 refuses the boot: init exits non-zero naming the
#       hook, and no later hook runs.
#   H3  the floor probe refuses the boot when the hook folder, or a hook in it,
#       is writable by the agent (an injected agent could plant code that runs
#       on every boot, ADR-024).
#
# Tier: NEEDS_CONTAINER. Self-skips when docker or msb is absent, or when there
# is no base image to extend. RC_INITHOOKS_BASE_TAG points it at a scratch base.
#
# SCRATCH-TAG DISCIPLINE: builds only under scratch tags and NEVER rebuilds or
# msb-loads the base. ONE cage is up at a time; each is destroyed before the
# next is created.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1" >&2; FAILURES=$((FAILURES + 1)); }

BASE_TAG="${RC_INITHOOKS_BASE_TAG:-rip-cage:latest}"

WORK=$(_host_scratch_mktemp_d inithooks)
BUILT_TAGS=()
LIVE_CAGE=""
HOOKLOG=/tmp/rc-test-init-hooks.log

cleanup() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1
  if [[ "${#BUILT_TAGS[@]}" -gt 0 ]]; then
    docker image rm -f "${BUILT_TAGS[@]}" >/dev/null 2>&1
    msb image remove -f "${BUILT_TAGS[@]}" >/dev/null 2>&1
  fi
  rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

# build_extension <slug> <tag> -- build $WORK/<slug>/Dockerfile under <tag>
# and load it into msb's own cache (msb keeps it apart from docker's).
build_extension() {
  local _slug="$1" _tag="$2"
  BUILT_TAGS+=("$_tag")
  RC_IMAGE="$_tag" "$RC" build --file "${WORK}/${_slug}/Dockerfile" >"${WORK}/${_slug}-build.log" 2>&1 || return 1
  docker save "$_tag" -o "${WORK}/${_slug}.tar" >/dev/null 2>&1 || return 1
  msb load --tag "$_tag" -i "${WORK}/${_slug}.tar" >/dev/null 2>&1 || return 1
  rm -f "${WORK}/${_slug}.tar"
  return 0
}

# boot_cage <slug> <tag> -- launch a cage on <tag>; the boot transcript lands
# in $WORK/<slug>-up.log and UP_RC holds rc up's exit status.
# stdout and stderr are captured to separate files, then joined (stdout first)
# into <slug>-up.log. msb relays the guest's two streams in chunks, so with one
# shared file a stderr warning can land inside a stdout line ("[rip-cage] Ini"
# ... WARNING ... "tialization complete"; Live-cage run 49597288518,
# rip-cage-n7kw.11.2). Every check below is a presence grep, or orders two
# stdout lines, so the join loses nothing it reads. H0 pins this on the host.
UP_RC=0
boot_cage() {
  local _slug="$1" _tag="$2"
  local _proj="${WORK}/${_slug}-proj"
  mkdir -p "$_proj"
  local _conf
  _conf=$(cage_conf_for "$_proj" "$_tag")
  LIVE_CAGE="$(basename "$(dirname "$_proj")")-$(basename "$_proj")"
  scratch_cage_register "$LIVE_CAGE"
  UP_RC=0
  RC_CAGE_CONF="$_conf" "${_H0_RC:-$RC}" up "$_proj" </dev/null >"${WORK}/${_slug}-up.out" 2>"${WORK}/${_slug}-up.err" || UP_RC=$?
  cat "${WORK}/${_slug}-up.out" "${WORK}/${_slug}-up.err" >"${WORK}/${_slug}-up.log"
}

# --------------------------------------------------------------------------
# H0 (host-side, runs before the live-tier skip): boot_cage keeps a stdout line
# whole when stderr writes in the middle of it. The stub rc splits
# "Initialization complete" around a stderr warning, as msb did in CI. A
# subshell, so the stubs and the stub cage name never reach cleanup; _H0_RC
# (unset outside H0) points boot_cage at the stub rc.
echo "=== H0: a stderr line written mid-way through a stdout line does not split it ==="
_h0=$(
  # shellcheck disable=SC2329  # stubs, called by boot_cage
  cage_conf_for() { echo "${WORK}/h0-conf.yaml"; }
  # shellcheck disable=SC2329
  scratch_cage_register() { :; }
  _H0_RC="${WORK}/h0-stub-rc"
  cat >"$_H0_RC" <<'STUB'
#!/usr/bin/env bash
printf '[rip-cage] Ini'; sleep 0.2
echo '[rip-cage] WARNING: a stderr line' >&2; sleep 0.2
printf 'tialization complete\n'
STUB
  chmod +x "$_H0_RC"
  boot_cage h0 tag
  if grep -qx '\[rip-cage\] Initialization complete' "${WORK}/h0-up.log" \
     && grep -qF 'WARNING: a stderr line' "${WORK}/h0-up.log"; then echo ok
  else echo "bad: $(cat "${WORK}/h0-up.log")"; fi
)
if [[ "$_h0" == ok ]]; then pass "H0 boot_cage keeps 'Initialization complete' whole past a mid-line stderr write"
else fail "H0 boot_cage transcript split a stdout line: ${_h0}"; fi

if ! command -v docker >/dev/null 2>&1 || ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: docker and msb are both required for the init hook folder contract (NEEDS_CONTAINER)."
  exit "$((FAILURES > 0))"
fi
if ! docker image inspect "$BASE_TAG" >/dev/null 2>&1; then
  echo "SKIP: no ${BASE_TAG} to extend -- run 'rc build' first (NEEDS_CONTAINER)."
  exit "$((FAILURES > 0))"
fi

drop_cage() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1 && scratch_cage_deregister "$LIVE_CAGE"
  LIVE_CAGE=""
  return 0
}

# hook <dir> <name> <body> -- write one hook script into a fixture dir.
hook() {
  mkdir -p "$1/hooks"
  printf '#!/bin/sh\n%s\n' "$3" > "$1/hooks/$2"
}

# --------------------------------------------------------------------------
echo "=== H1: hooks run in name order, as the agent, with the shared variables ==="
D="$WORK/good"
# 10-first records who it ran as, what it sees, and the privilege shape: the
# floor's exact-argv compact_memory grant works, any other root path does not.
hook "$D" 10-first "echo \"10-first user=\$(id -un) ws=\${RC_WORKSPACE:-unset} desc=\${RC_BOOT_DESCRIPTOR:-unset} mux=\${RC_MULTIPLEXER:-unset}\" >> ${HOOKLOG}
if sudo -n /usr/sbin/sysctl -w vm.compact_memory=1 >/dev/null 2>&1; then echo '10-first floor-grant=ok' >> ${HOOKLOG}; else echo '10-first floor-grant=denied' >> ${HOOKLOG}; fi
if sudo -n /usr/bin/id -u >/dev/null 2>&1; then echo '10-first other-root=open' >> ${HOOKLOG}; else echo '10-first other-root=denied' >> ${HOOKLOG}; fi
[ -x /usr/local/lib/rip-cage/floor-probe.sh ] && echo '10-first after-floor' >> ${HOOKLOG}
exit 0"
hook "$D" 15-not-executable "echo 15-not-executable >> ${HOOKLOG}"
hook "$D" 20-fails "echo 20-fails >> ${HOOKLOG}; exit 3"
# 30-last proves a failing hook does not stop the loop.
hook "$D" 30-last "echo 30-last >> ${HOOKLOG}"
cat > "$D/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
COPY --chmod=0555 hooks/30-last /etc/rip-cage/init.d/30-last
COPY --chmod=0555 hooks/20-fails /etc/rip-cage/init.d/20-fails
COPY --chmod=0444 hooks/15-not-executable /etc/rip-cage/init.d/15-not-executable
COPY --chmod=0555 hooks/10-first /etc/rip-cage/init.d/10-first
USER agent
DOCKER

GOOD_TAG="rip-cage-x-inithooks:1"
if ! build_extension good "$GOOD_TAG"; then
  fail "building/loading the hook image failed"
  tail -20 "$WORK/good-build.log" >&2
else
  pass "rc build --file built an image with three hooks and one non-executable file"
  boot_cage good "$GOOD_TAG"
  if grep -q "Initialization complete" "$WORK/good-up.log"; then
    pass "the cage booted past a failing hook (fail-warn)"
  else
    fail "the cage did not reach 'Initialization complete' (rc up exit ${UP_RC})"
    tail -25 "$WORK/good-up.log" >&2
  fi
  LOG1=$(msb exec "$LIVE_CAGE" -- cat "$HOOKLOG" 2>/dev/null)
  ORDER1=$(printf '%s\n' "$LOG1" | awk '{print $1}' | uniq | paste -sd' ')
  if [[ "$ORDER1" == "10-first 20-fails 30-last" ]]; then
    pass "hooks ran in file-name order: ${ORDER1}"
  else
    fail "hook order was '${ORDER1}', expected '10-first 20-fails 30-last'"
    printf '%s\n' "$LOG1" >&2
  fi
  if ! grep -q 15-not-executable <<<"$LOG1"; then
    pass "the non-executable file was skipped"
  else
    fail "the non-executable file ran"
  fi
  if grep -qx '10-first user=agent ws=/workspace desc=/etc/rip-cage/boot.json mux=none' <<<"$LOG1"; then
    pass "the hook ran as the agent and saw RC_WORKSPACE, RC_BOOT_DESCRIPTOR, RC_MULTIPLEXER"
  else
    fail "the hook's identity or shared variables are wrong: $(grep '^10-first user=' <<<"$LOG1")"
  fi
  if grep -qx '10-first floor-grant=ok' <<<"$LOG1" && grep -qx '10-first other-root=denied' <<<"$LOG1"; then
    pass "a hook reaches root only through the floor's exact-argv sudo grants"
  else
    fail "privilege shape wrong: $(grep -E 'floor-grant|other-root' <<<"$LOG1" | paste -sd' ')"
  fi
  if grep -qx '10-first after-floor' <<<"$LOG1"; then
    _probe_line=$(grep -n '=== Floor:' "$WORK/good-up.log" | head -1 | cut -d: -f1)
    _hook_line=$(grep -n "init hook 10-first" "$WORK/good-up.log" | head -1 | cut -d: -f1)
    if [[ -n "$_probe_line" && -n "$_hook_line" ]] && (( _probe_line < _hook_line )); then
      pass "the floor probe ran before the first hook (transcript lines ${_probe_line} < ${_hook_line})"
    else
      fail "cannot show the floor probe ran before the hooks (probe line '${_probe_line}', hook line '${_hook_line}')"
    fi
  else
    fail "10-first never reached its last line"
  fi
  if grep -q "WARNING: init hook 20-fails failed (exit 3)" "$WORK/good-up.log"; then
    pass "the failing hook is named in a WARNING with its exit code"
  else
    fail "no WARNING naming the failing hook and its exit code"
    grep -i 'hook' "$WORK/good-up.log" | tail -10 >&2
  fi

  # Resume: init re-runs on every resume, so every hook runs again.
  msb exec "$LIVE_CAGE" -- /usr/local/bin/init-rip-cage.sh >"$WORK/good-init2.log" 2>&1
  INIT2_RC=$?
  LOG2=$(msb exec "$LIVE_CAGE" -- cat "$HOOKLOG" 2>/dev/null)
  if [[ "$INIT2_RC" -eq 0 ]] && [[ "$(grep -c '^10-first user=' <<<"$LOG2")" -eq 2 ]] \
     && [[ "$(grep -cx '20-fails' <<<"$LOG2")" -eq 2 ]] && [[ "$(grep -cx '30-last' <<<"$LOG2")" -eq 2 ]]; then
    pass "a second init run (resume) ran every hook again"
  else
    fail "second init (exit ${INIT2_RC}) did not run every hook again"
    printf '%s\n' "$LOG2" >&2
  fi
  drop_cage
fi

# --------------------------------------------------------------------------
echo ""
echo "=== H2: a hook exiting 100 refuses the boot, naming itself ==="
D="$WORK/closed"
hook "$D" 10-refuse "echo 10-refuse >> ${HOOKLOG}; exit 100"
hook "$D" 20-after "echo 20-after >> ${HOOKLOG}"
cat > "$D/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
COPY --chmod=0555 hooks/ /etc/rip-cage/init.d/
USER agent
DOCKER
CLOSED_TAG="rip-cage-x-inithooks-closed:1"
if ! build_extension closed "$CLOSED_TAG"; then
  fail "building/loading the fail-closed hook image failed"
  tail -20 "$WORK/closed-build.log" >&2
else
  boot_cage closed "$CLOSED_TAG"
  if [[ "$UP_RC" -ne 0 ]] && grep -q "init hook 10-refuse refused the boot" "$WORK/closed-up.log"; then
    pass "rc up exited ${UP_RC}: the refusing hook stopped the boot"
  else
    fail "rc up exited ${UP_RC} without refusing the boot on 10-refuse"
    tail -10 "$WORK/closed-up.log" >&2
  fi
  # rc up stopped the cage after the refusal. msb exec on a stopped sandbox
  # boots a throwaway kernel per call (fs.protected_hardlinks=0, nothing kept
  # between calls), so start it, then set the sysctl as rc up does
  # (rip-cage-sk79.17), or the floor probe refuses before any hook runs.
  msb start "$LIVE_CAGE" >/dev/null
  msb exec "$LIVE_CAGE" -u root -- /usr/sbin/sysctl -w fs.protected_hardlinks=1 >/dev/null
  msb exec "$LIVE_CAGE" -- /usr/local/bin/init-rip-cage.sh >"$WORK/closed-init.log" 2>&1
  CLOSED_RC=$?
  LOGC=$(msb exec "$LIVE_CAGE" -- cat "$HOOKLOG" 2>/dev/null)
  if [[ "$CLOSED_RC" -ne 0 ]] && grep -q "init hook 10-refuse refused the boot" "$WORK/closed-init.log"; then
    pass "init exited ${CLOSED_RC} naming the refusing hook"
  else
    fail "init exited ${CLOSED_RC} without naming the refusing hook"
    tail -10 "$WORK/closed-init.log" >&2
  fi
  if grep -qx 10-refuse <<<"$LOGC" && ! grep -qx 20-after <<<"$LOGC"; then
    pass "the refusing hook ran and no later hook did"
  else
    fail "hook log after a refusal: $(paste -sd' ' <<<"$LOGC")"
  fi
  if ! grep -q "Initialization complete" "$WORK/closed-init.log"; then
    pass "init never reached 'Initialization complete'"
  else
    fail "init completed after a refusing hook"
  fi
  drop_cage
fi

# --------------------------------------------------------------------------
echo ""
echo "=== H3: an agent-writable hook folder or hook fails the floor probe ==="
D="$WORK/writable"
hook "$D" 50-mine "echo 50-mine >> ${HOOKLOG}"
cat > "$D/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
RUN mkdir -p /etc/rip-cage/init.d && chmod 0777 /etc/rip-cage/init.d
COPY --chmod=0555 --chown=agent:agent hooks/50-mine /etc/rip-cage/init.d/50-mine
USER agent
DOCKER
WR_TAG="rip-cage-x-inithooks-writable:1"
if ! build_extension writable "$WR_TAG"; then
  fail "building/loading the writable-hook image failed"
  tail -20 "$WORK/writable-build.log" >&2
else
  boot_cage writable "$WR_TAG"
  if [[ "$UP_RC" -ne 0 ]]; then
    pass "rc up exited ${UP_RC} (non-zero) on the writable-hook image"
  else
    fail "rc up exited 0 with an agent-writable hook folder and hook"
  fi
  if grep -q '^FAIL: floor: guard-file /etc/rip-cage/init.d$' "$WORK/writable-up.log" \
     || grep -q '^FAIL: floor: guard-file /etc/rip-cage/init.d ' "$WORK/writable-up.log"; then
    pass "the floor probe names the writable hook folder"
  else
    fail "no 'FAIL: floor: guard-file /etc/rip-cage/init.d' line"
    grep -E '^FAIL|floor' "$WORK/writable-up.log" | head -10 >&2
  fi
  if grep -q '^FAIL: floor: guard-file /etc/rip-cage/init.d/50-mine' "$WORK/writable-up.log"; then
    pass "the floor probe names the agent-owned hook"
  else
    fail "no 'FAIL: floor: guard-file /etc/rip-cage/init.d/50-mine' line"
  fi
  if grep -q "Refusing to start the agent shell" "$WORK/writable-up.log"; then
    pass "the refusal came from the floor probe"
  else
    fail "no floor-probe refusal line -- the assertions above are vacuous"
    tail -15 "$WORK/writable-up.log" >&2
  fi
  if ! grep -q 50-mine <<<"$(msb exec "$LIVE_CAGE" -- cat "$HOOKLOG" 2>/dev/null)"; then
    pass "the writable hook never ran"
  else
    fail "the writable hook ran before the floor refused"
  fi
  drop_cage
fi

# --------------------------------------------------------------------------
echo ""
echo "=== H4: a descriptor still carrying tools[].init (retired, rip-cage-n7kw.12.7) ==="
# Build time: rc-boot-merge refuses a fragment carrying init, pointing to the hook folder.
D="$WORK/stray"
mkdir -p "$D"
echo '{"tools":[{"name":"strayinit","init":"echo stray-init-ran >> '"${HOOKLOG}"'"}]}' > "$D/frag.json"
cat > "$D/Dockerfile.merge" <<DOCKER
FROM ${BASE_TAG}
USER root
COPY frag.json /tmp/frag.json
RUN rc-boot-merge /tmp/frag.json
DOCKER
if docker build --progress=plain -f "$D/Dockerfile.merge" -t rip-cage-x-inithooks-merge:1 "$D" >"$WORK/stray-merge.log" 2>&1; then
  docker image rm -f rip-cage-x-inithooks-merge:1 >/dev/null 2>&1
  fail "rc-boot-merge accepted a fragment carrying tools[].init at build time"
else
  if grep -q '/etc/rip-cage/init.d' "$WORK/stray-merge.log"; then
    pass "rc-boot-merge refused the fragment at image build, pointing to /etc/rip-cage/init.d"
  else
    fail "the build failed but the message did not point to /etc/rip-cage/init.d"
    tail -8 "$WORK/stray-merge.log" >&2
  fi
fi
# Boot time: an image built before the refusal (the descriptor written directly) boots; init
# ignores the field with one WARNING and never runs it.
cat > "$D/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
RUN jq '.tools += [{"name":"strayinit","init":"echo stray-init-ran >> ${HOOKLOG}"}]' /etc/rip-cage/boot.json > /tmp/b.json \\
    && cat /tmp/b.json > /etc/rip-cage/boot.json && rm -f /tmp/b.json
USER agent
DOCKER
STRAY_TAG="rip-cage-x-inithooks-stray:1"
if ! build_extension stray "$STRAY_TAG"; then
  fail "building/loading the stray-init image failed"
  tail -20 "$WORK/stray-build.log" >&2
else
  boot_cage stray "$STRAY_TAG"
  if grep -q "Initialization complete" "$WORK/stray-up.log"; then
    pass "init booted past a stray tools[].init"
  else
    fail "init did not complete with a stray tools[].init (rc up exit ${UP_RC})"
    tail -15 "$WORK/stray-up.log" >&2
  fi
  if grep -q "WARNING: the boot descriptor's tools\[\].init for 'strayinit' is ignored" "$WORK/stray-up.log"; then
    pass "init printed the WARNING naming the tool"
  else
    fail "no stray-init WARNING in the boot transcript"
  fi
  if ! grep -q stray-init-ran <<<"$(msb exec "$LIVE_CAGE" -- cat "$HOOKLOG" 2>/dev/null)"; then
    pass "the stray init command never ran"
  else
    fail "the stray init command ran"
  fi
  drop_cage
fi

echo ""
echo "=== test-init-hooks.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

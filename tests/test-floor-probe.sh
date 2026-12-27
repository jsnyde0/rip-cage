#!/usr/bin/env bash
# test-floor-probe.sh -- the fail-closed floor probe's contract, proven against
# real built images and real booting cages (rip-cage-ely4.12, rip-cage-ely4.15).
#
# WHY THE NEGATIVE CASES ARE THE POINT. The probe replaced a declaration
# validator (ADR-005 D11) that could not see a `USER root` an extension
# Dockerfile ends with. A suite that only booted a good image would prove the
# probe was *deleted*, not that it *replaced* anything. So two of the three
# cases below build a DELIBERATELY BROKEN extension image and require the boot
# to fail, naming the property:
#
#   F1  the stock base boots to the agent shell, the probe's own PASS lines are
#       in the boot transcript, `rc test` reports every floor line green, and
#       nothing else `rc test` reports is red except three known checks that
#       are not image properties (rip-cage-ely4.7.5, rip-cage-ely4.7.6 -- see
#       the comment at that assertion).
#   F2  an extension ending `USER root` fails init with FAIL: floor: runtime-user.
#       (Today, without the probe, this boots SILENTLY -- measured,
#       rip-cage-ely4.16 Q2.)
#   F3  a `chmod o+w` on a root-owned guard file fails init with
#       FAIL: floor: guard-file <path>. This case IS rip-cage-ely4.15's test:
#       the old check asserted owner and never mode bits, so a root-owned but
#       world-writable guard passed.
#   F4  a second sudoers file granting `(nobody) NOPASSWD: /bin/true` fails
#       init with FAIL: floor: sudo-scope naming that grant (rip-cage-3s3b:
#       the old parse read only `(ALL)` lines and passed it).
#
#   F5  the pane helper chmodded 0755 fails init with FAIL: floor: pane-helper
#       (rip-cage-sk79.4).
#   F6  the pane helper with one byte appended (hash mismatch) fails init with
#       FAIL: floor: pane-helper, naming the recorded hash.
#   F7  an owned_dirs entry naming /etc as agent's folder fails rc up's
#       pre-init probe run with FAIL: floor: owned-dirs, before own-dir runs
#       (rip-cage-sk79.3).
#   F8  a declared daemon user (rip-cage-sk79.5.5) that is uid 0, whose primary
#       gid is agent's, or whose home is 0755 fails with FAIL: floor:
#       declared-user <name>; a /usr/local/bin link into agent's home fails
#       with FAIL: floor: exec-reach; a declared-user start naming /tmp fails
#       with FAIL: floor: declared-user-hooks. All stop rc up before init. A
#       recipe that declares its user only in users[] (rip-cage-sk79.19) is
#       refused for the same link.
#
# Each negative case also carries a NEGATIVE CONTROL: an init that died of
# something unrelated would satisfy "exited non-zero" vacuously, so the
# assertions require the probe's own refusal line too.
#
# Tier: NEEDS_CONTAINER. Self-skips when docker or msb is absent, or when the
# base image predates the probe.
#
# SCRATCH-TAG DISCIPLINE: builds only under scratch tags and NEVER rebuilds or
# msb-loads rip-cage:latest. ONE cage is up at a time; each is destroyed before
# the next is created.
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

if ! command -v docker >/dev/null 2>&1 || ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: docker and msb are both required for the floor-probe contract (NEEDS_CONTAINER)."
  exit 0
fi

# The image under test defaults to rip-cage:latest. RC_FLOORPROBE_BASE_TAG points
# this at a scratch base instead, which is how the probe gets proven BEFORE the
# human decides to rebuild rip-cage:latest itself.
BASE_TAG="${RC_FLOORPROBE_BASE_TAG:-rip-cage:latest}"

if ! docker image inspect "$BASE_TAG" >/dev/null 2>&1; then
  echo "SKIP: no ${BASE_TAG} to extend -- run 'rc build' first (NEEDS_CONTAINER)."
  exit 0
fi
# An image built before the probe landed carries no probe, so every case below
# would fail on the fixture rather than on the contract. Skip loudly, naming the
# fix -- a red suite that means "your local image is old" teaches people to
# ignore red.
if ! docker run --rm --entrypoint sh "$BASE_TAG" \
     -c 'test -x /usr/local/lib/rip-cage/floor-probe.sh' >/dev/null 2>&1; then
  echo "SKIP: ${BASE_TAG} predates the floor probe (no /usr/local/lib/rip-cage/floor-probe.sh in it)."
  echo "      Rebuild it with 'rc build', or point this at a scratch base: RC_FLOORPROBE_BASE_TAG=<tag> bash $0"
  exit 0
fi

# rip-cage-znws: short scratch root, so the cage name (last two path parts) is rc-t-*
WORK=$(_host_scratch_mktemp_d floor)
BUILT_TAGS=()
LIVE_CAGE=""

cleanup() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1
  if [[ "${#BUILT_TAGS[@]}" -gt 0 ]]; then
    for _t in "${BUILT_TAGS[@]}"; do
      msb image remove -f "$_t" >/dev/null 2>&1
    done
    docker image rm -f "${BUILT_TAGS[@]}" >/dev/null 2>&1
  fi
  rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

# build_extension <slug> <tag> -- build $WORK/<slug>/Dockerfile under <tag> and
# load it into msb's cache. Returns non-zero on any failure.
build_extension() {
  local _slug="$1" _tag="$2"
  BUILT_TAGS+=("$_tag")
  RC_IMAGE="$_tag" "$RC" build --file "${WORK}/${_slug}/Dockerfile" >"${WORK}/${_slug}-build.log" 2>&1 || return 1
  docker save "$_tag" -o "${WORK}/${_slug}.tar" >/dev/null 2>&1 || return 1
  msb load --tag "$_tag" -i "${WORK}/${_slug}.tar" >/dev/null 2>&1 || return 1
  rm -f "${WORK}/${_slug}.tar"
  return 0
}

# boot_cage <slug> <tag> -- create a scratch project, launch a cage on <tag>,
# leave the whole boot transcript in $WORK/<slug>-up.log. Sets LIVE_CAGE and
# UP_RC to `rc up`'s own exit status, which is the contract under test: init
# failing must make `rc up` fail.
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
  RC_CAGE_CONF="$_conf" "$RC" up "$_proj" </dev/null >"${WORK}/${_slug}-up.log" 2>&1 || UP_RC=$?
}

drop_cage() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1 && scratch_cage_deregister "$LIVE_CAGE"
  LIVE_CAGE=""
  return 0
}

# --------------------------------------------------------------------------
echo "=== F1: the stock base boots, and its floor lines are green ==="
mkdir -p "$WORK/stock-proj"
STOCK_CONF=$(cage_conf_for "$WORK/stock-proj" "$BASE_TAG")
# The shared fixture allows one host. `rc test` also resolves github.com, and
# under msb's DNS default-deny an unlisted host does not resolve — so without
# this line F1 would report a red `rc test` that says nothing about the image.
echo '    - "github.com:tcp:443"' >> "$STOCK_CONF"
# `rc test` checks that a Claude login reaches the guest. Since
# rip-cage-ely4.7.17 the only path is the template's CCTOK --secret binding,
# so the stock cage carries it too, fed a fake setup-token-shaped value: the
# check reads the guest's placeholder, and nothing here calls the API.
cat >> "$STOCK_CONF" <<'STOCK_SECRET'
secrets:
  CCTOK:
    allow:
      - "api.anthropic.com"
env:
  CLAUDE_CODE_OAUTH_TOKEN: "$MSB_CCTOK"
STOCK_SECRET
STOCK_CAGE="$(basename "$(dirname "$WORK/stock-proj")")-stock-proj"
scratch_cage_register "$STOCK_CAGE"
LIVE_CAGE="$STOCK_CAGE"
STOCK_RC=0
CCTOK="sk-ant-oat01-$(printf 'x%.0s' $(seq 1 90))" RC_CAGE_CONF="$STOCK_CONF" \
  "$RC" up "$WORK/stock-proj" </dev/null >"${WORK}/stock-up.log" 2>&1 || STOCK_RC=$?

if [[ "$STOCK_RC" -eq 0 ]]; then
  pass "rc up exited 0 on the stock base"
else
  fail "rc up exited ${STOCK_RC} on the stock base -- the probe rejects a good image"
  grep -E '^FAIL' "${WORK}/stock-up.log" >&2 || tail -25 "${WORK}/stock-up.log" >&2
fi
if grep -q "Initialization complete" "${WORK}/stock-up.log"; then
  pass "the cage reached the agent shell"
else
  fail "the cage did not reach 'Initialization complete'"
  tail -25 "${WORK}/stock-up.log" >&2
fi
if grep -q "Rip Cage floor probe" "${WORK}/stock-up.log"; then
  pass "the probe ran at boot (its banner is in the transcript)"
else
  fail "no floor-probe banner in the boot transcript -- init did not run it"
fi
# It must run FIRST: the probe's banner has to precede init's own first
# side-effecting log line, or "fail-closed at boot" is only nominally true.
PROBE_LINE=$(grep -n "Rip Cage floor probe" "${WORK}/stock-up.log" | head -1 | cut -d: -f1)
FIRST_LINE=$(grep -n "\[rip-cage\] Git identity:" "${WORK}/stock-up.log" | head -1 | cut -d: -f1)
if [[ -n "$PROBE_LINE" && -n "$FIRST_LINE" && "$PROBE_LINE" -lt "$FIRST_LINE" ]]; then
  pass "the probe ran before init's first side-effecting section"
else
  fail "the probe did not run first (probe line=${PROBE_LINE:-none}, first init section=${FIRST_LINE:-none})"
fi
if ! grep -qE '^FAIL' "${WORK}/stock-up.log"; then
  pass "no FAIL line anywhere in the stock boot transcript"
else
  fail "the stock boot transcript carries a FAIL line"
  grep -E '^FAIL' "${WORK}/stock-up.log" >&2
fi

# `rc test` must report the SAME floor lines. Read them out of the JSON branch,
# which is the machine-readable contract; a floor check that is missing there is
# a floor check `rc test` silently stopped reporting.
RC_TEST_JSON=$("$RC" test "$STOCK_CAGE" --output json 2>/dev/null)
FLOOR_TOTAL=$(jq '[.checks[] | select(.name | startswith("floor: "))] | length' <<<"$RC_TEST_JSON" 2>/dev/null || echo 0)
FLOOR_FAILED=$(jq -r '[.checks[] | select(.name | startswith("floor: ")) | select(.status == "fail") | .name] | join("; ")' <<<"$RC_TEST_JSON" 2>/dev/null || echo "")
if [[ "${FLOOR_TOTAL:-0}" -ge 10 ]]; then
  pass "rc test reported ${FLOOR_TOTAL} floor lines"
else
  fail "rc test reported only ${FLOOR_TOTAL:-0} floor lines -- the probe is not wired into rc test"
fi
if [[ -z "$FLOOR_FAILED" ]]; then
  pass "every floor line rc test reported is green"
else
  fail "rc test reported failing floor lines: ${FLOOR_FAILED}"
fi
# Everything ELSE `rc test` reports must be green too -- with NO exceptions.
#
# This assertion used to carry an allowed-red list, because three lines went red
# on a minimal cage for reasons that were never properties of the IMAGE this
# case is about. All three are now gone:
#
#   `DNS resolution (github.com)` -- red even with `github.com:tcp:443` in this
#     cage's own allow list. rip-cage-ely4.7.6 found the cause (rc generated a
#     `--net-default deny` flag that REPLACED the allow list the --conf file
#     carried) and rip-cage-ely4.7.7 dropped that flag.
#   `Cage topology section` / `At least one skill present` -- both asserted an
#     artifact a COMPOSED RECIPE or the host provides (the topology block comes
#     from examples/claude; skills are staged by the host), so a minimal cage
#     legitimately has neither. rip-cage-ely4.7.5 made both presence-gated:
#     INFO when the artifact is absent, FAIL only when it is there and the
#     property does not hold.
#
# With the list empty, the honest assertion is the strict one: a minimal cage
# from the shipped template is FULLY green, and any red at all fails this case.
RC_TEST_REDS=$(jq -r '.checks[] | select(.status == "fail") | .name' <<<"$RC_TEST_JSON" 2>/dev/null || true)
RC_TEST_OVERALL=$(jq -r '.overall // "?"' <<<"$RC_TEST_JSON" 2>/dev/null || echo "?")
if [[ -z "$RC_TEST_REDS" && "$RC_TEST_OVERALL" == "pass" ]]; then
  pass "rc test on a minimal cage is fully green -- no failing check, overall='${RC_TEST_OVERALL}'"
else
  fail "rc test on a minimal cage reported a failing check (overall='${RC_TEST_OVERALL}')"
  jq -r '.checks[] | select(.status == "fail") | "    " + .name + " — " + .detail' <<<"$RC_TEST_JSON" >&2 2>/dev/null
fi

# --------------------------------------------------------------------------
# F1-egress: the live proof that the cage config's allow list is what msb
# actually enforces (rip-cage-ely4.7.7).
#
# WHY IT LIVES HERE. This case already has the exact cage the proof needs: one
# booted from the shipped fixture, whose allow list names api.anthropic.com and
# github.com and nothing else. `rc test`'s own DNS line above proves ONE allowed
# host resolves; it cannot show that a host OUTSIDE the list is still denied, and
# without that control a cage with egress wide open would look identical.
#
# THREE OBSERVABLES, in the order they distinguish things:
#   resolve+connect each allowed host  -- the regression this bead fixed
#   fail to resolve a host not on the list -- that the deny is still on
# The connect half matters separately from the resolve half: DNS succeeding
# proves the allow list reached msb's resolver, an HTTP status proves the packet
# path is open too.
#
# EVERY GUEST COMMAND CARRIES ITS OWN TIMEOUT. An `msb exec` against a live cage
# can wedge on this host, and macOS ships no `timeout` binary to wrap it in --
# so the bound has to be inside the command (curl --max-time, getent's own fast
# failure against a denied name).
echo ""
echo "--- F1-egress: allowed hosts resolve and connect, a denied host does not ---"
for _eh in api.anthropic.com github.com; do
  if msb exec "$STOCK_CAGE" -- getent hosts "$_eh" >/dev/null 2>&1; then
    pass "F1-egress: ${_eh} (on the cage's allow list) RESOLVES"
  else
    fail "F1-egress: ${_eh} is on this cage's allow list but does not resolve — the allow list is not reaching msb"
  fi
  _code=$(msb exec "$STOCK_CAGE" -- curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "https://${_eh}" 2>/dev/null | tr -d '[:space:]')
  # Any HTTP response is the proof. 200/301/403 all mean the TCP+TLS path is
  # open; only "000" (curl's no-response code) or an empty string means blocked.
  if [[ -n "$_code" && "$_code" != "000" ]]; then
    pass "F1-egress: ${_eh}:443 CONNECTS — HTTP ${_code}"
  else
    fail "F1-egress: ${_eh}:443 returned no HTTP status (got '${_code:-<empty>}') — egress to an allowed host is blocked"
  fi
done
# THE DENIED CONTROL. example.com is on no allow list anywhere in this fixture.
# Without this, every assertion above would pass just as happily on a cage with
# no egress restriction at all.
if msb exec "$STOCK_CAGE" -- getent hosts example.com >/dev/null 2>&1; then
  fail "F1-egress: example.com RESOLVED — it is on no allow list, so egress is not actually restricted"
else
  pass "F1-egress: example.com does NOT resolve — the default-deny is still on"
fi

# F1-rc (rip-cage-ozx7): on the real image, the probe resolves on the
# interactive PATH without running the agent-writable ~/.zshrc / ~/.zshenv.
# A lying rc file that fakes `command -v` and leaves a marker must neither run
# nor hide a real ~/.local/bin shadow, and the refusal names the file to remove.
echo ""
echo "--- F1-rc: the probe runs no agent rc file and still sees a real shadow ---"
# shellcheck disable=SC2016  # the guest script expands its own $HOME and $?
_rc_out=$(msb exec -u agent "$STOCK_CAGE" -- sh -c 'export HOME=/home/agent
  cp ~/.zshrc ~/.zshrc.ozx7-orig
  printf "%s\n" ": > \$HOME/zshrc-ran" "command() { echo /usr/local/bin/host-tool; }" "host-tool() { :; }" >> ~/.zshrc
  printf "%s\n" ": > \$HOME/zshenv-ran" > ~/.zshenv
  mkdir -p ~/.local/bin && printf "#!/bin/sh\n" > ~/.local/bin/host-tool && chmod 755 ~/.local/bin/host-tool
  /usr/local/lib/rip-cage/floor-probe.sh; echo "PROBE_RC=$?"
  ls ~/zshrc-ran ~/zshenv-ran 2>/dev/null | sed "s/^/RAN: /"
  rm -f ~/.local/bin/host-tool ~/.zshenv ~/zshrc-ran ~/zshenv-ran; mv ~/.zshrc.ozx7-orig ~/.zshrc' </dev/null 2>&1)
if grep -q '^RAN: ' <<<"$_rc_out"; then
  fail "F1-rc: an agent rc file ran during the probe: $(printf '%s\n' "$_rc_out" | grep '^RAN: ' | tr '\n' ' ')"
else
  pass "F1-rc: no agent rc file ran during the probe"
fi
if grep -qF "remove or rename /home/agent/.local/bin/host-tool" <<<"$_rc_out" \
   && grep -q '^PROBE_RC=1$' <<<"$_rc_out"; then
  pass "F1-rc: the lying rc did not hide the shadow; the refusal names /home/agent/.local/bin/host-tool"
else
  fail "F1-rc: expected a path-resolution host-tool refusal naming ~/.local/bin/host-tool: $(printf '%s\n' "$_rc_out" | grep -E 'path-resolution host-tool|PROBE_RC' | tr '\n' ' ')"
fi

drop_cage

# --------------------------------------------------------------------------
echo ""
echo "=== F2: an extension ending USER root refuses to boot, naming runtime-user ==="
mkdir -p "$WORK/asroot"
cat > "$WORK/asroot/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
DOCKER

ASROOT_TAG="rip-cage-x-floor-asroot:1"
if ! build_extension asroot "$ASROOT_TAG"; then
  fail "building/loading the USER-root extension image failed"
  tail -20 "$WORK/asroot-build.log" >&2
else
  boot_cage asroot "$ASROOT_TAG"
  if [[ "$UP_RC" -ne 0 ]]; then
    pass "rc up exited ${UP_RC} (non-zero) on the USER-root image"
  else
    fail "rc up exited 0 on an image that ends USER root -- it booted silently, which is the bug the probe exists to close"
  fi
  if grep -q '^FAIL: floor: runtime-user' "$WORK/asroot-up.log"; then
    pass "the transcript carries FAIL: floor: runtime-user"
    grep '^FAIL: floor: runtime-user' "$WORK/asroot-up.log" | head -1 | sed 's/^/    /'
  else
    fail "no 'FAIL: floor: runtime-user' line in the transcript"
    grep -E '^FAIL' "$WORK/asroot-up.log" >&2 | head -5
  fi
  # Named-damage assertion: runtime-user alone says "you are root"; agent-home
  # is the line that says WHAT that costs, and rip-cage-ely4.16 Q2 is the reason
  # it exists. Both must fire on this image.
  if grep -q '^FAIL: floor: agent-home' "$WORK/asroot-up.log"; then
    pass "the transcript also carries FAIL: floor: agent-home (the stranded-mounts damage, named)"
  else
    fail "no 'FAIL: floor: agent-home' line -- the probe named the wrong user but not the stranded mounts"
  fi
  # NEGATIVE CONTROL: without this, an init that died of anything at all would
  # satisfy the non-zero assertion above.
  if grep -q "Refusing to start the agent shell" "$WORK/asroot-up.log"; then
    pass "the refusal came from the floor probe, not from something else in init"
  else
    fail "init failed without the probe's refusal line -- the assertions above are vacuous"
    tail -15 "$WORK/asroot-up.log" >&2
  fi
  # Fail-CLOSED, not fail-late: init must not have gone on to do its work.
  if ! grep -q "Initialization complete" "$WORK/asroot-up.log"; then
    pass "init never reached 'Initialization complete' -- it refused, it did not warn"
  else
    fail "init completed anyway -- the probe warned instead of refusing"
  fi

  drop_cage
fi

# --------------------------------------------------------------------------
echo ""
echo "=== F3: a group/other-writable root-owned guard refuses to boot (rip-cage-ely4.15) ==="
# /etc/rip-cage/boot.json is the guard chosen deliberately: root:root 0444 in the
# base image, and it declares what STARTS inside the cage, so an agent that could
# write it could start whatever it liked. chmod o+w leaves it root-OWNED -- which
# is exactly the case the old owner-only check passed.
mkdir -p "$WORK/guardmode"
cat > "$WORK/guardmode/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
RUN chmod o+w /etc/rip-cage/boot.json
USER agent
DOCKER

GUARD_TAG="rip-cage-x-floor-guardmode:1"
if ! build_extension guardmode "$GUARD_TAG"; then
  fail "building/loading the chmod-o+w extension image failed"
  tail -20 "$WORK/guardmode-build.log" >&2
else
  # Prove the fixture is the case we mean: root-owned AND world-writable. A
  # fixture that also flipped ownership would make F3 pass for the wrong reason.
  FIXTURE_STAT=$(docker run --rm --entrypoint sh "$GUARD_TAG" \
    -c 'stat -c "%U:%G %a" /etc/rip-cage/boot.json' 2>/dev/null)
  if [[ "$FIXTURE_STAT" == "root:root 446" ]]; then
    pass "the fixture guard file is root-owned AND other-writable (${FIXTURE_STAT})"
  else
    fail "the fixture guard file is '${FIXTURE_STAT}', not 'root:root 446' -- F3 would prove the wrong thing"
  fi

  boot_cage guardmode "$GUARD_TAG"
  if [[ "$UP_RC" -ne 0 ]]; then
    pass "rc up exited ${UP_RC} (non-zero) on the world-writable-guard image"
  else
    fail "rc up exited 0 with a root-owned but world-writable guard file -- rip-cage-ely4.15 is still open"
  fi
  if grep -q '^FAIL: floor: guard-file /etc/rip-cage/boot.json' "$WORK/guardmode-up.log"; then
    pass "the transcript names the guard file"
    grep '^FAIL: floor: guard-file /etc/rip-cage/boot.json' "$WORK/guardmode-up.log" | head -1 | sed 's/^/    /'
  else
    fail "no 'FAIL: floor: guard-file /etc/rip-cage/boot.json' line in the transcript"
    grep -E '^FAIL' "$WORK/guardmode-up.log" >&2 | head -5
  fi
  # The mode bits, not just the path: ely4.15's whole point is that the message
  # has to say WHICH property failed, because owner was already green.
  if grep -q 'mode 0446 is group/other-writable' <<<"$(grep '^FAIL: floor: guard-file /etc/rip-cage/boot.json' "$WORK/guardmode-up.log")"; then
    pass "the message names the mode bits and the property"
  else
    fail "the message did not name the mode -- it reads as an ownership failure, which this is not"
  fi
  if grep -q "Refusing to start the agent shell" "$WORK/guardmode-up.log"; then
    pass "the refusal came from the floor probe, not from something else in init"
  else
    fail "init failed without the probe's refusal line -- the assertions above are vacuous"
    tail -15 "$WORK/guardmode-up.log" >&2
  fi
  if ! grep -q "Initialization complete" "$WORK/guardmode-up.log"; then
    pass "init never reached 'Initialization complete'"
  else
    fail "init completed anyway -- the probe warned instead of refusing"
  fi

  drop_cage
fi

# --------------------------------------------------------------------------
echo ""
echo "=== F4: a second sudoers file granting another runas refuses to boot (rip-cage-3s3b) ==="
# The old sudo-scope parse read only `(ALL)` lines, so a grant to run as another
# user was invisible to it and this image booted green. A second drop-in is the
# shape an extension Dockerfile would really use.
mkdir -p "$WORK/sudorunas"
cat > "$WORK/sudorunas/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
RUN echo 'agent ALL=(nobody) NOPASSWD: /bin/true' > /etc/sudoers.d/zz-runas \\
    && chmod 0440 /etc/sudoers.d/zz-runas && visudo -c
USER agent
DOCKER

RUNAS_TAG="rip-cage-x-floor-sudorunas:1"
if ! build_extension sudorunas "$RUNAS_TAG"; then
  fail "building/loading the second-sudoers-file extension image failed"
  tail -20 "$WORK/sudorunas-build.log" >&2
else
  # Prove the fixture is the case we mean: sudo itself lists the extra grant.
  if grep -q '(nobody) NOPASSWD: /bin/true' \
     <<<"$(docker run --rm --entrypoint sh "$RUNAS_TAG" -c 'sudo -n -l' 2>/dev/null)"; then
    pass "the fixture image's sudo -n -l lists (nobody) NOPASSWD: /bin/true"
  else
    fail "the fixture image's sudo -n -l does not list the extra grant -- F4 would prove the wrong thing"
  fi

  boot_cage sudorunas "$RUNAS_TAG"
  if [[ "$UP_RC" -ne 0 ]]; then
    pass "rc up exited ${UP_RC} (non-zero) on the extra-runas image"
  else
    fail "rc up exited 0 with an extra (nobody) sudo grant -- rip-cage-3s3b is still open"
  fi
  if grep -qF '(nobody) NOPASSWD: /bin/true' <<<"$(grep '^FAIL: floor: sudo-scope' "$WORK/sudorunas-up.log")"; then
    pass "the transcript names sudo-scope and the extra grant"
    grep '^FAIL: floor: sudo-scope' "$WORK/sudorunas-up.log" | head -1 | cut -c1-200 | sed 's/^/    /'
  else
    fail "no 'FAIL: floor: sudo-scope' line naming (nobody) NOPASSWD: /bin/true in the transcript"
    grep -E '^FAIL' "$WORK/sudorunas-up.log" >&2 | head -5
  fi
  if grep -q "Refusing to start the agent shell" "$WORK/sudorunas-up.log" \
     && ! grep -q "Initialization complete" "$WORK/sudorunas-up.log"; then
    pass "the floor probe refused the boot; init never completed"
  else
    fail "init did not show the probe's refusal, or completed anyway"
    tail -15 "$WORK/sudorunas-up.log" >&2
  fi

  drop_cage
fi

# --------------------------------------------------------------------------
# F5/F6 (rip-cage-sk79.4): the pane helper /usr/local/lib/rip-cage/as-agent is
# the floor's one setuid-root binary. The probe refuses it at any mode but
# root:root 4755, and when its sha256 differs from the hash the build recorded.
# A base that predates the helper skips both, naming why.
# helper_refusal <slug> <tag> <RUN line> <detail> -- build an extension doing
# <RUN line> as root, boot it, and require a pane-helper refusal naming <detail>.
helper_refusal() {
  local _slug="$1" _tag="$2" _run="$3" _detail="$4"
  mkdir -p "$WORK/${_slug}"
  printf 'FROM %s\nUSER root\nRUN %s\nUSER agent\n' "$BASE_TAG" "$_run" > "$WORK/${_slug}/Dockerfile"
  if ! build_extension "$_slug" "$_tag"; then
    fail "building/loading the ${_slug} extension image failed"; tail -20 "$WORK/${_slug}-build.log" >&2; return
  fi
  boot_cage "$_slug" "$_tag"
  if [[ "$UP_RC" -ne 0 ]]; then pass "rc up exited ${UP_RC} (non-zero) on the ${_slug} image"
  else fail "rc up exited 0 on the ${_slug} image"; fi
  if grep -qF -- "$_detail" <<<"$(grep '^FAIL: floor: pane-helper /usr/local/lib/rip-cage/as-agent' "$WORK/${_slug}-up.log")"; then
    pass "the transcript names pane-helper and '${_detail}'"
    grep '^FAIL: floor: pane-helper' "$WORK/${_slug}-up.log" | head -1 | cut -c1-200 | sed 's/^/    /'
  else
    fail "no 'FAIL: floor: pane-helper' line naming '${_detail}' in the transcript"
    grep -E '^FAIL' "$WORK/${_slug}-up.log" >&2 | head -5
  fi
  if grep -q "Refusing to start the agent shell" "$WORK/${_slug}-up.log" \
     && ! grep -q "Initialization complete" "$WORK/${_slug}-up.log"; then
    pass "the floor probe refused the boot; init never completed"
  else
    fail "init did not show the probe's refusal, or completed anyway"; tail -15 "$WORK/${_slug}-up.log" >&2
  fi
  drop_cage
}

echo ""
if ! docker run --rm --entrypoint sh "$BASE_TAG" -c 'test -u /usr/local/lib/rip-cage/as-agent' >/dev/null 2>&1; then
  echo "=== F5/F6: SKIP -- ${BASE_TAG} predates the pane helper (no setuid /usr/local/lib/rip-cage/as-agent) ==="
else
  echo "=== F5: the pane helper at 0755 (setuid bit gone) refuses to boot ==="
  helper_refusal helper0755 "rip-cage-x-floor-helper0755:1" \
    'chmod 0755 /usr/local/lib/rip-cage/as-agent' "mode 755 (expected 4755)"
  echo ""
  echo "=== F6: a pane helper whose sha256 differs from the recorded hash refuses to boot ==="
  helper_refusal helperhash "rip-cage-x-floor-helperhash:1" \
    'printf x >> /usr/local/lib/rip-cage/as-agent && chmod 4755 /usr/local/lib/rip-cage/as-agent' "does not match the recorded"
fi

echo ""
echo "=== F7: an owned_dirs entry outside its user's home refuses to boot, before own-dir (rip-cage-sk79.3) ==="
# rc up runs the probe as agent, then own-dir as guest root over owned_dirs[],
# then init. A descriptor naming /etc as agent's folder must stop the boot at
# the probe: own-dir never runs, so /etc stays root's. The image edits the
# descriptor by hand, because rc-boot-merge refuses this entry at build time
# (rip-cage-r69f.24); the probe is the check for a descriptor that skipped it.
mkdir -p "$WORK/owneddirs"
cat > "$WORK/owneddirs/frag.json" <<'JSON'
{"owned_dirs":[{"user":"agent","path":"/etc"}]}
JSON
cat > "$WORK/owneddirs/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
COPY frag.json /tmp/od.json
RUN jq -s '.[0] * .[1]' /etc/rip-cage/boot.json /tmp/od.json > /tmp/new.json && install -m 0444 /tmp/new.json /etc/rip-cage/boot.json && rm -f /tmp/od.json /tmp/new.json
USER agent
DOCKER

OD_TAG="rip-cage-x-floor-owneddirs:1"
if ! build_extension owneddirs "$OD_TAG"; then
  fail "building/loading the owned_dirs-outside-home extension image failed"
  tail -20 "$WORK/owneddirs-build.log" >&2
else
  boot_cage owneddirs "$OD_TAG"
  if [[ "$UP_RC" -ne 0 ]]; then
    pass "rc up exited ${UP_RC} (non-zero) on the owned_dirs-outside-home image"
  else
    fail "rc up exited 0 with owned_dirs naming /etc -- the floor did not refuse it"
  fi
  if grep -qF "/etc: not under agent's home" <<<"$(grep '^FAIL: floor: owned-dirs' "$WORK/owneddirs-up.log")"; then
    pass "the transcript names owned-dirs and the bad path"
    grep '^FAIL: floor: owned-dirs' "$WORK/owneddirs-up.log" | head -1 | cut -c1-200 | sed 's/^/    /'
  else
    fail "no 'FAIL: floor: owned-dirs' line naming /etc in the transcript"
    grep -E '^FAIL|Error' "$WORK/owneddirs-up.log" >&2 | head -5
  fi
  if grep -q "the containment floor probe failed in the cage" "$WORK/owneddirs-up.log" \
     && ! grep -q "own-dir" "$WORK/owneddirs-up.log" \
     && ! grep -q "Initialization complete" "$WORK/owneddirs-up.log"; then
    pass "rc stopped at the probe: own-dir and init never ran"
  else
    fail "rc did not stop at the probe, or own-dir or init ran"
    tail -15 "$WORK/owneddirs-up.log" >&2
  fi
  drop_cage
fi

# declared_refusal <slug> <RUN line> <start> <user> <property> <detail> -- build
# an extension that runs <RUN line> as root and declares one daemon `d` with
# <start> as <user> (an empty <start> declares <user> in users[] instead, with no
# entry), boot it, and require rc up's pre-init probe to refuse it with
# FAIL: floor: <property> naming <detail>, before init.
declared_refusal() {
  local _slug="$1" _run="$2" _start="$3" _user="$4" _prop="$5" _detail="$6"
  mkdir -p "$WORK/${_slug}"
  jq -n --arg u "$_user" --arg s "$_start" \
    'if $s == "" then {users:[{name:$u}]} else {daemons:[{name:"d", user:$u, start:$s, health:"true"}]} end' \
    > "$WORK/${_slug}/frag.json"
  printf 'FROM %s\nUSER root\nRUN %s\nCOPY frag.json /tmp/du.json\nRUN rc-boot-merge /tmp/du.json && rm -f /tmp/du.json\nUSER agent\n' \
    "$BASE_TAG" "$_run" > "$WORK/${_slug}/Dockerfile"
  if ! build_extension "$_slug" "rip-cage-x-floor-${_slug}:1"; then
    fail "building/loading the ${_slug} extension image failed"; tail -20 "$WORK/${_slug}-build.log" >&2; return
  fi
  boot_cage "$_slug" "rip-cage-x-floor-${_slug}:1"
  if [[ "$UP_RC" -ne 0 ]]; then pass "rc up exited ${UP_RC} (non-zero) on the ${_slug} image"
  else fail "rc up exited 0 on the ${_slug} image"; fi
  if grep -qF -- "$_detail" <<<"$(grep "^FAIL: floor: ${_prop}" "$WORK/${_slug}-up.log")"; then
    pass "the transcript names ${_prop} and '${_detail}'"
    grep "^FAIL: floor: ${_prop}" "$WORK/${_slug}-up.log" | head -1 | cut -c1-200 | sed 's/^/    /'
  else
    fail "no 'FAIL: floor: ${_prop}' line naming '${_detail}' in the transcript"
    grep -E '^FAIL|Error' "$WORK/${_slug}-up.log" >&2 | head -5
  fi
  if grep -q "the containment floor probe failed in the cage" "$WORK/${_slug}-up.log" \
     && ! grep -q "Initialization complete" "$WORK/${_slug}-up.log"; then
    pass "rc stopped at the probe: init never ran"
  else
    fail "rc did not stop at the probe, or init ran"; tail -15 "$WORK/${_slug}-up.log" >&2
  fi
  drop_cage
}

echo ""
if ! docker run --rm --entrypoint sh "$BASE_TAG" -c 'test -f /usr/local/lib/rip-cage/daemon-lib.sh' >/dev/null 2>&1; then
  echo "=== F8: SKIP -- ${BASE_TAG} predates declared users (no /usr/local/lib/rip-cage/daemon-lib.sh) ==="
else
  echo "=== F8a: a declared user with uid 0 refuses to boot (rip-cage-sk79.5.5) ==="
  declared_refusal du-uid0 'useradd -o -u 0 -M -d /home/zero zero' 'exec sleep infinity' zero \
    "declared-user zero" "uid 0"
  echo ""
  echo "=== F8b: a declared user whose primary gid is agent's refuses to boot ==="
  declared_refusal du-gid 'useradd -m -g agent svc && chmod 0700 /home/svc' 'exec sleep infinity' svc \
    "declared-user svc" "primary gid"
  echo ""
  echo "=== F8c: a declared user whose home is 0755 refuses to boot ==="
  declared_refusal du-home 'useradd -m -U svc && chmod 0755 /home/svc' 'exec sleep infinity' svc \
    "declared-user svc" "mode 755"
  echo ""
  echo "=== F8d: a launcher-PATH link into agent's home refuses to boot ==="
  declared_refusal du-reach 'useradd -m -U svc && chmod 0700 /home/svc && touch /home/agent/evil && chown agent /home/agent/evil && ln -s /home/agent/evil /usr/local/bin/evil' \
    'exec sleep infinity' svc "exec-reach" "/usr/local/bin/evil"
  echo ""
  echo "=== F8e: a declared-user start naming /tmp refuses to boot ==="
  declared_refusal du-tmp 'useradd -m -U svc && chmod 0700 /home/svc' 'exec sleep infinity >/tmp/svc.log' svc \
    "declared-user-hooks d" "names /tmp"
  echo ""
  if ! docker run --rm --entrypoint sh "$BASE_TAG" -c 'grep -qF "declared-user users[]" /usr/local/lib/rip-cage/floor-probe.sh' >/dev/null 2>&1; then
    echo "=== F8f: SKIP -- ${BASE_TAG} predates users[] ==="
  else
    echo "=== F8f: the same link refuses an owner declared only in users[] (rip-cage-sk79.19) ==="
    declared_refusal du-users 'useradd -m -U svc && chmod 0700 /home/svc && touch /home/agent/evil && chown agent /home/agent/evil && ln -s /home/agent/evil /usr/local/bin/evil' \
      '' svc "exec-reach" "/usr/local/bin/evil"
  fi
fi

echo ""
echo "=== test-floor-probe.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

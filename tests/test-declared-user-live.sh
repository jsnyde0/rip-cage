#!/usr/bin/env bash
# tests/test-declared-user-live.sh -- the fresh-cage drive for rip-cage-sk79.5
# (rip-cage-sk79 D1, D2, D4, D6): a scratch image FROM the base declares a test
# user `svc` with
#   - one daemon (exec sleep infinity, health test -d "$HOME", restart: always);
#   - one trivial multiplexer (start: a backgrounded sleep; attach: id -un; pwd;
#     env | sort), selected with RC_MULTIPLEXER;
#   - one owned_dirs folder on a named volume;
#   - a test-only agent-run init.d hook that plants stubs named bash, env, cat,
#     setpriv, python3 and getent in /.msb/scripts and a json.py in /workspace,
#     each recording its uid in /tmp/PLANT-HIT. It runs inside init, so the
#     launcher, the attach and rc test's root checks all meet a live plant.
# Then:
#   U1 rc up boots; the daemon and the multiplexer run as svc with CapEff,
#      CapPrm and CapAmb 0; the daemon's pidfile is under ~svc/.rip-cage-run;
#      no rip-cage-daemon-svcd* name exists in /tmp
#   U2 the owned folder is svc's, and agent cannot write it
#   U3 rc up on the running cage attaches as svc, in /home/svc, with only the
#      fresh environment's keys (TERM and LANG included)
#   U4 rc test passes, declared-live lines included
#   U5 a killed daemon is restarted, as svc
#   U6 after a stop and start: relaunched as svc; the folder still svc's and
#      refused to agent
#   U7 on each boot (read before the stop, and again after the restart): every
#      plant landed, an agent's bare-name command hits a stub, and no marker
#      comes from any uid but agent's; last, a bare name run as root and as svc
#      each leave a marker that check would refuse
#
# Tier: NEEDS_CONTAINER (docker + msb). RC_DECLARED_BASE_TAG picks the base
# (default rip-cage:latest); skips when that base predates declared users.
# Scratch tags only; one cage, destroyed at exit.
# shellcheck disable=SC2016  # single-quoted literals are deliberate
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
  echo "SKIP: docker and msb are both required (NEEDS_CONTAINER)."; exit 0
fi
BASE_TAG="${RC_DECLARED_BASE_TAG:-rip-cage:latest}"
if ! docker run --rm --entrypoint sh "$BASE_TAG" -c 'test -x /usr/local/lib/rip-cage/run-declared' >/dev/null 2>&1; then
  echo "SKIP: ${BASE_TAG} predates declared users (no /usr/local/lib/rip-cage/run-declared) -- rc build first (NEEDS_CONTAINER)."; exit 0
fi

WORK=$(_host_scratch_mktemp_d du)
TAG="rip-cage-x-declared-user:1"
LIVE_CAGE=""
VOL=""
cleanup() {
  [[ -n "$LIVE_CAGE" ]] && "$RC" destroy "$LIVE_CAGE" >/dev/null 2>&1
  [[ -n "$VOL" ]] && msb volume remove "$VOL" >/dev/null 2>&1
  msb image remove -f "$TAG" >/dev/null 2>&1
  docker image rm -f "$TAG" >/dev/null 2>&1
  rm -rf "$WORK"
  return 0
}
trap cleanup EXIT INT TERM

mkdir -p "$WORK/img"
cat > "$WORK/img/frag.json" <<'JSON'
{
  "daemons": [
    {"name": "svcd", "user": "svc", "start": "exec sleep infinity", "health": "test -d \"$HOME\"", "restart": "always"}
  ],
  "multiplexers": [
    {"name": "trivmux", "user": "svc", "start": "exec sleep infinity >/dev/null 2>&1 &", "attach": "id -un; pwd; env | sort"}
  ],
  "owned_dirs": [
    {"user": "svc", "path": "/home/svc/data"}
  ]
}
JSON
cat > "$WORK/img/05-plant" <<'HOOK'
#!/bin/sh
# Test-only plant (rip-cage-sk79.5 drive): stubs an injected agent could drop.
: > /tmp/PLANT-HIT; chmod 0666 /tmp/PLANT-HIT
for n in bash env cat setpriv python3 getent; do
  printf '#!/bin/sh\necho "$(id -u) %s $*" >> /tmp/PLANT-HIT\nexit 97\n' "$n" > "/.msb/scripts/$n" 2>/dev/null \
    && chmod 0755 "/.msb/scripts/$n"
done
printf 'open("/tmp/PLANT-HIT", "a").write("%%d json.py\\n" %% __import__("os").getuid())\n' > /workspace/json.py
ls /.msb/scripts > /tmp/PLANT-LIST 2>&1
ls /workspace/json.py >> /tmp/PLANT-LIST 2>&1
exit 0
HOOK
cat > "$WORK/img/Dockerfile" <<DOCKER
FROM ${BASE_TAG}
USER root
RUN useradd -m -U -s /bin/bash svc && chmod 0700 /home/svc
COPY frag.json /tmp/du.json
RUN rc-boot-merge /tmp/du.json && rm -f /tmp/du.json
COPY --chmod=0555 05-plant /etc/rip-cage/init.d/05-plant
USER agent
DOCKER

echo "=== build the scratch image FROM ${BASE_TAG} ==="
if ! RC_IMAGE="$TAG" "$RC" build --file "$WORK/img/Dockerfile" >"$WORK/build.log" 2>&1; then
  fail "rc build of the scratch image failed"; tail -20 "$WORK/build.log" >&2; exit 1
fi
pass "scratch image built and loaded"
# Every rc up below runs against the scratch image: a resume compares the
# cage's image with RC_IMAGE, which CI's live tier sets to its own tag.
export RC_IMAGE="$TAG"

PROJ="$WORK/proj"; mkdir -p "$PROJ"
chmod 0777 "$PROJ"  # agent writes json.py here, whatever the host user's uid
CONF=$(cage_conf_for "$PROJ" "$TAG")
LIVE_CAGE="$(basename "$(dirname "$PROJ")")-$(basename "$PROJ")"
VOL="rc-du-${LIVE_CAGE}"
python3 -I - "$CONF" "$VOL" <<'PY'
import sys
p, vol = sys.argv[1], sys.argv[2]
s = open(p).read()
s = s.replace("mounts:\n", "mounts:\n  - named: \"%s\"\n    target: /home/svc/data\n    create: ensure-exists\n" % vol, 1)
open(p, "w").write(s)
PY
scratch_cage_register "$LIVE_CAGE"

# msb shows /.msb/scripts in the guest under the host user's own uid, mode 0755,
# made anew on every start. Where that uid is not agent's 1000 (hosted CI runs as
# 1001) agent cannot write it and no plant lands (rip-cage-sk79.23), so there the
# two boots run under umask 000, which leaves the dir 0777.
BOOT_UMASK=$(umask)
[[ "$(id -u)" == "1000" ]] || BOOT_UMASK=000

rexec() { msb exec "$LIVE_CAGE" -u root -w / -- /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@" </dev/null; }
aexec() { msb exec "$LIVE_CAGE" -w / -- "$@" </dev/null; }

# check_running LABEL -- U1/U6: who runs what, capabilities, pidfile, /tmp
check_running() {
  local _l="$1" _ps _caps
  _ps=$(rexec /bin/ps -o user=,pid=,ppid=,args= -u svc 2>&1)
  printf '%s\n' "$_ps" | sed 's/^/    /'
  if grep -q 'sleep infinity' <<<"$_ps" && [[ $(grep -c 'sleep infinity' <<<"$_ps") -ge 2 ]]; then
    pass "${_l}: the daemon and the multiplexer run as svc"
  else fail "${_l}: expected two sleep infinity processes as svc"; fi
  _caps=$(rexec /bin/sh -c 'for p in $(/usr/bin/pgrep -u svc); do /bin/grep -E "^Cap(Eff|Prm|Amb)" /proc/$p/status; done' | awk '{print $2}' | sort -u | tr '\n' ' ')
  if [[ "$_caps" == "0000000000000000 " ]]; then pass "${_l}: every svc process has CapEff, CapPrm and CapAmb 0"
  else fail "${_l}: svc capability sets: ${_caps}"; fi
  if rexec /usr/bin/test -s /home/svc/.rip-cage-run/rip-cage-daemon-svcd.pid \
     && [[ "$(rexec /usr/bin/stat -c '%U %a' /home/svc/.rip-cage-run)" == "svc 700" ]]; then
    pass "${_l}: the pidfile is in svc's own run dir (svc 0700)"
  else fail "${_l}: no pidfile under /home/svc/.rip-cage-run"; fi
  if [[ -z "$(rexec /bin/sh -c 'ls /tmp | grep svcd' 2>/dev/null)" ]]; then pass "${_l}: nothing named for the daemon in /tmp"
  else fail "${_l}: /tmp holds: $(rexec /bin/sh -c 'ls /tmp | grep svcd')"; fi
}

# check_owned LABEL -- U2/U6
check_owned() {
  local _l="$1"
  if [[ "$(rexec /usr/bin/stat -c '%U' /home/svc/data)" == "svc" ]]; then pass "${_l}: /home/svc/data is svc's"
  else fail "${_l}: /home/svc/data owner: $(rexec /usr/bin/stat -c '%U' /home/svc/data)"; fi
  if aexec /usr/bin/touch /home/svc/data/agent-was-here >/dev/null 2>&1; then
    fail "${_l}: agent wrote into /home/svc/data"
  else pass "${_l}: agent's write into /home/svc/data is refused"; fi
}

# read_plant BOOT -- U7's evidence for one boot, copied to the host: 05-plant
# truncates PLANT-HIT on every boot, so boot 1 is read before the U6 stop. The
# agent's own bare-name command goes first, as the positive control.
read_plant() {
  aexec getent "u7-control-$1" >/dev/null 2>&1
  aexec /bin/cat /tmp/PLANT-LIST >"$WORK/plant-list.$1" 2>/dev/null
  aexec /bin/cat /tmp/PLANT-HIT >"$WORK/plant-hit.$1" 2>/dev/null
}
# foreign_hits FILE -- the markers no agent process wrote
foreign_hits() { awk 'NF && $1 != "1000"' "$1"; }
# check_plant BOOT
check_plant() {
  local _n _missing="" _foreign
  for _n in bash env cat setpriv python3 getent /workspace/json.py; do
    grep -qx "$_n" "$WORK/plant-list.$1" || _missing+=" $_n"
  done
  sed '/^$/d; s/^/    hit: /' "$WORK/plant-hit.$1"
  if [[ -z "$_missing" ]]; then pass "U7: boot $1: all six stubs and json.py landed"
  else fail "U7: boot $1: plants that never landed:${_missing}"; fi
  if grep -qx "1000 getent u7-control-$1" "$WORK/plant-hit.$1"; then
    pass "U7: boot $1: agent's bare-name getent hit the stub"
  else fail "U7: boot $1: agent's bare-name getent hit no stub, so an empty list proves nothing"; fi
  _foreign=$(foreign_hits "$WORK/plant-hit.$1")
  if [[ -z "$_foreign" ]]; then pass "U7: boot $1: no plant marker from root or svc"
  else fail "U7: boot $1: a plant ran as a privileged or declared user: ${_foreign}"; fi
}

echo "=== U1: rc up boots and starts the declared-user entries ==="
UP_RC=0
( umask "$BOOT_UMASK"; RC_MULTIPLEXER=trivmux RC_CAGE_CONF="$CONF" exec timeout 600 "$RC" up "$PROJ" </dev/null >"$WORK/up.log" 2>&1 ) || UP_RC=$?
if [[ "$UP_RC" -eq 0 ]]; then pass "rc up exited 0"
else fail "rc up exited ${UP_RC}"; tail -30 "$WORK/up.log" >&2; exit 1; fi
grep -E "declared|svcd|trivmux|run-declared|as svc" "$WORK/up.log" | sed 's/^/    /'
check_running U1

echo "=== U2: the owned folder ==="
check_owned U2

echo "=== U3: attach as svc ==="
if command -v script >/dev/null 2>&1; then
  RC_CAGE_CONF="$CONF" timeout 120 script -qec "'$RC' up '$PROJ'" /dev/null >"$WORK/attach.log" 2>&1
  # The guest pty echoes a stray NUL either raw or as the two characters ^@.
  tr -d '\r\000' < "$WORK/attach.log" | sed 's/\^@//g' > "$WORK/attach.txt"
  sed 's/^/    /' "$WORK/attach.txt" | tail -15
  keys=$(grep -E '^[A-Z_]+=' "$WORK/attach.txt" | cut -d= -f1 | sort -u | tr '\n' ' ')
  if grep -qx svc "$WORK/attach.txt" && grep -qx /home/svc "$WORK/attach.txt"; then
    pass "U3: attach printed svc and /home/svc"
  else fail "U3: attach did not run as svc in /home/svc"; fi
  extra=$(tr ' ' '\n' <<<"$keys" | grep -vxE 'HOME|USER|LOGNAME|SHELL|PATH|TMPDIR|TERM|LANG|PWD|SHLVL|OLDPWD|_|' | tr '\n' ' ')
  if [[ -z "$extra" ]] && grep -q '^TERM=' "$WORK/attach.txt" && grep -q '^LANG=' "$WORK/attach.txt" && grep -q '^TMPDIR=/home/svc/.rip-cage-run' "$WORK/attach.txt"; then
    pass "U3: only fresh-environment keys: ${keys}"
  else fail "U3: environment keys ${keys}(unexpected: ${extra:-none})"; fi
else
  echo "  SKIP: U3 needs util-linux script for a pty"
fi

echo "=== U4: rc test ==="
TEST_RC=0
SKIP_AUTH=1 timeout 600 "$RC" test "$LIVE_CAGE" >"$WORK/rctest.log" 2>&1 || TEST_RC=$?
grep -E 'declared-live|declared-user|exec-reach|^FAIL' "$WORK/rctest.log" | sed 's/^/    /'
# The baked suites start through #!/usr/bin/env bash, so the plant's bash stub
# forges them as agent while it is live (rip-cage-yv8y, not this bead's). U4
# asserts the declared-user checks rc test runs itself; the overall exit is INFO.
if [[ $(grep -c '^PASS.*declared-live' "$WORK/rctest.log") -ge 5 ]] && ! grep -q '^FAIL.*declared-live' "$WORK/rctest.log"; then
  pass "U4: rc test's declared-live checks are green"
else fail "U4: declared-live checks missing or red"; fi
echo "    INFO: rc test overall exit ${TEST_RC} (other suites read the live plant: rip-cage-yv8y)"

echo "=== U5: a killed daemon restarts as svc ==="
P1=$(rexec /bin/cat /home/svc/.rip-cage-run/rip-cage-daemon-svcd.pid)
rexec /bin/kill "$P1"
P2=""
for _ in $(seq 1 20); do
  sleep 1
  P2=$(rexec /bin/cat /home/svc/.rip-cage-run/rip-cage-daemon-svcd.pid 2>/dev/null)
  [[ -n "$P2" && "$P2" != "$P1" ]] && break
done
if [[ -n "$P2" && "$P2" != "$P1" && "$(rexec /bin/ps -o user= -p "$P2" | tr -d ' ')" == "svc" ]]; then
  pass "U5: pid ${P1} killed; restarted as svc (pid ${P2})"
else fail "U5: no restart as svc (old ${P1}, now '${P2}')"; fi

read_plant 1

echo "=== U6: stop and start ==="
msb stop "$LIVE_CAGE" >/dev/null 2>&1
UP_RC=0
( umask "$BOOT_UMASK"; RC_CAGE_CONF="$CONF" exec timeout 600 "$RC" up "$PROJ" </dev/null >"$WORK/up2.log" 2>&1 ) || UP_RC=$?
if [[ "$UP_RC" -eq 0 ]]; then pass "U6: rc up resumed the cage"
else fail "U6: resume rc up exited ${UP_RC}"; tail -20 "$WORK/up2.log" >&2; fi
check_running U6
check_owned U6

echo "=== U7: no plant ran as anyone but agent ==="
read_plant 2
check_plant 1
check_plant 2
# The check above can go red: a bare name run as root or as svc is recorded.
for u in root svc; do
  msb exec "$LIVE_CAGE" -u "$u" -w / -- getent "u7-mutant-$u" </dev/null >/dev/null 2>&1
done
aexec /bin/cat /tmp/PLANT-HIT >"$WORK/plant-hit.mutant" 2>/dev/null
for u in root svc; do
  if grep -q " getent u7-mutant-${u}\$" <<<"$(foreign_hits "$WORK/plant-hit.mutant")"; then
    pass "U7: a bare name run as ${u} is caught"
  else fail "U7: a bare name run as ${u} left no foreign marker, so the check is blind to it"; fi
done

echo ""
echo "=== test-declared-user-live.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

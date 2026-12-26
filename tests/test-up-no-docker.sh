#!/usr/bin/env bash
# shellcheck disable=SC2015  # A&&B||C pass/fail idiom
set -uo pipefail

# tests/test-up-no-docker.sh -- host-tier proof for rip-cage-sygz.4: `rc up`
# boots a cage from an image msb already holds with NO docker at all, and, when
# msb lacks it, pulls the published one with `msb image pull` (rip-cage-am8h).
#
# The REAL rc runs behind the fake msb (tests/_fake-runtime-lib.sh). "No
# docker" is a PATH with no `docker` binary on it (every other host tool is
# linked into a mirror dir), not only a stopped daemon; a second arm uses a
# fake docker whose daemon is down.
#
#   A1  docker absent, image cached in msb at rc's version -> cage created, no docker call
#   A2  docker absent, image absent from msb -> msb image pull of the published
#       image, tagged as rip-cage:latest in msb, cage created
#   A3  docker absent, msb holds the image at a different version -> the same pull
#   B1  docker daemon down, image cached in msb -> cage created
#   B2  docker daemon down, image absent from msb -> msb pull, cage created
#
# rip-cage-am8h: the msb pull of the published image.
#   F1  the first 3 pulls fail in transit -> retried, 4th lands, cage created
#   F2  negative control: every pull fails -> stops at RC_MSB_PULL_ATTEMPTS, no create
#   F3  a missing tag or a refused registry is not retried: one attempt, no create
#   F4  the pull lands but msb load of the tag fails -> refused, no create
#   F4b the pull lands but msb image save fails -> refused, no create
#   F5  RIP_CAGE_IMAGE_REGISTRY="" (build locally) with no docker -> today's
#       docker prerequisite message, no pull, no create
#   F6  docker usable -> docker pull as before, no msb image pull
#   F7  --dry-run with no docker -> the plan names the msb pull and no build
#       fallback, pulls nothing
#   F8  (rip-cage-50fg) a bad RC_MSB_PULL_ATTEMPTS or RC_MSB_PULL_RETRY_DELAY is
#       refused by name before any pull
#   F9  a full disk is not retried
#
# rip-cage-hzod: the image's boot descriptor is read from msb's copy.
#   C1  docker absent, RC_MULTIPLEXER=<declared> -> created with it, read via msb run
#   C2  negative control: an undeclared name is refused, naming what is declared
#   C3  RC_MULTIPLEXER unset -> the sole declared multiplexer is the default
#   C4  negative control: msb's copy has no descriptor -> "could not be read"
#   D1  docker info answers but docker run hangs -> bounded, falls back to msb
#
# rip-cage-dgwm: presence is judged by the config's own image: key.
#   E1  docker absent, config names an msb-only image under its own tag, msb
#       holds no rip-cage:latest, the image's version label differs from rc's
#       -> cage created, a version note only, no docker call
#   E2  negative control: that image absent from msb and `msb pull` fails, no
#       docker -> refused naming the image and how to load it, no docker
#       prerequisite, no create
#   E3  --dry-run, image absent -> the plan names an msb pull of that image,
#       no docker prerequisite, no create
#   E4  docker present, the config image absent, msb pull fails -> the same
#       refusal, no docker pull or build
#   E5  image absent, `msb pull` succeeds, no docker -> created

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

T=$(mktemp -d /tmp/rc-nodocker-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
LOG="${T}/calls.log"
: > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
trap 'rm -rf "$T" "$FAKE_BIN"' EXIT
rm -f "${FAKE_BIN}/docker"

# NODOCKER: every executable on the current PATH except docker (first wins).
NODOCKER="${T}/sysbin"
mkdir -p "$NODOCKER"
IFS=: read -r -a _path_dirs <<<"$PATH"
for _d in "${_path_dirs[@]}"; do
  [[ -d "$_d" ]] || continue
  for _f in "$_d"/*; do
    _n="${_f##*/}"
    [[ "$_n" == docker || -e "${NODOCKER}/${_n}" || ! -x "$_f" || -d "$_f" ]] && continue
    ln -s "$_f" "${NODOCKER}/${_n}"
  done
done
PATH_NODOCKER="${FAKE_BIN}:${NODOCKER}"
if env PATH="$PATH_NODOCKER" bash -c 'command -v docker' >/dev/null 2>&1; then
  echo "FAIL: the no-docker PATH still resolves docker"; exit 1
fi

# DOWNBIN: a docker whose daemon is down -- every call exits 1.
DOWNBIN="${T}/downbin"
mkdir -p "$DOWNBIN"
printf '#!/usr/bin/env bash\necho "docker $*" >> %q\nexit 1\n' "$LOG" > "${DOWNBIN}/docker"
chmod +x "${DOWNBIN}/docker"
PATH_DOWN="${FAKE_BIN}:${DOWNBIN}:${NODOCKER}"

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
unset RC_STATE_DIR RC_CAGE_CONF RC_IMAGE RC_MULTIPLEXER
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$T/ws/.git" "$T/conf" "$T/cwd"
: > "$T/ws/.git/config"

CONF="$T/conf/a.yaml"
{
  printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$T/ws"
  printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
} > "$CONF"

RC_VER=$(tr -d '[:space:]' < "${REPO_ROOT}/VERSION")
DIGEST="sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
export FAKE_MSB_INSPECT_FILE="$T/inspect.json"   # never written: no cage exists yet
export FAKE_MSB_IMAGE_LIST_FILE="$T/images.json"
export FAKE_MSB_IMAGE_INSPECT_FILE="$T/image-inspect.json"

image_cached() { # VERSION -- msb lists rip-cage:latest carrying that version label
  printf '[{"reference":"rip-cage:latest","digest":"%s"}]\n' "$DIGEST" > "$T/images.json"
  jq -n --arg v "$1" --arg dg "$DIGEST" \
    '{reference: "rip-cage:latest", digest: $dg, config: {labels: {"org.opencontainers.image.version": $v}}, layers: []}' \
    > "$T/image-inspect.json"
}
image_absent() {
  echo '[]' > "$T/images.json"
  rm -f "$T/image-inspect.json"
}

OUT=''; EX=0
run_up() { # PATH --|NAME=VALUE ARGS...   (NAME=VALUE is set for this run only)
  local _p="$1" _set="$2"; shift; shift
  [[ "$_set" != -- ]] || _set="PATH=$_p"
  : > "$LOG"
  OUT=$(cd "$T/cwd" && env PATH="$_p" "$_set" "$RC" "$@" 2>&1 </dev/null)
  EX=$?
}
created() { grep -q '^msb create' "$LOG"; }
docker_calls() { grep -c '^docker ' "$LOG" || true; }

echo "=== A: no docker binary on PATH ==="
image_cached "$RC_VER"
run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && created; then
  pass "A1: rc up created the cage from msb's cached image with no docker on PATH (exit ${EX})"
else
  fail "A1: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

PUB="ghcr.io/jsnyde0/rip-cage:${RC_VER}"
export RC_MSB_PULL_RETRY_DELAY=0
pulls() { grep -c '^msb image pull' "$LOG" || true; }
# The published image pulled, then given the name cages boot from, then booted.
# save and load run in one pipe, so which of the two logs first is not fixed.
line_of() { grep -n "$1" "$LOG" | tail -1 | cut -d: -f1; }
pulled_and_created() {
  local _pull _save _load _create
  _pull=$(line_of "^msb image pull .*${PUB}\$")
  _save=$(line_of "^msb image save .*${PUB}\$")
  _load=$(line_of '^msb load .*--tag rip-cage:latest$')
  _create=$(line_of '^msb create ')
  [[ -n "$_pull" && -n "$_save" && -n "$_load" && -n "$_create" ]] || return 1
  (( _pull < _save && _pull < _load && _save < _create && _load < _create ))
}

image_absent
run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && pulled_and_created && [[ "$(pulls)" -eq 1 ]]; then
  pass "A2: image absent from msb, no docker -> pulled with msb, tagged rip-cage:latest, cage created (exit ${EX})"
else
  fail "A2: exit ${EX}, pulls=$(pulls); log: $(cat "$LOG"); out: ${OUT}"
fi

image_cached "0.0.0-stale"
run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && pulled_and_created; then
  pass "A3: msb holds an image at another version, no docker -> pulled with msb, cage created (exit ${EX})"
else
  fail "A3: exit ${EX}, pulls=$(pulls); log: $(cat "$LOG"); out: ${OUT}"
fi

echo "=== B: docker installed, daemon down ==="
image_cached "$RC_VER"
run_up "$PATH_DOWN" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && created; then
  pass "B1: rc up created the cage from msb's cached image with the docker daemon down (exit ${EX}, docker calls: $(docker_calls))"
else
  fail "B1: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

image_absent
run_up "$PATH_DOWN" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && pulled_and_created && ! grep -qE '^docker (pull|build|tag|save)' "$LOG"; then
  pass "B2: image absent from msb, daemon down -> pulled with msb, cage created (exit ${EX})"
else
  fail "B2: exit ${EX}, pulls=$(pulls); log: $(cat "$LOG"); out: ${OUT}"
fi

echo "=== C: no docker, multiplexer read from msb's copy of the image (rip-cage-hzod) ==="
# The descriptor declares one multiplexer. The name is a test fixture; rc
# itself names none (ADR-005 D12).
export FAKE_MSB_BOOT_DESCRIPTOR_FILE="$T/boot.json"
printf '{"multiplexers":[{"name":"fakemux","start":"true","attach":"true"}]}\n' > "$FAKE_MSB_BOOT_DESCRIPTOR_FILE"
mux_label() { grep '^msb create' "$LOG" | grep -o 'rc.session.multiplexer=[^ ]*' | head -1; }

image_cached "$RC_VER"
RC_MULTIPLEXER=fakemux run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && created && [[ "$(mux_label)" == "rc.session.multiplexer=fakemux" ]] \
    && grep -q '^msb run .*rip-cage:latest.*/etc/rip-cage/boot.json' "$LOG"; then
  pass "C1: RC_MULTIPLEXER=fakemux honoured with no docker; descriptor read via msb run (exit ${EX})"
else
  fail "C1: exit ${EX}, created=$(created && echo yes || echo no), label='$(mux_label)'; out: ${OUT}"
fi

RC_MULTIPLEXER=undeclared run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && grep -q "does not declare it" <<<"$OUT" && grep -q "declares: fakemux" <<<"$OUT" && ! created; then
  pass "C2: negative control: an undeclared name is refused naming what the image declares (exit ${EX}), no create"
else
  fail "C2: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && created && [[ "$(mux_label)" == "rc.session.multiplexer=fakemux" ]]; then
  pass "C3: RC_MULTIPLEXER unset -> the image's sole declared multiplexer, read with no docker (exit ${EX})"
else
  fail "C3: exit ${EX}, created=$(created && echo yes || echo no), label='$(mux_label)'; out: ${OUT}"
fi

rm -f "$FAKE_MSB_BOOT_DESCRIPTOR_FILE"
RC_MULTIPLEXER=fakemux run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && grep -q "could not be read" <<<"$OUT" && ! created; then
  pass "C4: negative control: msb's copy has no descriptor -> 'could not be read' (exit ${EX}), no create"
else
  fail "C4: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi
printf '{"multiplexers":[{"name":"fakemux","start":"true","attach":"true"}]}\n' > "$FAKE_MSB_BOOT_DESCRIPTOR_FILE"

echo "=== D: docker daemon answers but its run hangs ==="
# `docker info` answers, so rc tries docker first; `docker run` never returns.
# The read must time out and fall back to msb's copy instead of hanging rc up.
HANGBIN="${T}/hangbin"
mkdir -p "$HANGBIN"
# shellcheck disable=SC2016  # expanded by the fake at call time
printf '#!/usr/bin/env bash\necho "docker $*" >> %q\n[[ "$1" == info ]] && exit 0\n[[ "$1" == run ]] && exec sleep 600\nexit 1\n' "$LOG" > "${HANGBIN}/docker"
chmod +x "${HANGBIN}/docker"
PATH_HANG="${FAKE_BIN}:${HANGBIN}:${NODOCKER}"
image_cached "$RC_VER"
_t0=$SECONDS
RC_DOCKER_READ_TIMEOUT=2 RC_MULTIPLEXER=fakemux run_up "$PATH_HANG" -- up --conf "$CONF" "$T/ws"
_dt=$(( SECONDS - _t0 ))
if [[ "$EX" -eq 0 ]] && created && [[ "$(mux_label)" == "rc.session.multiplexer=fakemux" ]] && (( _dt < 30 )) \
    && grep -q '^docker run' "$LOG"; then
  pass "D1: a hung docker run times out and the descriptor comes from msb (exit ${EX}, ${_dt}s)"
else
  fail "D1: exit ${EX}, ${_dt}s, created=$(created && echo yes || echo no), label='$(mux_label)'; out: ${OUT}"
fi
unset FAKE_MSB_BOOT_DESCRIPTOR_FILE

echo "=== E: the config's image: is the image rc judges (rip-cage-dgwm) ==="
# A tag rc build does not make. The name is a test fixture; rc names no image.
CIMG="example-derived:5b05d741"
CONF_E="$T/conf/e.yaml"
sed "s|^image: .*|image: ${CIMG}|" "$CONF" > "$CONF_E"
config_image_cached() { # VERSION -- msb lists only $CIMG, at that version label
  printf '[{"reference":"%s","digest":"%s"}]\n' "$CIMG" "$DIGEST" > "$T/images.json"
  jq -n --arg r "$CIMG" --arg v "$1" --arg dg "$DIGEST" \
    '{reference: $r, digest: $dg, config: {labels: {"org.opencontainers.image.version": $v}}, layers: []}' \
    > "$T/image-inspect.json"
}

config_image_cached "0.0.0-base-it-was-built-on"
run_up "$PATH_NODOCKER" -- up --conf "$CONF_E" "$T/ws"
if [[ "$EX" -eq 0 ]] && created && ! grep -q 'rip-cage:latest' "$LOG" \
    && grep -q "'${CIMG}'.*0.0.0-base-it-was-built-on" <<<"$OUT"; then
  pass "E1: msb-only config image booted with no docker and no rip-cage:latest; version mismatch is a note (exit ${EX})"
else
  fail "E1: exit ${EX}, created=$(created && echo yes || echo no); log: $(cat "$LOG"); out: ${OUT}"
fi

image_absent
export FAKE_MSB_PULL_EXIT=1
run_up "$PATH_NODOCKER" -- up --conf "$CONF_E" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && grep -q "^msb pull ${CIMG}" "$LOG" && grep -q "'${CIMG}'" <<<"$OUT" \
    && grep -q "msb load --tag ${CIMG}" <<<"$OUT" && ! grep -q "docker' is required" <<<"$OUT"; then
  pass "E2: negative control: config image absent, msb pull fails -> refused naming it and how to load it (exit ${EX}), no create"
else
  fail "E2: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

run_up "$PATH_NODOCKER" -- up --dry-run --conf "$CONF_E" "$T/ws"
if [[ "$EX" -eq 0 ]] && ! created && ! grep -q '^msb pull' "$LOG" && grep -q "Would pull ${CIMG} with msb" <<<"$OUT" \
    && ! grep -q "docker' is required" <<<"$OUT"; then
  pass "E3: --dry-run plans an msb pull of the config image and pulls nothing (exit ${EX})"
else
  fail "E3: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi
run_up "$PATH_NODOCKER" -- --output json up --dry-run --conf "$CONF_E" "$T/ws"
if [[ "$EX" -eq 0 ]] && ! created \
    && grep '^{' <<<"$OUT" | tail -1 | jq -e --arg i "$CIMG" '.would_pull == true and .would_build_on_fail == false and .image == $i' >/dev/null 2>&1; then
  pass "E3b: --output json --dry-run plans an msb pull of the config image, no build fallback (exit ${EX})"
else
  fail "E3b: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

# A docker that answers and holds nothing: rc must not pull or build for a
# config image it does not make.
UPBIN="${T}/upbin"
mkdir -p "$UPBIN"
# shellcheck disable=SC2016  # expanded by the fake at call time
printf '#!/usr/bin/env bash\necho "docker $*" >> %q\n[[ "$1" == info ]] && exit 0\nexit 1\n' "$LOG" > "${UPBIN}/docker"
chmod +x "${UPBIN}/docker"
run_up "${FAKE_BIN}:${UPBIN}:${NODOCKER}" -- up --conf "$CONF_E" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && grep -q "msb load --tag ${CIMG}" <<<"$OUT" \
    && ! grep -qE '^docker (pull|build|buildx)' "$LOG"; then
  pass "E4: docker present, config image absent -> the same refusal, no docker pull or build (exit ${EX})"
else
  fail "E4: exit ${EX}, created=$(created && echo yes || echo no); log: $(cat "$LOG"); out: ${OUT}"
fi

export FAKE_MSB_PULL_EXIT=0
run_up "$PATH_NODOCKER" -- up --conf "$CONF_E" "$T/ws"
if [[ "$EX" -eq 0 ]] && created && grep -q "^msb pull ${CIMG}" "$LOG"; then
  pass "E5: config image absent, msb pull succeeds -> created with no docker (exit ${EX})"
else
  fail "E5: exit ${EX}, created=$(created && echo yes || echo no); log: $(cat "$LOG"); out: ${OUT}"
fi
unset FAKE_MSB_PULL_EXIT

echo "=== F: the msb pull of the published image (rip-cage-am8h) ==="
image_absent
FAKE_MSB_IMAGE_PULL_FAILS=3 run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && pulled_and_created && [[ "$(pulls)" -eq 4 ]] && grep -q "error decoding response body" <<<"$OUT"; then
  pass "F1: 3 transient failures are retried and named, the 4th pull lands, cage created (exit ${EX})"
else
  fail "F1: exit ${EX}, pulls=$(pulls); log: $(cat "$LOG"); out: ${OUT}"
fi

# "unknown" in a passing network error must not read as an unknown tag.
FAKE_MSB_IMAGE_PULL_STDERR="error: dns error: unknown host" RC_MSB_PULL_ATTEMPTS=5 FAKE_MSB_IMAGE_PULL_FAILS=999 run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && [[ "$(pulls)" -eq 5 ]] && grep -q "could not pull ${PUB}" <<<"$OUT" \
    && grep -q "again to resume the pull" <<<"$OUT"; then
  pass "F2: negative control: a pull that never lands stops at the bound (5 attempts, exit ${EX}), no create"
else
  fail "F2: exit ${EX}, pulls=$(pulls), created=$(created && echo yes || echo no); out: ${OUT}"
fi
RC_MSB_PULL_ATTEMPTS=2 FAKE_MSB_IMAGE_PULL_FAILS=999 run_up "$PATH_NODOCKER" -- --output json up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && grep -h '"code"' <<<"$OUT" | tail -1 | jq -e '.code == "IMAGE_PULL_FAILED"' >/dev/null 2>&1; then
  pass "F2b: the same failure under --output json carries code IMAGE_PULL_FAILED (exit ${EX})"
else
  fail "F2b: exit ${EX}; out: ${OUT}"
fi

for _perm in "error: registry error: OCI API errors: [OCI API error: manifest unknown]" \
             "error: registry error: Not authorized: url https://ghcr.io/v2/x/manifests/1"; do
  FAKE_MSB_IMAGE_PULL_STDERR="$_perm" FAKE_MSB_IMAGE_PULL_FAILS=999 run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
  if [[ "$EX" -ne 0 ]] && ! created && [[ "$(pulls)" -eq 1 ]] && grep -qF "$_perm" <<<"$OUT" \
      && grep -q "running rc up again will not help" <<<"$OUT" && ! grep -q "again to resume" <<<"$OUT"; then
    pass "F3: not retried, and says a rerun will not help:${_perm##*error: } (exit ${EX}), no create"
  else
    fail "F3: ${_perm}: exit ${EX}, pulls=$(pulls); out: ${OUT}"
  fi
done

FAKE_MSB_LOAD_EXIT=1 run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && [[ "$(pulls)" -eq 1 ]]; then
  pass "F4: pulled but the tag did not land -> refused (exit ${EX}), no create"
else
  fail "F4: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

FAKE_MSB_IMAGE_SAVE_EXIT=1 run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && grep -q '^msb image save' "$LOG" && grep -q "could not store it as 'rip-cage:latest'" <<<"$OUT"; then
  pass "F4b: pulled but msb image save failed -> refused (exit ${EX}), no create"
else
  fail "F4b: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

RIP_CAGE_IMAGE_REGISTRY="" run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && [[ "$(pulls)" -eq 0 ]] && grep -q "'docker' is required but not installed" <<<"$OUT"; then
  pass "F5: pull opted out, no docker -> the docker prerequisite message (exit ${EX}), no pull, no create"
else
  fail "F5: exit ${EX}, pulls=$(pulls); out: ${OUT}"
fi
RIP_CAGE_IMAGE_REGISTRY="" run_up "$PATH_DOWN" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && ! created && [[ "$(pulls)" -eq 0 ]] && grep -q "Docker daemon is not reachable" <<<"$OUT"; then
  pass "F5b: pull opted out, daemon down -> the daemon-unreachable message (exit ${EX}), no pull, no create"
else
  fail "F5b: exit ${EX}, pulls=$(pulls); out: ${OUT}"
fi

run_up "${FAKE_BIN}:${UPBIN}:${NODOCKER}" -- up --conf "$CONF" "$T/ws"
if grep -q "^docker pull ${PUB}" "$LOG" && [[ "$(pulls)" -eq 0 ]]; then
  pass "F6: docker answers -> docker pull, as before; msb is not asked to pull"
else
  fail "F6: exit ${EX}, pulls=$(pulls); log: $(cat "$LOG"); out: ${OUT}"
fi

run_up "$PATH_NODOCKER" -- up --dry-run --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 ]] && ! created && [[ "$(pulls)" -eq 0 ]] && grep -q "Would pull ${PUB} with msb" <<<"$OUT"; then
  pass "F7: --dry-run plans the msb pull and pulls nothing (exit ${EX})"
else
  fail "F7: exit ${EX}, pulls=$(pulls); out: ${OUT}"
fi
run_up "$PATH_NODOCKER" -- --output json up --dry-run --conf "$CONF" "$T/ws"
if [[ "$EX" -eq 0 && "$(pulls)" -eq 0 ]] \
    && grep '^{' <<<"$OUT" | tail -1 | jq -e --arg i "$PUB" '.would_pull == true and .would_build_on_fail == false and .image == $i' >/dev/null 2>&1; then
  pass "F7b: --output json --dry-run plans the pull with no build fallback (exit ${EX})"
else
  fail "F7b: exit ${EX}, pulls=$(pulls); out: ${OUT}"
fi

for _bad in RC_MSB_PULL_ATTEMPTS=0 RC_MSB_PULL_ATTEMPTS=many RC_MSB_PULL_RETRY_DELAY=soon RC_MSB_PULL_RETRY_DELAY=-1; do
  run_up "$PATH_NODOCKER" "$_bad" up --conf "$CONF" "$T/ws"
  if [[ "$EX" -ne 0 && "$(pulls)" -eq 0 ]] && ! created && grep -q "${_bad%%=*} must be .*(got '${_bad#*=}')" <<<"$OUT"; then
    pass "F8: ${_bad} is refused by name (exit ${EX}), no pull"
  else
    fail "F8: ${_bad}: exit ${EX}, pulls=$(pulls); out: ${OUT}"
  fi
done

FAKE_MSB_IMAGE_PULL_STDERR="error: No space left on device (os error 28)" FAKE_MSB_IMAGE_PULL_FAILS=999 run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 && "$(pulls)" -eq 1 ]] && ! created && grep -q "No space left" <<<"$OUT" && ! grep -q "will not help" <<<"$OUT"; then
  pass "F9: a full disk stops at the first attempt and is named (exit ${EX})"
else
  fail "F9: exit ${EX}, pulls=$(pulls); out: ${OUT}"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "${FAILURES} FAILURE(S)"; exit 1

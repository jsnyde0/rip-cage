#!/usr/bin/env bash
# shellcheck disable=SC2015  # A&&B||C pass/fail idiom
set -uo pipefail

# tests/test-up-no-docker.sh -- host-tier proof for rip-cage-sygz.4: `rc up`
# boots a cage from an image msb already holds with NO docker at all, and asks
# for docker only when msb lacks the image.
#
# The REAL rc runs behind the fake msb (tests/_fake-runtime-lib.sh). "No
# docker" is a PATH with no `docker` binary on it (every other host tool is
# linked into a mirror dir), not only a stopped daemon; a second arm uses a
# fake docker whose daemon is down.
#
#   A1  docker absent, image cached in msb at rc's version -> cage created, no docker call
#   A2  negative control: docker absent, image absent from msb -> today's
#       DOCKER_NOT_INSTALLED message, no msb create
#   A3  docker absent, msb holds the image at a different version -> docker
#       prerequisite (re-provisioning needs docker), no msb create
#   B1  docker daemon down, image cached in msb -> cage created
#   B2  negative control: docker daemon down, image absent from msb -> today's
#       "Docker daemon is not reachable" message, no msb create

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
run_up() { # PATH -- ARGS...
  local _p="$1"; shift; shift
  : > "$LOG"
  OUT=$(cd "$T/cwd" && env PATH="$_p" "$RC" "$@" 2>&1 </dev/null)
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

image_absent
run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && grep -q "'docker' is required but not installed" <<<"$OUT" && ! created; then
  pass "A2: image absent from msb, no docker -> the docker prerequisite message (exit ${EX}), no create"
else
  fail "A2: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

image_cached "0.0.0-stale"
run_up "$PATH_NODOCKER" -- up --conf "$CONF" "$T/ws"
if [[ "$EX" -ne 0 ]] && grep -q "'docker' is required but not installed" <<<"$OUT" && ! created; then
  pass "A3: msb holds an image at another version, no docker -> the docker prerequisite message (exit ${EX}), no create"
else
  fail "A3: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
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
if [[ "$EX" -ne 0 ]] && grep -q "Docker daemon is not reachable" <<<"$OUT" && ! created; then
  pass "B2: image absent from msb, daemon down -> the daemon-unreachable message (exit ${EX}), no create"
else
  fail "B2: exit ${EX}, created=$(created && echo yes || echo no); out: ${OUT}"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "${FAILURES} FAILURE(S)"; exit 1

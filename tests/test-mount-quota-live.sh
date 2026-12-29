#!/usr/bin/env bash
# tests/test-mount-quota-live.sh -- container-tier proof for rip-cage-p4ss.6
# and rip-cage-tfeb: a cage that keeps writing into the project stops at the
# quota= on the project's config line, and the host keeps the rest of its disk;
# the noexec and nodev of a map-form project line hold on rc's own mounts too.
#
# One scratch cage from the shipped template, its 20G turned down to 64M.
#   V1  rc up exits 0
#   V2  a 200 MiB write into /workspace, /workspace/.git and /workspace/.beads
#       each fails with "No space left on device"
#   V3  on the host each file is at most 64 MiB, and more than 40: the 40 MiB
#       that was in the project before the start did not count
#   V4  the same cage recreated with the project line in map form, noexec: true
#       and nodev: true: the guest lists both flags on /workspace/.git and
#       /workspace/.beads, and a script there does not run (it does in /tmp)
#
# No real credential is used (fake CCTOK of the setup-token shape).
# Image: RC_IMAGE, an explicit scratch tag, never rip-cage:latest.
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
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it."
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
T=$(_host_scratch_mktemp_d rc-live-quota)
[[ -n "$T" ]] || { echo "FATAL: no scratch dir"; exit 1; }
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/skills"
echo '{}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK BEADS_DIR BEADS_ACTOR

WS="${T}/ws"
mkdir -p "$WS/.beads"
git -C "$WS" init -q -b main
git -C "$WS" config user.email t@t
git -C "$WS" config user.name t
git -C "$WS" commit -q --allow-empty -m init
echo '{"dolt_mode":"embedded"}' > "$WS/.beads/metadata.json"
head -c 41943040 /dev/zero > "$WS/before.bin"

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
CONF="${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
sed -e 's#:/workspace:quota=20G"#:/workspace:quota=64M"#' \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$CONF"
grep -qF ':/workspace:quota=64M"' "$CONF" || { echo "FATAL: the template's project row has no quota=20G to turn down"; exit 1; }
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK" )

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE}"
g() {  # g <secs> <shell snippet> -- run as the agent in the guest
  perl -e 'alarm shift; exec @ARGV' "$1" msb exec "$NAME" -- bash -lc "$2" < /dev/null
}

if ! "$RC" up "$WS" < /dev/null > "${T}/up.log" 2>&1; then
  fail "V1 rc up" "log tail: $(tail -5 "${T}/up.log" | tr '\n' ' ')"
  echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1
fi
pass "V1 rc up exit 0"

for d in . .git .beads; do
  out=$(g 90 "cd /workspace/$d && LC_ALL=C dd if=/dev/zero of=fill.bin bs=1M count=200 2>&1; echo end")
  if grep -q 'No space left on device' <<<"$out" && grep -qx end <<<"$out"; then
    pass "V2 the write into ${d} hit the limit"
  else
    fail "V2 the write into ${d}" "out='$(tr '\n' ' ' <<<"$out")'"
  fi
  sz=0
  [[ -f "$WS/$d/fill.bin" ]] && sz=$(wc -c < "$WS/$d/fill.bin")
  if [[ "$sz" -le 67108864 && "$sz" -gt 41943040 ]]; then
    pass "V3 ${d} grew by $((sz / 1048576)) MiB on the host"
  else
    fail "V3 ${d}" "the host file is ${sz} bytes"
  fi
done

sed -i.bak "s#^  - \"${WS}:/workspace:quota=64M\"#  - {bind: \"${WS}\", target: /workspace, noexec: true, nodev: true}#" "$CONF"
grep -qF 'target: /workspace, noexec: true, nodev: true}' "$CONF" || { echo "FATAL: the project row did not change to map form"; exit 1; }
if ! "$RC" up --replace "$WS" < /dev/null > "${T}/up2.log" 2>&1; then
  fail "V4 rc up --replace with noexec and nodev" "log tail: $(tail -5 "${T}/up2.log" | tr '\n' ' ')"
else
  out=$(g 30 "grep ' /workspace' /proc/mounts
    for d in /tmp /workspace/.git /workspace/.beads; do
      printf '#!/bin/sh\necho ran\n' > \$d/x.sh; chmod +x \$d/x.sh; \$d/x.sh >/dev/null 2>&1; echo \"\$d=\$?\"
    done")
  echo "$out"
  grep -qx '/tmp=0' <<<"$out" || fail "V4 control: a script in /tmp runs" "out='$(tr '\n' ' ' <<<"$out")'"
  for d in .git .beads; do
    opts=$(awk -v m="/workspace/$d" '$2 == m { print "," $4 "," }' <<<"$out")
    if [[ "$opts" == *,noexec,* && "$opts" == *,nodev,* ]] && grep -qxF "/workspace/${d}=126" <<<"$out"; then
      pass "V4 ${d} is noexec and nodev in the guest, and a script there does not run"
    else
      fail "V4 ${d}" "mount options='${opts}' out='$(tr '\n' ' ' <<<"$out")'"
    fi
  done
fi

echo
if [[ "$FAILS" -gt 0 ]]; then echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1; fi
echo "ALL LIVE CHECKS PASSED"

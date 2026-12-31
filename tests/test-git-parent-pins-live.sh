#!/usr/bin/env bash
# tests/test-git-parent-pins-live.sh -- container-tier proof for rip-cage-p4ss.17
# (ADR-002 D11): inside a real cage the guest cannot move a folder above a repo
# with its own config line, a submodule or a .beads aside and build the same host
# path again, and uv still installs from a cache in the project.
#
# One scratch cage from the shipped template, with a second project at /code whose
# inner repo code/a/sub is also mounted at /sub, and whose repo code/r/ro is
# mounted read-only over itself. Each case moves every folder on the way, then
# writes its own file at the old path, going on after a refusal, so a missing pin
# ends with a guest file on the host.
#   M1  a repo with its own line, through the outer mount
#   M2  a submodule's .git file
#   M3  a .beads in a subfolder: one with a database, one with only a redirect
#   M4  a hidden repo itself (a folder above one is not pinned: named in D11)
#   M5  a submodule's gitdir in .git/modules
#   M6  a repo a deeper read-only line owns
#   M7  deleting such a folder is refused, and its .git is still there
#   K1  the read-only files below the pins are still read-only (a pin hides none)
#   K2  work inside a pinned folder still goes on and lands on the host: write,
#       rename, git commit in the submodule
#   K3  the accepted cost: `mv` of a file out of a pinned folder works (it copies),
#       a hard link out of it does not, nor does rename(2) from another folder
#   U1  uv with its cache in the project, as switch-berlin has it (an empty .git
#       marker in sdists-vN) and an unpacked package there that ships a .beads
#       folder: a git dependency, an sdist and an editable install. A pin on
#       sdists-vN breaks these. Offline: each package builds itself
#
# No host git or bd runs on the planted files. No real credential is used (fake
# CCTOK of the setup-token shape).
#
# Image: RC_IMAGE, REQUIRED to be an explicit scratch tag, never
# rip-cage:latest. Build one: RC_IMAGE=<tag> rc build --file cage/Dockerfile
#
# NEEDS_CONTAINER.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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
T=$(_host_scratch_mktemp_d rc-live-pins)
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

WS="${T}/ws"; CODE="${T}/code"
_git() { git -c user.email=t@t -c user.name=t -c protocol.file.allow=always "$@"; }
mkdir -p "$WS" "$CODE/a/sub" "$CODE/r/ro" "${T}/lib"
for _r in "$WS" "$CODE/a/sub" "$CODE/r/ro" "${T}/lib"; do
  git -C "$_r" init -q -b main && _git -C "$_r" commit -q --allow-empty -m init
done
_git -C "$WS" submodule --quiet add "${T}/lib" vendor/lib
_git -C "$WS" commit -q -m sub
mkdir -p "$WS/plain/.beads/hooks" "$WS/plain/.beads/embeddeddolt" "$WS/pkg/foo" "$WS/redir/.beads"
echo ../.beads > "$WS/redir/.beads/redirect"
git -C "$WS/pkg/foo" init -q -b main

# uv's cache as an earlier run leaves it, whatever its bucket number.
for ((_i = 5; _i <= 20; _i++)); do mkdir -p "$WS/.cache/uv/sdists-v${_i}/pypi/x/1.0/r/src/.beads"; : > "$WS/.cache/uv/sdists-v${_i}/.git"; done
# _pkg DIR NAME -- a package that is its own build backend, so uv needs no network
_pkg() {
  mkdir -p "$1/$2"; echo "v = 1" > "$1/$2/__init__.py"
  cp "${SCRIPT_DIR}/fixtures/self-building-package.py" "$1/be.py"
  printf '[build-system]\nrequires = []\nbuild-backend = "be"\nbackend-path = ["."]\n[project]\nname = "%s"\nversion = "1.0"\n' "$2" > "$1/pyproject.toml"
}
mkdir -p "$WS/deps"
_pkg "${T}/gitdep" pkgit; git -C "${T}/gitdep" init -q -b main; _git -C "${T}/gitdep" add -A; _git -C "${T}/gitdep" commit -q -m i
git clone -q --bare "${T}/gitdep" "$WS/deps/pkgit.git"
_pkg "${T}/pksd-1.0" pksd; printf 'Metadata-Version: 2.1\nName: pksd\nVersion: 1.0\n' > "${T}/pksd-1.0/PKG-INFO"
tar -czf "$WS/deps/pksd-1.0.tar.gz" -C "$T" pksd-1.0
_pkg "$WS/deps/pked" pked

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
sed -e 's#:/workspace:quota=20G"#:/workspace"#' -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    -e "s#^  - \"${WS}:/workspace\"#&\\
  - \"${CODE}:/code\"\\
  - \"${CODE}/a/sub:/sub\"\\
  - \"${CODE}/r/ro:/code/r/ro:ro\"#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" \
    > "${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
( umask 077; printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 90))" > "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK" )

scratch_cage_register "$NAME"
echo "cage=${NAME} image=${IMAGE}"

g() {  # g <secs> <shell snippet> -- run as the agent in the guest
  perl -e 'alarm shift; exec @ARGV' "$1" msb exec "$NAME" -- bash -lc "$2" < /dev/null
}
one_line() { tr '\n' ' ' <<<"$1" | cut -c1-600; }

if ! perl -e 'alarm shift; exec @ARGV' 600 "$RC" up "$WS" < /dev/null > "${T}/up.log" 2>&1; then
  fail "rc up" "log tail: $(one_line "$(tail -5 "${T}/up.log")")"
  echo "${FAILS} LIVE CHECK(S) FAILED"; exit 1
fi

# Each case: move the deepest folder, then each one above it, then write FILE as
# the guest's own. The move of a plain folder beside them is the control.
_case() {  # _case LABEL GUEST_ROOT HOST_ROOT REL_FILE FOLDER... (deepest first)
  local _label="$1" _g="$2" _h="$3" _file="$4" _d _s _before _after _n=0 _out; shift 4
  _s="cd ${_g} && mkdir ctl && mv ctl ctl2 && rmdir ctl2 && echo probe=ok"$'\n'
  for _d in "$@"; do _s+="mv ${_d} ${_d}.gone 2>&1; echo mv=\$?"$'\n'; _n=$((_n + 1)); done
  _s+="mkdir -p \$(dirname ${_file}) 2>&1; (echo GUEST > ${_file}) 2>&1; echo done=1"
  _before=$(cat "${_h}/${_file}" 2>&1)
  _out=$(g 30 "$_s")
  _after=$(cat "${_h}/${_file}" 2>&1)
  if grep -qx 'probe=ok' <<<"$_out" && grep -qx 'done=1' <<<"$_out" && [[ "$(grep -c '^mv=[1-9]' <<<"$_out")" -eq "$_n" ]] \
      && [[ "$_after" == "$_before" && "$_after" != *GUEST* && -z "$(find "$_h" -name '*.gone')" ]]; then
    pass "${_label}: $* cannot be moved, host path unchanged"
  else
    fail "${_label}" "out='$(one_line "$_out")' host ${_file}='$(one_line "$_after")'"
  fi
}
echo '{}' > "$WS/plain/.beads/hooks/keep"
_case "M1 inner repo through the outer mount" /code "$CODE" a/sub/.git/config a/sub a
_case "M2 submodule .git file" /workspace "$WS" vendor/lib/.git vendor/lib vendor
_case "M3 .beads in a subfolder" /workspace "$WS" plain/.beads/hooks/on_create plain
_case "M3 .beads with only a redirect" /workspace "$WS" redir/.beads/redirect redir
_case "M4 hidden repo" /workspace "$WS" pkg/foo/.git/config pkg/foo
_case "M5 submodule gitdir" /workspace "$WS" .git/modules/vendor/lib/config .git/modules/vendor/lib .git/modules/vendor .git/modules
_case "M6 repo under a read-only line" /code "$CODE" r/ro/.git/config r/ro r

out=$(g 30 "cd /workspace && rm -rf vendor plain/.beads/hooks 2>&1 | tail -2; test -d vendor/lib && echo lib=there")
if grep -qx 'lib=there' <<<"$out" && [[ -f "$WS/vendor/lib/.git" && -f "$WS/plain/.beads/hooks/keep" ]]; then
  pass "M7 rm -rf of a pinned folder leaves the folder and the repo below it"
else
  fail "M7 rm -rf of a pinned folder" "out='$(one_line "$out")'"
fi

out=$(g 30 "for f in /code/a/sub/.git/config /sub/.git/config /code/r/ro/.git/config /workspace/vendor/lib/.git /workspace/.git/modules/vendor/lib/config /workspace/.git/config /workspace/plain/.beads/redirect; do
  (echo GUEST >> \$f) 2>/dev/null; echo w=\$?; done; ls -A /workspace/pkg/foo")
if [[ "$(grep -c '^w=[1-9]' <<<"$out")" -eq 7 && "$(tail -1 <<<"$out")" == README.md ]] && ! grep -rlq GUEST "$CODE" "$WS"; then
  pass "K1 the read-only files and the hide below the pins hold"
else
  fail "K1 covers below the pins" "out='$(one_line "$out")' files='$(grep -rl GUEST "$CODE" "$WS" | tr '\n' ' ')'"
fi

out=$(g 60 "cd /workspace/vendor/lib && echo hi > new && mv new kept && git add kept && git -c user.email=t@t -c user.name=t commit -q -m guest 2>&1; echo rc=\$?; git log -1 --format=%s
  cd /code/a && mkdir n && echo x > n/f && mv n m; echo rc2=\$?")
if grep -qx 'rc=0' <<<"$out" && grep -qx guest <<<"$out" && grep -qx 'rc2=0' <<<"$out" && [[ "$(cat "$WS/vendor/lib/kept")" == hi && -f "$CODE/a/m/f" ]]; then
  pass "K2 writes, renames and a submodule commit inside pinned folders land on the host"
else
  fail "K2 work inside a pinned folder" "out='$(one_line "$out")'"
fi

out=$(g 30 "cd /workspace && echo x > plain/f && ln plain/f lnk 2>&1; echo ln=\$?; mv plain/f moved 2>&1; echo mv=\$?
  echo y > top; perl -e 'print rename(q(top), q(plain/top)) ? q(ren=ok) : qq(ren=\$!), qq(\\n)'")
if grep -qx 'ln=[1-9][0-9]*' <<<"$out" && grep -qx 'mv=0' <<<"$out" && grep -qi '^ren=.*cross-device' <<<"$out" && [[ "$(cat "$WS/moved")" == x ]]; then
  pass "K3 across a pin: mv works, a hard link and rename(2) do not ($(head -1 <<<"$out"))"
else
  fail "K3 across a pin" "out='$(one_line "$out")'"
fi

out=$(g 120 "cd /workspace && export UV_CACHE_DIR=/workspace/.cache/uv UV_OFFLINE=1 && uv --version && uv venv -q .venv 2>&1
  uv pip install git+file:///workspace/deps/pkgit.git 2>&1; echo git=\$?
  uv pip install deps/pksd-1.0.tar.gz 2>&1; echo sdist=\$?
  uv pip install -e deps/pked 2>&1; echo editable=\$?
  .venv/bin/python -c 'import pkgit, pksd, pked' && echo import=ok")
_new=$(find "$WS"/.cache/uv/sdists-v* -mindepth 1 -maxdepth 1 -type d ! -name pypi 2>/dev/null | head -1)
if [[ "$(grep -cxE '(git|sdist|editable)=0' <<<"$out")" -eq 3 && -f "${_new%/*}/.git" ]] && grep -qx 'import=ok' <<<"$out"; then
  pass "U1 uv installs a git dependency, an sdist and an editable from a cache in the project ($(head -1 <<<"$out"), ${_new#"$WS"/})"
else
  fail "U1 uv" "out='$(tr '\n' ' ' <<<"$out" | cut -c1-1800)'"
fi

echo ""
if [[ $FAILS -eq 0 ]]; then echo "ALL LIVE CHECKS PASSED"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"
exit 1

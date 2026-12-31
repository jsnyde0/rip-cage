#!/usr/bin/env bash
# tests/test-up-create-flags.sh -- what rc's own argv producers append to
# _UP_CREATE_FLAGS is `msb create` argv as it stands (rip-cage-x2p1.3: nothing
# rewrites it afterwards). Hermetic: sources rc, calls the producers, no msb.
#
#   R1-R6  _up_resolve_mount_source_path (rip-cage-6v34.7): msb refuses a bind
#          mount whose host source goes through a symlink, naming only the guest path.
#   P1-P4  _up_prepare_environment: port, limits, env file, beads redirect
#   W1-W2  _up_prepare_create_mounts: the worktree mounts and covers
#   D1     _up_drop_create_mount drops the row by the source msb would see
#   F1     every flag the producers emitted is one `msb create` takes
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- ${2:-}"; }
# eq ID GOT WANT
eq() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "got='$2' want='$3'"; fi; }

T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
export HOME="$T/homelink" XDG_CONFIG_HOME="$T/homelink/.config" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$T/home/.cache/rc" "$T/realdir" "$T/ws"
ln -s "$T/home" "$T/homelink"
ln -s "$T/realdir" "$T/linkdir"
echo x > "$T/realdir/afile"
cd "$T/ws" || exit 1

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../rc" 2>/dev/null
set +e

r() { _up_resolve_mount_source_path "$1"; }
eq "R1 a symlinked host dir becomes its physical path" "$(r "$T/linkdir:/workspace")" "$T/realdir:/workspace"
eq "R2 so does a file below one, options kept" "$(r "$T/linkdir/afile:/g/afile:ro")" "$T/realdir/afile:/g/afile:ro"
eq "R3 a named volume is left alone" "$(r "rc-state-c:/home/agent/.claude-state")" "rc-state-c:/home/agent/.claude-state"
eq "R4 a mirror mount (SRC == DST) is left alone" "$(r "$T/linkdir:$T/linkdir:ro")" "$T/linkdir:$T/linkdir:ro"
eq "R5 an absent source goes to msb as written" "$(r "$T/none:/workspace")" "$T/none:/workspace"
eq "R6 a -v token passes through" "$(r -v)" "-v"

ALL=()
# show -- _UP_CREATE_FLAGS as one |-joined line; keeps the tokens for F1.
show() { ALL+=("${_UP_CREATE_FLAGS[@]}"); GOT=$(printf '%s|' "${_UP_CREATE_FLAGS[@]}"); }
# shellcheck disable=SC2034  # read by the producers through dynamic scope
wt_detected=false wt_name="" wt_main_git="" wt_main_beads=""

_UP_CREATE_FLAGS=()
_up_prepare_environment "$T/ws" 3000 "" 2 4g >/dev/null 2>&1; show
eq "P1 port on loopback, limits as msb flags" "$GOT" "-p|127.0.0.1:3000:3000|--cpus=2|--memory=4g|"

printf '# a comment\nFOO=bar\n\nBAZ=a b=c\nLAST=no-newline' > "$T/envfile"
_UP_CREATE_FLAGS=()
_up_prepare_environment "$T/ws" "" "$T/envfile" "" "" >/dev/null 2>&1; show
eq "P2 an env file is one -e per line, comments and blanks skipped" "$GOT" "-e|FOO=bar|-e|BAZ=a b=c|-e|LAST=no-newline|"

_err=$( (_UP_CREATE_FLAGS=(); _up_prepare_environment "$T/ws" "" "$T/no-such-env" "" "") 2>&1 >/dev/null); _st=$?
if [[ "$_st" -ne 0 && "$_err" == *"cannot read env file: $T/no-such-env"* ]]; then pass "P3 an env file that cannot be read refuses"
else fail "P3 an env file that cannot be read refuses" "exit=$_st err='$_err'"; fi

# P3b: the same refusal comes from the workspace checks, before any image work.
if [[ "$(id -u)" -eq 0 ]]; then echo "SKIP  P3b: root reads a mode-000 file"
else
  : > "$T/locked-env"; chmod 000 "$T/locked-env"
  # shellcheck disable=SC2034  # read by _up_preflight_workspace through dynamic scope
  _err=$( (path="$T/ws" env_file="$T/locked-env"; _up_preflight_workspace) 2>&1 >/dev/null); _st=$?
  if [[ "$_st" -eq 1 && "$_err" == *"cannot read env file: $T/locked-env"* ]]; then pass "P3b an unreadable env file refuses before image work"
  else fail "P3b an unreadable env file refuses before image work" "exit=$_st err='$_err'"; fi
fi

mkdir -p "$T/ws/.beads" "$T/main/.beads"
echo '{"dolt_mode":"embedded"}' > "$T/main/.beads/metadata.json"
echo '../main/.beads' > "$T/ws/.beads/redirect"
_UP_CREATE_FLAGS=()
_up_prepare_environment "$T/ws" "" "" "" "" >/dev/null 2>&1; show
eq "P4 a .beads redirect is a plain read-write -v" "$GOT" "-v|$T/main/.beads:/workspace/.beads|"

git init -q "$T/repo"
mkdir -p "$T/repo/.git/hooks"
ln -s "$T/repo" "$T/repolink"
# shellcheck disable=SC2034  # read by the producers through dynamic scope
wt_detected=true wt_name=w1 wt_main_git="$T/repolink/.git" _UP_WT_SKIP_NOTE=""
_UP_PROTECTED_COVERS=()
_UP_CREATE_FLAGS=()
_up_prepare_create_mounts "$T/ws" cage1 >/dev/null 2>&1; show
want="--workdir|/workspace|-v|$T/repo/.git:/workspace/.git-main|-v|$T/home/.cache/rc/cage1.gitfile:/workspace/.git:ro|"
if [[ "$GOT" == "$want"* ]]; then pass "W1 worktree mounts: physical sources, no docker option"; else fail "W1 worktree mounts" "got='$GOT' want prefix '$want'"; fi
if [[ "$GOT" == *"|-v|$T/repo/.git/hooks:/workspace/.git-main/hooks:ro|"* && "$GOT" != *repolink* ]]; then pass "W2 the covers' sources are physical too"
else fail "W2 the covers' sources are physical too" "$GOT"; fi

_n=${#_UP_CREATE_FLAGS[@]}
if _up_drop_create_mount "$T/repo/.git" && [[ ${#_UP_CREATE_FLAGS[@]} -eq $((_n - 2)) ]] && ! _up_drop_create_mount "$T/repo/.git"; then
  pass "D1 a mount is dropped by its physical source, once"
else fail "D1 a mount is dropped by its physical source, once" "$_n -> ${#_UP_CREATE_FLAGS[@]}"; fi

_bad="" _i=0
while [[ $_i -lt ${#ALL[@]} ]]; do
  case "${ALL[$_i]}" in
    -v|-e|-p|--label|--workdir) _i=$((_i + 2)) ;;
    --cpus=*|--memory=*) _i=$((_i + 1)) ;;
    *) _bad+=" ${ALL[$_i]}"; _i=$((_i + 1)) ;;
  esac
done
eq "F1 only msb create flags (${#ALL[@]} tokens)" "$_bad" ""

echo ""
echo "=== test-up-create-flags.sh: ${FAILURES} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

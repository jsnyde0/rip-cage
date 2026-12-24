#!/usr/bin/env bash
set -uo pipefail

# tests/test-protected-paths-error-paths.sh -- host-tier proof that the
# fail-closed refusal paths of cli/lib/protected_paths.sh actually refuse
# (rip-cage-1as6.29, rip-cage-1as6.30). Each case drives one failing path and
# asserts a non-zero return plus the error text, so a mutant that turns the
# refusal into a pass (return 1 -> 0, a dropped `|| return 1`, a flipped
# empty-skip guard) goes red. tests/lib/mutate.py is the positive control.
#
# Sources cli/lib/protected_paths.sh only; scratch HOME/XDG; no docker, no msb.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d /tmp/rc-pp-errpaths-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
unset RC_STATE_DIR RC_PROTECTED_PATHS RC_PROTECTED_SCAN_DEPTH
mkdir -p "$HOME"
# shellcheck source=cli/lib/protected_paths.sh
source "${REPO_ROOT}/cli/lib/protected_paths.sh"
# The shipped-default lookup goes through SCRIPT_DIR; point it at an empty
# install dir so only the cases that set a list get one.
EMPTY_INSTALL="${T}/install"
mkdir -p "$EMPTY_INSTALL"
SCRIPT_DIR="$EMPTY_INSTALL"

LIST="${T}/protected-paths"
printf '.ssh\n' > "$LIST"

ERR="${T}/stderr"
OUT="${T}/stdout"

# expect_refusal LABEL TEXT -- after a call run as `f ... >OUT 2>ERR; rc=$?`
expect_refusal() {
  local _label="$1" _text="$2"
  if [[ "${rc}" -eq 0 ]]; then
    fail "${_label}: returned 0 (expected a refusal)"
  elif ! grep -qF -- "${_text}" "$ERR"; then
    fail "${_label}: rc=${rc} but stderr lacks '${_text}': $(head -c 300 "$ERR")"
  else
    pass "${_label}"
  fi
}

IS_ROOT=0
[[ "$(id -u)" == "0" ]] && IS_ROOT=1

# Tool-subset PATHs for the dependency checks.
BIN_NOYQ="${T}/bin-noyq"; BIN_NOJQ="${T}/bin-nojq"
mkdir -p "$BIN_NOYQ" "$BIN_NOJQ"
ln -s "$(command -v jq)" "${BIN_NOYQ}/jq"
ln -s "$(command -v yq)" "${BIN_NOJQ}/yq"

CONF_DIR="${T}/conf"
mkdir -p "$CONF_DIR"
CONF="${CONF_DIR}/cage.yaml"
printf 'mounts: []\n' > "$CONF"

echo "--- dependency checks ---"
( PATH="$BIN_NOYQ"; _protected_paths_check_deps ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "check_deps refuses without yq" "yq not found on PATH"
( PATH="$BIN_NOJQ"; _protected_paths_check_deps ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "check_deps refuses without jq" "jq not found on PATH"

# enforce and the host-src scan must stop AT the deps check: the yq error is
# their only stderr line (a dropped `|| return 1` runs on and adds more).
RC_PROTECTED_PATHS="$LIST"; export RC_PROTECTED_PATHS
( PATH="$BIN_NOYQ"; _protected_paths_enforce "$CONF" "" "" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "enforce refuses without yq" "yq not found on PATH"
if [[ "$(wc -l < "$ERR")" -eq 1 ]]; then pass "enforce stops at the deps check"; else fail "enforce ran past the deps check: $(head -c 300 "$ERR")"; fi
: > "${T}/rows"
( PATH="$BIN_NOYQ"; _protected_paths_conf_host_src_scan "$CONF" "${T}/rows" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "host-src scan refuses without yq" "yq not found on PATH"
if [[ "$(wc -l < "$ERR")" -eq 1 ]]; then pass "host-src scan stops at the deps check"; else fail "host-src scan ran past the deps check: $(head -c 300 "$ERR")"; fi
unset RC_PROTECTED_PATHS

echo "--- list resolution ---"
# No override, no operator list, no shipped list: load must refuse with the
# resolver's own reason, not fall through to a later check.
_protected_paths_load >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "load refuses when no list resolves" "no protected-paths list found"
if grep -qF "is not readable" "$ERR"; then fail "load ran past the resolver's refusal"; else pass "load stops at the resolver's refusal"; fi

echo "--- authority-dir mount row that cannot be resolved ---"
ln -s "${T}/does-not-exist" "${T}/dangling"
_protected_paths_conf_authority_dir_mount "$CONF" "${T}/dangling"$'\t'"/mnt"$'\t'"ro" "" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "dangling mount row refused" "cannot be resolved (dangling symlink or loop)"

echo "--- config inside its own mount ---"
_protected_paths_conf_outside_mounts "$CONF" "${CONF_DIR}"$'\t'"/workspace"$'\t'"rw" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "config inside a mount it declares refused" "sits inside ${CONF_DIR}"

echo "--- symlink walk ---"
mkdir -p "${T}/real/dir"
ln -s "${T}/real" "${T}/link"
_res="$(_protected_paths_walk_path "${T}/link/dir")"; rc=$?
if [[ "${rc}" -eq 0 && "${_res}" == "${T}/real/dir" ]]; then pass "walk resolves a live symlink"; else fail "walk of a live symlink: rc=${rc} res=${_res}"; fi
ln -s "${T}/nowhere/x" "${T}/link-dangling"
_res="$(_protected_paths_walk_path "${T}/link-dangling/y")"; rc=$?
if [[ "${rc}" -eq 2 ]]; then pass "walk reports a dangling symlink (exit 2)"; else fail "walk of a dangling symlink: rc=${rc} res=${_res}"; fi

echo "--- host srcs: copy/patch_files entries reach the scan ---"
RC_PROTECTED_PATHS="$LIST"; export RC_PROTECTED_PATHS
mkdir -p "${HOME}/.ssh" "${T}/tree/.ssh"
printf 'k\n' > "${HOME}/.ssh/id_x"
cat > "${CONF_DIR}/copy-file.yaml" <<EOF
patches:
  - copy_file: {src: ${HOME}/.ssh, dst: /home/agent/x}
EOF
_protected_paths_conf_host_src_refuse "${CONF_DIR}/copy-file.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "copy_file of a protected path refused" "which is a protected path ('.ssh')"

cat > "${CONF_DIR}/copy-dir.yaml" <<EOF
patches:
  - copy_dir: {src: ${T}/tree, dst: /home/agent/tree}
EOF
_protected_paths_conf_host_src_refuse "${CONF_DIR}/copy-dir.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "copy_dir of a tree holding a protected name refused" "which contains the protected path ${T}/tree/.ssh"

cat > "${CONF_DIR}/pf.yaml" <<EOF
patches:
  - copy_file: {src: ${HOME}/.ssh, dst: /home/agent/y}
EOF
cat > "${CONF_DIR}/with-pf.yaml" <<EOF
patch_files:
  - pf.yaml
EOF
_protected_paths_conf_host_src_refuse "${CONF_DIR}/with-pf.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "patch_files entry copying a protected path refused" "key patch_files[${CONF_DIR}/pf.yaml] patches[].copy_file.src names ${HOME}/.ssh"
unset RC_PROTECTED_PATHS

echo "--- rc-owned cache dirs that cannot be created ---"
for _case in breadcrumb hidden-repo; do
  _h="${T}/h-${_case}-file"
  mkdir -p "$_h"
  printf 'not a dir\n' > "${_h}/.cache"
  case "$_case" in
    breadcrumb) ( HOME="$_h"; _protected_paths_breadcrumb ) >"$OUT" 2>"$ERR"; rc=$?
      expect_refusal "breadcrumb dir uncreatable refused" "could not create ${_h}/.cache/rc for the protected-path cover breadcrumb" ;;
    hidden-repo) ( HOME="$_h"; _protected_paths_hidden_repo_ensure ) >"$OUT" 2>"$ERR"; rc=$?
      expect_refusal "hidden-repo dir uncreatable refused" "could not create ${_h}/.cache/rc/hidden-repo" ;;
  esac
done

if [[ "$IS_ROOT" -eq 1 ]]; then
  echo "SKIP: unwritable-dir cases (running as root, which writes through mode bits)"
else
  _h="${T}/h-ro"
  mkdir -p "${_h}/.cache/rc/hidden-repo"
  chmod 0555 "${_h}/.cache/rc" "${_h}/.cache/rc/hidden-repo"
  ( HOME="$_h"; _protected_paths_breadcrumb ) >"$OUT" 2>"$ERR"; rc=$?
  expect_refusal "breadcrumb file uncreatable refused" "could not create the protected-path cover breadcrumb at ${_h}/.cache/rc/protected-cover.empty"
  ( HOME="$_h"; _protected_paths_hidden_repo_ensure ) >"$OUT" 2>"$ERR"; rc=$?
  expect_refusal "hidden-repo README unwritable refused" "could not write the hidden-repo README"
  chmod 0755 "${_h}/.cache/rc" "${_h}/.cache/rc/hidden-repo"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All protected-paths error-path checks passed."
  exit 0
fi
echo "${FAILURES} protected-paths error-path check(s) failed."
exit 1

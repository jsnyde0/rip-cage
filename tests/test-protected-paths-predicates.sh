#!/usr/bin/env bash
# shellcheck disable=SC2030,SC2031  # per-case ( VAR=...; f ) subshells are deliberate: each override must not leak to the next case
set -uo pipefail

# tests/test-protected-paths-predicates.sh -- host-tier cases for the
# cli/lib/protected_paths.sh helpers no other protected-paths suite drives
# directly (rip-cage-1as6.39): list resolve/load refusals, path_match's
# path-suffix file: leg, the mount readers' parse failures, the secrets-dir and
# authority-dir predicates, the beads-redirect check, the list-inside-a-mount
# refusal, the host-src reader's temp-file and parse failures, enforce's
# shipped-entries notice, skip/tmpfs-only/breadcrumb legs, and conf_targets'
# guest canonicalization. Each case pins a branch a one-line mutant flipped
# without any suite going red; tests/lib/mutate.py is the positive control.
#
# Sources cli/lib/protected_paths.sh, cli/lib/git_covers.sh and cli/up.sh; scratch
# HOME/XDG; stub jq/mktemp only on a per-case PATH; no docker, no msb.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d /tmp/rc-pp-preds-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
unset RC_STATE_DIR RC_PROTECTED_PATHS RC_PROTECTED_SCAN_DEPTH _UP_CONF_DIR
mkdir -p "$HOME"
# shellcheck source=cli/lib/protected_paths.sh
source "${REPO_ROOT}/cli/lib/protected_paths.sh"
# shellcheck source=cli/lib/git_covers.sh
source "${REPO_ROOT}/cli/lib/git_covers.sh"
# shellcheck source=cli/up.sh
source "${REPO_ROOT}/cli/up.sh"   # _beads_redirect_refusal
EMPTY_INSTALL="${T}/install"
mkdir -p "$EMPTY_INSTALL"
SCRIPT_DIR="$EMPTY_INSTALL"

LIST="${T}/protected-paths"
printf '.ssh\n' > "$LIST"
ERR="${T}/stderr"
OUT="${T}/stdout"
CONF_DIR="${T}/conf"
mkdir -p "$CONF_DIR"
CONF="${CONF_DIR}/cage.yaml"
printf 'mounts: []\n' > "$CONF"
BAD="${CONF_DIR}/bad.yaml"
printf 'mounts: [\n' > "$BAD"
IS_ROOT=0
[[ "$(id -u)" == "0" ]] && IS_ROOT=1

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
# expect_rc LABEL WANT -- after `f ... >OUT 2>ERR; rc=$?`
expect_rc() {
  if [[ "${rc}" -eq "$2" ]]; then pass "$1"; else fail "$1: rc=${rc}, want $2; stderr: $(head -c 300 "$ERR")"; fi
}
one_err_line() {
  if [[ "$(wc -l < "$ERR")" -eq 1 ]]; then pass "$1"; else fail "$1: stderr has $(wc -l < "$ERR") lines: $(head -c 300 "$ERR")"; fi
}
out_has() {
  if grep -qxF -- "$2" "$OUT"; then pass "$1"; else fail "$1: stdout lacks line '$2': $(head -c 300 "$OUT")"; fi
}

# Stub bins: a jq that always fails, and counters that let the FIRST jq or
# mktemp call through and fail the second.
REAL_JQ="$(command -v jq)"; REAL_MKTEMP="$(command -v mktemp)"
BIN_JQFAIL="${T}/bin-jqfail"; BIN_JQ2="${T}/bin-jq2"; BIN_MKT2="${T}/bin-mkt2"
mkdir -p "$BIN_JQFAIL" "$BIN_JQ2" "$BIN_MKT2"
printf '#!/bin/sh\nexit 1\n' > "${BIN_JQFAIL}/jq"
printf '#!/bin/sh\n[ -e "%s" ] && exit 1\n: > "%s"\nexec "%s" "$@"\n' "${T}/jq.n" "${T}/jq.n" "$REAL_JQ" > "${BIN_JQ2}/jq"
printf '#!/bin/sh\n[ -e "%s" ] && exit 1\n: > "%s"\nexec "%s" "$@"\n' "${T}/mkt.n" "${T}/mkt.n" "$REAL_MKTEMP" > "${BIN_MKT2}/mktemp"
chmod +x "${BIN_JQFAIL}/jq" "${BIN_JQ2}/jq" "${BIN_MKT2}/mktemp"

echo "--- list resolve / load ---"
( RC_PROTECTED_PATHS="${T}/nope"; _protected_paths_resolve ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "resolve refuses a nonexistent override" "which does not exist"
printf '# only a comment\n\n' > "${T}/empty-list"
( RC_PROTECTED_PATHS="${T}/empty-list"; _protected_paths_load ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "load refuses an empty list" "has no entries"
printf '.ssh\nfoo:bar\n' > "${T}/bad-list"
( RC_PROTECTED_PATHS="${T}/bad-list"; _protected_paths_load ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "load refuses an unknown prefix" "has malformed lines"
if [[ "$IS_ROOT" -eq 1 ]]; then
  echo "SKIP: unreadable-list case (root reads through mode bits)"
else
  printf '.ssh\n' > "${T}/unreadable-list"; chmod 000 "${T}/unreadable-list"
  ( RC_PROTECTED_PATHS="${T}/unreadable-list"; _protected_paths_load ) >"$OUT" 2>"$ERR"; rc=$?
  expect_refusal "load refuses an unreadable list" "exists but is not readable"
  chmod 644 "${T}/unreadable-list"
fi

echo "--- path_match ---"
_protected_paths_path_match "${T}/x/.ssh" >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -ne 0 ]]; then pass "path_match is no hit when no list loads"; else fail "path_match returned a hit with no list"; fi
printf 'file:foo/bar.json\n' > "${T}/suffix-list"
_res="$(RC_PROTECTED_PATHS="${T}/suffix-list" _protected_paths_path_match "${T}/p/Foo/bar.json")"; rc=$?
if [[ "$rc" -eq 0 && "$_res" == "file:foo/bar.json" ]]; then pass "path_match hits a path-suffix file: entry"; else fail "path-suffix file: entry: rc=$rc res=$_res"; fi
RC_PROTECTED_PATHS="${T}/suffix-list" _protected_paths_path_match "${T}/p/other/bar.json" >"$OUT" 2>"$ERR"; rc=$?
expect_rc "path_match misses a different parent for a path-suffix file: entry" 1

echo "--- mount reader parse failures ---"
_protected_paths_conf_bind_mounts "$BAD" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "bind_mounts refuses unparseable YAML" "could not parse the mounts list"
printf 'mounts:\n  - "%s/w:/workspace"\n' "$T" > "${CONF_DIR}/one.yaml"
( PATH="${BIN_JQFAIL}:${PATH}"; _protected_paths_conf_bind_mounts "${CONF_DIR}/one.yaml" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "bind_mounts refuses when jq fails" "could not read the mounts list"

echo "--- secrets-dir predicate ---"
SEC="${XDG_CONFIG_HOME}/rip-cage/secrets"
mkdir -p "${SEC}/sub" "${T}/other"
printf 't\n' > "${SEC}/CCTOK"; printf 'x\n' > "${T}/other/f"
for _c in "equal:${SEC}:0" "ancestor:${XDG_CONFIG_HOME}:0" "inside dir:${SEC}/sub:0" "inside file:${SEC}/CCTOK:0" \
          "unrelated dir:${T}/other:1" "unrelated file:${T}/other/f:1"; do
  _lab="${_c%%:*}"; _r="${_c##*:}"; _p="${_c#*:}"; _p="${_p%:*}"
  _mount_src_exposes_secrets_dir "$_p" >"$OUT" 2>"$ERR"; rc=$?
  expect_rc "secrets predicate: ${_lab}" "$_r"
done
( cd "${XDG_CONFIG_HOME}" && _mount_src_exposes_secrets_dir "" ) >"$OUT" 2>"$ERR"; rc=$?
expect_rc "secrets predicate: empty source is false (even from an ancestor cwd)" 1
if [[ "$IS_ROOT" -eq 1 ]]; then
  echo "SKIP: unsearchable secrets dir (root)"
else
  chmod 000 "$SEC"
  _mount_src_exposes_secrets_dir "${T}/other" >"$OUT" 2>"$ERR"; rc=$?
  expect_rc "secrets predicate: unresolvable secrets dir is false, not a match-all" 1
  chmod 755 "$SEC"
fi
_protected_paths_conf_secrets_dir_mount "$CONF" "${XDG_CONFIG_HOME}"$'\t'"/cfg"$'\t'"ro" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "secrets_dir_mount refuses a mount containing the secrets dir" "the secrets directory"

echo "--- authority-dir predicate ---"
_mount_src_overlaps_authority_dir "" "" >"$OUT" 2>"$ERR"; rc=$?
expect_rc "authority predicate: empty source is false" 1
_mount_src_authority_warn skill "${T}/other" >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -eq 1 && ! -s "$ERR" ]]; then pass "authority warn: unrelated source is silent, rc 1"; else fail "authority warn on unrelated: rc=$rc $(head -c 200 "$ERR")"; fi
_mount_src_authority_warn skill "${XDG_CONFIG_HOME}/rip-cage/projects" >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -eq 0 ]] && grep -qF "lies inside the rc authority directory ${XDG_CONFIG_HOME}/rip-cage/projects" "$ERR"; then
  pass "authority warn: projects dir named"; else fail "authority warn on projects dir: rc=$rc $(head -c 300 "$ERR")"; fi
# CONF only (no ROWS argument): the function parses the config itself, so an
# authority-dir mount in it is refused, not silently checked as zero mounts.
mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects"
printf 'mounts:\n  - "%s:/proj:ro"\n' "${XDG_CONFIG_HOME}/rip-cage/projects" > "${CONF_DIR}/authdir.yaml"
_protected_paths_conf_authority_dir_mount "${CONF_DIR}/authdir.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "authority_dir_mount with CONF only parses the config and refuses" "lies inside the rc authority directory ${XDG_CONFIG_HOME}/rip-cage/projects"

echo "--- beads redirect ---"
export RC_PROTECTED_PATHS="$LIST"
# The agent dotdirs come from data (rip-cage-n7kw.16.1 (e)); this install dir
# is empty, so name a list explicitly.
AGENT_LIST="${T}/agent-config-paths"
printf 'dotdir ~/.claude\ndotdir ~/.pi\ndotdir ~/.myagent\n' > "$AGENT_LIST"
export RC_AGENT_CONFIG_PATHS="$AGENT_LIST"
mkdir -p "${T}/MyDots/sub/.beads" "${T}/up/MyAgentReal"
printf '{}\n' > "${T}/MyDots/sub/.beads/metadata.json"
ln -s "${T}/MyDots" "${HOME}/.myagent"
_res="$(_beads_redirect_refusal "${T}/MyDots/sub/.beads")"; rc=$?
if [[ "$rc" -eq 1 && "$_res" == *"~/.myagent"* ]]; then pass "beads redirect refuses a target inside a data-named dotdir's realpath (made-up agent)"; else fail "data-named dotdir: rc=$rc res=$_res"; fi
rm -f "${HOME}/.myagent"
ln -s "${T}/up/MyAgentReal" "${HOME}/.myagent"
mkdir -p "${T}/up/.beads"; printf '{}\n' > "${T}/up/.beads/metadata.json"
_res="$(_beads_redirect_refusal "${T}/up/.beads")"; rc=$?
if [[ "$rc" -eq 0 ]]; then pass "a sibling of a data-named dotdir's realpath is not refused"; else fail "sibling refused: rc=$rc res=$_res"; fi
mkdir -p "${T}/up/MyAgentReal/.beads"; printf '{}\n' > "${T}/up/MyAgentReal/.beads/metadata.json"
_res="$(_beads_redirect_refusal "${T}/up/MyAgentReal/.beads")"; rc=$?
if [[ "$rc" -eq 1 && "$_res" == *"~/.myagent"* ]]; then pass "beads redirect refuses inside the symlinked dotdir's realpath"; else fail "inside symlinked realpath: rc=$rc res=$_res"; fi
rm -f "${HOME}/.myagent"
_res="$( RC_AGENT_CONFIG_PATHS="${T}/no-such-list" _beads_redirect_refusal "${T}/MyDots/sub/.beads" 2>/dev/null)"; rc=$?
if [[ "$rc" -eq 2 && "$_res" == *"agent-config-paths"* ]]; then pass "beads redirect refuses (rc 2) when the agent-config-paths list cannot be read (fail closed)"; else fail "unreadable list: rc=$rc res=$_res"; fi
mkdir -p "${T}/bd/.beads" "${T}/notbeads"
printf '{}\n' > "${T}/bd/.beads/metadata.json"
_res="$(_beads_redirect_refusal "${T}/bd/.beads")"; rc=$?
if [[ "$rc" -eq 0 && -z "$_res" ]]; then pass "beads redirect accepts a plain .beads dir"; else fail "plain .beads: rc=$rc res=$_res"; fi
_res="$(_beads_redirect_refusal "${T}/notbeads")"; rc=$?
if [[ "$rc" -eq 1 && "$_res" == *"is not a .beads dir"* ]]; then pass "beads redirect refuses a non-.beads dir with rc 1"; else fail "non-.beads: rc=$rc res=$_res"; fi
# A `lock DIR/` line locks a folder whole (ADR-002 D11), so a redirect into one is
# refused (rip-cage-p4ss.20). The folder names come from the list, never the code.
LOCK_LIST="${T}/lock-list"
printf 'dotdir ~/.claude\nlock .pi/\nlock .vscode/\nlock .mcp.json\nlock a/b/\n' > "$LOCK_LIST"
# _locked FOLDER|- NAME TARGET [UNAME] -- check a .beads at TARGET; - means it may mount
_locked() {
  mkdir -p "$3"; printf '{}\n' > "$3/metadata.json"
  # shellcheck disable=SC2329  # uname is called by the function under test
  _res="$(if [[ -n "${4:-}" ]]; then FAKE_UNAME="$4"; uname() { echo "$FAKE_UNAME"; }; fi; RC_AGENT_CONFIG_PATHS="$LOCK_LIST" _beads_redirect_refusal "$3")"; rc=$?
  if [[ "$1" == - && "$rc" -eq 0 && -z "$_res" ]]; then pass "locked folder: $2 is not refused"
  elif [[ "$1" != - && "$rc" -eq 2 && "$_res" == "$3 "*"'$1'"*"outside it, or delete it" ]]; then pass "locked folder: $2 is refused, naming $1"
  else fail "locked folder: $2: rc=$rc res=$_res"; fi
}
_locked .pi/ "a target inside .pi/" "${T}/proj/.pi/.beads"
_locked .vscode/ "a target deep inside .vscode/" "${T}/proj/.vscode/x/y/.beads"
_locked a/b/ "a target inside a two-part locked folder" "${T}/proj/a/b/.beads"
_locked - "a sibling whose name starts the same" "${T}/proj/.pivot/.beads"
_locked - "a sibling whose name ends the same" "${T}/proj/my.pi/.beads"
_locked - "the folder above a two-part locked folder" "${T}/proj/a/.beads"
_locked - "a target under a name the list locks as a file" "${T}/proj/.mcp.json/.beads"
_locked - "foo/ while the list does not lock it" "${T}/proj/foo/.beads"
printf 'lock foo/\n' >> "$LOCK_LIST"
_locked foo/ "foo/ once the list locks it" "${T}/proj/foo/.beads"
printf 'lock .beads/\n' >> "$LOCK_LIST"
_locked .beads/ "the locked folder itself" "${T}/proj/.beads"
printf 'lock [x]/\n' > "$LOCK_LIST"
_locked - "x/ when the list locks a folder named [x]" "${T}/proj/x/.beads"
printf 'lock .PI/\n' > "$LOCK_LIST"
_locked .PI/ "another letter case on macOS" "${T}/proj/.pi/.beads" Darwin
_locked - "another letter case on Linux" "${T}/proj/.pi/.beads" Linux
if [[ "$(uname -s)" != "Darwin" ]]; then
  mkdir -p "${T}/Dots" "${T}/dots/.beads"
  printf '{}\n' > "${T}/dots/.beads/metadata.json"
  ln -s "${T}/Dots" "${HOME}/.claude"
  _res="$(_beads_redirect_refusal "${T}/dots/.beads")"; rc=$?
  if [[ "$rc" -eq 0 && -z "$_res" ]]; then pass "beads redirect compares ~/.claude case-sensitively off macOS"; else fail "case-sensitive ~/.claude: rc=$rc res=$_res"; fi
  rm -f "${HOME}/.claude"
fi

echo "--- list inside a mount ---"
mkdir -p "${T}/lm"; printf '.ssh\n' > "${T}/lm/protected-paths"
( RC_PROTECTED_PATHS="${T}/lm/protected-paths"; _protected_paths_conf_outside_mounts "$CONF" "${T}/lm"$'\t'"/x"$'\t'"ro" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "a mount containing the protected-paths list is refused" "is or contains the protected-paths list"

echo "--- host-src reader ---"
( export TMPDIR="${T}/no-such-tmp"; _protected_paths_conf_host_srcs "$CONF" ) >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -ne 0 ]]; then pass "host_srcs refuses when mktemp fails"; else fail "host_srcs returned 0 with mktemp failing"; fi
one_err_line "host_srcs stops at the mktemp failure"
( export TMPDIR="${T}/no-such-tmp"; _protected_paths_conf_host_src_refuse "$CONF" ) >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -ne 0 ]]; then pass "host_src_refuse refuses when mktemp fails"; else fail "host_src_refuse returned 0 with mktemp failing"; fi
one_err_line "host_src_refuse stops at the mktemp failure"
_protected_paths_conf_host_srcs "$BAD" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "host_srcs refuses unparseable YAML" "could not parse the cage config"
_protected_paths_conf_host_src_refuse "$BAD" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "host_src_refuse refuses unparseable YAML" "could not parse the cage config"
( PATH="${BIN_JQFAIL}:${PATH}"; _protected_paths_conf_host_srcs "$CONF" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "host_srcs refuses when jq fails" "could not read the host-path keys"
mkdir -p "${HOME}/.ssh"
printf 'image:\n  bind: %s/.ssh\n' "$HOME" > "${CONF_DIR}/img.yaml"
_protected_paths_conf_host_src_refuse "${CONF_DIR}/img.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "image.bind of a protected path refused" "key image.bind names ${HOME}/.ssh"
printf 'patch_files:\n  - missing.yaml\n' > "${CONF_DIR}/pf-missing.yaml"
_protected_paths_conf_host_srcs "${CONF_DIR}/pf-missing.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "an unreadable patch_files entry refused" "rc cannot read or parse"
printf 'patches:\n  - copy_file: {src: %s/other/f, dst: /x}\n' "$T" > "${CONF_DIR}/pf-ok.yaml"
printf 'patch_files:\n  - pf-ok.yaml\n' > "${CONF_DIR}/with-pf-ok.yaml"
rm -f "${T}/mkt.n"
( PATH="${BIN_MKT2}:${PATH}"; _protected_paths_conf_host_srcs "${CONF_DIR}/with-pf-ok.yaml" ) >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -ne 0 ]]; then pass "host_srcs refuses when the patch_files mktemp fails"; else fail "host_srcs returned 0 with the second mktemp failing"; fi
rm -f "${T}/jq.n"
( PATH="${BIN_JQ2}:${PATH}"; _protected_paths_conf_host_srcs "${CONF_DIR}/with-pf-ok.yaml" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "host_srcs refuses when the patch_files jq fails" "could not read the patches of patch_files entry"

echo "--- host-src scan ---"
printf 'patches[].copy_file.src\0%s\0' "${T}/other/f" > "${T}/rows0"
( unset RC_PROTECTED_PATHS; _protected_paths_conf_host_src_scan "$CONF" "${T}/rows0" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "scan refuses when no list loads" "no protected-paths list found"
printf '.ssh\n.config/gh\n' > "${T}/list-gh"
mkdir -p "${T}/tree2/.config/gh"
printf 'patches:\n  - copy_dir: {src: %s/tree2, dst: /t}\n' "$T" > "${CONF_DIR}/gh.yaml"
( RC_PROTECTED_PATHS="${T}/list-gh"; _protected_paths_conf_host_src_refuse "${CONF_DIR}/gh.yaml" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "copy_dir holding a path-suffix entry refused" "contains the protected path ${T}/tree2/.config/gh"
printf 'patches:\n  - copy_file: {src: %s/.ssh/, dst: /k}\n' "$HOME" > "${CONF_DIR}/slash.yaml"
_protected_paths_conf_host_src_refuse "${CONF_DIR}/slash.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "a trailing-slash src is named without the slash" "names ${HOME}/.ssh, which is a protected path"
printf 'patches:\n  - copy_dir: {src: %s, dst: /s}\n' "$SEC" > "${CONF_DIR}/sec.yaml"
_protected_paths_conf_host_src_refuse "${CONF_DIR}/sec.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "copy of the secrets dir refused" "the secrets directory"
printf 'patches:\n  - copy_file: {src: %s/other/f, dst: /f}\n' "$T" > "${CONF_DIR}/plain.yaml"
_protected_paths_conf_host_src_refuse "${CONF_DIR}/plain.yaml" >"$OUT" 2>"$ERR"; rc=$?
expect_rc "an unrelated copy src passes with the secrets dir present" 0

echo "--- depth cut ---"
mkdir -p "${T}/dc/node_modules/x/y"
_res="$(_protected_paths_depth_cut "${T}/dc/" 1 "prune:node_modules")"
if [[ -z "$_res" ]]; then pass "depth_cut strips a trailing slash before matching prune names"; else fail "depth_cut reported $_res under a pruned dir"; fi

echo "--- enforce ---"
mkdir -p "${T}/w/.ssh" "${T}/w/sub"
printf 's\n' > "${T}/w/secret.json"
ROWS_RW="${T}/w"$'\t'"/workspace"$'\t'"rw"
( unset RC_PROTECTED_PATHS; _protected_paths_enforce "$CONF" "$ROWS_RW" "" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "enforce refuses when no list loads" "no protected-paths list found"
one_err_line "enforce stops at the load failure"
mkdir -p "${T}/inst/share/rip-cage"
printf '.ssh\n.gnupg\n' > "${T}/inst/share/rip-cage/protected-paths"
( SCRIPT_DIR="${T}/inst"; _protected_paths_enforce "$CONF" "$ROWS_RW" "" ) >"$OUT" 2>"$ERR"; rc=$?
if grep -qF "lacks shipped entries: .gnupg" "$ERR"; then pass "enforce notices an operator list lacking a shipped entry"; else fail "no shipped-entries notice: $(head -c 300 "$ERR")"; fi
_protected_paths_enforce "$CONF" "${HOME}/.ssh/"$'\t'"/k"$'\t'"ro" "" >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "a trailing-slash mount is named without the slash" "mounts ${HOME}/.ssh, which is a protected path"
_protected_paths_enforce "$CONF" "$ROWS_RW" $'skip\t'"${T}/w/sub"$'\t/workspace/sub' >"$OUT" 2>"$ERR"; rc=$?
out_has "a skipped repo elsewhere leaves a sibling cover in place" "/workspace/.ssh"
_protected_paths_enforce "$CONF" "$ROWS_RW" --tmpfs-only >"$OUT" 2>"$ERR"; rc=$?
out_has "--tmpfs-only prints a directory cover" "/workspace/.ssh"
printf '.ssh\nfile:secret.json\n' > "${T}/list-file"
( RC_PROTECTED_PATHS="${T}/list-file"; _protected_paths_enforce "$CONF" "$ROWS_RW" "" ) >"$OUT" 2>"$ERR"; rc=$?
out_has "an rw file cover binds the breadcrumb" "${HOME}/.cache/rc/protected-cover.empty:/workspace/secret.json:ro"
mkdir -p "${T}/hb"; printf 'x\n' > "${T}/hb/.cache"
( HOME="${T}/hb"; RC_PROTECTED_PATHS="${T}/list-file"; _protected_paths_enforce "$CONF" "$ROWS_RW" "" ) >"$OUT" 2>"$ERR"; rc=$?
expect_refusal "enforce refuses when the breadcrumb cannot be made" "for the protected-path cover breadcrumb"

echo "--- conf_targets ---"
_protected_paths_conf_targets "$BAD" >"$OUT" 2>"$ERR"; rc=$?
if [[ "$rc" -ne 0 ]]; then pass "conf_targets refuses unparseable YAML"; else fail "conf_targets returned 0 on bad YAML"; fi
cat > "${CONF_DIR}/targets.yaml" <<'EOF'
mounts:
  - "/h1:/a//b/./c/../d:ro"
  - {bind: /h2, target: /x/./y/}
  - {tmpfs: /t}
  - {named: vol, target: /v}
  - {tmpfs: rel}
EOF
_res="$(_protected_paths_conf_targets "${CONF_DIR}/targets.yaml")"; rc=$?
_want="/h1"$'\t'"/a/b/d"$'\n'"/h2"$'\t'"/x/y"$'\n'"tmpfs"$'\t'"/t"$'\n'"vol"$'\t'"/v"
if [[ "$rc" -eq 0 && "$_res" == "$_want" ]]; then pass "conf_targets canonicalizes every guest form"; else fail "conf_targets: rc=$rc got: $(printf '%q' "$_res")"; fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All protected-paths predicate checks passed."
  exit 0
fi
echo "${FAILURES} protected-paths predicate check(s) failed."
exit 1

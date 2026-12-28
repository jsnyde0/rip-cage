#!/usr/bin/env bash
set -uo pipefail

# tests/test-protected-paths-colon-mount.sh -- host-tier proof for rip-cage-3nzx.
#
# rc's mount reader split a string-form mount on its FIRST ':', so
# "/x/a:b:/ref/a:b:ro" was read as host /x/a -- a dir that need not exist --
# and the protected-paths scan never saw /x/a:b/.env. rc --dry-run up said
# would_create: fail OPEN. msb 0.7.8 itself refuses every ':' shape at
# validation, with no escape syntax (measured, verbatim on the bead), so rc now
# refuses the same strings by name before any msb call rather than guessing.
#
#   C1  the reported string, its .env inside a ':' host dir -> refused, named
#   C2  ':' in the host only, guest plain                   -> refused
#   C3  ':' in the guest only                               -> refused
#   C4  map form, ':' in bind                               -> refused
#   C5  map form, ':' in target                             -> refused
#   C6  relative guest ("/x/a:b:ro")                        -> refused
#   C7  every reader caller fails closed on it (conf-outside, secrets-dir,
#       git covers), not only _protected_paths_enforce
#   O1  ":ro,uid=1000,gid=1000" classifies as ro (a real msb ro mount)
#   O2  ":uid=1000,gid=1000" classifies as rw, guest unpolluted
#   K1  plain "host:/guest" and "host:/guest:ro" read unchanged
#   K2  a .env under a plain path gets a cover from _protected_paths_enforce,
#       which the ':' refusals above never reach
#
# Sources cli/lib/protected_paths.sh directly; no docker, no msb.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-pp-colon) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot resolve the temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

export RC_PROTECTED_PATHS="${REPO_ROOT}/share/rip-cage/protected-paths"
export RC_PROTECTED_SCAN_DEPTH=2
export HOME="${T}/home"   # the cover breadcrumb lands under $HOME/.cache/rc
export XDG_CONFIG_HOME="${T}/xdg"
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
# shellcheck source=cli/lib/protected_paths.sh
source "${REPO_ROOT}/cli/lib/protected_paths.sh"
# shellcheck source=tests/_protected-paths-lib.sh
source "${REPO_ROOT}/tests/_protected-paths-lib.sh"   # run

mkdir -p "$T/x/a:b" "$T/x/a" "$T/plain"
printf 'MARKER\n' > "$T/x/a:b/.env"
printf 'ok\n' > "$T/plain/visible.txt"

conf() { printf 'image: rip-cage:latest\nnetwork:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\nmounts:\n%s\n' "$2" > "$1"; }

refused() {  # NAME CONF_FILE
  run "$2"
  if [[ $_rc -ne 0 ]] && grep -qF "':'" <<<"$_err" && [[ -z "$_out" ]]; then
    pass "$1 refused with the ':' error (exit $_rc)"
  else
    fail "$1 not refused by name (rc $_rc, out: $_out, err: $_err)"
  fi
}

# --- C1 --------------------------------------------------------------------
conf "$T/c1.yaml" "  - \"$T/x/a:b:/ref/a:b:ro\""
refused "C1 reported string" "$T/c1.yaml"
if grep -qF "$T/x/a:b:/ref/a:b:ro" <<<"$_err"; then pass "C1 message names the mount line verbatim"; else fail "C1 message does not name the mount (err: $_err)"; fi
if grep -qF "MARKER" <<<"$_err"; then fail "C1 message echoed file contents"; else pass "C1 message never echoes contents"; fi

# --- C2..C6 ----------------------------------------------------------------
conf "$T/c2.yaml" "  - \"$T/x/a:b:/ref:ro\"";      refused "C2 ':' in host" "$T/c2.yaml"
conf "$T/c2b.yaml" "  - \"$T/x/a:b:/ref\"";        refused "C2b ':' in host, no options" "$T/c2b.yaml"
conf "$T/c3.yaml" "  - \"$T/plain:/ref/a:b\"";     refused "C3 ':' in guest" "$T/c3.yaml"
conf "$T/c3b.yaml" "  - \"$T/plain:/ref:b:ro\"";   refused "C3b ':' in guest, with options" "$T/c3b.yaml"
conf "$T/c4.yaml" "  - bind: \"$T/x/a:b\"
    target: /ref
    readonly: true";                               refused "C4 map form ':' in bind" "$T/c4.yaml"
conf "$T/c5.yaml" "  - bind: \"$T/plain\"
    target: \"/ref/a:b\"";                         refused "C5 map form ':' in target" "$T/c5.yaml"
conf "$T/c6.yaml" "  - \"$T/x/a:b:ro\"";           refused "C6 relative guest" "$T/c6.yaml"

# --- C7: every reader caller fails closed ----------------------------------
for _fn in _protected_paths_conf_outside_mounts _protected_paths_conf_secrets_dir_mount _protected_paths_conf_bind_mounts; do
  # A missing function also returns non-zero.
  declare -F "$_fn" >/dev/null || { fail "C7 ${_fn} is not defined"; continue; }
  _o=$("$_fn" "$T/c2.yaml" 2>/dev/null); _r=$?
  if [[ $_r -ne 0 ]]; then pass "C7 ${_fn} fails closed on a ':' mount"; else fail "C7 ${_fn} returned 0 (out: $_o)"; fi
done

# --- O1 / O2: the option field ---------------------------------------------
conf "$T/o1.yaml" "  - \"$T/plain:/ref:ro,uid=1000,gid=1000\""
_rows=$(_protected_paths_conf_bind_mounts "$T/o1.yaml")
if [[ "$_rows" == "$T/plain"$'\t'"/ref"$'\t'"ro" ]]; then pass "O1 ro,uid=,gid= reads as ro at /ref"; else fail "O1 misread: $_rows"; fi
conf "$T/o2.yaml" "  - \"$T/plain:/ref:uid=1000,gid=1000\""
_rows=$(_protected_paths_conf_bind_mounts "$T/o2.yaml")
if [[ "$_rows" == "$T/plain"$'\t'"/ref"$'\t'"rw" ]]; then pass "O2 uid=,gid= reads as rw at /ref"; else fail "O2 misread: $_rows"; fi

# --- K1: plain shapes unchanged --------------------------------------------
conf "$T/k1.yaml" "  - \"$T/plain:/w\"
  - \"$T/plain:/r:ro\"
  - \"$T/plain:/v:rw\""
_rows=$(_protected_paths_conf_bind_mounts "$T/k1.yaml")
_want="$T/plain"$'\t'"/w"$'\t'"rw"$'\n'"$T/plain"$'\t'"/r"$'\t'"ro"$'\n'"$T/plain"$'\t'"/v"$'\t'"rw"
if [[ "$_rows" == "$_want" ]]; then pass "K1 plain host:/guest[:ro|rw] rows unchanged"; else fail "K1 rows changed: $_rows"; fi

# --- K2: past the parse step, enforce covers the file -----------------------
printf 'MARKER\n' > "$T/x/a/.env"
conf "$T/k2.yaml" "  - \"$T/x/a:/ref\""
run "$T/k2.yaml"
if [[ $_rc -eq 0 ]] && grep -qF ':/ref/.env' <<<"$_out"; then pass "K2 a plain mount holding .env gets a cover at /ref/.env"; else fail "K2 no cover (rc $_rc, out: $_out, err: $_err)"; fi

# N1-N3 (rip-cage-azco): nosuid is a bare msb mount option operator configs may
# carry (the msb #2121 workaround through msb 0.8.4; the template dropped it in
# rip-cage-t4d9). rc
# reads it as an option, not a guest-path fragment; any other bare word still
# fails closed.
conf "$T/n1.yaml" "  - \"$T/plain:/w:nosuid\"
  - \"$T/plain:/v:rw,nosuid\"
  - \"$T/plain:/r:ro,nosuid\""
_rows=$(_protected_paths_conf_bind_mounts "$T/n1.yaml" 2>"$T/n1.err"); _r=$?
_want="$T/plain"$'\t'"/w"$'\t'"rw"$'\n'"$T/plain"$'\t'"/v"$'\t'"rw"$'\n'"$T/plain"$'\t'"/r"$'\t'"ro"
if [[ $_r -eq 0 && "$_rows" == "$_want" ]]; then pass "N1 :nosuid, :rw,nosuid, :ro,nosuid read as rw/rw/ro"; else fail "N1 misread (rc $_r): $_rows / $(cat "$T/n1.err")"; fi
run "$T/n1.yaml"
if [[ $_rc -eq 0 ]]; then pass "N2 _protected_paths_enforce admits nosuid rows"; else fail "N2 enforce refused nosuid rows (rc $_rc, err: $_err)"; fi
# N4 (rip-cage-l17j): so are noexec and nodev.
conf "$T/n4.yaml" "  - \"$T/plain:/w:noexec\"
  - \"$T/plain:/v:rw,nodev\"
  - \"$T/plain:/r:ro,noexec,nodev\""
_rows=$(_protected_paths_conf_bind_mounts "$T/n4.yaml" 2>"$T/n4.err"); _r=$?
if [[ $_r -eq 0 && "$_rows" == "$_want" ]]; then pass "N4 :noexec, :rw,nodev, :ro,noexec,nodev read as rw/rw/ro"; else fail "N4 misread (rc $_r): $_rows / $(cat "$T/n4.err")"; fi
conf "$T/n3.yaml" "  - \"$T/plain:/ref:nosuidx\""; refused "N3 an unknown bare option still fails closed" "$T/n3.yaml"

# --- E1: the reported repro, end to end ------------------------------------
# rc --output json up --dry-run on the reported config: refused with its own
# code before any msb create, never action would_create. Fake docker + msb
# (tests/_fake-runtime-lib.sh) and a sandboxed HOME keep it off this host.
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
_FAKE_RT=$(fake_runtime_bin "$T/calls.log")
trap 'rm -rf "$T" "$_FAKE_RT"' EXIT
mkdir -p "$T/ws"
printf 'image: rip-cage:latest\nnetwork:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\nmounts:\n  - "%s:/workspace"\n  - "%s:/ref/a:b:ro"\n' "$T/ws" "$T/x/a:b" > "$T/e1.yaml"
_e1=$(PATH="${_FAKE_RT}:${PATH}" RC_CAGE_CONF="$T/e1.yaml" "${REPO_ROOT}/rc" --output json up --dry-run "$T/ws" 2>"$T/e1.err"); _e1_rc=$?
if [[ $_e1_rc -ne 0 ]] && grep -q '"MOUNT_PATH_AMBIGUOUS"' <<<"$_e1"; then
  pass "E1 rc up --dry-run refuses the reported config with MOUNT_PATH_AMBIGUOUS (exit $_e1_rc)"
else
  fail "E1 rc up --dry-run did not refuse by code (rc $_e1_rc, out: $_e1, err: $(cat "$T/e1.err"))"
fi
if grep -q 'would_create' <<<"$_e1"; then fail "E1 still reports would_create"; else pass "E1 no would_create"; fi
if grep -q '^msb create' "$T/calls.log" 2>/dev/null; then fail "E1 reached msb create"; else pass "E1 no msb create call"; fi

echo ""
if [[ $FAILURES -eq 0 ]]; then echo "All checks passed."; exit 0; fi
echo "${FAILURES} check(s) failed."; exit 1

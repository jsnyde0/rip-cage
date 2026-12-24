#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && pass || fail is the file idiom; single-quoted stub bodies expand at stub run time
# tests/test-claude-hook-state-shapes.sh -- rip-cage-n7kw.16.3: the Claude-specific
# parts of session persistence live in the claude recipe's hook
# (examples/claude/init.d/10-claude), not in rc:
#   K1 the hook derives Claude's project key from RC_HOST_WORKSPACE exactly as
#      rc's retired _rc_host_project_key did (QA case `proj C.d_x` -> `proj-C-d-x`)
#   K2 non-ASCII: one `-` per UTF-16 code unit, as Claude's own encoding
#      (JS replace(/[^a-zA-Z0-9]/g, "-")); observed with claude 2.1.347:
#      `Café 日本 x🙂y` -> `Caf-----x--y` (the emoji is two code units)
#   F1-F3 _rc_claude_resolve_key: RC_HOST_WORKSPACE wins; RC_HOST_PROJECT_KEY
#      alone (a cage created by the rc before n7kw.16.3) is used as is; neither
#      gives an empty key
#   W1 the template's two narrowed rows: no shape warning
#   W2 a whole ~/.claude mount: one UNSUPPORTED warning naming the template lines
#   W3 a legacy whole ~/.claude/projects mount: one narrowing warning
#   W4 a projects/<other key> mount: one warning naming this project's key
#   W5 nothing mounted under ~/.claude: no shape warning (rc warns, before boot)
#   H1 the hook's top level resolves the key with _rc_claude_resolve_key (its
#      RC_HOST_PROJECT_KEY fallback a marked debt) and runs the shape check
# The functions are extracted from the hook and fed a fixture mounts file.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="${SCRIPT_DIR}/../examples/claude/init.d/10-claude"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FN="${T}/fns.sh"
for _f in _is_mountpoint _rc_mount_below _rc_claude_key _rc_claude_resolve_key _rc_claude_mount_shape_warn; do
  awk -v n="$_f" '$0 ~ "^" n "\\(\\)" { f=1 } f { print } f && /^\}$/ { exit }' "$HOOK" >> "$FN"
  grep -q "^${_f}()" "$FN" || { echo "FAIL: ${_f} not found in the claude hook"; exit 1; }
done

KEY=$(bash -c 'source "$1"; _rc_claude_key "/tmp/proj C.d_x"' _ "$FN")
[[ "$KEY" == "-tmp-proj-C-d-x" ]] && pass "K1 '/tmp/proj C.d_x' -> '-tmp-proj-C-d-x'" || fail "K1 got '${KEY}'"

K2=$(bash -c 'source "$1"; _rc_claude_key "/tmp/Café 日本 x🙂y"' _ "$FN")
[[ "$K2" == "-tmp-Caf-----x--y" ]] && pass "K2 non-ASCII: one '-' per UTF-16 code unit ('-tmp-Caf-----x--y')" || fail "K2 got '${K2}'"

# resolve [WORKSPACE] [PROJECT_KEY] -- run _rc_claude_resolve_key in a clean env
resolve() {
  env -u RC_HOST_WORKSPACE -u RC_HOST_PROJECT_KEY ${1:+RC_HOST_WORKSPACE="$1"} ${2:+RC_HOST_PROJECT_KEY="$2"} \
    bash -c 'source "$1"; _rc_claude_resolve_key' _ "$FN"
}
R=$(resolve "/tmp/proj C.d_x" "-stale-key")
[[ "$R" == "-tmp-proj-C-d-x" ]] && pass "F1 RC_HOST_WORKSPACE wins over RC_HOST_PROJECT_KEY" || fail "F1 got '${R}'"
R=$(resolve "" "-old-rc-key")
[[ "$R" == "-old-rc-key" ]] && pass "F2 RC_HOST_PROJECT_KEY alone (cage from the old rc) is used as is" || fail "F2 got '${R}'"
R=$(resolve "" "")
[[ -z "$R" ]] && pass "F3 neither variable: empty key" || fail "F3 got '${R}'"

# warn MOUNT_POINT... -> ERR (the hook's stderr), NW (warning count)
warn() {
  local _m="${T}/mounts" _p
  : > "$_m"
  echo "/dev/vda1 / ext4 rw 0 0" >> "$_m"
  for _p in "$@"; do printf 'tag %s virtiofs rw 0 0\n' "${_p// /\\040}" >> "$_m"; done
  ERR=$(bash -c 'source "$1"; _rc_claude_mount_shape_warn "$2" "$3"' _ "$FN" "$KEY" "$_m" 2>&1 >/dev/null)
  NW=$(grep -c 'WARNING' <<<"$ERR")
}
P=/home/agent/.claude/projects
warn /workspace "$P/$KEY" /home/agent/.claude/sessions
[[ "$NW" -eq 0 ]] && pass "W1 template rows: no warning" || fail "W1 ${ERR}"
warn /workspace /home/agent/.claude
[[ "$NW" -eq 1 && "$ERR" == *UNSUPPORTED* && "$ERR" == *"~/.claude/projects/${KEY}"* && "$ERR" == *"rc up --replace"* ]] && pass "W2 whole ~/.claude: one UNSUPPORTED warning naming the template lines" || fail "W2 ${ERR}"
warn /workspace "$P" /home/agent/.claude/sessions
[[ "$NW" -eq 1 && "$ERR" == *"whole ~/.claude/projects"* && "$ERR" == *"~/.claude/projects/${KEY}"* ]] && pass "W3 whole projects dir: one narrowing warning" || fail "W3 ${ERR}"
warn /workspace "$P/-other-key" /home/agent/.claude/sessions
[[ "$NW" -eq 1 && "$ERR" == *"not this project's key ${KEY}"* ]] && pass "W4 projects/<other key>: one warning naming ${KEY}" || fail "W4 ${ERR}"
warn /workspace
[[ "$NW" -eq 0 ]] && pass "W5 nothing under ~/.claude: no hook warning (rc warns pre-launch)" || fail "W5 ${ERR}"

if grep -q '^_rc_key="$(_rc_claude_resolve_key)"$' "$HOOK" \
    && grep -q 'debt:' <<<"$(grep -B4 '^_rc_claude_resolve_key()' "$HOOK")" \
    && grep -q '^_rc_claude_mount_shape_warn "$_rc_key"$' "$HOOK"; then
  pass "H1 the hook's top level resolves the key (RC_HOST_PROJECT_KEY fallback marked debt:) and runs the shape check"
else
  fail "H1 the hook's top-level wiring is missing"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All checks passed"; exit 0; fi
echo "${FAILURES} check(s) FAILED"; exit 1

#!/usr/bin/env bash
# tests/test-init-mountpoint-escapes.sh -- the claude init hook's mountpoint test reads
# /proc/mounts, which escapes space/tab/newline/backslash as octal (\040 ...).
# `_is_mountpoint` (examples/claude/init.d/10-claude) must match the decoded path
# (rip-cage-p4ss.7 QA fold-in). Host-only: the function takes an optional
# mounts-file argument so no live mount is needed.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT="${SCRIPT_DIR}/../examples/claude/init.d/10-claude"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

FN_FILE=$(mktemp "${TMPDIR:-/tmp}/rc-mp-fn-XXXXXX")
awk '/^_is_mountpoint\(\)/ { f=1 } f { print } f && /^\}$/ { exit }' "$INIT" > "$FN_FILE"
[[ -s "$FN_FILE" ]] || { echo "FAIL  _is_mountpoint not found in the claude hook"; exit 1; }

M=$(mktemp "${TMPDIR:-/tmp}/rc-mp-XXXXXX")
cat > "$M" <<'MOUNTS'
virtiofs /home/agent/.claude/projects/-tmp-plain virtiofs rw 0 0
virtiofs /home/agent/.claude/projects/-tmp-proj\040C-d virtiofs rw 0 0
virtiofs /home/agent/.claude/projects/a\134b virtiofs rw 0 0
MOUNTS

_t() { # WANT PATH
  local _got=0
  bash -c 'source "$1"; _is_mountpoint "$2" "$3"' _ "$FN_FILE" "$2" "$M" || _got=$?
  if [[ "$_got" -eq "$1" ]]; then pass "$2 -> $1"; else fail "$2 -> $1" "got $_got"; fi
}
_t 0 "/home/agent/.claude/projects/-tmp-plain"
_t 0 "/home/agent/.claude/projects/-tmp-proj C-d"
_t 0 '/home/agent/.claude/projects/a\b'
_t 1 "/home/agent/.claude/projects/-tmp-other"
find "$M" "$FN_FILE" -delete
echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

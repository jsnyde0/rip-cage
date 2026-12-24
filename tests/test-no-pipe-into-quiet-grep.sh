#!/usr/bin/env bash
# test-no-pipe-into-quiet-grep.sh -- no test feeds a variable to a quiet grep
# through a pipe (rip-cage-b8kd.70).
#
# A quiet grep exits at its first match. The echo, printf or cat that feeds it can
# then die of SIGPIPE, and under pipefail that turns a real match into a failure: a
# false red that shows up under load. Use a here-string: grep -q PATTERN <<<"$var"
#
# Scans every *.sh under tests/. A line that must keep the pipe goes, as printed,
# into tests/quiet-grep-pipe-allowlist, which is meant to stay empty.
#
#   Q1 no unlisted pipe.
#   Q2 every allowlist entry still matches a hit.
#   S1 self-check: each planted shape is caught.
#   S2 self-check: safe shapes are not.
#
# Not covered: a pipe from any other command (awk, msb, another grep).
# Host-only: awk; no docker, no msb.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALLOW="${SCRIPT_DIR}/quiet-grep-pipe-allowlist"
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

echo "=== test-no-pipe-into-quiet-grep.sh ==="

T=$(mktemp -d /tmp/rc-quietgrep-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

# A word run with no unquoted | ; or &, so a pipe inside quotes does not end it.
# shellcheck disable=SC2089 # regex text handed to awk, never run as a command
_ARGS='("([^"\\]|\\.)*"|'\''[^'\'']*'\''|>&|\\.|[^|;&"'\''\\])*'
PIPE_RE='(^|[;&|({!]|then|do|if|elif|else|while|until)[[:space:]]*(echo|printf|cat)[[:space:]]'"${_ARGS}"'[|][[:space:]]*[ef]?grep[[:space:]]+([^|;&)]*[[:space:]])?(-[[:alpha:]]*q[[:alpha:]]*|--quiet|--silent)([[:space:]]|$)'
# shellcheck disable=SC2090 # same regex text
export PIPE_RE

# _hits DIR -> "file: trimmed line" per hit; a line continued with \ or | is joined first.
_hits() {
  (
    cd "$1" || exit 1
    find . -type f -name '*.sh' | sort | while IFS= read -r f; do
      awk -v file="${f#./}" '
        BEGIN { re = ENVIRON["PIPE_RE"] }
        buf == "" && /^[[:space:]]*#/ { next }
        {
          buf = buf $0
          if (buf ~ /\\$/) { buf = substr(buf, 1, length(buf) - 1); next }
          if (buf ~ /[|][[:space:]]*$/) next
          rest = buf
          while (match(rest, re)) {
            if (index(substr(rest, RSTART, RLENGTH), "$")) {
              sub(/^[[:space:]]+/, "", buf); print file ": " buf; break
            }
            rest = substr(rest, RSTART + RLENGTH)
          }
          buf = ""
        }' "$f"
    done
  )
}

# _minus A B -> lines of A that are not in B.
_minus() { awk 'FILENAME == ARGV[1] { seen[$0] = 1; next } !($0 in seen)' "$2" "$1"; }

if [[ ! -f "$ALLOW" ]]; then
  fail "allowlist readable" "$ALLOW is missing"
  echo "--- Results: ${FAILURES} failure(s) ---"; exit 1
fi
awk '!/^[[:space:]]*(#|$)/' "$ALLOW" > "$T/entries"
_hits "$SCRIPT_DIR" > "$T/hits"

_out=$(_minus "$T/hits" "$T/entries")
if [[ -z "$_out" ]]; then
  pass "Q1 no test pipes a variable into a quiet grep"
else
  fail "Q1 $(wc -l <<<"$_out" | tr -d ' ') pipe(s) into a quiet grep (use: grep -q PATTERN <<<\"\$var\")" $'\n'"$_out"
fi

_stale=$(_minus "$T/entries" "$T/hits")
if [[ -z "$_stale" ]]; then
  pass "Q2 every allowlist entry still matches a hit"
else
  fail "Q2 stale allowlist entries (delete them)" $'\n'"$_stale"
fi

# Planted text is assembled from parts so that this file does not match itself.
_g='gr''ep'
mkdir "$T/bad" "$T/good"
# shellcheck disable=SC2016,SC1003 # literal fixture text: the single quotes must not expand
{
  printf '%s\n' 'echo "$x" | '"$_g"' -q y'
  printf '%s\n' 'if ! printf '\''%s\n'\'' "$x" | '"$_g"' -F -qi -- "a|b"; then :; fi'
  printf '%s\n' '[[ $rc -eq 0 ]] && printf "%s|%s" "$x" "$y" | '"$_g"' -Eq y'
  printf '%s\n' 'r=$(cat "$f" 2>&1 | '"$_g"' --quiet y && echo yes)'
  printf '%s\n' 'echo "$x" \' '  | '"$_g"' -q y'
} > "$T/bad/planted.sh"
# shellcheck disable=SC2016 # literal fixture text
{
  printf '%s\n' "$_g"' -q y <<<"$x"'
  printf '%s\n' '# echo "$x" | '"$_g"' -q y'
  printf '%s\n' 'echo "$x" | '"$_g"' -c y'
  printf '%s\n' '[[ "$(echo "$x" | '"$_g"' -c y)" -eq 1 ]]'
  printf '%s\n' 'echo "$x"; msb image list | '"$_g"' -q y'
} > "$T/good/safe.sh"

_n=$(_hits "$T/bad" | wc -l | tr -d ' ')
if [[ "$_n" == 5 ]]; then
  pass "S1 all 5 planted pipes are caught"
else
  fail "S1 planted pipes caught: ${_n} of 5" $'\n'"$(_hits "$T/bad")"
fi
_out=$(_hits "$T/good")
if [[ -z "$_out" ]]; then
  pass "S2 safe shapes are not flagged"
else
  fail "S2 safe shapes flagged" $'\n'"$_out"
fi

echo "--- Results: ${FAILURES} failure(s) ---"
[[ "$FAILURES" -eq 0 ]]

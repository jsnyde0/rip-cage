#!/usr/bin/env bash
# test-no-pipe-into-quiet-grep.sh -- nothing in rc, cli/, cage/,
# examples/ or tests/ is piped into a quiet grep (rip-cage-b8kd.70, .71, .72).
#
# A quiet grep exits at its first match. The command that feeds it can then
# die of SIGPIPE, and under pipefail that turns a real match into a failure. It made
# live suites skip themselves with exit 0 (msb image list, 22 of 150 tries).
# Use a here-string: grep -q PATTERN <<<"$var", or <<<"$(command)"
# With -v or a pattern that matches an empty line, no output is not no match: a
# here-string always holds one line. Use [[ -n "$(command | grep -v ...)" ]] there.
#
# Scans every *.sh and every file with a shell #! line there. A line that must keep the pipe goes, as printed,
# into tests/quiet-grep-pipe-allowlist with its reason.
#
#   Q1 no unlisted pipe.
#   Q2 every allowlist entry still matches a hit.
#   S1 self-check: each planted shape is caught.
#   S2 self-check: safe shapes are not.
#   S3 self-check: a planted pipe is caught in each of the five places.
#
# Host-only: awk; no docker, no msb.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTS=(rc cli cage examples tests)
ALLOW="${SCRIPT_DIR}/quiet-grep-pipe-allowlist"
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

echo "=== test-no-pipe-into-quiet-grep.sh ==="

T=$(mktemp -d /tmp/rc-quietgrep-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

# One pipe, not the || operator, then a grep with a q flag.
PIPE_RE='(^|[^|])[|][[:space:]]*[ef]?grep[[:space:]]+([^|;&)]*[[:space:]])?(-[[:alpha:]]*q[[:alpha:]]*|--quiet|--silent)([[:space:]]|$)'
export PIPE_RE

# _hits DIR [ROOT...] -> "file: trimmed line" per hit under DIR's ROOTs (default:
# all of DIR); a line continued with \ or | is joined first.
_hits() {
  (
    cd "$1" || exit 1; shift
    [[ $# -gt 0 ]] || set -- .
    find "$@" -type f | sort | while IFS= read -r f; do
      if [[ "$f" != *.sh ]]; then
        first=""; IFS= read -r first 2>/dev/null < "$f"
        [[ "$first" =~ ^#!.*(/|[[:space:]])(ba|z)?sh([[:space:]]|$) ]] || continue
      fi
      awk -v file="${f#./}" '
        BEGIN { re = ENVIRON["PIPE_RE"] }
        buf == "" && /^[[:space:]]*#/ { next }
        {
          buf = buf $0
          if (buf ~ /\\$/) { buf = substr(buf, 1, length(buf) - 1); next }
          if (buf ~ /[|][[:space:]]*$/) next
          if (buf ~ re) { sub(/^[[:space:]]+/, "", buf); print file ": " buf }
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
_hits "${SCRIPT_DIR}/.." "${ROOTS[@]}" > "$T/hits"

_out=$(_minus "$T/hits" "$T/entries")
if [[ -z "$_out" ]]; then
  pass "Q1 nothing is piped into a quiet grep"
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
  printf '%s\n' 'if ! msb image list 2>&1 | '"$_g"' -qF "$y"; then :; fi'
  printf '%s\n' 'awk 1 "$f" | sort | '"$_g"' -vq y'
} > "$T/bad/planted.sh"
# shellcheck disable=SC2016 # literal fixture text
{
  printf '%s\n' "$_g"' -q y <<<"$x"'
  printf '%s\n' '# echo "$x" | '"$_g"' -q y'
  printf '%s\n' 'echo "$x" | '"$_g"' -c y'
  printf '%s\n' '[[ "$(echo "$x" | '"$_g"' -c y)" -eq 1 ]]'
  printf '%s\n' '[[ -z "$x" ]] || '"$_g"' -q y "$f"'
} > "$T/good/safe.sh"

_n=$(_hits "$T/bad" | wc -l | tr -d ' ')
if [[ "$_n" == 7 ]]; then
  pass "S1 all 7 planted pipes are caught"
else
  fail "S1 planted pipes caught: ${_n} of 7" $'\n'"$(_hits "$T/bad")"
fi
_out=$(_hits "$T/good")
if [[ -z "$_out" ]]; then
  pass "S2 safe shapes are not flagged"
else
  fail "S2 safe shapes flagged" $'\n'"$_out"
fi

mkdir -p "$T/tree/cli" "$T/tree/cage/boot" "$T/tree/examples/x/init.d" "$T/tree/tests"
for _f in rc cli/a.sh cage/boot/tool examples/x/init.d/10-x tests/t.sh; do
  printf '%s\n' '#!/usr/bin/env bash' 'cmd | '"$_g"' -q y' >> "$T/tree/$_f"
done
_out=$(_hits "$T/tree" "${ROOTS[@]}")
if [[ "$(wc -l <<<"$_out" | tr -d ' ')" == "${#ROOTS[@]}" ]]; then
  pass "S3 a planted pipe is caught in each of: ${ROOTS[*]}"
else
  fail "S3 planted pipes caught per place" $'\n'"$_out"
fi

echo "--- Results: ${FAILURES} failure(s) ---"
[[ "$FAILURES" -eq 0 ]]

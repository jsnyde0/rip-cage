#!/usr/bin/env bash
# tests/test-floor-names-no-agent.sh -- rc and the floor name no agent
# (rip-cage-n7kw.16.5, closing n7kw.16's verification target).
#
# Greps the surface rc owns for claude|\bpi\b|codex|tmux|herdr (case-insensitive):
#   rc, cli/*.sh, cli/lib/*, cage/floor/*, the floor's substrate parts
#   (cage/substrate/ files the floor-base stage COPYs), cage/boot/boot.json, and
#   cage/Dockerfile from its first line up to `FROM floor-base AS default` (the
#   builder stages, floor-base and the floor label stage).
# Out of the grep by design: the default stage (it carries the claude and pi
# recipe blocks), cage/substrate/skill-server.py (only the claude recipe COPYs
# it), share/rip-cage/ (operator-editable templates and data), examples/ and
# tests/.
#
# Every hit must match an entry in tests/floor-agent-name-allowlist, one line:
#   <path> :: <the hit's line, leading/trailing blanks trimmed> :: <reason>
# An entry matches one line's exact text, never a whole file, so a second
# mention added to an allowlisted file still fails. An entry that matches no
# hit fails too, so the list shrinks as mentions go.
#
#   F1 every hit is allowlisted.
#   F2 every allowlist entry is well-formed (path, line, non-empty reason).
#   F3 every allowlist entry still matches a hit.
#   S1 self-check: a claude mention planted in a copy of cli/up.sh is caught.
#
# Host-only: grep and awk; no docker, no msb.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ALLOW="${RC_AGENT_NAME_ALLOWLIST:-${SCRIPT_DIR}/floor-agent-name-allowlist}"
PATTERN='claude|\bpi\b|codex|tmux|herdr'
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

echo "=== test-floor-names-no-agent.sh ==="

T=$(mktemp -d /tmp/rc-floornames-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

# _hits ROOT -> one "path<TAB>trimmed line" per matching line, paths relative to ROOT.
_hits() {
  local root="$1" f
  (
    cd "$root" || exit 1
    for f in rc cli/*.sh cli/lib/* cage/floor/* \
             cage/substrate/as-agent.c cage/substrate/bd-wrapper.sh cage/substrate/host-tool \
             cage/boot/boot.json; do
      [[ -f "$f" ]] || continue
      grep -i -E "$PATTERN" "$f" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
        | while IFS= read -r line; do printf '%s\t%s\n' "$f" "$line"; done
    done
    awk '/^FROM floor-base AS default$/ { exit } { print }' cage/Dockerfile \
      | grep -i -E "$PATTERN" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
      | while IFS= read -r line; do printf 'cage/Dockerfile\t%s\n' "$line"; done
  )
}

# _entries -> one "path<TAB>line" per allowlist entry; malformed entries to $T/bad.
_entries() {
  : > "$T/bad"
  awk -v bad="$T/bad" '
    /^[[:space:]]*(#|$)/ { next }
    {
      n = split($0, a, / :: /)
      if (n != 3 || a[1] == "" || a[2] == "" || a[3] ~ /^[[:space:]]*$/) { print NR ": " $0 > bad; next }
      print a[1] "\t" a[2]
    }' "$ALLOW"
}

# _unlisted HITS ENTRIES -> hits with no matching entry.
# FILENAME, not NR == FNR: an empty first file would make every line look like it.
_unlisted() { awk -F'\t' 'FILENAME == ARGV[1] { ok[$0] = 1; next } !($0 in ok)' "$2" "$1"; }

if [[ ! -f "$ALLOW" ]]; then
  fail "allowlist readable" "$ALLOW is missing"
  echo "--- Results: ${FAILURES} failure(s) ---"; exit 1
fi

_hits "$REPO_ROOT" > "$T/hits"
_entries > "$T/entries"

# F1
_out=$(_unlisted "$T/hits" "$T/entries")
if [[ -z "$_out" ]]; then
  pass "F1 every agent-name hit in rc and the floor is allowlisted ($(wc -l < "$T/hits") hits)"
else
  fail "F1 unlisted agent names (reword the line, or add an entry with a reason to ${ALLOW#"${REPO_ROOT}"/})" $'\n'"$_out"
fi

# F2
if [[ ! -s "$T/bad" ]]; then
  pass "F2 every allowlist entry has a path, a line and a reason"
else
  fail "F2 malformed allowlist entries" $'\n'"$(cat "$T/bad")"
fi

# F3
_stale=$(awk -F'\t' 'FILENAME == ARGV[1] { hit[$0] = 1; next } !($0 in hit)' "$T/hits" "$T/entries")
if [[ -z "$_stale" ]]; then
  pass "F3 every allowlist entry still matches a hit"
else
  fail "F3 stale allowlist entries (delete them)" $'\n'"$_stale"
fi

# S1: plant a mention in a copy of the tree's cli/up.sh; F1's check must catch it.
mkdir -p "$T/tree/cli" "$T/tree/cage"
cp "$REPO_ROOT/cli/up.sh" "$T/tree/cli/up.sh"
cp "$REPO_ROOT/cage/Dockerfile" "$T/tree/cage/Dockerfile"
echo '# the claude session starts here' >> "$T/tree/cli/up.sh"
_hits "$T/tree" > "$T/planted-hits"
if grep -qF 'the claude session starts here' <<<"$(_unlisted "$T/planted-hits" "$T/entries")"; then
  pass "S1 self-check: a claude mention added to cli/up.sh is caught"
else
  fail "S1 self-check" "a planted claude line in cli/up.sh was not reported"
fi

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

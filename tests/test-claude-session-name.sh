#!/usr/bin/env bash
# tests/test-claude-session-name.sh -- HOST-ONLY consumer test for the claude
# recipe's per-session dir (rip-cage-n7kw.4, ADR-027 D3 "Evolved in place
# 2026-12-09"): the wrapper picks its dir from RC_SESSION_NAME alone.
#
# A stub third multiplexer is a process that exports only RC_SESSION_NAME. The
# wrapper must not learn its name: two sessions get two dirs, an unset variable
# gets today's `default` dir, and a multiplexer's own variables (TMUX,
# HERDR_SESSION) alone select nothing.
#
# Method mirrors tests/test-claude-recipe-bypass-preaccept.sh: the real wrapper
# copied to a tmp file with REAL_CLAUDE sed-patched to a stub, scratch HOME.
#
# Cases:
#   S0  positive sentinel -- the wrapper runs and creates the default dir
#   S1  two stub-multiplexer sessions -> two distinct dirs, each named for its session
#   S2  RC_SESSION_NAME unset -> ~/.claude-sessions/default
#   S3  TMUX / HERDR_SESSION set, RC_SESSION_NAME unset -> still default
#   S4  a name that would escape the sessions dir falls back to default
#   S5  an explicit CLAUDE_CONFIG_DIR still wins over RC_SESSION_NAME
#   S6  the wrapper names no multiplexer (grep)
#   S7  every asset the 10-claude init hook links into ~/.claude is linked into the
#       session dir too: Claude reads them from CLAUDE_CONFIG_DIR only, so a missing
#       one is silently ignored (output-styles was, rip-cage-r69f.15)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER="${RC_WRAPPER_UNDER_TEST:-${SCRIPT_DIR}/../examples/claude/claude-session-wrapper.sh}"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1${2:+ -- $2}"; }

echo "=== test-claude-session-name.sh ==="

WORK=$(mktemp -d "${TMPDIR:-/tmp}/rc-n7kw4-XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/.claude"

STUB="$WORK/stub-claude"
ENVDUMP="$WORK/env-dump.txt"
# shellcheck disable=SC2016  # the stub script must expand CLAUDE_CONFIG_DIR at its own run time
printf '#!/usr/bin/env bash\nprintf "%%s" "${CLAUDE_CONFIG_DIR:-UNSET}" > "%s"\n' "$ENVDUMP" > "$STUB"
chmod +x "$STUB"
W="$WORK/wrapper.sh"
cp "$WRAPPER" "$W"
sed -i.bak "s#^REAL_CLAUDE=.*#REAL_CLAUDE=${STUB}#" "$W"
chmod +x "$W"

# run_wrapper <env assignments...>: env -i keeps the caller's own TMUX etc. out.
# Prints the CLAUDE_CONFIG_DIR the stub saw.
run_wrapper() {
  rm -f "$ENVDUMP"
  env -i PATH="$PATH" HOME="$WORK" RC_P1P_JSON_BASE=/nonexistent "$@" "$W" --version >/dev/null 2>&1
  cat "$ENVDUMP" 2>/dev/null || echo "NO-EXEC"
}

D="$WORK/.claude-sessions"

# S0 / S2: unset -> default (sentinel: the run reached the stub)
got=$(run_wrapper)
if [[ "$got" == "$D/default" ]]; then pass "S0/S2 RC_SESSION_NAME unset -> ~/.claude-sessions/default"
else fail "S0/S2 unset did not give the default dir" "got: $got"; fi

# S1: stub third multiplexer, two sessions
a=$(run_wrapper RC_SESSION_NAME=stub-one)
b=$(run_wrapper RC_SESSION_NAME=stub-two)
if [[ "$a" == "$D/stub-one" && "$b" == "$D/stub-two" && "$a" != "$b" ]]; then
  pass "S1 two sessions of a stub multiplexer -> two distinct dirs ($a, $b)"
else fail "S1 two sessions did not get two named dirs" "a=$a b=$b"; fi

# S3: the wrapper reads the one variable only
# (HERDR_SESSION alone: the pre-change wrapper gave $D/herdr-sess here, so this discriminates.)
got=$(run_wrapper HERDR_SESSION=herdr-sess)
if [[ "$got" == "$D/default" ]]; then pass "S3 HERDR_SESSION alone selects nothing -> default"
else fail "S3 wrapper still reads HERDR_SESSION" "got: $got"; fi
# RC_SESSION_NAME wins over a multiplexer's own variable
got=$(run_wrapper HERDR_SESSION=herdr-sess RC_SESSION_NAME=stub-one)
if [[ "$got" == "$D/stub-one" ]]; then pass "S3b RC_SESSION_NAME is used even when HERDR_SESSION is also set"
else fail "S3b RC_SESSION_NAME did not win" "got: $got"; fi

# S4: path-escape guard
for bad in "../escape" "a/b" ".." "."; do
  got=$(run_wrapper RC_SESSION_NAME="$bad")
  if [[ "$got" == "$D/default" ]]; then pass "S4 RC_SESSION_NAME='$bad' falls back to default"
  else fail "S4 RC_SESSION_NAME='$bad' not refused" "got: $got"; fi
done

# S5: explicit CLAUDE_CONFIG_DIR wins
got=$(run_wrapper RC_SESSION_NAME=stub-one CLAUDE_CONFIG_DIR="$WORK/explicit")
if [[ "$got" == "$WORK/explicit" ]]; then pass "S5 explicit CLAUDE_CONFIG_DIR still wins"
else fail "S5 explicit CLAUDE_CONFIG_DIR lost" "got: $got"; fi

# S6: no multiplexer named in the wrapper
if hits=$(grep -nE 'TMUX|HERDR|tmux|herdr' "$WRAPPER"); then
  fail "S6 wrapper still names a multiplexer" "$hits"
else pass "S6 grep -nE 'TMUX|HERDR' (and lowercase) on the wrapper returns nothing"; fi

# S7: the list comes from the hook itself, so an asset added there and not here is red.
HOOK="${SCRIPT_DIR}/../examples/claude/init.d/10-claude"
assets=$(sed -n 's/^for _rc_asset in \(.*\); do$/\1/p' "$HOOK")
if [[ " $assets " == *" output-styles "* ]]; then pass "S7 read the hook's asset list ($assets)"
else fail "S7 could not read the hook's asset list" "got: ${assets:-<none>}"; fi
for asset in $assets; do mkdir -p "$WORK/.claude/$asset"; done
run_wrapper RC_SESSION_NAME=assets >/dev/null
for asset in $assets; do
  if [[ "$(readlink "$D/assets/$asset")" == "$WORK/.claude/$asset" ]]; then pass "S7 $asset is linked into the session dir"
  else fail "S7 $asset is not linked into the session dir"; fi
done

echo ""
echo "=== test-claude-session-name.sh complete: $((TOTAL - FAILURES))/$TOTAL passed ==="
exit "$FAILURES"

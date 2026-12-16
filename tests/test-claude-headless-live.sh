#!/usr/bin/env bash
set -uo pipefail

# tests/test-claude-headless-live.sh -- container-tier probe for rip-cage-2dyy:
# headless `claude -p` run from the host into a live cage returns, and the one
# host-side mistake that makes it look hung.
#
# Measured on msb 0.7.4 (rip-cage-2dyy): a non-interactive `msb exec` whose
# stdin was a pipe did not START the guest command until that stdin hit EOF,
# so a caller that left stdin open saw nothing and its timeout read as
# "claude -p hangs". msb 0.7.8 dropped that wait (rip-cage-k56d; measured
# again on 0.8.5: output at once, msb exits when the guest does). With stdin
# closed, claude -p returns, but slowly: 6s to 8.3min in one cage over two
# hours, driven by load in the cage and on the host.
#
#   H1  msb exec with an open stdin pipe runs a guest command that does not
#       read stdin, prints its line and exits 0 within 5s while the pipe is
#       still open (it stays open 8s). If H1 FAILS with nothing printed, msb
#       waits for stdin EOF again: restore the caveat in cage-ops step 1 and
#       examples/claude/README.md.
#   H2  msb exec ... claude -p ... < /dev/null exits 0 with non-empty stdout
#       within RC_HEADLESS_BOUND seconds (default 600)
#
# Reads and execs only: it never creates, stops or reconfigures the cage.
#   RC_HEADLESS_CAGE=<running cage> bash tests/test-claude-headless-live.sh

CAGE="${RC_HEADLESS_CAGE:-}"
BOUND="${RC_HEADLESS_BOUND:-600}"
if ! [[ "$BOUND" =~ ^[1-9][0-9]*$ ]]; then
  echo "FAIL: RC_HEADLESS_BOUND must be a positive integer of seconds, got '${BOUND}'"
  exit 1
fi

if [[ -z "$CAGE" ]]; then
  echo "SKIP: set RC_HEADLESS_CAGE to a running, authed cage (msb ls)"
  exit 0
fi
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not on PATH"
  exit 0
fi
if ! msb exec "$CAGE" -- true < /dev/null >/dev/null 2>&1; then
  echo "SKIP: cage ${CAGE} is not running (msb exec -- true failed)"
  exit 0
fi

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-headless-XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -f "$T"/out "$T"/err; rmdir "$T"' EXIT

# H1 -- perl alarm bounds the call (macOS has no timeout(1)); 142 = SIGALRM.
# The pipe stays open 8s, past the 5s bound: exit 0 with the guest's line
# means msb ran the command and returned without waiting for stdin EOF.
sleep 8 | perl -e 'alarm 5; exec @ARGV' \
  msb exec "$CAGE" -- sh -c 'echo started' > "$T/out" 2>&1
h1_rc=${PIPESTATUS[1]}
if [[ $h1_rc -eq 0 ]] && grep -qx started "$T/out"; then
  pass "H1 open stdin: msb exec ran the guest command and returned within 5s (exit 0)"
elif [[ $h1_rc -eq 142 && ! -s "$T/out" ]]; then
  fail "H1 open stdin: msb exec printed nothing within 5s (exit 142) -- msb waits for stdin EOF again; restore the caveat in .claude/skills/cage-ops step 1 and examples/claude/README.md"
else
  fail "H1 open stdin: msb exec exit ${h1_rc}, output: $(head -c 200 "$T/out" | tr '\n' ' ') -- check the cage"
fi

# H2 -- the shape every caller should use: stdin closed, a generous bound.
start=$SECONDS
perl -e "alarm ${BOUND}; exec @ARGV" \
  msb exec "$CAGE" -- bash -lc 'claude -p "Reply with the single word ok" --output-format text' \
  < /dev/null > "$T/out" 2> "$T/err"
h2_rc=$?
elapsed=$((SECONDS - start))
if [[ $h2_rc -eq 0 && -s "$T/out" ]]; then
  pass "H2 claude -p returned in ${elapsed}s (bound ${BOUND}s): $(head -c 80 "$T/out" | tr '\n' ' ')"
else
  fail "H2 claude -p exit ${h2_rc} after ${elapsed}s (bound ${BOUND}s, 142 = bound hit), stdout '$(head -c 80 "$T/out")', stderr tail: $(tail -n 3 "$T/err" | tr '\n' ' ')"
fi

echo ""
if [[ $FAILURES -eq 0 ]]; then echo "=== all passed ==="; exit 0; fi
echo "=== ${FAILURES} failed ==="
exit 1

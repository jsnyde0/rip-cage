#!/usr/bin/env bash
# MANUAL-ONLY PROBE -- marker: manual-only-probe(live msb cage) -- needs a live msb and a loaded rip-cage image, so no automated tier runs it; run by hand with 'bash tests/test-msb-factory-socket-api-drive.sh'. Whether to wire it into NEEDS_CONTAINER or delete it is rip-cage-b8kd.14's call (rip-cage-1as6.10).
# tests/test-msb-factory-socket-api-drive.sh -- effect-based proof for bead
# rip-cage-lczu (S14): the dotpi-3bi factory stack drives herdr via the
# socket-API pane run/read path (not interactive attach) on msb.
#
# Acceptance (bd show rip-cage-lczu):
#  (1) A dotpi-3bi cage on msb drives a real herdr pane via the socket-API
#      path -- a command run through the socket returns its ACTUAL output
#      read back (real data, not attach-liveness).
#  (2) The pane is correctly sized (no ~4-col headless wrap) when
#      dimensions are set explicitly.
#
# IMAGE UNDER TEST (rip-cage-8jg5.1): the test drives the herdr the image
# itself carries -- built from examples/herdr/Dockerfile.snippet -- and never
# installs its own. It asserts the in-cage `herdr --version` equals the
# snippet's pinned release, so a stale cached image (rip-cage-i3wv) fails
# loudly instead of passing on an old herdr. Build one with:
#   printf 'FROM rip-cage:latest\n' > Dockerfile; cat examples/herdr/Dockerfile.snippet >> Dockerfile
#   (plus boot-fragment.json + scripted-attach.py beside it)
#   RC_IMAGE=<tag> ./rc build --file Dockerfile
# then run with RC_TEST_IMAGE=<tag>. The guest gets no network at all: the
# drive path below is guest-local only.
#
# DESIGN FINDING (Fable ruling 4 -- the denied-TCP limit is a design
# finding, not a thing to test around): this entire drive path is
# HOST->GUEST only -- the host runs `msb exec`/`msb exec -t` into the guest
# CLI, and the herdr control surface itself is a guest-local UNIX domain
# socket, never TCP. No leg of the socket-API pane run/read path requires
# guest->host TCP, so how msb treats a denied TCP destination
# (fake-accept on msb <0.6.10, immediate failure on 0.6.18) is simply not
# implicated here. (A *future* factory leg that needed the cage to reach a
# host-side service directly -- e.g. the parked host-service beads seam,
# ADR-029 D7 -- would be the trigger for that finding, not this one.)
#
# Session-scoped socket path (epic gotcha 1) and explicit pane sizing via
# a host-driven sized PTY into `msb exec -t` (epic gotcha 2) are both
# exercised for real. Gotcha 2's proof is a DIFFERENTIAL against the
# unsized baseline: the pane's layout is recorded before the sized client
# attaches and must change to the sized figures after, and the same wide
# token must read back as one UNWRAPPED line post-sizing. herdr up to 0.7.x
# also hard-wrapped that token pre-sizing (the original gotcha); herdr 0.9.0
# no longer does -- its unsized headless pane reads 120x40 (measured
# 2026-09-29, rip-cage-8jg5.1) -- so the pre-sizing wrap is reported, not
# asserted.
#
# NEEDS_MSB + a pre-built image carrying herdr (RC_TEST_IMAGE, default
# rip-cage:latest) + python3 (host-side PTY sizer). Self-skips otherwise,
# including when the image has no herdr at all. RC_TEST_MEMORY caps the
# guest (default 1G).

set -uo pipefail

MSB_BIN="$(command -v msb || true)"
IMAGE="${RC_TEST_IMAGE:-rip-cage:latest}"
MEMORY="${RC_TEST_MEMORY:-1G}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SNIPPET="${SCRIPT_DIR}/../examples/herdr/Dockerfile.snippet"
SESSION="dotpi3bi"
PANE="w1:p1"
FAILURES=0
TOTAL=0

# pane_dims <pane-layout-json> -> "WIDTHxHEIGHT" of the pane's rect, or empty
# when the input is not a parseable layout (an error string, say).
pane_dims() {
  python3 -c 'import json,sys
try:
    r = json.loads(sys.stdin.read())["result"]["layout"]["panes"][0]["rect"]
    print("%dx%d" % (r["width"], r["height"]))
except Exception:
    pass' <<<"$1"
}

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

if [[ -z "$MSB_BIN" ]]; then
  echo "SKIP: msb not available -- skipping $(basename "$0")"
  exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: python3 not available (needed for the host-driven sized-PTY sizer) -- skipping $(basename "$0")"
  exit 0
fi
if ! msb image list --format json 2>/dev/null | grep -qF "$IMAGE"; then
  echo "SKIP: no pre-built ${IMAGE} in msb's local image cache -- skipping $(basename "$0")"
  exit 0
fi

NAME="factory-drive-$$"
SIZER_PID=""
cleanup() {
  [[ -n "$SIZER_PID" ]] && kill "$SIZER_PID" >/dev/null 2>&1
  msb remove --force "$NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

EXPECTED_VERSION=$(sed -n 's#.*releases/download/v\([0-9][0-9.]*\)/herdr-linux.*#\1#p' "$SNIPPET" | head -1)
if [[ -z "$EXPECTED_VERSION" ]]; then
  echo "FAIL: could not read the pinned herdr version from ${SNIPPET}"
  exit 1
fi

echo "=== SETUP: create cage from ${IMAGE}, check its baked herdr, start a NAMED-SESSION headless server ==="
if ! msb create "$IMAGE" --name "$NAME" --memory "$MEMORY" --net-default deny >/dev/null 2>&1; then
  fail "setup: msb create failed"
  echo ""
  echo "=== test-msb-factory-socket-api-drive.sh: ${FAILURES}/${TOTAL} failure(s) (aborting) ==="
  exit 1
fi

if ! msb exec "$NAME" -- sh -c 'command -v herdr' </dev/null >/dev/null 2>&1; then
  echo "SKIP: ${IMAGE} carries no herdr -- build an image from examples/herdr/Dockerfile.snippet and set RC_TEST_IMAGE -- skipping $(basename "$0")"
  exit 0
fi
VERSION_OUT=$(msb exec "$NAME" -- herdr --version </dev/null 2>&1)
if [[ "$VERSION_OUT" == "herdr ${EXPECTED_VERSION}" ]]; then
  pass "setup: in-cage herdr --version reads '${VERSION_OUT}', the pin in examples/herdr/Dockerfile.snippet"
else
  fail "setup: in-cage herdr is not the snippet's pin v${EXPECTED_VERSION} (stale image? rip-cage-i3wv)" "$VERSION_OUT"
  echo ""
  echo "=== test-msb-factory-socket-api-drive.sh: ${FAILURES}/${TOTAL} failure(s) (aborting) ==="
  exit 1
fi

# Headless named-session server: the factory pattern (not `herdr` interactive
# attach). A bare `&` backgrounding is proven (rip-cage-rj68/S6 precedent) to
# survive across separate `msb exec` calls on an already-`create`d sandbox.
msb exec "$NAME" -- sh -c "herdr --session ${SESSION} server > /tmp/herdr-session.log 2>&1 &" >/dev/null 2>&1
sleep 1
STATUS_JSON=$(msb exec "$NAME" -- herdr --session "$SESSION" status server --json 2>&1)
if echo "$STATUS_JSON" | grep -q '"running":true'; then
  pass "setup: a real named-session herdr server is running in-guest"
else
  fail "setup: expected the named-session server to report running" "$STATUS_JSON"
  echo ""
  echo "=== test-msb-factory-socket-api-drive.sh: ${FAILURES}/${TOTAL} failure(s) (aborting) ==="
  exit 1
fi

echo ""
echo "=== GOTCHA 1 (socket path): a --session NAME server's socket is session-scoped, not the default path ==="
SESSION_SOCK=$(msb exec "$NAME" -- sh -c "test -S ~/.config/herdr/sessions/${SESSION}/herdr.sock && echo present" 2>/dev/null)
DEFAULT_SOCK=$(msb exec "$NAME" -- sh -c 'test -S ~/.config/herdr/herdr.sock && echo present || echo absent' 2>/dev/null)
if [[ "$SESSION_SOCK" == "present" ]]; then
  pass "GOTCHA1: session-scoped socket exists at ~/.config/herdr/sessions/${SESSION}/herdr.sock"
else
  fail "GOTCHA1: expected the session-scoped socket to exist" "got '${SESSION_SOCK}'"
fi
if [[ "$DEFAULT_SOCK" == "absent" ]]; then
  pass "GOTCHA1: the DEFAULT herdr.sock path was never created (proves the session-scoped path is real, not a copy/alias)"
else
  fail "GOTCHA1: expected no default-path socket for a --session server" "got '${DEFAULT_SOCK}'"
fi

echo ""
echo "=== Materialize a pane via the socket API (no interactive attach) ==="
WS_OUT=$(msb exec "$NAME" -- herdr --session "$SESSION" workspace create --label factory --cwd /home/agent 2>&1)
if echo "$WS_OUT" | grep -q "\"pane_id\":\"${PANE}\""; then
  pass "socket-API workspace create materialized pane ${PANE}"
else
  fail "socket-API workspace create did not materialize the expected pane" "$WS_OUT"
  echo ""
  echo "=== test-msb-factory-socket-api-drive.sh: ${FAILURES}/${TOTAL} failure(s) (aborting) ==="
  exit 1
fi

echo ""
echo "=== GOTCHA 2 baseline: record the unsized pane's layout and whether a long line wraps BEFORE explicit sizing ==="
UNSIZED_LAYOUT=$(msb exec "$NAME" -- herdr --session "$SESSION" pane layout --pane "$PANE" </dev/null 2>&1)
UNSIZED_DIMS=$(pane_dims "$UNSIZED_LAYOUT")
if [[ -n "$UNSIZED_DIMS" ]]; then
  pass "GOTCHA2 baseline: the unsized pane's layout parses (${UNSIZED_DIMS})"
else
  fail "GOTCHA2 baseline: pane layout did not return a parseable layout -- no baseline to measure sizing against" "$UNSIZED_LAYOUT"
fi
UNSIZED_TOKEN="UNSIZED-$$-0123456789012345678901234567890123456789012345678901234567890123456789"
msb exec "$NAME" -- herdr --session "$SESSION" pane run "$PANE" "printf '%s\n' '${UNSIZED_TOKEN}'" >/dev/null 2>&1
sleep 1
UNSIZED_READ=$(msb exec "$NAME" -- herdr --session "$SESSION" pane read "$PANE" --source visible 2>&1)
if echo "$UNSIZED_READ" | grep -qF "$UNSIZED_TOKEN"; then
  WRAPPED_BEFORE=no
  echo "INFO  GOTCHA2 baseline: the unsized token does NOT wrap pre-sizing on this herdr (the narrow headless default is gone); unsized layout: ${UNSIZED_LAYOUT}"
else
  WRAPPED_BEFORE=yes
  echo "INFO  GOTCHA2 baseline: the unsized token is hard-wrapped pre-sizing (the narrow headless default); unsized layout: ${UNSIZED_LAYOUT}"
fi

echo ""
echo "=== GOTCHA 2 fix: attach a HOST-DRIVEN, explicitly-sized PTY client (rows=40 cols=120, the epic's own spike figures) and hold it attached ==="
SIZER=$(mktemp)
cat > "$SIZER" <<PYEOF
import fcntl, os, pty, struct, subprocess, sys, termios, time
master_fd, slave_fd = pty.openpty()
fcntl.ioctl(slave_fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
proc = subprocess.Popen(["${MSB_BIN}", "exec", "-t", "${NAME}", "--", "herdr", "--session", "${SESSION}"],
                         stdin=slave_fd, stdout=slave_fd, stderr=slave_fd, start_new_session=True)
os.close(slave_fd)
try:
    while True:
        time.sleep(1)
except KeyboardInterrupt:
    pass
finally:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except Exception:
        proc.kill()
PYEOF
python3 "$SIZER" &
SIZER_PID=$!

SIZED_DIMS=""
for _ in $(seq 1 15); do
  LAYOUT=$(msb exec "$NAME" -- herdr --session "$SESSION" pane layout --pane "$PANE" </dev/null 2>/dev/null)
  SIZED_DIMS=$(pane_dims "$LAYOUT")
  [[ "$SIZED_DIMS" == "94x39" ]] && break
  sleep 1
done

# The layout must reach the sized figures (the epic spike's own sized-attach
# numbers) AND differ from the parsed unsized baseline -- otherwise the sized
# client proved nothing. The content check below then shows `pane read`
# output is unwrapped at that size.
if [[ "$SIZED_DIMS" == "94x39" && -n "$UNSIZED_DIMS" && "$UNSIZED_DIMS" != "$SIZED_DIMS" ]]; then
  pass "GOTCHA2 fix: pane layout moved from the unsized baseline ${UNSIZED_DIMS} to ${SIZED_DIMS} under the sized client"
else
  fail "GOTCHA2 fix: expected the pane to move from a parsed unsized baseline to 94x39" "unsized: '${UNSIZED_DIMS}', sized: '${SIZED_DIMS}', last layout: ${LAYOUT:-<none>}"
fi

echo ""
echo "=== GOTCHA 2 fix -- CONTENT: the SAME wide token reads back as ONE UNWRAPPED line post-sizing ==="
msb exec "$NAME" -- herdr --session "$SESSION" pane run "$PANE" "printf '%s\n' '${UNSIZED_TOKEN}'" >/dev/null 2>&1
sleep 1
RESIZED_READ=$(msb exec "$NAME" -- herdr --session "$SESSION" pane read "$PANE" --source visible 2>&1)
rm -f "$SIZER"
if echo "$RESIZED_READ" | grep -qF "$UNSIZED_TOKEN"; then
  pass "GOTCHA2 fix (content): the identical token reads back as ONE CONTIGUOUS UNWRAPPED line post-sizing (wrapped pre-sizing: ${WRAPPED_BEFORE})"
else
  fail "GOTCHA2 fix (content): expected the token to read back UNWRAPPED (as one contiguous substring) post-sizing" "$RESIZED_READ"
fi

echo ""
echo "=== ACCEPTANCE (1): a REAL command run through the socket returns its ACTUAL output (real data, not attach-liveness) ==="
COMPUTED=$(( (RANDOM % 900) + 100 ))
msb exec "$NAME" -- herdr --session "$SESSION" pane run "$PANE" "printf 'FACTORY_MARKER_%s\n' \$(( ${COMPUTED} * 3 - ${COMPUTED} * 2 ))" >/dev/null 2>&1
sleep 1
SIZED_READ=$(msb exec "$NAME" -- herdr --session "$SESSION" pane read "$PANE" --source visible 2>&1)
EXPECTED_LINE="FACTORY_MARKER_${COMPUTED}"
if echo "$SIZED_READ" | grep -qxF "$EXPECTED_LINE"; then
  pass "ACCEPTANCE(1): the socket-API pane run/read round-trip returned the REAL COMPUTED value '${EXPECTED_LINE}' (arithmetic performed in-guest by the pane's own shell, not echoed) -- real data, not attach-liveness"
else
  fail "ACCEPTANCE(1): expected an exact line '${EXPECTED_LINE}'" "$SIZED_READ"
fi

echo ""
echo "=== test-msb-factory-socket-api-drive.sh: ${FAILURES}/${TOTAL} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

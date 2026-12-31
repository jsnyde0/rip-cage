#!/usr/bin/env bash
# test-doctor-runnability.sh — live-cage checks for `rc doctor`'s runnability
# probes (rip-cage-2cks): cwd floor (guards rip-cage-0rng) and workspace
# resolution (`git status` in the cage).
#
# NEEDS_CONTAINER: spins real cages via `rc up` + `msb create`. Self-skips
# (SKIP, exit 0) when RC_IMAGE is unset or empty, or when docker or msb is
# unavailable. RC_IMAGE=rip-cage:latest, in any spelling, is refused (FAIL,
# exit 1, rip-cage-b8kd.8.3): `rc up` can pull and re-tag the image it names.
#
# Coverage:
#   D1  correct fresh cage: cwd and workspace-resolution probes are OK
#   D2  cage with WorkingDir forced to /home/agent: cwd probe FAILS loud. Its
#       fixture bypasses `rc up` on purpose: rc up always creates a correct cage.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"

if [[ -z "${RC_IMAGE:-}" ]]; then
  echo "SKIP: RC_IMAGE is unset or empty -- this test boots real cages and needs an explicit scratch tag other than rip-cage:latest. Build one: docs/reference/release-ceremony.md step 2b"
  exit 0
fi
# rip-cage-b8kd.44: every spelling of the production tag, not just the literal.
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it. Build a scratch tag: docs/reference/release-ceremony.md step 2b"
  exit 1
fi

if ! command -v docker > /dev/null 2>&1; then
  echo "SKIP: Docker not available -- skipping $(basename "$0")"
  exit 0
fi
if ! command -v msb > /dev/null 2>&1; then
  echo "SKIP: msb not available -- skipping $(basename "$0")"
  exit 0
fi

FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

# The short scratch root (rip-cage-znws): the fixture workspace below is a
# DIRECT subdir of this mktemp dir, so rc names its cage "doctor.XXXXXX-correct",
# a shape the scratch-cage registry guard accepts.
# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
DOCTOR_TMP=$(_host_scratch_mktemp_d doctor)
DOCTOR_TMP=$(realpath "$DOCTOR_TMP")

trap 'rm -rf "$DOCTOR_TMP"' EXIT

echo "=== test-doctor-runnability.sh ==="
echo "DOCTOR_TMP=${DOCTOR_TMP}"
echo ""

# ---------------------------------------------------------------------------
# Fixture: a git workspace, used by both cages.
# ---------------------------------------------------------------------------
FIXTURE_WS="${DOCTOR_TMP}/correct"
mkdir -p "$FIXTURE_WS"
git -C "$FIXTURE_WS" init -q
git -C "$FIXTURE_WS" config user.email "doctor-test@example.com"
git -C "$FIXTURE_WS" config user.name "doctor-test"
git -C "$FIXTURE_WS" commit --allow-empty -q -m "init"

# ---------------------------------------------------------------------------
# D1: correct fresh cage -- both probes green.
# ---------------------------------------------------------------------------
echo "-- D1: correct fresh cage --"

# rc up launches from one config file per project (ADR-031 D2); without one
# it refuses. The shared fixture writes it beside the workspace, never under
# the operator's real ~/.config.
# shellcheck source=tests/_cage-conf-lib.sh
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
D1_CONF=$(cage_conf_for "$FIXTURE_WS" "$RC_IMAGE")
UP_OUT=$(RC_CAGE_CONF="$D1_CONF" "$RC" up "$FIXTURE_WS" 2>&1 </dev/null) || { echo "$UP_OUT"; fail "D1 rc up succeeds" "rc up exited non-zero"; }
CORRECT_CAGE=$(echo "$UP_OUT" | grep -oE 'Container [^ ]+ is running' | awk '{print $2}' | head -1)
if [[ -z "$CORRECT_CAGE" ]]; then
  fail "D1 determine correct-cage container name" "could not parse from: $UP_OUT"
else
  scratch_cage_register "$CORRECT_CAGE"
  D1_JSON=$("$RC" --output json doctor "$CORRECT_CAGE" 2>&1) || true

  d1_cwd=$(echo "$D1_JSON" | jq -r '.probes.cwd // empty' 2>/dev/null)
  if [[ "$d1_cwd" == OK* ]]; then
    pass "D1 cwd probe OK on correct cage ($d1_cwd)"
  else
    fail "D1 cwd probe OK on correct cage" "got: $d1_cwd"
  fi

  d1_ws=$(echo "$D1_JSON" | jq -r '.probes.workspace_resolution // empty' 2>/dev/null)
  if [[ "$d1_ws" == "OK — git status OK" ]]; then
    pass "D1 workspace-resolution probe OK on correct cage ($d1_ws)"
  else
    fail "D1 workspace-resolution probe OK on correct cage" "got: $d1_ws"
  fi
fi

# ---------------------------------------------------------------------------
# D2: WorkingDir forced to /home/agent -- cwd probe FAILS loud.
# Reuses the same RC_IMAGE scratch image + fixture workspace as D1, but bypasses
# `rc up` to force the broken WorkingDir directly (mirrors the bead's fixture
# recipe: a sandbox from the image with its workdir overridden). msb-port
# note (rip-cage-neu7.14, Batch E): `docker run -d --name X --workdir Y
# --label K=V -v SRC:DST IMAGE sleep infinity` has no docker analog under
# msb, but `msb create` expresses the same broken shape directly
# (--workdir/--label are first-class create flags; msb create boots the
# image's own entrypoint, no trailing "sleep infinity" needed).
# ---------------------------------------------------------------------------
echo ""
echo "-- D2: cwd forced to /home/agent --"

CWD_BROKEN_CAGE="rc-t-doctor-cwdbroken-$$"
"$RC" destroy "$CWD_BROKEN_CAGE" > /dev/null 2>&1 || true
if msb create --name "$CWD_BROKEN_CAGE" \
    --label "rc.source.path=${FIXTURE_WS}" \
    --workdir /home/agent \
    -v "${FIXTURE_WS}:/workspace" \
    "$RC_IMAGE" > /dev/null 2>&1; then
  scratch_cage_register "$CWD_BROKEN_CAGE"
  D2_JSON=$("$RC" --output json doctor "$CWD_BROKEN_CAGE" 2>&1) || true
  d2_cwd=$(echo "$D2_JSON" | jq -r '.probes.cwd // empty' 2>/dev/null)
  if [[ "$d2_cwd" == FAIL* ]]; then
    pass "D2 cwd probe FAILS loud on /home/agent-workdir cage ($d2_cwd)"
  else
    fail "D2 cwd probe FAILS loud on /home/agent-workdir cage" "got: $d2_cwd"
  fi
else
  fail "D2 create cwd-broken cage" "msb create failed (is ${RC_IMAGE} built + msb-loaded? run RC_IMAGE=${RC_IMAGE} ./rc build)"
fi

echo ""
echo "=== doctor-runnability tests: $((TOTAL - FAILURES))/$TOTAL passed, $FAILURES failed ==="
if [[ $FAILURES -gt 0 ]]; then
  exit 1
fi
exit 0

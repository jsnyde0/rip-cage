#!/usr/bin/env bash
# test-doctor-runnability.sh — live-cage checks for `rc doctor`'s runnability
# probes (rip-cage-2cks): cwd floor (guards rip-cage-0rng), workspace
# resolution (guards rip-cage-aq70), bd version skew.
#
# NEEDS_CONTAINER: spins real cages via `rc up` + `msb create` (rip-cage-neu7.14,
# Batch E msb port -- was `docker run -d --name`). Self-skips (SKIP, exit 0)
# when RC_IMAGE is unset or empty, or when docker, msb, or host `bd` is
# unavailable. RC_IMAGE=rip-cage:latest, in any spelling, is refused (FAIL, exit 1).
#
# Coverage:
#   D1  correct fresh cage: cwd probe is OK, workspace-resolution probe is OK
#       (bd status + git status both clean), bd-version-skew probe is not FAIL
#   D2  cage with WorkingDir forced to /home/agent: cwd probe FAILS loud
#   D3  cage whose baked bd schema-errors reading a host-1.0.5-written store
#       (the honest rip-cage-aq70 symptom): workspace-resolution probe FAILS
#       -- GATED behind RC_DOCTOR_STALE_BD_IMAGE (see note below); SKIPs
#       visibly when unset, never silently green.
#
# Judgment call (rip-cage-2cks review note): D3 needs a SECOND rip-cage image
# baked with an older bd than the host's, so a bind-mounted host-written
# store schema-errors inside it. There is no stable, CI-portable artifact for
# "an older bd release baked into a full rip-cage image" -- building one from
# scratch is a ~15min multi-stage image build, and a manually retagged
# dangling image (the fixture used to hand-verify this bead) does not
# survive past the implementing session. Rather than fake a fixture or skip
# the assertion entirely, D3 is wired for real but gated behind an env var
# naming a pre-built stale-bd image; set it locally (or in a longer-lived CI
# lane that keeps such an image around) to exercise it. See the bead's
# report for the real command + output captured against
# rip-cage:aq70-old-fixture during implementation.
#
# msb-port note (rip-cage-neu7.14, Batch E): D2/D3's fixtures bypass `rc up`
# ON PURPOSE to force a broken container shape (WorkingDir override / a
# schema-skewed bd binary) that `rc doctor` should catch -- there is no `rc
# up` flag for either, by design (rc up always creates a correct cage). The
# mechanical analog to `docker run -d --name X --workdir Y --label K=V -v
# SRC:DST IMAGE sleep infinity` is `msb create --name X --workdir Y --label
# K=V -v SRC:DST IMAGE` (verified live against rip-cage:latest during this
# port -- msb create boots the image's own entrypoint/agentd, no trailing
# command needed; `msb create --help` documents both -w/--workdir and
# --label as first-class flags, so the broken-fixture shape ports cleanly).
# D3's image is a raw `docker build` artifact never routed through `rc
# build`, so it also needs the same docker-save -> msb-load conversion `rc
# build` does for the real image (cli/build.sh's _build_msb_load) before
# `msb create` can see it -- ported below, still gated the same way.
#
# Image: a scratch tag built with the examples/beads recipe (the stock image has no
# bd, so D1 fails on it, rip-cage-0xm8.2), in RC_DOCTOR_BEADS_IMAGE or RC_IMAGE; the
# first wins, so a run over many live files can keep RC_IMAGE on the stock build. Never
# rip-cage:latest
# (rip-cage-b8kd.8.3, the rule tests/test-auth-secret-live.sh holds). D1 runs
# a real `rc up` and D2 a real `msb create`, both on RC_IMAGE, and rc up can
# pull and re-tag the image it names. Both checks below come before any rc
# up or msb create:
#   * unset or empty -> SKIP, exit 0. A host with no scratch image is the
#     normal state, like a host with no docker; a full run-host records SKIP.
#   * rip-cage:latest -> FAIL, exit 1. Asking for the production tag is
#     refused loudly.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"

if [[ -n "${RC_DOCTOR_BEADS_IMAGE:-}" ]]; then export RC_IMAGE="$RC_DOCTOR_BEADS_IMAGE"; fi
if [[ -z "${RC_IMAGE:-}" ]]; then
  echo "SKIP: RC_IMAGE is unset or empty -- this test boots real cages and needs an explicit scratch tag other than rip-cage:latest. Build one with the beads recipe: docs/reference/release-ceremony.md step 2b"
  exit 0
fi
# rip-cage-b8kd.44: every spelling of the production tag, not just the literal.
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it. Build a scratch tag with the beads recipe: docs/reference/release-ceremony.md step 2b"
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
if ! command -v bd > /dev/null 2>&1; then
  echo "SKIP: host bd not available -- skipping $(basename "$0") (fixtures need a real beads store)"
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
# Fixture: a git+beads workspace, written by the HOST's bd. Reused by both
# the correct cage (D1) and the schema-error cage (D3) -- same store, two
# different bd binaries reading it.
# ---------------------------------------------------------------------------
FIXTURE_WS="${DOCTOR_TMP}/correct"
mkdir -p "$FIXTURE_WS"
git -C "$FIXTURE_WS" init -q
git -C "$FIXTURE_WS" config user.email "doctor-test@example.com"
git -C "$FIXTURE_WS" config user.name "doctor-test"
git -C "$FIXTURE_WS" commit --allow-empty -q -m "init"
(cd "$FIXTURE_WS" && bd init --non-interactive > /dev/null 2>&1)

# ---------------------------------------------------------------------------
# D1: correct fresh cage -- all three probes green (or WARN-at-worst for the
# version probe, never FAIL).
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
  if [[ "$d1_ws" == "OK — bd status OK"* ]]; then
    pass "D1 workspace-resolution probe OK on correct cage ($d1_ws)"
  else
    fail "D1 workspace-resolution probe OK on correct cage" "got: $d1_ws (the image needs examples/beads)"
  fi

  d1_ver=$(echo "$D1_JSON" | jq -r '.probes.bd_version_skew // empty' 2>/dev/null)
  if [[ "$d1_ver" != FAIL* ]]; then
    pass "D1 bd-version-skew probe is not FAIL on correct cage ($d1_ver)"
  else
    fail "D1 bd-version-skew probe is not FAIL on correct cage" "got: $d1_ver"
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

# ---------------------------------------------------------------------------
# D3: baked bd schema-errors reading a host-1.0.5-written store (rip-cage-aq70
# symptom) -- workspace-resolution probe FAILS. GATED (see file header).
# ---------------------------------------------------------------------------
echo ""
echo "-- D3: stale-bd schema-error cage (gated) --"

if [[ -n "${RC_DOCTOR_STALE_BD_IMAGE:-}" ]] && docker image inspect "$RC_DOCTOR_STALE_BD_IMAGE" > /dev/null 2>&1; then
  SCHEMA_ERR_CAGE="rc-t-doctor-schemaerr-$$"
  "$RC" destroy "$SCHEMA_ERR_CAGE" > /dev/null 2>&1 || true
  # msb-port note (rip-cage-neu7.14, Batch E): $RC_DOCTOR_STALE_BD_IMAGE is a
  # raw `docker build` artifact that never went through `rc build`, so
  # unlike RC_IMAGE it is NOT yet in msb's own local image cache --
  # `msb create` cannot see a docker-daemon-only image. Convert it the same
  # way rc build does for the real image (cli/build.sh's _build_msb_load:
  # docker save -> msb load --tag) before creating the fixture cage.
  STALE_BD_TAR_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rc-doctor-stale-bd-XXXXXX")"
  STALE_BD_TAR="${STALE_BD_TAR_DIR}/image.tar"
  if docker save "$RC_DOCTOR_STALE_BD_IMAGE" -o "$STALE_BD_TAR" > /dev/null 2>&1 \
      && msb load --tag "$RC_DOCTOR_STALE_BD_IMAGE" -i "$STALE_BD_TAR" > /dev/null 2>&1; then
    if msb create --name "$SCHEMA_ERR_CAGE" \
        --label "rc.source.path=${FIXTURE_WS}" \
        --workdir /workspace \
        -v "${FIXTURE_WS}:/workspace" \
        "$RC_DOCTOR_STALE_BD_IMAGE" > /dev/null 2>&1; then
      scratch_cage_register "$SCHEMA_ERR_CAGE"
      D3_JSON=$("$RC" --output json doctor "$SCHEMA_ERR_CAGE" 2>&1) || true
      d3_ws=$(echo "$D3_JSON" | jq -r '.probes.workspace_resolution // empty' 2>/dev/null)
      if [[ "$d3_ws" == FAIL* ]]; then
        pass "D3 workspace-resolution probe FAILS on stale-bd schema-error cage ($d3_ws)"
      else
        fail "D3 workspace-resolution probe FAILS on stale-bd schema-error cage" "got: $d3_ws"
      fi
    else
      fail "D3 create schema-error cage" "msb create failed against \$RC_DOCTOR_STALE_BD_IMAGE"
    fi
  else
    fail "D3 msb-load stale-bd image" "docker save | msb load failed for \$RC_DOCTOR_STALE_BD_IMAGE"
  fi
  rm -rf "$STALE_BD_TAR_DIR" 2>/dev/null || true
else
  echo "SKIP: RC_DOCTOR_STALE_BD_IMAGE not set (or image absent) -- schema-error live fixture not exercised (see file header)"
fi

echo ""
echo "=== doctor-runnability tests: $((TOTAL - FAILURES))/$TOTAL passed, $FAILURES failed ==="
if [[ $FAILURES -gt 0 ]]; then
  exit 1
fi
exit 0

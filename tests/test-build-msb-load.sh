#!/usr/bin/env bash
# tests/test-build-msb-load.sh -- unit tests for _build_msb_load (rip-cage-7dkq,
# S1 of the msb migration epic rip-cage-tsf2).
#
# `rc build` gains a one-time image-format conversion (docker save -> msb
# load) so a cage can boot from the just-built image on microsandbox (msb).
# Design (docs/2026-07-10-tsf2-decomposition.md S1 / findings §8b): "the
# build verb stays (image is the artifact), gains a thin msb load adoption
# step". Best-effort: most hosts during the migration don't have msb
# installed yet (rc up/create still run on Docker until S6 lands), so a
# missing `msb` binary must be a silent no-op, never a build failure. If
# `msb` IS present but the load step itself fails, that's a real problem and
# must surface loud on stderr.
#
# Host-only unit tests: fake docker + fake msb on PATH, call-logged to a
# scratch file so argv shape is asserted directly (no live daemon needed).
# The REAL effect-based boot proof (a real cage actually boots and a real
# in-guest command returns real output; negative control on an absent image)
# lives in tests/test-msb-boot-smoke.sh, which needs live docker+msb+a
# pre-built image and self-skips otherwise.
#
# Coverage:
#   T1  msb absent from PATH -> silent no-op: docker save NEVER called, returns 0
#   T2  msb present, docker save produces a plausible image (>=1 MiB) ->
#       `msb load --tag $IMAGE -i <tarfile>` invoked, returns 0
#   T3  msb present, load fails -> loud stderr warning naming the image, returns 1
#   T14-T16 docker save or mktemp fails -> loud warning naming the step and
#       its stderr, returns 1; cmd_build exits non-zero (rip-cage-jblx, flipped by rip-cage-14j4)
#   T17 docker save exits 0 with a truncated archive of a real-sized image ->
#       loud warning, msb load never invoked (rip-cage-jblx B2)
#   T18 a load failure already warned -> no second, layer-drift warning; with
#       no load in the process, layer drift still warns (rip-cage-jblx B1)
#   T18c a load that RAN (flag 0, drift persists) still gets the layer-drift
#       warning (rip-cage-1jgp R8)
#   T19 rc up's two _build_msb_load call sites, extracted from cli/up.sh:
#       a docker save failure reaches rc up's stderr (rip-cage-1jgp R5)
#   T4  structural: cmd_build's body actually calls _build_msb_load (wiring
#       check -- a passing T1-T3 alone wouldn't prove the verb calls the helper)
#   T5  REGRESSION GUARD (found live during this bead's own verification,
#       breaking test-manifest-seed-drift.sh + the golden-master harness):
#       docker save produces an implausibly small/empty archive (the shape
#       every ad-hoc fake-docker PATH-shim fixture across this repo produces
#       when it doesn't implement `save` for real) -> msb load must NEVER be
#       invoked at all, and _build_msb_load returns 0 silently. Without this
#       guard, ANY existing test that fakes `docker build`/`docker save` for
#       the default `rip-cage:latest` tag reaches the REAL msb binary (if
#       installed on the host) with garbage input, producing spurious warning
#       stderr in tests that assert clean output.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

FAKE_BIN=$(mktemp -d)
CALL_LOG=$(mktemp)
cleanup() { rm -rf "$FAKE_BIN" "$CALL_LOG" "${FAKE_BIN_TINY_SAVE:-}" "${FAKE_BIN_NO_MSB:-}" "${FAKE_BIN_FAIL_SAVE:-}" "${FAKE_BIN_TRUNC_SAVE:-}" "${E2E_HOME:-}" "${E2E_STDERR:-}"; }
trap cleanup EXIT

# Fake docker: only implements `save <image> -o <path>` -- writes a
# plausibly-sized (>=1 MiB) fake tar to the given path, so the real-image
# size guard (T5) lets it through to msb load.
cat > "$FAKE_BIN/docker" <<'FAKEEOF'
#!/usr/bin/env bash
echo "docker $*" >> "$RC_TEST_CALL_LOG"
case "${1:-}" in
  save)
    # Find the -o <path> argument.
    _out=""
    _prev=""
    for _a in "$@"; do
      [[ "$_prev" == "-o" ]] && _out="$_a"
      _prev="$_a"
    done
    if [[ -n "$_out" ]]; then
      dd if=/dev/zero of="$_out" bs=1024 count=1200 >/dev/null 2>&1
    fi
    exit 0
    ;;
  image)
    case "${2:-}" in
      inspect)
        # rip-cage-528o: the layer-diff_id comparator's docker-side probe
        # (`docker image inspect $IMAGE --format '{{json .RootFS.Layers}}'`,
        # _msb_image_layer_drift_status). Content-keyed on the --format
        # template, so every other `image inspect` caller keeps
        # the plain '{}' default. Serving a REAL layer array here is what
        # drives the comparator to status 3 (msb-side missing) instead of
        # status 2 (docker-side missing) -- T6/T7 both need status 3.
        _fmt="" _prev=""
        for _a in "$@"; do
          [[ "$_prev" == "--format" ]] && _fmt="$_a"
          _prev="$_a"
        done
        if [[ "$_fmt" == *"RootFS.Layers"* ]]; then
          echo "${RC_TEST_DOCKER_IMAGE_LAYERS:-[]}"
        elif [[ "$_fmt" == "{{.Id}}" && -n "${RC_TEST_DOCKER_IMAGE_ID:-}" ]]; then
          echo "$RC_TEST_DOCKER_IMAGE_ID"
        else
          echo '{}'
        fi
        exit 0
        ;;
    esac
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
FAKEEOF
chmod +x "$FAKE_BIN/docker"

# Fake msb: only implements `load --tag <ref> -i <path>`. Exit code
# controlled by MSB_LOAD_EXIT so tests can force the failure branch.
cat > "$FAKE_BIN/msb" <<'FAKEEOF'
#!/usr/bin/env bash
echo "msb $*" >> "$RC_TEST_CALL_LOG"
case "${1:-}" in
  load)
    [[ -n "${MSB_LOAD_STDERR:-}" ]] && echo "$MSB_LOAD_STDERR" >&2
    exit "${MSB_LOAD_EXIT:-0}"
    ;;
  image)
    case "${2:-}" in
      inspect)
        # rip-cage-528o: the comparator's msb-side probe (`msb image inspect
        # $IMAGE --format json`). Unset/empty RC_TEST_MSB_IMAGE_INSPECT ->
        # exit 1, which is the real `msb image inspect` contract for an image
        # that is NOT in msb's cache (probed live under rip-cage-7bs3) --
        # i.e. exactly the "the load did not land" state this bead exists to
        # make loud.
        if [[ -n "${RC_TEST_MSB_IMAGE_INSPECT:-}" ]]; then
          echo "$RC_TEST_MSB_IMAGE_INSPECT"
          exit 0
        fi
        exit 1
        ;;
      list)
        # rip-cage-12f2: the discriminator verb _msb_image_layer_drift_status
        # falls back to when `msb image inspect` exits non-zero -- tells
        # apart "msb genuinely doesn't have $IMAGE" (status 3, list omits
        # it -- the default here) from "$IMAGE IS in msb's cache but
        # inspect itself is unusable" (status 4, list includes it).
        echo "${RC_TEST_MSB_IMAGE_LIST:-[]}"
        exit 0
        ;;
    esac
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
FAKEEOF
chmod +x "$FAKE_BIN/msb"

# Fake docker variant for T5: `save -o <path>` succeeds but writes a TINY
# file (mimics every permissive/partial fake-docker fixture across this repo
# that doesn't really implement `save` -- e.g. a bare `*) exit 0` catch-all
# with zero bytes written).
FAKE_BIN_TINY_SAVE=$(mktemp -d)
cat > "$FAKE_BIN_TINY_SAVE/docker" <<'FAKEEOF'
#!/usr/bin/env bash
echo "docker $*" >> "$RC_TEST_CALL_LOG"
case "${1:-}" in
  save)
    _out=""
    _prev=""
    for _a in "$@"; do
      [[ "$_prev" == "-o" ]] && _out="$_a"
      _prev="$_a"
    done
    [[ -n "$_out" ]] && printf 'x' > "$_out"   # 1 byte -- not a real image
    exit 0
    ;;
  image)
    case "${2:-}" in
      inspect)
        # rip-cage-528o: the layer-diff_id comparator's docker-side probe
        # (`docker image inspect $IMAGE --format '{{json .RootFS.Layers}}'`,
        # _msb_image_layer_drift_status). Content-keyed on the --format
        # template, so every other `image inspect` caller keeps
        # the plain '{}' default. Serving a REAL layer array here is what
        # drives the comparator to status 3 (msb-side missing) instead of
        # status 2 (docker-side missing) -- T6/T7 both need status 3.
        _fmt="" _prev=""
        for _a in "$@"; do
          [[ "$_prev" == "--format" ]] && _fmt="$_a"
          _prev="$_a"
        done
        if [[ "$_fmt" == *"RootFS.Layers"* ]]; then
          echo "${RC_TEST_DOCKER_IMAGE_LAYERS:-[]}"
        else
          echo '{}'
        fi
        exit 0
        ;;
    esac
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
FAKEEOF
chmod +x "$FAKE_BIN_TINY_SAVE/docker"
cp "$FAKE_BIN/msb" "$FAKE_BIN_TINY_SAVE/msb"

# ---------------------------------------------------------------------------
# T1: msb absent from PATH -> silent no-op (no docker save call, returns 0)
# ---------------------------------------------------------------------------
echo ""
echo "=== T1: msb absent -> silent no-op ==="
: > "$CALL_LOG"
FAKE_BIN_NO_MSB=$(mktemp -d)
cp "$FAKE_BIN/docker" "$FAKE_BIN_NO_MSB/docker"
# Deliberately excludes any dir that carries a real `msb` binary (e.g.
# ~/.local/bin) -- only stock system + homebrew dirs, plus the fake docker.
_t1_rc=0
_t1_out=$(PATH="$FAKE_BIN_NO_MSB:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" RC_TEST_CALL_LOG="$CALL_LOG" \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t1_rc=$?

if [[ "$_t1_rc" -eq 0 ]]; then
  pass "T1: returns 0 when msb is absent from PATH"
else
  fail "T1: expected exit 0, got $_t1_rc" "$_t1_out"
fi
if [[ ! -s "$CALL_LOG" ]]; then
  pass "T1b: docker save never invoked when msb is absent"
else
  fail "T1b: expected no docker/msb calls, got" "$(cat "$CALL_LOG")"
fi

# ---------------------------------------------------------------------------
# T2: msb present, load succeeds -> correct argv on both sides of the pipe
# ---------------------------------------------------------------------------
echo ""
echo "=== T2: msb present, plausible image -> docker save -o <tmp> then msb load --tag IMAGE -i <tmp> ==="
: > "$CALL_LOG"
_t2_rc=0
_t2_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t2_rc=$?

if [[ "$_t2_rc" -eq 0 ]]; then
  pass "T2: returns 0 on success"
else
  fail "T2: expected exit 0, got $_t2_rc" "$_t2_out"
fi
if grep -qF "docker save rip-cage:latest" "$CALL_LOG"; then
  pass "T2b: docker save invoked with the built image tag"
else
  fail "T2b: expected 'docker save rip-cage:latest' in call log" "$(cat "$CALL_LOG")"
fi
if grep -qE "msb load --tag rip-cage:latest -i" "$CALL_LOG"; then
  pass "T2c: msb load invoked with --tag matching the built image, reading the saved archive via -i"
else
  fail "T2c: expected 'msb load --tag rip-cage:latest -i <path>' in call log" "$(cat "$CALL_LOG")"
fi

# ---------------------------------------------------------------------------
# T3: msb present, load fails -> loud stderr warning, non-zero return
# ---------------------------------------------------------------------------
echo ""
echo "=== T3: msb present, load fails -> loud stderr warning ==="
: > "$CALL_LOG"
_t3_rc=0
_t3_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=1 \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t3_rc=$?

if [[ "$_t3_rc" -ne 0 ]]; then
  pass "T3: returns non-zero when msb load fails"
else
  fail "T3: expected non-zero exit, got 0" "$_t3_out"
fi
if grep -qi "rip-cage:latest" <<<"$_t3_out"; then
  pass "T3b: warning names the image tag that failed to load"
else
  fail "T3b: expected the image tag in the warning" "$_t3_out"
fi
if grep -qi "msb" <<<"$_t3_out"; then
  pass "T3c: warning mentions msb (actionable, not generic)"
else
  fail "T3c: expected 'msb' in the warning text" "$_t3_out"
fi

# ---------------------------------------------------------------------------
# T5: regression guard -- implausibly small `docker save` output (the shape
# every ad-hoc fake-docker fixture across this repo produces) must NEVER
# reach msb load at all.
# ---------------------------------------------------------------------------
echo ""
echo "=== T5: tiny/fake docker-save output -> msb load NEVER invoked, silent return 0 ==="
: > "$CALL_LOG"
_t5_rc=0
_t5_out=$(PATH="$FAKE_BIN_TINY_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t5_rc=$?

if [[ "$_t5_rc" -eq 0 ]]; then
  pass "T5: returns 0 (silent) when docker save output is implausibly small"
else
  fail "T5: expected exit 0, got $_t5_rc" "$_t5_out"
fi
if grep -qF "docker save" "$CALL_LOG"; then
  pass "T5b: docker save WAS attempted (the guard fires after inspecting its output, not before)"
else
  fail "T5b: expected docker save to have been called" "$(cat "$CALL_LOG")"
fi
if grep -q "^msb load" "$CALL_LOG"; then
  fail "T5c: msb load must NEVER be invoked for an implausibly small archive" "$(cat "$CALL_LOG")"
else
  pass "T5c: msb load was never invoked (real msb binary is never reached with garbage input)"
fi
if [[ -z "$_t5_out" ]]; then
  pass "T5d: no stderr output at all (this must be silent, not a warning -- fixture noise, not a real problem)"
else
  fail "T5d: expected zero output, got" "$_t5_out"
fi

# ---------------------------------------------------------------------------
# T6 (rip-cage-528o): a REAL build whose `msb load` reported success, but
# msb's cache does not actually hold $IMAGE afterwards (comparator status 3
# -- `msb image inspect` fails). Post-load, that means the load did not land,
# and before this bead the whole path was SILENT: _build_msb_load returns 0
# because msb load exited 0, and _msb_warn_image_layer_drift emitted only on
# status 1. The operator was never told the image cache was unverified.
#
# Must now be LOUD (naming the resync command) while staying ADVISORY --
# brain:rip-cage's binding 2026-09-03 posture: fail-loud, never fail-closed,
# so `rc build`'s exit code is unchanged and the emitter still returns 0.
# ---------------------------------------------------------------------------
echo ""
echo "=== T6: msb load reported success but msb's cache does not hold the image -> loud, still exit 0 ==="
: > "$CALL_LOG"
_t6_rc=0
_t6_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:bbbbbb"]' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1) || _t6_rc=$?

if grep -q "^msb load" "$CALL_LOG"; then
  pass "T6: msb load WAS invoked (this is the real-build path, not a fixture skip)"
else
  fail "T6: expected msb load to have been invoked" "$(cat "$CALL_LOG")"
fi
if grep -qi "could not be verified" <<<"$_t6_out"; then
  pass "T6b: stderr carries a loud line saying the image cache could not be verified"
else
  fail "T6b: expected a 'could not be verified' warning" "$_t6_out"
fi
if grep -qF "docker save rip-cage:latest | msb load --tag rip-cage:latest" <<<"$_t6_out"; then
  pass "T6c: the warning names the resync command verbatim"
else
  fail "T6c: expected the resync command in the warning" "$_t6_out"
fi
if [[ "$_t6_rc" -eq 0 ]]; then
  pass "T6d: advisory only -- the sequence still returns 0 (never a gate on rc build)"
else
  fail "T6d: expected exit 0, got $_t6_rc" "$_t6_out"
fi

# ---------------------------------------------------------------------------
# T7 (rip-cage-528o, acceptance criterion 2 -- the NEGATIVE CONTROL for T6):
# the tiny-save fixture shape (every ad-hoc fake-docker PATH shim in this
# repo that never really implements `docker save`) hits the SAME comparator
# status 3 as T6 -- docker holds the image, msb does not. The only thing
# telling the two apart is that _build_msb_load never reached its
# load-succeeded path here, so _RC_MSB_LOAD_SUCCEEDED stays 0 and the
# emitter must stay COMPLETELY silent. This is what keeps every suite
# asserting clean/scoped `rc build` stderr passing for the RIGHT reason.
#
# NOT vacuous, and not a duplicate of T5d: T5d only calls _build_msb_load,
# so it cannot see an over-eager emitter. T7 runs the full build-order
# sequence (_build_msb_load THEN _msb_warn_image_layer_drift) and asserts
# the comparator really did reach status 3, so removing the
# _RC_MSB_LOAD_SUCCEEDED gate on the status-3 branch makes T7 go RED
# (demonstrated during this bead, not merely asserted).
# ---------------------------------------------------------------------------
echo ""
echo "=== T7: fixture-shaped build (no real archive) hits the same status 3 -> stays SILENT ==="
: > "$CALL_LOG"
_t7_rc=0
_t7_out=$(PATH="$FAKE_BIN_TINY_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:bbbbbb"]' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1) || _t7_rc=$?

# Precondition guard: prove the emitting path was genuinely REACHED with the
# same status-3 condition T6 uses (docker side answers with a real layer
# array, msb side reports it does not hold the image). Without this, "no
# output" could pass for free because the comparator short-circuited earlier.
_t7_status=0
PATH="$FAKE_BIN_TINY_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:bbbbbb"]' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _msb_image_layer_drift_status" >/dev/null 2>&1 || _t7_status=$?
if [[ "$_t7_status" -eq 3 ]]; then
  pass "T7: the comparator really does reach status 3 here (same condition as T6, so the silence below is not vacuous)"
else
  fail "T7: expected _msb_image_layer_drift_status 3, got $_t7_status" "silence assertion would be vacuous"
fi
if grep -q "^msb load" "$CALL_LOG"; then
  fail "T7b: msb load must never be invoked for a fixture-shaped archive" "$(cat "$CALL_LOG")"
else
  pass "T7b: msb load was never invoked, so the load-succeeded flag stays 0"
fi
if [[ -z "$_t7_out" ]]; then
  pass "T7c: zero stderr output from the full build-order sequence (no new line for fixture-shaped builds)"
else
  fail "T7c: expected complete silence, got" "$_t7_out"
fi
if [[ "$_t7_rc" -eq 0 ]]; then
  pass "T7d: sequence still returns 0"
else
  fail "T7d: expected exit 0, got $_t7_rc" "$_t7_out"
fi

# ---------------------------------------------------------------------------
# T8/T9/T10 (rip-cage-528o fix round, adversarial finding F3): CALL-SITE
# WIRING, driven end-to-end through the REAL cmd_build.
#
# Why this exists. T6/T7 above hand-compose the sequence
# (`_build_msb_load; _msb_warn_image_layer_drift`) themselves inside `bash
# -c` and never enter cmd_build; T4 below only greps cmd_build's body for
# the STRING `_build_msb_load`. Neither can see the property the whole fix
# depends on: that the two functions run in the SAME shell at the real call
# sites, so the `_RC_MSB_LOAD_SUCCEEDED` global actually reaches the
# emitter. Demonstrated: wrapping both call sites as `( _build_msb_load ) ||
# true` (cli/build.sh:560 and :592) puts the flag's assignment in a subshell
# where it can never propagate -- acceptance criterion 1 is then dead on
# every real host -- and BOTH named suites stayed fully green (21/21 and
# 154/154). These cases go RED under exactly that mutation.
#
# Both legs are covered because cmd_build has two of them, each with its own
# copy of the call pair. NOTE THE ORDER -- the JSON leg comes FIRST in the
# file: the pair at cli/build.sh:560/566 is inside the `OUTPUT_FORMAT ==
# json` branch (the `jq -nc '{image: ..., action: "built"}'` immediately
# after :566 is the tell), and the pair at :592/595 is the human-output
# `else` branch. Verified by mutation, not by reading: deleting :566 reddens
# T9b (JSON) alone, deleting :595 reddens T8b/T8c (human) alone. T8 passes
# an empty output-format and T9 passes "json", which is the mapping that
# matters. The JSON leg additionally has to keep
# stdout a single parseable JSON object with the warning on stderr ONLY --
# that is the whole reason _msb_warn_image_layer_drift prints to stderr.
#
# Harness shape: a minimal manifest sandbox plus stubbed root-owned
# validators (this suite is about the load/verify
# wiring, not the validators). The PATH fakes are this file's own: real-sized
# `docker save` + a real `docker image inspect ... RootFS.Layers` array, and
# an `msb` whose `load` exits 0 but whose `image inspect` exits 1 -- i.e. the
# load reported success and the image is still not in msb's cache.
# ---------------------------------------------------------------------------
E2E_HOME=$(mktemp -d "${TMPDIR:-/tmp}/rc-528o-e2e-home-XXXXXX")
E2E_STDERR=$(mktemp)
mkdir -p "${E2E_HOME}/.config/rip-cage"

# run_cmd_build_e2e <fake-bin-dir> <output-format> -- runs the REAL cmd_build
# with the given PATH fakes. stdout is returned on this function's stdout;
# stderr is redirected to $E2E_STDERR so the two streams can be asserted
# separately (required by the JSON leg).
run_cmd_build_e2e() {
  local _e2e_bin="$1"
  local _e2e_fmt="$2"
  PATH="${_e2e_bin}:$PATH" \
  HOME="$E2E_HOME" \
  XDG_CONFIG_HOME="${E2E_HOME}/.config" \
  RC_TEST_CALL_LOG="$CALL_LOG" \
  MSB_LOAD_EXIT="${E2E_MSB_LOAD_EXIT:-0}" \
  MSB_LOAD_STDERR="${E2E_MSB_LOAD_STDERR:-}" \
  RC_TEST_DOCKER_IMAGE_ID="${E2E_DOCKER_IMAGE_ID:-}" \
  RC_TEST_MSB_IMAGE_LIST="${E2E_MSB_IMAGE_LIST:-[]}" \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:bbbbbb"]' \
  RC_TEST_OUTPUT_FORMAT="$_e2e_fmt" \
  bash -c '
    source "'"${RC}"'"
    SCRIPT_DIR="'"${REPO_ROOT}"'"
    OUTPUT_FORMAT="${RC_TEST_OUTPUT_FORMAT:-}"
    # Positive-control stubs: the safety-floor
    # validators are not what these cases are about, and they need a real
    # built image to inspect.
    _manifest_check_binary_root_owned() { return 0; }
    _manifest_check_mount_root_owned() { return 0; }
    cmd_build
  ' rc-test-528o 2>"$E2E_STDERR"
}

echo ""
echo "=== T8: real cmd_build (human leg) -- load reported success, msb cache does not hold the image -> warning on stderr ==="
: > "$CALL_LOG"
: > "$E2E_STDERR"
_t8_rc=0
_t8_stdout=$(run_cmd_build_e2e "$FAKE_BIN" "") || _t8_rc=$?
_t8_stderr=$(cat "$E2E_STDERR")

if grep -q "^msb load" "$CALL_LOG"; then
  pass "T8: cmd_build really reached the msb load step (this is the real-build path, not a fixture skip)"
else
  fail "T8: expected cmd_build to invoke msb load" "$(cat "$CALL_LOG")"
fi
if grep -qi "could not be verified" <<<"$_t8_stderr"; then
  pass "T8b: cmd_build's OWN stderr carries the unverified-image-cache warning (proves the flag survives the real call site)"
else
  fail "T8b: expected a 'could not be verified' warning on cmd_build stderr" "$_t8_stderr"
fi
if grep -qF "docker save rip-cage:latest | msb load --tag rip-cage:latest" <<<"$_t8_stderr"; then
  pass "T8c: the warning names the resync command verbatim"
else
  fail "T8c: expected the resync command in cmd_build's stderr" "$_t8_stderr"
fi
if [[ "$_t8_rc" -eq 0 ]]; then
  pass "T8d: advisory only -- cmd_build still returns 0 (rc build's exit code is unchanged)"
else
  fail "T8d: expected cmd_build exit 0, got $_t8_rc" "$_t8_stderr"
fi

echo ""
echo "=== T9: real cmd_build (--output json leg) -- same warning, on stderr only, stdout stays valid JSON ==="
: > "$CALL_LOG"
: > "$E2E_STDERR"
_t9_rc=0
_t9_stdout=$(run_cmd_build_e2e "$FAKE_BIN" "json") || _t9_rc=$?
_t9_stderr=$(cat "$E2E_STDERR")

if grep -q "^msb load" "$CALL_LOG"; then
  pass "T9: the JSON leg reached the msb load step too"
else
  fail "T9: expected the JSON leg to invoke msb load" "$(cat "$CALL_LOG")"
fi
if grep -qi "could not be verified" <<<"$_t9_stderr"; then
  pass "T9b: the JSON leg's stderr carries the warning (its call site is wired independently of the human leg)"
else
  fail "T9b: expected a 'could not be verified' warning on the JSON leg's stderr" "$_t9_stderr"
fi
if jq -e . >/dev/null 2>&1 <<<"$_t9_stdout"; then
  pass "T9c: stdout is still valid JSON -- the warning never contaminates the machine-readable stream"
else
  fail "T9c: expected parseable JSON on stdout" "$_t9_stdout"
fi
if ! grep -qi "could not be verified" <<<"$_t9_stdout"; then
  pass "T9d: the warning text appears on stderr ONLY, never on stdout"
else
  fail "T9d: warning leaked onto stdout" "$_t9_stdout"
fi
if [[ "$_t9_rc" -eq 0 ]]; then
  pass "T9e: the JSON leg still returns 0 (advisory, never a gate)"
else
  fail "T9e: expected cmd_build exit 0, got $_t9_rc" "$_t9_stderr"
fi

echo ""
echo "=== T10: real cmd_build, tiny-save fixture -> msb load never invoked, no warning (negative control at the SAME call site) ==="
: > "$CALL_LOG"
: > "$E2E_STDERR"
_t10_rc=0
_t10_stdout=$(run_cmd_build_e2e "$FAKE_BIN_TINY_SAVE" "") || _t10_rc=$?
_t10_stderr=$(cat "$E2E_STDERR")

if grep -q "^msb load" "$CALL_LOG"; then
  fail "T10: msb load must never be invoked for a fixture-shaped archive" "$(cat "$CALL_LOG")"
else
  pass "T10: msb load was never invoked, so _RC_MSB_LOAD_SUCCEEDED stays 0 through the real call site"
fi
if ! grep -qi "could not be verified" <<<"$_t10_stderr"; then
  pass "T10b: zero unverified-image-cache warning from a real cmd_build over a fixture-shaped build"
else
  fail "T10b: expected no warning for the fixture-shaped build" "$_t10_stderr"
fi
if [[ "$_t10_rc" -eq 0 ]]; then
  pass "T10c: cmd_build still returns 0"
else
  fail "T10c: expected cmd_build exit 0, got $_t10_rc" "$_t10_stderr"
fi

# ---------------------------------------------------------------------------
# T11 (rip-cage-12f2): a REAL build whose `msb load` reported success, but
# `msb image inspect --format json` is UNUSABLE on this msb build (verb/flag
# unsupported -- exits non-zero) even though msb's cache genuinely DOES hold
# $IMAGE (`msb image list` lists it). Before this bead this hit the SAME
# comparator status (3) as T6's "load did not land" case and printed the
# SAME "could not be verified after 'msb load' reported success" / resync
# message -- misleading, since the image did land; the problem is msb's
# inspect verb, not the load. Must now be its own status (4) with its own
# message, and must NOT print T6's did-not-land wording.
# ---------------------------------------------------------------------------
echo ""
echo "=== T11: msb load reported success, image IS in msb's cache, but 'msb image inspect' is unusable -> distinct inspect-unusable message, not the did-not-land one ==="
: > "$CALL_LOG"
_t11_rc=0
_t11_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:bbbbbb"]' \
  RC_TEST_MSB_IMAGE_LIST='[{"reference":"rip-cage:latest"}]' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1) || _t11_rc=$?

# Precondition guard (same idiom as T7): prove the comparator really lands on
# status 4 here, not 3 -- otherwise the message assertions below could pass
# vacuously against the wrong (or no) branch.
_t11_status=0
PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:bbbbbb"]' \
  RC_TEST_MSB_IMAGE_LIST='[{"reference":"rip-cage:latest"}]' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _msb_image_layer_drift_status" >/dev/null 2>&1 || _t11_status=$?
if [[ "$_t11_status" -eq 4 ]]; then
  pass "T11: the comparator reaches status 4 (inspect unusable, image IS listed) -- not 3"
else
  fail "T11: expected _msb_image_layer_drift_status 4, got $_t11_status" "message assertions below would be unreliable"
fi

if grep -q "^msb load" "$CALL_LOG"; then
  pass "T11b: msb load WAS invoked (this is the real-build path, not a fixture skip)"
else
  fail "T11b: expected msb load to have been invoked" "$(cat "$CALL_LOG")"
fi
if grep -qi "unusable" <<<"$_t11_out"; then
  pass "T11c: stderr carries the distinct inspect-unusable message"
else
  fail "T11c: expected an inspect-unusable warning" "$_t11_out"
fi
if grep -qi "could not be verified" <<<"$_t11_out"; then
  fail "T11d: the did-not-land ('could not be verified') message must NOT fire for an inspect-unusable host" "$_t11_out"
else
  pass "T11d: the did-not-land message does not fire (status 3 and 4 stay distinct)"
fi
if [[ "$_t11_rc" -eq 0 ]]; then
  pass "T11e: advisory only -- the sequence still returns 0"
else
  fail "T11e: expected exit 0, got $_t11_rc" "$_t11_out"
fi

# ---------------------------------------------------------------------------
# T12 (rip-cage-i3wv A2): same-tag rebuild -- msb's cache ALREADY holds
# $IMAGE. The refresh is a plain `msb load --tag $IMAGE -i <tar>`: measured
# on msb 0.7.4, that replaces the tag's content (digest and diff_ids
# advance). No `msb image rm` first -- it refuses without --force while a
# cage uses the tag. The successful load is announced, so an operator can
# see the refresh happened.
# ---------------------------------------------------------------------------
echo ""
echo "=== T12: tag already in msb's cache -> plain msb load --tag, no image rm, load announced ==="
: > "$CALL_LOG"
_t12_rc=0
_t12_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_MSB_IMAGE_LIST='[{"reference":"fiab-spike:latest"}]' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=fiab-spike:latest; _build_msb_load" 2>&1) || _t12_rc=$?
if [[ "$_t12_rc" -eq 0 ]] && grep -qE "^msb load --tag fiab-spike:latest -i " "$CALL_LOG"; then
  pass "T12: msb load --tag fiab-spike:latest -i <tar> issued for an already-cached tag"
else
  fail "T12: expected 'msb load --tag fiab-spike:latest -i' and exit 0 (rc=$_t12_rc)" "$(cat "$CALL_LOG")"
fi
if grep -qE "^msb image (rm|remove)" "$CALL_LOG"; then
  fail "T12b: rc build must not remove the cached tag before loading" "$(cat "$CALL_LOG")"
else
  pass "T12b: no msb image rm before the load"
fi
if grep -qF "Loaded fiab-spike:latest into msb's image cache" <<<"$_t12_out"; then
  pass "T12c: the successful load is announced, naming the tag"
else
  fail "T12c: expected a 'Loaded fiab-spike:latest into msb's image cache' line" "$_t12_out"
fi

# ---------------------------------------------------------------------------
# T13 (rip-cage-i3wv A2): the load reports success but msb's cache still
# holds the PREVIOUS build's layers (the stale-cache symptom). The post-load
# drift check must say so -- the existing different-layer-content warning,
# never silence.
# ---------------------------------------------------------------------------
echo ""
echo "=== T13: load reported success, msb still holds the old layers -> drift warning fires ==="
: > "$CALL_LOG"
_t13_rc=0
_t13_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:newnew"]' \
  RC_TEST_MSB_IMAGE_INSPECT='{"layers":[{"diff_id":"sha256:aaaaaa"},{"diff_id":"sha256:oldold"}]}' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=fiab-spike:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1) || _t13_rc=$?
if grep -qF "msb's cached 'fiab-spike:latest' image has different layer content" <<<"$_t13_out"; then
  pass "T13: the stale-cache drift warning fires, naming the tag"
else
  fail "T13: expected the different-layer-content warning" "$_t13_out"
fi
if [[ "$_t13_rc" -eq 0 ]]; then
  pass "T13b: advisory only -- still returns 0"
else
  fail "T13b: expected exit 0, got $_t13_rc" "$_t13_out"
fi
# Negative control: same layers on both sides -> no drift warning.
_t13c_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS='["sha256:aaaaaa","sha256:newnew"]' \
  RC_TEST_MSB_IMAGE_INSPECT='{"layers":[{"diff_id":"sha256:aaaaaa"},{"diff_id":"sha256:newnew"}]}' \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=fiab-spike:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1)
if grep -qi "warning" <<<"$_t13c_out"; then
  fail "T13c: a load that did land must not warn" "$_t13c_out"
else
  pass "T13c: negative control -- matching layers, no warning"
fi

# ---------------------------------------------------------------------------
# T14-T16 (rip-cage-jblx): the CANNOT CHECK paths are LOUD. Observed
# 2026-11-03: `docker save` to a quota-full /tmp failed, _build_msb_load
# returned 0 silently, rc build exited 0, and cages booted a stale image.
# Each warning must name the failed step, its own stderr, and the image.
# ---------------------------------------------------------------------------
FAKE_BIN_FAIL_SAVE=$(mktemp -d)
cat > "$FAKE_BIN_FAIL_SAVE/docker" <<FAKEEOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "save" ]]; then
  echo "docker \$*" >> "\$RC_TEST_CALL_LOG"
  echo "write /tmp/rc-msb-load.abc: disk quota exceeded" >&2
  exit 1
fi
exec "$FAKE_BIN/docker" "\$@"
FAKEEOF
chmod +x "$FAKE_BIN_FAIL_SAVE/docker"
cp "$FAKE_BIN/msb" "$FAKE_BIN_FAIL_SAVE/msb"

echo ""
echo "=== T14: docker save fails -> loud warning naming the save failure and its stderr ==="
: > "$CALL_LOG"
_t14_rc=0
_t14_out=$(PATH="$FAKE_BIN_FAIL_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t14_rc=$?

if [[ "$_t14_rc" -ne 0 ]]; then
  pass "T14: returns non-zero when docker save fails"
else
  fail "T14: expected non-zero exit, got 0" "$_t14_out"
fi
if grep -qF "docker save rip-cage:latest" <<<"$_t14_out"; then
  pass "T14b: warning names the failed step (docker save) and the image"
else
  fail "T14b: expected 'docker save rip-cage:latest' in the warning" "$_t14_out"
fi
if grep -qF "disk quota exceeded" <<<"$_t14_out"; then
  pass "T14c: warning carries docker save's own stderr"
else
  fail "T14c: expected docker's stderr ('disk quota exceeded') in the warning" "$_t14_out"
fi
if grep -qF "TMPDIR" <<<"$_t14_out"; then
  pass "T14d: warning names TMPDIR, the knob that moves the archive"
else
  fail "T14d: expected TMPDIR in the warning" "$_t14_out"
fi
if grep -q "^msb load" "$CALL_LOG"; then
  fail "T14e: msb load must not run without an archive" "$(cat "$CALL_LOG")"
else
  pass "T14e: msb load never invoked"
fi

echo ""
echo "=== T15: real cmd_build (human leg), docker save fails -> warning on stderr, cmd_build exits non-zero ==="
: > "$CALL_LOG"
: > "$E2E_STDERR"
_t15_rc=0
_t15_stdout=$(run_cmd_build_e2e "$FAKE_BIN_FAIL_SAVE" "") || _t15_rc=$?
_t15_stderr=$(cat "$E2E_STDERR")
if grep -qF "docker save rip-cage:latest" <<<"$_t15_stderr" && grep -qF "disk quota exceeded" <<<"$_t15_stderr"; then
  pass "T15: cmd_build's stderr names the save failure and docker's stderr"
else
  fail "T15: expected the save-failure warning on cmd_build's stderr" "$_t15_stderr"
fi
if [[ "$_t15_rc" -ne 0 ]] && grep -qF "STALE previous" <<<"$_t15_stderr"; then
  pass "T15b: cmd_build exits non-zero and names the stale msb image (rip-cage-14j4)"
else
  fail "T15b: expected non-zero exit and a STALE-image reason, got $_t15_rc" "$_t15_stderr"
fi

echo ""
echo "=== T16: mktemp fails (TMPDIR unusable) -> loud warning naming mktemp and its stderr ==="
: > "$CALL_LOG"
_t16_rc=0
_t16_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 TMPDIR="${FAKE_BIN}/no-such-dir" \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t16_rc=$?
if [[ "$_t16_rc" -ne 0 ]] && grep -qF "mktemp:" <<<"$_t16_out" && grep -qF "no-such-dir" <<<"$_t16_out"; then
  pass "T16: non-zero return, warning names mktemp and carries its stderr"
else
  fail "T16: expected rc!=0 and a mktemp warning carrying its stderr (rc=$_t16_rc)" "$_t16_out"
fi
if grep -qF "docker save" "$CALL_LOG"; then
  fail "T16b: docker save must not run without a temp file" "$(cat "$CALL_LOG")"
else
  pass "T16b: docker save never invoked"
fi

# ---------------------------------------------------------------------------
# T17 (rip-cage-jblx B2): `docker save` exits 0 but writes a truncated
# archive while docker reports a real-sized image (a short write to a full
# TMPDIR). Same tiny archive as T5; only docker's reported image size
# differs, so T5 is this test's negative control.
# ---------------------------------------------------------------------------
FAKE_BIN_TRUNC_SAVE=$(mktemp -d)
cat > "$FAKE_BIN_TRUNC_SAVE/docker" <<FAKEEOF
#!/usr/bin/env bash
if [[ "\${1:-} \${2:-}" == "image inspect" && "\$*" == *"{{.Size}}"* ]]; then
  echo "524288000"
  exit 0
fi
exec "$FAKE_BIN_TINY_SAVE/docker" "\$@"
FAKEEOF
chmod +x "$FAKE_BIN_TRUNC_SAVE/docker"
cp "$FAKE_BIN/msb" "$FAKE_BIN_TRUNC_SAVE/msb"

echo ""
echo "=== T17: docker save exits 0 with a truncated archive of a real-sized image -> loud warning ==="
: > "$CALL_LOG"
_t17_rc=0
_t17_out=$(PATH="$FAKE_BIN_TRUNC_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load" 2>&1) || _t17_rc=$?
if [[ "$_t17_rc" -ne 0 ]]; then
  pass "T17: returns non-zero on a truncated archive"
else
  fail "T17: expected non-zero exit, got 0" "$_t17_out"
fi
if grep -qF "truncated archive" <<<"$_t17_out" && grep -qF "524288000" <<<"$_t17_out" && grep -qF "TMPDIR" <<<"$_t17_out"; then
  pass "T17b: warning names the truncation, docker's image size, and TMPDIR"
else
  fail "T17b: expected a truncated-archive warning with sizes and TMPDIR" "$_t17_out"
fi
if grep -q "^msb load" "$CALL_LOG"; then
  fail "T17c: msb load must not run on a truncated archive" "$(cat "$CALL_LOG")"
else
  pass "T17c: msb load never invoked"
fi

# ---------------------------------------------------------------------------
# T18 (rip-cage-jblx B1): after _build_msb_load warns, msb's cache still holds
# the previous build, so the drift check sees different layers (status 1).
# Its "re-run rc build" warning must stay quiet: the load failure is the one
# report. With no failed load in the process (rc up's image-present call
# site), status 1 must still warn.
# ---------------------------------------------------------------------------
echo ""
echo "=== T18: a load failure already warned -> no second, layer-drift warning ==="
_t18_layers='["sha256:aaaaaa","sha256:newnew"]'
_t18_msb='{"layers":[{"diff_id":"sha256:aaaaaa"},{"diff_id":"sha256:oldold"}]}'
_t18_out=$(PATH="$FAKE_BIN_FAIL_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS="$_t18_layers" RC_TEST_MSB_IMAGE_INSPECT="$_t18_msb" \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1)
if grep -qF "disk quota exceeded" <<<"$_t18_out" && ! grep -qF "different layer content" <<<"$_t18_out"; then
  pass "T18: only the save-failure warning prints"
else
  fail "T18: expected the save-failure warning and no layer-drift warning" "$_t18_out"
fi
_t18b_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" \
  RC_TEST_DOCKER_IMAGE_LAYERS="$_t18_layers" RC_TEST_MSB_IMAGE_INSPECT="$_t18_msb" \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _msb_warn_image_layer_drift" 2>&1)
if grep -qF "different layer content" <<<"$_t18b_out"; then
  pass "T18b: with no load in the process, layer drift still warns"
else
  fail "T18b: expected the layer-drift warning when no load ran" "$_t18b_out"
fi

# T18c (rip-cage-1jgp R8): the load RAN and succeeded (SUCCEEDED=1, WARNED=0),
# yet msb's cache still reports different layers -- drift persists after a
# load, so the layer-drift warning must still print. T18 covers "failed load,
# no second warning"; T18b "no load at all"; this is the remaining cell, the
# rc up image-present resync that lands wrong content.
_t18c_out=$(PATH="$FAKE_BIN:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS="$_t18_layers" RC_TEST_MSB_IMAGE_INSPECT="$_t18_msb" \
  bash -c "source '${RC}' 2>/dev/null; IMAGE=rip-cage:latest; _build_msb_load; _msb_warn_image_layer_drift" 2>&1)
if grep -qF "different layer content" <<<"$_t18c_out"; then
  pass "T18c: a load that ran and succeeded, with drift persisting, still warns"
else
  fail "T18c: expected the layer-drift warning after a successful load that did not fix the drift" "$_t18c_out"
fi

# ---------------------------------------------------------------------------
# T19 (rip-cage-1jgp R5): rc up's two _build_msb_load call sites (cli/up.sh:
# the image-absent provisioning block and the image-present drift-resync
# block) must carry a docker-save failure to rc up's own stderr. The blocks
# are extracted verbatim from cli/up.sh by their anchor lines (the idiom of
# tests/test-up-msb-load-wiring.sh) and run against FAKE_BIN_FAIL_SAVE, so a
# call site that drops or silences the warning goes red here.
# ---------------------------------------------------------------------------
UP_SH="${RC_TEST_UP_SH:-${REPO_ROOT}/cli/up.sh}"  # override: positive-control scratch copy
_t19_absent_block=$(awk '
  /^  if \[\[ "\$_image_absent" == "true" \]\]; then$/ { flag=1 }
  flag { print }
  flag && /^  fi$/ { exit }
' "$UP_SH")
_t19_present_block=$(awk '
  /^  if \[\[ "\$_image_absent" == false && "\$\{DRY_RUN:-\}" != "true" \]\]; then$/ { flag=1 }
  flag { print }
  flag && /^  fi$/ { exit }
' "$UP_SH")

echo ""
echo "=== T19: rc up's _build_msb_load call sites carry a docker save failure to rc up's stderr ==="
_t19_script=$(mktemp)
{
  echo "source '${RC}' 2>/dev/null"
  echo "IMAGE=rip-cage:latest"
  echo "OUTPUT_FORMAT=''"
  echo "_image_absent=true"
  echo '_pull_or_build() { return 0; }'
  # The device-ceiling preflight needs cmd_up's resolved config, which this
  # extracted block has not got; the block under test is the load call.
  echo '_up_dry_run_argv() { return 0; }'
  echo "$_t19_absent_block"
} >"$_t19_script"
: >"$CALL_LOG"
_t19_out=$(PATH="$FAKE_BIN_FAIL_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 bash "$_t19_script" 2>&1 >/dev/null)
if [[ -n "$_t19_absent_block" ]] && grep -qF "docker save rip-cage:latest" <<<"$_t19_out" && grep -qF "disk quota exceeded" <<<"$_t19_out"; then
  pass "T19: image-absent call site -- the save-failure warning reaches rc up's stderr"
else
  fail "T19: expected the save-failure warning on the absent-branch stderr" "$_t19_out"
fi

# Present branch: drift (status 1) triggers the resync load, whose save
# fails; the failure warning prints and the layer-drift warning stays quiet.
{
  echo "source '${RC}' 2>/dev/null"
  echo "IMAGE=rip-cage:latest"
  echo "OUTPUT_FORMAT=''"
  echo "_image_absent=false"
  echo '_rc_test_present_block() {'
  echo "$_t19_present_block"
  echo '}'
  echo '_rc_test_present_block'
} >"$_t19_script"
: >"$CALL_LOG"
_t19b_out=$(PATH="$FAKE_BIN_FAIL_SAVE:$PATH" RC_TEST_CALL_LOG="$CALL_LOG" MSB_LOAD_EXIT=0 \
  RC_TEST_DOCKER_IMAGE_LAYERS="$_t18_layers" RC_TEST_MSB_IMAGE_INSPECT="$_t18_msb" \
  bash "$_t19_script" 2>&1 >/dev/null)
rm -f "$_t19_script"
if [[ -n "$_t19_present_block" ]] && grep -qF "docker save rip-cage:latest" <<<"$_t19b_out" && grep -qF "disk quota exceeded" <<<"$_t19b_out" && ! grep -qF "different layer content" <<<"$_t19b_out"; then
  pass "T19b: image-present resync call site -- the save-failure warning reaches rc up's stderr, no second layer-drift warning"
else
  fail "T19b: expected the save-failure warning (and no layer-drift warning) on the present-branch stderr" "$_t19b_out"
fi

# ---------------------------------------------------------------------------
# T4: structural wiring check -- cmd_build's body actually calls _build_msb_load
#
# rip-cage-zqjz.2: captured into a variable FIRST, rather than piped straight
# into `grep -q` -- under this file's own `set -uo pipefail` (the option line near the top), a
# live `awk ... | grep -q ...` pipe is a real SIGPIPE race: `grep -q` exits
# on its FIRST match and closes its read end, and if awk still has more
# output queued (true once cmd_build's body -- now much larger under the
# rip-cage-zqjz.2 allowlist -- mentions `_build_msb_load` more than once,
# e.g. in an explanatory comment before the real call), awk can be killed by
# SIGPIPE on its next write. Under `pipefail`, that non-zero (128+SIGPIPE)
# awk exit status becomes the PIPELINE's exit status, overriding grep's own
# 0 -- so `if pipeline; then` reads false even though grep genuinely
# matched. Reproduced deterministically post-rip-cage-zqjz.2 (100% of runs,
# not flaky); a plain command-substitution capture has no live pipe for
# `grep -q` to race against, so this is immune regardless of how many times
# `_build_msb_load` appears in the extracted range going forward.
# ---------------------------------------------------------------------------
echo ""
echo "=== T4: cmd_build calls _build_msb_load (wiring) ==="
_t4_cmd_build_body=$(awk '/^cmd_build\(\)/{flag=1} flag && /^}/{print; exit} flag' "${REPO_ROOT}/cli/build.sh")
# Comment lines are dropped first: cmd_build's comments name _build_msb_load,
# so matching the raw body stays green with every executable call deleted.
_t4_code_lines=$(grep -v '^[[:space:]]*#' <<<"$_t4_cmd_build_body")
if grep -q '_build_msb_load' <<<"$_t4_code_lines"; then
  pass "T4: cmd_build's body calls _build_msb_load"
else
  fail "T4: _build_msb_load call not found inside cmd_build()" "$(grep -n 'cmd_build' "${REPO_ROOT}/cli/build.sh")"
fi

# ---------------------------------------------------------------------------
# T20-T23 (rip-cage-14j4, rip-cage-ey7b): a failed msb load after a good
# docker build FAILS rc build (human + JSON legs); a good load prints both
# digests. msb absent stays exit 0 (T1; function-level no-op).
# ---------------------------------------------------------------------------
echo ""
echo "=== T20: real cmd_build (human leg), msb load fails -> non-zero exit, reason names cause + stale image ==="
: > "$CALL_LOG"; : > "$E2E_STDERR"
_t20_rc=0
_t20_stdout=$(E2E_MSB_LOAD_EXIT=1 E2E_MSB_LOAD_STDERR="catalog ancestor permits path substitution" run_cmd_build_e2e "$FAKE_BIN" "") || _t20_rc=$?
_t20_stderr=$(cat "$E2E_STDERR")
if [[ "$_t20_rc" -ne 0 ]]; then
  pass "T20: cmd_build exits non-zero on a failed msb load"
else
  fail "T20: expected non-zero exit, got 0" "$_t20_stderr"
fi
if grep -qF "msb still holds the STALE previous 'rip-cage:latest'" <<<"$_t20_stderr"; then
  pass "T20b: one-line reason names the stale msb image"
else
  fail "T20b: expected the stale-image reason" "$_t20_stderr"
fi
if grep -qF "catalog ancestor permits path substitution" <<<"$_t20_stderr"; then
  pass "T20c: msb's own stderr (the cause) is surfaced"
else
  fail "T20c: expected msb's stderr in the warning" "$_t20_stderr"
fi

echo ""
echo "=== T21: real cmd_build (JSON leg), msb load fails -> exit non-zero, distinct MSB_LOAD_FAILED code, not status success ==="
: > "$CALL_LOG"; : > "$E2E_STDERR"
_t21_rc=0
_t21_stdout=$(E2E_MSB_LOAD_EXIT=1 run_cmd_build_e2e "$FAKE_BIN" "json") || _t21_rc=$?
if [[ "$_t21_rc" -ne 0 ]] && [[ "$(jq -r '.code // empty' <<<"$_t21_stdout" 2>/dev/null)" == "MSB_LOAD_FAILED" ]]; then
  pass "T21: JSON leg exits non-zero with code MSB_LOAD_FAILED"
else
  fail "T21: expected rc!=0 and code MSB_LOAD_FAILED (rc=$_t21_rc)" "$_t21_stdout"
fi
if ! grep -q '"status":"success"' <<<"$_t21_stdout"; then
  pass "T21b: no status success on stdout"
else
  fail "T21b: success status leaked on a failed load" "$_t21_stdout"
fi

echo ""
echo "=== T22: real cmd_build, load succeeds -> stderr carries docker id and msb digest side by side, exit 0 ==="
: > "$CALL_LOG"; : > "$E2E_STDERR"
_t22_rc=0
_t22_stdout=$(E2E_DOCKER_IMAGE_ID="sha256:dockerid111" \
  E2E_MSB_IMAGE_LIST='[{"reference":"rip-cage:latest","digest":"sha256:msbdigest222"}]' \
  run_cmd_build_e2e "$FAKE_BIN" "") || _t22_rc=$?
_t22_stderr=$(cat "$E2E_STDERR")
if grep -qF "docker image id: sha256:dockerid111; msb digest: sha256:msbdigest222" <<<"$_t22_stderr"; then
  pass "T22: both digests printed on stderr"
else
  fail "T22: expected both digests on one stderr line" "$_t22_stderr"
fi
if [[ "$_t22_rc" -eq 0 ]]; then
  pass "T22b: successful load still exits 0"
else
  fail "T22b: expected exit 0, got $_t22_rc" "$_t22_stderr"
fi

echo ""
echo "=== T23: load fails on a group-writable ~/.microsandbox -> message names 'chmod go-w' ==="
mkdir -p "${E2E_HOME}/.microsandbox"; chmod 775 "${E2E_HOME}/.microsandbox"
: > "$CALL_LOG"; : > "$E2E_STDERR"
_t23_rc=0
_t23_stdout=$(E2E_MSB_LOAD_EXIT=1 run_cmd_build_e2e "$FAKE_BIN" "") || _t23_rc=$?
if grep -qF "chmod go-w" "$E2E_STDERR"; then
  pass "T23: failure message names chmod go-w"
else
  fail "T23: expected chmod go-w hint" "$(cat "$E2E_STDERR")"
fi
chmod 700 "${E2E_HOME}/.microsandbox"

# ---------------------------------------------------------------------------
# T24-T27 (rip-cage-r69f.13): the stale-cage warning compares against the
# build msb holds AFTER the load. This fake msb lists sha256:prev until a
# successful load, then sha256:new (STALE_NEW_DIGEST). Three cages: one on
# each, plus cage-older on a build before both, which a warning run against
# the pre-load cache names -- so T26/T27 can fail.
# ---------------------------------------------------------------------------
STALE_BIN="${FAKE_BIN}/stale"   # inside FAKE_BIN, so cleanup removes it
mkdir -p "$STALE_BIN"
cp "$FAKE_BIN/docker" "$STALE_BIN/docker"
cat > "$STALE_BIN/msb" <<'FAKEEOF'
#!/usr/bin/env bash
echo "msb $*" >> "$RC_TEST_CALL_LOG"
_loaded="$(dirname "$0")/loaded"
case "${1:-} ${2:-}" in
  "load "*)
    [[ "${MSB_LOAD_EXIT:-0}" -eq 0 ]] && : > "$_loaded"
    exit "${MSB_LOAD_EXIT:-0}"
    ;;
  "image list")
    _d=sha256:prev
    [[ -f "$_loaded" ]] && _d="${STALE_NEW_DIGEST:-sha256:new}"
    echo "[{\"reference\":\"rip-cage:latest\",\"digest\":\"${_d}\"}]"
    ;;
  "list "*)
    echo '[{"name":"cage-prev"},{"name":"cage-new"},{"name":"cage-older"}]'
    ;;
  "inspect "*)
    echo "{\"config\":{\"labels\":{\"rc.source.path\":\"/w\"},\"manifest_digest\":\"sha256:${2#cage-}\"}}"
    ;;
  *) exit 1 ;;
esac
FAKEEOF
chmod +x "$STALE_BIN/msb"

# stale_build <output-format> <load-exit> -- real cmd_build over STALE_BIN.
# Sets _stale_rc, _stale_stdout, _stale_stderr.
stale_build() {
  rm -f "$STALE_BIN/loaded"
  : > "$CALL_LOG"; : > "$E2E_STDERR"
  _stale_rc=0
  _stale_stdout=$(RC_IMAGE="" E2E_MSB_LOAD_EXIT="$2" run_cmd_build_e2e "$STALE_BIN" "$1") || _stale_rc=$?
  _stale_stderr=$(cat "$E2E_STDERR")
}
stale_named() { grep -qF "container '$1' was created from a different image" <<<"$_stale_stderr"; }

echo ""
echo "=== T24: real cmd_build (human leg) changes the digest -> the cage on the previous build is named ==="
stale_build "" 0
if [[ "$_stale_rc" -eq 0 ]] && stale_named cage-prev && stale_named cage-older; then
  pass "T24: cages on the previous and older builds are named"
else
  fail "T24: expected cage-prev and cage-older named (rc=$_stale_rc)" "$_stale_stderr"
fi
if ! stale_named cage-new; then
  pass "T24b: the cage on the just-built digest is not named"
else
  fail "T24b: cage-new is current and must not be named" "$_stale_stderr"
fi

STALE_NEW_DIGEST=sha256:prev stale_build "" 0
if [[ "$_stale_rc" -eq 0 ]] && ! stale_named cage-prev && stale_named cage-older; then
  pass "T24c: a rebuild that keeps the digest does not name the cage on it"
else
  fail "T24c: cage-prev is current after an unchanged rebuild (rc=$_stale_rc)" "$_stale_stderr"
fi

echo ""
echo "=== T25: real cmd_build (JSON leg) -> same warning on stderr, stdout one JSON document ==="
stale_build "json" 0
if [[ "$_stale_rc" -eq 0 ]] && stale_named cage-prev && ! stale_named cage-new; then
  pass "T25: cage on the previous build named on stderr, current cage not named"
else
  fail "T25: expected cage-prev (not cage-new) named (rc=$_stale_rc)" "$_stale_stderr"
fi
if [[ "$(jq -s -r 'length, .[0].status' <<<"$_stale_stdout" 2>/dev/null)" == $'1\nsuccess' ]] \
   && ! grep -qF "Warning:" <<<"$_stale_stdout"; then
  pass "T25b: stdout is exactly one JSON document, with no warning text"
else
  fail "T25b: expected one success JSON document on stdout" "$_stale_stdout"
fi

echo ""
echo "=== T26: real cmd_build (human leg), msb load fails -> no stale-cage warning, exit 1 ==="
stale_build "" 1
if [[ "$_stale_rc" -eq 1 ]] && grep -qF "STALE previous" <<<"$_stale_stderr"; then
  pass "T26: exit 1 with the failed-load reason"
else
  fail "T26: expected exit 1 and the failed-load reason (rc=$_stale_rc)" "$_stale_stderr"
fi
if ! grep -qF "was created from a different image" <<<"$_stale_stderr" && ! grep -q "^msb list" "$CALL_LOG"; then
  pass "T26b: the stale-cage sweep did not run"
else
  fail "T26b: the stale-cage sweep must not run after a failed load" "$_stale_stderr"
fi

echo ""
echo "=== T27: real cmd_build (JSON leg), msb load fails -> no stale-cage warning, same exit and JSON shape ==="
stale_build "json" 1
if [[ "$_stale_rc" -eq 1 ]] \
   && [[ "$(jq -s -c 'length, (.[0] | keys), .[0].code' <<<"$_stale_stdout" 2>/dev/null)" == $'1\n["code","error"]\n"MSB_LOAD_FAILED"' ]]; then
  pass "T27: exit 1, one {error, code} document with MSB_LOAD_FAILED"
else
  fail "T27: failed-load exit or JSON shape changed (rc=$_stale_rc)" "$_stale_stdout"
fi
if ! grep -qF "was created from a different image" <<<"$_stale_stderr" && ! grep -q "^msb list" "$CALL_LOG"; then
  pass "T27b: the stale-cage sweep did not run"
else
  fail "T27b: the stale-cage sweep must not run after a failed load" "$_stale_stderr"
fi

echo ""
if (( FAILURES > 0 )); then
  echo "=== test-build-msb-load.sh: ${FAILURES}/${TOTAL} failure(s) ==="
  exit 1
fi
echo "=== test-build-msb-load.sh: all ${TOTAL} tests passed ==="

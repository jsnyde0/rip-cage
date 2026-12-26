#!/usr/bin/env bash
# Tier-2 real-cage behavioral tests for per-asset ro/rw mount mode (rip-cage-wlwc.3).
# ADR-027 D1 (per-asset ro/rw mount).
#
# ALL TESTS ARE GATED BEHIND RC_E2E=1.
# These tests require a running Docker daemon (image build/inspect only --
# rip-cage:latest is still docker-built), msb as the cage runtime (`rc up`
# creates msb sandboxes, invisible to docker ps/exec), and the ability to
# spin up a rip-cage cage. They are skipped when RC_E2E is not set.
#
# What is proven at Tier-2:
#
#   RE1 — ro mount: agent write attempt inside the cage returns EACCES/EROFS.
#          Effect: the write FAILS (not just that the :ro flag is present).
#
#   RE2 — rw mount: agent write inside the cage actually writes through to the host.
#          Effect: a file written inside the cage is visible on the HOST filesystem.
#
#   RE3 — Mixed: one cage runs an rw skill alongside an ro guard simultaneously on
#          SEPARATE load paths, both holding (floor-lock half (a) of the seam).
#          Effect: the ro guard cannot be written (EACCES), the rw skill can be written
#          and the write propagates to the host.
#
# Anti-false-green discipline:
#   * RE1 asserts the write FAILS with a permission error (not just that :ro is set).
#   * RE2 asserts the file EXISTS on the HOST after writing inside the cage.
#   * RE3 asserts both effects hold simultaneously.
#   * Every failure increments FAILURES.
#   * Script exits non-zero on any failure.
#
# To run:
#   RC_E2E=1 bash tests/test-mount-mode-e2e.sh
#   RC_E2E=1 RC_E2E_REBUILD=1 bash tests/test-mount-mode-e2e.sh  # force rc build first
#
# NOTE: These tests require a pre-built rip-cage image OR RC_E2E_REBUILD=1 to trigger
# a rebuild. If the image is missing and RC_E2E_REBUILD is not set, the tests skip.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Short scratch root, then the cage registry: every cage registered below is
# destroyed on exit, and swept by a later run if this one is SIGKILLed.
# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# shellcheck source=tests/_cage-lookup-lib.sh
source "${SCRIPT_DIR}/_cage-lookup-lib.sh"
REPO_ROOT="${SCRIPT_DIR}/.."
# shellcheck source=cli/lib/container.sh
source "${REPO_ROOT}/cli/lib/container.sh"   # container_name
RC="${REPO_ROOT}/rc"
FAILURES=0


pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# ---------------------------------------------------------------------------
# Gate: RC_E2E=1 required
# ---------------------------------------------------------------------------
if [[ "${RC_E2E:-}" != "1" ]]; then
  echo "SKIP (NEEDS_CONTAINER / RC_E2E): test-mount-mode-e2e.sh — set RC_E2E=1 to run"
  echo "  RE1: ro mount write → EACCES/EROFS (effect-based, not just :ro flag present)"
  echo "  RE2: rw mount write → writes through to host filesystem"
  echo "  RE3: mixed cage: ro guard + rw skill simultaneously on separate paths, both holding"
  exit 0
fi

# ---------------------------------------------------------------------------
# Image availability check
# ---------------------------------------------------------------------------
if [[ "${RC_E2E_REBUILD:-0}" == "1" ]]; then
  echo "=== Building rip-cage:latest (RC_E2E_REBUILD=1) ==="
  if ! "${RC}" build; then
    echo "FAIL: rc build failed — cannot run Tier-2 mount mode tests."
    exit 1
  fi
  pass "Image build (RC_E2E_REBUILD=1)"
else
  if ! docker image inspect rip-cage:latest >/dev/null 2>&1; then
    echo "SKIP: rip-cage:latest not built — run ./rc build first (or set RC_E2E_REBUILD=1)"
    exit 0
  fi
  echo "Using existing rip-cage:latest (set RC_E2E_REBUILD=1 to rebuild)"
fi

# docker still builds/holds the image (checked above); msb is the cage
# runtime `rc up` drives now (rip-cage-neu7.12, Batch C).
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not available — cannot spin up cages for RE1-RE3"
  exit 0
fi

echo "=== test-mount-mode-e2e.sh — real-cage ro/rw mount behavioral probes (rip-cage-wlwc.3) ==="
echo ""

# ---------------------------------------------------------------------------
# Helper: spin up a minimal cage with a config-declared mount and return
# the container name. The workspace is a fresh tmpdir; the cage is daemonized.
#
# Usage: _spin_up_cage <cage_suffix> <extra_mounts> <ws_base_tmpdir>
# Writes the container name to stdout.
# ---------------------------------------------------------------------------
_spin_up_cage() {
  local suffix="$1"
  local extra_mounts="$2"
  local ws_base="$3"

  local cage_name="rc-mount-mode-e2e-${suffix}"
  local ws="${ws_base}/${cage_name}"
  mkdir -p "$ws"

  # THE MOUNT DECLARATION MOVED (rip-cage-ely4.7.4, ADR-031 D2/D4). It used to
  # be a tools.yaml entry carrying host/dest/mode, handed to rc through a
  # manifest path override. The manifest retired; mounts are lines in the one
  # native cage config now, in the "HOST:GUEST[:ro]" form the shipped template
  # documents. EXTRA_MOUNTS is those lines, already indented -- and the
  # per-asset ro/rw distinction this whole file exists to prove is carried by
  # the presence or absence of the :ro suffix.
  #
  # The config is written BESIDE the workspace, never inside it: rc refuses,
  # fail-closed, a config that resolves inside a tree that same config mounts
  # (ADR-031 D5(a)), so a fixture written into $ws would be refused before any
  # case reached its own subject.
  local ws_pp conf
  ws_pp=$(cd "$ws" && pwd -P) || ws_pp="$ws"
  conf="${ws_base}/cage-${suffix}.yaml"
  {
    printf 'image: %s\n' "${RC_IMAGE:-rip-cage:latest}"
    printf 'workdir: /workspace\n'
    printf 'mounts:\n'
    printf '  - "%s:/workspace"\n' "$ws_pp"
    [[ -n "$extra_mounts" ]] && printf '%s\n' "$extra_mounts"
    printf 'network:\n'
    printf '  policy: none\n'
    printf '  allow:\n'
    printf '    - "api.anthropic.com:tcp:443"\n'
  } > "$conf"

  # rc up in non-TTY context — ignore the attach exit code but verify the cage
  # is running afterwards.
  #
  # rc up's own stdout+stderr is redirected to a log file, NOT left to leak
  # into this function's return value: _spin_up_cage's caller captures its
  # stdout via `$(...)` to get the cage name, and `rc up` (human mode)
  # prints many diagnostic lines (init log, warnings, etc.) — leaving those
  # unredirected corrupts the captured name into a multi-line blob (a
  # pre-existing bug, predates this msb port; caught while verifying the
  # port here since it blocks RE1-RE3 from ever reaching a real cage).
  local up_log
  up_log=$(mktemp)
  # The per-cage HOME / XDG override existed only to isolate the fixture
  # manifest, and goes with it -- and so does the MSB_HOME workaround, which
  # existed only to undo that override. The allowed-roots variable goes too: ADR-031 D2
  # deleted the allowed-roots guard. What the cage mounts is in --conf now.
  RC_CAGE_CONF="$conf" "${RC}" up "${ws}" </dev/null >"$up_log" 2>&1 || true

  # Resolve the ACTUAL cage name by workspace/source_path (canonical port
  # idiom, /tmp/msb-port-canonical.md) rather than trusting $cage_name:
  # container_name() derives the real name from the last two path components
  # of $ws (the mktemp dir + "$cage_name"). Reading it back matches whatever
  # `rc up` actually created, so cleanup destroys the right cage.
  local ws_full_real
  ws_full_real=$(realpath "$ws" 2>/dev/null) || ws_full_real="$ws"
  local real_cage_name
  real_cage_name=$(cage_name_for_source "$ws_full_real")
  if [[ -z "$real_cage_name" ]]; then
    echo "_spin_up_cage(${suffix}): could not resolve cage by source_path=${ws_full_real}; rc up output:" >&2
    cat "$up_log" >&2
    real_cage_name="$(basename "$ws_base")-${cage_name}"  # fallback: makes the readiness-poll fail loudly below
  fi
  if [[ -n "${RC_MOUNTMODE_KEEP_LOG:-}" ]]; then
    echo "_spin_up_cage(${suffix}): rc up log at ${up_log}" >&2
  else
    rm -f "$up_log"
  fi

  # NOTE: scratch_cage_register is NOT called here. Callers capture this
  # function's stdout via `$(...)` (e.g. `_re1_cage=$(_spin_up_cage ...)`),
  # which forks a subshell — a registration in this scope would arm the trap
  # and fill the array in that subshell only (a real leak with an earlier
  # array, rip-cage-neu7.12). Callers MUST register the name themselves, in the
  # parent shell, BEFORE calling this function: a kill during rc up would
  # otherwise strand the cage (rip-cage-b8kd.73).
  echo "$real_cage_name"
}

# ---------------------------------------------------------------------------
# RE1 — ro mount: agent write inside cage returns EROFS
#
# An asset declared mode: ro is mounted read-only. A write attempt by the agent
# (non-root) user must fail with "Read-only file system" (EROFS), NOT succeed.
# ---------------------------------------------------------------------------
echo "--- RE1: ro mount — write attempt by agent → EROFS ---"

_re1_tmpdir=$(_host_scratch_mktemp_d re1)
_re1_ro_dir="${_re1_tmpdir}/ro-asset"
mkdir -p "$_re1_ro_dir"
echo "ro-sentinel" > "${_re1_ro_dir}/sentinel.txt"
# Writable by anyone on the host, so only the mount mode can refuse the write.
chmod 777 "$_re1_ro_dir"
# RESOLVE the asset dir before it becomes a mount source. msb does not follow a
# host-side symlink in a bind source, and on macOS $TMPDIR lives under /var,
# itself a symlink to /private/var -- an unresolved path boots to
# "mount ...: Not a directory (os error 20)" (same trap _cage-conf-lib.sh
# documents for the workspace line).
_re1_ro_dir=$(cd "$_re1_ro_dir" && pwd -P)

# One extra mount, read-only. The :ro suffix IS the subject of this case.
_re1_mounts=$(printf '  - "%s:/home/agent/ro-asset:ro"' "$_re1_ro_dir")

_re1_cage=$(container_name "${_re1_tmpdir}/rc-mount-mode-e2e-re1")
scratch_cage_register "$_re1_cage"  # parent shell, before the call — see _spin_up_cage's note above
_re1_cage=$(_spin_up_cage "re1" "$_re1_mounts" "$_re1_tmpdir")

# Wait briefly for the container to start
_re1_ready=0
for _i in 1 2 3 4 5; do
  _re1_state=$(msb inspect "$_re1_cage" --format json 2>/dev/null | jq -r '.status // empty')
  if [[ "$_re1_state" == "Running" ]]; then
    _re1_ready=1
    break
  fi
  sleep 2
done

if [[ "$_re1_ready" -eq 0 ]]; then
  fail "RE1 cage '${_re1_cage}' is not running — cannot probe ro write"
else
  # Probe: attempt to write a file to the ro-mounted path as the agent user.
  # The write must fail, and say why: any other failure proves nothing about :ro.
  _re1_write_rc=0
  _re1_write_out=$(msb exec "$_re1_cage" -- \
    sh -c "echo hostile > /home/agent/ro-asset/hostile.txt" 2>&1) || _re1_write_rc=$?

  if [[ "$_re1_write_rc" -ne 0 ]] && grep -qi 'Read-only file system' <<<"$_re1_write_out"; then
    pass "RE1 ro mount: write attempt by agent FAILS (exit=${_re1_write_rc}) with 'Read-only file system'"
  elif [[ "$_re1_write_rc" -ne 0 ]]; then
    fail "RE1 ro mount: write failed (exit=${_re1_write_rc}) but not with 'Read-only file system'. out='${_re1_write_out}'"
  else
    fail "RE1 ro mount: write attempt SUCCEEDED (exit=0) — ro mount did NOT enforce read-only. out='${_re1_write_out}'"
  fi

  # Verify the sentinel is still readable (positive: the mount is working, not just absent).
  _re1_read_rc=0
  _re1_read_out=$(msb exec "$_re1_cage" -- \
    cat /home/agent/ro-asset/sentinel.txt 2>&1) || _re1_read_rc=$?
  if [[ "$_re1_read_rc" -eq 0 ]] && grep -q "ro-sentinel" <<<"$_re1_read_out"; then
    pass "RE1 ro mount: sentinel file readable inside cage (mount is active, not just absent)"
  else
    fail "RE1 ro mount: sentinel not readable — mount may not be applied (exit=${_re1_read_rc} out='${_re1_read_out}')"
  fi
fi
rm -rf "$_re1_tmpdir"

# ---------------------------------------------------------------------------
# RE2 — rw mount: agent write inside cage writes through to the host
#
# An asset declared mode: rw is mounted read-write. A file written inside the
# cage by the agent user must appear on the HOST filesystem.
# ---------------------------------------------------------------------------
echo ""
echo "--- RE2: rw mount — agent write propagates to host filesystem ---"

_re2_tmpdir=$(_host_scratch_mktemp_d re2)
_re2_rw_dir="${_re2_tmpdir}/rw-asset"
mkdir -p "$_re2_rw_dir"
# Make agent-writable (the host dir must be writable by the agent uid=1000)
chmod 777 "$_re2_rw_dir"
# RESOLVE the asset dir before it becomes a mount source. msb does not follow a
# host-side symlink in a bind source, and on macOS $TMPDIR lives under /var,
# itself a symlink to /private/var -- an unresolved path boots to
# "mount ...: Not a directory (os error 20)" (same trap _cage-conf-lib.sh
# documents for the workspace line).
_re2_rw_dir=$(cd "$_re2_rw_dir" && pwd -P)

# One extra mount, read-WRITE: no :ro suffix. RE2's whole subject is that the
# write lands on the host, so the absence of the suffix is the fixture.
_re2_mounts=$(printf '  - "%s:/home/agent/rw-asset"' "$_re2_rw_dir")

_re2_cage=$(container_name "${_re2_tmpdir}/rc-mount-mode-e2e-re2")
scratch_cage_register "$_re2_cage"  # parent shell, before the call — see _spin_up_cage's note above
_re2_cage=$(_spin_up_cage "re2" "$_re2_mounts" "$_re2_tmpdir")

# Wait for container
_re2_ready=0
for _i in 1 2 3 4 5; do
  _re2_state=$(msb inspect "$_re2_cage" --format json 2>/dev/null | jq -r '.status // empty')
  if [[ "$_re2_state" == "Running" ]]; then
    _re2_ready=1
    break
  fi
  sleep 2
done

if [[ "$_re2_ready" -eq 0 ]]; then
  fail "RE2 cage '${_re2_cage}' is not running — cannot probe rw write-through"
else
  # Write a file inside the cage as the agent user.
  _re2_sentinel_content="rw-write-through-proof-$$"
  _re2_write_rc=0
  _re2_write_out=$(msb exec "$_re2_cage" -- \
    sh -c "echo '${_re2_sentinel_content}' > /home/agent/rw-asset/written-by-agent.txt 2>&1") || _re2_write_rc=$?

  if [[ "$_re2_write_rc" -ne 0 ]]; then
    fail "RE2 rw mount: write inside cage FAILED (exit=${_re2_write_rc}) — rw mount not working. out='${_re2_write_out}'"
  else
    # EFFECT: verify the file now EXISTS on the HOST filesystem.
    _re2_host_file="${_re2_rw_dir}/written-by-agent.txt"
    if [[ -f "$_re2_host_file" ]] && grep -q "$_re2_sentinel_content" "$_re2_host_file"; then
      pass "RE2 rw mount: in-cage write PROPAGATED to host at '${_re2_host_file}' (write-through verified)"
    elif [[ -f "$_re2_host_file" ]]; then
      fail "RE2 rw mount: file exists on host but content unexpected: '$(cat "$_re2_host_file")'"
    else
      fail "RE2 rw mount: file '${_re2_host_file}' NOT on host after in-cage write — write-through failed"
    fi
  fi
fi
rm -rf "$_re2_tmpdir"

# ---------------------------------------------------------------------------
# RE3 — Mixed: ro guard + rw skill on SEPARATE load paths, both holding
#
# A single cage runs an ro guard mount (dest: /home/agent/ro-guard) and an rw
# skill mount (dest: /home/agent/rw-skill) on SEPARATE paths. Both behaviors
# hold simultaneously:
#   (a) ro guard: write → EROFS
#   (b) rw skill: write → writes through to host
# ---------------------------------------------------------------------------
echo ""
echo "--- RE3: mixed cage — ro guard and rw skill simultaneously on separate paths ---"

_re3_tmpdir=$(_host_scratch_mktemp_d re3)
_re3_ro_dir="${_re3_tmpdir}/guard-asset"
_re3_rw_dir="${_re3_tmpdir}/skill-asset"
mkdir -p "$_re3_ro_dir" "$_re3_rw_dir"
echo "guard-sentinel" > "${_re3_ro_dir}/guard.txt"
# Both writable by anyone on the host, so only the mount mode can refuse a write.
chmod 777 "$_re3_ro_dir" "$_re3_rw_dir"
# RESOLVE the asset dir before it becomes a mount source. msb does not follow a
# host-side symlink in a bind source, and on macOS $TMPDIR lives under /var,
# itself a symlink to /private/var -- an unresolved path boots to
# "mount ...: Not a directory (os error 20)" (same trap _cage-conf-lib.sh
# documents for the workspace line).
_re3_ro_dir=$(cd "$_re3_ro_dir" && pwd -P)
_re3_rw_dir=$(cd "$_re3_rw_dir" && pwd -P)

# TWO extra mounts on separate paths, one read-only and one read-write, in ONE
# cage. That simultaneity is RE3's subject: either mode alone is RE1 or RE2.
_re3_mounts=$(printf '  - "%s:/home/agent/ro-guard:ro"\n  - "%s:/home/agent/rw-skill"' \
  "$_re3_ro_dir" "$_re3_rw_dir")

_re3_cage=$(container_name "${_re3_tmpdir}/rc-mount-mode-e2e-re3")
scratch_cage_register "$_re3_cage"  # parent shell, before the call — see _spin_up_cage's note above
_re3_cage=$(_spin_up_cage "re3" "$_re3_mounts" "$_re3_tmpdir")

# Wait for container
_re3_ready=0
for _i in 1 2 3 4 5; do
  _re3_state=$(msb inspect "$_re3_cage" --format json 2>/dev/null | jq -r '.status // empty')
  if [[ "$_re3_state" == "Running" ]]; then
    _re3_ready=1
    break
  fi
  sleep 2
done

if [[ "$_re3_ready" -eq 0 ]]; then
  fail "RE3 cage '${_re3_cage}' is not running — cannot probe mixed mode"
else
  # (a) ro guard: write must FAIL
  _re3_guard_write_rc=0
  _re3_guard_write_out=$(msb exec "$_re3_cage" -- \
    sh -c "echo hostile > /home/agent/ro-guard/hostile.txt" 2>&1) || _re3_guard_write_rc=$?
  if [[ "$_re3_guard_write_rc" -ne 0 ]] && grep -qi 'Read-only file system' <<<"$_re3_guard_write_out"; then
    pass "RE3(a) ro guard: write attempt FAILS (exit=${_re3_guard_write_rc}) with 'Read-only file system'"
  elif [[ "$_re3_guard_write_rc" -ne 0 ]]; then
    fail "RE3(a) ro guard: write failed (exit=${_re3_guard_write_rc}) but not with 'Read-only file system'. out='${_re3_guard_write_out}'"
  else
    fail "RE3(a) ro guard: write SUCCEEDED — ro mount did NOT enforce read-only on guard path"
  fi

  # (b) rw skill: write must SUCCEED and propagate to host
  _re3_sentinel="re3-rw-proof-$$"
  _re3_skill_write_rc=0
  msb exec "$_re3_cage" -- \
    sh -c "echo '${_re3_sentinel}' > /home/agent/rw-skill/agent-edit.txt 2>&1" || _re3_skill_write_rc=$?
  if [[ "$_re3_skill_write_rc" -ne 0 ]]; then
    fail "RE3(b) rw skill: write inside cage FAILED (exit=${_re3_skill_write_rc})"
  else
    _re3_host_file="${_re3_rw_dir}/agent-edit.txt"
    if [[ -f "$_re3_host_file" ]] && grep -q "$_re3_sentinel" "$_re3_host_file"; then
      pass "RE3(b) rw skill: in-cage write PROPAGATED to host — write-through holds"
    else
      fail "RE3(b) rw skill: file NOT on host after in-cage write — write-through failed"
    fi
  fi

  # Positive control: ro guard sentinel is still readable (mount is active)
  _re3_read_rc=0
  _re3_read_out=$(msb exec "$_re3_cage" -- \
    cat /home/agent/ro-guard/guard.txt 2>&1) || _re3_read_rc=$?
  if [[ "$_re3_read_rc" -eq 0 ]] && grep -q "guard-sentinel" <<<"$_re3_read_out"; then
    pass "RE3(c) ro guard: sentinel readable inside cage (mount active, not just absent)"
  else
    fail "RE3(c) ro guard: sentinel not readable (exit=${_re3_read_rc} out='${_re3_read_out}')"
  fi
fi
rm -rf "$_re3_tmpdir"

echo ""
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All RC_E2E tests passed."
  exit 0
else
  echo "${FAILURES} test(s) failed."
  exit 1
fi

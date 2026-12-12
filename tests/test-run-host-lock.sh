#!/usr/bin/env bash
# Probe for tests/run-host.sh's host-level suite lock (rip-cage-1as6.16, human
# ruling 2026-11-30, Q4 option A): a full run holds the lock exclusive, a
# --host-only run holds it shared, a refused run names the live holder and
# exits 3; --list takes no lock; tests/run-one.sh refuses the driver itself.
#
# MANUAL-ONLY PROBE -- marker: manual-only-probe(run-host.sh)
#
# Run BY HAND, wired into no automated path (not run-host.sh's run_test list,
# not make test, not CI), for the reason the rip-cage-t0j0 ruling gives:
# run-host.sh must never be invoked by a file run-host.sh itself runs -- and a
# nested run under the outer run's exclusive lock would be refused anyway.
# See the manual-only probes row in .claude/verification.md.
#
#     bash tests/test-run-host-lock.sh
#
# Every driver run here uses fake docker/msb PATH shims, a private lock path
# (RC_RUN_HOST_LOCK), and an --only glob matching no registered test file, so
# zero real test bodies run. The "other run" holding the lock is a background
# flock holder that writes a holder line in the driver's own format.
#
# Coverage:
#   K1  exclusive holder + full run       -> exit 3, stderr names the holder pid
#   K2  exclusive holder + --host-only    -> exit 3
#   K3  shared holder    + --host-only    -> runs (exit 0)
#   K4  shared holder    + full run       -> exit 3
#   K5  no holder        + full run       -> exit 0, lock file names this run
#   K6  exclusive holder + --list         -> exit 0 (no lock taken)
#   K7  bash tests/run-one.sh tests/run-host.sh -> exit 2, refusal names the driver
#   K8  a test body that leaves a detached daemon behind (as a leaked msb VM
#       does) -> after the driver exits the daemon is alive but holds no fd on
#       the lock, and a fresh exclusive flock succeeds (rip-cage-uljh)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_HOST="${SCRIPT_DIR}/run-host.sh"
RUN_ONE="${SCRIPT_DIR}/run-one.sh"
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

if ! command -v flock >/dev/null 2>&1; then
  echo "SKIP: flock not installed; run-host.sh runs unlocked on this host"
  exit 0
fi

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/rc-rh-lock-XXXXXX")"
LOCK="${WORKDIR}/run-host.lock"
HOLDER_PID=""
K8_DAEMON_PID=""
_stop_holder() {
  if [[ -n "$HOLDER_PID" ]]; then kill "$HOLDER_PID" 2>/dev/null; wait "$HOLDER_PID" 2>/dev/null; fi
  HOLDER_PID=""
}
trap '_stop_holder; [[ -n "$K8_DAEMON_PID" ]] && kill "$K8_DAEMON_PID" 2>/dev/null; rm -rf "$WORKDIR"' EXIT

MOCK_BIN="${WORKDIR}/bin"
mkdir -p "$MOCK_BIN"
cat > "${MOCK_BIN}/docker" <<'FAKEEOF'
#!/usr/bin/env bash
if [[ "${1:-}" == image && "${2:-}" == inspect ]]; then echo "sha256:aaaaaaaaaaaa"; fi
exit 0
FAKEEOF
cat > "${MOCK_BIN}/msb" <<'FAKEEOF'
#!/usr/bin/env bash
case "${1:-}" in list) echo "[]" ;; inspect) echo '{}' ;; esac
exit 0
FAKEEOF
chmod +x "${MOCK_BIN}/docker" "${MOCK_BIN}/msb"

# _hold -x|-s -- start a background holder of $LOCK; returns once it holds it.
_hold() {
  local flag="$1" ready="${WORKDIR}/ready"
  rm -f "$ready"
  bash -c 'exec 9>>"$1"; flock '"$flag"' 9; echo "$$ holder-probe started=now" >> "$1"; : > "$2"; exec sleep 60' _ "$LOCK" "$ready" &
  HOLDER_PID=$!
  for _ in $(seq 1 50); do [[ -f "$ready" ]] && return 0; sleep 0.1; done
  echo "FATAL: background holder never acquired $LOCK" >&2
  exit 1
}

# _drive ARGS... -- run the driver against the private lock; sets OUT and RC.
_drive() {
  RC=0
  OUT=$(PATH="${MOCK_BIN}:${PATH}" RC_RUN_HOST_LOCK="$LOCK" \
    bash "$RUN_HOST" "$@" --only '__rip_cage_1as6_16_no_such_test_file__' 2>&1 </dev/null) || RC=$?
}

# K1
_hold -x
_drive
if [[ "$RC" -eq 3 && "$OUT" == *"holder: pid ${HOLDER_PID} "* ]]; then
  pass "K1: full run refused under an exclusive holder (exit 3, names pid ${HOLDER_PID})"
else
  fail "K1: full run under an exclusive holder" "rc=${RC}; out tail: $(printf '%s' "$OUT" | tail -3)"
fi

# K2
_drive --host-only
if [[ "$RC" -eq 3 ]]; then pass "K2: --host-only refused under an exclusive holder (exit 3)"
else fail "K2: --host-only under an exclusive holder" "rc=${RC}"; fi

# K6
RC=0
OUT=$(PATH="${MOCK_BIN}:${PATH}" RC_RUN_HOST_LOCK="$LOCK" bash "$RUN_HOST" --list 2>&1 </dev/null) || RC=$?
if [[ "$RC" -eq 0 ]]; then pass "K6: --list runs under an exclusive holder (no lock taken)"
else fail "K6: --list under an exclusive holder" "rc=${RC}"; fi
_stop_holder

# K3
_hold -s
_drive --host-only
if [[ "$RC" -eq 0 ]]; then pass "K3: --host-only runs beside a shared holder (exit 0)"
else fail "K3: --host-only beside a shared holder" "rc=${RC}; out tail: $(printf '%s' "$OUT" | tail -3)"; fi

# K4
_drive
if [[ "$RC" -eq 3 ]]; then pass "K4: full run refused beside a shared holder (exit 3)"
else fail "K4: full run beside a shared holder" "rc=${RC}"; fi
_stop_holder

# K5
_drive
if [[ "$RC" -eq 0 ]] && grep -q ' full started=' "$LOCK"; then
  pass "K5: full run with no holder runs (exit 0) and records itself in the lock file"
else
  fail "K5: full run with no holder" "rc=${RC}; lock: $(cat "$LOCK" 2>/dev/null)"
fi

# K7
RC=0
OUT=$(bash "$RUN_ONE" "$RUN_HOST" 2>&1 </dev/null) || RC=$?
if [[ "$RC" -eq 2 && "$OUT" == *"not the suite driver"* ]]; then
  pass "K7: run-one.sh refuses tests/run-host.sh (exit 2)"
else
  fail "K7: run-one.sh given tests/run-host.sh" "rc=${RC}; out: ${OUT}"
fi

# K8 (rip-cage-uljh): a scratch copy of the driver whose only registered-name
# fixture leaves a detached daemon behind. The driver's own SCRIPT_DIR is the
# scratch dir, so its libs are symlinked in beside it; the fixture replaces
# test-rh-expected-skip-fixture.sh (an --only-selectable host-only name).
DRV="${WORKDIR}/drv"
mkdir -p "${DRV}/tests"
cp "$RUN_HOST" "${DRV}/tests/run-host.sh"
for _lib in "${SCRIPT_DIR}"/_*.sh; do ln -s "$_lib" "${DRV}/tests/$(basename "$_lib")"; done
ln -s "${SCRIPT_DIR}/../cli" "${DRV}/cli"
cat > "${DRV}/tests/test-rh-expected-skip-fixture.sh" <<'FIXEOF'
#!/usr/bin/env bash
# Stand-in for a leaked msb VM: detached, outlives the test body, keeps
# every fd it inherited except stdio.
setsid sleep 60 </dev/null >/dev/null 2>&1 &
echo "$!" > "$K8_PID_FILE"
echo "SKIP: K8 daemon fixture"
FIXEOF
RC=0
OUT=$(PATH="${MOCK_BIN}:${PATH}" RC_RUN_HOST_LOCK="$LOCK" K8_PID_FILE="${WORKDIR}/k8.pid" \
  bash "${DRV}/tests/run-host.sh" --host-only --only 'test-rh-expected-skip-fixture.sh' 2>&1 </dev/null) || RC=$?
K8_DAEMON_PID="$(cat "${WORKDIR}/k8.pid" 2>/dev/null || true)"
_k8_lock_fds=""
if [[ -n "$K8_DAEMON_PID" && -d "/proc/${K8_DAEMON_PID}/fd" ]]; then
  _k8_lock_fds="$(find "/proc/${K8_DAEMON_PID}/fd" -lname "$LOCK" 2>/dev/null || true)"
fi
_k8_free=no
flock -n -x "$LOCK" true && _k8_free=yes
if [[ -n "$K8_DAEMON_PID" ]] && kill -0 "$K8_DAEMON_PID" 2>/dev/null && [[ -z "$_k8_lock_fds" && "$_k8_free" == yes ]]; then
  pass "K8: a daemon left by a test body holds no lock fd; the lock is free after the driver exits"
else
  fail "K8: daemon left by a test body" "rc=${RC}; daemon=${K8_DAEMON_PID:-none}; lock fds=${_k8_lock_fds:-none}; lock free=${_k8_free}; out tail: $(printf '%s' "$OUT" | tail -3)"
fi

echo ""
if [[ "$FAILURES" -gt 0 ]]; then
  echo "=== test-run-host-lock.sh: ${FAILURES}/${TOTAL} failure(s) ==="
  exit 1
fi
echo "=== test-run-host-lock.sh: all ${TOTAL} checks passed ==="

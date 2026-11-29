#!/usr/bin/env bash
# MANUAL-ONLY PROBE -- marker: manual-only-probe(run-host.sh) -- its subject is the run-host.sh driver itself, which the t0j0 rule keeps out of every runner (guard (j), test-rc-decomposition-structure.sh); run by hand with 'bash tests/test-run-host-daemon-wedge.sh' (rip-cage-p0hd).
set -uo pipefail

# rip-cage-p0hd — tests/run-host.sh must fail fast, not hang, when the msb or
# docker daemon is wedged (socket present, never answers). Sibling of
# tests/test-docker-daemon-hang.sh, which covers the same shape for `rc`.
#
# Two pre-test sites are covered:
#   1. _warn_leftover_scratch_cages — `msb list` + per-sandbox `msb inspect`.
#   2. the ledger-header stamp — `docker image inspect` (ledger configured).
#
# Strategy: a fake msb / docker on PATH that sleeps on exactly the call under
# test and answers everything else at once. run-host.sh runs with an --only
# that matches no test, so only the pre-test block executes. The per-call
# bound is lowered via RH_DAEMON_TIMEOUT so each case takes ~1s; an outer
# bound (OUTER secs) turns a regression into a FAIL instead of a hung suite.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RUN_HOST="${SCRIPT_DIR}/run-host.sh"
OUTER=15
FAILURES=0

# shellcheck source=cli/lib/docker.sh
source "${REPO_ROOT}/cli/lib/docker.sh"   # _run_with_timeout

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 — got: ${2:-}"; FAILURES=$((FAILURES + 1)); }

WORK=$(mktemp -d)
cleanup() {
  rm -rf "$WORK"
  pkill -P $$ 2>/dev/null || true
}
trap cleanup EXIT

# _fake <dir> <name> <hang-pattern> — a fake CLI that sleeps when its argv
# (joined by spaces) matches the extended regex, and otherwise prints nothing
# and exits 0 (an empty, healthy daemon).
_fake() {
  mkdir -p "$1"
  cat > "$1/$2" <<EOF
#!/usr/bin/env bash
pat='$3'
if [[ "\$*" =~ \$pat ]]; then exec sleep 60; fi
case "\$*" in
  "list --format json") echo '[{"name":"rc-fake-one"}]' ;;
esac
exit 0
EOF
  chmod +x "$1/$2"
}

# _run_case <bin-dir> <out-prefix> [extra run-host args...] — run the
# pre-test block under the outer bound. Sets CASE_RC, CASE_SECS.
_run_case() {
  local bin=$1 out=$2; shift 2
  local t0=$SECONDS
  CASE_RC=0
  _run_with_timeout "$OUTER" env \
    -u RC_TEST_STAMP_IMAGE_DIGEST -u RC_TEST_STAMP_MSB_IMAGE_DIGEST \
    PATH="${bin}:${PATH}" RH_DAEMON_TIMEOUT=1 RC_MSB_PREFLIGHT_TIMEOUT=1 \
    RC_TEST_CAGE_REGISTRY="${CASE_REG:-${WORK}/no-registry}" \
    bash "$RUN_HOST" --only zz-no-such-test.sh "$@" \
      >"${out}.stdout" 2>"${out}.stderr" || CASE_RC=$?
  CASE_SECS=$(( SECONDS - t0 ))
}

# --- Case 1: wedged msb hangs the leftover-scratch-cage detector -------------
# Hangs on `msb list` and on the per-sandbox `msb inspect <name>`; `msb image
# ...` (other pre-test callers) answer at once so only site 1 is exercised.
_fake "$WORK/msb-list" msb '^list'
_fake "$WORK/msb-list" docker '^__never__'
_run_case "$WORK/msb-list" "$WORK/c1"
if [[ "$CASE_RC" -eq 124 ]]; then
  fail "wedged msb list: run-host.sh finished within ${OUTER}s" "hung (outer timeout)"
elif [[ "$CASE_RC" -ne 0 ]]; then
  fail "wedged msb list: run-host.sh exits 0" "rc=$CASE_RC $(tail -3 "$WORK/c1.stderr")"
else
  pass "wedged msb list: run-host.sh finished in ${CASE_SECS}s (bound ${OUTER}s)"
fi
if grep -q 'msb did not answer within 1s' "$WORK/c1.stderr"; then
  pass "wedged msb list: clear message on stderr"
else
  fail "wedged msb list: clear message on stderr" "$(cat "$WORK/c1.stderr")"
fi

# Same site, inner call: `msb list` answers, `msb inspect <name>` hangs.
_fake "$WORK/msb-inspect" msb '^inspect'
_fake "$WORK/msb-inspect" docker '^__never__'
_run_case "$WORK/msb-inspect" "$WORK/c1b"
if [[ "$CASE_RC" -eq 0 ]] && grep -q 'msb did not answer within 1s' "$WORK/c1b.stderr"; then
  pass "wedged msb inspect: run-host.sh finished in ${CASE_SECS}s with a clear message"
else
  fail "wedged msb inspect: finishes with a clear message" "rc=$CASE_RC $(cat "$WORK/c1b.stderr")"
fi

# --- Case 2: wedged docker hangs the ledger-header stamp ---------------------
_fake "$WORK/docker" msb '^__never__'
_fake "$WORK/docker" docker '^image inspect'
LEDGER="$WORK/ledger"
_run_case "$WORK/docker" "$WORK/c2" --ledger "$LEDGER"
if [[ "$CASE_RC" -eq 124 ]]; then
  fail "wedged docker: run-host.sh --ledger finished within ${OUTER}s" "hung (outer timeout)"
elif [[ "$CASE_RC" -ne 0 ]]; then
  fail "wedged docker: run-host.sh --ledger exits 0" "rc=$CASE_RC $(tail -3 "$WORK/c2.stderr")"
else
  pass "wedged docker: run-host.sh --ledger finished in ${CASE_SECS}s (bound ${OUTER}s)"
fi
if grep -q 'docker did not answer within 1s' "$WORK/c2.stderr"; then
  pass "wedged docker: clear message on stderr"
else
  fail "wedged docker: clear message on stderr" "$(cat "$WORK/c2.stderr")"
fi
if grep -q '^#RUN .*image_digest=unavailable' "$LEDGER" 2>/dev/null; then
  pass "wedged docker: ledger header still written, digest 'unavailable'"
else
  fail "wedged docker: ledger header written with image_digest=unavailable" "$(cat "$LEDGER" 2>/dev/null)"
fi

# --- Case 4: end to end — every msb call hangs ------------------------------
# All pre-test msb callers: the stranded-cage registry sweep (`msb inspect
# <name>`, reached because the registry names one cage), the leftover-cage
# detector, the leftover-image report (`msb image ls`) and the ledger
# header's msb digest (`msb image inspect`). The whole run must still finish,
# and the registry line must survive: "msb did not answer" is not "gone".
_fake "$WORK/msb-all" msb '.'
_fake "$WORK/msb-all" docker '^__never__'
CASE_REG="$WORK/registry"
echo "rc-t-p0hdwedge" > "$CASE_REG"
_run_case "$WORK/msb-all" "$WORK/c4" --ledger "$WORK/ledger4"
if [[ "$CASE_RC" -eq 124 ]]; then
  fail "wedged msb end to end: run-host.sh finished within ${OUTER}s" "hung (outer timeout)"
elif [[ "$CASE_RC" -ne 0 ]]; then
  fail "wedged msb end to end: run-host.sh exits 0" "rc=$CASE_RC $(tail -3 "$WORK/c4.stderr")"
else
  pass "wedged msb end to end: run-host.sh finished in ${CASE_SECS}s (bound ${OUTER}s)"
fi
if grep -qx 'rc-t-p0hdwedge' "$CASE_REG"; then
  pass "wedged msb end to end: registry line kept"
else
  fail "wedged msb end to end: registry line kept" "$(cat "$CASE_REG")"
fi
unset CASE_REG

# --- Case 3: healthy fakes — no wedge message --------------------------------
_fake "$WORK/healthy" msb '^__never__'
_fake "$WORK/healthy" docker '^__never__'
_run_case "$WORK/healthy" "$WORK/c3" --ledger "$WORK/ledger3"
if [[ "$CASE_RC" -eq 0 ]] && ! grep -q 'did not answer within' "$WORK/c3.stderr"; then
  pass "healthy daemons: run-host.sh exits 0 with no wedge message"
else
  fail "healthy daemons: exits 0, no wedge message" "rc=$CASE_RC $(cat "$WORK/c3.stderr")"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then
  echo "ALL PASS"
  exit 0
fi
echo "$FAILURES FAILURE(S)"
exit 1

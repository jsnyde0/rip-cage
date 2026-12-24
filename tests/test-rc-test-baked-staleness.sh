#!/usr/bin/env bash
# tests/test-rc-test-baked-staleness.sh -- rip-cage-1as6.11: `rc test <cage>`
# runs the suites baked into the image (/usr/local/lib/rip-cage/<suite>), not
# the checkout's copies. When rc runs from a checkout that has tests/, it must
# print one WARN line per suite whose baked sha256 differs from the checkout's
# file, before the run, and leave the exit status alone. An installed rc with no
# tests/ beside it prints nothing.
#
# HOST_ONLY: drives the REAL rc against a PATH-stubbed msb. The stub answers
# `cat /usr/local/lib/rip-cage/<suite>` with the checkout file's real
# contents (so every hash matches), except the suite named in RTC_STALE_SUITE,
# which gets a different one-line body. Each suite prints one PASS line and exits 0.
#
# Coverage:
#   S1 every baked hash matches -> no WARN line, exit 0.
#   S2 test-safety-stack.sh differs -> exactly one WARN line, naming that suite
#      and 'rc build'; exit 0 (unchanged from S1).
#   S3 rc copied with cage/ but without tests/ beside it, the floor probe's
#      hash differing -> no WARN line.
#
# Positive control: delete the _test_warn_stale_suites call in cli/test.sh and
# S2 fails.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

echo "=== test-rc-test-baked-staleness.sh ==="
echo ""

RBS_TMP=$(mktemp -d "${TMPDIR:-/tmp}/rc-rbs.XXXXXX")
trap 'rm -rf "$RBS_TMP"' EXIT

CAGE_NAME="rbs-stub-cage"
WS_SOURCE_PATH="${RBS_TMP}/ws"
XDG_HOME="${RBS_TMP}/xdg-config"
STUB_DIR="${RBS_TMP}/stub"
mkdir -p "$WS_SOURCE_PATH" "$XDG_HOME" "$STUB_DIR"
export WS_SOURCE_PATH RBS_REPO="$REPO_ROOT"

cat > "${STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" --version"*)
    echo "msb 0.8.5-stub"; exit 0 ;;
  *" inspect "*"--format json"*)
    cat <<JSON
{"status":"Running","config":{"labels":{"rc.source.path":"${WS_SOURCE_PATH}"}}}
JSON
    exit 0 ;;
  *" /usr/bin/cat /usr/local/lib/rip-cage/"*)
    suite="${!#}"; suite="${suite##*/}"
    if [[ "$suite" == "${RTC_STALE_SUITE:-}" ]]; then
      echo "# stale baked copy of ${suite}"
      exit 0
    fi
    case "$suite" in
      floor-probe.sh) src="${RBS_REPO}/cage/floor/floor-probe.sh" ;;
      *)              src="${RBS_REPO}/tests/${suite}" ;;
    esac
    cat "$src"
    exit 0 ;;
  *" /usr/bin/test -x "*)
    exit 0 ;;
  *"/usr/local/lib/rip-cage/"*)
    echo "PASS  [1] stub suite"; exit 0 ;;
  *" /usr/bin/python3 -I -c "*)
    # rip-cage-sk79.5.9: the declared-user live checks print nothing when the
    # image declares no user, as this stub image does.
    exit 0 ;;
  *)
    echo "stub msb: unhandled args: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${STUB_DIR}/msb"

_run() {
  local rc_bin="$1"
  PATH="${STUB_DIR}:$PATH" XDG_CONFIG_HOME="$XDG_HOME" HOME="$RBS_TMP" "$rc_bin" test "$CAGE_NAME"
}

# S1
S1_EXIT=0
S1_OUT=$(RTC_STALE_SUITE="" _run "$RC" 2>&1) || S1_EXIT=$?
if [[ "$S1_EXIT" -eq 0 ]] && ! grep -q '^WARN' <<<"$S1_OUT"; then
  pass "S1 all baked hashes match -> no WARN, exit 0"
else
  fail "S1 all baked hashes match -> no WARN, exit 0" "exit $S1_EXIT; output: $S1_OUT"
fi

# S2
S2_EXIT=0
S2_OUT=$(RTC_STALE_SUITE="test-safety-stack.sh" _run "$RC" 2>&1) || S2_EXIT=$?
S2_WARNS=$(grep -c '^WARN' <<<"$S2_OUT" || true)
if [[ "$S2_WARNS" -eq 1 ]] && grep -q 'test-safety-stack.sh' <<<"$(grep -E '^WARN' <<<"$S2_OUT")" \
   && grep -q "rc build" <<<"$(grep -E '^WARN' <<<"$S2_OUT")"; then
  pass "S2 a differing baked suite -> one WARN line naming it and 'rc build'"
else
  fail "S2 a differing baked suite -> one WARN line naming it and 'rc build'" "WARN lines: $S2_WARNS; output: $S2_OUT"
fi
if [[ "$S2_EXIT" -eq "$S1_EXIT" ]]; then
  pass "S2 exit status unchanged by the warning ($S2_EXIT)"
else
  fail "S2 exit status unchanged by the warning" "S1 exit $S1_EXIT, S2 exit $S2_EXIT"
fi

# S3: an rc with no tests/ beside it.
INSTALLED="${RBS_TMP}/installed"
mkdir -p "$INSTALLED"
cp "$RC" "${INSTALLED}/rc"
cp -R "${REPO_ROOT}/cli" "${INSTALLED}/cli"
[[ -f "${REPO_ROOT}/VERSION" ]] && cp "${REPO_ROOT}/VERSION" "${INSTALLED}/VERSION"
[[ -d "${REPO_ROOT}/share" ]] && cp -R "${REPO_ROOT}/share" "${INSTALLED}/share"
# An install carries cage/ (rc build needs the Dockerfile), so the floor probe's
# source exists beside it: only the no-tests/ rule keeps this case quiet.
cp -R "${REPO_ROOT}/cage" "${INSTALLED}/cage"
S3_EXIT=0
S3_OUT=$(RTC_STALE_SUITE="floor-probe.sh" _run "${INSTALLED}/rc" 2>&1) || S3_EXIT=$?
if [[ "$S3_EXIT" -eq 0 ]] && grep -q '^PASS  \[1\] stub suite' <<<"$S3_OUT" && ! grep -q '^WARN' <<<"$S3_OUT"; then
  pass "S3 rc without tests/ beside it prints no staleness WARN"
else
  fail "S3 rc without tests/ beside it prints no staleness WARN" "exit $S3_EXIT; output: $S3_OUT"
fi

echo ""
echo "=== $((TOTAL - FAILURES))/$TOTAL passed ==="
[[ "$FAILURES" -eq 0 ]]

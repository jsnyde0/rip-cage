#!/usr/bin/env bash
set -uo pipefail

# tests/test-up-port-loopback.sh -- host-tier proof for rip-cage-p4ss.10:
# `rc up --port N` publishes on loopback explicitly (-p 127.0.0.1:N:N), never
# the bare HOST:GUEST form whose bind address is msb's unstated default; no
# --port, no -p token. Fake docker + msb (tests/_fake-runtime-lib.sh).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-port-loopback) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
_FAKE_RT=$(fake_runtime_bin)
trap 'rm -rf "$T" "$_FAKE_RT"' EXIT
export PATH="${_FAKE_RT}:${PATH}"

WS="${T}/proj/ws"
mkdir -p "$WS"
CONF=$(cage_conf_for "$WS")

create_argv() {
  RC_CAGE_CONF="$CONF" "$RC" up --dry-run "$@" "$WS" 2>&1 \
    | grep '^Would run: msb create' | head -1 | tr ' ' '\n'
}

ARGV=$(create_argv --port 18999)
if [[ "$(grep -A1 -x -e '-p' <<<"$ARGV" | tail -1)" == "127.0.0.1:18999:18999" ]]; then
  pass "P1 --port 18999 reaches msb as -p 127.0.0.1:18999:18999"
else
  fail "P1 expected '-p 127.0.0.1:18999:18999', argv port tokens: $(grep -A1 -x -e '-p' <<<"$ARGV" | tr '\n' ' ')"
fi

ARGV=$(create_argv)
if [[ -n "$ARGV" ]] && ! grep -qx -e '-p' <<<"$ARGV"; then
  pass "P2 no --port, no -p token"
else
  fail "P2 argv empty or carries -p without --port"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed."; else echo "${FAILURES} test(s) failed."; exit 1; fi

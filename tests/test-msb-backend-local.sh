#!/usr/bin/env bash
set -uo pipefail

# tests/test-msb-backend-local.sh -- rc refuses, fail closed, unless msb's
# active backend is local (rip-cage-iq8m). msb 0.7.9 added saved backend
# profiles ('msb context use'); rc passes no backend flag, so a remote context
# would take a cage's host mounts, host-tool link and secrets to a backend
# that cannot honour them. `rc up` and `rc doctor --host` read
# `msb context --format json` .kind: local passes; any other kind, a failing
# read, a hung read or garbled output refuses, naming the switch-back command.
# Host-only: rc runs behind the fakes of tests/_fake-runtime-lib.sh, with one
# `msb context` answer appended here, chosen per case by FAKE_MSB_CONTEXT.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

FAKE_BIN=$(fake_runtime_bin)
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/rc-mbl.XXXXXX")
trap 'rm -rf "$FAKE_BIN" "$SCRATCH"' EXIT
mkdir -p "${SCRATCH}/proj" "${SCRATCH}/home/.config"

# `msb context --format json` answer, by FAKE_MSB_CONTEXT at call time:
# local | cloud | fail (exit 3) | garbled | nokind | hang. It goes right after
# the shebang, ahead of the shared fake's default local answer.
{ head -n 1 "${FAKE_BIN}/msb"; cat <<'EOF'; tail -n +2 "${FAKE_BIN}/msb"; } > "${FAKE_BIN}/msb.new"
if [[ "${1:-}" == "context" ]]; then
  case "${FAKE_MSB_CONTEXT:-local}" in
    local)   echo '{"kind":"local","source":"default"}' ;;
    cloud)   echo '{"kind":"cloud","source":"profile"}' ;;
    fail)    echo "error: no such profile" >&2; exit 3 ;;
    garbled) echo 'kind: local' ;;
    nokind)  echo '{"source":"default"}' ;;
    hang)    sleep 30 ;;
  esac
  exit 0
fi
EOF
mv "${FAKE_BIN}/msb.new" "${FAKE_BIN}/msb" && chmod +x "${FAKE_BIN}/msb"

# _rc CONTEXT ARGS... -- rc behind the fakes, scratch HOME and
# XDG_CONFIG_HOME. Sets OUT, ERR, RC_EXIT.
_rc() {
  local _c="$1"; shift
  RC_EXIT=0
  OUT=$(cd "${SCRATCH}/proj" && PATH="${FAKE_BIN}:${PATH}" HOME="${SCRATCH}/home" \
    XDG_CONFIG_HOME="${SCRATCH}/home/.config" FAKE_MSB_CONTEXT="$_c" \
    RC_MSB_PREFLIGHT_TIMEOUT=1 "$RC" "$@" 2>"${SCRATCH}/err") || RC_EXIT=$?
  ERR=$(cat "${SCRATCH}/err")
}

_refusal_ok() {
  [[ "$ERR" == *"remote backends are not supported yet"* ]] \
    && [[ "$ERR" == *"msb context reset"* ]] && [[ "$ERR" == *"msb context use"* ]]
}

# 1. Local passes: rc up reaches cmd_up (its missing-config refusal), no backend message.
_rc local --dry-run up "${SCRATCH}/proj"
if [[ "$ERR" == *"no cage config"* ]] && [[ "$ERR" != *"backend"* ]]; then
  pass "local backend: rc up passes the backend check"
else
  fail "local backend: exit=${RC_EXIT} stderr=${ERR}"
fi

# 2. Remote refuses with the message; a failing, garbled, kind-less or hung read refuses too.
for _c in cloud fail garbled nokind hang; do
  _rc "$_c" --dry-run up "${SCRATCH}/proj"
  if [[ "$RC_EXIT" -ne 0 ]] && _refusal_ok && [[ "$ERR" != *"no cage config"* ]]; then
    pass "context ${_c}: rc up refuses before cmd_up, naming the switch-back command"
  else
    fail "context ${_c}: exit=${RC_EXIT} stderr=${ERR}"
  fi
done
_rc cloud --dry-run up "${SCRATCH}/proj"
if [[ "$ERR" == *"'cloud', not local"* ]]; then
  pass "context cloud: the refusal names the active backend"
else
  fail "context cloud: stderr=${ERR}"
fi

# 3. Same refusal as JSON.
_rc cloud --dry-run --output json up "${SCRATCH}/proj"
if [[ "$RC_EXIT" -ne 0 ]] && [[ "$(printf '%s' "$OUT" | jq -r '.code' 2>/dev/null)" == "MSB_BACKEND_NOT_LOCAL" ]]; then
  pass "context cloud: rc up --output json reports code MSB_BACKEND_NOT_LOCAL"
else
  fail "context cloud json: exit=${RC_EXIT} out=${OUT}"
fi

# 4. rc doctor --host reports the backend and fails on anything but local.
_rc local doctor --host
if [[ "$RC_EXIT" -eq 0 ]] && grep -qE '^msb backend: +OK — local' <<<"$OUT"; then
  pass "local backend: rc doctor --host prints OK local and exits 0"
else
  fail "local doctor: exit=${RC_EXIT} out=${OUT}"
fi
for _c in cloud garbled; do
  _rc "$_c" doctor --host
  if [[ "$RC_EXIT" -ne 0 ]] && grep -qE '^msb backend: +FAIL — rc up refuses: .*msb context reset' <<<"$OUT"; then
    pass "context ${_c}: rc doctor --host prints FAIL with the switch-back command and exits non-zero"
  else
    fail "context ${_c} doctor: exit=${RC_EXIT} out=${OUT}"
  fi
done

# 5. No --local flag rides any msb call (the ruling reads the context instead).
if ! grep -rnE 'msb [^#]*--local' "${REPO_ROOT}/rc" "${REPO_ROOT}/cli" >/dev/null; then
  pass "no msb call in rc or cli/ passes --local"
else
  fail "an msb call passes --local: $(grep -rnE 'msb [^#]*--local' "${REPO_ROOT}/rc" "${REPO_ROOT}/cli")"
fi

echo
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All msb backend-local tests passed."
  exit 0
fi
echo "${FAILURES} msb backend-local test(s) failed."
exit 1

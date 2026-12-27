#!/usr/bin/env bash
set -uo pipefail

# tests/test-msb-version-floor.sh -- rc's msb version floor (rip-cage-mssj,
# raised to 0.7.8 by rip-cage-2a7t, to 0.8.4 by rip-cage-i66t, to 0.8.5 by rip-cage-t4d9). Before 0.8.4
# msb forwards non-HTTP bytes inside an intercepted TLS connection to a
# name-allowed host and runs secret substitution on them
# (superradcompany/microsandbox#2186, fixed by #2192); the shipped template
# runs exactly that shape (strict on, CCTOK bound). Before 0.8.5 a program
# built in the guest onto a shared mount fails exec with EACCES
# (superradcompany/microsandbox#2121, fixed by #2125). So `rc up` refuses an msb below RC_MSB_MIN_VERSION and `rc doctor --host`
# reports the installed version against it. Host-only: every rc call runs
# behind the fake docker + msb of tests/_fake-runtime-lib.sh, whose
# `msb --version` answers FAKE_MSB_VERSION.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

FAKE_BIN=$(fake_runtime_bin)
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/rc-vfl.XXXXXX")
trap 'rm -rf "$FAKE_BIN" "$SCRATCH"' EXIT
mkdir -p "${SCRATCH}/proj" "${SCRATCH}/home/.config"

# _rc VERSION ARGS... -- rc behind the fakes, with a scratch HOME and
# XDG_CONFIG_HOME so no real config or secret is read. Sets OUT, ERR, RC_EXIT.
_rc() {
  local _v="$1"; shift
  RC_EXIT=0
  OUT=$(cd "${SCRATCH}/proj" && PATH="${FAKE_BIN}:${PATH}" HOME="${SCRATCH}/home" \
    XDG_CONFIG_HOME="${SCRATCH}/home/.config" FAKE_MSB_VERSION="$_v" \
    "$RC" "$@" 2>"${SCRATCH}/err") || RC_EXIT=$?
  ERR=$(cat "${SCRATCH}/err")
}

# 1. The floor is one constant.
_n=$(grep -rn 'RC_MSB_MIN_VERSION=' "${REPO_ROOT}/rc" "${REPO_ROOT}/cli" | wc -l | tr -d ' ')
if [[ "$_n" == "1" ]] && grep -q 'RC_MSB_MIN_VERSION="0.8.5"' "${REPO_ROOT}/cli/lib/msb_runtime.sh"; then
  pass "one floor constant, 0.8.5, in cli/lib/msb_runtime.sh"
else
  fail "expected exactly one RC_MSB_MIN_VERSION=\"0.8.5\" assignment, found ${_n}"
fi

# 2. Below the floor: rc up refuses, naming the floor, the upstream issue and the upgrade.
for _v in 0.7.8 0.8.3 0.8.4; do
  _rc "$_v" --dry-run up "${SCRATCH}/proj"
  if [[ "$RC_EXIT" -ne 0 ]] && [[ "$ERR" == *"0.8.5"* ]] && [[ "$ERR" == *"#2186"* ]] && [[ "$ERR" == *"#2121"* ]] && [[ "$ERR" == *"non-HTTP"* ]] && [[ "$ERR" == *"msb update"* ]]; then
    pass "msb ${_v}: rc up exits ${RC_EXIT}, naming floor 0.8.5, #2186, #2121, the non-HTTP forwarding and 'msb update'"
  else
    fail "msb ${_v}: rc up exit=${RC_EXIT} stderr=${ERR}"
  fi
done

# 3. Same refusal as JSON.
_rc 0.8.3 --dry-run --output json up "${SCRATCH}/proj"
if [[ "$RC_EXIT" -ne 0 ]] && [[ "$(printf '%s' "$OUT" | jq -r '.code' 2>/dev/null)" == "MSB_BELOW_FLOOR" ]]; then
  pass "msb 0.8.3: rc up --output json reports code MSB_BELOW_FLOOR"
else
  fail "msb 0.8.3 json: exit=${RC_EXIT} out=${OUT}"
fi

# 4. At or above the floor (numeric compare, not lexical): behaviour
#    unchanged -- rc up reaches cmd_up (its missing-config refusal), no floor
#    message, same exit code as at the floor itself.
_rc 0.8.5 --dry-run up "${SCRATCH}/proj"
_base_exit=$RC_EXIT
for _v in 0.8.5 0.8.10 0.9.0 1.0.0; do
  _rc "$_v" --dry-run up "${SCRATCH}/proj"
  if [[ "$RC_EXIT" -eq "$_base_exit" ]] && [[ "$ERR" == *"no cage config"* ]] && [[ "$ERR" != *"floor"* ]] && [[ "$ERR" != *"#2186"* ]]; then
    pass "msb ${_v}: rc up passes the floor (exit ${RC_EXIT}, no floor message)"
  else
    fail "msb ${_v}: exit=${RC_EXIT} (at-floor exit ${_base_exit}) stderr=${ERR}"
  fi
done

# 4b. A version rc cannot read is refused, quoting what msb printed
#     (rip-cage-rsh9.13). The real 0.8.5 line, `msb 0.8.5`, passes in case 4.
for _v in "nightly" "0.9" ""; do
  _bad_bin="${SCRATCH}/bad-bin"; mkdir -p "$_bad_bin"
  # shellcheck disable=SC2016  # literal text on purpose
  printf '#!/usr/bin/env bash\n[[ "${1:-}" == "--version" ]] && echo "msb %s"\nexit 0\n' "$_v" > "${_bad_bin}/msb"
  chmod +x "${_bad_bin}/msb"
  for _fmt in human json; do
    RC_EXIT=0; _oargs=(); [[ "$_fmt" == json ]] && _oargs=(--output json)
    OUT=$(cd "${SCRATCH}/proj" && PATH="${_bad_bin}:${FAKE_BIN}:${PATH}" HOME="${SCRATCH}/home" XDG_CONFIG_HOME="${SCRATCH}/home/.config" \
      "$RC" --dry-run ${_oargs[@]+"${_oargs[@]}"} up "${SCRATCH}/proj" 2>&1) || RC_EXIT=$?
    if [[ "$RC_EXIT" -ne 0 && "$OUT" == *"printed: 'msb ${_v}"* && "$OUT" == *"0.8.5"* ]] \
       && [[ "$_fmt" == human || "$OUT" == *MSB_VERSION_UNREADABLE* ]]; then
      pass "msb '${_v}' (${_fmt}): rc up refuses, quoting the raw string"
    else
      fail "msb '${_v}' (${_fmt}): exit=${RC_EXIT} out=${OUT}"
    fi
  done
done

# 5. Only rc up checks the floor: rc destroy on an old msb never names it.
_rc 0.8.3 destroy no-such-cage
if [[ "$ERR" != *"floor"* ]]; then
  pass "msb 0.8.3: rc destroy is not gated by the floor"
else
  fail "msb 0.8.3: rc destroy refused on the floor: ${ERR}"
fi

# 6. rc doctor --host shows installed vs floor, and fails below it.
_rc 0.8.3 doctor --host
if [[ "$RC_EXIT" -ne 0 ]] && grep -qE '^msb version: +FAIL — 0\.8\.3 is below the floor 0\.8\.5' <<<"$OUT"; then
  pass "msb 0.8.3: rc doctor --host prints FAIL 0.8.3 vs floor 0.8.5 and exits non-zero"
else
  fail "msb 0.8.3 doctor: exit=${RC_EXIT} out=${OUT}"
fi
_rc 0.8.5 doctor --host
if grep -qE '^msb version: +OK — 0\.8\.5 \(floor 0\.8\.5\)' <<<"$OUT"; then
  pass "msb 0.8.5: rc doctor --host prints OK 0.8.5 (floor 0.8.5)"
else
  fail "msb 0.8.5 doctor: out=${OUT}"
fi
_rc 0.8.3 --output json doctor --host
if [[ "$(printf '%s' "$OUT" | jq -r '.msb_version + " " + .msb_floor' 2>/dev/null)" == "0.8.3 0.8.5" ]]; then
  pass "rc doctor --host --output json carries msb_version and msb_floor"
else
  fail "doctor json: out=${OUT}"
fi

echo
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All msb version floor tests passed."
  exit 0
fi
echo "${FAILURES} msb version floor test(s) failed."
exit 1

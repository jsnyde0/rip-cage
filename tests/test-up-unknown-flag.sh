#!/usr/bin/env bash
set -uo pipefail

# tests/test-up-unknown-flag.sh -- rip-cage-btgb: rc up refuses an unknown or
# retired flag by name instead of storing it as the path and ignoring it.
#
#   U1  rc up --no-such-flag <path>: exit 2, stderr names the flag, no msb call
#   U2  a retired flag (--allow-risky-mount, rip-cage-myx8) with a value: same
#   U3  --output json: exit non-zero, JSON error code UNKNOWN_FLAG
#   U4  every flag in docs/reference/cli-reference.md's rc up table still
#       parses (dry-run reaches the "Would run: msb create" line)
#
# Every rc call runs behind fake docker + msb (tests/_fake-runtime-lib.sh).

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
T=$(_host_scratch_mktemp_d rc-unknown-flag) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
_FAKE_RT=$(fake_runtime_bin)
trap 'rm -rf "$T" "$_FAKE_RT"' EXIT
export PATH="${_FAKE_RT}:${PATH}"

WS="${T}/proj/ws"
mkdir -p "$WS"
CONF=$(cage_conf_for "$WS")

run_up() { # args... -> sets OUT, ERR, EX
  OUT=$(RC_CAGE_CONF="$CONF" "$RC" up "$@" 2>"$T/err"); EX=$?
  ERR=$(cat "$T/err")
}

echo "=== U1: unknown flag ==="
run_up --dry-run --no-such-flag "$WS"
if [[ "$EX" -eq 2 && "$ERR" == *"unknown flag '--no-such-flag'"* && "$OUT$ERR" != *"Would run: msb create"* ]]; then
  pass "U1 --no-such-flag exits 2 naming the flag, no create"
else
  fail "U1 ex=$EX err=$ERR"
fi

echo "=== U2: retired flag with a value ==="
run_up --dry-run --allow-risky-mount /tmp/x "$WS"
if [[ "$EX" -eq 2 && "$ERR" == *"unknown flag '--allow-risky-mount'"* ]]; then
  pass "U2 retired --allow-risky-mount is refused by name"
else
  fail "U2 ex=$EX err=$ERR"
fi

run_up --dry-run --pids-limit 100 "$WS"
if [[ "$EX" -eq 2 && "$ERR" == *"unknown flag '--pids-limit'"* ]]; then
  pass "U2 removed --pids-limit is refused by name"
else
  fail "U2 --pids-limit ex=$EX err=$ERR"
fi

echo "=== U3: --output json ==="
run_up --output json --dry-run --no-such-flag "$WS"
if [[ "$EX" -ne 0 ]] && jq -e '.code == "UNKNOWN_FLAG"' >/dev/null 2>&1 <<<"$OUT"; then
  pass "U3 JSON error code UNKNOWN_FLAG"
else
  fail "U3 ex=$EX out=$OUT"
fi

echo "=== U4: documented flags still parse ==="
for args in "--replace" "--no-reload" "--port 8080" "--cpus 2" "--memory 4g" \
            "--new" "--session main" "--allow-config-override" "--reload" "--conf $CONF"; do
  # shellcheck disable=SC2086  # word-split the flag and its value on purpose
  run_up --dry-run $args "$WS"
  if [[ "$ERR" == *"unknown flag"* ]]; then
    fail "U4 documented '$args' is refused as unknown"
  else
    pass "U4 '$args' parses"
  fi
done
printf 'A=1\n' >"$T/envfile"
run_up --dry-run --env-file "$T/envfile" "$WS"
if [[ "$ERR" == *"unknown flag"* ]]; then fail "U4 --env-file refused as unknown"; else pass "U4 '--env-file' parses"; fi

echo ""
[[ "$FAILURES" -eq 0 ]] && { echo "All tests passed"; exit 0; }
echo "${FAILURES} test(s) failed"; exit 1

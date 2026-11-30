#!/usr/bin/env bash
# The live-cage driver's scratch report distinguishes msb runtime roots from
# test-owned files. No daemon, cage, or credential is needed.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export TMPDIR="$T"
# manual-only-probe(run-host.sh): load only report functions, never invoke the driver.
eval "$(awk '/^RH_LEAKERS=/{on=1} on && /^# Run a test file/{exit} on' "$SCRIPT_DIR/run-host.sh")"
_rh_leak_snapshot
mkdir -p "$T/.tmpAb1234"/{newroot,.msb,proc,sys,dev}
report=$(_rh_leak_report fixture)
[[ -z "$report" ]] || { echo "FAIL: msb-owned root reported as test scratch: $report"; exit 1; }
# A similar name alone must not suppress real test leaks.
mkdir "$T/.tmpCd5678"
touch "$T/owned-file"
report=$(_rh_leak_report fixture)
[[ "$report" == *'left 2 new entries'* ]] || { echo "FAIL: real scratch leaks hidden: $report"; exit 1; }
[[ "$report" == *'.tmpCd5678'* && "$report" == *'owned-file'* ]] || { echo "FAIL: leaked paths not named: $report"; exit 1; }
echo 'PASS: msb runtime roots allowlisted; test-owned scratch still reported by path'

# Exercise the lifecycle test's actual EXIT cleanup with no cage registered.
# Successful runs remove all their scratch; failed checks retain diagnostics.
for outcome in success failed-check failed-exit; do
  mkdir -p "$T/$outcome/tty" "$T/$outcome/logs"
  rc=0
  # Fixture variables are consumed by the dynamically extracted CLEANUP.
  # shellcheck disable=SC2034
  (
    eval "$(awk '/^CLEANUP\(\)/{on=1} on && /^trap CLEANUP EXIT/{exit} on' "$SCRIPT_DIR/test-e2e-lifecycle.sh")"
    CREATED_CAGES=()
    E2E_TMP='' E2E_TMP2='' AUTH_TMP='' DCG_TMP='' MISE_TMP='' GLOBAL_CFG_TMP=''
    TTY_GUARD_TMP="$T/$outcome/tty"
    KEPT_LOGS="$T/$outcome/logs"
    FAIL=0
    [[ "$outcome" != failed-check ]] || FAIL=1
    trap CLEANUP EXIT
    [[ "$outcome" != failed-exit ]]
  ) || rc=$?
  [[ ! -e "$T/$outcome/tty" ]] || { echo "FAIL: $outcome leaked TTY scratch"; exit 1; }
  if [[ "$outcome" == success ]]; then
    [[ ! -e "$T/$outcome/logs" ]] || { echo 'FAIL: success retained logs'; exit 1; }
  else
    [[ -d "$T/$outcome/logs" ]] || { echo "FAIL: $outcome lost diagnostics"; exit 1; }
  fi
  if [[ "$outcome" == failed-exit ]]; then
    [[ "$rc" -ne 0 ]] || { echo 'FAIL: cleanup hid failed exit'; exit 1; }
  fi
done
echo 'PASS: lifecycle cleanup removes owned scratch and preserves failure diagnostics'

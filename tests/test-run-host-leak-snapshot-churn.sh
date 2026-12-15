#!/usr/bin/env bash
# rip-cage-n7kw.12.10: run-host.sh's per-file leak snapshot lists the shared scratch root under
# set -euo pipefail. Another seat's gate deleting entries mid-listing must not abort the caller,
# and a real leak must still be reported by path. No daemon, cage, or credential is needed.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
T=$(mktemp -d)
CHURN_PID=''
export TMPDIR="$T"
# manual-only-probe(run-host.sh): load only report functions, never invoke the driver.
FUNCS="$(awk '/^RH_LEAKERS=/{on=1} on && /^# Run a test file/{exit} on' "$SCRIPT_DIR/run-host.sh")"
[[ "$FUNCS" == *'_rh_leak_snapshot'* ]] || { echo 'FAIL: could not extract leak functions from run-host.sh'; exit 1; }
export FUNCS

# Background churn: other gates creating and deleting files and dirs in the same scratch root.
# Four workers and many entries per pass keep the race window open on most iterations.
churn() {
  local k
  for k in 1 2 3 4; do
    (
      i=0
      while :; do
        i=$((i + 1))
        for j in $(seq 1 25); do
          mkdir -p "$T/churn-d$k-$j-$i/sub" 2>/dev/null || true
          touch "$T/churn-f$k-$j-$i" 2>/dev/null || true
        done
        rm -rf "$T"/churn-d"$k"-*-"$i" "$T"/churn-f"$k"-*-"$i" 2>/dev/null || true
      done
    ) &
  done
  wait
}
stop_churn() {
  [[ -n "$CHURN_PID" ]] || return 0
  pkill -P "$CHURN_PID" 2>/dev/null || true
  kill "$CHURN_PID" 2>/dev/null || true
  wait "$CHURN_PID" 2>/dev/null || true
  CHURN_PID=''
  sleep 0.2
  rm -rf "$T"/churn-*
}
trap 'stop_churn; rm -rf "$T"' EXIT

churn &
CHURN_PID=$!
# Each snapshot runs in a fresh shell with set -euo pipefail live (set -e is suspended inside a
# `||` list in this shell, so an in-process call could not show the abort).
iters=300 aborts=0 first=''
for ((n = 1; n <= iters; n++)); do
  out=$(bash -c 'set -euo pipefail; eval "$FUNCS"; _rh_leak_snapshot; echo SNAPSHOT_OK' 2>&1) || true
  if [[ "$out" != *SNAPSHOT_OK* ]]; then
    aborts=$((aborts + 1))
    [[ -n "$first" ]] || first="${out:-<no output: silent set -e exit>}"
  fi
done
stop_churn
if [[ "$aborts" -gt 0 ]]; then
  echo "FAIL: leak snapshot aborted ${aborts}/${iters} times under scratch-root churn; first: ${first}"
  exit 1
fi
echo "PASS: leak snapshot survived ${iters} runs under scratch-root churn"

# A real leak is still reported by path, under the same churn.
churn &
CHURN_PID=$!
report=$(bash -c 'set -euo pipefail; eval "$FUNCS"
  _rh_leak_snapshot
  mkdir "$TMPDIR/kept-leak-dir"; touch "$TMPDIR/kept-leak-file"
  _rh_leak_report fixture | grep -v churn- || true
  echo REPORT_OK' 2>&1) || true
stop_churn
[[ "$report" == *REPORT_OK* ]] || { echo "FAIL: leak report aborted under churn: $report"; exit 1; }
[[ "$report" == *LEAKED:* && "$report" == *"$T/kept-leak-dir"* && "$report" == *"$T/kept-leak-file"* ]] \
  || { echo "FAIL: persisting leak not reported by path: $report"; exit 1; }
echo 'PASS: a leak kept through the body is still reported as LEAKED: with its path'

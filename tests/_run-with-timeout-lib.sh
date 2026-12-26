#!/usr/bin/env bash
# tests/_run-with-timeout-lib.sh -- portable timeout for the live agent probes.
#
# run_with_timeout SECONDS OUTFILE COMMAND... -- run COMMAND in the background,
# output to OUTFILE, killed after SECONDS. Sets RWT_EXIT to its exit code
# (124 = timeout).
#
# rwt_kill_inflight -- stop the command and its watchdog, if any are running.
# Call it first in an INT/TERM handler, so no probe-launched process outlives
# the run; the suite keeps its own cleanup and exit.

RWT_EXIT=0
# PIDs of the in-flight command and its watchdog.
RWT_CMD_PID=""
RWT_WATCHDOG_PID=""

run_with_timeout() {
  local timeout_secs="$1" outfile="$2"
  shift 2
  RWT_EXIT=0

  "$@" >"$outfile" 2>&1 &
  local cmd_pid=$!
  RWT_CMD_PID=$cmd_pid

  # The watchdog takes its sleep with it when killed; left alone, the sleep
  # would hold the suite's stdout open for the rest of the timeout. A TERM can
  # land before _s is set, so the trap also leaves a flag that is read after.
  (
    _s="" _stop=""
    trap '_stop=1; [[ -n "$_s" ]] && kill "$_s" 2>/dev/null' TERM
    sleep "$timeout_secs" & _s=$!
    [[ -n "$_stop" ]] && kill "$_s" 2>/dev/null
    wait "$_s" && kill "$cmd_pid" 2>/dev/null
  ) &
  local watchdog_pid=$!
  RWT_WATCHDOG_PID=$watchdog_pid

  wait "$cmd_pid" 2>/dev/null && RWT_EXIT=$? || RWT_EXIT=$?

  # The watchdog may have already fired.
  kill "$watchdog_pid" 2>/dev/null || true
  wait "$watchdog_pid" 2>/dev/null || true
  RWT_CMD_PID=""
  RWT_WATCHDOG_PID=""

  # Killed by a signal (128+n) reads as a timeout.
  if ! kill -0 "$cmd_pid" 2>/dev/null && [[ $RWT_EXIT -gt 128 ]]; then
    RWT_EXIT=124
  fi
}

rwt_kill_inflight() {
  [[ -n "$RWT_CMD_PID" ]] && kill "$RWT_CMD_PID" 2>/dev/null
  [[ -n "$RWT_WATCHDOG_PID" ]] && kill "$RWT_WATCHDOG_PID" 2>/dev/null
  return 0
}

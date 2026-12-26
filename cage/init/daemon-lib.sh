# shellcheck shell=bash
# daemon-lib.sh — the boot descriptor's daemon start/health/restart code
# (rip-cage-sk79 D1, rip-cage-sk79.5.4). Baked root:root 0444 at
# /usr/local/lib/rip-cage/daemon-lib.sh and guard-pinned by the floor probe.
# Sourced, never run, by two callers that must share one copy of the semantics
# (health, restart, health_timeout, ADR-005 D10's fail-warn):
#   - init-rip-cage.sh, as agent, run dir /tmp: every entry WITHOUT `user`;
#   - run-declared, as a declared user, run dir $HOME/.rip-cage-run: the ONE
#     entry rc up's launcher named, which carries that user.
# Pidfiles, logs and verdicts live in RC_DAEMON_RUN_DIR (default /tmp), so a
# declared user's bookkeeping never touches a fixed /tmp name.
# Defines functions only; sets no option, so the caller's strict mode holds.

# _rc_boot_require <entry_json> <field> <kind> <index>
# Print the field's value, or fail the boot loud naming the missing field.
_rc_boot_require() {
  _rbr_val=$(jq -r --arg f "$2" '.[$f] // ""' <<<"$1" 2>/dev/null)
  if [ -z "$_rbr_val" ] || [ "$_rbr_val" = "null" ]; then
    echo "[rip-cage] ERROR: boot descriptor ${_rc_boot_descriptor}: ${3}[${4}] is missing required field '${2}' (ADR-001 fail-loud). Fix the descriptor fragment your Dockerfile merged in, rebuild the image, and recreate the cage." >&2
    exit 1
  fi
  printf '%s' "$_rbr_val"
  unset _rbr_val
}

# _rc_daemon_stop_supervisor — TERM the recorded supervisor (its trap takes the
# daemon down with it) and forget it. Uses the per-daemon globals set below.
# The pid is killed only if it was recorded during THIS kernel boot: should /tmp
# outlive a stop/resume, a stale pid may name an unrelated process by now.
_rc_daemon_stop_supervisor() {
  if [[ -f "$_rc_daemon_supfile" ]]; then
    if [[ "$(cat "${_rc_daemon_supfile%.pid}.boot" 2>/dev/null)" == "$(_rc_boot_id)" ]]; then
      kill "$(cat "$_rc_daemon_supfile" 2>/dev/null)" 2>/dev/null || true
    fi
    rm -f "$_rc_daemon_supfile" "${_rc_daemon_supfile%.pid}.boot"
  fi
}

# _rc_boot_id — the kernel's per-boot id; empty off Linux (the host test).
_rc_boot_id() {
  cat /proc/sys/kernel/random/boot_id 2>/dev/null || true
}

# _rc_daemon_supervise <name> <start> <pidfile> <log> <verdict_file>
# The restart: always loop (rip-cage-vpxk). Runs as a backgrounded subshell
# whose own PID init records in <name>.supervisor.pid. The daemon is ITS child,
# so `wait` returns the real exit code — nothing in a cage reaps orphans, so a
# supervisor that merely polled a pid would watch a zombie forever (rip-cage-893l).
# It re-runs start only once init has written "armed" to the verdict file, i.e.
# after the FIRST start passed its health check; a daemon that fails that check
# keeps today's fail-warn path and is never respawned, so a misconfigured one
# does not spin. Fixed 5s backoff, no exponential machinery, no give-up: a
# daemon that dies instantly logs a WARNING every 5s until the next init run.
# TERM stops the loop and kills the recorded daemon pid — with an exec-prefixed
# start that is the server; without exec it is only the wrapper shell.
# Every exit removes the supervisor's own pidfile (if it still names this
# supervisor), so a later init run never TERMs a reused pid.
_rc_daemon_supervise() {
  local _name="$1" _start="$2" _pidfile="$3" _log="$4" _verdict="$5"
  local _supfile="${3%.pid}.supervisor.pid"
  local _child="" _code _waited _self
  # Always runs backgrounded, so this reaches only the supervisor's own
  # subshell. Under errexit a backgrounded eval reports 1, not the daemon's code.
  set +e
  # This subshell's pid, without bash-4 $BASHPID: sh's parent is us.
  _self=$(exec sh -c 'echo $PPID')
  trap '[ -n "$_child" ] && kill "$_child" 2>/dev/null; _rc_daemon_supervise_exit' TERM
  while :; do
    eval "$_start" >>"$_log" 2>&1 &
    _child=$!
    echo "$_child" > "$_pidfile" 2>/dev/null || true
    _code=0
    wait "$_child" || _code=$?
    # init decides the verdict within its bounded health loop (~20s at most).
    _waited=0
    while [ ! -f "$_verdict" ] && [ "$_waited" -lt 60 ]; do
      sleep 1 & wait $!
      _waited=$((_waited + 1))
    done
    [ "$(cat "$_verdict" 2>/dev/null)" = "armed" ] || _rc_daemon_supervise_exit
    echo "[rip-cage] WARNING: daemon '${_name}' exited (code ${_code}); restarting (restart: always)" >>"$_log"
    # Backgrounded sleep so a TERM lands now, not after the backoff.
    sleep 5 & wait $!
  done
}

# _rc_daemon_supervise_exit — the supervisor's one way out. Reads the
# supervisor's locals (_supfile, _self) by bash's dynamic scope.
_rc_daemon_supervise_exit() {
  if [ "$(cat "$_supfile" 2>/dev/null)" = "$_self" ]; then
    rm -f "$_supfile" "${_supfile%.pid}.boot"
  fi
  exit 0
}

# _rc_start_daemons <descriptor> [<name>]
# Without <name> (init): every daemons[] entry that carries no `user`; an entry
# with `user` is rc up's launcher's to start after init (rip-cage-sk79 D1), so
# it is skipped with one line. With <name> (run-declared): that one entry only,
# whatever its user; an undeclared name fails loud.
# For each selected entry:
#   1. Create state_dir (container-local, ADR-019 D1 extensions pattern).
#   2. Idempotency: if PID file exists and process is alive, SKIP (true no-op —
#      NOT kill-and-restart, which would false-green a "one binder" idempotency
#      check; assert PID is UNCHANGED between first and second init run).
#   3. Start the daemon's `start` command in the background — directly, or under
#      _rc_daemon_supervise when the entry says restart: always.
#   4. Run the `health` check with a timeout (bd memory rip-cage-validate-hung-daemon).
#   5. FAIL-WARN on health failure — cage still starts (ADR-005 D10 / ADR-001
#      asymmetry: safety floor fails-closed, user daemon fails-warn).
_rc_start_daemons() {
  local _rc_run_dir="${RC_DAEMON_RUN_DIR:-/tmp}"
  # Error messages here and in _rc_boot_require name the descriptor argued in,
  # never a global a caller may not have set (set -u).
  local _rc_boot_descriptor="$1" _rc_only="${2:-}" _rc_daemon_user
  _rc_daemon_count=$(jq '(.daemons // []) | length' "$1" 2>/dev/null || echo "0")
  if [[ -n "$_rc_only" ]] && ! jq -e --arg n "$_rc_only" '(.daemons // []) | any(.name == $n)' "$1" >/dev/null 2>&1; then
    echo "[rip-cage] ERROR: boot descriptor ${1}: no daemons[] entry named '${_rc_only}' (ADR-001 fail-loud)." >&2
    exit 1
  fi
  for (( _rc_di=0; _rc_di<_rc_daemon_count; _rc_di++ )); do
    _rc_daemon_entry=$(jq -c ".daemons[${_rc_di}]" "$1" 2>/dev/null)
    _rc_daemon_user=$(jq -r '.user // ""' <<<"$_rc_daemon_entry" 2>/dev/null)
    if [[ -n "$_rc_only" ]]; then
      [[ "$(jq -r '.name // ""' <<<"$_rc_daemon_entry")" == "$_rc_only" ]] || continue
    elif [[ -n "$_rc_daemon_user" ]]; then
      echo "[rip-cage] daemon '$(jq -r '.name // "?"' <<<"$_rc_daemon_entry")' runs as user ${_rc_daemon_user}: rc up starts it after init, not init"
      continue
    fi
    _rc_daemon_validate "$_rc_daemon_entry" "$_rc_di"
    _rc_daemon_already_serving
    if [[ "$_rc_daemon_skip" -eq 1 ]]; then unset _rc_daemon_skip; continue; fi
    unset _rc_daemon_skip
    _rc_daemon_start_one
    _rc_daemon_wait_healthy

    unset _rc_daemon_health_ok _rc_health_attempt _rc_health_start _rc_health_left _rc_daemon_health_timeout _rc_daemon_pid _rc_sup_wait
    unset _rc_daemon_entry _rc_daemon_name _rc_daemon_start _rc_daemon_health _rc_daemon_state_dir _rc_daemon_pidfile
    unset _rc_daemon_restart _rc_daemon_log _rc_daemon_supfile _rc_daemon_verdict
  done
  unset _rc_di _rc_daemon_count
}

# _rc_daemon_validate ENTRY IDX — read one descriptor entry into the
# _rc_daemon_* globals and create its state_dir; exits 1 loud on a bad field. Runs inside
# _rc_start_daemons (reads its _rc_run_dir, _rc_boot_descriptor by dynamic scope).
_rc_daemon_validate() {
  # name/start/health are REQUIRED: a daemon declaration missing one of them
  # is a composition error, not a runtime hiccup, so it fails the boot loud
  # rather than being skipped with a warning the operator scrolls past
  # (ADR-031 D4). state_dir and restart stay optional.
  _rc_daemon_name=$(_rc_boot_require "$1" "name" "daemons" "$2") || exit 1
  _rc_daemon_start=$(_rc_boot_require "$1" "start" "daemons" "$2") || exit 1
  _rc_daemon_health=$(_rc_boot_require "$1" "health" "daemons" "$2") || exit 1
  _rc_daemon_state_dir=$(jq -r '.state_dir // ""' <<<"$1" 2>/dev/null)
  # restart: always | never, default never. Anything else is a typo that would
  # otherwise silently mean "never" — fail loud like a missing required field.
  _rc_daemon_restart=$(jq -r '.restart // "never"' <<<"$1" 2>/dev/null)
  case "$_rc_daemon_restart" in
    always|never) ;;
    *)
      echo "[rip-cage] ERROR: boot descriptor ${_rc_boot_descriptor}: daemons[${_rc_di}] field 'restart' is '${_rc_daemon_restart}'; expected always or never (ADR-001 fail-loud). Fix the descriptor fragment your Dockerfile merged in, rebuild the image, and recreate the cage." >&2
      exit 1
      ;;
  esac
  # health_timeout: optional positive integer seconds bounding the whole health
  # phase. Absent keeps the default 3-attempt loop. Anything else — a JSON string
  # like "180" included (tojson keeps its quotes) — is a typo that would otherwise
  # silently mean "default": fail loud like restart. At most 6 digits, so an
  # oversized integer cannot wrap in bash arithmetic; true, null and [] fail the
  # regex through tojson. (jq < 1.7 prints 180.0 as 180, so it passes there.)
  _rc_daemon_health_timeout=$(jq -r 'if has("health_timeout") then (.health_timeout | tojson) else "" end' <<<"$1" 2>/dev/null)
  if [[ -n "$_rc_daemon_health_timeout" && ! "$_rc_daemon_health_timeout" =~ ^[1-9][0-9]{0,5}$ ]]; then
    echo "[rip-cage] ERROR: boot descriptor ${_rc_boot_descriptor}: daemons[${_rc_di}] field 'health_timeout' is '${_rc_daemon_health_timeout}'; expected a positive integer number of seconds (ADR-001 fail-loud). Fix the descriptor fragment your Dockerfile merged in, rebuild the image, and recreate the cage." >&2
    exit 1
  fi
  _rc_daemon_pidfile="${_rc_run_dir}/rip-cage-daemon-${_rc_daemon_name}.pid"
  _rc_daemon_log="${_rc_run_dir}/rip-cage-daemon-${_rc_daemon_name}.log"
  _rc_daemon_supfile="${_rc_run_dir}/rip-cage-daemon-${_rc_daemon_name}.supervisor.pid"
  _rc_daemon_verdict="${_rc_run_dir}/rip-cage-daemon-${_rc_daemon_name}.verdict"

  # Create state_dir (container-local; mkdir -p is idempotent).
  if [[ -n "$_rc_daemon_state_dir" ]]; then
    mkdir -p "$_rc_daemon_state_dir" 2>/dev/null || true
  fi
}

# _rc_daemon_already_serving — sets _rc_daemon_skip=1 when the pidfile names a
# process that still passes its health check (idempotent no-op); else 0, after
# clearing the stale pidfile. A flag, not a return code: a caller's `if f`
# would switch errexit off inside the body.
_rc_daemon_already_serving() {
  _rc_daemon_skip=0
  # Idempotency: if the PID file names a process that is still SERVING, skip.
  # This is a TRUE no-op (PID unchanged) — not kill-and-restart.
  #
  # `kill -0` ALONE IS NOT A LIVENESS CHECK HERE (rip-cage-893l, measured in a live
  # cage). Nothing inside a cage reaps orphans — msb's PID 1 leaves an exited daemon
  # in state Z indefinitely — and `kill -0` on a zombie SUCCEEDS. Trusting it alone
  # made a dead daemon report "already running" forever while its port answered
  # nothing, and ADR-005 D10's fail-warn never fired: strictly worse than a visible
  # crash. PID reuse is the same bug by another route. So the PID is only a cheap
  # pre-filter; the entry's own `health` command is the authority, since that is the
  # liveness signal the boot descriptor requires every daemon to declare.
  # The run dir outlives a stop/resume, and each resume is a fresh kernel that
  # hands the same low pids out again. A pid recorded in an earlier boot may be
  # any process now, init itself included, so it is forgotten, never signalled
  # (rip-cage-pnog).
  if [[ "$(cat "${_rc_daemon_pidfile%.pid}.boot" 2>/dev/null)" != "$(_rc_boot_id)" ]]; then
    rm -f "$_rc_daemon_pidfile"
  fi
  if [[ -f "$_rc_daemon_pidfile" ]]; then
    _rc_existing_pid=$(cat "$_rc_daemon_pidfile" 2>/dev/null || echo "")
    if [[ -n "$_rc_existing_pid" ]] && kill -0 "$_rc_existing_pid" 2>/dev/null; then
      # Recorded process exists (or is an unreaped zombie). Ask the daemon itself.
      # Two attempts: one transient probe blip must not cost a healthy daemon a
      # restart, and a restart is the expensive wrong answer here (see below).
      _rc_skip_health_ok=0
      for _rc_skip_attempt in 1 2; do
        if timeout 5 bash -c "$_rc_daemon_health" >/dev/null 2>&1; then
          _rc_skip_health_ok=1
          break
        fi
        sleep 1
      done
      if [[ "$_rc_skip_health_ok" -eq 1 ]]; then
        echo "[rip-cage] daemon '${_rc_daemon_name}' already running (PID=$_rc_existing_pid) — skipping (idempotent no-op)"
        unset _rc_existing_pid _rc_skip_health_ok _rc_skip_attempt
        _rc_daemon_skip=1
        return 0
      fi
      # Recorded PID exists but the daemon is not serving: a zombie, a wedged
      # process, or a reused PID belonging to something else entirely.
      echo "[rip-cage] daemon '${_rc_daemon_name}' recorded PID=$_rc_existing_pid exists but failed its health check — treating as dead and restarting (rip-cage-893l)" >&2
      # Terminate it before restarting, or a merely-wedged (not dead) daemon would
      # still hold the port and we would start a SECOND binder — the exact thing
      # ADR-005 D8's "a re-run spawns no second binder" forbids. A zombie ignores
      # this harmlessly; it is already dead.
      # A supervisor goes first, or it would respawn what we are about to kill.
      _rc_daemon_stop_supervisor
      kill "$_rc_existing_pid" 2>/dev/null || true
      unset _rc_skip_health_ok _rc_skip_attempt
    fi
    # Stale PID file (process gone, zombie, or unhealthy) — remove and restart.
    rm -f "$_rc_daemon_pidfile"
    unset _rc_existing_pid
  fi
}

# _rc_daemon_start_one — start the daemon (bare, or under _rc_daemon_supervise
# for restart: always); sets _rc_daemon_pid.
_rc_daemon_start_one() {
  # Nothing is serving: a supervisor still alive from an earlier init run of
  # this boot (between respawns) must not start a second binder beside ours.
  _rc_daemon_stop_supervisor
  rm -f "$_rc_daemon_verdict"
  # The boot the pidfile below belongs to (read by _rc_daemon_already_serving).
  _rc_boot_id > "${_rc_daemon_pidfile%.pid}.boot" 2>/dev/null || true

  # Start daemon in background; capture PID.
  # Use eval to handle the start command string correctly (may have flags/args).
  # Write PID file immediately so the idempotency guard is set before we check health.
  # Guard with || true: PID write failure (e.g. /tmp full) must NOT abort init
  # under set -e — a user daemon failing to write its PID file is fail-WARN,
  # not fail-CLOSED (ADR-005 D10 / ADR-001 asymmetry).
  if [[ "$_rc_daemon_restart" == "always" ]]; then
    # The supervisor starts the daemon and writes its pidfile. All three fds
    # point away from init's stream, so the supervisor never holds init open.
    rm -f "$_rc_daemon_pidfile"
    : > "$_rc_daemon_log" 2>/dev/null || true
    # shellcheck disable=SC2094 # the log path is an argument, not a read
    _rc_daemon_supervise "$_rc_daemon_name" "$_rc_daemon_start" "$_rc_daemon_pidfile" \
      "$_rc_daemon_log" "$_rc_daemon_verdict" </dev/null >>"$_rc_daemon_log" 2>&1 &
    echo "$!" > "$_rc_daemon_supfile" 2>/dev/null || true
    _rc_boot_id > "${_rc_daemon_supfile%.pid}.boot" 2>/dev/null || true
    for _rc_sup_wait in 1 2 3 4 5 6 7 8 9 10; do
      [[ -s "$_rc_daemon_pidfile" ]] && break
      sleep 0.2
    done
    _rc_daemon_pid=$(cat "$_rc_daemon_pidfile" 2>/dev/null || echo "?")
    echo "[rip-cage] daemon '${_rc_daemon_name}' started (PID=$_rc_daemon_pid, restart: always)"
  else
    eval "$_rc_daemon_start" >"$_rc_daemon_log" 2>&1 &
    _rc_daemon_pid=$!
    echo "$_rc_daemon_pid" > "$_rc_daemon_pidfile" 2>/dev/null || true
    echo "[rip-cage] daemon '${_rc_daemon_name}' started (PID=$_rc_daemon_pid)"
  fi
}

# _rc_daemon_wait_healthy — bounded health wait, then the fail-warn verdict.
_rc_daemon_wait_healthy() {
  # Health check with timeout (bd memory rip-cage-validate-hung-daemon):
  # A wedged daemon must NOT hang the init script. Use `timeout` (coreutils).
  # Retry a few times to allow the daemon a moment to bind its port.
  _rc_daemon_health_ok=0
  if [[ -z "$_rc_daemon_health_timeout" ]]; then
    for _rc_health_attempt in 1 2 3; do
      sleep 1
      if timeout 5 bash -c "$_rc_daemon_health" >/dev/null 2>&1; then
        _rc_daemon_health_ok=1
        break
      fi
    done
  else
    # Declared bound N: same spacing (sleep 1, then one attempt under timeout 5),
    # repeated until health passes or the budget is spent. Each attempt is clipped
    # to the budget left; the first attempt always runs (floored at 1 s), and no
    # further sleep starts once under 2 s remain. So the wait is at most N + 1 s
    # (whole-second SECONDS reads let any N end just under N + 1; N = 1 with a
    # hanging hook is the clear worst case, ~2 s). The bound assumes the hook dies
    # on SIGTERM: `timeout` has no -k here, as on the default path above.
    _rc_health_start=$SECONDS
    _rc_health_attempt=0
    while :; do
      sleep 1
      _rc_health_left=$(( _rc_daemon_health_timeout - (SECONDS - _rc_health_start) ))
      if (( _rc_health_left < 1 )); then
        (( _rc_health_attempt > 0 )) && break
        _rc_health_left=1
      fi
      _rc_health_attempt=$(( _rc_health_attempt + 1 ))
      if timeout "$(( _rc_health_left < 5 ? _rc_health_left : 5 ))" bash -c "$_rc_daemon_health" >/dev/null 2>&1; then
        _rc_daemon_health_ok=1
        break
      fi
      (( _rc_daemon_health_timeout - (SECONDS - _rc_health_start) >= 2 )) || break
    done
  fi

  if [[ "$_rc_daemon_health_ok" -eq 1 ]]; then
    echo "[rip-cage] daemon '${_rc_daemon_name}' health OK (PID=$_rc_daemon_pid)"
    # Arms the supervisor's respawn loop (restart: always only).
    if [[ "$_rc_daemon_restart" == "always" ]]; then echo armed > "$_rc_daemon_verdict" 2>/dev/null || true; fi
  else
    # FAIL-WARN: cage still starts — do NOT abort (ADR-005 D10 / ADR-001 asymmetry).
    echo "[rip-cage] WARNING: daemon '${_rc_daemon_name}' health check FAILED (PID=$_rc_daemon_pid) — cage continues without it." >&2
    # A failed FIRST check never arms the respawn loop: no spinning.
    if [[ "$_rc_daemon_restart" == "always" ]]; then echo disarmed > "$_rc_daemon_verdict" 2>/dev/null || true; fi
  fi
}

#!/usr/bin/env bash
set -euo pipefail

# The in-cage egress-firewall CA-trust-env sourcing step (Phase 1 root init,
# init-firewall.sh's firewall-env file) retired with the deleted in-cage
# engine (ADR-029 D2) -- containment is msb's job now.

# --- Host-bridge probe (rip-cage-woox) --------------------------------------
# Extracted here, at the very top of the file before any side-effecting init
# work runs, so a host-side test can source ONLY the function definitions
# above the RC_INIT_LIB_ONLY guard (these two, plus the daemon block, which
# also precedes it) and unit-test the resolution order with a stubbed
# resolver -- without executing the rest
# of this script (bind-mount chowns, mise install, Claude Code bootstrap,
# etc.) on the bare host. Real invocation is unchanged in place further down
# (originally ADR-016 D2's "7a. Host-bridge preflight probe").
#
# _rc_host_bridge_resolves: thin wrapper around `getent hosts` so a test can
# redefine just this one function after sourcing to stub resolution, without
# touching _rc_probe_host_bridge's resolution-order logic.
_rc_host_bridge_resolves() {
  getent hosts "$1" >/dev/null 2>&1
}

# _rc_probe_host_bridge: resolves CAGE_HOST_ADDR. Prints the chosen address on
# stdout; sets _RC_HOST_BRIDGE_STATUS (preset / resolved / fallback-literal)
# as a side-channel global the caller reads to decide what to log. A pre-set
# $CAGE_HOST_ADDR (rc up already computed the right value -- _up_prepare_docker_mounts in cli/up.sh)
# is honored verbatim and never overwritten. Otherwise probes
# host.microsandbox.internal (the runtime is msb, not Docker -- ADR-029).
# NOTE (ADR-029 D6 + the 2026-07-09 spike): host.microsandbox.internal
# RESOLVES in the guest but is known to fake-accept TCP under msb on
# macOS/HVF -- resolvability is not reachability. Don't upgrade any message
# below (or elsewhere) to claim "reachable".
_rc_probe_host_bridge() {
  if [ -n "${CAGE_HOST_ADDR:-}" ]; then
    _RC_HOST_BRIDGE_STATUS="preset"
    printf '%s\n' "$CAGE_HOST_ADDR"
    return 0
  fi

  if _rc_host_bridge_resolves host.microsandbox.internal; then
    _RC_HOST_BRIDGE_STATUS="resolved"
    printf '%s\n' "host.microsandbox.internal"
    return 0
  fi

  _RC_HOST_BRIDGE_STATUS="fallback-literal"
  echo "[rip-cage] WARNING: no host bridge resolvable -- using literal 'host.microsandbox.internal' as fallback (host services will be unreachable)" >&2
  printf '%s\n' "host.microsandbox.internal"
}

# THE DAEMON BLOCK (section 12 calls _rc_start_daemons; rip-cage-vpxk moved it
# above the sourcing guard so a host test can drive it against a fake
# descriptor). Pidfiles and logs live in RC_DAEMON_RUN_DIR — /tmp in a cage;
# only the host test sets it.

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

# _rc_start_daemons <descriptor>
# For each daemons[] entry:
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
  local _rc_boot_descriptor="$1"
  _rc_daemon_count=$(jq '(.daemons // []) | length' "$1" 2>/dev/null || echo "0")
  for (( _rc_di=0; _rc_di<_rc_daemon_count; _rc_di++ )); do
    _rc_daemon_entry=$(jq -c ".daemons[${_rc_di}]" "$1" 2>/dev/null)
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
# _rc_daemon_* globals; exits 1 loud on a bad field. Runs inside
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

# _rc_apply_preferences PREFS KEYS SETTINGS (rip-cage-vgtv.5, ADR-027 D5):
# copy the allowlisted top-level keys of the operator's Claude preferences file
# into the user-level settings file. KEYS is the floor allowlist
# (/etc/rip-cage/preference-keys: root-owned, guarded by the floor probe); a
# key not on it never lands. Fail-closed: an allowlist that is absent,
# unreadable or empty applies no key, and the log says why. Only scalar values
# (string/number/boolean) are applied: a value that is an object or array under
# an allowed key could smuggle wiring (hooks, permissions), so it is dropped.
# A preferences file that is a symlink, not a regular file, or over 64 KiB is
# refused whole. No PREFS file at all is the normal case and logs nothing.
# Logs key names only (as JSON strings, so a hostile name cannot forge a line).
_rc_apply_preferences() {
  local _prefs="$1" _keys="$2" _settings="$3" _max=65536
  local _keys_json _size _result _applied _tmp
  [ -e "$_prefs" ] || [ -L "$_prefs" ] || return 0
  if [ -L "$_prefs" ]; then
    echo "[rip-cage] Preferences not applied: $_prefs is a symlink"; return 0
  fi
  if [ ! -f "$_prefs" ]; then
    echo "[rip-cage] Preferences not applied: $_prefs is not a regular file"; return 0
  fi
  _size="$(wc -c < "$_prefs" 2>/dev/null | tr -d ' ')"
  if [ -z "$_size" ] || [ "$_size" -gt "$_max" ]; then
    echo "[rip-cage] Preferences not applied: $_prefs is too large or unreadable (limit ${_max} bytes)"; return 0
  fi
  if [ "$_size" -eq 0 ]; then
    echo "[rip-cage] Preferences not applied: the preferences file is empty; no key applied"; return 0
  fi
  if [ ! -f "$_keys" ] || [ ! -r "$_keys" ]; then
    echo "[rip-cage] Preferences not applied: the key allowlist $_keys is absent or unreadable (fail-closed)"; return 0
  fi
  if ! _keys_json="$(jq -R -n -c '[inputs | gsub("^[ \\t\\r]+|[ \\t\\r]+$"; "") | select(length > 0 and (startswith("#") | not))]' "$_keys" 2>/dev/null)" \
     || [ "$_keys_json" = "[]" ]; then
    echo "[rip-cage] Preferences not applied: the key allowlist $_keys is empty or unparseable (fail-closed)"; return 0
  fi
  if ! _result="$(jq -c --argjson k "$_keys_json" '
        if type != "object" then error("not an object") else . end
        | . as $p
        | ($p | with_entries(select((.key | IN($k[])) and (.value | type | IN("string", "number", "boolean"))))) as $a
        | { applied: $a,
            names: ($a | keys_unsorted | map(tojson) | join(" ")),
            dropped: ([$p | keys_unsorted[] | select(. as $x | $a | has($x) | not)
                       | . as $x | (tojson + (if ($k | index($x)) then " (not a scalar value)" else " (not on the allowlist)" end))] | join(", ")) }
      ' "$_prefs" 2>/dev/null)"; then
    echo "[rip-cage] Preferences not applied: $_prefs is not a JSON object (or is invalid JSON)"; return 0
  fi
  _applied="$(printf '%s' "$_result" | jq -c '.applied')"
  _tmp="$(mktemp "${_settings}.XXXXXX")" || { echo "[rip-cage] WARNING: preferences not applied: cannot create a temp file next to $_settings"; return 0; }
  if jq --argjson a "$_applied" '. + $a' "$_settings" > "$_tmp" 2>/dev/null; then
    mv "$_tmp" "$_settings"
  else
    rm -f "$_tmp"
    echo "[rip-cage] WARNING: preferences not applied: jq failed merging into $_settings"; return 0
  fi
  echo "[rip-cage] Preferences applied: $(printf '%s' "$_result" | jq -r '.names | if . == "" then "(none)" else . end')"
  _tmp="$(printf '%s' "$_result" | jq -r '.dropped')"
  [ -n "$_tmp" ] && echo "[rip-cage] Preferences dropped: $_tmp"
  return 0
}

# Sourcing guard: when a host test sources this file with RC_INIT_LIB_ONLY
# set, stop here -- before any of the imperative init work below runs -- so
# only the function definitions above get loaded. Chosen over extracting
# a sourced sibling file because the Dockerfile COPYs this script alone into
# the image (cage/Dockerfile:148); a sibling file would need its own COPY
# line to reach the same path in the baked image, whereas this guard needs no
# Dockerfile change and travels with the single file the image already bakes
# in. Real cage boot never sets RC_INIT_LIB_ONLY, so this is a no-op there.
if [ -n "${RC_INIT_LIB_ONLY:-}" ]; then
  return 0
fi

echo "[rip-cage] Initializing..."

# 0. THE FLOOR PROBE (ADR-031 D5b, FIRM) — runs FIRST, before any side-effecting
# init work, and refuses the boot on any failure. It reads the BUILT image, which
# is the one part of the cage an extension Dockerfile can change; everything else
# on the floor is msb config `rc up` emitted before this guest existed.
#
# BEFORE section 1 on purpose. Section 1 chowns the bind-mounted dirs, and the
# probe deliberately stats nothing under the mounted home — it reads the baked
# settings TEMPLATE at /etc/rip-cage/settings.json, never ~/.claude/settings.json
# — so it needs no chown to have run and can be the first thing that happens.
#
# NO ESCAPE HATCH. No env var, no flag, no skip file: a probe an operator (or a
# prompt-injected agent editing a config) can turn off is not fail-closed. A
# missing probe is itself a failure — an image built without it is an image whose
# floor is unverified.
if [ ! -x /usr/local/lib/rip-cage/floor-probe.sh ]; then
  echo "FAIL: floor: probe-present — /usr/local/lib/rip-cage/floor-probe.sh is missing or not executable" >&2
  echo "[rip-cage] This image ships no floor probe, so its containment floor is unverified. Refusing to start the agent shell (ADR-031 D5b)." >&2
  exit 1
fi
if ! /usr/local/lib/rip-cage/floor-probe.sh; then
  exit 1
fi

# Close TIOCSTI keystroke injection (rip-cage-rsh9.1): the guest kernel boots
# with dev.tty.legacy_tiocsti=1, which lets a process push input into a tty it
# holds. The sudo grant is pinned to exactly this argv, so it can only lower the
# value. Every resume is a fresh kernel boot, so this runs on each init.
# Best-effort: a kernel without the knob leaves TIOCSTI policy to the kernel.
if [ -e /proc/sys/dev/tty/legacy_tiocsti ]; then
  sudo -n /usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0 >/dev/null 2>&1 \
    || echo "[rip-cage] WARN: could not set dev.tty.legacy_tiocsti=0 — TIOCSTI keystroke injection stays open" >&2
fi

# Beads: determine storage mode from project's metadata.json
# Embedded mode (default): bd uses in-process Dolt on the bind mount — no server needed
# Server mode: connect to host's Dolt server via host.microsandbox.internal
if [[ -f /workspace/.beads/metadata.json ]]; then
  _beads_dolt_mode=$(jq -r '.dolt_mode // empty' /workspace/.beads/metadata.json 2>/dev/null || true)
  if [[ "$_beads_dolt_mode" != "embedded" ]] && [[ -n "$_beads_dolt_mode" ]]; then
    export BEADS_DOLT_SERVER_MODE=1
    export BEADS_DOLT_SERVER_HOST="${BEADS_DOLT_SERVER_HOST:-host.microsandbox.internal}"
    echo "[rip-cage] Beads: server mode (dolt_mode=$_beads_dolt_mode)"
  else
    echo "[rip-cage] Beads: embedded mode — no Dolt server connection"
  fi
else
  echo "[rip-cage] Beads: no metadata.json — defaulting to embedded mode"
fi

# 1. Fix ownership of mount parents msb may create as root. own-agent-dir is
# the agent's only ownership grant (ADR-002 D12): it refuses a symlink anywhere
# in the path, so a caller-side -L check is not needed.
sudo -n /usr/local/lib/rip-cage/own-agent-dir claude 2>/dev/null || true
# BASE-INFRA (pi, rip-cage-p35a.3 audit): Pi config dir is container-local
# (ADR-019 D1 evolved). Nothing in the image mkdirs .pi/agent at build time,
# and the shipped template mounts nothing under it (rip-cage-3w82), so init
# creates it here: step 3b links host pi substrate into it under set -e. A
# config that does mount a file under it (the openai-codex placeholder
# auth.json) makes msb auto-create the parent root-owned (2026-07-02
# live-verified: rip-cage-fwp3). Chown top-level only (not -R): .pi/agent dir
# and its subdirs (including extensions/) should be agent-writable (olen
# retired per ADR-027 D1/D3 — the DCG guard now lives at
# /etc/rip-cage/pi/dcg-gate.ts on its own separate root-owned load path;
# extensions/ is no longer root-owned). JUSTIFICATION: this requires sudo
# (fixing a root-owned bind-mount parent dir) and the boot descriptor's tools[]
# 'init' hook is agent-context-ONLY (no sudo) — there is no per-recipe
# root-context boot-time hook, so this cannot move to pi's recipe. Stays
# base-infra.
if [[ ! -L /home/agent/.pi/agent ]]; then
  mkdir -p /home/agent/.pi/agent
  sudo -n /usr/local/lib/rip-cage/own-agent-dir pi-agent 2>/dev/null || true
fi
# The extensions/ mkdir lives in pi's own recipe as a boot-descriptor tools[]
# 'init' hook (examples/pi/boot-fragment.json), dispatched generically by the
# "1b. TOOL archetype agent-context init hooks" block below. It does not
# live here: base init names no specific tool (ADR-005 D12).

# =============================================================================
# THE BOOT DESCRIPTOR (ADR-031 D4) — sections 1b, 11 and 12 below all read it.
#
# /etc/rip-cage/boot.json is the one declarative file that says what starts
# inside this cage: daemons[], multiplexers[], tools[]. Its schema lives in the
# file's own _readme key and in one line of docs/reference/in-cage-daemon.md.
# It replaces the retired tools manifest's three baked artifacts (the
# multiplexer registry under /etc/rip-cage/multiplexers/,
# /etc/rip-cage/daemon-config.json, and /etc/rip-cage/tool-init-config.json).
#
# The loops below name NO tool (ADR-005 D12 FIRM) — every command they run comes
# out of the descriptor. A declaration missing a required field fails the boot
# loud, naming the field; that is a composition error the operator must fix, and
# is distinct from a daemon that starts and then fails its health check (still
# fail-WARN per ADR-005 D10).
# =============================================================================
_rc_boot_descriptor="${RC_BOOT_DESCRIPTOR:-/etc/rip-cage/boot.json}"


if [ -f "$_rc_boot_descriptor" ] && ! jq -e . "$_rc_boot_descriptor" >/dev/null 2>&1; then
  echo "[rip-cage] ERROR: boot descriptor ${_rc_boot_descriptor} is not valid JSON (ADR-001 fail-loud). A Dockerfile that edits it by hand should use rc-boot-merge instead." >&2
  exit 1
fi

# 1b. Per-tool agent-context init hooks (rip-cage-p35a.2, ADR-005 D7; re-homed
# onto the boot descriptor by rip-cage-ely4.11).
# Reads tools[].init from the boot descriptor. Each declared 'init' command runs
# ONCE at cage boot, in agent context (no sudo) — the generic per-recipe
# agent-context boot-contribution seam: a recipe can run boot-time setup here
# without rc or init-rip-cage.sh naming it (ADR-005 D12 — descriptor DATA only,
# no tool-name literal gates this loop). Distinct from a daemon 'start'
# (section 12), which launches a long-lived service, not a one-shot hook.
# FAIL-WARN on a failing init hook — cage still starts (ADR-005 D10 / ADR-001
# asymmetry: safety floor fails-closed, user tool contribution fails-warn).
if [[ -f "$_rc_boot_descriptor" ]] && command -v jq >/dev/null 2>&1; then
  _rc_tool_init_count=$(jq '(.tools // []) | length' "$_rc_boot_descriptor" 2>/dev/null || echo "0")
  for (( _rc_tii=0; _rc_tii<_rc_tool_init_count; _rc_tii++ )); do
    _rc_tool_init_entry=$(jq -c ".tools[${_rc_tii}]" "$_rc_boot_descriptor" 2>/dev/null)
    _rc_tool_init_name=$(_rc_boot_require "$_rc_tool_init_entry" "name" "tools" "$_rc_tii") || exit 1
    _rc_tool_init_cmd=$(jq -r '.init // ""' <<<"$_rc_tool_init_entry" 2>/dev/null)

    if [[ -z "$_rc_tool_init_cmd" ]]; then
      unset _rc_tool_init_entry _rc_tool_init_name _rc_tool_init_cmd
      continue
    fi

    echo "[rip-cage] TOOL '${_rc_tool_init_name}' init hook: running..."
    if eval "$_rc_tool_init_cmd"; then
      echo "[rip-cage] TOOL '${_rc_tool_init_name}' init hook: completed"
    else
      echo "[rip-cage] WARNING: TOOL '${_rc_tool_init_name}' init hook FAILED — cage continues without it." >&2
    fi
    unset _rc_tool_init_entry _rc_tool_init_name _rc_tool_init_cmd
  done
  unset _rc_tii _rc_tool_init_count
fi

# ssh-agent forwarding + key-filter socket wiring (ADR-017/018/022) retired
# at the msb cutover — git in cages authenticates over HTTPS + msb `--secret`
# instead (ADR-029 D3, rip-cage-f1qo S5). No agent socket is mounted or
# chowned here anymore.

# _rc_mount_holding PATH: prints the nearest mountpoint at PATH or at one of
# its ancestors below "/", and returns 0; returns 1 when none is. A path under
# such a mount may be a HOST directory, and init must never delete or replace
# one (rip-cage-f08b). /proc/mounts field 2, same predicate as _is_mountpoint
# below.
_rc_mount_holding() {
  local _p="$1"
  while [ -n "$_p" ] && [ "$_p" != "/" ]; do
    if awk -v p="$_p" '$2 == p { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
      printf '%s\n' "$_p"
      return 0
    fi
    # A relative path has no "/" left to strip; stop rather than spin.
    [ "${_p%/*}" != "$_p" ] || break
    _p="${_p%/*}"
  done
  return 1
}

# _rc_leave_mounted DEST: returns 0 and prints one WARNING when DEST sits at or
# under a cage-config mount -- a whole-~/.claude read-write mount makes
# settings.json and CLAUDE.md the HOST's own files, and init must never
# overwrite them (rip-cage-5fny). Returns 1 when DEST is cage-local.
_rc_leave_mounted() {
  local _rc_lm
  _rc_lm="$(_rc_mount_holding "$1")" || return 1
  echo "[rip-cage] WARNING: ${1/#\/home\/agent/\~} sits inside the cage-config mount ${_rc_lm}; leaving it in place, rc's write skipped"
  return 0
}

# Install settings template — merge with workspace project settings if present to
# preserve project-level mcpServers and hooks (rip-cage fields take precedence).
# Source is /workspace/.claude/settings.json, NOT ~/.claude/settings.json, so that
# re-running init on container resume doesn't re-merge rip-cage settings into
# themselves (which doubled hooks and caused a jq precedence crash).
mkdir -p ~/.claude
_rc_settings_cage_local=1
if _rc_leave_mounted /home/agent/.claude/settings.json; then
  _rc_settings_cage_local=0
elif [ -f /workspace/.claude/settings.json ]; then
  jq -s '
    .[0] as $project |
    .[1] as $rip_cage |
    $rip_cage
    | .mcpServers = (($project.mcpServers // {}) + ($rip_cage.mcpServers // {}))
    | .hooks = (
        (($project.hooks // {}) | to_entries) +
        (($rip_cage.hooks // {}) | to_entries)
        | group_by(.key)
        | map({key: .[0].key, value: (map(.value) | flatten)})
        | from_entries
      )
  ' /workspace/.claude/settings.json /etc/rip-cage/settings.json > /tmp/merged-settings.json
  mv /tmp/merged-settings.json ~/.claude/settings.json
else
  cp /etc/rip-cage/settings.json ~/.claude/settings.json
fi
[ "$_rc_settings_cage_local" = 1 ] && echo "[rip-cage] Settings installed"
# Operator taste keys (rip-cage-vgtv.5): only the floor allowlist's keys, only into
# the cage-local user-level file, never over a config-mounted settings.json.
if [ "$_rc_settings_cage_local" = 1 ]; then
  _rc_apply_preferences /home/agent/.rc-context/claude-preferences.json \
    /etc/rip-cage/preference-keys ~/.claude/settings.json
fi

# 2. Copy CLAUDE.md files (skip if source missing or empty)
mkdir -p ~/.claude
_rc_claude_md_cage_local=1
_rc_leave_mounted /home/agent/.claude/CLAUDE.md && _rc_claude_md_cage_local=0
if [ "$_rc_claude_md_cage_local" = 0 ]; then
  :
elif [ -f /home/agent/.rc-context/global-claude.md ] && [ -s /home/agent/.rc-context/global-claude.md ]; then
  cp /home/agent/.rc-context/global-claude.md ~/.claude/CLAUDE.md
  echo "[rip-cage] Global CLAUDE.md copied"
else
  # Start with an empty file so the cage-topology append below has something to
  # write to even when the host did not provide a global CLAUDE.md.
  : > ~/.claude/CLAUDE.md
  echo "[rip-cage] No global CLAUDE.md (using empty base)"
fi
# Append cage-authored network-topology section under fenced markers (ADR-016 D1).
# Idempotent: strip any prior cage-topology block before re-appending, so repeat
# `init-rip-cage.sh` runs across container resume do not stack duplicate sections.
if [ "$_rc_claude_md_cage_local" = 1 ] && [ -f /etc/rip-cage/cage-claude.md ]; then
  # Anchor marker regex at start-of-line so an agent or skill that quotes the
  # marker verbatim in unrelated content doesn't trigger the strip.
  awk '
    /^<!-- begin:rip-cage-topology -->/ { skip=1; next }
    /^<!-- end:rip-cage-topology -->/   { skip=0; next }
    !skip { print }
  ' ~/.claude/CLAUDE.md > /tmp/claude-md-base
  # Ensure a trailing blank line between host content and cage section.
  if [ -s /tmp/claude-md-base ]; then
    printf '\n' >> /tmp/claude-md-base
  fi
  cat /tmp/claude-md-base /etc/rip-cage/cage-claude.md > ~/.claude/CLAUDE.md
  rm -f /tmp/claude-md-base
  echo "[rip-cage] Cage-topology section appended to ~/.claude/CLAUDE.md"
fi
unset _rc_claude_md_cage_local
# BASE-INFRA (pi, rip-cage-p35a.3 audit): ADR-019 D3 (post-c1p.1/hhh.12):
# cage-topology for pi is surfaced via reference in ~/.claude/CLAUDE.md
# (cage-owned path) rather than appended to host AGENTS.md. Post-hhh.12:
# PI_CODING_AGENT_DIR points to container-local /home/agent/.pi/agent. This
# preserves the user's canonical dotpi files intact on the host.
# JUSTIFICATION: this one-line availability echo's own MESSAGE TEXT names
# the literal path /etc/rip-cage/cage-pi.md — the TOOL init hook-bounds
# validator (ADR-005 D11) fail-closed-rejects ANY init command referencing
# '/etc/rip-cage/' (lifecycle-interceptor pattern), even in inert prose. That
# static grep is a blunt safety-floor check, not a semantic one; reformulating
# the message to dodge it isn't worth the churn for a cosmetic echo. Stays
# base-infra.
if [ "${PI_CODING_AGENT_DIR:-}" = "/home/agent/.pi/agent" ]; then
  echo "[rip-cage] Cage-pi topology available at /etc/rip-cage/cage-pi.md (not appended to host AGENTS.md — container-local pi dir preserves host dotpi files intact)"
fi
if [ -f /home/agent/.rc-context/home-claude.md ] && [ -s /home/agent/.rc-context/home-claude.md ]; then
  cp /home/agent/.rc-context/home-claude.md ~/CLAUDE.md
  echo "[rip-cage] Home CLAUDE.md copied"
else
  echo "[rip-cage] No home CLAUDE.md (skipped)"
fi

# 3. Link skills and commands from host (staged via .rc-context/)
for _rc_asset in skills commands agents output-styles; do
  if [ -d "/home/agent/.rc-context/${_rc_asset}" ]; then
    # A cage config that mounts ~/.claude/<asset> itself, instead of at the
    # /home/agent/.rc-context/<asset> staging path the template uses, puts a
    # mountpoint here. rm -rf cannot remove a mountpoint, and on a writable
    # mount it would delete the HOST's files. Leave the config's mount in place
    # and skip the symlink.
    # A config that mounts a PARENT (the whole ~/.claude, read-write) makes
    # ~/.claude/<asset> a plain host directory inside that mount: same rule.
    if _rc_mount="$(_rc_mount_holding "/home/agent/.claude/${_rc_asset}")"; then
      if [ "$_rc_mount" = "/home/agent/.claude/${_rc_asset}" ]; then
        echo "[rip-cage] WARNING: ~/.claude/${_rc_asset} is mounted by the cage config; leaving it in place (to have init link it, point that mounts: row at /home/agent/.rc-context/${_rc_asset} instead)"
      else
        echo "[rip-cage] WARNING: ~/.claude/${_rc_asset} sits inside the cage-config mount ${_rc_mount}; leaving it in place, init's link of ${_rc_asset} from /home/agent/.rc-context skipped"
      fi
      continue
    fi
    # Remove any real directory that may exist — ln -sfn would nest inside it otherwise
    if [ -d ~/.claude/"${_rc_asset}" ] && [ ! -L ~/.claude/"${_rc_asset}" ]; then
      rm -rf ~/.claude/"${_rc_asset}"
    fi
    ln -sfn "/home/agent/.rc-context/${_rc_asset}" ~/.claude/"${_rc_asset}"
    echo "[rip-cage] ${_rc_asset} linked from host"
  fi
done
unset _rc_asset _rc_mount

# BASE-INFRA (pi, rip-cage-p35a.3 audit): 3b. Link pi substrate assets from
# host (staged via .rc-context/pi-*)
# DATA-DRIVEN table: stage_name:agent_subpath (NO per-agent if/elif branch — ADR-005 D12).
# For instruction-content assets (skills/prompts/roles/AGENTS.md/SYSTEM.md/APPEND_SYSTEM.md):
# symlink directly (skips gracefully when not present via the [ -e ] guard below).
# Pi launch extensions (e.g. the subagent extension) are no longer projected here —
# they are declared as manifest recipe fragments (mount + launch_args) and assembled
# by rc build into the pi shim (rip-cage-l72i.3, ADR-027 D3/D4); rc names no tool.
# ADR-027 D1: mounts are :ro (host→cage); symlinks here are cage-internal only.
# JUSTIFICATION: the mounts this loop consumes (.rc-context/pi-*) are rows in
# the cage's own config (rip-cage-1spv; rc adds none) — completely decoupled
# from whether the pi-recipe TOOL entry is composed in the cage's manifest.
# Relocating this loop into pi-recipe's 'init' hook would silently break
# substrate projection for any cage that has host pi substrate mounted but
# does not compose pi-recipe — a genuine cross-recipe/host-CLI coordination
# case the ADR-005 D7 invalidation clause names explicitly ("a boot step that
# genuinely requires cross-recipe coordination not expressible per-recipe").
# Stays base-infra.
for _pi_substrate in "pi-skills:skills" "pi-prompts:prompts" "pi-roles:roles" "pi-AGENTS.md:AGENTS.md" "pi-SYSTEM.md:SYSTEM.md" "pi-APPEND_SYSTEM.md:APPEND_SYSTEM.md"; do
  _pi_stage="/home/agent/.rc-context/${_pi_substrate%%:*}"
  _pi_dest="${PI_CODING_AGENT_DIR:-/home/agent/.pi/agent}/${_pi_substrate##*:}"
  if [ -e "${_pi_stage}" ] || [ -L "${_pi_stage}" ]; then
    # Same rule as step 3 (rip-cage-f08b): a dest at or under a mount may be
    # the host's own file; leave it alone rather than delete it.
    if _pi_mount="$(_rc_mount_holding "${_pi_dest}")"; then
      echo "[rip-cage] WARNING: pi ${_pi_dest} sits inside the cage-config mount ${_pi_mount}; leaving it in place, init's link of pi ${_pi_substrate##*:} from /home/agent/.rc-context skipped"
      continue
    fi
    # Remove any real dir/file that exists — ln -sfn would nest inside a dir otherwise
    if [ -e "${_pi_dest}" ] && [ ! -L "${_pi_dest}" ]; then
      echo "[rip-cage] pi: removing pre-existing real dir/file ${_pi_dest} before linking" >&2
      # shellcheck disable=SC2115  # safe: _pi_dest is a computed specific path, not a variable-empty accident
      rm -rf "${_pi_dest}"
    fi
    ln -sfn "${_pi_stage}" "${_pi_dest}"
    echo "[rip-cage] pi ${_pi_substrate##*:} linked from host"
  fi
done
unset _pi_substrate _pi_stage _pi_dest _pi_mount

# 4. Claude session persistence (rip-cage-dn2)
# Preferred path: ~/.claude/projects and ~/.claude/sessions are bind-mounted
# from the host, so sessions are visible to host tools (cass) and survive
# container destroy. Inside the container, Claude Code keys sessions by
# /workspace, so we symlink ~/.claude/projects/-workspace to the host's
# encoded project key (passed in via RC_HOST_PROJECT_KEY) to unify history
# with sessions started outside the cage.
#
# Fallback: when no bind mount is present (the cage config omits the
# template's ~/.claude/projects/<key> line -- rc appends none since rip-cage-mxr8 --
# or a cage from a pre-dn2 rc), fall back to the .claude-state volume.
_is_mountpoint() {
  # mountpoint(1) isn't guaranteed installed; /proc/mounts is. Field 2 escapes
  # space, tab, newline and backslash as octal (\040 ...): decode before
  # comparing. Optional 2nd arg: a mounts file (tests).
  MP="$1" awk 'BEGIN { p = ENVIRON["MP"] } { f = $2
      gsub(/\\040/, " ", f); gsub(/\\011/, "\t", f); gsub(/\\012/, "\n", f); gsub(/\\134/, "\\", f)
      if (f == p) { found=1; exit } }
    END { exit !found }' "${2:-/proc/mounts}"
}

# The template mounts only THIS project's key dir (ADR-027 D5), so the mountpoint
# to find is projects/<key>; a legacy config mounting the whole projects dir
# still counts.
if _is_mountpoint /home/agent/.claude/projects \
    || { [ -n "${RC_HOST_PROJECT_KEY:-}" ] && _is_mountpoint "/home/agent/.claude/projects/${RC_HOST_PROJECT_KEY}"; }; then
  echo "[rip-cage] Sessions persisted to host (~/.claude/projects bind-mounted)"
  if [ -n "${RC_HOST_PROJECT_KEY:-}" ]; then
    mkdir -p "/home/agent/.claude/projects/${RC_HOST_PROJECT_KEY}"
    # Symlink the container-side key (-workspace) to the host-side key so all
    # sessions for this project land in the same folder on the host.
    if [ ! -e /home/agent/.claude/projects/-workspace ] || [ -L /home/agent/.claude/projects/-workspace ]; then
      # `--` terminator: RC_HOST_PROJECT_KEY starts with `-` (encoded "/")
      ln -sfn -- "${RC_HOST_PROJECT_KEY}" /home/agent/.claude/projects/-workspace
      echo "[rip-cage] Linked -workspace → ${RC_HOST_PROJECT_KEY}"
    else
      echo "[rip-cage] Warning: /home/agent/.claude/projects/-workspace exists as a real directory — leaving alone to avoid clobbering data" >&2
    fi
  else
    echo "[rip-cage] Warning: RC_HOST_PROJECT_KEY unset — sessions will land under -workspace/ on host (not unified with host project key)" >&2
  fi
elif [ -d /home/agent/.claude-state ]; then
  sudo -n /usr/local/lib/rip-cage/own-agent-dir claude-state 2>/dev/null || true
  for dir in projects sessions; do
    # Under a whole-~/.claude mount these are the HOST's own dirs: sessions
    # already persist there, and a link would land inside them (rip-cage-5fny).
    _rc_leave_mounted "/home/agent/.claude/$dir" && continue
    mkdir -p /home/agent/.claude-state/$dir
    ln -sfn /home/agent/.claude-state/$dir ~/.claude/$dir
    echo "[rip-cage] Linked persistent $dir (legacy volume mode — sessions NOT on host)"
  done
fi

# 5. Verify hooks
# dcg binary is opt-in via examples/dcg recipe (rip-cage-wlwc.10 / ADR-025 D2).
# Warn-only when absent — a cage without the dcg recipe has no command-guard but
# containment still holds via other layers (egress firewall / msb net rules, etc.).
if [ ! -x /usr/local/bin/dcg ]; then
  echo "[rip-cage] INFO: DCG binary not found at /usr/local/bin/dcg — command-guard inactive (opt-in via examples/dcg recipe, ADR-025 D2)"
fi
# Verify dcg-guard wrapper + config ONLY when the dcg recipe is composed (binary present).
# When dcg is absent (recipe not composed) these artifacts do not exist — skip silently.
# When dcg IS composed: keep all checks fail-closed (ADR-025 D3/D5, ADR-001).
if [ -x /usr/local/bin/dcg ]; then
  # Verify dcg-guard wrapper (ADR-025 D3): must exist, be executable, and DCG_CONFIG must parse.
  # A missing/malformed DCG_CONFIG silently re-opens the user-layer config hole (ADR-025 D5).
  if [ ! -x /usr/local/lib/rip-cage/bin/dcg-guard ]; then
    echo "[rip-cage] ERROR: dcg-guard wrapper not found or not executable at /usr/local/lib/rip-cage/bin/dcg-guard" >&2
    exit 1
  fi
  if [ ! -f /usr/local/lib/rip-cage/dcg/config.toml ]; then
    echo "[rip-cage] ERROR: baked DCG_CONFIG not found at /usr/local/lib/rip-cage/dcg/config.toml — user-layer config hole remains open" >&2
    exit 1
  fi
  if ! python3 -c "import tomllib; tomllib.load(open('/usr/local/lib/rip-cage/dcg/config.toml','rb'))" 2>/dev/null; then
    echo "[rip-cage] ERROR: pinned DCG_CONFIG at /usr/local/lib/rip-cage/dcg/config.toml is malformed TOML — a bad config silently re-opens the user-layer config hole; refusing to start (ADR-025 D5 fail-closed)" >&2
    exit 1
  fi
  echo "[rip-cage] dcg-guard wrapper verified (CWD-anchor + pinned DCG_CONFIG active)"
fi
# NOTE: compound blocker removed in rip-cage-4r8 — DCG is chaining-robust.
# The python3 presence check moved to the floor probe's `python3` check
# (section 0) — one script owns the floor list (ADR-031 D5b).
echo "[rip-cage] Hooks verified"
# 5b. Verify pi-cage guard (dcg-gate.ts extension) — when dcg IS composed AND guard recipe is present.
# PI_CODING_AGENT_DIR=/home/agent/.pi/agent is set unconditionally by rc up for ALL cages.
# Post-rip-cage-wlwc.2.2: dcg-gate.ts is provisioned by the examples/dcg recipe (its
# Dockerfile.snippet), NOT baked into the base image. When dcg IS composed but dcg-gate.ts is
# absent, that is a valid user choice — warn-only, do not fail.
# When dcg IS composed AND dcg-gate.ts IS present: all checks are fail-closed (ADR-001, ADR-024).
# Ownership assertion (ADR-027 D1/D3, olen retired): guard wiring lives on its OWN
# separate root-owned load path /etc/rip-cage/pi/dcg-gate.ts — NOT inside extensions/.
# extensions/ is intentionally agent-owned (not root-owned; olen retired).
# Assert: dcg-gate.ts AND its parent /etc/rip-cage/pi are both root-owned so an agent
# cannot replace or shadow the guard (unix-dir-ownership invariant). Fail-closed (ADR-001).
if [ "${PI_CODING_AGENT_DIR:-}" = "/home/agent/.pi/agent" ]; then
  if [ -x /usr/local/bin/dcg ]; then
    if [ ! -f /etc/rip-cage/pi/dcg-gate.ts ]; then
      # dcg is composed but dcg-gate.ts is absent — user chose the no-guard pi recipe variant.
      # This is intentional and valid per ADR-027 D1/D3 (rc never forces the guard).
      echo "[rip-cage] INFO: DCG composed but dcg-gate.ts absent — pi running without command guard (no-guard composition; see examples/pi/README.md)"
    else
      _dcg_gate_owner=$(stat -c '%U' /etc/rip-cage/pi/dcg-gate.ts 2>/dev/null || true)
      if [ "${_dcg_gate_owner}" != "root" ]; then
        echo "[rip-cage] ERROR: /etc/rip-cage/pi/dcg-gate.ts is owned by '${_dcg_gate_owner}' (expected root) — guard is agent-writable and self-disablable; recipe Dockerfile must chown root:root (ADR-027 D1/D3)" >&2
        exit 1
      fi
      _dcg_pi_dir_owner=$(stat -c '%U' /etc/rip-cage/pi 2>/dev/null || true)
      if [ "${_dcg_pi_dir_owner}" != "root" ]; then
        echo "[rip-cage] ERROR: /etc/rip-cage/pi dir is owned by '${_dcg_pi_dir_owner}' (expected root) — agent can replace guard file via dir write; recipe Dockerfile must chown root:root (ADR-027 D1/D3, unix-dir-ownership)" >&2
        exit 1
      fi
      unset _dcg_gate_owner _dcg_pi_dir_owner
      if [ ! -x /usr/local/lib/rip-cage/bin/dcg-guard ]; then
        echo "[rip-cage] ERROR: dcg-guard wrapper missing — pi-cage guard cannot function (rip-cage-bl1)" >&2
        exit 1
      fi
      # rip-cage-sn1h: pi must launch through the base image's tool-launch-wrapper, the seam
      # that execs the boot descriptor's tools[pi].launch — where the dcg recipe's boot fragment
      # adds -e <dcg-gate>. The wrapper sits wherever npm installed pi (cage/Dockerfile copies it
      # to $(command -v pi); on this image that is /usr/bin/pi), so resolve the path here rather
      # than naming a directory (rip-cage-lli5). Shadowing via an earlier PATH entry in the
      # agent's interactive shell is the floor probe's path-resolution check, which ran above.
      # The wrapper loads the guard only if tools[pi].launch names it, so the launch line must
      # carry the word pair `-e /etc/rip-cage/pi/dcg-gate.ts` (jq splits it on whitespace; an
      # absent or empty launch fails closed). A later fragment that rewrites the pi entry
      # without the guard — the merge-order hazard in examples/pi/README.md — fails here.
      # OPEN by default (ADR-027 D1/D4, FIRM 2026-07-02; rip-cage-p35a.1): the launch does NOT
      # add --no-extensions — pi's own extension auto-discovery paths (/workspace/.pi/extensions/,
      # ~/.pi/agent/extensions/) stay live even with DCG composed. The accepted residual
      # ("vector-b": a prompt-injected pi writing a bypass extension into an auto-loaded path)
      # is knowingly accepted in this default; --no-extensions is a documented LOCKED opt-in
      # (see examples/dcg/README.md), not something this check enforces.
      # Ownership + mode: root-owned and not group/other-writable, so the agent cannot swap it
      # for an unwrapped pi call.
      _pi_launch=$(command -v pi 2>/dev/null || true)
      if [ -z "${_pi_launch}" ] || [ ! -x "${_pi_launch}" ]; then
        echo "[rip-cage] ERROR: pi launch wrapper missing — 'pi' is not on PATH as an executable, so pi would launch without the DCG guard extension load (rip-cage-sn1h)" >&2
        exit 1
      fi
      if ! cmp -s "${_pi_launch}" /usr/local/lib/rip-cage/tool-launch-wrapper; then
        echo "[rip-cage] ERROR: pi at ${_pi_launch} is not the base image's launch wrapper (/usr/local/lib/rip-cage/tool-launch-wrapper) — pi would launch without the DCG guard extension load (rip-cage-sn1h)" >&2
        exit 1
      fi
      _pi_wrapper_owner=$(stat -L -c '%U' "${_pi_launch}" 2>/dev/null || true)
      if [ "${_pi_wrapper_owner}" != "root" ]; then
        echo "[rip-cage] ERROR: pi wrapper at ${_pi_launch} is owned by '${_pi_wrapper_owner}' (expected root) — agent could replace it to bypass the DCG guard extension load (rip-cage-sn1h)" >&2
        exit 1
      fi
      _pi_wrapper_mode=$(stat -L -c '%a' "${_pi_launch}" 2>/dev/null || echo 7777)
      if [ $(( 0${_pi_wrapper_mode} & 022 )) -ne 0 ]; then
        echo "[rip-cage] ERROR: pi wrapper at ${_pi_launch} has mode ${_pi_wrapper_mode} (group/other-writable) — agent could rewrite it to bypass the DCG guard extension load (rip-cage-sn1h)" >&2
        exit 1
      fi
      # Literal path, never ${RC_BOOT_DESCRIPTOR}: the wrapper reads this fixed file, so an
      # env override here would verify a descriptor pi never reads.
      _pi_desc=/etc/rip-cage/boot.json
      _pi_loads_gate=$(jq -r '((((.tools // []) | map(select(.name == "pi")) | first | .launch) // "") | [splits("\\s+")]) as $w | any(range(0; ($w | length) - 1); $w[.] == "-e" and $w[. + 1] == "/etc/rip-cage/pi/dcg-gate.ts")' "${_pi_desc}" 2>/dev/null || true)
      if [ "${_pi_loads_gate}" != "true" ]; then
        _pi_launch_cmd=$(jq -r '((.tools // []) | map(select(.name == "pi")) | first | .launch) // ""' "${_pi_desc}" 2>/dev/null || true)
        echo "[rip-cage] ERROR: ${_pi_desc} tools[pi].launch ('${_pi_launch_cmd}') does not carry '-e /etc/rip-cage/pi/dcg-gate.ts' — pi would launch without the DCG guard extension (rip-cage-sn1h). Keep that pair in your own pi launch line." >&2
        exit 1
      fi
      echo "[rip-cage] pi-cage guard verified (dcg-gate.ts + /etc/rip-cage/pi root-owned; dcg-guard present; pi at ${_pi_launch} is the root-owned, not group/other-writable launch wrapper; ${_pi_desc} tools[pi].launch carries -e /etc/rip-cage/pi/dcg-gate.ts)"
      unset _pi_launch _pi_wrapper_owner _pi_wrapper_mode _pi_desc _pi_loads_gate _pi_launch_cmd
    fi
  fi
fi

# 6. Set git identity
git config --global user.name "${GIT_AUTHOR_NAME:-Rip Cage Agent}"
git config --global user.email "${GIT_AUTHOR_EMAIL:-agent@rip-cage.local}"
echo "[rip-cage] Git identity: $(git config user.name) <$(git config user.email)>"

# 7. Project toolchain provisioning (mise)
#    No-op unless /workspace declares tools via .tool-versions / .mise.toml / .nvmrc / etc.
if [ -r /workspace ]; then
  _toolfiles=(.mise.toml mise.toml .tool-versions .nvmrc .node-version .python-version .ruby-version rust-toolchain.toml go.mod)
  _found_tool=""
  for f in "${_toolfiles[@]}"; do
    if [ -f "/workspace/$f" ]; then _found_tool="$f"; break; fi
  done
  # package.json triggers mise only when it declares packageManager or engines.node —
  # most Node projects without these fields should not incur a mise install.
  # jq is always present (installed in Dockerfile) — no grep fallback needed.
  if [ -z "$_found_tool" ] && [ -f /workspace/package.json ]; then
    if jq -e '.packageManager or .engines.node' /workspace/package.json >/dev/null 2>&1; then
      _found_tool="package.json (packageManager/engines.node)"
    fi
  fi
  if [ -n "$_found_tool" ]; then
    echo "[rip-cage] Toolchain: detected /workspace/$_found_tool — running mise install"
    # Ensure cache volume is writable by agent — guard on actual ownership mismatch to
    # avoid a recursive chown on every boot once the shared cache grows large.
    if [ ! -L /home/agent/.local/share/mise ] \
       && [ "$(stat -c %U /home/agent/.local/share/mise 2>/dev/null)" != "agent" ]; then
      sudo -n /usr/local/lib/rip-cage/own-agent-dir mise 2>/dev/null || true
    fi
    # Fail-loud on install errors so the agent sees them; but don't block container start —
    # a broken lockfile shouldn't render the whole cage unusable.
    if (cd /workspace && mise install 2>&1 | tee /tmp/mise-install.log); then
      echo "[rip-cage] Toolchain: mise install complete"
    else
      echo "[rip-cage] WARNING: mise install failed (see /tmp/mise-install.log). Toolchain may be unavailable." >&2
    fi
  else
    echo "[rip-cage] Toolchain: no tool-version files detected — skipping"
  fi
  unset _toolfiles _found_tool
fi

# 7a. Host-bridge preflight probe (ADR-016 D2; rip-cage-woox).
# Resolution order + preset-honoring logic lives in _rc_probe_host_bridge, at
# the top of this file (extracted so a host-side test can unit-test it with
# a stubbed resolver — see tests/test-cage-host-bridge-probe.sh). A pre-set
# $CAGE_HOST_ADDR (rc up already computed the right value — _up_prepare_docker_mounts in cli/up.sh)
# is honored verbatim, never overwritten. Otherwise probes
# host.microsandbox.internal first, then the legacy Docker/OrbStack bridge
# names; if none resolve, falls back to the literal `host.microsandbox.internal`
# and logs a WARNING — agents will discover it doesn't reach anything when
# they try to use it. This matches the fallback contract in
# /etc/rip-cage/cage-claude.md ("set by init; falls back to literal ...").
# /etc/rip-cage/cage-env, which every interactive shell and multiplexer pane
# sources, is written BEFORE init by rc as guest root (root:root 0444,
# share/rip-cage/guest-cage-env.sh, rip-cage-73qm) with the same value; init
# only checks it agrees and injects the value into Claude's settings.json.

# NOTE: deliberately not `_cage_host_addr="$(_rc_probe_host_bridge)"` --
# command substitution forks a subshell, and _rc_probe_host_bridge's
# _RC_HOST_BRIDGE_STATUS side-channel write would be lost when that subshell
# exits (verified: the same trap the unit test's _run_probe helper avoids).
# Route stdout through a temp file instead so the plain (non-subshelled)
# function call runs in this shell and the status write survives.
_cage_host_bridge_tmp="$(mktemp /tmp/host-bridge-addr.XXXXXX)"
_rc_probe_host_bridge > "$_cage_host_bridge_tmp"
_cage_host_addr="$(cat "$_cage_host_bridge_tmp")"
rm -f "$_cage_host_bridge_tmp"
unset _cage_host_bridge_tmp
_cage_probe_status="$_RC_HOST_BRIDGE_STATUS"
case "$_cage_probe_status" in
  preset)
    echo "[rip-cage] Host bridge: $_cage_host_addr (preset by rc up)"
    ;;
  resolved)
    echo "[rip-cage] Host bridge: $_cage_host_addr"
    ;;
  fallback-literal)
    : # _rc_probe_host_bridge already emitted the WARNING on stderr
    ;;
esac
if ! grep -qxF "export CAGE_HOST_ADDR=\"$_cage_host_addr\"" /etc/rip-cage/cage-env 2>/dev/null; then
  echo "[rip-cage] WARNING: /etc/rip-cage/cage-env does not set CAGE_HOST_ADDR=$_cage_host_addr (rc writes it as root before init; a cage started outside rc up has none), so interactive shells will not see it" >&2
fi
export CAGE_HOST_ADDR="$_cage_host_addr"
# Inject into merged settings.json so Claude-Code-spawned Bash tool calls
# inherit $CAGE_HOST_ADDR without relying on an interactive shell. Fail-loud
# (per ADR-001) if jq fails — a silent skip here produces a settings.json
# that doesn't match cage-env, which the safety-stack test will also catch.
if [ "$_rc_settings_cage_local" = 1 ] && [ -f ~/.claude/settings.json ]; then
  _cage_settings_tmp="$(mktemp /tmp/settings-with-env.XXXXXX)"
  if jq --arg v "$_cage_host_addr" \
        '.env = ((.env // {}) + {CAGE_HOST_ADDR: $v})' \
        ~/.claude/settings.json > "$_cage_settings_tmp"; then
    mv "$_cage_settings_tmp" ~/.claude/settings.json
    echo "[rip-cage] CAGE_HOST_ADDR injected into settings.json ($_cage_probe_status)"
  else
    rm -f "$_cage_settings_tmp"
    echo "[rip-cage] WARNING: failed to inject CAGE_HOST_ADDR into settings.json (jq error)" >&2
  fi
  unset _cage_settings_tmp
fi
unset _cage_host_addr _cage_probe_status _RC_HOST_BRIDGE_STATUS _rc_settings_cage_local

# R4: synthesised seed ~/.claude/.claude.json.seed (rip-cage-p1p, rip-cage-vwka,
# rip-cage-p4ss.8)
# MUST run BEFORE the first `claude` invocation below -- when the examples/claude
# recipe is composed (its boot.json launch entry routes /usr/bin/claude, the
# generic tool-launch-wrapper, through the recipe's session wrapper), that wrapper
# seeds the default session from this seed, so it has to exist before
# `claude --version`. If the recipe is not composed, the seed is written but
# unused by the wrapper (benign); the base image clears the bypass accept dialog
# through settings.json instead (rip-cage-jimf).
#
# The seed is ALWAYS synthesised here and never derived from the host's
# ~/.claude.json: that file holds user-scope mcpServers tokens, account metadata
# and per-project history, and the guest never sees it (ADR-027 D5 floor row;
# `rc up` refuses a config that mounts it). The synthesis is deliberately minimal
# and non-credential-shaped -- no oauthAccount / claudeAiOauth fields. Proven
# sufficient 2026-07-06: {"hasCompletedOnboarding": true, "theme": "dark"} makes
# interactive claude skip the theme+login onboarding wall (the login screen needs
# a browser OAuth flow; the secret-injected token already auths the API path).
# R4b below adds the /workspace trust answer (rip-cage-7812).
#
# Rewritten on EVERY boot, so a cage created while the host file was still
# mounted (its seed copied from that file) holds the synthesised seed from its
# first boot without the mount; R4b rebuilds ~/.claude/.claude.json from it in
# the same boot. A seed a mount provides (_rc_leave_mounted) is the operator's.
if _rc_leave_mounted /home/agent/.claude/.claude.json.seed; then
  :
else
  cat > ~/.claude/.claude.json.seed <<'RIPCAGE_SEED_EOF'
{"hasCompletedOnboarding": true, "theme": "dark"}
RIPCAGE_SEED_EOF
  echo "[rip-cage] Synthesized minimal ~/.claude/.claude.json.seed (onboarding skip; the host Claude config is never read, rip-cage-p4ss.8)"
fi

# R4b: writable global config for claude (rip-cage-jimf.9). The image sets
# CLAUDE_CONFIG_DIR=/home/agent/.claude, so claude reads ~/.claude/.claude.json,
# a writable copy built here (the host ~/.claude.json is never mounted,
# rip-cage-p4ss.8). Build it from the synthesised seed plus two startup answers:
# hasSeenAutoDefaultNudge:true (the "Make auto mode your default
# permission mode?" nudge) and projects["/workspace"].hasTrustDialogAccepted:true
# (the workspace-trust dialog, which a host seed without that key would otherwise
# show on every boot; rip-cage-7812, ADR-024 accepts the /workspace key collapse).
# Rewritten on EVERY boot (create and resume), which also replaces any content a
# pre-p4ss.8 cage held here. Must precede the first `claude` call below.
# jq or mktemp failure must not break boot or drop onboarding: fall back to the
# seed verbatim, or leave the file as it is.
if _rc_leave_mounted /home/agent/.claude/.claude.json; then
  # ~/.claude is the operator's own mount (or holds this file): init writes nothing
  # there (ADR-019 D3). The image points claude at this dir, so an absent
  # .claude.json means claude starts unconfigured (onboarding). Say so, with the
  # operator-side remedy.
  if [ ! -s /home/agent/.claude/.claude.json ]; then
    echo "[rip-cage] WARNING: /home/agent/.claude/.claude.json is absent and ~/.claude is a cage-config mount, so claude (CLAUDE_CONFIG_DIR=/home/agent/.claude) starts unconfigured (onboarding). Remedy: in this cage's config mounts, replace the whole ~/.claude mount with the template's two session lines (~/.claude/projects/<project key> and ~/.claude/sessions/<cage>); init then writes a working .claude.json into the cage's own ~/.claude. The host ~/.claude.json is never mounted (rip-cage-p4ss.8)" >&2
  fi
elif [ -s ~/.claude/.claude.json.seed ]; then
  if _rc_cj_tmp="$(mktemp ~/.claude/.claude.json.XXXXXX)"; then
    if jq '.hasSeenAutoDefaultNudge = true | .projects["/workspace"].hasTrustDialogAccepted = true' ~/.claude/.claude.json.seed > "$_rc_cj_tmp" 2>/dev/null && [ -s "$_rc_cj_tmp" ]; then
      mv -f "$_rc_cj_tmp" ~/.claude/.claude.json
      echo "[rip-cage] Wrote ~/.claude/.claude.json from the seed + hasSeenAutoDefaultNudge + /workspace trust (claude's config, rip-cage-jimf.9, rip-cage-7812)"
    else
      echo "[rip-cage] WARNING: could not add hasSeenAutoDefaultNudge and the /workspace trust to the seed (jq failed); copying the seed verbatim -- the auto-mode nudge and the workspace-trust dialog may show" >&2
      if ! { cp ~/.claude/.claude.json.seed "$_rc_cj_tmp" && mv -f "$_rc_cj_tmp" ~/.claude/.claude.json; }; then
        rm -f "$_rc_cj_tmp"
      fi
    fi
  else
    echo "[rip-cage] WARNING: mktemp failed in ~/.claude; ~/.claude/.claude.json not rewritten this boot -- the auto-mode nudge and the workspace-trust dialog may show" >&2
  fi
  unset _rc_cj_tmp
fi

# 8. Verify Claude Code
if ! claude --version > /dev/null 2>&1; then
  echo "[rip-cage] ERROR: claude --version failed" >&2
  exit 1
fi
echo "[rip-cage] Claude Code $(claude --version) ready"

# BASE-INFRA (pi, rip-cage-p35a.3 audit): 9. Pi verify
# JUSTIFICATION: pi is npm-installed UNCONDITIONALLY in the base Dockerfile
# (not manifest-gated, independent of whether the pi-recipe TOOL entry is
# composed) — this check verifies that floor invariant and must run
# regardless of pi-recipe composition. It is also fail-CLOSED (FATAL, exit 1)
# while the TOOL 'init' boot-hook seam (rip-cage-p35a.2, ADR-005 D7) is
# fail-WARN by design ("cage still starts" — ADR-005 D10 asymmetry): the
# init-hook mechanism cannot express hard-fail semantics, and gating this
# check on pi-recipe composition would silently drop floor verification for
# any cage that doesn't compose pi-recipe even though the Dockerfile still
# bakes pi. Stays base-infra.
if command -v pi >/dev/null 2>&1; then
    # pi --version writes the version to stderr, not stdout (pi 0.73.x), so a bare
    # $(pi --version) captures nothing and renders a double-space. Capture via 2>&1
    # so the version shows (rip-cage-igm).
    echo "[rip-cage] pi $(pi --version 2>&1) ready"
else
    echo "[rip-cage] FATAL: pi not found in image" >&2
    exit 1
fi

# Check auth (warn only, do not fail — ADR-004 D3).
# rip-cage-ely4.7.17: the possession path (a mounted Claude credentials file)
# is retired, no fallback — ADR-031 D1/D5(a) non-possession is the only
# mechanism now. CLAUDE_CODE_OAUTH_TOKEN carries the msb --secret placeholder
# for the CCTOK binding (share/rip-cage/cage.yaml.template); ANTHROPIC_API_KEY
# is the alternate API-key flow. Neither being set is the only "no auth" case
# left to warn on — there is no credentials file to check for anymore.
if [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] && [ -z "${ANTHROPIC_API_KEY:-}" ]; then
  echo "[rip-cage] WARNING: No auth found (CLAUDE_CODE_OAUTH_TOKEN and ANTHROPIC_API_KEY both unset)" >&2
  echo "[rip-cage]   On the host: run 'rc auth' (checks \$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK), or put ANTHROPIC_API_KEY in an 'rc up --env-file'" >&2
fi

# 10. Initialize beads
# Storage mode was determined at top of script from metadata.json.
# For server mode: BEADS_DOLT_SERVER_MODE and HOST are exported; port is re-read by bd wrapper.
# For embedded mode: no server env vars; bd uses in-process Dolt on the bind mount.
if [ -d /workspace/.beads ]; then
  # Fix bind-mount permissions — host may have 0750, bd expects 0700
  chmod 700 /workspace/.beads 2>/dev/null || true
  if [ -n "${BEADS_DOLT_SERVER_MODE:-}" ]; then
    echo "[rip-cage] Beads: connecting to host Dolt server at ${BEADS_DOLT_SERVER_HOST} (port via wrapper)"
  else
    echo "[rip-cage] Beads: using embedded Dolt on bind mount"
  fi
  if bd prime 2>/tmp/bd-prime.log; then
    echo "[rip-cage] Beads initialized"
  else
    echo "[rip-cage] WARNING: bd prime failed (non-fatal). See /tmp/bd-prime.log" >&2
  fi
fi

# NOTE: the firewall-env / mediator-CA-trust-env machinery this comment used
# to describe (init-firewall.sh, init-mediator.sh, NODE_EXTRA_CA_CERTS
# threading) retired with the deleted in-cage engine (ADR-029 D2). A composed
# (opt-in) mediator recipe or msb's own primitives own CA trust threading now.

# Same pattern for cage-env (CAGE_HOST_ADDR) so interactive shells and multiplexer
# panes inherit the host-bridge hostname (ADR-016 D2). Guard greps for the
# path of the appended line, not $CAGE_HOST_ADDR — the appended line sources
# the file and does not contain the variable name, so a variable-name grep
# would fail on every resume and duplicate the source line indefinitely.
if [[ -f /etc/rip-cage/cage-env ]]; then
  if ! grep -q '/etc/rip-cage/cage-env' /home/agent/.zshrc 2>/dev/null; then
    # Source via file to pick up future re-probes without needing another append.
    echo '[ -f /etc/rip-cage/cage-env ] && source /etc/rip-cage/cage-env' \
      >> /home/agent/.zshrc
  fi
fi

# 10b. THE INIT HOOK FOLDER (rip-cage-n7kw.3; contract: ADR-027 D3, "Evolved in
# place 2026-12-09", and the cage-image skill). A recipe adds a boot step by
# COPYing one executable into /etc/rip-cage/init.d; init names none of them.
#   order      file name, byte order (LC_ALL=C); dotfiles, directories and
#              non-executable files are skipped
#   privilege  the agent, no sudo of its own; root only via the floor's
#              exact-argv sudo grants (ADR-002 D12)
#   failure    exit 0 ok; exit 100 refuses the boot (init exits 1 naming the
#              hook, no later hook runs); any other exit is one WARNING and the
#              loop goes on (ADR-005 D10)
#   variables  RC_WORKSPACE, RC_BOOT_DESCRIPTOR, RC_MULTIPLEXER, exported to
#              every hook; each hook is its own process, so one hook's exports
#              never reach the next
#   resume     runs on every init, i.e. every resume: a hook must be idempotent
# Placed after the generic steps and before the multiplexer and daemons start,
# so a hook can prepare what they launch. The floor probe has already checked
# the folder and every hook in it are not agent-writable.
_rc_run_init_hooks() {
  local _dir="$1" _hook _name _code
  local LC_ALL=C
  [ -d "$_dir" ] || return 0
  for _hook in "$_dir"/*; do
    _name="${_hook##*/}"
    [ -f "$_hook" ] || continue
    if [ ! -x "$_hook" ]; then
      echo "[rip-cage] init hook ${_name}: not executable, skipped"
      continue
    fi
    echo "[rip-cage] init hook ${_name}: running..."
    _code=0
    RC_WORKSPACE=/workspace \
      RC_BOOT_DESCRIPTOR="$_rc_boot_descriptor" \
      RC_MULTIPLEXER="${RC_MULTIPLEXER:-none}" \
      "$_hook" </dev/null || _code=$?
    case "$_code" in
      0) echo "[rip-cage] init hook ${_name}: completed" ;;
      100)
        echo "[rip-cage] ERROR: init hook ${_name} refused the boot (exit 100). Fix what it names, or remove the hook from the image, and rebuild." >&2
        return 1
        ;;
      *) echo "[rip-cage] WARNING: init hook ${_name} failed (exit ${_code}) — cage continues without it." >&2 ;;
    esac
  done
}
_rc_run_init_hooks /etc/rip-cage/init.d || exit 1

# 11. Multiplexer-server lifecycle (rip-cage-1f59.1 / rip-cage-61al.3; re-homed
# onto the boot descriptor by rip-cage-ely4.11)
# RC_MULTIPLEXER is threaded in by cmd_up via -e RC_MULTIPLEXER=<value>.
# Valid values: none, or any name declared in the descriptor's multiplexers[].
_rc_mux="${RC_MULTIPLEXER:-none}"
case "$_rc_mux" in
  none)
    # No multiplexer server — plain terminal semantics.
    echo "[rip-cage] multiplexer=none: no multiplexer server started"
    ;;
  *)
    _rc_mux_entry=""
    if [ -f "$_rc_boot_descriptor" ]; then
      _rc_mux_entry=$(jq -c --arg n "$_rc_mux" '((.multiplexers // []) | map(select(.name == $n)) | first) // empty' "$_rc_boot_descriptor" 2>/dev/null || echo "")
    fi
    if [ -z "$_rc_mux_entry" ]; then
      echo "[rip-cage] ERROR: multiplexer '${_rc_mux}' is not declared in ${_rc_boot_descriptor} (ADR-001 fail-loud). Add a multiplexers[] entry for '${_rc_mux}' to the descriptor fragment your Dockerfile merges (see examples/${_rc_mux}/), rebuild the image, or launch with RC_MULTIPLEXER=none." >&2
      exit 1
    fi
    _rc_mux_index=$(jq -r --arg n "$_rc_mux" '((.multiplexers // []) | map(.name) | index($n))' "$_rc_boot_descriptor" 2>/dev/null)
    # attach is required too: a multiplexer nobody can attach to is a dead end,
    # and the host side (rc up) resolves it from this same entry.
    _rc_boot_require "$_rc_mux_entry" "attach" "multiplexers" "$_rc_mux_index" >/dev/null || exit 1
    _rc_mux_start=$(_rc_boot_require "$_rc_mux_entry" "start" "multiplexers" "$_rc_mux_index") || exit 1
    echo "[rip-cage] multiplexer=${_rc_mux}: running start command..."
    sh -c "$_rc_mux_start"
    echo "[rip-cage] multiplexer=${_rc_mux}: start command completed"
    unset _rc_mux_entry _rc_mux_start _rc_mux_index
    ;;
esac
unset _rc_mux

# 12. IN-CAGE DAEMON lifecycle block (rip-cage-4c5.5; re-homed onto the boot
# descriptor by rip-cage-ely4.11)
#
# Read daemons[] from the boot descriptor (see the block above section 11).
# The per-entry steps live on _rc_start_daemons, near the top of this file.
#
# Supervisor model: init-script-start (NOT host-exec), fork+PID-parse+fail-warn;
# an entry with restart: always gets a supervising subshell (rip-cage-vpxk).
# PID file: /tmp/rip-cage-daemon-<name>.pid (transient, cage-lifetime).
if [[ -f "$_rc_boot_descriptor" ]] && command -v jq >/dev/null 2>&1; then
  _rc_start_daemons "$_rc_boot_descriptor"
fi
unset _rc_boot_descriptor

# 13. Hand init's leftover page cache back to the host (rip-cage-ky99). A
# default, not floor: the step is its own image file, so an operator's
# `RUN rm /usr/local/lib/rip-cage/drop-init-cache` (as USER root) turns it off.
if [ -x /usr/local/lib/rip-cage/drop-init-cache ]; then
  /usr/local/lib/rip-cage/drop-init-cache
fi

echo "[rip-cage] Initialization complete"

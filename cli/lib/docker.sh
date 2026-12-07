#!/usr/bin/env bash
# cli/lib/docker.sh -- extracted from rc (behavior-preserving decomposition, rip-cage-gto1).
# NOTE: sourced by the rc shim; must NOT set -euo pipefail (shim owns strict mode once).


# _run_with_timeout SECS CMD... — run CMD with a hard timeout, in seconds.
# macOS bash 3.2 compatible (no `timeout(1)` / `gtimeout` host dependency —
# coreutils is not in the BSD base, see _probe_tcp for the same constraint).
# Returns 124 on timeout (matches GNU coreutils `timeout` convention).
# stdout/stderr of CMD pass through; safe to use inside command substitution.
_run_with_timeout() {
  local secs=$1; shift
  "$@" &
  local pid=$!
  # Elapsed and limit in centiseconds. The poll starts at 10 ms and backs off
  # to 100 ms: a flat 100 ms first sleep made every quick call (most of them)
  # cost 0.1 s (rip-cage-1as6.34). The limit is unchanged.
  local elapsed=0 step=1
  local limit=$(( secs * 100 ))
  while (( elapsed < limit )); do
    if ! kill -0 "$pid" 2>/dev/null; then
      local rc=0
      wait "$pid" 2>/dev/null || rc=$?
      return "$rc"
    fi
    sleep "0.$(printf '%02d' "$step")"
    elapsed=$(( elapsed + step ))
    (( step < 10 )) && step=$(( step * 2 > 10 ? 10 : step * 2 ))
  done
  kill -TERM "$pid" 2>/dev/null || true
  sleep 0.2
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  return 124
}


# _docker_is_rootless — true when the docker endpoint is a per-user socket
# (rootless docker). Reads DOCKER_HOST, else the current context's endpoint
# (`docker context inspect` reads local files and never calls the daemon, so
# it is safe when the daemon is down). Bounded by _run_with_timeout.
_docker_is_rootless() {
  local _host="${DOCKER_HOST:-}"
  if [[ -z "$_host" ]]; then
    _host=$(_run_with_timeout 2 docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null) || _host=""
  fi
  case "$_host" in
    unix://*/run/user/*/docker.sock) return 0 ;;
    unix://"${XDG_RUNTIME_DIR:-/nonexistent-xdg}"/docker.sock) return 0 ;;
  esac
  return 1
}

# _docker_start_hint — the "how to start the daemon" command shared by
# check_docker and `rc doctor --host` (rip-cage-apgq).
_docker_start_hint() {
  if _docker_is_rootless; then
    echo "systemctl --user start docker"
  else
    echo "sudo systemctl start docker"
  fi
}

# _docker_usable — exit 0 iff docker is installed and its daemon answers
# `docker info` within RC_DOCKER_PREFLIGHT_TIMEOUT seconds. Silent, never
# exits: `rc up` uses it to decide whether docker's image store can be read at
# all, and boots msb's cached image without it (rip-cage-sygz.4). Where docker
# is REQUIRED, call check_docker, which says why it is missing.
_docker_usable() {
  command -v docker &>/dev/null || return 1
  _run_with_timeout "${RC_DOCKER_PREFLIGHT_TIMEOUT:-3}" docker info >/dev/null 2>&1
}

# check_docker — verifies docker is installed and the daemon is responsive.
#
# A wedged daemon (e.g. OrbStack VM stuck mid-boot — socket file present but
# the process never replies) used to hang every rc subcommand forever because
# `docker info` had no bounded wait. The preflight now caps that at
# RC_DOCKER_PREFLIGHT_TIMEOUT seconds (default 3) and surfaces a structured
# DOCKER_DAEMON_UNREACHABLE error.
#
# ADR-001 explicitly excludes "transient infrastructure errors" from its
# fail-loud remit, but a clear actionable error is still the right behavior
# (a silent hang would be the worst possible UX).
check_docker() {
  if ! command -v docker &>/dev/null; then
    if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
      json_error "docker is required but not installed. Install Docker Desktop: https://docs.docker.com/get-docker/" "DOCKER_NOT_INSTALLED"
    fi
    echo "Error: 'docker' is required but not installed." >&2
    echo "  Install Docker Desktop: https://docs.docker.com/get-docker/" >&2
    exit 1
  fi
  local _preflight_timeout="${RC_DOCKER_PREFLIGHT_TIMEOUT:-3}"
  local _info_rc=0
  _run_with_timeout "$_preflight_timeout" docker info >/dev/null 2>&1 || _info_rc=$?
  if [[ "$_info_rc" -eq 0 ]]; then
    return 0
  fi
  local _msg
  if [[ "$_info_rc" -eq 124 ]]; then
    _msg="Docker daemon is unresponsive (no reply within ${_preflight_timeout}s). The daemon process may be alive but wedged. Try: 'orb restart' (OrbStack) or restart Docker Desktop, then retry. (Override the wait via RC_DOCKER_PREFLIGHT_TIMEOUT.)"
  else
    _msg="Docker daemon is not reachable (docker info exited $_info_rc). Start Docker Desktop / OrbStack, or run: $(_docker_start_hint)"
  fi
  if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
    json_error "$_msg" "DOCKER_DAEMON_UNREACHABLE"
  fi
  echo "Error: $_msg" >&2
  exit 1
}


#!/usr/bin/env bash
# cli/doctor.sh -- extracted from rc (behavior-preserving decomposition, rip-cage-gto1).
# NOTE: sourced by the rc shim; must NOT set -euo pipefail (shim owns strict mode once).


# _doctor_host — daemon/runtime-level diagnostic (no container required).
#
# rip-cage-rj68 (S6): reports BOTH docker (needed for `rc build`) AND msb
# (every other cage verb) reachability, with the same bounded-timeout discipline the preflights
# use. Intentionally bypasses check_docker/check_msb (the dispatcher skips
# both for `rc doctor --host`), because the whole point of this mode is to
# tell the user *why* everything else is failing — exiting silently from
# the preflight would defeat the purpose. Overall exit status is non-zero
# if EITHER runtime is unreachable (either one being down breaks some rc
# verb).
_doctor_host() {
  local _t="${RC_DOCKER_PREFLIGHT_TIMEOUT:-3}"
  local _docker_path _docker_installed=1
  if ! _docker_path=$(command -v docker 2>/dev/null); then
    _docker_installed=0
  fi
  local _rc=0 _daemon_status
  if [[ "$_docker_installed" -eq 0 ]]; then
    _rc=127
    _daemon_status="FAIL — docker CLI not installed"
  else
    _run_with_timeout "$_t" docker info >/dev/null 2>&1 || _rc=$?
    if [[ "$_rc" -eq 0 ]]; then
      _daemon_status="OK — daemon reachable within ${_t}s"
    elif [[ "$_rc" -eq 124 ]]; then
      _daemon_status="FAIL — daemon unresponsive (no reply within ${_t}s; likely wedged)"
    else
      _daemon_status="FAIL — docker info exited $_rc"
    fi
  fi

  local _msb_t="${RC_MSB_PREFLIGHT_TIMEOUT:-5}"
  local _msb_path _msb_installed=1
  if ! _msb_path=$(command -v msb 2>/dev/null); then
    _msb_installed=0
  fi
  local _msb_rc=0 _msb_status _msb_version_raw=""
  if [[ "$_msb_installed" -eq 0 ]]; then
    _msb_rc=127
    _msb_status="FAIL — msb CLI not installed"
  else
    _msb_version_raw=$(_run_with_timeout "$_msb_t" msb --version 2>/dev/null) || _msb_rc=$?
    if [[ "$_msb_rc" -eq 0 ]]; then
      _msb_status="OK — reachable within ${_msb_t}s"
    elif [[ "$_msb_rc" -eq 124 ]]; then
      _msb_status="FAIL — unresponsive (no reply within ${_msb_t}s)"
    else
      _msb_status="FAIL — msb --version exited $_msb_rc"
    fi
  fi

  # rip-cage-mssj: installed msb version against the floor `rc up` enforces.
  local _msb_version="" _msb_version_status _msb_floor_bad=0
  if [[ "$_msb_rc" -ne 0 ]]; then
    _msb_version_status="n/a — msb not reachable (floor ${RC_MSB_MIN_VERSION})"
  else
    local _verdict
    _verdict=$(_msb_version_verdict "$_msb_version_raw")
    case "$_verdict" in
      ok\ *)
        _msb_version="${_verdict#* }"
        _msb_version_status="OK — ${_msb_version} (floor ${RC_MSB_MIN_VERSION})"
        ;;
      below\ *)
        _msb_version="${_verdict#* }"
        _msb_floor_bad=1
        _msb_version_status="FAIL — ${_msb_version} is below the floor ${RC_MSB_MIN_VERSION}; rc up refuses (${RC_MSB_FLOOR_ISSUE})"
        ;;
      *)
        _msb_floor_bad=1
        _msb_version_status="FAIL — could not read a version from 'msb --version' (floor ${RC_MSB_MIN_VERSION}); rc up refuses"
        ;;
    esac
  fi

  # rip-cage-iq8m: msb's active backend; rc up refuses any but local.
  local _msb_backend="" _msb_backend_status _msb_backend_bad=0
  if [[ "$_msb_rc" -ne 0 ]]; then
    _msb_backend_status="n/a — msb not reachable"
  else
    _msb_backend=$(_msb_backend_verdict)
    if [[ "$_msb_backend" == "local" ]]; then
      _msb_backend_status="OK — local"
    else
      _msb_backend_bad=1
      _msb_backend_status="FAIL — rc up refuses: $(_msb_backend_refusal "$_msb_backend")"
    fi
  fi

  # rip-cage-j86: prerequisite checks — yq and global config (non-fatal; surface
  # fresh-device gaps at once instead of discovering them one rc up at a time).
  local _yq_path _yq_status
  if _yq_path=$(command -v yq 2>/dev/null); then
    _yq_status="OK — ${_yq_path}"
  else
    _yq_status="WARNING — yq not found on PATH (install: brew install yq / mikefarah releases binary — apt's yq is incompatible)"
  fi
  # There is no global config to check any more (ADR-031 D2). What a
  # fresh device still needs before its first `rc up` is the protected-paths
  # list — the mount-side floor, which fails the launch closed when it cannot
  # be read. Report which copy rc would use.
  local _protected_path _global_cfg_status
  if _protected_path=$(_protected_paths_resolve 2>/dev/null); then
    if [[ -r "$_protected_path" ]]; then
      _global_cfg_status="OK — protected paths: ${_protected_path}"
    else
      _global_cfg_status="ERROR — protected-paths list at ${_protected_path} is not readable; every rc up will refuse to launch"
    fi
  else
    _global_cfg_status="ERROR — no protected-paths list found; every rc up will refuse to launch"
  fi

  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    jq -nc \
      --arg scope "host" \
      --arg daemon "$_daemon_status" \
      --argjson rc "$_rc" \
      --argjson timeout "$_t" \
      --arg docker_path "${_docker_path:-}" \
      --arg msb "$_msb_status" \
      --argjson msb_rc "$_msb_rc" \
      --arg msb_path "${_msb_path:-}" \
      --arg msb_version "$_msb_version" \
      --arg msb_floor "$RC_MSB_MIN_VERSION" \
      --arg msb_backend "$_msb_backend_status" \
      --arg yq "$_yq_status" \
      --arg global_config "$_global_cfg_status" \
      '{scope: $scope, daemon: $daemon, docker_info_rc: $rc, timeout_seconds: $timeout, docker_path: $docker_path, msb: $msb, msb_rc: $msb_rc, msb_path: $msb_path, msb_version: $msb_version, msb_floor: $msb_floor, msb_backend: $msb_backend, yq: $yq, global_config: $global_config}'
  else
    printf "Scope:        host (daemon/runtime liveness)\n"
    printf "Docker path:  %s\n" "${_docker_path:-<not installed>}"
    printf "Daemon:       %s\n" "$_daemon_status"
    printf "msb path:     %s\n" "${_msb_path:-<not installed>}"
    printf "msb:          %s\n" "$_msb_status"
    printf "msb version:  %s\n" "$_msb_version_status"
    printf "msb backend:  %s\n" "$_msb_backend_status"
    printf "yq:           %s\n" "$_yq_status"
    printf "Global config: %s\n" "$_global_cfg_status"
    if [[ "$_docker_installed" -eq 0 ]]; then
      printf "\nRemedy: install Docker Desktop or OrbStack — https://docs.docker.com/get-docker/\n"
    elif [[ "$_rc" -ne 0 ]]; then
      printf "\nRemedy: 'orb restart' (OrbStack) or restart Docker Desktop, then retry.\n"
      [[ "$_rc" -ne 124 ]] && printf "Remedy (Linux): %s\n" "$(_docker_start_hint)"
    fi
    if [[ "$_msb_installed" -eq 0 ]]; then
      printf "\nRemedy: install msb — https://github.com/microsandbox/microsandbox\n"
    elif [[ "$_msb_rc" -ne 0 ]]; then
      printf "\nRemedy: msb is unresponsive — check the msb agent process, then retry.\n"
    elif [[ "$_msb_floor_bad" -eq 1 ]]; then
      printf "\nRemedy: 'msb update' (it restarts running cages).\n"
    fi
  fi
  if [[ "$_rc" -ne 0 || "$_msb_rc" -ne 0 || "$_msb_floor_bad" -eq 1 || "$_msb_backend_bad" -eq 1 ]]; then
    exit 1
  fi
}


# _doctor_bd_version_compare <host_version_raw> <cage_version_raw>
#
# rip-cage-2cks D3: host-vs-cage bd version-skew comparator for `rc doctor`.
# Extracts the numeric x.y.z from each raw `bd --version` string (ignoring a
# trailing build-provenance suffix like "(dev)" or "(Homebrew)" — comparing
# on provenance would WARN on every single cage, since the in-cage bd is
# a release binary and the host bd is whatever the operator's package
# manager shipped; that's noise, not skew) and echoes exactly one of:
#   ok <host_norm> <cage_norm>     -- numeric versions match
#   warn <host_norm> <cage_norm>   -- numeric versions differ
#   skip <reason>                  -- one or both strings didn't parse
#
# Deliberately never returns "fail": a bare version mismatch does not by
# itself prove the store won't parse (rip-cage-aq70's actual symptom) — that
# invariant belongs to the workspace-resolution check. This function is pure
# string logic so it's unit-testable without docker (test-doctor-version-skew.sh).
_doctor_bd_version_compare() {
  local host_raw="$1" cage_raw="$2"
  local host_norm cage_norm
  host_norm=$(echo "$host_raw" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  cage_norm=$(echo "$cage_raw" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
  if [[ -z "$host_norm" || -z "$cage_norm" ]]; then
    echo "skip could-not-parse-version (host='${host_raw}' cage='${cage_raw}')"
    return
  fi
  if [[ "$host_norm" == "$cage_norm" ]]; then
    echo "ok $host_norm $cage_norm"
  else
    echo "warn $host_norm $cage_norm"
  fi
}


# _doctor_dead_file_mounts <name>
#
# rip-cage-uben: generic dead-handle detection for single-FILE msb mounts: the
# host source is still there but the in-cage path no longer resolves. Docker
# bind mounts did this whenever a host tool replaced the file by rename (write
# tmp + mv over), because the mount tracked the old inode.
#
# msb on Linux/KVM does NOT (measured 2026-12-24, msb 0.8.5, x86_64,
# rip-cage-9mbw): after an mv-replace on the host, a running guest reads the
# new content of a single-file mount at once, `:ro` or not. macOS/HVF is not
# measured, so the probe stays as a cheap check; it never assumes the hazard,
# it only asks whether the destination is alive now.
#
# DIRECTORY-sourced mounts are skipped up front (no msb-exec probe issued, no
# stat storm): they recover by themselves. In the same measurement a file
# replaced by mv inside a mounted directory read as missing (ENOENT) in the
# guest for about 2 seconds, then as the new content. Everything else (regular
# file, socket, or a host path that no longer
# exists at all) gets exactly one msb-exec destination probe
# (`_msb_exec ... -- test -e`, the probe is msb-side).
#
# DESTINATION-FIRST predicate (rip-cage-uben live-negative-control fix,
# 2026-07-06): the in-cage DESTINATION is probed BEFORE looking at the host
# source's type/existence, and a healthy destination is reported HEALTHY
# UNCONDITIONALLY — regardless of what the host source looks like. This
# matters because some legitimate mounts (the ssh-agent-forwarding socket,
# `/run/host-services/ssh-auth.sock` on macOS/OrbStack) have a host source
# path that is NEVER host-visible at all — OrbStack materializes it only
# inside the container's mount namespace — yet the mount works perfectly
# in-cage. Checking host-source-existence FIRST (the original shape) treated
# every one of those as "source missing" and WARNed on every single healthy
# macOS cage forever: exactly the cry-wolf desensitization the ops docs warn
# about. Only once the destination is confirmed DEAD do we look at the host
# source to give an honest, differentiated diagnosis.
#
# Enumerates ALL bind mounts on the container (not hardcoded to any one
# path; the possession-era credentials-file mounts this once covered are
# retired, no fallback, rip-cage-ely4.7.17). Prints one line per finding:
#   "HEALTHY <dst>"            — in-cage destination resolves. Reported
#                                regardless of host source state (missing,
#                                socket, or regular file all count as
#                                healthy here) — a working mount is never a
#                                fault.
#   "DEAD <dst>"               — destination dead; host source IS a regular
#                                file. Cause unknown: msb on Linux survives
#                                a host rename-replace, macOS is not
#                                measured. Actionable. (A seed-sibling class that keyed
#                                on one agent's file naming was deleted,
#                                rip-cage-n7kw.16.1: its only producer is a
#                                file protected-paths refuses to mount.)
#   "DEAD_OTHER <dst> <src>"   — destination dead; host source exists but is
#                                NOT a regular file (socket, FIFO, etc.).
#   "MISSING <dst> <src>"      — destination dead; host source does not
#                                exist at ALL (deleted, not renamed).
#   "UNREADABLE"               — msb inspect gave no readable mount list; the
#                                only line printed.
# Directory-sourced mounts print nothing (skipped before any probe).
#
# Pure enumeration only — never aborts on a dead handle (a probe, not a
# guard); always exits 0, matching
# cmd_doctor's existing convention that only container-not-found aborts.
# rip-cage-rj68 (S6): REWRITTEN onto msb. `msb inspect NAME --format json`'s
# `.config.mounts[]` array carries `type` ("Bind"/"Tmpfs"/...), `host`, and
# `guest` fields (msb-side counterparts to docker's `.Mounts[].Type`/
# `.Source`/`.Destination`) — only `type == "Bind"` entries have a `host`
# field at all (Tmpfs/other mount kinds don't), so this filters on
# `.host != null` as the msb-side "is this a host-path bind mount"
# predicate, matching the prior `select(.Type == "bind")` intent.
_doctor_dead_file_mounts() {
  local name="$1"
  local mounts_json
  # Could not look is not "nothing to look at" (rip-cage-r69f.11).
  mounts_json=$(_msb_inspect_json "$name" 2>/dev/null | jq -ce '.config | objects | .mounts // []' 2>/dev/null) \
    || { echo "UNREADABLE"; return 0; }

  local src dst
  while IFS=$'\t' read -r src dst; do
    [[ -z "$src" || -z "$dst" ]] && continue
    if [[ -d "$src" ]]; then
      # Directory-sourced bind mount — the dentry re-resolves; immune to
      # this bug class. Skip WITHOUT probing (no stat storm).
      continue
    fi
    if _msb_exec "$name" -- test -e "$dst" >/dev/null 2>&1; then
      # Destination resolves in-cage — healthy, full stop. Do NOT look at
      # the host source at all here: a host source that isn't host-visible
      # (ssh-agent socket magic paths) with a WORKING mount is not a fault.
      echo "HEALTHY ${dst}"
      continue
    fi
    # Destination is dead. Only now classify by host source state.
    if [[ -f "$src" ]]; then
      echo "DEAD ${dst}"
    elif [[ -e "$src" ]]; then
      echo "DEAD_OTHER ${dst} ${src}"
    else
      echo "MISSING ${dst} ${src}"
    fi
  done < <(printf '%s' "$mounts_json" | jq -r '.[]? | select(.host != null) | [.host, .guest] | @tsv' 2>/dev/null)
}


# _doctor_format_dead_mounts <name> <source_path>
#
# Renders _doctor_dead_file_mounts' raw findings into the doctor probe
# display string (OK/WARN/FAIL, matching the convention of the other live
# probes in cmd_doctor). Kept separate from the raw enumerator so it's
# independently unit-testable (test-doctor-dead-mount.sh stubs docker and
# calls each helper directly — no live cage / no full cmd_doctor stub surface
# needed).
_doctor_format_dead_mounts() {
  local name="$1" src_path="$2"
  local raw
  raw=$(_doctor_dead_file_mounts "$name")

  if [[ -z "$raw" ]]; then
    echo "OK — no single-file bind mounts to check"
    return
  fi
  if [[ "$raw" == "UNREADABLE" ]]; then
    echo "WARN — could not check: msb inspect gave no readable mount list for this cage"
    return
  fi

  local dead_list=() dead_other_list=() missing_list=() healthy_count=0
  local line
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    case "$line" in
      DEAD_OTHER\ *) dead_other_list+=("${line#DEAD_OTHER }") ;;
      DEAD\ *) dead_list+=("${line#DEAD }") ;;
      MISSING\ *) missing_list+=("${line#MISSING }") ;;
      HEALTHY\ *) healthy_count=$((healthy_count + 1)) ;;
    esac
  done <<< "$raw"

  if [[ ${#dead_list[@]} -gt 0 ]]; then
    local joined
    joined=$(printf '%s, ' "${dead_list[@]}")
    joined="${joined%, }"
    echo "FAIL — dead handle(s): ${joined} (cause unknown; on macOS possibly a host rename-replace, not measured; fix: rc up --replace ${src_path:-<path>} to re-bind)"
  elif [[ ${#dead_other_list[@]} -gt 0 ]]; then
    local ojoined
    ojoined=$(printf '%s, ' "${dead_other_list[@]}")
    ojoined="${ojoined%, }"
    echo "WARN — mount destination unreachable, host source exists but is not a regular file (socket/FIFO/other): ${ojoined}"
  elif [[ ${#missing_list[@]} -gt 0 ]]; then
    local mjoined
    mjoined=$(printf '%s, ' "${missing_list[@]}")
    mjoined="${mjoined%, }"
    echo "WARN — mount source no longer exists on host: ${mjoined} (deleted, not renamed)"
  else
    echo "OK — ${healthy_count} single-file mount(s) healthy"
  fi
}


# _doctor_secret_env_targets CONF — one TAB-separated "ENVVAR<TAB>SECRET" line
# per env: entry in CONF whose value carries a declared secret's placeholder
# (`$` then MSB_<SECRET>, the token msb substitutes on the wire). A
# lookalike with more name characters after <SECRET> binds nothing. Returns 2 when CONF cannot be read or
# parsed, or yq is missing (nothing was checked).
_doctor_secret_env_targets() {
  local _conf="$1" _names _env _var _val _s _rest _ph _dollar='$'
  command -v yq &>/dev/null || return 2
  [[ -r "$_conf" ]] || return 2
  _names=$(yq -r '.secrets // {} | keys | .[]' "$_conf" 2>/dev/null) || return 2
  _env=$(yq -r '.env // {} | to_entries | .[] | .key + "	" + (.value | tostring)' "$_conf" 2>/dev/null) || return 2
  while IFS=$'\t' read -r _var _val; do
    [[ "$_var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    while IFS= read -r _s; do
      [[ -n "$_s" ]] || continue
      _rest="$_val"
      _ph="${_dollar}MSB_${_s}"
      while [[ "$_rest" == *"$_ph"* ]]; do
        _rest="${_rest#*"$_ph"}"
        if [[ ! "$_rest" =~ ^[A-Za-z0-9_] ]]; then
          printf '%s\t%s\n' "$_var" "$_s"
          continue 3
        fi
      done
    done <<<"$_names"
  done <<<"$_env"
  return 0
}

# _doctor_format_auth_probe <name>
#
# The in-cage auth probe, generic (rip-cage-n7kw.16.1, ADR-031 D3): rc names
# no agent's variable. It reads this cage's config (the rc.cage-conf label
# `rc up` stamps), takes every env: line that carries a declared secret's
# placeholder (_doctor_secret_env_targets), and checks each such variable is
# set in the guest. The shipped template's CCTOK login is one instance.
# n/a when the config binds no secret
# to an env var (a cage that passes a key with --env-file has nothing to
# check here); WARN when the config cannot be read.
_doctor_format_auth_probe() {
  local name="$1" _conf _targets _rc=0 _var _s _ok="" _bad=""
  _conf=$(_msb_label "$name" "rc.cage-conf" 2>/dev/null || true)
  if [[ -z "$_conf" ]]; then
    echo "WARN — cannot tell which env vars carry a secret: the cage has no rc.cage-conf label (created before it existed; rc up --replace stamps it)"
    return
  fi
  _targets=$(_doctor_secret_env_targets "$_conf") || _rc=$?
  if [[ $_rc -ne 0 ]]; then
    echo "WARN — cannot tell which env vars carry a secret: ${_conf} is unreadable, does not parse, or yq is missing"
    return
  fi
  if [[ -z "$_targets" ]]; then
    echo "n/a — config binds no secret to an env var"
    return
  fi
  while IFS=$'\t' read -r _var _s; do
    # shellcheck disable=SC2016 # deliberately single-quoted: expands inside the GUEST shell, not the host
    if _msb_exec "$name" -- sh -c '[ -n "$(printenv "$1")" ]' sh "$_var" >/dev/null 2>&1; then
      _ok+="${_ok:+, }${_var}"
    else
      _bad+="${_bad:+, }${_var} (secret ${_s})"
    fi
  done <<<"$_targets"
  if [[ -n "$_bad" ]]; then
    echo "FAIL — not set in-cage: ${_bad}; the config binds a secret to it (likely fix: rc up --replace, so the cage picks up the config's env: lines)"
  else
    echo "OK — ${_ok} present (msb --secret placeholder, non-possession)"
  fi
}

# _doctor_format_host_auth_probe NAME — the host-side counterpart to
# _doctor_format_auth_probe: what would `rc auth` say right now? Loops every
# secret NAME's config declares through _auth_check_conf_secrets (cli/auth.sh),
# the same check `rc auth` and `rc up` run, so the probe and the live verb never
# drift. Never prints a secret value.
#
# n/a when the config declares no secrets (an API-key cage has no secret file
# by design, so it never reads FAIL). Also n/a, but saying "could not check"
# and why (rip-cage-r69f.11), when there is no config to read: the
# `rc.cage-conf` label `rc up` stamps at create time (cli/up.sh) is missing,
# the file is gone or unreadable, or yq is not installed. FAIL names the first
# bad secret.
_doctor_format_host_auth_probe() {
  local name="$1"
  local _conf _rc=0
  _conf=$(_msb_label "$name" "rc.cage-conf" 2>/dev/null || true)
  if [[ -z "${_conf}" ]]; then
    echo "n/a — could not check: the cage records no config path (label rc.cage-conf missing or unreadable)"
    return
  elif [[ ! -r "${_conf}" ]]; then
    echo "n/a — could not check: the cage's config ${_conf} is missing or unreadable"
    return
  elif ! command -v yq &>/dev/null; then
    echo "n/a — could not check: yq is not installed"
    return
  fi
  _auth_check_conf_secrets "${_conf}" || _rc=$?
  if [[ $_rc -eq 2 ]]; then
    echo "FAIL — cannot read secrets: ${_conf} is unreadable or its YAML does not parse"
  elif [[ $_rc -eq 0 && -z "$_AUTH_CHECKED_NAMES" ]]; then
    echo "n/a — config declares no secrets"
  elif [[ $_rc -eq 0 ]]; then
    echo "OK — ${_AUTH_CHECKED_NAMES} (0600 files or exported)"
  else
    echo "FAIL — $(_auth_secret_fail_message "$_AUTH_BAD_NAME" "$_AUTH_SECRET_REASON" | head -1)"
  fi
}


# _doctor_format_transcript_persistence_probe NAME
#
# rip-cage-aa4t, generic since rip-cage-n7kw.16.3: reports whether every state
# dir this cage's image declares (boot descriptor tools[].state, where a recipe
# lists its tool's session dirs) is host-bound on
# the live cage, via _cage_state_host_bound (cli/up.sh). The cage CONFIG
# declares those mounts (rc appends nothing), so "not host-bound" names a
# config that lacks the row, or an old cage predating it.
# WARN, never FAIL: the cage works; it just cannot survive a cold recreate
# (`rc up --replace`) without losing that state (_up_warn_transcript_loss
# warns on that path and proceeds). "Couldn't check" (msb inspect or the
# image's descriptor unreadable) is INFO, not WARN -- a transient hiccup must
# not read as "this cage lost persistence". An image that lists tools but
# declares no state (likely built before tools[].state, whose boot steps may keep
# state on the overlay) is WARN naming rc build (review R1). Shape advice specific to one tool
# (a whole-tool-dir mount, a legacy whole-dir row) is that recipe's boot step's
# to print, not rc's.
_doctor_format_transcript_persistence_probe() {
  local name="$1"
  local _tp_rc=0 _tp_dirs
  _cage_state_host_bound "$name" || _tp_rc=$?
  case "$_tp_rc" in
    0)
      if [[ -n "${_UP_STATE_DECLS:-}" ]]; then
        echo "OK — every state dir the image declares is host-bound (persists across a recreate): $(cut -f2 <<<"$_UP_STATE_DECLS" | paste -sd' ' -)"
      else
        echo "OK — the image declares no agent state dirs (boot descriptor tools[].state), so a recreate has nothing declared to lose"
      fi
      ;;
    1)
      _tp_dirs=$(awk -F'\t' '{print $2 " (" $1 ")"}' <<<"$_RC_STATE_UNBOUND" | paste -sd',' - | sed 's/,/, /g')
      echo "WARN — declared state is NOT host-bound on this cage: ${_tp_dirs}; add a host mount row for each to its config (the cage-config skill writes them; the shipped template carries the default image's), then 'rc up --replace' to gain persistence — that recreate warns loudly first, because it would lose the state now on the cage's overlay"
      ;;
    3)
      echo "WARN — $(_up_state_undeclared_msg "${_UP_STATE_DECLS_IMG:-}")"
      ;;
    *)
      echo "INFO — could not determine whether the declared state dirs are host-bound (msb inspect or the image's boot descriptor could not be read)"
      ;;
  esac
}


_doctor_format_posture_probe() {
  local name="$1"
  local cfg_json
  cfg_json=$(_msb_inspect_json "$name") || { echo "INFO — could not read posture (msb inspect failed)"; return; }
  local default_egress rule_count
  default_egress=$(jq -r '.config.network.policy.default_egress // "unknown"' <<<"$cfg_json" 2>/dev/null)
  rule_count=$(jq -r '.config.network.policy.rules // [] | length' <<<"$cfg_json" 2>/dev/null)
  # rip-cage-xnoq: each of the three reads of the log below sets log_unread when
  # `msb logs` fails, so a log that was not read never reports as "no denial".
  local denied log_unread=""
  denied=$(_msb_denied_domains_from_trace_log "$name" 2>/dev/null) || log_unread=1
  local denied_summary="none observed"
  if [[ -n "$log_unread" ]]; then
    denied_summary="unknown — could not read the cage's log (msb logs failed)"
  fi
  if [[ -n "$denied" ]]; then
    # THE FIX-HINT NAMES THE LINE TO ADD (ADR-031 D2/D3). It used to classify
    # each denied domain against a merged effective config, because a host
    # could already be reachable through a layer the operator was not looking
    # at. With one unmerged config file there is no other layer to be
    # surprised by: the cage config's own `network.allow` list is the whole
    # answer, so the hint is the exact line to paste into it.
    #
    # THE NAME IS THE CAGE'S CHOICE (rip-cage-p4ss.11): any process in the cage
    # can look up any name, so a paste-ready line is offered only for a plain
    # hostname, and the summary says who asked. Anything else is shown
    # sanitized, with no line.
    local _cage_conf
    _cage_conf=$(_msb_label "$name" "rc.cage-conf" 2>/dev/null || true)
    local _d _parts=()
    while IFS= read -r _d; do
      [[ -z "$_d" ]] && continue
      if [[ -z "$(printf '%s' "$_d" | LC_ALL=C tr -d 'A-Za-z0-9.-')" ]]; then
        _parts+=("${_d} (add \"${_d}:tcp:443\" under network.allow)")
      else
        _parts+=("$(_rc_sanitize "$_d") (not a plain hostname, so no line is offered)")
      fi
    done <<<"$denied"
    local IFS_SAVE="$IFS"; IFS=','; denied_summary="${_parts[*]}"; IFS="$IFS_SAVE"
    denied_summary="${denied_summary}  [the cage asked for these names: check you know a host before you add it]"
    if [[ -n "$_cage_conf" ]]; then
      denied_summary="${denied_summary}  [config: ${_cage_conf} — then: rc up --replace]"
    fi
  fi

  # rip-cage-vuhm: msb 0.7.3+ strict hostname checking. A config that binds no
  # secret and leaves network.strict unset gets name-allowed HTTPS hosts cut at
  # the TLS handshake; msb logs it at debug (`TCP egress denied by strict
  # hostname <rule> sni="<host>" dst=...`, <rule> being msb's own word), a different stage from the DNS miner
  # above. The fix is a config line, NOT a network.allow entry (the host is
  # already allowed), so it gets its own clause. The JSON log embeds the quotes
  # as \", hence the optional backslash.
  local strict_hosts strict_clause=""
  strict_hosts=$(set -o pipefail; msb logs "$name" --source system --json 2>/dev/null \
    | { grep -oE 'TCP egress denied by strict hostname [a-z]+ sni=[^ ]*' || true; } \
    | sed -E 's/.*sni=\\?"?([^\\" ]*).*/\1/' \
    | awk 'NF && !seen[$0]++' | paste -sd, - | sed 's/,/, /g') || log_unread=1
  if [[ -n "$strict_hosts" ]]; then
    strict_clause="; STRICT-HOSTNAME: msb cut TLS to already-allowed host(s) ${strict_hosts} (no secret is bound and network.strict is unset; the host needs no network.allow line) — fix: put \"strict: false\" under network: in the cage config, or bind a secret, then rc up --replace (docs/reference/egress.md#strict-hostname-checking-msb-073)"
  fi

  # rip-cage-jlu4: secret-violation clause — a SEPARATE mined list,
  # presented as a WARNING, never folded into the denied-domain fix-hint
  # above (allowlisting a caught exfil-attempt host would defeat the guard
  # that just blocked it; see _msb_secret_violations_from_trace_log's header).
  #
  # rip-cage-l176: a block toward a host on that secret's OWN allow list is not
  # a misdirection. msb ties an address to a name only for the DNS answer's TTL
  # and checks the tie once per new connection (microsandbox#2311); when the
  # cage config also carries a broad address rule (a group or CIDR), nothing
  # renews the tie, and a client dialing from its own DNS cache gets the
  # placeholder blocked toward the right host. It is told apart by the allow
  # list msb inspect reports for the secret. Anything doctor cannot match
  # (no list, another secret's host) keeps the cautious label.
  local violations violation_clause="" tie_clause=""
  violations=$(_msb_secret_violations_from_trace_log "$name" 2>/dev/null) || log_unread=1
  local status_prefix="OK" unread_clause=""
  [[ -n "$strict_hosts" ]] && status_prefix="WARN"
  if [[ -n "$log_unread" ]]; then
    status_prefix="WARN"
    unread_clause="; LOG-UNREAD: msb logs failed, so denied hosts, secret violations and strict-hostname cuts may be missing here (msb logs ${name} --source system shows the error)"
  fi
  if [[ -n "$violations" ]]; then
    status_prefix="WARN"
    local _own_hosts
    _own_hosts=$(jq -r '.config.network.secrets.secrets // [] | .[]
        | .env_var as $s | (.allowed_hosts // [])[] | (if type == "object" then .exact // empty else . end)
        | select(type == "string") | [ascii_downcase, $s] | @tsv' <<<"$cfg_json" 2>/dev/null || true)
    local _vh _vhl _vs _vparts=() _tparts=()
    while IFS=$'\t' read -r _vh _vs; do
      [[ -z "$_vh" ]] && continue
      _vhl=$(tr '[:upper:]' '[:lower:]' <<<"$_vh")
      if [[ -n "$_vs" ]] && grep -qxF "${_vhl}"$'\t'"${_vs}" <<<"$_own_hosts"; then
        _tparts+=("${_vh} (secret ${_vs})")
      elif [[ " ${_vparts[*]:-} " != *" ${_vh} "* ]]; then
        _vparts+=("$_vh")
      fi
    done <<<"$violations"
    local IFS_SAVE2="$IFS"; IFS=','; local violation_hosts="${_vparts[*]:-}" tie_hosts="${_tparts[*]:-}"; IFS="$IFS_SAVE2"
    if [[ -n "$violation_hosts" ]]; then
      violation_clause="; SECRET-VIOLATION: blocked credential misdirection toward ${violation_hosts} (this is a CAUGHT exfil attempt, NOT an allowlist candidate — allowlisting it would convert a caught exfil into an allowed one)"
    fi
    if [[ -n "$tie_hosts" ]]; then
      tie_clause="; SECRET-HOST-TIE: msb blocked a secret toward its own allowed host ${tie_hosts} — a false block, nothing left the cage: msb forgot which name the address belongs to once its DNS answer aged out (microsandbox#2311), which happens when the cage config also has a broad address rule and the client dials from its own DNS cache. The host needs no network.allow line. Fix: keep the DNS-cache line the shipped config template carries under env: (share/rip-cage/cage.yaml.template, marked microsandbox#2311) in the cage config, then rc up --replace (docs/reference/egress.md#a-secret-blocked-toward-its-own-host)"
    fi
  fi

  # rip-cage-ffmc: static note, ALWAYS present. msb logs nothing at the
  # TCP-connect stage for this class -- no trace-log line exists to key
  # a proactive fix-hint off of, per
  # _msb_denied_domains_from_trace_log's header in cli/lib/msb_runtime.sh.
  # True on both msb 0.6.4 and 0.6.18 -- this is a log-visibility gap, not
  # a client-symptom fact. A port-scoped denial against an already-ALLOWED
  # domain is therefore invisible to the miner above. Through msb 0.6.9
  # that was also the only client-side tell (immediate connection-refused
  # here vs. a fake-accepted hang for a full host denial); as of msb
  # 0.6.18 (rip-cage-6v34.9) a full host denial ALSO refuses immediately,
  # so an instant client-side failure alone no longer distinguishes the
  # two -- this list's absence is the remaining tell.
  local port_note="; NOTE: a port-scoped denial on an already-allowed domain will NOT appear above (msb logs nothing at the TCP-connect stage) — it still surfaces client-side as an immediate connection-refused, but so does a full host denial as of msb 0.6.18, so that alone no longer distinguishes the two; check the host's allowed port in the cage config's network.allow (default tcp:443)"

  echo "${status_prefix} — net-default=${default_egress}, ${rule_count} allow-rule(s); recently denied: ${denied_summary}${violation_clause}${tie_clause}${strict_clause}${unread_clause}${port_note}"
}


# _doctor_format_host_tools JSON -- the human "Host tools" section from the
# host_tools object _host_tools_doctor_state built (ADR-032 D7). The JSON arm
# embeds the same object, so the two arms cannot disagree.
_doctor_format_host_tools() {
  local _j="$1" _declared _gs _gp _stopped _drift _lerr
  _declared=$(jq -r '.declared' <<<"$_j")
  _gs=$(jq -r '.gatekeeper.state' <<<"$_j")
  _gp=$(jq -r '.gatekeeper.pid // empty' <<<"$_j")
  _stopped=$(jq -r '.gatekeeper.cage_stopped' <<<"$_j")
  if [[ "$_declared" != "true" ]]; then
    echo "Host tools: none declared"
  else
    echo "Host tools:"
    jq -r '.tools[] | "  \(.name)", (.verbs[] | "    \(.name)  (timeout \(.timeout)s)" + (if .possession_mode then "  [possession-mode: the reply may carry a credential]" else "" end))' <<<"$_j"
    echo "  $(jq -r '.sentence' <<<"$_j")"
  fi
  case "$_gs" in
    alive)
      if [[ "$_stopped" == "true" ]]; then
        echo "  gatekeeper : alive (pid ${_gp}); the cage is stopped, and the gatekeeper restarts on rc up"
      else
        echo "  gatekeeper : alive (pid ${_gp})"
      fi ;;
    dead)
      echo "  gatekeeper : dead (pid ${_gp}); the pid file names no live gatekeeper of this cage, so host-tool calls get no answer until rc up restarts it" ;;
    *)
      [[ "$_declared" == "true" ]] && echo "  gatekeeper : not running (no pid file)" ;;
  esac
  _drift=$(jq -r '.presence_drift // empty' <<<"$_j")
  [[ -n "$_drift" ]] && echo "  drift      : $(_host_tools_drift_text "$_drift")"
  _lerr=$(jq -r '.load_error // empty' <<<"$_j")
  if [[ -n "$_lerr" ]]; then
    echo "  drift      : declaration changed; rc up --replace applies it (rc up, if the cage is stopped) — it no longer loads: ${_lerr}"
  elif [[ "$(jq -r '.contents_drift' <<<"$_j")" == "true" ]]; then
    echo "  drift      : declaration changed; rc up --replace applies it (rc up, if the cage is stopped)"
  fi
  return 0
}


# _doctor_format_beads_server_probe NAME — dolt sql-server port file + process.
_doctor_format_beads_server_probe() {
  local name="$1" port_file_exists=0 port_val="" port_disp="" dolt_running=0
  if _msb_exec "$name" -- test -f /workspace/.beads/dolt-server.port >/dev/null 2>&1; then
    port_file_exists=1
    port_val=$(_msb_exec "$name" -- cat /workspace/.beads/dolt-server.port 2>/dev/null | tr -d '[:space:]' || true)
    # rip-cage-p4ss.4: guest-written. Only a 1-5 digit port is trusted; anything
    # else is shown sanitized and fails the OK branch below.
    port_disp=$(_rc_sanitize "$port_val")
    [[ "$port_val" =~ ^[0-9]{1,5}$ ]] || port_val=""
  fi
  if _msb_exec "$name" -- pgrep -f 'dolt sql-server' >/dev/null 2>&1; then
    dolt_running=1
  fi
  if [[ "$port_file_exists" -eq 1 && "$dolt_running" -eq 1 && -n "$port_val" ]]; then
    echo "OK — dolt sql-server on port ${port_val}"
  elif [[ "$port_file_exists" -eq 0 && "$dolt_running" -eq 0 ]]; then
    echo "INFO — no beads/dolt server (workspace may not use beads)"
  else
    echo "WARN — port_file=${port_file_exists} dolt_running=${dolt_running} port='${port_disp}'"
  fi
}

# _doctor_format_skills_mount_probe NAME — entries under the generic skills
# row /home/agent/.rc-context/skills (the projection-rows `skills` piece),
# broken symlinks reported. Reads no agent path (rip-cage-13lb).
_doctor_format_skills_mount_probe() {
  local name="$1" skills_count=0 skills_broken=0
  if _msb_exec "$name" -- test -d /home/agent/.rc-context/skills >/dev/null 2>&1; then
    skills_count=$(_msb_exec "$name" -- sh -c 'ls -1 /home/agent/.rc-context/skills 2>/dev/null | wc -l' 2>/dev/null | tr -d '[:space:]' || echo 0)
    skills_broken=$(_msb_exec "$name" -- sh -c 'find /home/agent/.rc-context/skills/ -maxdepth 2 -type l ! -exec test -e {} \; -print 2>/dev/null | wc -l' 2>/dev/null | tr -d '[:space:]' || echo 0)
    if [[ "$skills_broken" -gt 0 ]]; then
      echo "WARN — ${skills_count} entries, ${skills_broken} broken symlink(s)"
    else
      echo "OK — ${skills_count} skill entries"
    fi
  else
    echo "INFO — no skills mount"
  fi
}

# _doctor_format_cwd_probe NAME — rip-cage-2cks D1: cwd floor probe. Guards
# rip-cage-0rng: a fresh exec's cwd must land in /workspace, not /home/agent
# (the WORKDIR default). --workdir only takes effect at sandbox CREATE time —
# a resumed sandbox from before the fix silently keeps the old workdir, so the
# fail hint names recreation explicitly.
_doctor_format_cwd_probe() {
  local name="$1" _cwd_actual
  _cwd_actual=$(_msb_exec "$name" -- pwd 2>/dev/null || true)
  if [[ "$_cwd_actual" == "/workspace" ]]; then
    echo "OK — fresh exec cwd is /workspace"
  else
    echo "FAIL — fresh exec cwd is '$(_rc_sanitize "${_cwd_actual:-<unknown>}")', not /workspace (likely fix: recreate the container — 'rc up --replace', not a plain stop/start reuse; --workdir only applies at container create time)"
  fi
}

# _doctor_status_leg NAME PRESENT SKIPTEXT CMD... — run CMD in /workspace when
# PRESENT is 1 and print "state|leg" (state ok|fail|skip; leg is the text for
# the workspace-resolution probe). Otherwise print "skip|SKIPTEXT".
# NOTE: rc runs under `set -euo pipefail`, so a possibly-failing msb exec must
# use the `var=$(cmd) || rc=$?` idiom (caught live against the aq70 fixture).
_doctor_status_leg() {
  local name="$1" present="$2" skiptext="$3"
  shift 3
  if [[ "$present" -ne 1 ]]; then
    echo "skip|${skiptext}"
    return 0
  fi
  local out rc=0
  out=$(_msb_exec -w /workspace "$name" -- "$@" 2>&1) || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    echo "ok|$* OK"
  else
    echo "fail|$* failed: $(_rc_sanitize "$(echo "$out" | head -1)")"
  fi
}

# _cage_lacks_bd NAME — 0 only when the cage itself answers that it has no bd. A failed
# exec, or a bd that is there but does not run, is not absence: the caller goes on and
# reports what bd does (rip-cage-0xm8.2). rc test uses it too.
_cage_lacks_bd() {
  local _ans
  _ans=$(_msb_exec "$1" -- sh -c 'if [ -e /usr/local/bin/bd ] || command -v bd >/dev/null; then echo has-bd; else echo no-bd; fi' 2>/dev/null) || return 1
  [[ "${_ans%$'\r'}" == no-bd ]]
}

# _doctor_format_workspace_resolution_probe NAME — rip-cage-2cks D2. Guards
# rip-cage-aq70: bd reading a store written by a different bd release can
# schema-error even though the workspace mount is fine. Uses `bd status` (not
# `bd ready`: it does not exercise the blocked-IDs query that surfaces the
# mismatch). A workspace with no .beads/ or git repo skips that leg, and so does
# an image without bd, which is an optional recipe (rip-cage-0xm8.2).
_doctor_format_workspace_resolution_probe() {
  local name="$1" _has_beads=0 _has_git=0 _bd_skip="no .beads/ in workspace (skipped)"
  if _msb_exec "$name" -- test -d /workspace/.beads >/dev/null 2>&1; then
    if _cage_lacks_bd "$name"; then
      _bd_skip="the workspace has a .beads/ but this image has no bd (skipped; examples/beads adds it)"
    else
      _has_beads=1
    fi
  fi
  if _msb_exec "$name" -- sh -c 'git -C /workspace rev-parse --is-inside-work-tree' >/dev/null 2>&1; then
    _has_git=1
  fi
  local _bd _git _bd_state _git_state _bd_leg _git_leg _hint=""
  _bd=$(_doctor_status_leg "$name" "$_has_beads" "$_bd_skip" bd status)
  _git=$(_doctor_status_leg "$name" "$_has_git" "not a git repo (skipped)" git status)
  _bd_state=${_bd%%|*}; _bd_leg=${_bd#*|}
  _git_state=${_git%%|*}; _git_leg=${_git#*|}
  if [[ "$_bd_state" == "fail" || "$_git_state" == "fail" ]]; then
    # The hint is bd's alone: a git failure must not send anyone to rebuild the image.
    [[ "$_bd_state" != "fail" ]] || _hint=" (likely fix for bd: the image's bd doesn't match the release that wrote this store — rebuild the image with a matching BEADS_VERSION, examples/beads)"
    echo "FAIL — ${_bd_leg}; ${_git_leg}${_hint}"
  elif [[ "$_bd_state" == "ok" || "$_git_state" == "ok" ]]; then
    echo "OK — ${_bd_leg}; ${_git_leg}"
  else
    echo "INFO — ${_bd_leg}; ${_git_leg}"
  fi
}

# _doctor_format_bd_version_skew_probe NAME — rip-cage-2cks D3. A bare mismatch
# WARNs only; the workspace-resolution probe owns "does the store parse".
_doctor_format_bd_version_skew_probe() {
  local name="$1"
  if ! command -v bd >/dev/null 2>&1; then
    echo "INFO — host has no bd on PATH (skipped; can't compare)"
    return 0
  fi
  local _host_bd_raw _cage_bd_raw
  _host_bd_raw=$(bd --version 2>&1 || true)
  _cage_bd_raw=$(_msb_exec "$name" -- bd --version 2>&1 || true)
  if ! _msb_exec "$name" -- sh -c 'command -v bd' >/dev/null 2>&1; then
    echo "INFO — no bd in-cage (skipped)"
    return 0
  fi
  local _cmp
  _cmp=$(_doctor_bd_version_compare "$_host_bd_raw" "$_cage_bd_raw")
  case "$_cmp" in
    ok\ *)
      echo "OK — host and in-cage bd both ${_cmp#ok }" ;;
    warn\ *)
      local _wh _wc
      read -r _ _wh _wc <<< "$_cmp"
      echo "WARN — host bd ${_wh} vs in-cage bd ${_wc} (version skew alone is not a failure — see workspace-resolution probe for whether the store actually parses)" ;;
    *)
      echo "INFO — could not parse bd version strings (host='$(_rc_sanitize "$_host_bd_raw")' cage='$(_rc_sanitize "$_cage_bd_raw")')" ;;
  esac
}


# cmd_doctor — per-container diagnostic view.
#
# Complements `msb list` (fleet view) with depth for a single container: posture
# labels (rc.egress.config-override, rc.source.path) plus live probes when
# the container is running (msb posture/deny-visibility, beads port, auth
# creds, skills, cwd floor, workspace resolution, bd version skew —
# rip-cage-2cks). rip-cage-rj68 (S6): the engine-process probe (in-cage
# egress router) is retired per ADR-029 D2 — containment is now an
# msb-runtime property verified by the msb effect-probe test suite, not an
# rc doctor live process check; replaced by _doctor_format_posture_probe
# (declared net policy + recent denied domains). The ssh-add live probe and
# rc.forward-ssh/rc.github-identity label reads are REMOVED (S5 review
# carryover, ADR-029 D3 — the ssh cluster is retired).
# Labels are readable whether the container is running or stopped; live probes
# report "not running, no live probe" when the container is stopped.
# Resolves via resolve_name (CWD convention); rc destroy deliberately does not
# (resolve_name_for_destroy), and rc up takes a path.
#
# `rc doctor --host` is a separate mode (no container, daemon liveness only)
# and is dispatched here so the existing JSON/help wiring is shared.
cmd_doctor() {
  if [[ "${1:-}" == "--host" ]]; then
    # "" stands in for the name --host replaces: anything after it is extra.
    shift
    _one_cage_name doctor "" "$@"
    _doctor_host
    return
  fi
  _one_cage_name doctor "$@"
  local name
  name=$(resolve_name "${1:-}") || exit 1
  if ! _msb_exists "$name"; then
    # ADR-032 D7: a cage destroyed by hand leaves its state directory, and
    # maybe a gatekeeper, behind. Name it before the exit.
    local _orphan_line="" _orphan_pid
    if _orphan_pid=$(_host_tools_gatekeeper_pid "$name") \
        && _host_tools_pid_is_gatekeeper "$_orphan_pid" "$(_rc_state_dir "$name")"; then
      _orphan_line="host-tool gatekeeper still running for this name (pid ${_orphan_pid}); rc destroy ${name} stops it"
    fi
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      json_error "Container not found: $name${_orphan_line:+; $_orphan_line}" "CONTAINER_NOT_FOUND"
    fi
    [[ -n "$_orphan_line" ]] && echo "$_orphan_line" >&2
    echo "Error: container $name not found" >&2; exit 1
  fi
  verify_rc_container "$name"

  # rip-cage-p4ss.13: same warning rc up prints, from the cage's own config file (stderr, so JSON stdout stays clean).
  local _doc_conf
  _doc_conf=$(_msb_label "$name" "rc.cage-conf" 2>/dev/null || true)
  if [[ -n "$_doc_conf" ]] && grep -Eq '^[[:space:]]*-[[:space:]]*named:[[:space:]]*["'"'"']?rc-mise-cache["'"'"']?[[:space:]]*(#.*)?$' "$_doc_conf" 2>/dev/null; then
    echo "Warning: cage config ${_doc_conf} mounts the retired shared volume 'rc-mise-cache': every cage with that row shares one writable tool cache, a cross-cage channel (rip-cage-p4ss.2, ADR-015 D2). Rename the row to 'rc-mise-cache-<cage-name>' (the shipped template's form), then rc up --replace." >&2
  fi

  # Read state + labels (work on stopped containers too). rip-cage-rj68
  # (S6): REWRITTEN onto msb. rc.forward-ssh / rc.github-identity label
  # reads and the ssh-add live probe are REMOVED here (S5 review
  # carryover, ADR-029 D3 — the ssh cluster is retired; these labels no
  # longer exist on any msb-created cage).
  local state source_path updated_at
  local egress_config_override_label
  state=$(_msb_sandbox_state "$name" 2>/dev/null || echo "unknown")
  source_path=$(_msb_label "$name" "rc.source.path" || true)
  # rip-cage-uod6 (charted from rip-cage-54q3's root cause): a host-side
  # check, so it runs unconditionally here (works on stopped cages too,
  # unlike the live exec-based probes below which only run when running).
  # Empty when the path exists or the label is unset — nothing printed in
  # that case (negative-control requirement: a healthy cage prints no hint).
  local source_path_missing_hint
  source_path_missing_hint=$(_rc_source_path_missing_hint "$name" "$source_path" || true)
  # updated_at is the closest msb-side counterpart to docker's
  # State.StartedAt for uptime display (it changes on start/stop
  # transitions) — not a byte-identical semantic, an honest approximation.
  updated_at=$(_msb_inspect_json "$name" 2>/dev/null | jq -r '.updated_at // empty')
  # ADR-024 D1 workspace base-URL-override posture (unrelated to the deleted
  # in-cage egress engine — retained under its legacy label name).
  egress_config_override_label=$(_msb_label "$name" "rc.egress.config-override" || true)
  [[ -z "$egress_config_override_label" ]] && egress_config_override_label="false"

  # rip-cage-aa4t: transcript-persistence probe. Reads mount config only (no
  # live exec needed), so — like state/labels above — it works on stopped
  # cages too, unlike the running-only exec-based probes below.
  local transcript_persistence_probe
  transcript_persistence_probe=$(_doctor_format_transcript_persistence_probe "$name")

  local running=0
  [[ "$state" == "running" ]] && running=1

  # Host-side auth verdict: what would `rc auth` say right now? Host-side, so
  # it needs no running container — computed unconditionally, unlike the
  # live in-cage probes below (rip-cage-ely4.7.17).
  local host_auth_probe
  host_auth_probe=$(_doctor_format_host_auth_probe "$name")

  # Live probes (only when running). Each probe returns a status string and detail.
  local beads_probe="not running, no live probe"
  local auth_probe="not running, no live probe"
  local skills_probe="not running, no live probe"
  # rip-cage-uben: generic dead-handle detection over single-file bind mounts.
  local dead_mounts_probe="not running, no live probe"
  # rip-cage-2cks: runnability probes (cwd floor, workspace resolution, bd version skew).
  local cwd_probe="not running, no live probe"
  local workspace_probe="not running, no live probe"
  local bd_version_probe="not running, no live probe"
  # rip-cage-rj68 (S6): the new msb posture-inspection probe (bead
  # criterion 4 — replaces the retired in-cage engine-process probe;
  # criterion 5 — surfaces the deny-visibility fix-hint).
  local posture_probe="not running, no live probe"

  [[ "$running" -eq 1 ]] && posture_probe=$(_doctor_format_posture_probe "$name")

  # The rows below all exec into the cage. When exec itself fails, each guest
  # command would read as "absent" (no variable, no bd, a dead mount), so one
  # check decides for all of them (rip-cage-34in.14).
  if [[ "$running" -eq 1 ]] && ! _msb_exec "$name" -- true >/dev/null 2>&1; then
    beads_probe="FAIL — could not check: no exec into the cage"
    auth_probe="$beads_probe"
    dead_mounts_probe="$beads_probe"
    skills_probe="$beads_probe"
    cwd_probe="$beads_probe"
    workspace_probe="$beads_probe"
    bd_version_probe="$beads_probe"
  elif [[ "$running" -eq 1 ]]; then
    beads_probe=$(_doctor_format_beads_server_probe "$name")

    # Auth probe: each env var the config binds to a secret is set in-cage
    # (rip-cage-n7kw.16.1 — see _doctor_format_auth_probe).
    auth_probe=$(_doctor_format_auth_probe "$name")

    # Dead-handle probe: generic sweep over ALL single-file bind mounts
    # (rip-cage-uben). Distinct from auth_probe above — the two are unrelated
    # since the possession-era single-file credentials mount was retired
    # (rip-cage-ely4.7.17); this probe still matters for every OTHER
    # single-file mount an operator's config declares.
    dead_mounts_probe=$(_doctor_format_dead_mounts "$name" "$source_path")

    skills_probe=$(_doctor_format_skills_mount_probe "$name")
    cwd_probe=$(_doctor_format_cwd_probe "$name")
    workspace_probe=$(_doctor_format_workspace_resolution_probe "$name")
    bd_version_probe=$(_doctor_format_bd_version_skew_probe "$name")
  fi

  # ADR-032 D7: the host-tool line, beside the egress findings. Host-side
  # files and the state directory only, so it works on stopped cages too.
  local host_tools_json
  host_tools_json=$(_host_tools_doctor_state "$name" "$state") \
    || host_tools_json='{"declared":false,"state_dir":"","tools":[],"gatekeeper":{"state":"none","pid":null,"cage_stopped":false},"presence_drift":null,"contents_drift":false,"load_error":"host-tool state could not be read","sentence":null}'

  # Uptime (humanized) — derive from updated_at ISO timestamp (msb's closest
  # counterpart to docker's State.StartedAt — see the field-read comment
  # above). Derived via
  # cli/lib/container.sh's _rc_uptime_from_state.
  local uptime
  uptime=$(_rc_uptime_from_state "$running" "$updated_at")

  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    # rip-cage-u625 (Surface 2 of rip-cage-uod6's follow-up): mirror the
    # human branch's "Fix-hint: ..." line (below, guarded the same way) into
    # the JSON as source_path_missing_hint, a top-level field next to
    # source_path -- the field it explains. `--arg` always binds a string,
    # so an absent hint would otherwise arrive as "" rather than as a
    # missing key; the trailing `+ (if ... then {} else {...} end)` merges
    # the key in only when non-empty, so a healthy cage's JSON carries no
    # source_path_missing_hint key at all (not merely an empty-string
    # value) -- same negative-control contract the human branch already has.
    jq -nc \
      --arg name "$name" \
      --arg state "$state" \
      --arg uptime "$uptime" \
      --arg source_path "$source_path" \
      --arg posture_probe "$posture_probe" \
      --arg beads_probe "$beads_probe" \
      --arg auth_probe "$auth_probe" \
      --arg host_auth_probe "$host_auth_probe" \
      --arg dead_mounts_probe "$dead_mounts_probe" \
      --arg skills_probe "$skills_probe" \
      --arg cwd_probe "$cwd_probe" \
      --arg workspace_probe "$workspace_probe" \
      --arg bd_version_probe "$bd_version_probe" \
      --arg egress_config_override "$egress_config_override_label" \
      --arg transcript_persistence_probe "$transcript_persistence_probe" \
      --arg source_path_missing_hint "$source_path_missing_hint" \
      --argjson host_tools "$host_tools_json" \
      '{
        name: $name,
        state: $state,
        uptime: $uptime,
        source_path: $source_path,
        labels: {
          "rc.egress.config-override": $egress_config_override
        },
        probes: {
          posture: $posture_probe,
          beads_server: $beads_probe,
          auth: $auth_probe,
          host_auth: $host_auth_probe,
          dead_mounts: $dead_mounts_probe,
          transcript_persistence: $transcript_persistence_probe,
          skills_mount: $skills_probe,
          cwd: $cwd_probe,
          workspace_resolution: $workspace_probe,
          bd_version_skew: $bd_version_probe
        },
        host_tools: $host_tools
      }
      + (if $source_path_missing_hint == "" then {}
         else {source_path_missing_hint: $source_path_missing_hint} end)'
  else
    echo "Container:  $name"
    echo "State:      $state$([[ $running -eq 1 ]] && echo " (up $uptime)")"
    echo "Workspace:  ${source_path:-<unset>}"
    [[ -n "$source_path_missing_hint" ]] && echo "$source_path_missing_hint"
    echo ""
    echo "Labels:"
    echo "  rc.egress.config-override = $egress_config_override_label"
    echo ""
    echo "Live probes:"
    echo "  transcript-persist : $transcript_persistence_probe"
    echo "  posture        : $posture_probe"
    echo "  beads-server   : $beads_probe"
    echo "  auth           : $auth_probe"
    echo "  auth (host)    : $host_auth_probe"
    echo "  dead-mounts    : $dead_mounts_probe"
    echo "  skills-mount   : $skills_probe"
    echo ""
    echo "Runnability:"
    echo "  cwd                  : $cwd_probe"
    echo "  workspace-resolution : $workspace_probe"
    echo "  bd-version-skew      : $bd_version_probe"
    echo ""
    _doctor_format_host_tools "$host_tools_json"
  fi

  # Exit contract (rip-cage-1as6.12, human ruling 2026-11-30): non-zero when
  # any probe row is FAIL; WARN, INFO and n/a rows keep exit 0. Same status
  # in text and JSON modes.
  local _probe
  for _probe in "$posture_probe" "$beads_probe" "$auth_probe" "$host_auth_probe" \
      "$dead_mounts_probe" "$transcript_persistence_probe" "$skills_probe" \
      "$cwd_probe" "$workspace_probe" "$bd_version_probe"; do
    [[ "$_probe" == FAIL* ]] && exit 1
  done
  return 0
}


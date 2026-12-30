#!/usr/bin/env bash
# cli/up.sh -- extracted from rc (behavior-preserving decomposition, rip-cage-gto1).
# NOTE: sourced by the rc shim; must NOT set -euo pipefail (shim owns strict mode once).

# _workspace_config_base_url_is_hostile WORKSPACE
#
# ADR-024 D1 workspace-trust check: a workspace file that sets a provider
# base-URL env var would send the agent's traffic to a host the operator never
# chose. Which files and keys is data, the `redirect FILE KEY` entries of the
# agent-config-paths list (cli/lib/protected_paths.sh, rip-cage-n7kw.16.1
# (e)); the check is rc's and fails closed.
#
# Returns 0 if a workspace file is HOSTILE (caller refuses), 1 if none is,
# 2 if the list cannot be read (error on stderr; caller refuses).
# Sets WS_CONFIG_HOSTILE_FILE, _KEY and _VAL on a hostile hit.
WS_CONFIG_HOSTILE_FILE=""
WS_CONFIG_HOSTILE_KEY=""
WS_CONFIG_HOSTILE_VAL=""

_workspace_config_base_url_is_hostile() {
  local _ws="$1" _tbl _kind _file _key _val
  WS_CONFIG_HOSTILE_FILE=""
  WS_CONFIG_HOSTILE_KEY=""
  WS_CONFIG_HOSTILE_VAL=""
  _tbl=$(_agent_config_paths_load) || return 2
  while IFS=$'\t' read -r _kind _file _key; do
    [[ "$_kind" == redirect && -f "${_ws}/${_file}" ]] || continue
    _val=$(jq -r --arg k "$_key" '.env[$k] // empty' "${_ws}/${_file}" 2>/dev/null)
    if [[ -n "$_val" ]]; then
      WS_CONFIG_HOSTILE_FILE="$_file"
      WS_CONFIG_HOSTILE_KEY="$_key"
      WS_CONFIG_HOSTILE_VAL="$_val"
      return 0  # hostile
    fi
  done <<<"$_tbl"
  return 1  # ok
}


# _emit_workspace_config_base_url_error <key> <value> <file>
#
# Print the ADR-024 D1 / ADR-001 fail-loud error message to stderr.
# Does not exit — caller must exit.
_emit_workspace_config_base_url_error() {
  local _key="$1" _val _file="$3"
  _val=$(_rc_sanitize "$2")   # guest/workspace-derived: no raw control bytes in the human line
  echo "Error: workspace ${_file} sets ${_key}=${_val}" >&2
  echo "  This redirects all agent traffic to a non-official host, bypassing the egress firewall." >&2
  echo "  Hostile base-URL redirect is a documented prompt-injection attack vector (ADR-024 D1)." >&2
  echo "" >&2
  echo "  To allow this for this invocation (emit a warning instead):" >&2
  echo "    rc up --allow-config-override ..." >&2
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    jq -nc --arg error "workspace ${_file} sets ${_key}=${_val} — hostile base-URL redirect detected (ADR-024 D1)" \
           --arg code "WORKSPACE_CONFIG_BASE_URL_REDIRECT" \
           --arg key "$_key" \
           --arg val "$2" \
           '{error: $error, code: $code, key: $key, value: $val}'
  fi
}


# _emit_workspace_config_base_url_warning <key> <value> <file>
#
# Print the --allow-config-override warning to stderr (warn but proceed).
_emit_workspace_config_base_url_warning() {
  local _key="$1" _val _file="$3"
  _val=$(_rc_sanitize "$2")
  echo "Warning: --allow-config-override: workspace ${_file} sets ${_key}=${_val}" >&2
  echo "  Proceeding despite hostile base-URL redirect. Agent traffic may be routed to a non-official host." >&2
}


# _emit_denylist_denial <resolved-path> <matched-pattern>
#
# Print the ADR-023 D6 error message to stderr. Does not exit — caller must exit.
#
# The persistent override NAMES THE FILE THIS RUN READ (rip-cage-ely4.7.14).
# It used to print a risky-mount-exemption YAML block from the retired rip-cage
# config schema — a key nothing reads, so an operator who followed the hint
# edited a no-op and concluded the cage was broken rather than the hint. The
# protected-paths list is a plain one-name-per-line file and its location
# depends on $RC_PROTECTED_PATHS / $XDG_CONFIG_HOME, so the message resolves it
# rather than describing the search order and leaving the operator to guess.
_emit_denylist_denial() {
  local _rpath="$1" _pattern="$2"
  local _list
  _list=$(_protected_paths_resolve 2>/dev/null) || _list=""
  echo "Error: refusing to mount ${_rpath} — matched secret-path denylist pattern '${_pattern}'." >&2
  if [[ -n "$_list" ]]; then
    echo "  Override (persistent): drop that mount line from this cage's config, or — if you have" >&2
    echo "                         decided '${_pattern}' is not a secret — remove that line from the" >&2
    echo "                         protected-paths list this run read:" >&2
    echo "                           ${_list}" >&2
  else
    echo "  Override (persistent): drop that mount line from this cage's config, or remove" >&2
    echo "                         '${_pattern}' from your protected-paths list (\$RC_PROTECTED_PATHS," >&2
    echo "                         \$XDG_CONFIG_HOME/rip-cage/protected-paths, or the copy shipped" >&2
    echo "                         beside rc)." >&2
  fi
}


# _up_json_output — emit the standard worktree-aware JSON for rc up responses.
#
# Globals read: wt_detected, wt_error, wt_name, wt_main_git, git_hooks_ro, name_disambiguated,
#   _UP_INIT_REASON (when non-empty and init is "failed": adds init_reason)
# Parameters:
#   $1  name          — container name
#   $2  action        — e.g. "created", "resumed", "attached", "would_create"
#   $3  source_path   — validated workspace path
#   $4  status        — e.g. "running", "stopped"  (pass "" to omit)
#   $5  init          — e.g. "success", "failed"   (pass "" to omit)
#   $6  dry_run       — non-empty string to include dry_run:true (pass "" to omit)
#   $7  ht_log        — gatekeeper log path: adds host_tools:{status:"gatekeeper-failed",log}
# shellcheck disable=SC2016 # jq_filter uses jq variable syntax ($name etc.)
_up_json_output() {
  local _name="$1" _action="$2" _source_path="$3" _status="${4:-}" _init="${5:-}" _dry_run="${6:-}" _ht_log="${7:-}"

  local jq_args=()
  jq_args+=(--arg name "$_name")
  jq_args+=(--arg action "$_action")
  jq_args+=(--arg source_path "$_source_path")
  jq_args+=(--argjson name_disambiguated "$name_disambiguated")

  local jq_filter='{name: $name, action: $action, source_path: $source_path, name_disambiguated: $name_disambiguated'

  if [[ -n "$_dry_run" ]]; then
    jq_args+=(--argjson dry_run true)
    jq_filter+=', dry_run: $dry_run'
    # The current scan of hidden repos, whatever the action (ADR-002 D11).
    jq_args+=(--argjson hidden_repos "$(_up_hidden_repos_json)")
    jq_filter+=', hidden_repos: $hidden_repos'
  fi
  if [[ -n "$_status" ]]; then
    jq_args+=(--arg status "$_status")
    jq_filter+=', status: $status'
  fi
  if [[ -n "$_init" ]]; then
    jq_args+=(--arg init "$_init")
    jq_filter+=', init: $init'
  fi
  if [[ "$_init" == "failed" && -n "${_UP_INIT_REASON:-}" ]]; then
    jq_args+=(--arg init_reason "$_UP_INIT_REASON")
    jq_filter+=', init_reason: $init_reason'
  fi

  if [[ -n "$_ht_log" ]]; then
    jq_args+=(--arg ht_log "$_ht_log")
    jq_filter+=', host_tools: {status: "gatekeeper-failed", log: $ht_log}'
  fi

  if [[ "$wt_detected" == "true" ]]; then
    jq_args+=(--argjson git_hooks_ro "$git_hooks_ro")
    jq_args+=(--arg wt_name "$wt_name")
    jq_args+=(--arg wt_main_git "$wt_main_git")
    jq_filter+=', git_hooks_ro: $git_hooks_ro, worktree: {name: $wt_name, main_git_dir: $wt_main_git}'
  elif [[ -n "$wt_error" ]]; then
    jq_args+=(--arg wt_error "$wt_error")
    jq_filter+=', worktree: {detected: true, error: $wt_error}'
  else
    jq_args+=(--argjson git_hooks_ro "$git_hooks_ro")
    jq_filter+=', git_hooks_ro: $git_hooks_ro'
  fi

  jq_filter+='}'
  jq -nc "${jq_args[@]}" "$jq_filter"
}


# _up_detect_worktree — detect and validate a git worktree at the given path.
#
# Sets globals: wt_detected, wt_name, wt_main_git, wt_main_beads, wt_error
# wt_main_beads is the main repo's .beads/ path. The main repo root is the parent
# of the main git dir, which also holds for a bare repo (<root>/foo.git -> <root>/.beads).
# Parameter: $1 path — the validated workspace path
_up_detect_worktree() {
  local _path="$1"
  wt_detected=false
  wt_name=""
  wt_main_git=""
  wt_main_beads=""
  wt_error=""

  if [[ ! -f "${_path}/.git" ]]; then
    return 0
  fi

  local gitdir_line
  gitdir_line=$(cat "${_path}/.git")
  if [[ "$gitdir_line" != gitdir:\ * ]]; then
    return 0
  fi

  local host_gitdir="${gitdir_line#gitdir: }"

  # Security: reject control characters (clear host_gitdir to prevent fallthrough)
  if [[ "$host_gitdir" =~ [[:cntrl:]] ]]; then
    log "Warning: .git file contains control characters — skipping worktree mount"
    wt_error="control characters in .git file"
    return 0
  # Resolve relative gitdir paths to absolute (Git 2.13+ allows relative)
  elif [[ "$host_gitdir" != /* ]]; then
    host_gitdir=$(realpath "${_path}/${host_gitdir}" 2>/dev/null)
    if [[ -z "$host_gitdir" ]]; then
      log "Warning: worktree .git file points to non-existent relative path — git will not work"
      wt_error="relative gitdir path does not exist"
      return 0
    fi
  fi

  # Only handle worktrees, not submodules (.git/modules/<name>)
  # Note: validate_path() (cli/lib/path.sh) no longer does allowed-roots checking —
  # the guard retired with ADR-031 D2; the protected-paths rule is the mount floor.
  if [[ -z "$host_gitdir" || "$host_gitdir" != *"/worktrees/"* ]]; then
    [[ -n "$host_gitdir" ]] && log "Skipping non-worktree .git file (submodule or other)"
    return 0
  fi

  wt_name=$(basename "$host_gitdir")
  if [[ -z "$wt_name" || "$wt_name" == "." || "$wt_name" == ".." ]]; then
    log "Warning: invalid worktree name '${wt_name}' — skipping worktree mount"
    wt_error="invalid worktree name"
    wt_name=""
    return 0
  fi

  local main_git_dir
  main_git_dir=$(dirname "$(dirname "$host_gitdir")")

  if [[ ! -d "$main_git_dir" ]]; then
    log "Warning: worktree's main .git/ at $main_git_dir does not exist — git will not work"
    wt_error="main .git/ at $main_git_dir does not exist"
    return 0
  fi

  local resolved_git_dir
  resolved_git_dir=$(realpath "$main_git_dir" 2>/dev/null) || true

  if [[ -z "$resolved_git_dir" || ! -d "$resolved_git_dir" ]]; then
    log "Warning: worktree's main .git/ at $main_git_dir could not be resolved — git will not work"
    wt_error="main .git/ at $main_git_dir could not be resolved"
    return 0
  fi

  # rip-cage-qyer: VALIDITY BEFORE A READ-WRITE MOUNT. The gitdir line is
  # workspace content (ADR-024 scope) and its grandparent is mounted
  # read-write, so `gitdir: ~/.ssh/worktrees/x` used to hand the cage a
  # writable ~/.ssh. The allowed-roots containment that once gated this
  # retired with ADR-031 D2. The main .git dir is mounted only when ALL hold:
  #   1. it does not contain the secrets dir (rip-cage-ely4.7.17);
  #   2. it is not a protected path (share/rip-cage/protected-paths);
  #   3. it is a git dir: HEAD, objects/ and refs/;
  #   4. it is not the workspace itself or inside it: the workspace is
  #      writable, so a planted HEAD/objects/refs/backlink there would remount
  #      it at /workspace/.git-main, beyond the reach of the protected-path
  #      covers rc lays over the workspace mount (rip-cage-qyer review);
  #   5. its worktrees/<name>/gitdir points back at THIS workspace's .git.
  # Any miss: one Warning naming the path and the failed condition, wt_error
  # set, and the cage boots WITHOUT the mount (git broken inside, cage up).
  # Warn-and-skip, never refuse: a stale or hand-edited worktree file is a
  # common accident, not a reason to block the run (RULING on rip-cage-qyer).
  local _wt_reason="" _pp_match _backlink _backlink_resolved _own_git _ws_resolved
  _ws_resolved=$(realpath "$_path" 2>/dev/null) || _ws_resolved="$_path"
  if _mount_src_exposes_secrets_dir "$resolved_git_dir"; then
    _wt_reason="it contains $(_protected_paths_secrets_dir) (the host secrets directory never rides into a cage)"
  elif _pp_match=$(_protected_paths_path_match "$resolved_git_dir"); then
    _wt_reason="it matches protected path '${_pp_match}'"
  elif [[ ! -f "${resolved_git_dir}/HEAD" || ! -d "${resolved_git_dir}/objects" || ! -d "${resolved_git_dir}/refs" ]]; then
    _wt_reason="it is not a git dir (needs HEAD, objects/ and refs/)"
  elif [[ "$resolved_git_dir" == "$_ws_resolved" || "$resolved_git_dir" == "$_ws_resolved"/* ]]; then
    _wt_reason="it is inside the workspace itself (a planted git dir)"
  elif [[ ! -f "${resolved_git_dir}/worktrees/${wt_name}/gitdir" ]]; then
    _wt_reason="it has no worktrees/${wt_name}/gitdir entry"
  else
    # `|| _backlink=""`: an unreadable file must warn-and-skip below, not
    # trip set -e and abort rc up.
    _backlink=$(head -n 1 "${resolved_git_dir}/worktrees/${wt_name}/gitdir" 2>/dev/null) || _backlink=""
    if [[ -z "$_backlink" ]]; then
      _wt_reason="its worktrees/${wt_name}/gitdir is empty or unreadable"
    else
      # git writes this absolute by default, relative under worktree.useRelativePaths.
      [[ "$_backlink" != /* ]] && _backlink="${resolved_git_dir}/worktrees/${wt_name}/${_backlink}"
      _backlink_resolved=$(realpath "$_backlink" 2>/dev/null) || _backlink_resolved=""
      _own_git=$(realpath "${_path}/.git" 2>/dev/null) || _own_git=""
      if [[ -z "$_backlink_resolved" || "$_backlink_resolved" != "$_own_git" ]]; then
        _wt_reason="its worktrees/${wt_name}/gitdir points at ${_backlink}, not this workspace's .git"
      fi
    fi
  fi

  if [[ -n "$_wt_reason" ]]; then
    echo "Warning: skipping worktree mount ${resolved_git_dir} — ${_wt_reason}; git will not work inside" >&2
    wt_error="main .git/ at ${resolved_git_dir}: ${_wt_reason}"
    return 0
  fi

  wt_detected=true
  wt_main_git="$resolved_git_dir"
  wt_main_beads="$(dirname "$wt_main_git")/.beads"
  log "Worktree detected: ${wt_name} (main .git/ at ${wt_main_git})"
}


# _up_refuse_rc_worktree PATH MAIN_GIT -- rip-cage-rsh9.22: for a git worktree rc
# mounts the main .git, and may mount the main .beads, read-write. When those lie
# in the folder rc runs from, that is the write access
# _protected_paths_conf_rc_dir_mount refuses in a config line: exit, same code.
_up_refuse_rc_worktree() {
  local _sd _why
  if ! _sd=$(_protected_paths_rc_dir); then
    _why="rc could not resolve the folder it runs from (${SCRIPT_DIR:-unset}), so it cannot tell whether the main .git of the worktree $1 lies in it. Refusing to launch (ADR-031 D5(a))."
  elif [[ "$2" == "${_sd}"/* ]]; then
    _why="$1 is a git worktree of ${_sd}, the folder this rc runs from. For a worktree rc mounts the main repo's .git and .beads with write access, so an agent inside the cage could write in that folder (ADR-031 D5(a)). Refusing to launch. Fix: use a second clone instead of a worktree (git clone ${_sd} <another folder>) and keep running rc from ${_sd}."
  else
    return 0
  fi
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "$_why" "RC_DIR_INSIDE_MOUNT"
  echo "Error: ${_why}" >&2
  exit 1
}

# _up_refusal_reason CMD [ARGS...] -- run a check that has just refused once more
# and print the text of its Error lines on one line, for the JSON error: the
# reason and the fix are otherwise only on stderr.
_up_refusal_reason() {
  "$@" 2>&1 >/dev/null | sed -n 's/^Error: //p' | paste -sd' ' -
}

# _check_lfs_stubs <path>
# If the project uses git-lfs and has unmaterialized pointer stubs in the
# working tree, print an advisory warning to stderr. rip-cage cannot fetch
# LFS blobs (ADR-014 egress posture), so materialization is the human's
# responsibility on the host. Observation-only: never mutates the workspace
# and never calls `git lfs pull`.
_check_lfs_stubs() {
  local path="$1"
  [[ -d "$path" ]] || return 0
  # Fast early exit for non-LFS repos: no .gitattributes contains filter=lfs
  if ! grep -rqI --include='.gitattributes' --exclude-dir='.git' 'filter=lfs' "$path" 2>/dev/null; then
    return 0
  fi
  # Scan working tree for LFS pointer-stub files:
  #   - size < 200 bytes (real stubs are ~130 bytes)
  #   - first line is the LFS v1 pointer header
  # `|| true`: when no file matches, `grep -l` exits 1, which propagates through
  # `find -exec ... {} +` and the pipeline under `pipefail`. That's a normal
  # "no stubs" outcome, not a failure — don't let it kill `set -e` callers.
  local stubs
  stubs=$(find "$path" -type f -size -200c ! -path '*/.git/*' \
    -exec grep -l -m1 '^version https://git-lfs.github.com/spec/v1' {} + 2>/dev/null \
    | head -5) || true
  [[ -z "$stubs" ]] && return 0

  {
    echo ""
    echo "⚠ LFS pointer stubs detected in $path"
    echo "  rip-cage cannot fetch LFS blobs from inside the cage (ADR-014)."
    echo "  Run on the host before working in the cage:"
    echo "      git -C $path lfs pull"
    echo "  Files still as stubs (first 5):"
    local _stub_line _rel
    while IFS= read -r _stub_line; do
      [[ -z "$_stub_line" ]] && continue
      _rel="${_stub_line#"$path"/}"
      echo "      $_rel"
    done <<< "$stubs"
    echo ""
  } >&2
}


# _up_prepare_create_mounts — build the mount (-v) part of _UP_CREATE_FLAGS, plus its
# --workdir and -e rows. Not a pure builder: it creates the host sources of
# agent-state rows (_up_precreate_state_sources) and may write a worktree gitfile.
#
# Globals read:    wt_detected, wt_name, wt_main_git (set by _up_detect_worktree)
# Globals written: _UP_CREATE_FLAGS (appended to)
# Parameters:
#   $1  path  — validated workspace path
#   $2  name  — container name (used for gitfile path)
_up_prepare_create_mounts() {
  local _path="$1" _name="$2"

  # The workspace mount is a line in the cage's own config file now, not a
  # flag rc appends -- emitting it here too would declare /workspace twice.

  # Land every in-cage entry mode in the repo, not /home/agent. The image WORKDIR is
  # /home/agent — correct for build-time RUN/CMD, but /workspace is a runtime-only bind
  # mount (from the cage config) that doesn't exist at build time, so the fix belongs at
  # cage-create time, not in the Dockerfile. This `msb create` flag sets the
  # sandbox's default working dir, so every later `msb exec` into the cage (the boot descriptor's
  # multiplexer attach hook, the `msb exec <cage> -- zsh` shell rc up prints) defaults
  # into the workspace, and bd/git/rg and all project-relative paths resolve without a
  # per-session `cd /workspace`. (rip-cage-0rng)
  _UP_CREATE_FLAGS+=(--workdir /workspace)

  # THE WORKSPACE MOUNT, THE CONFIG SHADOW-MOUNT AND mounts.mask ALL LEFT HERE
  # (ADR-031 D2). The cage's own msb config file declares the workspace mount,
  # the session-surviving state mounts, the skills mount and any masking
  # line, and it lives host-side outside every cage mount -- so there is no
  # in-tree policy file left to shadow read-only, and no mask list for rc to
  # read. What rc still generates here is only what no config file can hold:
  # mounts computed from the host filesystem at launch.
  # D11: a repo's config sources, pointer files and hooks are read-only. For a
  # repo inside a config mount that is _git_exec_covers (cli/lib/
  # protected_paths.sh), which covers every repo the config mounts, not only
  # this one. Worktree mode mounts the main .git itself, so its covers are here.

  # Git worktree mounts: fix .git pointer so git works inside the container
  # ADR-032 D2: a worktree whose main .git lies in an rc authority directory
  # (computed from the host's git structure, so warn-and-skip) gets none of the
  # worktree mounts or covers below; the host's own .git file stays covered.
  if [[ "$wt_detected" == "true" ]] \
    && _mount_src_authority_warn "worktree main .git mount" "$wt_main_git" "${_UP_CONF_DIR:-}" "$_UP_WT_SKIP_NOTE"; then
    :
  elif [[ "$wt_detected" == "true" ]]; then
    local gitfile="${HOME}/.cache/rc/${_name}.gitfile"
    if [[ -z "${_UP_DRY_RUN_NO_SIDE_EFFECTS:-}" ]]; then
      mkdir -p ~/.cache/rc
      (umask 077; echo "gitdir: /workspace/.git-main/worktrees/${wt_name}" > "$gitfile")
    fi
    _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${wt_main_git}:/workspace/.git-main")")
    _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${gitfile}:/workspace/.git:ro")")
    local _wt_covers _wt_line _i _kept=()
    _wt_covers=$(_git_exec_ro_covers "${wt_main_git}" /workspace/.git-main) || exit 1
    while IFS= read -r _wt_line; do
      [[ -n "$_wt_line" ]] && _UP_CREATE_FLAGS+=("$(_up_resolve_mount_source_path "$_wt_line")")
    done <<< "$_wt_covers"
    # _git_exec_covers covered the host's /workspace/.git gitfile; rc's own
    # gitfile above replaces it, so drop that cover (covers mount last).
    for ((_i = 0; _i < ${#_UP_PROTECTED_COVERS[@]}; _i++)); do
      if [[ "${_UP_PROTECTED_COVERS[_i]}" == "-v" && "${_UP_PROTECTED_COVERS[_i+1]:-}" == *":/workspace/.git:ro" ]]; then
        _i=$((_i + 1))
        continue
      fi
      _kept+=("${_UP_PROTECTED_COVERS[_i]}")
    done
    _UP_PROTECTED_COVERS=("${_kept[@]+"${_kept[@]}"}")
    log "Worktree: mounted main .git/ and corrected .git pointer for ${wt_name}"
  fi

  # No credential-mount switch remains: rc mounts no agent's config or auth
  # file. A cage that wants a credential declares a
  # `secrets:` binding in its own config — msb injects the real value on the
  # wire and the guest holds only the placeholder (ADR-031 D2; ADR-029 D3/D5).
  # See the mount block in share/rip-cage/cage.yaml.template.
  # rip-cage-ely4.7.17: the macOS-keychain extraction that used to run here
  # (real launch only) is deleted
  # with the possession path it fed -- non-possession has no host-side
  # extraction step for `rc up` to perform before the mount block below.

  # rip-cage-ely4.7.17: the OAuth credential-file health check and the
  # read-write credentials-file mount that used to live here are
  # DELETED, no fallback (ADR-031 D1/D5(a)). A login now reaches the
  # guest only as a placeholder (`$` then `MSB_<NAME>`) that msb substitutes on the wire
  # toward its bound host -- there is no file to health-check or mount.
  # A host agent config file never reaches the guest
  # either: each is on share/rip-cage/protected-paths, so rc up refuses any
  # config that mounts it, and init synthesises the in-cage copy
  # (rip-cage-p4ss.8, ADR-027 D5 floor row).

  # CAGE_HOST_ADDR explicit pass-through for non-interactive agent runs.
  # Resolve on the host side so the value is never empty inside the container.
  # rip-cage-rj68 (S6): default swapped from docker's host.docker.internal
  # to msb's equivalent synthetic host-gateway hostname,
  # host.microsandbox.internal (confirmed present in every msb-booted guest,
  # docs/2026-07-09-msb-spike-ssh-agent.md). KNOWN LIMITATION carried
  # forward from that spike, not resolved by this bead: general TCP dials to
  # host.microsandbox.internal are fake-accepted by msb's netstack for
  # arbitrary/unbound destinations (the LAN-IP host-service spike,
  # docs/2026-07-09-msb-spike-lan-ip-host-service.md, found the host's real
  # LAN IP is the only genuinely delivered guest->host path) — a caller of
  # CAGE_HOST_ADDR relying on it to reach an arbitrary host-bound port
  # should verify with a real bidirectional data check, not connect()
  # success, exactly as everywhere else in this codebase. No current
  # acceptance criterion in this bead depends on this value's live
  # reachability; only the identifier name is fixed here.
  _UP_CREATE_FLAGS+=(-e "CAGE_HOST_ADDR=${CAGE_HOST_ADDR:-host.microsandbox.internal}")

  # rc forwards no agent's variable from the host shell (rip-cage-n7kw.16.1
  # (c), ADR-019 D5): an agent knob is an env: line in the cage config, which
  # the shipped template shows; a provider key rides a secrets: binding.

  # Agent-state persistence (rip-cage-dn2; generic since rip-cage-n7kw.16.3).
  # THE CONFIG OWNS THE MOUNTS (rip-cage-mxr8, ADR-031 D2/D3): rc appends none.
  # What stays rc-side is the host preparation no config can express: creating
  # the host source of each row that sits at or under a dir the image declares
  # as persistent state (tools[].state), so a fresh project's rows can bind.
  # RC_HOST_WORKSPACE hands init hooks the host project path (ADR-027 D3); the
  # a recipe's init step may derive its tool's per-project key from it.
  _up_precreate_state_sources "${_UP_CAGE_CONF:-}" "${_UP_MOUNT_ROWS:-}"
  _UP_CREATE_FLAGS+=(-e "RC_HOST_WORKSPACE=${_path}")

  # THE TOOL-DECLARED DATA MOUNTS WENT WITH THE MANIFEST (ADR-031 D4). A tool
  # that needs a host directory now gets it from the project's own cage config
  # mounts: block -- the same place every other mount is declared, host-side and
  # outside every cage mount (ADR-031 D5(a)). rc generates none of them, and the
  # protected-paths rule in this same command is what keeps a config from
  # showing credentials into a cage.

  # THE NAMED VOLUMES MOVED INTO THE CAGE CONFIG (ADR-031 D2). ely4.1 reported
  # that a named volume had no config-file form, which is why rc generated
  # these three flags; spike rip-cage-ely4.16 Q4 measured the map form working
  # on msb 0.6.18 (`named:` + `target:` + `create: ensure-exists`), so the
  # shipped template declares them and rc generates nothing. `rc destroy` still
  # removes rc-state-<cage> and rc-history-<cage> by name — it owns their
  # lifecycle either way, because msb remove alone orphans them.

  # ADR-002 D11: a mount rc generated above that lands at or inside a hidden
  # repo is dropped and said so (the operator's own config lines are refused
  # by the classifier instead).
  _up_drop_hidden_create_flags
}

# _up_hidden_repo_at GUEST -- print the host dir of the hidden repo GUEST is at
# or inside (from _UP_REPO_CLASS, the _git_classify_repos result cmd_up holds);
# non-zero when it is inside none.
_up_hidden_repo_at() {
  local _g="$1" _k _h _hg
  while IFS=$'\t' read -r _k _h _hg; do
    if [[ "$_k" == hide && ( "$_g" == "$_hg" || "$_g" == "$_hg/"* ) ]]; then
      printf '%s\n' "$_h"
      return 0
    fi
  done <<< "${_UP_REPO_CLASS:-}"
  return 1
}

# _up_drop_hidden_create_flags -- remove from _UP_CREATE_FLAGS every "-v SRC:DST[:mode]"
# rc generated itself (the worktree mounts and covers) whose DST is at or
# inside a hidden repo, and print one line per dropped mount through log. A mount inside a
# hide would abort boot or defeat it; the cage still boots without it.
_up_drop_hidden_create_flags() {
  [[ -n "${_UP_REPO_CLASS:-}" ]] || return 0
  local _i _tok _spec _dst _repo _kept=()
  for ((_i = 0; _i < ${#_UP_CREATE_FLAGS[@]}; _i++)); do
    _tok="${_UP_CREATE_FLAGS[_i]}"
    if [[ "$_tok" == "-v" && $((_i + 1)) -lt ${#_UP_CREATE_FLAGS[@]} ]]; then
      _spec="${_UP_CREATE_FLAGS[_i+1]}"
      _dst="${_spec#*:}"
      _dst="${_dst%%:*}"
      if _repo="$(_up_hidden_repo_at "$_dst")"; then
        log "Dropped rc's own mount of ${_spec%%:*} (it lands inside a hidden repo): mount ${_repo} by its own line; read-only is enough"
        _i=$((_i + 1))
        continue
      fi
    fi
    _kept+=("$_tok")
  done
  _UP_CREATE_FLAGS=("${_kept[@]+"${_kept[@]}"}")
}


# _agent_config_paths_load -- print the agent-config-paths list
# (_agent_config_paths_resolve, cli/lib/protected_paths.sh), one TAB-separated entry
# per line: `redirect FILE KEY`, `lock PATH` (as written) or `dotdir PATH` (PATH with
# `~/` expanded against $HOME, trailing `/` dropped). Grammar: the shipped file's
# header. No list, an unreadable file, a malformed line or a list with no entries is
# an error on stderr, return 1.
_agent_config_paths_load() {
  local _f _line _n=0 _verb _a _b _c _bad="" _tbl="" _p
  _f=$(_agent_config_paths_resolve) || return 1
  if [[ ! -r "$_f" || -d "$_f" ]]; then
    echo "Error: the agent-config-paths list ${_f} is not a readable file. Refusing to launch: fix its permissions, or point \$RC_AGENT_CONFIG_PATHS at a readable copy." >&2
    return 1
  fi
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    _n=$((_n + 1))
    _line="${_line%%#*}"
    _verb="" _a="" _b="" _c=""
    read -r _verb _a _b _c <<<"$_line"
    [[ -n "$_verb" ]] || continue
    case "$_verb" in
      redirect)
        if [[ -z "$_b" || -n "$_c" ]]; then _bad+="  line ${_n}: 'redirect' takes FILE KEY"$'\n'; continue; fi
        case "/${_a}/" in
          //*|*/../*|*/./*) _bad+="  line ${_n}: FILE '${_a}' must be relative to the project, with no '.' or '..' component"$'\n'; continue ;;
        esac
        [[ "$_b" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] \
          || { _bad+="  line ${_n}: KEY '${_b}' is not an env var name"$'\n'; continue; }
        _tbl+="redirect"$'\t'"${_a}"$'\t'"${_b}"$'\n' ;;
      dotdir)
        if [[ -z "$_a" || -n "$_b" ]]; then _bad+="  line ${_n}: 'dotdir' takes one PATH"$'\n'; continue; fi
        _p="$_a"
        case "$_p" in
          \~/?*) _p="${HOME}/${_p#\~/}" ;;
          /?*) ;;
          *) _bad+="  line ${_n}: PATH '${_p}' is neither ~/... nor absolute"$'\n'; continue ;;
        esac
        _tbl+="dotdir"$'\t'"${_p%/}"$'\t'"${_a%/}"$'\n' ;;
      lock)
        case "/${_a%/}/" in
          //*|*//*|*/../*|*/./*|*:*) _bad+="  line ${_n}: 'lock' takes one PATH relative to the project, with no '.', '..' or empty component and no ':'"$'\n'; continue ;;
        esac
        if [[ -n "$_b" ]]; then _bad+="  line ${_n}: 'lock' takes one PATH"$'\n'; continue; fi
        _tbl+="lock"$'\t'"${_a}"$'\n' ;;
      *) _bad+="  line ${_n}: '${_verb}' is not redirect, dotdir or lock"$'\n' ;;
    esac
  done <"$_f"
  if [[ -n "$_bad" ]]; then
    { echo "Error: the agent-config-paths list ${_f} has malformed line(s). Refusing to launch before any msb call: a line rc cannot read would drop a safety check in silence. The grammar is in the shipped copy's header (share/rip-cage/agent-config-paths):"; printf '%s' "$_bad"; } >&2
    return 1
  fi
  if [[ -z "$_tbl" ]]; then
    echo "Error: the agent-config-paths list ${_f} has no entries. Refusing to launch: an empty list switches off the workspace-trust and beads-redirect checks in silence. Restore the entries (the shipped copy has them), or delete the lines you mean to drop one by one." >&2
    return 1
  fi
  printf '%s' "$_tbl"
}

# _beads_redirect_dotdir_hit TARGET -- echo the display form of the first
# `dotdir` (agent-config-paths list) that TARGET is, lies inside, or is an
# ancestor of, compared by realpath (rip-cage-p4ss.12: a dotfiles repo can
# make one a symlink), lowercased on macOS (case-insensitive APFS). Echo
# nothing on no hit. Return 1 when the list cannot be loaded.
_beads_redirect_dotdir_hit() {
  local _t="$1" _tbl _k _abs _disp _real
  _tbl=$(_agent_config_paths_load) || return 1
  [[ "$(uname -s)" == "Darwin" ]] && _t=$(printf '%s' "$_t" | tr '[:upper:]' '[:lower:]')
  while IFS=$'\t' read -r _k _abs _disp; do
    [[ "$_k" == dotdir ]] || continue
    _real=$(realpath "$_abs" 2>/dev/null) || _real="$_abs"
    [[ "$(uname -s)" == "Darwin" ]] && _real=$(printf '%s' "$_real" | tr '[:upper:]' '[:lower:]')
    if [[ "$_t" == "$_real" || "$_t" == "$_real"/* || "$_real" == "$_t"/* ]]; then
      printf '%s\n' "$_disp"
      return 0
    fi
  done <<<"$_tbl"
  return 0
}

# _beads_redirect_locked_hit TARGET -- echo the first `lock DIR/` line
# (agent-config-paths list) whose folder TARGET is or lies inside, in any
# project: rc locks DIR at the root of every read-write mount, and TARGET may be
# in a tree this cage does not mount. TARGET is a realpath; compared lowercased
# on macOS. Echo nothing on no hit. Return 1 when the list cannot be loaded.
_beads_redirect_locked_hit() {
  local _t="$1/" _tbl _k _dir _rest _cmp
  _tbl=$(_agent_config_paths_load) || return 1
  [[ "$(uname -s)" == "Darwin" ]] && _t=$(printf '%s' "$_t" | tr '[:upper:]' '[:lower:]')
  while IFS=$'\t' read -r _k _dir _rest; do
    [[ "$_k" == lock && "$_dir" == */ ]] || continue
    _cmp="$_dir"
    [[ "$(uname -s)" == "Darwin" ]] && _cmp=$(printf '%s' "$_cmp" | tr '[:upper:]' '[:lower:]')
    if [[ "$_t" == *"/$_cmp"* ]]; then
      printf '%s\n' "$_dir"
      return 0
    fi
  done <<<"$_tbl"
  return 0
}

# --------------------------------------------------------------------------
# _beads_redirect_refusal RESOLVED_TARGET
#
# The one home of the .beads/redirect refusal rule. RESOLVED_TARGET is the
# realpath of an explicit redirect that resolved to an existing directory.
# Echo why rc refuses to mount it, or nothing when it may be mounted; the
# caller frames the reason (rc up refuses to launch). The exit status says which
# advice fits, so callers test it with
# `reason=$(_beads_redirect_refusal "$t") || status=$?` (rc runs set -e):
#   0  nothing to refuse, nothing echoed;
#   1  not a mountable beads dir -- the caller's "point the redirect at the
#      main repo's .beads, or delete it" advice applies;
#   2  a real beads dir under a protected or locked path -- the reason carries its own
#      advice, because pointing at the main repo's .beads is no fix there.
#
# The target would be mounted READ-WRITE at /workspace/.beads, and the
# redirect file is workspace content (ADR-024), so "../../.<agent-dir>" must never
# reach a host agent dir's hooks. Checked in this order, first hit wins:
#   1. the realpath carries no control characters (msb argv is one token per
#      line, so a newline would inject mount tokens) -- rip-cage-p4ss.1;
#   2. it is a beads dir: named .beads and holding metadata.json;
#   3. it is not inside a $HOME dotdir, and is not, is not inside and is no
#      ancestor of a `dotdir` the agent-config-paths list names (by realpath),
#      nor inside a folder that list locks whole (`lock DIR/`, ADR-002 D11,
#      rip-cage-p4ss.20); a list rc cannot read refuses, return 2 (fail closed);
#   4. no component matches the protected-paths list;
#   5. it does not expose the secrets dir (ADR-031 D5(a));
#   6. it does not equal or contain an rc authority directory, nor lie inside
#      the projects dir or the state root (the --conf dir leg is
#      equals-or-contains only; ADR-032 D2; _UP_CONF_DIR, exported by rc up,
#      supplies the config dir);
#   7. it holds no .git entry at any depth, matched case-insensitively
#      (rip-cage-wz81): the workspace's .git gets covers, this mount none.
# --------------------------------------------------------------------------
_beads_redirect_refusal() {
  local _target="$1" _home_real _pat _list _bd_git _bd_dot="" _bd_lock=""
  _home_real=$(realpath "$HOME" 2>/dev/null) || _home_real="$HOME"
  if [[ "$_target" =~ [[:cntrl:]] ]]; then
    echo "its resolved path contains control characters"
  elif [[ "$(basename "$_target")" != ".beads" || ! -f "${_target}/metadata.json" ]]; then
    echo "${_target} is not a .beads dir (needs the name .beads and a metadata.json)"
  elif [[ "$_target" == "${_home_real}"/.* ]]; then
    echo "${_target} is inside a home dotdir"
  elif ! _bd_dot=$(_beads_redirect_dotdir_hit "$_target") || ! _bd_lock=$(_beads_redirect_locked_hit "$_target"); then
    echo "rc cannot read its agent-config-paths list, so it cannot check ${_target} against the agent dotdirs and locked folders (see the error above). Fix the list, then retry"
    return 2
  elif [[ -n "$_bd_dot" ]]; then
    echo "${_target} is, is inside, or is an ancestor of ${_bd_dot} (compared by realpath, so a symlinked dotdir counts; the agent-config-paths list names it)"
  elif [[ -n "$_bd_lock" ]]; then
    echo "${_target} is inside '${_bd_lock}', a folder the agent-config-paths list locks read-only as a whole (ADR-002 D11). Point the redirect at a .beads outside it, or delete it"
    return 2
  elif _pat=$(_protected_paths_path_match "$_target"); then
    _list=$(_protected_paths_resolve 2>/dev/null) || _list="your protected-paths list"
    echo "${_target} matched secret-path denylist pattern '${_pat}' in the protected-paths list this run read, ${_list}. If that tree holds no secret, remove or change the '${_pat}' line there; otherwise point the redirect at a .beads outside every protected path, or delete it"
    return 2
  elif _mount_src_exposes_secrets_dir "$_target"; then
    echo "${_target} is or contains $(_protected_paths_secrets_dir) -- the secrets directory msb --secret reads the real token value from, which no cage mount may expose (ADR-031 D5(a)). Point the redirect at a .beads that does not contain it, or delete it"
    return 2
  elif _mount_src_overlaps_authority_dir "$_target" "${_UP_CONF_DIR:-}"; then
    echo "${_target} equals, contains, or lies inside ${_PP_AUTH_HIT:-an rc authority directory} (rc's authority directories are the projects directory, the config's directory and the state directory root), which no cage mount may reach (ADR-032 D2). Point the redirect at a .beads outside it, or delete it"
    return 2
  elif _bd_git=$(find "$_target" -iname .git -print -quit 2>/dev/null) && [[ -n "${_bd_git}" ]]; then
    echo "${_target} holds a git repo (${_bd_git}); mounted read-write at /workspace/.beads, its hooks and config would be guest-writable and run by the host's git, and rc covers .git only at the workspace. Point the redirect at a .beads with no .git inside, or delete it"
    return 2
  else
    return 0
  fi
  return 1
}


# _up_prepare_environment — build the env (-e), resource-limit, and beads parts of _UP_CREATE_FLAGS.
#
# Globals written: _UP_CREATE_FLAGS (appended to)
# Parameters:
#   $1  path          — validated workspace path
#   $2  port          — optional host port to expose (pass "" to skip)
#   $3  env_file      — optional path to env file   (pass "" to skip)
#   $4  rc_cpus       — CPU override, or "" to leave the config's cpus: alone
#   $5  rc_memory     — memory override, or "" to leave the config's memory: alone
_up_prepare_environment() {
  local _path="$1" _port="$2" _env_file="$3" _rc_cpus="$4" _rc_memory="$5"

  # Forward git identity from host
  local git_name git_email
  git_name=$(git config user.name 2>/dev/null || true)
  git_email=$(git config user.email 2>/dev/null || true)
  if [[ -n "$git_name" ]]; then
    _UP_CREATE_FLAGS+=(-e "GIT_AUTHOR_NAME=${git_name}")
  fi
  if [[ -n "$git_email" ]]; then
    _UP_CREATE_FLAGS+=(-e "GIT_AUTHOR_EMAIL=${git_email}")
  fi

  # Optional flags
  if [[ -n "$_port" ]]; then
    # rip-cage-p4ss.10: bind loopback explicitly. msb 0.7.8 already defaults to
    # 127.0.0.1 (probed live: ss shows 127.0.0.1:<port>), but its help documents
    # BIND_ADDR:HOST:GUEST without naming the default, so rc pins it rather than
    # inherit a future change that would expose a dev server on the LAN.
    _UP_CREATE_FLAGS+=(-p "127.0.0.1:${_port}:${_port}")
  fi
  if [[ -n "$_env_file" ]]; then
    # msb create has no --env-file: one -e per line, blank and # lines skipped.
    local _env_line
    while IFS= read -r _env_line || [[ -n "$_env_line" ]]; do
      [[ -z "$_env_line" || "$_env_line" == \#* ]] && continue
      _UP_CREATE_FLAGS+=(-e "$_env_line")
    done < "$_env_file" || { echo "Error: cannot read env file: $_env_file" >&2; exit 1; }
  fi

  # Resource overrides, only when the operator gave them on the rc up command
  # line (rip-cage-g3ey). msb's --cpus/--memory flags beat the --conf file, so
  # an unconditional default here would silently replace the config's cpus:/
  # memory: lines (ADR-031 D2: the config owns everything rc cannot compute).
  [[ -n "$_rc_cpus" ]] && _UP_CREATE_FLAGS+=(--cpus="$_rc_cpus")
  [[ -n "$_rc_memory" ]] && _UP_CREATE_FLAGS+=(--memory="$_rc_memory")

  # Beads: configure container based on project's storage mode (metadata.json dolt_mode)
  local beads_dir="${_path}/.beads"
  # Resolve beads redirect (worktrees share .beads/ via a redirect file)
  # An empty one is no redirect: bd reads it so, and rc creates it as a
  # placeholder (_beads_exec_covers, rip-cage-p4ss.14).
  if [[ -s "${beads_dir}/redirect" ]]; then
    local redirect_target
    redirect_target=$(cat "${beads_dir}/redirect")
    # Security: reject absolute paths and control characters in redirect
    if [[ "$redirect_target" == /* ]] || [[ "$redirect_target" =~ [[:cntrl:]] ]]; then
      log "Warning: .beads/redirect contains absolute path or control chars — ignoring"
    else
      # Redirect is relative to the workspace root (project directory)
      local resolved_beads
      resolved_beads=$(realpath "${_path}/${redirect_target}" 2>/dev/null || true)
      if [[ -n "$resolved_beads" && -d "$resolved_beads" ]]; then
        # VALIDITY BEFORE A READ-WRITE MOUNT: the target is mounted rw at
        # /workspace/.beads, so _beads_redirect_refusal must find nothing to refuse.
        # Any reason is a hard refusal before any msb call; status 2 reasons
        # carry their own advice.
        local _redir_reason _redir_status=0
        _redir_reason=$(_beads_redirect_refusal "$resolved_beads") || _redir_status=$?
        if [[ "$_redir_status" -eq 1 ]]; then
          echo "Error: .beads/redirect (${beads_dir}/redirect) is refused: ${_redir_reason}. rc mounts a redirect target read-write into the cage, so it must be a real beads dir outside your home dotdirs. Refusing to launch before any msb call (ADR-024). Point the redirect at the main repo's .beads, or delete it." >&2
          exit 1
        elif [[ "$_redir_status" -ne 0 ]]; then
          echo "Error: .beads/redirect (${beads_dir}/redirect) is refused: ${_redir_reason}. Refusing to launch before any msb call (ADR-024)." >&2
          exit 1
        fi
        log "Beads: resolved redirect → $resolved_beads"
        beads_dir="$resolved_beads"
        # Mount the real .beads/ over the worktree's redirect
        _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${resolved_beads}:/workspace/.beads")")
      else
        log "Warning: .beads/redirect points to $redirect_target but could not resolve"
      fi
    fi
  elif [[ "$wt_detected" == "true" ]] \
    && [[ ! -f "${beads_dir}/dolt-server.port" ]] \
    && [[ ! -d "${beads_dir}/dolt" ]] \
    && [[ ! -d "${beads_dir}/embeddeddolt" ]]; then
    # ADR-007 D6: worktree has no explicit redirect and no runtime Dolt data
    # (no port file, no server dolt/ dir, no embedded dolt dir). A fresh git
    # worktree inherits tracked .beads/ files (metadata.json, config.yaml) but
    # not the gitignored runtime files. Without this fallback, bd inside the
    # container would connect to host.docker.internal:0 (no port) or try to
    # use an empty embedded engine. Fix: mount the main repo's .beads/ over
    # the worktree's .beads/, same mechanism as an explicit redirect.
    local main_beads_dir resolved_main_beads
    main_beads_dir="$wt_main_beads"
    # Resolve symlinks first: a .beads/ symlink is followed by the bind-mount,
    # so the resolved target is what actually gets shown into the cage. The
    # allowed-roots check that used to follow retired with the guard
    # (ADR-031 D2); the protected-paths rule is what still refuses a target
    # aimed at a credential store.
    resolved_main_beads=$(realpath "$main_beads_dir" 2>/dev/null || true)
    if [[ -z "$resolved_main_beads" || ! -d "$resolved_main_beads" ]]; then
      log "Warning: worktree auto-redirect — main repo .beads/ not found at $main_beads_dir; bd will fail inside the container (see wrapper diagnostic)"
    elif _wt_beads_pat=$(_protected_paths_path_match "$resolved_main_beads"); then
      log "Warning: worktree auto-redirect — main repo .beads/ at $resolved_main_beads is a protected path ('${_wt_beads_pat}'); refusing to mount"
    elif _mount_src_exposes_secrets_dir "$resolved_main_beads"; then
      # rip-cage-ely4.7.17 fix round 4: same predicate as the explicit
      # redirect branch above; this branch's own posture is warn-and-skip
      # (main_beads_dir is derived from the main repo's own git structure,
      # not raw workspace content), so it stays a warning, not exit 1.
      log "Warning: worktree auto-redirect — main repo .beads/ at $resolved_main_beads contains $(_protected_paths_secrets_dir), the secrets directory; refusing to mount"
    elif _mount_src_overlaps_authority_dir "$resolved_main_beads" "${_UP_CONF_DIR:-}"; then
      # ADR-032 D2: same warn-and-skip posture as the secrets branch above.
      echo "Warning: worktree auto-redirect — main repo .beads/ at $resolved_main_beads equals, contains, or lies inside ${_PP_AUTH_HIT:-an rc authority directory}; refusing to mount" >&2
    else
      log "Beads: worktree has no runtime data — auto-redirecting to main repo .beads/ ($resolved_main_beads)"
      beads_dir="$resolved_main_beads"
      _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${resolved_main_beads}:/workspace/.beads")")
    fi
  fi
  # Determine beads storage mode from metadata.json
  local beads_dolt_mode=""
  if [[ -f "${beads_dir}/metadata.json" ]]; then
    beads_dolt_mode=$(jq -r '.dolt_mode // empty' "${beads_dir}/metadata.json" 2>/dev/null || true)
  fi
  if [[ "$beads_dolt_mode" == "embedded" ]] || [[ -z "$beads_dolt_mode" ]]; then
    # Embedded Dolt or no metadata: let bd use embedded engine on bind mount
    log "Beads: embedded mode — no Dolt server connection"
  else
    # Server/owned/external mode: connect to host's Dolt server.
    # rip-cage-rj68 (S6): msb's host-gateway hostname — see the
    # CAGE_HOST_ADDR comment above for the same swap + its known limitation.
    _UP_CREATE_FLAGS+=(-e "BEADS_DOLT_SERVER_MODE=1")
    _UP_CREATE_FLAGS+=(-e "BEADS_DOLT_SERVER_HOST=host.microsandbox.internal")
    local dolt_port_file="${beads_dir}/dolt-server.port"
    local _dolt_port_env_arg
    _dolt_port_env_arg=$(_bd_dolt_port_inject_arg "$dolt_port_file")
    if [[ -n "$_dolt_port_env_arg" ]]; then
      _UP_CREATE_FLAGS+=(-e "$_dolt_port_env_arg")
    fi
    log "Beads: server mode — connecting to host Dolt server"
    # ADR-007 D8: host-side pre-flight — warn if port is missing/stale/corrupt.
    # Must run AFTER D6 worktree auto-redirect (above) so beads_dir is resolved to
    # the main repo's .beads/ (matching what the container sees).
    # Warn-not-fail: bd is optional; broken bd state must not block the container
    # (explicit ADR-001 exception per ADR-007 D8 rationale).
    _bd_host_preflight "$beads_dir" "$beads_dolt_mode"
  fi
}


# _up_sha256 [FILE] -- hex SHA-256 of FILE, or of stdin; the one hash helper.
# shasum ships with perl, and Arch keeps it at /usr/bin/core_perl, off the
# default PATH (rip-cage-vw7c: a bare `shasum` killed rc up with exit 127).
# GNU coreutils' sha256sum covers every Linux; shasum covers macOS.
_up_sha256() {
  local _out
  if command -v shasum >/dev/null 2>&1; then
    _out=$(shasum -a 256 "$@") || return 1
  elif command -v sha256sum >/dev/null 2>&1; then
    _out=$(sha256sum "$@") || return 1
  else
    echo "Error: rc needs shasum or sha256sum on PATH to fingerprint the cage config and mounts; install perl (shasum) or coreutils (sha256sum), or add the directory holding one to PATH." >&2
    return 1
  fi
  printf '%s\n' "${_out%% *}"
}


# _up_cage_conf_sha CONF -- content hash of the cage config, or "" if unreadable.
_up_cage_conf_sha() {
  local _conf="$1"
  [[ -r "$_conf" ]] || { printf ''; return 0; }
  _up_sha256 "$_conf"
}


# ---------------------------------------------------------------------------
# Host-tool line wiring, child B (rip-cage-jdl2.3.2; ADR-032 D2/D6): the
# presence label, check sites 2 and 3, and the label rows shared by the real
# create and the --dry-run preview. The gatekeeper start/stop is child C's:
# it calls _up_host_tools_site3_ok before every start.
# ---------------------------------------------------------------------------

# _up_host_tools_presence_differs NAME -- 0 when the declaration's presence now
# (site 1's _UP_HOST_TOOLS_PRESENT) differs from the cage's recorded label.
# Contents are never compared.
_up_host_tools_presence_differs() {
  [[ "$(_host_tools_label_value "$1")" != "${_UP_HOST_TOOLS_PRESENT:-absent}" ]]
}

# _up_check_no_reload_presence NAME -- --no-reload cannot honour a presence
# change (a route cannot be added to or removed from an existing cage without
# a recreate): one Error: line and return 1; 0 when presence is unchanged.
# JSON mode exits through json_error.
_up_check_no_reload_presence() {
  local _name="$1" _was
  _up_host_tools_presence_differs "$_name" || return 0
  _was=$(_host_tools_label_value "$_name")
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "--no-reload cannot apply a host-tool declaration change to cage ${_name}" "HOST_TOOLS_NO_RELOAD_PRESENCE"
  echo "Error: --no-reload was given, but the host-tool declaration for cage ${_name} is now ${_UP_HOST_TOOLS_PRESENT:-absent} and the cage was created ${_was} (rc.host-tools); a route cannot be added or removed without a recreate. Drop --no-reload to recreate it, or run rc up --replace." >&2
  return 1
}

# _up_add_host_tools_labels NAME -- append the host-tool label rows to
# _UP_CREATE_FLAGS: rc.host-tools=<present|absent> always, rc.state-dir only when
# present. The ONE producer for the real create path and the --dry-run
# preview, so the two cannot drift.
_up_add_host_tools_labels() {
  local _name="$1"
  if [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]]; then
    _UP_CREATE_FLAGS+=(--label "rc.host-tools=present" --label "rc.state-dir=$(_rc_state_dir "$_name")")
  else
    _UP_CREATE_FLAGS+=(--label "rc.host-tools=absent")
  fi
}

# _up_msb_argv_mount_sources -- print the host source of every mount in the
# FINAL _UP_MSB_ARGV, one per line: the -v src:dst[:mode] rows and the
# --mount-file src:dst[:ro] rows (covers included). Site 2 reads exactly the
# list msb will see; the real create and --dry-run share this one reader.
_up_msb_argv_mount_sources() {
  local _i=0 _n=${#_UP_MSB_ARGV[@]} _a _spec
  while [[ "$_i" -lt "$_n" ]]; do
    _a="${_UP_MSB_ARGV[$_i]}"
    if [[ ( "$_a" == "-v" || "$_a" == "--mount-file" ) && $((_i + 1)) -lt "$_n" ]]; then
      _spec="${_UP_MSB_ARGV[$((_i + 1))]}"
      printf '%s\n' "${_spec%%:*}"
      _i=$((_i + 2))
    else
      _i=$((_i + 1))
    fi
  done
}

# _up_drop_create_mount SRC -- remove the computed -v row whose (resolved)
# host source is SRC from _UP_CREATE_FLAGS. Non-zero when no such row exists (the
# source came from a cover or a --mount row, which are not droppable).
_up_drop_create_mount() {
  local _src="$1" _i=0 _n=${#_UP_CREATE_FLAGS[@]} _a _spec _found=1
  local _new=()
  while [[ "$_i" -lt "$_n" ]]; do
    _a="${_UP_CREATE_FLAGS[$_i]}"
    if [[ "$_a" == "-v" && $((_i + 1)) -lt "$_n" ]]; then
      _spec="${_UP_CREATE_FLAGS[$((_i + 1))]}"
      if [[ "${_spec%%:*}" == "$_src" ]]; then
        _found=0
      else
        _new+=("$_a" "${_UP_CREATE_FLAGS[$((_i + 1))]}")
      fi
      _i=$((_i + 2))
    else
      _new+=("$_a")
      _i=$((_i + 1))
    fi
  done
  _UP_CREATE_FLAGS=(${_new[@]+"${_new[@]}"})
  return "$_found"
}

# _up_host_tools_site2 NAME -- check site 2 of three (ADR-032 D2): run against
# the FINAL _UP_MSB_ARGV, immediately before the create argv executes (and in
# the --dry-run preview). Reads _UP_MSB_ARGV and _UP_CREATE_FLAGS (the callers'
# locals). 1) every computed mount source (not a config row) is run through
# the authority-directory predicate: a hit is dropped with the standard
# warning and the argv rebuilt ONCE; a second hit, or a hit with nothing
# droppable behind it (a cover, an explicit --mount row), refuses. 2) with a
# declaration present: the declaration is loaded against that source list, the
# python3 prerequisite is checked against it, and the socket path is rechecked
# with the FINAL cage name (site 1 saw the pre-disambiguation one). Returns 1
# with an Error: line on refusal; the caller must not create.
_up_host_tools_site2() {
  local _name="$1" _mlist _src _hit _hits _aut _bad _pass
  # What the refusal says happened: on a converge the old cage is already gone.
  local _ctx="the cage was not created"
  if [[ "${_UP_CONVERGE_DONE:-false}" == "true" ]]; then
    _ctx="the cage was not created — the previous cage was removed and not recreated; fix the declaration (or the mount) and run rc up again; host mounts and named volumes are intact"
  fi
  if ! _mlist=$(mktemp "/tmp/rc-host-tools-argv.XXXXXX"); then
    echo "Error: cannot create a temp file under /tmp for the create-argv mount list" >&2
    return 1
  fi
  for _pass in 1 2; do
    _up_msb_argv_mount_sources >"$_mlist"
    _hits=""
    while IFS= read -r _src; do
      [[ -n "$_src" ]] || continue
      if _mount_src_overlaps_authority_dir "$_src" "${_UP_CONF_DIR:-}"; then
        _hits="${_hits}${_src}"$'\n'
      fi
    done <"$_mlist"
    [[ -n "$_hits" ]] || break
    _bad=""
    # Pass 2 is defensive and unreachable by construction. Pass 1 drops every
    # hit that has a computed -v row behind it and refuses any hit that has
    # none, so the rebuilt argv can only hit again if a dropped source is also
    # carried by a cover (covers are appended after the rebuild's -v rows and
    # are not in _UP_CREATE_FLAGS). No cover shares a computed mount's source
    # today, so no test reaches it; it stays so that case refuses, not mounts.
    if [[ "$_pass" -eq 2 ]]; then
      _bad="${_hits%%$'\n'*}"
    else
      while IFS= read -r _src; do
        [[ -n "$_src" ]] || continue
        if _up_drop_create_mount "$_src"; then
          _mount_src_authority_warn "computed mount" "$_src" "${_UP_CONF_DIR:-}" || true
        else
          _bad="$_src"
          break
        fi
      done <<<"$_hits"
    fi
    if [[ -n "$_bad" ]]; then
      _mount_src_overlaps_authority_dir "$_bad" "${_UP_CONF_DIR:-}" || true
      _aut="${_PP_AUTH_HIT:-}"
      echo "Error: the msb create argv for ${_name} mounts ${_bad}, which equals, contains, or lies inside the rc authority directory ${_aut:-(unresolvable path)}; a cage must not reach it; ${_ctx} (ADR-032 D2)." >&2
      rm -f "$_mlist"
      return 1
    fi
    _up_build_msb_create_argv "$_name"
  done
  if [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]]; then
    if ! _host_tools_load "$_UP_HOST_TOOLS_FILE" "$_mlist" >/dev/null; then
      # The loader's Error: line stays the only one; this plain line says what
      # happened to the cage.
      echo "rc up: ${_ctx}" >&2
      rm -f "$_mlist"
      return 1
    fi
    if ! _rc_python3_check "$_mlist" "$_ctx" \
        || ! _rc_socket_path_check "$_name" "$_ctx"; then
      rm -f "$_mlist"
      return 1
    fi
  fi
  rm -f "$_mlist"
  return 0
}

# _up_host_tools_site3_ok NAME [start|attach] -- check site 3 of three (ADR-032 D2): an
# EXISTING cage (stopped, before msb start; running, before attach). With a
# declaration present now, load it and check python3 against the mount sources
# msb recorded for the cage (the cage keeps those mounts until recreated). A
# defect: one Error: line and return 1, and the caller must not start or
# attach. Child C calls this before every gatekeeper start. With no
# declaration present now there is nothing to check (a cage labelled present
# whose file was removed keeps its route until --replace).
_up_host_tools_site3_ok() {
  local _name="$1" _mlist _ctx="nothing was started"
  [[ "${2:-start}" == "attach" ]] && _ctx="not attaching"
  [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]] || return 0
  if ! _mlist=$(mktemp "/tmp/rc-host-tools-recorded.XXXXXX"); then
    echo "Error: cannot create a temp file under /tmp for the recorded mount list" >&2
    return 1
  fi
  if ! _host_tools_mounts_from_inspect "$_name" >"$_mlist"; then
    echo "Error: cannot read the mounts msb recorded for cage ${_name}, so the host-tool declaration cannot be checked against them; ${_ctx}." >&2
    rm -f "$_mlist"
    return 1
  fi
  if ! _host_tools_load "$_UP_HOST_TOOLS_FILE" "$_mlist" >/dev/null; then
    echo "rc up: ${_ctx}" >&2
    rm -f "$_mlist"
    return 1
  fi
  if ! _rc_python3_check "$_mlist" "$_ctx"; then
    rm -f "$_mlist"
    return 1
  fi
  rm -f "$_mlist"
  return 0
}


# ---------------------------------------------------------------------------
# Host-tool gatekeeper lifecycle under rc up, child C (rip-cage-jdl2.3.3;
# ADR-032 D6). The start/stop mechanics are cli/lib/host_tools.sh's; these
# are the cmd_up-side wrappers. A cage's route was created against the state
# directory in its rc.state-dir label, so every act on an EXISTING cage uses
# that directory, not whatever RC_STATE_DIR says now.
# ---------------------------------------------------------------------------

# _up_host_tools_cage_state_dir NAME -- the rc.state-dir label, else the
# cage's default state directory.
_up_host_tools_cage_state_dir() {
  local _d
  _d=$(_msb_label "$1" "rc.state-dir" 2>/dev/null || true)
  [[ -n "$_d" ]] || _d=$(_rc_state_dir "$1")
  printf '%s\n' "$_d"
}

# _up_host_tools_stop NAME -- stop the cage's gatekeeper, if any (no-op, exit 0,
# when none runs or the cage never had a state directory); non-zero, one Error:
# line, when the directory or its pid file is not safe to act on.
_up_host_tools_stop() {
  local _d
  _d=$(_up_host_tools_cage_state_dir "$1")
  _host_tools_gatekeeper_stop "$1" "$_d"
}

# _up_host_tools_stop_precheck NAME -- the stop's preconditions (safe directory,
# readable pid file) checked BEFORE the cage is stopped, so a refusal leaves the
# running cage and its session untouched. Non-zero, Error: line(s), on refusal.
_up_host_tools_stop_precheck() {
  local _d
  _d=$(_up_host_tools_cage_state_dir "$1")
  _host_tools_dir_ok "$1" "$_d" && _host_tools_pidfile_check "$_d"
}

# _up_host_tools_gatekeeper_fresh NAME -- with a declaration present: stop any
# gatekeeper still alive for the cage, create the state directory, start one
# serving the CURRENT normalized declaration. Absent declaration: nothing.
# Callers on an existing cage have already passed site 3.
_up_host_tools_gatekeeper_fresh() {
  local _d
  [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]] || return 0
  _d=$(_up_host_tools_cage_state_dir "$1")
  _host_tools_gatekeeper_restart "$1" "$_UP_HOST_TOOLS_JSON" "$_d"
}

# _up_host_tools_running_branch NAME -- the running cage's rules, before attach,
# in order (site 3 already ran): (1) presence differs from the label: say so,
# start nothing; (2) label present and the gatekeeper dead: start it; alive:
# leave it; (3) the file's contents differ from the running gatekeeper's
# tools.json: say so. A live gatekeeper is never killed here. Non-zero only
# when a needed start failed.
_up_host_tools_running_branch() {
  local _n="$1" _d _was
  if _up_host_tools_presence_differs "$_n"; then
    if [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]]; then _was=added; else _was=removed; fi
    log "host-tool declaration ${_was}; takes effect on \`rc up --replace\`"
    return 0
  fi
  [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]] || return 0
  _d=$(_up_host_tools_cage_state_dir "$_n")
  if ! _host_tools_gatekeeper_alive "$_n" "$_d"; then
    _host_tools_state_dir_create "$_n" "$_d" || return 1
    _host_tools_gatekeeper_start "$_n" "$_UP_HOST_TOOLS_JSON" "$_d" || return 1
    return 0
  fi
  if [[ "$(cat "$_d/tools.json" 2>/dev/null)" != "$_UP_HOST_TOOLS_JSON" ]]; then
    log "host-tool declaration changed; takes effect on \`rc up --replace\`"
  fi
  return 0
}


# ---------------------------------------------------------------------------
# Hidden-repo set (ADR-002 D11, "A changed hidden set is a changed config";
# rip-cage-rsh9.17.3.3). The set is the hide lines of _UP_REPO_CLASS, the
# _git_classify_repos result cmd_up holds: nothing here scans again.
# ---------------------------------------------------------------------------

# _up_hidden_set_sha -- sha256 of the hidden set: the hide<TAB>host<TAB>guest
# lines of _UP_REPO_CLASS, sorted. The empty set has a hash too (the hash of
# nothing), so a create always stamps rc.hidden-repos-sha.
_up_hidden_set_sha() {
  printf '%s\n' "${_UP_REPO_CLASS:-}" | awk -F'\t' '$1 == "hide"' | LC_ALL=C sort | _up_sha256
}

# _up_add_hidden_repos_label -- append the rc.hidden-repos-sha label row to
# _UP_CREATE_FLAGS: the ONE producer for the real create and the --dry-run preview.
_up_add_hidden_repos_label() {
  _UP_CREATE_FLAGS+=(--label "rc.hidden-repos-sha=$(_up_hidden_set_sha)")
}

# _up_hidden_set_change_kind NAME -- print and return 0 when the cage's
# recorded hidden set differs from the current scan: "changed" (label differs)
# or "unrecorded" (no label, and the current set is non-empty: fail closed).
# Return 1, printing nothing, when they agree, or when there is no label and
# nothing to hide (a pre-epic cage with nothing to hide is not churned).
_up_hidden_set_change_kind() {
  local _stored
  _stored=$(_msb_label "$1" "rc.hidden-repos-sha" 2>/dev/null || true)
  if [[ -z "$_stored" ]]; then
    [[ -n "$(_git_class_guests hide "${_UP_REPO_CLASS:-}")" ]] || return 1
    echo unrecorded
    return 0
  fi
  [[ "$_stored" != "$(_up_hidden_set_sha)" ]] || return 1
  echo changed
}

# _up_hidden_set_reason NAME KIND -- the one reason line a recreate on a hidden-set change prints.
_up_hidden_set_reason() {
  # Under --dry-run nothing is recreated: say "would recreate".
  local _verb="recreating"
  [[ "${DRY_RUN:-}" == "true" ]] && _verb="would recreate"
  if [[ "$2" == unrecorded ]]; then
    log "Hidden repos: cage $1 has no record of the set it was created with (it predates rc.hidden-repos-sha) and rc now hides some; ${_verb} it (ADR-002 D11)."
  else
    log "Hidden repos changed since cage $1 was created: the set rc hides now differs from the one recorded at create; ${_verb} it (ADR-002 D11)."
  fi
}

# _up_check_no_reload_hidden NAME -- --no-reload cannot honour a changed hidden
# set (the hide is a create-time mount): one Error: line and return 1; 0 when
# the set is unchanged. Same shape as _up_check_no_reload_presence. JSON mode
# exits through json_error.
_up_check_no_reload_hidden() {
  local _name="$1" _kind
  _kind=$(_up_hidden_set_change_kind "$_name") || return 0
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "--no-reload cannot apply a change in the hidden repos to cage ${_name}" "HIDDEN_REPOS_NO_RELOAD"
  if [[ "$_kind" == unrecorded ]]; then
    echo "Error: --no-reload was given, but cage ${_name} has no record of the git repos it hides (rc.hidden-repos-sha) and rc now hides some; a mount cannot be added without a recreate. Drop --no-reload to recreate it, or run rc up --replace." >&2
  else
    echo "Error: --no-reload was given, but the set of git repos rc hides changed since cage ${_name} was created (rc.hidden-repos-sha); a mount cannot be added or removed without a recreate. Drop --no-reload to recreate it, or run rc up --replace." >&2
  fi
  return 1
}

# _up_hidden_repos_json -- the current scan as a JSON array of {host, guest}.
_up_hidden_repos_json() {
  printf '%s\n' "${_UP_REPO_CLASS:-}" | jq -R -s -c '
    split("\n") | map(select(startswith("hide\t")) | split("\t") | {host: .[1], guest: .[2]})'
}

# _up_print_hidden_repos [would] -- one line per (hidden repo, guest path) of
# the current scan through log: "Hiding ..." on a real create, "Would hide ..."
# on a dry-run (stdout, beside "Would run:").
_up_print_hidden_repos() {
  local _k _h _g
  while IFS=$'\t' read -r _k _h _g; do
    [[ "$_k" == hide ]] || continue
    if [[ "${1:-}" == would ]]; then
      log "Would hide host repo ${_h} at ${_g} (clone it onto your volume; cage-config skill)"
    else
      log "Hiding git repo ${_h} at ${_g}: clone it onto your volume (cage-config skill)"
    fi
  done <<< "${_UP_REPO_CLASS:-}"
}

# _up_report_hidden_repos NAME -- on resume or attach (both output modes; under
# --output json the lines go to stderr), one line
# naming the guest paths the cage was created with: the guest of every
# .config.mounts[] entry of msb inspect whose host is the README dir. No host
# path, no stored state. When the current scan differs from the cage's label,
# one more line says rc up --replace applies the change (a running cage keeps
# its mounts). Runs no mount preparation and no device count.
_up_report_hidden_repos() {
  local _name="$1" _raw _guests _kind
  _raw="$(_msb_inspect_json "$_name" 2>/dev/null)" || return 0
  _guests=$(jq -r --arg d "$(_protected_paths_hidden_repo_dir)" '[.config.mounts[]? | select(.host == $d) | .guest] | join(" ")' <<<"$_raw" 2>/dev/null || true)
  if [[ -n "$_guests" ]]; then
    log "Cage ${_name} hides git repos at (as created with): ${_guests}; clone them onto your volume (cage-config skill)."
  fi
  if _kind=$(_up_hidden_set_change_kind "$_name"); then
    log "The git repos rc would hide now differ from those cage ${_name} was created with; rc up --replace applies the change."
  fi
}


# _up_converge_needed NAME CONF
#
# True when a STOPPED cage's config file differs from the one it was created
# from. ADR-031 D3 keeps today's converge-on-up behaviour for a stopped cage;
# with the merge engine gone, "did it change?" is a content hash of ONE file
# rather than a field-by-field diff of a merged structure.
#
# THIS IS NOT AN OPTIMISATION, it is a correctness requirement. Converging
# unconditionally would mean (a) a stopped cage could never simply be resumed
# — every `rc up` would destroy and recreate it — and (b) the recursive
# cmd_up that performs the recreate would have no termination condition but
# "the remove succeeded", so a failed remove would loop forever.
#
# A cage with no stored hash predates this label: converge, which is the safe
# direction (it lands the cage on the current config) and self-heals, since
# the recreate stamps the hash.
_up_converge_needed() {
  local _name="$1" _conf="$2"

  # RE-ENTRY GUARD, and it is structural rather than advisory. A converge ends
  # in a recursive cmd_up; if that inner call could converge again, the only
  # thing stopping an infinite loop would be the outer remove having worked.
  # A failed remove, or a cage whose label never lands, would spin forever.
  # One converge per invocation, enforced here, makes that impossible no
  # matter what any label says.
  if [[ "${_UP_CONVERGE_DONE:-false}" == "true" ]]; then
    return 1
  fi

  # One read answers every label question below, and a failed read refuses: a
  # missing label means "recreate", so an unread one must not look missing
  # (rip-cage-6s5a).
  local _MSB_INSPECT_SNAPSHOT="" _snap
  _snap=$(_msb_inspect_json "$_name") || _up_refuse_unreadable_state "$_name" "${path:-}"
  _MSB_INSPECT_SNAPSHOT="$_snap"

  # A changed hidden-repo set is a changed config (ADR-002 D11): the hide is a
  # create-time mount. Say why before the recreate,
  # whichever other key (presence, config hash) also differs.
  local _hidden_kind
  if _hidden_kind=$(_up_hidden_set_change_kind "$_name"); then
    _up_hidden_set_reason "$_name" "$_hidden_kind"
    return 0
  fi

  # A config lock whose host file is gone: msb cannot start this cage as it is.
  if _up_config_locks_gone "$_name"; then
    return 0
  fi

  # A host-tool declaration added or removed since the cage was created
  # changes the create-time route: recreate, like a changed sha. Judged on
  # presence alone, before the sha (a label-less cage reads as absent).
  if _up_host_tools_presence_differs "$_name"; then
    return 0
  fi

  local _stored _current
  _stored=$(_msb_label "$_name" "rc.cage-conf-sha" 2>/dev/null || true)
  # No stored hash: a cage created before this label existed. Converge once —
  # it lands the cage on the current config and self-heals, because the
  # recreate stamps the hash.
  [[ -z "$_stored" ]] && return 0
  _current=$(_up_cage_conf_sha "$_conf")
  [[ "$_stored" != "$_current" ]]
}


# _up_conf_image CONF — the image reference msb will boot: the cage config's
# own `image:` key (ADR-031 D2: rc passes no image argument), else $IMAGE.
_up_conf_image() {
  local _conf="$1" _img=""
  if [[ -n "$_conf" && -r "$_conf" ]]; then
    _img=$(yq -r '.image // ""' "$_conf" 2>/dev/null) || _img=""
    [[ "$_img" == "null" ]] && _img=""
  fi
  echo "${_img:-$IMAGE}"
}

# _up_read_boot_descriptor IMG [never] — print the image's /etc/rip-cage/boot.json;
# non-zero when the image cannot be read. A throwaway container, not docker in
# the runtime path (see _up_check_multiplexer_available).
#
# Two sources, first that answers wins:
#   1. docker, when its daemon answers (_docker_usable). Kept first because a
#      docker image newer than msb's copy is what _up_image_sync will load.
#   2. msb's own cached copy, when msb lists IMG (rip-cage-hzod): a one-shot
#      `msb run` that cats the file. This is the copy `msb create` boots, and
#      the only one on a host with no docker.
# Each read is bounded (RC_DOCKER_READ_TIMEOUT, RC_MSB_READ_TIMEOUT seconds),
# so a wedged daemon or VM cannot hang rc up. Empty output counts as unreadable.
_up_read_boot_descriptor() {
  local _img="$1" _out=""
  if _docker_usable; then
    # rip-cage-47gy: this read runs under --dry-run too, where a plain
    # `docker run` of an absent image would PULL it. Under --dry-run, or when
    # the caller passes "never" as $2, --pull never makes absent read as
    # "cannot read"; otherwise docker's default pull applies, inside the same
    # timeout (a pull slower than it falls through to msb, then reads as
    # unreadable).
    local -a _mux_pull=()
    [[ "${DRY_RUN:-}" == "true" || "${2:-}" == "never" ]] && _mux_pull=(--pull never)
    if _out=$(_run_with_timeout "${RC_DOCKER_READ_TIMEOUT:-120}" \
          docker run --rm ${_mux_pull[@]+"${_mux_pull[@]}"} --entrypoint sh "$_img" -c 'cat /etc/rip-cage/boot.json' 2>/dev/null) \
        && [[ -n "$_out" ]]; then
      printf '%s\n' "$_out"; return 0
    fi
  fi
  # msb's copy: never pulled (only read when msb already lists it), no network,
  # no stdin. An unnamed `msb run` removes its sandbox when the command exits.
  if _msb_image_present "$_img"; then
    if _out=$(_run_with_timeout "${RC_MSB_READ_TIMEOUT:-60}" \
          msb run --quiet --no-net --no-stdin --pull never --timeout "${RC_MSB_READ_TIMEOUT:-60}s" \
            --entrypoint cat "$_img" -- /etc/rip-cage/boot.json 2>/dev/null) \
        && [[ -n "$_out" ]]; then
      printf '%s\n' "$_out"; return 0
    fi
  fi
  return 1
}

# _up_default_multiplexer CONF
#
# rip-cage-sfo3: the multiplexer a NEW cage gets when RC_MULTIPLEXER is unset.
# Prints the sole name the image's boot descriptor declares in multiplexers[],
# or "none" when it declares zero or several (several: a stderr line names
# them, since rc will not guess which one the operator meant). An unreadable
# image also prints "none" — the create that follows reports that failure
# itself. rc names no multiplexer here: the default is whatever the
# operator composed into the image (ADR-005 D12 FIRM).
_up_default_multiplexer() {
  local _img _desc _names
  _img=$(_up_conf_image "$1")
  # --pull never: an unreadable image already means none, so this read never
  # fetches from a registry (an msb-only image would otherwise cost a pull).
  if ! _desc=$(_up_read_boot_descriptor "$_img" never) \
      || ! _names=$(jq -r '(.multiplexers // [])[].name | select(. != null and . != "")' <<<"$_desc" 2>/dev/null); then
    echo none; return 0
  fi
  local _count
  _count=$(grep -c . <<<"$_names" || true)
  if [[ "$_count" -eq 1 ]]; then
    echo "$_names"
  elif [[ "$_count" -gt 1 ]]; then
    echo "note: image '${_img}' declares several multiplexers ($(paste -sd, - <<<"$_names" | sed 's/,/, /g')); starting with none. Pick one with RC_MULTIPLEXER=<name> rc up --replace <path>." >&2
    echo none
  else
    echo none
  fi
}

# _up_check_multiplexer_available CONF
#
# rip-cage-ely4.7.2: refuse, before any msb call, when $RC_MULTIPLEXER names a
# multiplexer the image does not carry.
#
# THE REGRESSION THIS CLOSES. Until the config layer retired, an out-of-set
# multiplexer was refused at config-validate time and no cage was created.
# After, the cage was created, init ran, and the failure surfaced only at
# attach — rc built something it then could not use, and left the cage behind.
# That is the fail-loud contract (ADR-001) inverted: a cheap refusal moved
# behind an expensive side effect.
#
# WHAT IT READS. The image's own boot descriptor, /etc/rip-cage/boot.json, and
# specifically its multiplexers[] names (ADR-031 D4). This USED to read an
# `rc.multiplexers` image label that `rc build` stamped from the manifest; with
# the manifest gone, rc build hands docker a fixed argv and stamps no labels, so
# a label would have to be re-declared by hand in the operator's Dockerfile and
# would drift from the descriptor that actually decides what starts. Reading the
# descriptor keeps ONE source of truth.
#
# Reading a file out of an image means starting a throwaway container for it.
# THIS IS NOT DOCKER BACK IN THE RUNTIME PATH (ADR-029 D1): the cage itself is
# an msb microVM, created below and unaffected; this is an inspection of an
# image rc built, on a branch almost no launch takes. With no docker, the
# throwaway is a one-shot `msb run` on msb's cached copy (rip-cage-hzod; see
# _up_read_boot_descriptor for the order). The image reference comes
# from the cage config's own `image:` key, because that is what msb will boot
# (ADR-031 D2: rc passes no image argument).
#
# NO msb, BY CONSTRUCTION — the refusal happens while the cage still does not
# exist. rc names no multiplexer itself, here or anywhere: it compares the name
# it was handed against the set the image declares (ADR-005 D12 FIRM).
#
# RC_MULTIPLEXER unset or none costs nothing here: the function returns before
# reading anything. (Unset, the create path reads the descriptor once for its
# default — _up_default_multiplexer — but only when a cage is being created.)
#
# rip-cage-7njt: `CONF stored PATH NAME` checks instead the multiplexer a
# recreate of cage NAME would KEEP (its stored rc.session.multiplexer), words
# the refusal for that case, and in JSON mode exits through json_error. Every
# path that recreates a cage, and the dry run that previews it, calls this
# before any stop or remove (rip-cage-r69f.5: --replace had no such check).
_up_check_multiplexer_available() {
  local _conf="$1" _kind="${2:-}" _path="${3:-<path>}" _name="${4:-}"
  local _mux="${RC_MULTIPLEXER:-none}"
  if [[ "$_kind" == "stored" ]]; then
    _mux=$(_container_multiplexer "$_name") || _up_refuse_unreadable_state "$_name" "$_path"
  fi
  [[ -z "$_mux" || "$_mux" == "none" ]] && return 0

  local _img _desc=""
  _img=$(_up_conf_image "$_conf")
  if ! _desc=$(_up_read_boot_descriptor "$_img"); then
    # Cannot read the image, so cannot tell. Fail closed: an operator who asked
    # for a multiplexer by name gets told to build the image that would carry
    # it, rather than a cage that boots and then cannot attach.
    if [[ "$_kind" == "stored" ]]; then
      echo "Error: cage was created with multiplexer '${_mux}', but image '${_img}' could not be read to check that it still declares it." >&2
      echo "       Run: rc build   (then retry)" >&2
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage ${_name} was created with multiplexer '${_mux}', but image '${_img}' could not be read to check that it still declares it — run: rc build   (then retry)" "MULTIPLEXER_NOT_IN_IMAGE"
      return 1
    fi
    echo "Error: multiplexer '${_mux}' was requested via RC_MULTIPLEXER, but image '${_img}' could not be read to check what it carries." >&2
    echo "       Run: rc build   (then retry)" >&2
    return 1
  fi

  local _declared
  _declared=$(jq -r '[(.multiplexers // [])[].name] | join(", ")' <<<"$_desc" 2>/dev/null) || _declared=""

  if jq -e --arg n "$_mux" '(.multiplexers // []) | any(.name == $n)' <<<"$_desc" >/dev/null 2>&1; then
    return 0
  fi

  if [[ "$_kind" == "stored" ]]; then
    echo "Error: cage was created with multiplexer '${_mux}', but image '${_img}' no longer declares it — its boot descriptor declares: ${_declared:-(none)}." >&2
    echo "       Recreating the cage keeps '${_mux}', and attach would fail on the missing hook." >&2
    echo "       Recreate it with a multiplexer the image declares (or none): RC_MULTIPLEXER=<name|none> rc up --replace ${_path}" >&2
    echo "       Refusing before any stop/remove/create, so the existing cage is untouched (ADR-001 fail-loud)." >&2
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage ${_name} was created with multiplexer '${_mux}', which the image no longer declares — run: RC_MULTIPLEXER=<name|none> rc up --replace ${_path}" "MULTIPLEXER_NOT_IN_IMAGE"
    return 1
  fi
  echo "Error: multiplexer '${_mux}' was requested via RC_MULTIPLEXER, but image '${_img}' does not declare it — its boot descriptor declares: ${_declared:-(none)}." >&2
  echo "       Add a multiplexers[] entry for '${_mux}' to the descriptor fragment your Dockerfile merges (see examples/${_mux}/), then run: rc build --file <your Dockerfile>" >&2
  echo "       Refusing before any msb call, so no cage is created (ADR-001 fail-loud)." >&2
  return 1
}


# _up_warn_weak_allow_rules CONF
#
# rip-cage-p4ss.9: name each network.allow rule that gets less checking than
# "<hostname>:tcp:443". Warn, never refuse (ruled 2026-12-27): each shape has a
# real use, and default-deny holds for everything not listed. The shapes:
#   - a group (private, host, public ...) or host.microsandbox.internal
#   - an IP or CIDR: no DNS check, no request-authority check
#   - a domain suffix: every name under it, so its DNS lookups can carry data out
#   - any port but 443, or none named: no TLS interception, so no authority check
# `strict: false` is named only while a secret is bound. With none bound it is
# the line rc itself prescribes, and the config does not work without it.
_up_warn_weak_allow_rules() {
  local _conf="$1" _rule _target _rest _why _out="" _strict _nsecrets
  while IFS= read -r _rule; do
    [[ -z "$_rule" ]] && continue
    _why=""; _target=$(printf '%s' "$_rule" | tr '[:upper:]' '[:lower:]'); _rest=""
    # Split off ":<proto>[:<ports>]". An IPv6 target holds colons of its own.
    if [[ "$_target" =~ ^(.*[^:]):(tcp|udp|icmp|icmpv4|icmpv6|any)(:([0-9,-]+))?$ ]]; then
      _target="${BASH_REMATCH[1]}"; _rest="${BASH_REMATCH[2]}:${BASH_REMATCH[4]}"
    fi
    if [[ "$_target" == "*."* || "$_target" == .* || "$_target" == suffix=* ]]; then
      _why="every name under this suffix, and a DNS lookup of one can carry data out"
    elif [[ "$_target" == */* || "$_target" == *:*:* || "$_target" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
      _why="an address, so no DNS or request-host check applies"
    elif [[ "$_target" == "host.microsandbox.internal" ]]; then
      _why="reaches services on this host"
    elif [[ "$_target" == "dns" ]]; then
      # Measured, msb 0.8.5: every name resolves; a connection to one is still denied.
      _why="a DNS lookup of any name, and a lookup can carry data out. It opens no connection to that name"
    elif [[ "$_target" != *.* ]]; then
      _why="a whole group of addresses, not one host"
    fi
    if [[ "$_target" != "dns" && "$_rest" != "tcp:443" ]]; then
      _why="${_why:+${_why}; }not tcp:443, so msb does not check which host the request names"
    fi
    [[ -n "$_why" ]] && _out+="         ${_rule}: ${_why}"$'\n'
  done < <(yq -r '.network.allow // [] | .[]' "$_conf" 2>/dev/null)
  _strict=$(yq -r '.network.strict' "$_conf" 2>/dev/null) || _strict=""
  _nsecrets=$(yq -r '.secrets // {} | length' "$_conf" 2>/dev/null) || _nsecrets=0
  if [[ "$_strict" == "false" && "$_nsecrets" != "0" ]]; then
    _out+="         strict: false: msb does not check which host a request names. A secret is bound here, so the check would work; drop the line unless a host needs it"$'\n'
  fi
  [[ -z "$_out" ]] && return 0
  echo "Warning: cage config ${_conf} opens more than a plain \"<hostname>:tcp:443\" rule does:" >&2
  printf '%s' "$_out" | _rc_sanitize_stream >&2
  echo "         Keep each one only if the cage needs it (docs/reference/egress.md#rules-that-open-more-than-one-host)." >&2
}


# _up_check_network_policy CONF
#
# rip-cage-ely4.7.7: refuse, before any msb call, a cage config that does not
# declare `network.policy: none`.
#
# WHY THIS GUARD EXISTS AT ALL. Default-deny egress at the VM boundary is FIRM
# (ADR-029 D2). rc used to enforce it by generating a `--net-default deny` flag
# on every create, which meant no config could get it wrong. That flag had to
# go: measured on msb 0.6.18 (rip-cage-ely4.7.6), a CLI --net-default REPLACES
# the allow list the --conf file carries, so the very flag meant to deny
# everything-but also denied the allowed hosts. The deny now lives in the
# config's own `network.policy: none` (ADR-031 D2 -- one native config carries
# the whole network posture).
#
# Moving a FIRM property out of generated argv and into an operator-edited file
# is only safe if rc still refuses the file that omits it. Otherwise a cage
# whose config lost its `network:` block -- or set `policy: allow` -- boots with
# OPEN egress and nothing says so. That is the one failure this cannot have, so
# the check is fail-CLOSED: anything that is not literally `none` is refused,
# including an unreadable or unparseable config (yq failing yields an empty
# value, which is not `none`).
#
# NO OPT-OUT, by construction -- no flag, no env var. A cage that needs another
# host adds it to the config's `network.allow` list; it never turns the policy
# off (the deny->fix->reload loop, ADR-029 D4).
_up_check_network_policy() {
  local _conf="$1"
  local _policy=""
  if [[ -n "$_conf" && -r "$_conf" ]]; then
    _policy=$(yq -r '.network.policy // ""' "$_conf" 2>/dev/null) || _policy=""
    [[ "$_policy" == "null" ]] && _policy=""
  fi
  if [[ "$_policy" == "none" ]]; then
    # rip-cage-q146: msb 0.7.3 flipped network.strict's default to true.
    # Strict mode checks a hostname-allowed HTTPS request's real authority,
    # which needs TLS interception; msb intercepts while a secret is bound.
    # Measured on 0.7.3: the template (a secret bound) works under strict, and
    # the same config with no secrets loses every allowed HTTPS host at the
    # handshake. Warn on that shape only, naming the line; msb 0.6.18+
    # accepts the key.
    local _strict _nsecrets
    _strict=$(yq -r '.network.strict' "$_conf" 2>/dev/null) || _strict=""
    _nsecrets=$(yq -r '.secrets // {} | length' "$_conf" 2>/dev/null) || _nsecrets=""
    if [[ ( "$_strict" == "null" || -z "$_strict" ) && "$_nsecrets" == "0" ]]; then
      echo "Warning: cage config ${_conf} binds no secret and does not set network.strict. msb 0.7.3+ defaults strict to true, which then refuses HTTPS to every hostname in network.allow at the TLS handshake. Add this line under network: strict: false (opts out of msb's request-authority check)" >&2
    fi
    _up_warn_weak_allow_rules "$_conf"
    return 0
  fi

  local _seen="(absent)"
  [[ -n "$_policy" ]] && _seen="'${_policy}'"
  echo "Error: the cage config ${_conf} does not set network.policy to 'none' — it reads ${_seen}." >&2
  echo "       'policy: none' is microsandbox's default-DENY: nothing leaves the cage except the hosts listed under network.allow. Default-deny egress at the VM boundary is not optional (ADR-029 D2)." >&2
  echo "       Fix — add to ${_conf}:" >&2
  echo "           network:" >&2
  echo "             policy: none" >&2
  echo "             allow:" >&2
  echo "               - \"api.anthropic.com:tcp:443\"" >&2
  echo "       (see share/rip-cage/cage.yaml.template for the full floor list). There is no opt-out flag." >&2
  echo "       Refusing before any msb call, so no cage is created (ADR-001 fail-loud)." >&2
  return 1
}


# _up_check_conf_secrets CONF
#
# Refuse before any msb call unless every secret CONF declares is resolvable:
# exported in the host shell, or a valid file under the secrets dir
# (_auth_check_conf_secrets, cli/auth.sh -- the ONE check `rc auth` and
# `rc doctor` share, so they never disagree about what "valid" means). rc
# names no secret itself (ADR-031 D3).
#
# Runs under --dry-run too, deliberately: this is a host-side file stat on
# bytes rc already owns, not a side effect, so skipping it would make the
# preview lie about a launch that is about to fail loud.
#
# A config with no `secrets:` block is unaffected.
_up_check_conf_secrets() {
  local _conf="$1" _rc=0
  [[ -n "$_conf" && -r "$_conf" ]] || return 0
  _auth_check_conf_secrets "$_conf" || _rc=$?
  [[ $_rc -eq 0 ]] && return 0
  # 2 = the config's YAML does not parse, 3 = yq is missing: both fail closed,
  # because the gate cannot tell whether a declared secret is available.

  echo "Error: cage config ${_conf} declares a secret that is not available." >&2
  if [[ $_rc -eq 2 || $_rc -eq 3 ]]; then
    _auth_conf_unreadable_message "$_conf" "$_rc" | sed 's/^/       /' >&2
  else
    _auth_secret_fail_message "$_AUTH_BAD_NAME" "$_AUTH_SECRET_REASON" | sed 's/^/       /' >&2
  fi
  echo "       Refusing before any msb call, so no cage is created (ADR-001 fail-loud)." >&2
  return 1
}


# _up_state_decls_load IMG
#
# rip-cage-n7kw.16.3, the persistent agent-state seam. A recipe declares, in
# its boot-descriptor fragment, the guest dirs where its tool keeps state that
# must outlive a cage recreate: tools[].state, a list of absolute guest paths
# (a recipe lists its tool's session dirs there). rc
# names no tool here: it reads whatever the image declares (ADR-005 D12).
#
# Sets _UP_STATE_DECLS to one "TOOL<TAB>DIR" line per declared dir and returns
# 0, or returns 1 when the image's descriptor cannot be read (image absent,
# docker and msb both unable to read it) — "unknown", which every caller keeps
# distinct from "declares nothing". A successful read is cached per image for
# the rest of this rc run, so one rc up costs one descriptor read.
_UP_STATE_DECLS=""
_UP_STATE_DECLS_KNOWN=0
_UP_STATE_DECLS_IMG=""
_UP_STATE_UNDECLARED=""
_up_state_decls_load() {
  local _img="$1" _desc
  if [[ "$_UP_STATE_DECLS_KNOWN" == 1 && "$_UP_STATE_DECLS_IMG" == "$_img" ]]; then
    return 0
  fi
  _desc=$(_up_read_boot_descriptor "$_img" never) || return 1
  _UP_STATE_DECLS=$(_rc_state_decls "$_desc") || { _UP_STATE_DECLS=""; return 1; }
  _UP_STATE_UNDECLARED=""
  _rc_state_undeclared "$_desc" && _UP_STATE_UNDECLARED=1
  _UP_STATE_DECLS_KNOWN=1
  _UP_STATE_DECLS_IMG="$_img"
  return 0
}

# _up_state_undeclared_msg IMG -- the generic "cannot check" sentence for an
# image whose descriptor lists tools but no state (_rc_state_undeclared).
_up_state_undeclared_msg() {
  echo "cannot check whether agent state persists across a recreate: image '${1}' lists tools in its boot descriptor but none declares where it keeps state (tools[].state), so it was likely built before rc read those declarations, and its boot steps may keep an agent's conversation transcripts on the cage's ephemeral overlay. Run 'rc build' (and rebuild any image you build FROM rip-cage) before the next create or 'rc up --replace'. A tool that keeps no state can declare \"state\": [] in its boot fragment to silence this."
}

# _up_image_local IMG -- 0 when docker or msb holds IMG locally (no pull).
_up_image_local() {
  { _docker_usable && docker image inspect "$1" >/dev/null 2>&1; } || _msb_image_present "$1"
}

# _up_state_row_declared GUEST -- 0 when a config row's guest path is at or
# under a declared state dir (the rows pre-create may make, and the ones the
# absent-source check exempts).
_up_state_row_declared() {
  local _g="${1%/}" _t _d
  while IFS=$'\t' read -r _t _d; do
    [[ -n "$_d" ]] || continue
    [[ "$_g" == "$_d" || "$_g" == "$_d"/* ]] && return 0
  done <<<"${_UP_STATE_DECLS:-}"
  return 1
}

# _up_precreate_state_sources CONF ROWS
#
# Before msb create, for every config bind row that touches a declared state
# dir: a row AT or BELOW the dir gets its host source created (a bind source
# must exist, and a fresh project has no transcript dir yet); a row ABOVE it
# (a whole-home row) gets the declared dir created inside its source, so the
# tool finds its dir on the host from first boot (rip-cage-1ujn: a dir created
# later lands on the overlay). Rows that touch no declared dir are never
# created for the operator. Idempotent; creates nothing when the image
# declares nothing.
#
# Guards (rip-cage-glef, generalised): a source holding `..` is skipped; a
# target that is itself a symlink, or has a symlink at a component it walks
# (below the declared dir's host counterpart, or below an above-row's source),
# is skipped with a warning — mkdir -p would create through a planted link. A source that
# another cage config in the projects dir also mounts is named in a warning:
# the two cages' state would mix. Neither refuses; the cage still boots (the
# absent-source check names a source still missing).
_up_precreate_state_sources() {
  local _conf="$1" _rows="$2" _h _g _m _t _d _target _root _rel _cdir _oc _oh _og _om _made
  [[ -n "${_UP_STATE_DECLS:-}" ]] || return 0
  _cdir="${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/projects"
  while IFS=$'\t' read -r _h _g _m; do
    [[ "$_h" == /* && -n "$_g" ]] || continue
    [[ "$_h" == *..* ]] && continue
    _h="${_h%/}" _g="${_g%/}" _made=""
    while IFS=$'\t' read -r _t _d; do
      [[ -n "$_d" ]] || continue
      if [[ "$_g" == "$_d" ]]; then
        _target="$_h" _root="" _rel=""
      elif [[ "$_g" == "$_d"/* ]]; then
        # Below the declared dir: the components under its host counterpart
        # are the ones to walk (the counterpart itself is the operator's).
        _rel="${_g#"$_d"/}" _target="$_h"
        if [[ "$_h" == */"$_rel" ]]; then _root="${_h%/"$_rel"}"; else _root="" _rel=""; fi
      elif [[ "$_d" == "$_g"/* ]]; then
        # Above the declared dir (a whole-home row): create the declared dir
        # inside the row's source, so the tool's dir is on the host from boot.
        _rel="${_d#"$_g"/}" _target="${_h}/${_rel}" _root="$_h"
      else
        continue
      fi
      _up_precreate_one "$_conf" "$_target" "$_root" "$_rel" && _made=1
    done <<<"$_UP_STATE_DECLS"
    [[ -n "$_made" && -d "$_cdir" ]] || continue
    for _oc in "$_cdir"/*.yaml; do
      [[ -f "$_oc" && "$_oc" != *.tools.yaml && ! "$_oc" -ef "$_conf" ]] || continue
      while IFS=$'\t' read -r _oh _og _om; do
        _oh="${_oh%/}"
        if [[ "$_oh" == "$_h" ]] || { [[ -e "$_oh" ]] && [[ "$_oh" -ef "$_h" ]]; }; then
          echo "Warning: cage config ${_conf} and ${_oc} both mount the state dir ${_h}; the two cages' state will mix. Give each cage its own source dir (the shipped template's per-cage line shows the shape, ADR-027 D5)." >&2
          break
        fi
      done < <(_protected_paths_conf_bind_mounts "$_oc" 2>/dev/null)
    done
  done <<<"$_rows"
}

# _up_precreate_one CONF TARGET ROOT REL -- mkdir -p TARGET unless it, or a
# component of REL walked below ROOT, is a symlink (warned, returns 1). An
# empty ROOT walks nothing. Returns 0 when TARGET exists afterwards. In a
# dry run (_UP_DRY_RUN_NO_SIDE_EFFECTS) an absent TARGET is named, not made.
_up_precreate_one() {
  local _conf="$1" _target="$2" _root="$3" _rel="$4" _walk _seg
  if [[ -L "$_target" ]]; then
    echo "Warning: cage config ${_conf} names ${_target}, but it is a symlink; rc will not create anything through it. Replace the link with a real directory, or point the mount at the link's target directory." >&2
    return 1
  fi
  if [[ -n "$_root" ]]; then
    _walk="$_root"
    while [[ -n "$_rel" ]]; do
      _seg="${_rel%%/*}"
      [[ "$_rel" == */* ]] && _rel="${_rel#*/}" || _rel=""
      _walk="${_walk}/${_seg}"
      if [[ -L "$_walk" ]]; then
        echo "Warning: cage config ${_conf} names ${_target}, but ${_walk} is a symlink; rc will not create anything through it. Replace the link with a real directory, or point the mount at the link's target directory." >&2
        return 1
      fi
    done
  fi
  if [[ ! -e "$_target" ]]; then
    if [[ -n "${_UP_DRY_RUN_NO_SIDE_EFFECTS:-}" ]]; then
      echo "Would create host directory ${_target} (agent state)"
      return 0
    fi
    mkdir -p -- "$_target"
  fi
  [[ -d "$_target" ]]
}

# _up_warn_unpersisted_state CONF ROWS
#
# On the create path (and its --dry-run preview), before msb create: one
# warning per declared state dir the config persists from no host bind (equal, ancestor or below, _rc_state_dir_persisted). Such a
# cage boots, but a cold recreate (every allowlist edit is one) loses that
# state. Warns, never refuses. Unknown declarations (image unreadable): silent.
_up_warn_unpersisted_state() {
  local _conf="$1" _rows="$2" _guests _t _d
  if [[ -n "${_UP_STATE_UNDECLARED:-}" ]]; then
    echo "Warning: $(_up_state_undeclared_msg "${_UP_STATE_DECLS_IMG:-$(_up_conf_image "$_conf")}")" >&2
    return 0
  fi
  [[ -n "${_UP_STATE_DECLS:-}" ]] || return 0
  _guests=$(cut -f2 <<<"$_rows")
  while IFS=$'\t' read -r _t _d; do
    [[ -n "$_d" ]] || continue
    echo "Warning: the image declares that ${_t} keeps state at ${_d}, but cage config ${_conf} mounts nothing there from the host, so a cold recreate loses it. Add a mount row for it (the shipped template carries the default image's lines; the cage-config skill writes them)." >&2
  done < <(_rc_state_unpersisted "$_UP_STATE_DECLS" "$_guests")
  return 0
}

# _up_lexical_normpath PATH -- collapse `.`, `..` and `//` in an absolute path
# with no filesystem access (the guest path a link resolves to exists only in
# the guest, and `realpath -m` is absent on BSD).
_up_lexical_normpath() {
  local -a _parts=() _out=()
  local _seg
  IFS=/ read -ra _parts <<<"$1"
  for _seg in "${_parts[@]+"${_parts[@]}"}"; do
    case "$_seg" in
      ''|.) ;;
      ..) [[ ${#_out[@]} -gt 0 ]] && _out=("${_out[@]:0:${#_out[@]}-1}") ;;
      *) _out+=("$_seg") ;;
    esac
  done
  if [[ ${#_out[@]} -gt 0 ]]; then printf '/%s' "${_out[@]}"; else printf '/'; fi
}

# _up_projection_rows_load -- print the list rc reads, one TAB-separated entry
# per line with `~/` expanded against $HOME: `offer NAME KIND PATH`,
# `never PATH REASON` or `narrow PATH`. The grammar is in the shipped file's
# header. A missing, unreadable or malformed list is an error naming the file
# and the line (fail closed: a line rc cannot read is never skipped). A list
# with no entries is valid and prints nothing.
_up_projection_rows_load() {
  local _f _line _n=0 _verb _a _b _c _d _x _rest _bad="" _tbl="" _p
  _f=$(_up_projection_rows_resolve) || return 1
  if [[ ! -r "$_f" || -d "$_f" ]]; then
    echo "Error: the projection-rows list ${_f} is not a readable file. Refusing to launch: fix its permissions, or point \$RC_PROJECTION_ROWS at a readable copy." >&2
    return 1
  fi
  while IFS= read -r _line || [[ -n "$_line" ]]; do
    _n=$((_n + 1))
    if [[ "$_line" == *$'\r'* ]]; then _bad+="  line ${_n}: carries a carriage return (CRLF line ending?); save the list with LF endings"$'\n'; continue; fi
    # '#' starts a comment only at line start or after whitespace, so a path may hold one
    [[ "$_line" == \#* ]] && _line=""
    _line="${_line%%[[:space:]]#*}"
    read -r _verb _a _b _c _d <<<"$_line"
    [[ -n "$_verb" ]] || continue
    case "$_verb" in
      offer)
        if [[ -z "$_c" || -n "$_d" ]]; then _bad+="  line ${_n}: 'offer' takes NAME KIND PATH"$'\n'; continue; fi
        [[ "$_a" =~ ^[A-Za-z0-9._-]+$ && "$_a" != . && "$_a" != .. ]] \
          || { _bad+="  line ${_n}: NAME '${_a}' may hold only letters, digits, '.', '_' and '-'"$'\n'; continue; }
        case "$_b" in dir|file|any) ;; *) _bad+="  line ${_n}: KIND '${_b}' is not dir, file or any"$'\n'; continue ;; esac
        _p="$_c" ;;
      never)
        if [[ -z "$_b" ]]; then _bad+="  line ${_n}: 'never' takes PATH REASON"$'\n'; continue; fi
        _p="$_a"
        read -r _x _x _rest <<<"$_line" ;;
      narrow)
        if [[ -z "$_a" || -n "$_b" ]]; then _bad+="  line ${_n}: 'narrow' takes one PATH"$'\n'; continue; fi
        _p="$_a" ;;
      *) _bad+="  line ${_n}: '${_verb}' is not offer, never or narrow"$'\n'; continue ;;
    esac
    case "$_p" in
      \~/?*) _p="${HOME}/${_p#\~/}" ;;
      /?*) ;;
      *) _bad+="  line ${_n}: PATH '${_p}' is neither ~/... nor absolute"$'\n'; continue ;;
    esac
    case "/${_p}/" in
      */../*) _bad+="  line ${_n}: PATH '${_p}' holds a '..' segment; write the path without it"$'\n'; continue ;;
    esac
    _p="${_p%/}"
    case "$_verb" in
      offer) _tbl+="offer"$'\t'"${_a}"$'\t'"${_b}"$'\t'"${_p}"$'\n' ;;
      never) _tbl+="never"$'\t'"${_p}"$'\t'"${_rest}"$'\n' ;;
      narrow) _tbl+="narrow"$'\t'"${_p}"$'\n' ;;
    esac
  done <"$_f"
  if [[ -n "$_bad" ]]; then
    { echo "Error: the projection-rows list ${_f} has malformed line(s). Refusing to launch before any msb call: a line rc cannot read would be silently dropped. The grammar is in the shipped copy's header (share/rip-cage/projection-rows):"; printf '%s' "$_bad"; } >&2
    return 1
  fi
  printf '%s' "$_tbl"
}

# _up_projection_table -- the loaded list: _UP_PROJECTION_ROWS when rc up has
# loaded it (the refusal point, cmd_up), else a fresh load (a direct caller).
# A failed fresh load returns non-zero (a caller must not read it as an empty
# list: the never/narrow predicates would fail open).
_up_projection_table() {
  local _t
  # $(...) strips the last newline of the stored copy; put it back so a reader
  # sees the final entry.
  if [[ -n "${_UP_PROJECTION_ROWS+x}" ]]; then
    [[ -z "$_UP_PROJECTION_ROWS" ]] || printf '%s\n' "$_UP_PROJECTION_ROWS"
  else
    _t=$(_up_projection_rows_load) || return 1
    [[ -z "$_t" ]] || printf '%s\n' "$_t"
  fi
}

# _up_projection_pieces -- one TAB-separated line per offered piece: NAME,
# KIND (dir, file, any), HOST PATH, read from the projection-rows list. rc
# adds none of these to the create argv (rip-cage-1spv); it only reads the
# list to tell the operator which config rows a host has a source for.
_up_projection_pieces() {
  local _v _a _b _c _tbl
  _tbl=$(_up_projection_table) || return 1
  while IFS=$'\t' read -r _v _a _b _c; do
    [[ "$_v" == offer ]] && printf '%s\t%s\t%s\n' "$_a" "$_b" "$_c"
  done <<<"$_tbl"
  return 0
}

# _up_guest_path_reaches ROWS GUEST_PATH TARGET -- 0 when some config bind row
# (ROWS: _protected_paths_conf_bind_mounts output) mounts, at GUEST_PATH, a
# host path that resolves to TARGET. A row reaches the paths at or under its
# guest side, mapped back onto its host side.
_up_guest_path_reaches() {
  local _rows="$1" _gpath="$2" _target="$3" _h _g _m _sub _real
  while IFS=$'\t' read -r _h _g _m; do
    [[ -n "$_h" ]] || continue
    _g="${_g%/}"
    if [[ "$_gpath" == "$_g" ]]; then _sub=""
    elif [[ "$_gpath" == "$_g"/* ]]; then _sub="${_gpath#"$_g"}"
    else continue; fi
    _real=$(realpath "${_h}${_sub}" 2>/dev/null) || continue
    [[ "$_real" == "$_target" ]] && return 0
  done <<<"$_rows"
  return 1
}

# _up_check_mount_sources CONF ROWS [NAME PATH]
#
# rip-cage-1spv: REFUSES (return 1, before anything is created or started) a
# config whose bind row names a host source that does not exist. msb fails
# that boot anyway, naming only a mount hash, so the refusal costs nothing and
# names the row. Since rc stopped projecting the host's skills and friends
# itself, a row for a piece the host no longer has is the common way to hit
# it. Exempt: a row at or under a state dir the image declares
# (tools[].state), whose source _up_precreate_state_sources creates before
# msb create, and a source with no leading `/` (an msb named volume).
#
# rip-cage-n7kw.16.3: the descriptor is read only when some source is absent.
# When the image is not local yet (a first rc up builds or pulls it AFTER this
# preflight), rc cannot tell a state row from any other, so an absent source
# is not refused here:
# _UP_MOUNT_SOURCES_DEFERRED is set and _up_create_cage re-runs this check
# after the image is provisioned and the state sources are created.
#
# QA fold-in R3: msb validates sources only at boot, so when NAME is a RUNNING
# cage of this PATH and rc up is not recreating it (--replace), the row only
# WARNS: attaching starts no VM, and refusing would block a legitimate attach
# over a source that was deleted after the cage booted.
_up_check_mount_sources() {
  local _conf="$1" _rows="$2" _cname="${3:-}" _cpath="${4:-}" _h _g _m _bad="" _n=0 _img _absent=""
  while IFS=$'\t' read -r _h _g _m; do
    [[ "$_h" == /* && ! -e "$_h" ]] && _absent=1 && break
  done <<<"$_rows"
  [[ -n "$_absent" ]] || return 0
  # Some source is absent: only now is the image's state declaration worth a
  # read (one throwaway container). Unreadable with the image present locally
  # is fail-closed (nothing exempt); unreadable because the image is not built
  # or pulled yet defers the refusal to after provisioning (see below).
  _img=$(_up_conf_image "$_conf")
  if [[ "${_UP_STATE_DECLS_KNOWN:-0}" != 1 ]] && ! _up_state_decls_load "$_img" \
      && _up_image_local "$_img"; then
    _UP_STATE_DECLS_KNOWN=1 _UP_STATE_DECLS="" _UP_STATE_UNDECLARED="" _UP_STATE_DECLS_IMG="$_img"
  fi
  while IFS=$'\t' read -r _h _g _m; do
    [[ "$_h" == /* ]] || continue
    [[ -e "$_h" ]] && continue
    # A row at or under a declared state dir: pre-create makes its source
    # before msb create (rip-cage-n7kw.16.3), unless it holds `..`.
    [[ "$_h" != *..* ]] && _up_state_row_declared "$_g" && continue
    _n=$((_n + 1))
    _bad+="  ${_h}  (row \"${_h}:${_g}$([[ "$_m" == ro ]] && echo ":ro")\")"$'\n'
  done <<<"$_rows"
  [[ "$_n" -eq 0 ]] && return 0
  if [[ "${_UP_STATE_DECLS_KNOWN:-0}" != 1 && -z "${_UP_MOUNT_SOURCES_FINAL:-}" ]]; then
    _UP_MOUNT_SOURCES_DEFERRED=1
    if [[ "${DRY_RUN:-}" == "true" ]]; then
      {
        echo "Note: cage config ${_conf} has ${_n} mount row(s) whose host source does not exist, and the image's boot descriptor could not be read yet to tell which are agent state rc creates. The real rc up refuses any still absent after it provisions the image:"
        printf '%s' "$_bad"
      } >&2
    fi
    return 0
  fi
  if [[ -n "$_cname" && "${_UP_MSB_REPLACE:-false}" != "true" ]] \
     && [[ "$(_msb_sandbox_state "$_cname" 2>/dev/null)" == "running" ]] \
     && [[ "$(_msb_label "$_cname" rc.source.path 2>/dev/null)" == "$_cpath" ]]; then
    {
      echo "Warning: cage config ${_conf} has ${_n} mount row(s) whose host source does not exist (rip-cage-1spv). This cage is running and rc up only attaches, so it carries on, but msb will fail the next boot of it (a stop and start, or --replace) naming only a mount hash:"
      printf '%s' "$_bad"
      echo "Delete the row (that piece is then off), or restore the source."
    } >&2
    return 0
  fi
  {
    echo "Error: cage config ${_conf} has ${_n} mount row(s) whose host source does not exist, so msb would fail the boot naming only a mount hash (rip-cage-1spv):"
    printf '%s' "$_bad"
    echo "Delete the row (that piece is then off), or restore the source. Refusing before the cage is created or started."
    if [[ -z "${_UP_STATE_DECLS:-}" ]]; then echo "The image declares no agent state dirs (boot descriptor tools[].state), so rc created none of these. If one is agent state, the image may predate those declarations (rip-cage-n7kw.16.3): run 'rc build'."; fi
  } >&2
  _UP_ABSENT_SOURCES_SUMMARY=$(printf '%s' "$_bad" | sed -e 's/^  //' | paste -sd';' -)
  return 1
}

# _up_warn_missing_projection_rows CONF ROWS
#
# rip-cage-1spv: rc no longer projects the host's skills, commands, agents,
# context files and other agent text pieces; a config row at the piece's
# /home/agent/.rc-context/<name> path does. A config written before that has
# no such rows, so its cage silently loses the pieces. WARNS (never refuses:
# the cage still boots, and a deleted row is the off switch) once, naming
# every piece the host has a source for and the config does not mention,
# with the exact line to add. A COMMENTED row counts as mentioned: it is the
# operator's visible "off on purpose".
#
# A piece that is itself a symlink (a dotfiles-managed skills dir, say)
# needs its row written at the RESOLVED path: msb
# does not follow a host symlink in a mount source. A row that sources the
# symlink itself is named with the line that replaces it.
#
# QA fold-in: a piece whose resolved source rc up would refuse (inside the
# secrets dir, a protected path, ...) is named, never suggested. When
# every piece the host has is mentioned only as a COMMENTED row (a pristine
# template, the skill not run) one note says the cage will have none of them.
_up_warn_missing_projection_rows() {
  local _conf="$1" _rows="${2:-}" _name _kind _host _real _guest _lines="" _names="" _fix="" _h _g _m
  local _held="" _live=0 _commented=0 _missing=0 _is_live _cnames="" _table
  [[ -n "$_conf" && -r "$_conf" ]] || return 0
  _table=$(_up_projection_pieces) || return 0
  while IFS=$'\t' read -r _name _kind _host; do
    case "$_kind" in
      dir) [[ -d "$_host" ]] || continue ;;
      file) [[ -f "$_host" ]] || continue ;;
      *) [[ -e "$_host" ]] || continue ;;
    esac
    _guest="/home/agent/.rc-context/${_name}"
    _real=$(realpath "$_host" 2>/dev/null) || continue
    if grep -Eq -- "${_guest//./\\.}([^A-Za-z0-9_.-]|\$)" "$_conf" 2>/dev/null; then
      _is_live=0
      while IFS=$'\t' read -r _h _g _m; do
        [[ "${_g%/}" == "$_guest" ]] && _is_live=1
      done <<<"$_rows"
      if [[ "$_is_live" -eq 1 ]]; then _live=$((_live + 1)); else _commented=$((_commented + 1)); _cnames+="${_cnames:+, }${_name}"; fi
      if [[ -L "$_host" ]]; then
        while IFS=$'\t' read -r _h _g _m; do
          [[ "${_g%/}" == "$_guest" && "${_h%/}" == "${_host%/}" ]] \
            && _fix+="  - \"${_real}:${_guest}:ro\"  # replaces the row sourcing the symlink ${_host}"$'\n'
        done <<<"$_rows"
      fi
      continue
    fi
    _missing=$((_missing + 1))
    if ! _up_row_suggestable "$_real" "$_guest"; then
      _held+="  ${_name}: ${_real} is not offered: ${_UP_ROW_WHY}"$'\n'
      continue
    fi
    _lines+="  - \"${_real}:${_guest}:ro\""$'\n'
    _names+="${_names:+, }${_name}"
  done <<<"$_table"
  if [[ -n "$_fix" ]]; then
    {
      echo "Warning: cage config ${_conf} has a projection row whose host source is a symlink, and msb does not follow a host symlink in a mount source (the boot fails). Write the row at the resolved path (rip-cage-1spv):"
      printf '%s' "$_fix"
    } >&2
  fi
  if [[ -n "$_held" ]]; then
    { echo "Warning: cage config ${_conf}: host piece(s) with no row, held back:"; printf '%s' "$_held"; } >&2
  fi
  if [[ "$_missing" -eq 0 && "$_live" -eq 0 && "$_commented" -gt 0 ]]; then
    echo "Note: cage config ${_conf} has every agent-setup row commented, so this cage will have no ${_cnames} (rip-cage-1spv; the pieces come from the projection-rows list). Run the cage-config skill's \"Your agent setup\" steps to uncomment the rows your HOME has a source for, or leave it so on purpose." >&2
  fi
  [[ -n "$_lines" ]] || return 0
  {
    echo "Warning: cage config ${_conf} declares no row for: ${_names}. rc no longer adds these host pieces itself (rip-cage-1spv); a config row does, so this cage will NOT have them. Add these lines to its mounts: (the shipped template carries them commented, and the cage-config skill fills them), or leave a commented row to record that the piece is off on purpose. A running cage keeps its mounts until 'rc up --replace <project>':"
    printf '%s' "$_lines"
  } >&2
  return 0
}

# _up_in_or_under PATH DIR -- 0 when PATH is DIR or lies inside it.
_up_in_or_under() { [[ "$1" == "$2" || "$1" == "$2"/* ]]; }

# _up_hidden_repo_src HOST -- print the host dir of the hidden repo (a `hide`
# row of _UP_REPO_CLASS) that HOST is, or lies inside; non-zero when none.
# Compared on HOST, not on a guest path: a source inside a hidden repo hands
# the guest the repo's contents at whatever guest path the row names.
_up_hidden_repo_src() {
  local _src="$1" _real _k _h _hg
  _real=$(realpath "$_src" 2>/dev/null) || _real="$_src"
  while IFS=$'\t' read -r _k _h _hg; do
    [[ "$_k" == hide && -n "$_h" ]] || continue
    if _up_in_or_under "$_real" "${_h%/}" || _up_in_or_under "$_src" "${_h%/}"; then
      printf '%s\n' "$_h"
      return 0
    fi
  done <<< "${_UP_REPO_CLASS:-}"
  return 1
}

# _up_home_forms -- print HOME as written and, when different, resolved.
_up_home_forms() {
  local _hr
  printf '%s\n' "$HOME"
  _hr=$(cd "$HOME" 2>/dev/null && pwd -P) || return 0
  [[ "$_hr" == "$HOME" ]] || printf '%s\n' "$_hr"
}

# _up_agent_state_forbidden HOST -- 0 (reason in _UP_ROW_WHY) when HOST is or
# lies inside a `never` path of the projection-rows list (ADR-027 D5: the
# shipped list names the agent stores and credentials no row is offered for).
# HOST as written and resolved are both compared, against the listed path with
# HOME as written and resolved. A list that cannot load answers 0 (fail closed).
_up_agent_state_forbidden() {
  local _src="$1" _real _v _p _why _hf _pf _tbl
  _tbl=$(_up_projection_table) || { _UP_ROW_WHY="the projection-rows list could not be loaded"; return 0; }
  _real=$(realpath "$_src" 2>/dev/null) || _real="$_src"
  while IFS=$'\t' read -r _v _p _why; do
    [[ "$_v" == never ]] || continue
    while IFS= read -r _hf; do
      _pf="$_p"
      [[ "$_p" == "${HOME}/"* ]] && _pf="${_hf}/${_p#"${HOME}"/}"
      if _up_in_or_under "$_real" "$_pf" || _up_in_or_under "$_src" "$_pf"; then
        _UP_ROW_WHY="the target is inside ${_p}, which the projection-rows list never offers: ${_why}"
        return 0
      fi
    done < <(_up_home_forms)
  done <<<"$_tbl"
  return 1
}

# _up_row_suggestable HOST GUEST -- 0 when a config row mounting HOST at GUEST
# would pass rc's checks at the next launch: HOST has no ':', backslash, tab,
# newline or CR (a mount row cannot carry them; the config check fails
# closed), is not a protected path (ADR-023), is not, inside, or containing the
# secrets dir (ADR-031 D5(a)), not an authority dir (ADR-032 D2), not
# inside a `never` path of the projection-rows list, not inside a hidden repo,
# and GUEST not at or inside a hidden repo (ADR-002 D11). The printed
# suggestion must be a line rc up accepts. On 1 the reason is in _UP_ROW_WHY.
_up_row_suggestable() {
  local _hd
  _UP_ROW_WHY=""
  case "$1$2" in
    *:*|*\\*|*$'\t'*|*$'\n'*|*$'\r'*)
      _UP_ROW_WHY="its path holds a ':', backslash, tab or newline, which a mount row cannot carry, so the target is unmountable: rename or move it"
      return 1 ;;
  esac
  if _hd=$(_up_hidden_repo_at "$2") || _hd=$(_up_hidden_repo_src "$1"); then
    _UP_ROW_WHY="the target is inside the hidden repo ${_hd}: mount that repo by its own ro line, then rerun"
    return 1
  fi
  if _protected_paths_path_match "$1" >/dev/null 2>&1; then
    _UP_ROW_WHY="a protected path (the protected-paths list)"; return 1
  fi
  if _mount_src_exposes_secrets_dir "$1"; then
    _UP_ROW_WHY="the secrets dir, inside it or containing it (ADR-031 D5a)"; return 1
  fi
  if _mount_src_overlaps_authority_dir "$1" "${_UP_CONF_DIR:-}"; then
    _UP_ROW_WHY="an rc authority directory (ADR-032 D2)"; return 1
  fi
  _up_agent_state_forbidden "$1" && return 1
  return 0
}

# _up_row_narrow_p PARENT_HOST PARENT_GUEST -- 0 when a row mounting the
# link target's PARENT would expose more than the piece, so the row narrows to
# the target itself: the parent is HOME or an ancestor of it, a direct child of
# HOME (~/code), inside or equal ~/.config, $XDG_CONFIG_HOME or a `narrow`
# path of the projection-rows list (the agent-state dirs), or the guest side
# is .rc-context or an ancestor of it (a row there would hide the staging dir).
# A list that cannot load answers 0 (fail closed: narrower is the safe side).
_up_row_narrow_p() {
  local _tp="$1" _rp="$2" _hf _xdg _v _p _tbl
  _tbl=$(_up_projection_table) || return 0
  [[ "/home/agent/.rc-context/" == "${_rp}/"* ]] && return 0
  _xdg="${XDG_CONFIG_HOME:-}"
  while IFS= read -r _hf; do
    [[ "${_hf}/" == "${_tp}/"* ]] && return 0
    [[ "$(dirname "$_tp")" == "$_hf" ]] && return 0
    _up_in_or_under "$_tp" "${_hf}/.config" && return 0
    while IFS=$'\t' read -r _v _p; do
      [[ "$_v" == narrow ]] || continue
      [[ "$_p" == "${HOME}/"* ]] && _p="${_hf}/${_p#"${HOME}"/}"
      _up_in_or_under "$_tp" "$_p" && return 0
    done <<<"$_tbl"
  done < <(_up_home_forms)
  [[ -n "$_xdg" ]] && _up_in_or_under "$_tp" "${_xdg%/}" && return 0
  return 1
}

# _up_symlink_row TARGET GUEST -- the row (_UP_ROW, "host:guest") that makes a
# link whose resolved target is TARGET and guest-resolved path GUEST work in
# the cage: the target's parent at the guest parent, narrowed to the target
# itself when the parent would expose more than the piece
# (_up_row_narrow_p) or is not suggestable. Return 1, reason in _UP_ROW_WHY,
# when no row is offered.
_up_symlink_row() {
  local _t="$1" _r="$2" _tp _rp
  _UP_ROW=""
  _tp=$(dirname "$_t"); _rp=$(dirname "$_r")
  if ! _up_row_narrow_p "$_tp" "$_rp" && _up_row_suggestable "$_tp" "$_rp"; then
    _UP_ROW="${_tp}:${_rp}"; return 0
  fi
  if _up_row_suggestable "$_t" "$_r"; then _UP_ROW="${_t}:${_r}"; return 0; fi
  return 1
}

# _up_warn_uncovered_symlinks CONF ROWS
#
# rip-cage-1spv: init and the recipe hooks link each staged dir (every piece
# of the projection-rows list whose config row sources a directory) into
# place, so a symlink INSIDE the host dir resolves in the guest, not on the
# host: an absolute link needs its
# target mounted at the same path, a relative one at the path the guest
# resolves it to (lexically, against /home/agent/.rc-context/<dir>). rc used to
# compute those parent mounts; it computes none now. This WARNS (never
# refuses: the cage boots, only that link is broken) for each link no config
# row reaches, with the exact row to add (_up_symlink_row). A link to a link
# (chain) is named unsupported: the guest cannot follow its second hop.
#
# rip-cage-n0ey: output-styles is an opt-in taste row (ADR-027 D5), not a
# projection-rows piece, yet a recipe links it into place the same
# way. It is scanned too, but only when the config carries its row: the scan
# keys on rows, so a config without one gets no warning for it.
_up_warn_uncovered_symlinks() {
  local _conf="$1" _rows="$2" _d _x _gdir _h _g _m _e _val _t _r _row _note _hr _first _hd _pieces
  local _lines="" _broken="" _seen=$'\n' _n=0
  _hr=$(cd "$HOME" 2>/dev/null && pwd -P) || _hr="$HOME"
  _pieces=$(_up_projection_pieces)
  [[ $'\n'"$_pieces" == *$'\n'"output-styles"$'\t'* ]] || _pieces+="${_pieces:+$'\n'}output-styles"$'\t'"dir"
  while IFS=$'\t' read -r _d _x; do
    [[ -n "$_d" ]] || continue
    _gdir="/home/agent/.rc-context/${_d}"
    while IFS=$'\t' read -r _h _g _m; do
      [[ "${_g%/}" == "$_gdir" && -d "$_h" ]] || continue
      for _e in "$_h"/*; do
        [[ -L "$_e" ]] || continue
        _val=$(readlink "$_e")
        if ! _t=$(realpath "$_e" 2>/dev/null) || [[ ! -e "$_t" ]]; then
          _broken+="  ${_e} -> ${_val}: the target does not exist, so no row can fix it"$'\n'
          continue
        fi
        if [[ "$_val" == /* ]]; then _first="$_val"; else _first="${_h%/}/${_val}"; fi
        if [[ -L "$_first" ]]; then
          _broken+="  ${_e} -> ${_val}: unsupported, the target is itself a symlink (a chain) and the guest cannot follow its second hop. Point the link at the final target ${_t}, then rerun"$'\n'
          continue
        fi
        if [[ "$_val" == /* ]]; then _r=$(_up_lexical_normpath "$_val"); else _r=$(_up_lexical_normpath "${_gdir}/${_val}"); fi
        # A target the config's rows do mount but a hidden repo hides (ADR-002 D11)
        # is unreachable too: the cage sees a README where the repo is.
        if _hd=$(_up_hidden_repo_at "$_r"); then
          _broken+="  ${_e} -> ${_val}: the target is inside the hidden repo ${_hd}; mount that repo by its own ro line, then rerun"$'\n'
          continue
        fi
        _up_guest_path_reaches "$_rows" "$_r" "$_t" && continue
        if ! _up_symlink_row "$_t" "$_r"; then
          _broken+="  ${_e} -> ${_val}: no row is offered: ${_UP_ROW_WHY}"$'\n'
          continue
        fi
        _row="  - \"${_UP_ROW}:ro\""
        [[ "$_seen" == *$'\n'"${_row}"$'\n'* ]] && continue
        _seen+="${_row}"$'\n'
        _note=""
        [[ "$_t" == "${_hr}/"* ]] || _note=" (outside \$HOME: add it only if you mean to)"
        _lines+="${_row}  # symlink ${_d}/${_e##*/} -> ${_val}${_note}"$'\n'
        _n=$((_n + 1))
      done
    done <<<"$_rows"
  done <<<"$_pieces"
  [[ -n "$_lines$_broken" ]] || return 0
  {
    if [[ -n "$_lines" ]]; then
      echo "Warning: cage config ${_conf}: ${_n} host link(s) in a projected dir (a projection-rows piece, or the output-styles row) are not reachable in the cage (rip-cage-1spv; rc no longer mounts link targets itself), so there they are broken links. Add these lines to its mounts: (the cage-config skill does this). A running cage keeps its mounts until 'rc up --replace <project>':"
      printf '%s' "$_lines"
    fi
    if [[ -n "$_broken" ]]; then
      echo "Warning: cage config ${_conf}: host link(s) no row can fix:"
      printf '%s' "$_broken"
    fi
  } >&2
  return 0
}

# _up_warn_transcript_loss NAME
#
# rip-cage-ely4.10: the surviving half of `rc reload`'s transcript-persistence
# guard (rip-cage-aa4t). Every recreate path — `--replace` and the stopped-cage
# converge — destroys the guest's ephemeral rootfs overlay. A cage created
# before rc host-bound its tool's state dir keeps its conversation
# transcripts only there, so the recreate loses them silently: the multiplexer restores
# the pane layout faithfully and the operator finds out when the agent's resume
# reports no conversation.
#
# WARNS, never refuses. `rc reload` refused unless --allow-transcript-loss was
# passed; that flag retired with the verb. The loud line is what the operator
# actually needed; the refusal made an operation they had already named by hand
# require a second flag to complete, which is the interruption shape ADR-031 D3
# is removing. Since rip-cage-mxr8 the config, not rc, declares the
# state-dir host-bind, so this fires for old cages AND for any cage
# whose config omits the template's two session lines.
#
# A check that cannot reach msb says so and stays quiet about the rest — a
# transient inspect hiccup must not produce a scary line about data loss. An
# image that lists tools but declares no state gets the rc build line instead.
_up_warn_transcript_loss() {
  local _name="$1"
  local _tl_rc=0 _t _d
  _cage_state_host_bound "$_name" || _tl_rc=$?
  case "$_tl_rc" in
    0) return 0 ;;
    1)
      while IFS=$'\t' read -r _t _d; do
        [[ -n "$_d" ]] || continue
        log "WARNING: ${_name} has no host mount at ${_d}, where its image declares ${_t} keeps state -- this recreate discards the guest's ephemeral overlay, so that state (an agent's in-flight conversation transcripts, say) is LOST. The recreated cage keeps it only if its config mounts that dir from the host (rc up warns, before any msb call, when the config lacks such a row)."
      done <<<"$_RC_STATE_UNBOUND"
      ;;
    3)
      log "WARNING: ${_name}: $(_up_state_undeclared_msg "${_UP_STATE_DECLS_IMG:-}") Proceeding with the recreate."
      ;;
    *)
      log "WARNING: could not determine whether ${_name}'s declared state dirs are host-bound (msb inspect or the image's boot descriptor could not be read) -- proceeding with the recreate without the state-loss check."
      ;;
  esac
  return 0
}

# _cage_state_host_bound NAME
#
# rip-cage-aa4t, made generic by rip-cage-n7kw.16.3: predicate for the
# `rc up --replace` / stopped-cage-converge state-loss warning and the rc
# doctor probe. A recreate destroys the guest's ephemeral overlay; state a
# recipe declared (tools[].state) survives only where the LIVE cage has a host
# bind at, above or below it (_rc_state_dir_persisted). Reads the same
# `msb inspect NAME --format json` `.config.mounts[]` shape
# _doctor_dead_file_mounts reads (only Bind entries carry `host`).
#
# Which declarations: the image the cage was created from, by the reference
# msb recorded; when that no longer reads, the cage config's current image.
# debt: an image tag rebuilt without the recipe makes this read the new
# declaration; upgrade when a missed warning is reported.
#
# Returns 0 every declared dir persisted (or none declared); 1 some not, named
# in _RC_STATE_UNBOUND ("TOOL<TAB>DIR" lines); 2 could not check (inspect or
# descriptor unreadable or malformed) -- kept distinct from 1 so callers
# warn-and-proceed instead of crying data loss on a transient hiccup; 3 the
# image lists tools but declares no state (_rc_state_undeclared: likely built
# before tools[].state), so callers name rc build.
_cage_state_host_bound() {
  local name="$1" raw guests img
  _RC_STATE_UNBOUND=""
  raw=$(_msb_inspect_json "$name") || return 2
  guests=$(jq -r '(.config.mounts // [])[] | select(.host != null) | .guest // empty' <<<"$raw" 2>/dev/null) || return 2
  img=$(jq -r '.config.image.Oci.reference // empty' <<<"$raw" 2>/dev/null) || img=""
  if [[ -z "$img" ]] || ! _up_state_decls_load "$img"; then
    _up_state_decls_load "$(_up_conf_image "${_UP_CAGE_CONF:-}")" || return 2
  fi
  [[ -n "${_UP_STATE_UNDECLARED:-}" ]] && return 3
  _RC_STATE_UNBOUND=$(_rc_state_unpersisted "$_UP_STATE_DECLS" "$guests")
  [[ -z "$_RC_STATE_UNBOUND" ]] && return 0
  return 1
}


# _up_resolve_conf PATH NAME [spelled]
#
# Echo the native msb config file rc will launch with. Precedence, first hit
# wins: `rc up --conf <path>`, then $RC_CAGE_CONF, then
# $XDG_CONFIG_HOME/rip-cage/projects/<NAME>.yaml. Fails loud, naming exactly
# what to copy, when nothing resolves -- there is no implicit default cage.
#
# ADR-031 D2/D5(a): wherever it comes from, the file must sit OUTSIDE every
# mount it declares. That is _protected_paths_conf_outside_mounts, called from
# cmd_up before any msb call.
_up_resolve_conf() {
  local _path="$1" _name="$2"

  local _conf=""
  if [[ -n "${_UP_CONF_FLAG:-}" ]]; then
    _conf="${_UP_CONF_FLAG}"
  elif [[ -n "${RC_CAGE_CONF:-}" ]]; then
    _conf="${RC_CAGE_CONF}"
  else
    _conf="${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/projects/${_name}.yaml"
  fi

  if [[ ! -e "$_conf" ]]; then
    echo "Error: no cage config at ${_conf}. rip-cage launches from one native microsandbox config file per project (ADR-031 D2). Copy the shipped template and edit it:" >&2
    echo "    mkdir -p $(dirname "$_conf")" >&2
    echo "    cp ${SCRIPT_DIR}/share/rip-cage/cage.yaml.template ${_conf}" >&2
    echo "  Then fill in its <ANGLE-BRACKET> placeholders (this project is ${_path})." >&2
    return 1
  fi
  if [[ ! -r "$_conf" ]]; then
    echo "Error: the cage config at ${_conf} exists but is not readable. Refusing to launch." >&2
    return 1
  fi
  # The path as spelled, links and all, for the outside-mounts check
  # (rip-cage-r69f.48); the resolved path below no longer shows them.
  if [[ "${3:-}" == "spelled" ]]; then
    printf '%s\n' "$_conf"
    return 0
  fi
  # The REAL path (rip-cage-jdl2.3.1, ADR-032 D2): a relative ./x.yaml and a
  # symlinked file both resolve, so the declaration sibling is looked up
  # beside the real file and the rc.cage-conf label carries the real path.
  # An existing file always resolves; the walker's best-effort print is used
  # even on its non-zero (dangling/loop) exit.
  local _conf_real
  _conf_real=$(_protected_paths_walk_path "$_conf") || true
  printf '%s\n' "${_conf_real:-$_conf}"
}


# _up_prepare_conf_secret_env CONF
#
# For every credential the config's `secrets:` block declares, put the real
# value in the host env var msb reads at boot. MUST run in this shell, never
# via $(...) -- a subshell would discard the exports.
#
# WHY rc DOES THIS AT ALL. A `secrets:` entry deliberately carries no `value:`
# (that would put the secret in the config file); msb takes it from the host
# env var of the same name instead. Requiring the operator to export it by hand
# before every launch would put a human in the loop on an unattended run, which
# is the property ADR-029 D5's `source_file` field existed to protect. rc reads
# the value from a host-side file instead, by CONVENTION over its own config
# location rather than through any config schema:
#
#     $XDG_CONFIG_HOME/rip-cage/secrets/<NAME>
#
# Same ADR-031 D5(a) class as the protected-paths list: host-side, outside every
# cage mount, never a path the cage config can point at. When the file is absent
# the host env var must already be set, and msb fails loud naming it.
_up_prepare_conf_secret_env() {
  local _conf="$1"
  local _secret_dir
  _secret_dir="$(_protected_paths_secrets_dir)"
  local _sname _sfile _svalue _smode _suid _dir_bad=""

  command -v yq &>/dev/null || return 0
  [[ -r "$_conf" ]] || return 0

  # rip-cage-rsh9.13: the file checks `rc auth` runs hold for every
  # secret name. A file that fails one is not exported (msb then fails loud
  # naming the unset variable), never read. A secrets dir another user owns or
  # can write into lets that user swap a file, so no file under it is read.
  # The dir's read bits are NOT required closed (0700): a 0755 dir is what
  # `mkdir -p` makes, the files are 0600, and refusing it would break every
  # existing operator for a names-only exposure. Deferred, not forgotten.
  # One predicate with the gate (_auth_secrets_dir_problem, cli/auth.sh).
  _dir_bad=$(_auth_secrets_dir_problem) || _dir_bad=""

  while IFS= read -r _sname; do
    [[ -z "$_sname" ]] && continue
    # Already exported by the operator: leave it alone.
    [[ -n "$(printenv "$_sname" 2>/dev/null)" ]] && continue
    _sfile="${_secret_dir}/${_sname}"
    [[ -f "$_sfile" || -L "$_sfile" ]] || continue
    if [[ -n "$_dir_bad" ]]; then
      echo "Warning: ${_dir_bad}; secret '${_sname}' was not read — msb will fail loud unless ${_sname} is exported." >&2
      continue
    fi
    if [[ -L "$_sfile" ]]; then
      echo "Warning: ${_sfile} is a symlink; secret '${_sname}' was not read. Save the value in a regular file there (mode 0600) — msb will fail loud unless ${_sname} is exported." >&2
      continue
    fi
    _smode=$(_auth_file_mode "$_sfile" 2>/dev/null || echo "")
    _suid=$(stat -c '%u' "$_sfile" 2>/dev/null || stat -f '%u' "$_sfile" 2>/dev/null || echo "")
    if [[ "$_smode" != "600" || "$_suid" != "$(id -u)" ]]; then
      echo "Warning: ${_sfile} must be a file you own with mode 0600 (is ${_smode:-unknown}, uid ${_suid:-unknown}); secret '${_sname}' was not read — run chmod 600 on it. msb will fail loud unless ${_sname} is exported." >&2
      continue
    fi
    if [[ ! -r "$_sfile" ]]; then
      echo "Warning: ${_sfile} holds the value for secret '${_sname}' but is not readable — msb will fail loud unless ${_sname} is exported." >&2
      continue
    fi
    _svalue="$(cat "$_sfile")"
    export "${_sname}=${_svalue}"
    log "secrets: ${_sname} sourced from ${_sfile} (the value never enters the guest)"
  done < <(yq -r '.secrets // {} | keys | .[]' "$_conf" 2>/dev/null)
}


# --------------------------------------------------------------------------
# _up_beads_argv PHASE ENTRY... -- the mounts for the .beads directories of one
# launch, as msb argv tokens. ENTRY is KIND<TAB>HOST<TAB>GUEST (see
# _git_exec_covers). Two phases, because a mount laid over a directory hides
# what was mounted inside it before:
#   dirs    the pin or whole-directory line; goes BEFORE the protected covers
#   covers  the read-only files; goes after them. $_BEADS_COVERED lists the
#           guest paths already covered.
# A pin is the .git pin's reason: a mount point cannot be renamed, so the guest
# cannot move .beads away and put its own in place.
# --------------------------------------------------------------------------
_up_beads_argv() {
  local _phase="$1" _e _kind _h _g; shift
  for _e in "$@"; do
    IFS=$'\t' read -r _kind _h _g <<< "${_e}"
    case "${_phase}:${_kind}" in
      *:link)
        echo "Error: ${_h} is a symlink inside a read-write mount, and it leads to something on this host. A guest could replace it with its own directory, whose hooks the host's bd would run, and rc cannot cover a symlink. Refusing to launch before any msb call (ADR-002 D11, fail closed). Fix: make it a real directory holding a redirect file that names the target (bd follows it), or mount that folder read-only." >&2
        return 1 ;;
      dirs:full) printf '%s\n' -v "${_h}:${_g}" ;;
      dirs:ro) printf '%s\n' -v "${_h}:${_g}:ro" ;;
      covers:full|covers:mount) _beads_exec_covers "${_h}" "${_g}" "${_BEADS_COVERED:-}" || return 1 ;;
      covers:locked) _beads_exec_covers "${_h}" "${_g}" "${_BEADS_COVERED:-}" locked || return 1 ;;
    esac
  done
  return 0
}


# _up_warn_beads_hooks PATH -- rip-cage-p4ss.14 (ADR-002 D11). The .beads covers
# cannot close every way a guest can make the host's bd run a script; BD_NO_HOOKS
# in the host's environment does. Say so when the switch is off here and this
# cage can write a .beads, or make one: a link that dangles on the host, or a
# writable project that has none. "On" is what bd takes as true (Go's ParseBool).
# Reads wt_detected and wt_main_git from cmd_up: a worktree gets the main repo's
# .beads, and a redirect its target, neither of which the mount scan lists.
# Reads _UP_MOUNT_ROWS (HOST, GUEST, MODE) for the project with no .beads.
_up_warn_beads_hooks() {
  local _e _dir="" _can="write in" _h _g _m _t _p _g2 _over
  case "${BD_NO_HOOKS:-}" in 1|t|T|true|TRUE|True) return 0 ;; esac
  for _e in ${_UP_BEADS_DIRS[@]+"${_UP_BEADS_DIRS[@]}"}; do
    [[ "$_e" == full$'\t'* || "$_e" == mount$'\t'* ]] || continue
    _dir="${_e#*$'\t'}"; _dir="${_dir%%$'\t'*}"; break
  done
  if [[ -z "$_dir" && -s "$1/.beads/redirect" ]]; then _dir="$1/.beads"; fi
  if [[ -z "$_dir" && "${wt_detected:-}" == "true" && -d "${wt_main_git%/.git}/.beads" ]]; then _dir="${wt_main_git%/.git}/.beads"; fi
  if [[ -z "$_dir" ]]; then
    _can="make its own"
    for _e in ${_UP_BEADS_DIRS[@]+"${_UP_BEADS_DIRS[@]}"}; do
      [[ "$_e" == dangling$'\t'* ]] || continue
      _dir="${_e#*$'\t'}"; _dir="${_dir%%$'\t'*}"; break
    done
  fi
  # The project, or a folder of it that is mounted on its own, where the cage can
  # make a .beads directory: none there yet, and no deeper mount or hide over it.
  if [[ -z "$_dir" ]]; then
    _t=$(_protected_paths_conf_targets "$_UP_CAGE_CONF" 2>/dev/null | cut -f2) || _t=""
    while IFS=$'\t' read -r _h _g _m; do
      _h="${_h%/}"; _g="${_g%/}"
      [[ -d "$_h" && "$_m" == rw ]] || continue
      if [[ "$1/" == "${_h}/"* ]]; then _p="$1"; _g2="${_g}${1#"$_h"}"
      elif [[ "$_h" == "$1/"* ]]; then _p="$_h"; _g2="$_g"
      else continue; fi
      [[ ! -d "$_p/.beads" ]] || continue
      _over=$(while IFS= read -r _e; do [[ "$_e" == "${_g}/"* ]] && printf "%s\n" "${_e%/}"; done <<< "$_t"; true)
      _git_at_or_under "${_g2}/.beads" "$_over" && continue
      _up_in_config_lock "${_g2}/.beads" "$(_up_locked_guests)" "$_t" && continue
      _up_hidden_repo_at "$_g2" >/dev/null && continue
      _dir="$_p/.beads"; break
    done <<< "${_UP_MOUNT_ROWS:-}"
  fi
  [[ -n "$_dir" ]] || return 0
  echo "Warning: this cage can ${_can} ${_dir}, and could make a bd create, update or close on this host run a script as you. To stop that, add this line to your shell's startup file, then restart running programs that use bd (terminals, editors, agents):" >&2
  echo "           export BD_NO_HOOKS=1" >&2
  echo "         It also turns off .beads/hooks scripts of your own (docs/reference/safety-stack.md)." >&2
}


# _up_parent_pins PLACES TARGETS ROOM ARGV... -- rip-cage-p4ss.17 (ADR-002 D11):
# for every folder strictly between a mount root and a place below it that the
# host's git or bd reaches by itself, print `pin<TAB>HOST:GUEST`. A mount point
# cannot be renamed, so a guest cannot move the folder away and build the same
# host path again with its own files (measured: without the pin it can, though the
# .git itself is pinned). PLACES: the --rc-above lines of _git_exec_covers,
# RANK<TAB>HOST_ROOT<TAB>GUEST_ROOT<TAB>RELATIVE_PATH; TARGETS: every mount target
# of the config; ARGV: the msb argv so far. A pin is a writable mount, so there is
# none where it would open or replace something: at or under a deeper config line,
# on a mount already in ARGV, or where the deepest ARGV mount above it inside this
# view is read-only, a tmpfs, or another host folder.
#
# Each pin is one device, and ROOM is how many are free (empty: no known limit). A
# guest can make folders, so a pin never costs the launch: places are taken by
# RANK, then by depth, and one whose pins do not all fit gets none (a chain with
# a hole holds nothing) and is printed as `open<TAB>PLACE<TAB>HOST<TAB>GUEST`,
# HOST and GUEST being its topmost unpinned folder. Non-zero when a place did not
# come through, so a broken step cannot pass for "nothing to pin".
_up_parent_pins() {
  local _places="$1" _targets="$2" _room="$3" _line _n=0 _out; shift 3
  [[ -n "${_places}" ]] || return 0
  _out=$({
    while IFS= read -r _line; do printf 'T\t%s\n' "$_line"; done <<< "${_targets}"
    printf 'A\t%s\n' "$@"
    while IFS= read -r _line; do [[ -n "$_line" ]] && printf 'P\t%s\n' "$_line"; done <<< "${_places}"
    true
  } | awk -F'\t' -v room="${_room:--}" '
    function under(p, top) { return p == top || index(p, top "/") == 1 }
    function owned(g, view,   t) {
      for (t in own) if (index(t, view "/") == 1 && under(g, t)) return 1
      return 0
    }
    $1 == "T" && $2 != "" { t = $2; sub(/\/+$/, "", t); own[t] = 1 }
    $1 == "A" {
      if (flag == "-v" || flag == "--mount-file") {
        split($2, f, ":"); src[f[2]] = f[1]; ro[f[2]] = ("," f[3] ",") ~ /,ro,/
      } else if (flag == "--tmpfs") { split($2, f, ":"); src[f[1]] = ""; ro[f[1]] = 1 }
      flag = (flag ~ /^(-v|--mount-file|--tmpfs)$/) ? "" : $2
    }
    $1 == "P" && NF == 5 {
      np++; rank[np] = $2; hr[np] = $3; gr[np] = $4; rel[np] = $5
      deep[np] = split($5, d, "/"); if (deep[np] > most) most = deep[np]
    }
    function place(p,   n, i, h, g, m, top, k) {
      n = split(rel[p], d, "/"); h = hr[p]; g = gr[p]; k = 0
      for (i = 1; i < n; i++) {
        h = h "/" d[i]; g = g "/" d[i]
        if (g in done) continue
        if (owned(g, gr[p])) break
        if (g in src) continue
        top = ""
        for (m in src) if (index(m, gr[p] "/") == 1 && under(g, m) && length(m) > length(top)) top = m
        if (top != "" && (ro[top] || src[top] substr(g, length(top) + 1) != h)) break
        k++; needh[k] = h; needg[k] = g
      }
      if (k == 0) return
      if (room != "-" && k > room) { print "open\t" hr[p] "/" rel[p] "\t" needh[1] "\t" needg[1]; return }
      if (room != "-") room -= k
      for (i = 1; i <= k; i++) { done[needg[i]] = 1; print "pin\t" needh[i] ":" needg[i] }
    }
    END {
      for (r = 1; r <= 3; r++) for (l = 1; l <= most; l++) for (p = 1; p <= np; p++)
        if (rank[p] == r && deep[p] == l) { place(p); seen++ }
      print "end\t" seen + 0
    }') || return 1
  while IFS= read -r _line; do [[ -n "$_line" ]] && _n=$((_n + 1)); done <<< "${_places}"
  [[ "${_out##*$'\n'}" == "end"$'\t'"${_n}" ]] || return 1
  _out="${_out%"end"$'\t'"${_n}"}"
  printf '%s' "${_out}"
}

# _up_add_parent_pins -- append the pins of _up_parent_pins to _UP_MSB_ARGV and
# name what stays open for want of devices, once per view and run (the argv is built twice
# on --replace). Exits when the pins cannot be worked out. When the cage is past
# the ceiling without any pin, _up_device_ceiling_check refuses it: say nothing.
_up_add_parent_pins() {
  local _targets _out _counts _room="" _kind _a _h _g
  [[ -n "${_UP_GIT_ABOVE:-}" ]] || return 0
  _room=$(_up_device_ceiling)
  if [[ -n "$_room" ]] && _counts=$(_up_device_count "$_UP_CAGE_CONF"); then
    _room=$((_room - ${_counts% *} - ${_counts#* }))
  fi
  if ! _targets=$(_protected_paths_conf_targets "$_UP_CAGE_CONF") \
      || ! _out=$(_up_parent_pins "$_UP_GIT_ABOVE" "$(cut -f2 <<<"$_targets")" "$_room" "${_UP_MSB_ARGV[@]}"); then
    _a="rc could not work out which folders to pin above the repos and .beads directories in ${_UP_CAGE_CONF}. A guest could move such a folder away and give the host's git a config of its own. Refusing to launch (ADR-002 D11, fail closed)."
    [[ "${OUTPUT_FORMAT:-}" == "json" ]] && json_error "$_a" "GIT_COVER_REFUSED"
    echo "Error: $_a" >&2
    exit 1
  fi
  while IFS=$'\t' read -r _kind _a _h _g; do
    if [[ "$_kind" == pin ]]; then
      _UP_MSB_ARGV+=(-v "$_a")
    elif [[ "$_kind" == open && "${_room:-0}" -ge 0 && "${_UP_PINS_OPEN_SAID:-}" != *$'\n'"${_a}"$'\t'"${_g}"$'\n'* ]]; then
      _UP_PINS_OPEN_SAID="${_UP_PINS_OPEN_SAID:-$'\n'}${_a}"$'\t'"${_g}"$'\n'
      # A folder in a .git cannot become a config line of its own.
      _h="- \"${_h}:${_g}:ro\""; [[ "$_g/" == */.git/* ]] && _h=""
      echo "Warning: rc cannot pin the folders above ${_a}, from ${_g} down in the cage: the cage has no devices left for them. The cage starts, but it can move one of them away and build the same path with files the host's git or bd runs commands from (ADR-002 D11).${_h:+ If the cage need not write there, this line under mounts: in ${_UP_CAGE_CONF} closes it (the line may itself need a free device): ${_h}}" >&2
    fi
  done <<< "$_out"
  return 0
}

# _up_pass_on_mount_options CONF -- rip-cage-p4ss.6, rip-cage-u105. rc lays its
# own read-write mounts (.git, .git-main, .beads) over part of a config mount,
# and msb treats each mount on its own: without this they would lose the limits
# the config line sets. Give each read-write -v in _UP_MSB_ARGV that has no
# options the quota=, nosuid, noexec and nodev of the deepest config mount its
# guest path lies in. (msb caps a mount that names no quota at 4 GiB of growth
# per run.) Rows with none of these change nothing. A read-only -v of rc's own
# gets the three flags after its ro, and no quota: nothing is written there
# (rip-cage-p4ss.19).
_up_pass_on_mount_options() {
  local _rows _i _spec _g _t _o _best _besto
  _rows=$(yq -o=json '.mounts // []' "$1" 2>/dev/null | jq -r "${_PP_JQ_CANON}"'
    .[]?
    | if type == "string" then split(":") | select(length > 1)
        | [ (.[1] | canon), ((.[2] // "") | split(",") | map(select(startswith("quota=") or IN("nosuid", "noexec", "nodev")))) ]
      elif type == "object" then . as $m
        | [ ((.target // "") | canon), (["nosuid", "noexec", "nodev"] | map(select($m[.] == true))) ]
      else empty end
    | select(.[0] != "") | [ .[0], (.[1] | if . == [] then "-" else join(",") end) ] | @tsv' 2>/dev/null) || return 0
  for ((_i = 0; _i < ${#_UP_MSB_ARGV[@]} - 1; _i++)); do
    [[ "${_UP_MSB_ARGV[_i]}" == "-v" ]] || continue
    _spec="${_UP_MSB_ARGV[_i+1]}"
    _g="${_spec#*:}"; _g="${_g%:ro}"
    [[ "$_g" == /* && "$_g" != *:* ]] || continue
    _best="" _besto="-"
    while IFS=$'\t' read -r _t _o; do
      [[ -n "$_t" && ( "$_g" == "$_t" || "$_g" == "$_t"/* ) && ${#_t} -gt ${#_best} ]] && { _best="$_t"; _besto="$_o"; }
    done <<< "$_rows"
    [[ "$_besto" == "-" ]] && continue
    if [[ "$_spec" == *:ro ]]; then
      _besto=$(jq -rn --arg o "$_besto" '$o | split(",") | map(select(startswith("quota=") | not)) | join(",")')
      [[ -z "$_besto" ]] || _UP_MSB_ARGV[_i+1]="${_spec},${_besto}"
    else
      _UP_MSB_ARGV[_i+1]="${_spec}:${_besto}"
    fi
  done
  return 0
}

# _up_build_msb_create_argv NAME
#
# Populate the global array _UP_MSB_ARGV with the exact `msb create` argv.
# This is the launcher's contract: the real create runs THIS array and
# `rc up --dry-run` prints it, so what the dry-run shows is what runs.
#
# rc generates only what no config file can hold (ADR-031 D3): --name, the
# trace log level the deny->fix->reload loop mines, --replace, the mounts
# computed from the host filesystem, and the protected-paths covers. There is
# NO image positional -- the config's own `image:` key selects the image.
#
# Reads globals: _UP_CAGE_CONF, _UP_MSB_REPLACE, _UP_CREATE_FLAGS,
# _UP_PROTECTED_COVERS, _UP_BEADS_DIRS, _UP_GIT_ABOVE.
# Returns 0; a refusal inside it exits rc.
_up_build_msb_create_argv() {
  local _name="$1"

  _UP_MSB_ARGV=(msb create --conf "${_UP_CAGE_CONF}" --name "$_name" --log-level trace)
  [[ "${_UP_MSB_REPLACE:-false}" == "true" ]] && _UP_MSB_ARGV+=(--replace)

  _UP_MSB_ARGV+=(${_UP_CREATE_FLAGS[@]+"${_UP_CREATE_FLAGS[@]}"})
  local _line

  # The host-tool route (ADR-032 D6): a create-time shape (ADR-031 D3
  # carve-out), appended exactly once -- the array is rebuilt from scratch on
  # every call -- and BEFORE the covers.
  if [[ "${_UP_HOST_TOOLS_PRESENT:-absent}" == "present" ]]; then
    _UP_MSB_ARGV+=(--vsock "$(_rc_state_dir "$_name")/host-tool.sock:${RC_HOST_TOOL_PORT}")
  fi

  # rip-cage-p4ss.14: the .beads directories the git walk found, plus the one rc
  # itself mounts at /workspace/.beads (a redirect target, or a worktree's main
  # .beads), which takes the place of the config mount's own. The directory
  # mounts go before the covers, the read-only files after them.
  local _bd_e _bd_own="" _bd_out _bd_i _bd_dirs=() _gm_n=${#_UP_MSB_ARGV[@]} _bd_hidden=false _bd_nc=0 _bd_targets="" _bd_t="" _bd_g=""
  [[ -n "${_UP_PROTECTED_COVERS[*]:-}" ]] && _bd_nc=${#_UP_PROTECTED_COVERS[@]}
  for ((_bd_i = 0; _bd_i < ${#_UP_MSB_ARGV[@]} - 1; _bd_i++)); do
    [[ "${_UP_MSB_ARGV[_bd_i]}" == "-v" && "${_UP_MSB_ARGV[_bd_i+1]}" == *:/workspace/.beads ]] || continue
    _bd_own="${_UP_MSB_ARGV[_bd_i+1]%:/workspace/.beads}"
    _bd_dirs+=("mount"$'\t'"${_bd_own}"$'\t'"/workspace/.beads")
  done
  [[ "$_bd_nc" -gt 0 ]] && _bd_targets=$(_protected_paths_conf_targets "$_UP_CAGE_CONF" 2>/dev/null | cut -f2)
  for _bd_e in ${_UP_BEADS_DIRS[@]+"${_UP_BEADS_DIRS[@]}"}; do
    [[ -n "$_bd_own" && "${_bd_e##*$'\t'}/" == /workspace/.beads/* ]] && continue
    # Under a protected directory's tmpfs the guest sees nothing, and a mount
    # into that tmpfs aborts the boot. A config line below the tmpfs owns its
    # own subtree, and stays visible.
    _bd_hidden=false; _bd_g="${_bd_e##*$'\t'}"
    for ((_bd_i = 0; _bd_i < _bd_nc - 1; _bd_i++)); do
      _bd_t="${_UP_PROTECTED_COVERS[_bd_i+1]%/}"
      [[ "${_UP_PROTECTED_COVERS[_bd_i]}" == "--tmpfs" && "${_bd_g}/" == "${_bd_t}/"* ]] || continue
      _bd_hidden=true
      while IFS= read -r _line; do
        [[ -n "$_line" && "$_line" == "${_bd_t}/"* && "${_bd_g}/" == "${_line%/}/"* ]] && _bd_hidden=false
      done <<< "$_bd_targets"
      [[ "$_bd_hidden" == true ]] && break
    done
    [[ "$_bd_hidden" == true ]] && continue
    _bd_dirs+=("$_bd_e")
  done
  # A refusal's reason and fix are on stderr; JSON mode runs the phase again
  # (it changes nothing) to carry them in the error object too.
  if ! _bd_out=$(_up_beads_argv dirs ${_bd_dirs[@]+"${_bd_dirs[@]}"}); then
    [[ "${OUTPUT_FORMAT:-}" == "json" ]] && json_error "Beads cover refused the cage config ${_UP_CAGE_CONF}: $(_up_beads_argv dirs "${_bd_dirs[@]}" 2>&1 >/dev/null | sed -n 's/^Error: //p')" "BEADS_COVER_REFUSED"
    exit 1
  fi
  if [[ -n "$_bd_out" ]]; then
    while IFS= read -r _line; do _UP_MSB_ARGV+=("$_line"); done <<< "$_bd_out"
  fi

  # Covers go last: each is a more-specific mount over a tree declared above.
  if [[ -n "${_UP_PROTECTED_COVERS[*]:-}" ]]; then
    _UP_MSB_ARGV+=("${_UP_PROTECTED_COVERS[@]}")
  fi

  # rip-cage-3w07: the rw mounts rc generates itself -- the .beads redirect
  # target and a worktree's main .git -- get the same leg (b) auto-cover as a
  # config mount (only the tokens before the .beads pins above: a pin's tree is
  # the config mount's own, already covered): _protected_paths_enforce over one synthetic row each, read off
  # the final argv so a mount a hide dropped is not scanned. A refusal exits rc
  # (before any msb call; the dry-run EXIT trap replays its stderr).
  local _gm_i _gm_spec _gm_src _gm_guest _gm_covers
  for ((_gm_i = 0; _gm_i < _gm_n - 1; _gm_i++)); do
    [[ "${_UP_MSB_ARGV[_gm_i]}" == "-v" ]] || continue
    _gm_spec="${_UP_MSB_ARGV[_gm_i+1]}"
    case "$_gm_spec" in
      *:/workspace/.beads|*:/workspace/.git-main) ;;
      *) continue ;;
    esac
    _gm_guest="/workspace/${_gm_spec##*:/workspace/}"
    _gm_src="${_gm_spec%:/workspace/*}"
    if ! _gm_covers=$(_protected_paths_enforce "$_UP_CAGE_CONF" "$(printf '%s\t%s\trw' "$_gm_src" "$_gm_guest")" "${_UP_REPO_CLASS-}"); then
      [[ "${OUTPUT_FORMAT:-}" == "json" ]] && json_error "Protected-paths check refused the rc-generated mount ${_gm_src}" "PROTECTED_PATH_REFUSED"
      exit 1
    fi
    if [[ -n "$_gm_covers" ]]; then
      while IFS= read -r _gm_spec; do _UP_MSB_ARGV+=("$_gm_spec"); done <<< "$_gm_covers"
    fi
  done

  # rip-cage-p4ss.14: a protected-paths cover (--mount-file EMPTY:GUEST:ro)
  # already hides a .beads/.env that has content; leave it on top.
  local _BEADS_COVERED=""
  for _line in "${_UP_MSB_ARGV[@]}"; do
    [[ "$_line" == *:*/.beads/.env:ro ]] || continue
    _line="${_line%:ro}"
    _BEADS_COVERED+="${_line##*:}"$'\n'
  done
  if ! _bd_out=$(_up_beads_argv covers ${_bd_dirs[@]+"${_bd_dirs[@]}"}); then
    [[ "${OUTPUT_FORMAT:-}" == "json" ]] && json_error "Beads cover refused the cage config ${_UP_CAGE_CONF}: $(_up_beads_argv covers "${_bd_dirs[@]}" 2>&1 >/dev/null | sed -n 's/^Error: //p')" "BEADS_COVER_REFUSED"
    exit 1
  fi
  if [[ -n "$_bd_out" ]]; then
    while IFS= read -r _line; do _UP_MSB_ARGV+=("$_line"); done <<< "$_bd_out"
  fi

  # Last, because each depends on every mount above; msb mounts by depth, so a
  # pin does not hide what is mounted below it.
  _up_add_parent_pins
  _up_pass_on_mount_options "$_UP_CAGE_CONF"
  return 0
}



# The measured device ceiling (ADR-002 D11 "Device ceiling"). Linux x86_64,
# msb 0.7.8: the last cage that boots has this many virtiofs devices, one more
# fails libkrun's boot with IrqsExhausted. Source: the "Step 0 -- measured
# device ceiling" note on rip-cage-rsh9.17.3.2 (`bd show` it). Re-measured
# unchanged on msb 0.8.4 (rip-cage-i66t: the same count of -v binds boots, one more fails
# RegisterGenerationDevice(IrqsExhausted)). Other platforms
# have no measured ceiling; rc prints the count and proceeds there.
_RC_DEVICE_CEILING_LINUX_X86_64=104

# _up_device_ceiling -- the measured ceiling of this platform; nothing when there is none.
_up_device_ceiling() {
  [[ "$(uname -s) $(uname -m)" == "Linux x86_64" ]] && printf '%s\n' "$_RC_DEVICE_CEILING_LINUX_X86_64"
  return 0
}

# _up_device_count CONF -- print "CONF_N ARGV_N", the cage's device count split: the config file's bind
# mounts and named volumes (its tmpfs lines cost none; the config's own mounts
# never reach the argv) plus every -v / --mount-file share and every --vsock
# endpoint on _UP_MSB_ARGV, the final `msb create` argv after every drop. The
# count reads the assembled argv, never a list of the functions that fed it.
# Non-zero when the config's mounts cannot be read.
_up_device_count() {
  local _conf="$1" _conf_n _i=0 _n=${#_UP_MSB_ARGV[@]} _a _argv_n=0
  _conf_n=$(yq -o=json '.mounts // []' "$_conf" 2>/dev/null \
    | jq '[.[]? | select(type == "string" or (type == "object" and ((.bind // .named) != null)))] | length' 2>/dev/null) || return 1
  [[ "$_conf_n" =~ ^[0-9]+$ ]] || return 1
  while [[ "$_i" -lt "$_n" ]]; do
    _a="${_UP_MSB_ARGV[$_i]}"
    case "$_a" in
      -v|--mount-file|--vsock) _argv_n=$((_argv_n + 1)); _i=$((_i + 2)) ;;
      --replace|--*=*) _i=$((_i + 1)) ;;
      -*) _i=$((_i + 2)) ;;
      *) _i=$((_i + 1)) ;;
    esac
  done
  printf '%s %s\n' "$_conf_n" "$_argv_n"
}

# _up_device_ceiling_check -- on create and converge only (the callers; attach
# and resume never get here). Count the devices of _UP_MSB_ARGV and
# _UP_CAGE_CONF; past the platform's ceiling, print one Error: line naming the
# count as devices, the ceiling and the platform (and ADR-002 D11's two shapes),
# keep it in _UP_DEVICE_CEILING_MSG for the JSON error, and return 1. On a
# platform with no measured ceiling, print the count with "ceiling unmeasured
# on <platform>" and return 0. Every count it makes is also kept in
# _UP_DEVICES_JSON, the `devices` object of the JSON dry-run (rip-cage-jafw;
# field names documented in docs/reference/cli-reference.md), and a refusal
# past the ceiling sets _UP_DEVICE_OVER=true (an unreadable config does not).
_up_device_ceiling_check() {
  local _count _platform _ceiling="" _counts _conf_n _argv_n _over=null
  _UP_DEVICE_CEILING_MSG=""
  _UP_DEVICES_JSON=null
  _UP_DEVICE_OVER=false
  if ! _counts=$(_up_device_count "$_UP_CAGE_CONF"); then
    _UP_DEVICE_CEILING_MSG="could not count the devices of ${_UP_CAGE_CONF}: its mounts list is unreadable"
    echo "Error: ${_UP_DEVICE_CEILING_MSG}" >&2
    return 1
  fi
  read -r _conf_n _argv_n <<<"$_counts"
  _count=$((_conf_n + _argv_n))
  _platform="$(uname -s) $(uname -m)"
  _ceiling=$(_up_device_ceiling)
  if [[ -n "$_ceiling" ]]; then
    _over=false
    [[ "$_count" -gt "$_ceiling" ]] && _over=true
  fi
  _UP_DEVICES_JSON=$(jq -nc --argjson total "$_count" --argjson conf "$_conf_n" --argjson added "$_argv_n" \
    --argjson ceiling "${_ceiling:-null}" --arg platform "$_platform" --argjson over "$_over" \
    '{total: $total, config: $conf, rc_added: $added, ceiling: $ceiling, platform: $platform, over_ceiling: $over}')
  if [[ -z "$_ceiling" ]]; then
    echo "Note: this cage has ${_count} devices; ceiling unmeasured on ${_platform}, proceeding." >&2
    return 0
  fi
  [[ "$_count" -le "$_ceiling" ]] && return 0
  _UP_DEVICE_OVER=true
  _UP_DEVICE_CEILING_MSG="this cage would have ${_count} devices (${_conf_n} from your config, ${_argv_n} added by rc), past the ceiling of ${_ceiling} on ${_platform}: libkrun fails the boot (IrqsExhausted) past it. Each mount, named volume, hidden repo and the host-tool route is one device. Mount fewer folders. Pick one: mount the folder read-only (a read-only mount is not scanned for repos and costs one device, so add ':ro' to its config line); or mount only the wanted sub-folders, one line each; or mount the folder read-write and let rc hide each repo in it, whichever needs fewer lines (ADR-002 D11). To work on the repos themselves, clone them onto an agent-owned volume instead: see examples/workbench. The ${_argv_n} added by rc (projections, symlink parents, covers, hides) are listed in docs/reference/config.md; the cage-config skill says how to opt out of the projections."
  echo "Error: ${_UP_DEVICE_CEILING_MSG}" >&2
  return 1
}


# _up_dry_prep_refusal_json -- the one JSON error object for a refusal inside
# the held-back mount preparation (rip-cage-34nz). Called only by
# _up_dry_run_argv's EXIT trap. A refusal that already went through json_error
# left its object in the held stdout: pass that on, its code is the more exact
# one. The rest only print "Error: ..." on stderr and exit; wrap those lines.
_up_dry_prep_refusal_json() {
  local _obj _msg
  _obj=$(grep -E '^\{"error":.*"code":' "$_UP_DRY_PREP_OUT" | tail -n 1)
  if [[ -n "$_obj" ]]; then
    printf '%s\n' "$_obj"
    return 0
  fi
  _msg=$(sed -n 's/^Error: //p' "$_UP_DRY_PREP_ERR")
  jq -nc --arg error "${_msg:-Mount preparation refused (see stderr)}" \
    '{error: $error, code: "MOUNT_PREPARATION_REFUSED"}'
}


# _up_dry_run_argv NAME PATH PORT ENV_FILE CPUS MEMORY [quiet]
#
# With a trailing "quiet" (the real --replace / converge preflight) it prints
# nothing on success: it only refuses, before the old cage is stopped or removed.
#
# The --dry-run assembly of a create or converge's `msb create` argv: the same
# mount preparation, environment, builder and check sites the real create runs,
# with the preparation's output held back. Human mode then prints the "Would
# run:" line; JSON mode prints nothing here, and cmd_up emits its object once
# this has returned, so a refusal (check site 2, the device ceiling) ends the
# run the same way in both modes (rip-cage-rsh9.17.3.2). Declares the
# _UP_CREATE_FLAGS / _UP_MSB_ARGV the callees fill; reads cmd_up's locals
# (wt_detected and the like) by dynamic scope, as the inline block it replaces did.
_up_dry_run_argv() {
  local name="$1" path="$2" port="$3" env_file="$4" rc_cpus="$5" rc_memory="$6" _quiet="${7:-}"
  local _UP_CREATE_FLAGS=()
  local _UP_DRY_RUN_NO_SIDE_EFFECTS=1
  local _UP_MSB_ARGV=()
  _up_add_hidden_repos_label
  _up_add_host_tools_labels "$name"
  # The preparation's stderr is held back (the "Would mount" lines that
  # _up_dry_run_report prints already preview it), but a refusal inside it `exit 1`s rc itself, so
  # the EXIT trap replays the held stderr: the operator sees the refusal's
  # Error line, not a bare exit 1 (rip-cage-otj1). A clean run prints
  # nothing extra. The trap fires while the call's 2>> is still in
  # effect, so it writes to fd 7, the real stderr saved here.
  _UP_DRY_PREP_ERR=$(mktemp "${TMPDIR:-/tmp}/rc-dry-prep.XXXXXX")
  # The mount preparation's stdout is held too; only the lines naming a
  # mount it dropped (_up_drop_hidden_create_flags) or a host directory it would
  # create (_up_precreate_one) are replayed below.
  local _UP_DRY_PREP_OUT _dry_drop_line
  _UP_DRY_PREP_OUT=$(mktemp "${TMPDIR:-/tmp}/rc-dry-out.XXXXXX")
  exec 7>&2
  # In JSON mode a refusal in the preparation also owes one JSON error object
  # on the real stdout, saved here as fd 8. _rc_dry_preparing is set only while
  # stdout is held: later refusals print their own object (rip-cage-34nz).
  exec 8>&1
  _rc_dry_preparing=1
  _rc_dry_status=0
  trap '_rc_dry_status=$?; if [[ $_rc_dry_status -ne 0 ]]; then cat "$_UP_DRY_PREP_ERR" >&7 || true; if [[ -n "$_rc_dry_preparing" && "$OUTPUT_FORMAT" == "json" ]]; then _up_dry_prep_refusal_json >&8 || true; fi; fi; rm -f "$_UP_DRY_PREP_ERR" "$_UP_DRY_PREP_OUT"; exit $_rc_dry_status' EXIT
  if _up_prepare_create_mounts "$path" "$name" >"$_UP_DRY_PREP_OUT" 2>>"$_UP_DRY_PREP_ERR" \
      && _up_prepare_environment "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory" >>"$_UP_DRY_PREP_OUT" 2>>"$_UP_DRY_PREP_ERR" \
      && _rc_dry_preparing="" \
      && _up_build_msb_create_argv "$name"; then
    # Check site 2 on the same final argv the real create runs; a
    # refusal exits here (the EXIT trap replays the held stderr).
    # The quiet preflight skips it: the real create keeps its own site-2 timing
    # (after the removal, ADR-032 D6).
    if [[ "$_quiet" != "quiet" ]] && ! _up_host_tools_site2 "$name"; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool check refused the msb create argv for $name (see stderr)" "HOST_TOOLS_SITE2_REFUSED"
      exit 1
    fi
    # The device ceiling, on the same final argv (ADR-002 D11): a refusal
    # exits here, before the "Would run:" line. One exception: the JSON
    # dry-run past the ceiling returns, and _up_dry_run_report prints the plan
    # object with its devices, the error and the code, then exits 1
    # (rip-cage-jafw). The quiet preflight before a real recreate always exits.
    if ! _up_device_ceiling_check; then
      if [[ "$OUTPUT_FORMAT" == "json" && "$_quiet" != "quiet" && "$_UP_DEVICE_OVER" == true ]]; then
        :
      else
        [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "$_UP_DEVICE_CEILING_MSG" "DEVICE_CEILING_EXCEEDED"
        exit 1
      fi
    fi
    if [[ "$_quiet" != "quiet" ]]; then
      while IFS= read -r _dry_drop_line; do
        [[ -n "$_dry_drop_line" ]] && log "$_dry_drop_line"
      done < <(grep -E '^(Dropped rc|Would create host directory )' "$_UP_DRY_PREP_OUT" || true)
      [[ "$OUTPUT_FORMAT" == "json" ]] || echo "Would run: ${_UP_MSB_ARGV[*]}"
    fi
    # Drops that the human preview (_up_dry_run_report) does not mirror (worktree
    # auto-redirect) are visible only in the held stderr; replay those
    # Warning: lines, keep everything else held.
    [[ "$_quiet" == "quiet" ]] || grep -E '^Warning: worktree auto-redirect' "$_UP_DRY_PREP_ERR" >&7 || true
  elif [[ "$OUTPUT_FORMAT" != "json" && "$_quiet" != "quiet" ]]; then
    echo "Would run: msb create --conf ${_UP_CAGE_CONF} --name ${name} --log-level trace [mounts]"
  fi
  trap - EXIT
  exec 7>&- 8>&-
  rm -f "$_UP_DRY_PREP_ERR" "$_UP_DRY_PREP_OUT"
}


# _up_start_container NAME — create the msb sandbox with the prepared
# _UP_CREATE_FLAGS: `msb create` flags appended by _up_create_cage,
# _up_prepare_create_mounts and _up_prepare_environment. It runs the argv
# _up_build_msb_create_argv assembles from them. Egress and credential bindings are the
# --conf file's own network.allow and secrets: block, not flags.
#
# `--log-level trace` is always passed (added by _up_build_msb_create_argv):
# cages boot with trace logging on so the DNS-denial `domain=` log line is
# available for the fix-hint `rc doctor` mines (via
# _msb_denied_domains_from_trace_log).
#
# Globals read: _UP_CREATE_FLAGS, OUTPUT_FORMAT
# Parameters: $1 name — container name
# Returns non-zero on failure (human mode); JSON mode calls json_error,
# which exits internally and never returns.
_up_start_container() {
  local _name="$1"

  _up_prepare_secret_env

  local _UP_MSB_ARGV=()
  _up_build_msb_create_argv "$_name"

  # Check site 2: the FINAL argv, immediately before it executes.
  if ! _up_host_tools_site2 "$_name"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool check refused the msb create argv for $_name (see stderr)" "HOST_TOOLS_SITE2_REFUSED"
    return 1
  fi

  # The device ceiling, on the same final argv (ADR-002 D11), before msb create.
  if ! _up_device_ceiling_check; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "$_UP_DEVICE_CEILING_MSG" "DEVICE_CEILING_EXCEEDED"
    return 1
  fi

  if ! _beads_create_missing "${_UP_MSB_ARGV[@]}"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Beads cover refused the launch of $_name: ${_BEADS_REFUSAL:-see stderr}" "BEADS_COVER_REFUSED"
    return 1
  fi

  local msb_stderr
  if ! msb_stderr=$("${_UP_MSB_ARGV[@]}" 2>&1 >/dev/null); then
    if grep -q "sandbox already exists" <<<"$msb_stderr"; then
      if [[ "$OUTPUT_FORMAT" == "json" ]]; then
        json_error "Container name $_name is already in use" "NAME_CONFLICT"
      fi
      echo "Error: Container name $_name is already in use" >&2
      return 1
    fi
    # rip-cage-i66t: msb >= 0.8.2 refuses to create a NEW sandbox from an image
    # an older msb loaded (no load provenance recorded, so it asks a registry).
    # Resumes are unaffected; one fresh `msb load` of the image clears it.
    if [[ "$msb_stderr" == *"Not authorized"* ]]; then
      local _img _hint
      _img=$(_up_conf_image "${_UP_CAGE_CONF:-}")
      _hint="msb refused '${_img}' from its image cache. An image loaded by msb older than 0.8.2 has no record of how it was loaded, so msb 0.8.2+ asks a registry for it. If you built it locally, reload it once: 'docker save ${_img} | msb load --tag ${_img}' (or re-run 'rc build'), then 'rc up' again."
      if [[ "$OUTPUT_FORMAT" == "json" ]]; then
        json_error "Failed to create container $_name: ${msb_stderr}. ${_hint}" "IMAGE_RELOAD_NEEDED"
      fi
      echo "Error: failed to create container $_name" >&2
      echo "$msb_stderr" >&2
      echo "$_hint" >&2
      return 1
    fi
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      json_error "Failed to create container $_name: ${msb_stderr}" "MSB_ERROR"
    fi
    echo "Error: failed to create container $_name" >&2
    echo "$msb_stderr" >&2
    return 1
  fi
  return 0
}


# _up_set_init_reason WHAT STATUS TEXT (rip-cage-ud0t) — why a boot step failed,
# for the JSON: the last line of TEXT (already sanitized) that is neither blank
# nor one of init's warnings, which never stop a boot.
# Globals written: _UP_INIT_REASON
_up_set_init_reason() {
  local _line
  _UP_INIT_REASON=""
  while IFS= read -r _line; do
    [[ -z "${_line//[[:space:]]/}" || "$_line" == "[rip-cage] WARNING:"* ]] || _UP_INIT_REASON="$_line"
  done <<<"$3"
  [[ -n "$_UP_INIT_REASON" ]] || _UP_INIT_REASON="$1 failed (exit $2) and printed no reason"
}

# _up_boot_step [-q] WHAT CMD [ARGS...] (rip-cage-ud0t) — run one boot step with
# its stdout dropped and its stderr on rc's stderr, filtered (it can carry names
# the agent chose); -q keeps a step that succeeds silent. A failure sets
# _UP_INIT_REASON. Returns CMD's status.
_up_boot_step() {
  local _quiet="" _what _err _rc=0
  if [[ "$1" == "-q" ]]; then _quiet=1; shift; fi
  _what="$1"; shift
  _err=$("$@" 2>&1 >/dev/null) || _rc=$?
  _err=$(printf '%s' "$_err" | _rc_sanitize_stream)
  if [[ -n "$_err" && ( -z "$_quiet" || "$_rc" -ne 0 ) ]]; then printf '%s\n' "$_err" >&2; fi
  [[ "$_rc" -eq 0 ]] || _up_set_init_reason "$_what" "$_rc" "$_err"
  return "$_rc"
}


# _up_init_container — run the in-guest init script (rip-cage-rj68, S6 —
# REWRITTEN onto msb; was `docker exec`). This is the SAME script
# (cage/init/init-rip-cage.sh, baked at /usr/local/bin/init-rip-cage.sh)
# re-run on EVERY create AND every resume (see cmd_up's resume branch
# below) — this is the mechanism behind ADR-029 D4's "rc re-runs init on
# each resume" corollary (bead criterion 6: git identity re-established;
# git config --global user.name/user.email are set unconditionally inside
# init-rip-cage.sh on every run) and the cockpit re-registration
# corollary (bead criterion 3: the multiplexer 'start' hook dispatch also
# lives inside this same script, section 12).
#
# Globals read:    OUTPUT_FORMAT
# Globals written: _UP_INIT_OK (set to "true" or "false"); _UP_INIT_REASON
#   (the failing step's last refusal line, for the JSON; text mode streams init,
#   the covers and the launcher, and leaves it empty for them)
# Parameter: $1 name — container name
_up_init_container() {
  local _name="$1"
  _UP_INIT_OK=true
  _UP_INIT_REASON=""
  # fs.protected_hardlinks=1 as guest root, before every other step
  # (rip-cage-sk79.17): the agent then cannot hard-link a file it does not own,
  # such as a setuid or root one. msb's guest kernel boots with 0 and each
  # resume is a fresh kernel, so this runs on every create and resume; a failure
  # stops init (fail closed). The floor probe reads the value back.
  if ! _up_boot_step "setting fs.protected_hardlinks=1" _msb_exec_root "$_name" -- /usr/sbin/sysctl -w fs.protected_hardlinks=1; then
    echo "Error: could not set fs.protected_hardlinks=1 as guest root. Refusing to run init." >&2
    _UP_INIT_OK=false; return 0
  fi
  _up_apply_guest_file_covers "$_name" || { _UP_INIT_OK=false; return 0; }
  # cage-env as guest root (rip-cage-73qm): every shell sources it, so it is
  # root:root 0444 and the floor probe fails an agent-writable one. Host-side
  # text, like the covers above; a failed write stops init (fail closed).
  # PATH-proof (rip-cage-byfh); --keep-env because it reads CAGE_HOST_ADDR
  # from msb's sandbox environment, which env -i would strip.
  local _cage_env_text
  if ! _cage_env_text=$(cat "${SCRIPT_DIR}/share/rip-cage/guest-cage-env.sh" 2>/dev/null) \
     || ! _up_boot_step "writing cage-env" _msb_exec_root "$_name" --keep-env -- /bin/bash -c "$_cage_env_text" rc-cage-env; then
    echo "Error: could not write /etc/rip-cage/cage-env as guest root (share/rip-cage/guest-cage-env.sh). Refusing to run init." >&2
    : "${_UP_INIT_REASON:=cannot read share/rip-cage/guest-cage-env.sh. Reinstall rc.}"; _UP_INIT_OK=false; return 0
  fi
  # agent-env as guest root (rip-cage-sk79.5.6, sk79 D1): the sandbox
  # environment, root:agent 0440, for agent shells that start without it (a
  # pane a declared-user multiplexer opens through as-agent). --keep-env: it
  # reads msb's sandbox environment, which comes from the host, not from agent.
  local _agent_env_text
  if ! _agent_env_text=$(cat "${SCRIPT_DIR}/share/rip-cage/guest-agent-env.py" 2>/dev/null) \
     || [[ -z "$_agent_env_text" ]] \
     || ! _up_boot_step "writing agent-env" _msb_exec_root "$_name" --keep-env -- /usr/bin/python3 -I -c "$_agent_env_text"; then
    echo "Error: could not write /etc/rip-cage/agent-env as guest root (share/rip-cage/guest-agent-env.py). Refusing to run init." >&2
    : "${_UP_INIT_REASON:=cannot read share/rip-cage/guest-agent-env.py. Reinstall rc.}"; _UP_INIT_OK=false; return 0
  fi
  # rip-cage-sk79.3 (sk79 D3): the floor probe as agent, then own-dir as guest
  # root, then init. own-dir hands each owned_dirs[] folder of the baked boot
  # descriptor to its user, so the agent holds no ownership sudo door; the probe
  # runs first because own-dir trusts the descriptor the probe vets. Either one
  # failing stops the cage before init (fail closed). Init still runs the probe
  # as its own first act.
  # Quiet on success: init prints the probe's PASS lines moments later.
  local _probe_out _probe_rc=0
  _probe_out=$(_msb_exec "$_name" -- /bin/bash /usr/local/lib/rip-cage/floor-probe.sh 2>&1) || _probe_rc=$?
  if [[ "$_probe_rc" -ne 0 ]]; then
    _probe_out=$(printf '%s\n' "$_probe_out" | _rc_sanitize_stream | grep -v '^PASS ' || true)
    printf '%s\n' "$_probe_out" >&2
    # The reason is the last FAIL line with its detail: the probe's closing lines name no check.
    _up_set_init_reason "the floor probe" "$_probe_rc" "$(grep '^FAIL  \[' <<<"$_probe_out" || printf '%s' "$_probe_out")"
    echo "Error: the containment floor probe failed in the cage (lines above name each FAIL). Refusing to hand over folders or run init (ADR-031 D5b, fail closed)." >&2
    _UP_INIT_OK=false; return 0
  fi
  _up_apply_owned_dirs "$_name" || { _UP_INIT_OK=false; return 0; }
  log "Running init script..."
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    _up_boot_step -q "init" _msb_exec "$_name" -- /bin/bash /usr/local/bin/init-rip-cage.sh || _UP_INIT_OK=false
  else
    _rc_exec_sanitized _msb_exec "$_name" -- /bin/bash /usr/local/bin/init-rip-cage.sh || _UP_INIT_OK=false   # guest output, filtered (rip-cage-zpvb)
  fi
  [[ "$_UP_INIT_OK" == true ]] || return 0
  # The launcher (rip-cage-sk79.5.7, sk79 D1): after a successful init, as
  # guest root, start every boot-descriptor entry that declares a user,
  # dropping to that user before any of its commands runs. Host-side text, PATH-proof;
  # --keep-env only so it can read RC_MULTIPLEXER, TERM and LANG from msb's
  # sandbox environment (host-set); each user gets a fresh one. A bad
  # declaration fails the boot; a failed health check only warns.
  local _launch_text _launch_rc=0
  if ! _launch_text=$(cat "${SCRIPT_DIR}/share/rip-cage/guest-launch-declared.py" 2>/dev/null) \
     || [[ -z "$_launch_text" ]]; then
    _UP_INIT_REASON="cannot read ${SCRIPT_DIR}/share/rip-cage/guest-launch-declared.py, the launcher for declared-user entries. Reinstall rc."
    echo "Error: ${_UP_INIT_REASON}" >&2
    _UP_INIT_OK=false; return 0
  fi
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    _up_boot_step -q "starting the declared-user entries" _msb_exec_root "$_name" --keep-env -- /usr/bin/python3 -I -c "$_launch_text" || _launch_rc=$?
  else
    _rc_exec_sanitized _msb_exec_root "$_name" --keep-env -- /usr/bin/python3 -I -c "$_launch_text" || _launch_rc=$?
  fi
  if [[ "$_launch_rc" -ne 0 ]]; then
    echo "Error: starting the boot descriptor's declared-user entries failed (exit ${_launch_rc}); the line above names the entry." >&2
    _UP_INIT_OK=false
  fi
}


# _up_apply_owned_dirs NAME (rip-cage-sk79.3) — run own-dir, the text of
# share/rip-cage/guest-own-dir.py, as guest root: it hands each folder the
# cage's baked /etc/rip-cage/boot.json declares in owned_dirs[] to its user.
# Host-side text like the covers, never baked into the image. PATH-proof
# (rip-cage-byfh): env -i, fixed PATH, cwd /, /usr/bin/python3 -I, so no
# planted module or binary runs. Runs before init, when no agent process is
# alive. Returns non-zero, naming the step, when own-dir refuses or fails.
# own-dir's stderr goes to rc's stderr in both output modes, filtered (it can
# carry file names the agent chose). Its last line is the refusal: rc puts that
# in the JSON (rip-cage-5d3q), and leaves out the skip lines before it.
# Globals read: SCRIPT_DIR    Globals written: _UP_INIT_REASON
_up_apply_owned_dirs() {
  local _name="$1" _script="${SCRIPT_DIR}/share/rip-cage/guest-own-dir.py" _text _rc=0
  if ! _text=$(cat "$_script" 2>/dev/null) || [[ -z "$_text" ]]; then
    _UP_INIT_REASON="cannot read ${_script}, own-dir (hands declared folders to their users). Refusing to run init. Reinstall rc."
    echo "Error: ${_UP_INIT_REASON}" >&2
    return 1
  fi
  _up_boot_step "own-dir" _msb_exec_root "$_name" -- /usr/bin/python3 -I -c "$_text" || _rc=$?
  if [[ "$_rc" -ne 0 ]]; then
    echo "Error: own-dir refused or failed (exit ${_rc}) handing the boot descriptor's owned_dirs to their users; the line above names the entry. Refusing to run init (fail closed)." >&2
    return 1
  fi
}


# _up_apply_guest_file_covers NAME (rip-cage-849o) — cover, as guest root,
# every protected FILE inside a read-only mount (_UP_GUEST_FILE_COVERS, from
# _protected_paths_enforce), by running share/rip-cage/guest-file-covers.sh's
# text with the targets as argv. Runs on every create and every resume, after
# boot and BEFORE init, so the floor probe stays init's first act (ADR-031
# D5b) and no agent starts beside an uncovered file. The script and its list
# come from the host at each call, never from the guest. A missing script or
# any failed cover returns non-zero, and the caller stops the cage (fail
# closed). Always runs, with zero targets too, so the guest's record is
# rewritten and a stale one never survives a resume.
# Globals read: _UP_GUEST_FILE_COVERS, SCRIPT_DIR, OUTPUT_FORMAT
_up_apply_guest_file_covers() {
  local _name="$1" _script="${SCRIPT_DIR}/share/rip-cage/guest-file-covers.sh" _text _rc=0
  local -a _targets=(${_UP_GUEST_FILE_COVERS[@]+"${_UP_GUEST_FILE_COVERS[@]}"})
  if ! _text=$(cat "$_script" 2>/dev/null) || [[ -z "$_text" ]]; then
    _UP_INIT_REASON="cannot read ${_script}, the in-guest cover for protected files inside read-only mounts. Refusing to run init (ADR-031 D2, fail closed). Reinstall rc."
    echo "Error: ${_UP_INIT_REASON}" >&2
    return 1
  fi
  if [[ ${#_targets[@]} -gt 0 ]]; then
    log "Covering ${#_targets[@]} protected file(s) inside read-only mounts (in-guest; msb cannot, rip-cage-849o)..."
  fi
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    _up_boot_step -q "covering protected files" _msb_exec_root "$_name" -- /bin/bash -c "$_text" rc-cover ${_targets[@]+"${_targets[@]}"} || _rc=$?
  else
    _msb_exec_root "$_name" -- /bin/bash -c "$_text" rc-cover ${_targets[@]+"${_targets[@]}"} || _rc=$?
  fi
  [[ "$_rc" -eq 0 ]]
}


# _up_sandbox_image_ref NAME (rip-cage-i3wv) — the image TAG msb recorded at
# create (`.config.image.Oci.reference`), or empty when msb does not report
# one. The drift messages below name it next to the tag rc compared against
# ($IMAGE), so a cage created from a custom tag and resumed without RC_IMAGE
# is told which tag it came from, not just two bare digests.
_up_sandbox_image_ref() {
  _msb_inspect_json "$1" | jq -r '.config.image.Oci.reference // empty' 2>/dev/null
}

# _up_expected_image (rip-cage-80c8) — the tag a cage's image is checked
# against on resume: RC_IMAGE if set, else the cage config's own `image:`
# (the image msb boots, ADR-031 D2), else rip-cage:latest. A composed cage's
# config names its composed tag, so a plain `rc up` must compare against
# that, not the base. Sets:
#   _RC_EXPECTED_IMAGE         the tag
#   _RC_EXPECTED_IMAGE_SOURCE  where it came from, for the drift messages
_up_expected_image() {
  local _conf_img
  if [[ -n "${RC_IMAGE:-}" ]]; then
    _RC_EXPECTED_IMAGE="$RC_IMAGE"
    _RC_EXPECTED_IMAGE_SOURCE="from RC_IMAGE"
    return 0
  fi
  _conf_img=$(IMAGE="" _up_conf_image "${_UP_CAGE_CONF:-}")
  if [[ -n "$_conf_img" ]]; then
    _RC_EXPECTED_IMAGE="$_conf_img"
    _RC_EXPECTED_IMAGE_SOURCE="from this cage's config image: line"
  else
    _RC_EXPECTED_IMAGE="$IMAGE"
    _RC_EXPECTED_IMAGE_SOURCE="the default (RC_IMAGE unset, and the cage config names no image:)"
  fi
}

# _up_drift_describe NAME — sets the two message fragments the drift
# messages share (call it after _msb_image_drift_status, whose
# _RC_IMAGE_DRIFT_STORED it reads):
#   _RC_IMAGE_DRIFT_CREATED_FROM  "'<tag>' (<short digest>)", or the bare
#                                 short digest when msb names no tag
#   _RC_IMAGE_DRIFT_PIN_TAG       the RC_IMAGE value that resumes the cage on
#                                 its own image: its real tag when that differs
#                                 from the expected tag, else the <original image>
#                                 placeholder
_up_drift_describe() {
  local _name="$1" _ref
  _ref=$(_up_sandbox_image_ref "$_name" || true)
  _RC_IMAGE_DRIFT_CREATED_FROM="$_RC_IMAGE_DRIFT_STORED"
  [[ -n "$_ref" ]] && _RC_IMAGE_DRIFT_CREATED_FROM="'${_ref}' (${_RC_IMAGE_DRIFT_STORED})"
  if [[ -n "$_ref" && "$_ref" != "$_RC_EXPECTED_IMAGE" ]]; then
    _RC_IMAGE_DRIFT_PIN_TAG="$_ref"
  else
    _RC_IMAGE_DRIFT_PIN_TAG="<original image>"
  fi
}


# _up_warn_resume_version_skew NAME (rip-cage-h2hl) — WARN-ONLY. An existing
# cage whose image carries a version label different from this rc script's
# RC_VERSION is the "rc updated (brew upgrade), image never rebuilt" class:
# the digests match, so the jnvb comparator (_msb_image_drift_status) cannot
# see it, yet init re-runs on every msb resume with THIS script's logic
# against that older filesystem. Routes the label comparison _image_is_current
# makes (cli/build.sh) onto the resume branch, but reads the label from msb's
# own image cache (`msb image inspect`) -- the store the cage boots from --
# not docker's. Never pulls, builds, loads or refuses: a resume must not
# change the image, and a live agent session is never interrupted over a drift
# check (the same posture as _up_resolve_resume_image_drift_running).
#
# Fail-open choices, made on purpose (not inherited from _image_is_current):
#   - RC_VERSION == "unknown" (VERSION file absent): the skew cannot be
#     judged, and a dev checkout is exactly where it is most likely. LOUD: one
#     line saying the check could not run, so its absence is visible. (The
#     image-has-no-label case below stays silent; there is nothing to say.)
#   - no label (custom/composed image built without the base's LABEL, or msb
#     image inspect unusable): SILENT. Nothing to compare, and the cage is the
#     operator's own composition (ADR-005 D12).
# The label is read from the tag rc resumes against (_up_expected_image), with
# no msb inspect of the sandbox itself (the drift guards' call-count-sensitive
# stubs count those). When that tag is the cage's own image the label is the
# cage's; when it was rebuilt since, the digest guards (jnvb) already speak.
_up_warn_resume_version_skew() {
  local _name="$1" _ref _label
  _up_expected_image
  _ref="$_RC_EXPECTED_IMAGE"
  _label=$(msb image inspect "$_ref" --format json 2>/dev/null \
    | jq -r '.config.labels["org.opencontainers.image.version"] // empty' 2>/dev/null) || true
  [[ -n "$_label" ]] || return 0
  if [[ "$RC_VERSION" == "unknown" ]]; then
    echo "Warning: version skew check skipped for ${_name} -- this rc script's version is unknown (no VERSION file), so it cannot be compared with the cage image's version ${_label}. If rc was updated without 'rc build', resume may fail." >&2
    return 0
  fi
  [[ "$_label" == "$RC_VERSION" ]] && return 0
  echo "Warning: version skew -- cage ${_name}'s image '${_ref}' is version ${_label}, but this rc script is ${RC_VERSION}. Resume runs this rc's init against the older image and may fail; run: rc build, then rc up --replace ${2:-<project>}." >&2
  return 0
}

# _up_resolve_resume_image_drift_stopped (rip-cage-jnvb / D-b, D-f) — abort
# loud BEFORE msb start when the stopped container's pinned image drifted
# from (or the current image is missing relative to) the expected image.
# Slotted with the other _up_resolve_resume_* guards, ahead of each msb start
# in cmd_up's stopped branch. No auto-destroy/auto-recreate: abort-loud matches
# the label-lock guard family (ADR-021 D4a/D5). Resume must NEVER itself
# trigger a pull/build -- this function only compares and aborts/returns, it
# never calls _pull_or_build.
# _up_resolve_resume_image_drift_stopped NAME PATH [CONVERGE_FOLLOWS]
#
# CONVERGE_FOLLOWS ("true") says a cold-recreate is about to run. That changes
# what "drift" means, not whether the other failures matter:
#   status 1 (stale image)  -- the recreate lands on the CURRENT image, which
#                              is the repair this guard used to tell the
#                              operator to run by hand. Return 0 and let it.
#   status 2 (image absent) -- a recreate cannot conjure an image. Still abort.
#   status 3 (inspect fail) -- still abort; nothing is verifiable.
# Without this split, making converge unconditional (ADR-031 D3) would have
# swallowed the absent-image diagnostic and failed later, at `msb create`,
# with a worse message.
_up_resolve_resume_image_drift_stopped() {
  local _name="$1" _path="$2" _converge_follows="${3:-false}"
  local _status=0
  # `|| _status=$?` (not a bare call + separate `$?` read) — under set -e,
  # a plain non-conditional statement that returns non-zero aborts the
  # script right there, before `_status=$?` ever runs.
  _up_expected_image
  local _exp="$_RC_EXPECTED_IMAGE" _exp_src="$_RC_EXPECTED_IMAGE_SOURCE"
  _msb_image_drift_status "$_name" "$_exp" || _status=$?
  [[ "$_status" -eq 0 ]] && return 0

  if [[ "$_status" -eq 3 ]]; then
    # Container-inspect itself failed. Unchanged from the pre-M2-hardening
    # behavior (this used to live inline in the comparator) — the stopped
    # path still has no safe default here and aborts, matching every sibling
    # _up_resolve_resume_* resolver's msb-inspect-failure idiom.
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      json_error "msb inspect failed for $_name" "MSB_ERROR"
    fi
    echo "Error: msb inspect failed for $_name (is msb reachable?)" >&2
    exit 1
  fi

  _up_drift_describe "$_name"
  local _created_from="$_RC_IMAGE_DRIFT_CREATED_FROM" _pin_tag="$_RC_IMAGE_DRIFT_PIN_TAG"

  if [[ "$_status" -eq 2 ]]; then
    # rip-cage-syzk (point 3): reachable from the same stranded-cage incident
    # as the stale-image abort below, so it must name the volume cost of the
    # rc destroy remedy too (R11).
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      json_error "Current image '${_exp}' (${_exp_src}) not found — cannot verify container ${_name} (created from ${_created_from}) is compatible with it. Run: rc build (then retry rc up ${_path}), or re-run with the RC_IMAGE this cage was created from (RC_IMAGE=${_pin_tag} rc up ${_path}), or rc destroy ${_name} && rc up ${_path} (deletes this cage's rc-state-${_name} and rc-history-${_name} volumes)." "RESUME_IMAGE_NOT_FOUND"
    fi
    echo "Error: current image '${_exp}' (${_exp_src}) not found — cannot verify container ${_name} (created from ${_created_from}) is compatible with it." >&2
    echo "       Resuming would risk running mismatched resume logic against this container's filesystem (ADR-001: no safe default when compatibility is unverifiable)." >&2
    echo "       Options:" >&2
    echo "         rc build                                    (build the image, then retry: rc up ${_path})" >&2
    echo "         RC_IMAGE=${_pin_tag} rc up ${_path}    (if this cage was created from a custom-pinned image)" >&2
    echo "         rc destroy ${_name} && rc up ${_path}        (recreate from scratch — deletes this cage's rc-state-${_name} and rc-history-${_name} volumes)" >&2
    exit 1
  fi

  if [[ "$_converge_follows" == "true" ]]; then
    log "Notice: ${_name} was created from a now-stale image; the cold-recreate below moves it onto the current one."
    return 0
  fi

  # _status == 1: mismatch. rip-cage-syzk (point 4) pointed this at the
  # volume-preserving repair rather than the old destroy-then-up dance;
  # rip-cage-ely4.10 repoints it again, onto `rc up --replace`, which is where
  # `rc reload` folded (ADR-031 D3). The custom-pinned-cage escape stays a
  # plain `rc up` invocation: with the original image there is no drift, so a
  # recreate would be work for nothing.
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    json_error "Container ${_name} was created from image ${_created_from} but rc compared it against '${_exp}' (${_RC_IMAGE_DRIFT_CURRENT}) — ${_exp_src} — rc up refuses to blind-resume a container pinned to a stale image. Run: rc up --replace ${_path} (moves the cage onto the image its config names; named volumes and host mounts survive, only the guest's ephemeral overlay does not); or if this cage was intentionally created from a custom image, re-run rc up with the same RC_IMAGE it was created with." "IMAGE_DRIFT_STALE_CONTAINER"
  fi
  echo "Error: container ${_name} was created from image ${_created_from}, but rc compared it against '${_exp}' (${_RC_IMAGE_DRIFT_CURRENT}) — ${_exp_src}." >&2
  echo "       rc up refuses to blind-resume a container pinned to a stale image — a rebuilt image's resume logic (e.g. mediator init) can crash against this container's older filesystem." >&2
  echo "       Run:" >&2
  echo "         rc up --replace ${_path}" >&2
  echo "       (moves the cage onto the current image; named volumes rc-state-${_name}/rc-history-${_name} and host mounts survive -- only the guest's ephemeral overlay does not)" >&2
  echo "       If this cage was intentionally created from a custom-pinned image, re-run rc up with the same RC_IMAGE it was created with instead:" >&2
  echo "         RC_IMAGE=${_pin_tag} rc up ${_path}" >&2
  exit 1
}


# _up_resolve_resume_image_drift_running (rip-cage-jnvb / D-c) — warn-only on
# a running container with a drifted image, then proceed. The running branch
# never calls the init script or msb start on resume (it only execs into
# the container's OWN filesystem) — no crash path exists here, so
# refusing attach would interrupt a live agent session for no safety benefit
# (ADR-002 D5 autonomy).
#
# Post-review M2 hardening: ALL non-zero comparator statuses — including 3
# (the container's own msb-inspect call failed, e.g. a transient error or
# a TOCTOU race where the container vanished between cmd_up's state-check
# and this guard) — are warn-and-proceed here, never abort. A live agent
# session must not be interrupted just because the drift check itself
# couldn't be verified; that's a strictly weaker signal than a confirmed
# mismatch, so it cannot warrant a stronger (abort) response than mismatch
# already gets on this branch.
# Parameters: $1 name, $2 path
_up_resolve_resume_image_drift_running() {
  local _name="$1" _path="$2"
  local _status=0
  _up_expected_image
  local _exp="$_RC_EXPECTED_IMAGE" _exp_src="$_RC_EXPECTED_IMAGE_SOURCE"
  _msb_image_drift_status "$_name" "$_exp" || _status=$?
  [[ "$_status" -eq 0 ]] && return 0

  if [[ "$_status" -eq 3 ]]; then
    echo "Warning: could not verify container ${_name}'s image (msb inspect failed) — skipping the image-drift check for this attach." >&2
    return 0
  fi

  if [[ "$_status" -eq 2 ]]; then
    echo "Warning: current image '${_exp}' (${_exp_src}) not found — cannot verify container ${_name} is running the expected image (run: rc build)." >&2
    return 0
  fi

  # rip-cage-syzk (point 4): a running cage is never auto-recreated implicitly
  # (ADR-029 D4), so its own image drift has no in-place repair. rip-cage-ely4.10
  # repoints the remedy off the retired `rc down && rc reload` pair onto the one
  # verb that now names the recreate out loud.
  _up_drift_describe "$_name"
  echo "Warning: container ${_name} is running an older image (created from ${_RC_IMAGE_DRIFT_CREATED_FROM}, compared against '${_exp}' (${_RC_IMAGE_DRIFT_CURRENT}), ${_exp_src}) — the last 'rc build' will not apply until: rc up --replace ${_path} (or, if intentionally pinned, re-run with the RC_IMAGE this cage was created with: RC_IMAGE=${_RC_IMAGE_DRIFT_PIN_TAG} rc up ${_path})." >&2
  return 0
}


# _up_resolve_mount_source_path SPEC
#
# rip-cage-6v34.7: msb >= 0.6.16 REFUSES any bind mount whose HOST source
# path traverses a symlink. The guest dies at boot stage `mount` with
# `mount <tag>: Not a directory (os error 20)` — a message that names the
# GUEST mount point (the tag hashes the guest path), so it never points at
# the host path that is actually at fault. Measured on 0.6.18: the same
# guest target with host `~/.cache/rc-t/link/d1` (a symlink) fails and with
# `~/.cache/rc-t/real/d1` boots clean.
#
# On macOS this bites any workspace or $HOME under `mktemp -d`, because
# `/var` is a symlink to `/private/var`.
#
# Takes a `SRC:DST[:OPTIONS]` spec, echoes it back with SRC replaced by its
# physical path. Two cases are deliberately left alone:
#
#   NAMED VOLUMES — a SRC with no leading `/` is an msb volume name
#     (rc-state-*, rc-history-*, rc-mise-cache-*), not a host path.
#   SRC == DST — a mirror mount (a host-absolute path AT THAT SAME PATH inside
#     the cage, such as the .git pins, or a skill-symlink parent the operator's
#     config declares). Rewriting only the source half would silently break
#     that pairing, so the spec is passed through unchanged and msb's own
#     error stands.
#
# Whoever appends a computed -v row calls this on the spec it has already
# validated, so it cannot widen what rc admits. It changes how an
# already-admitted inode is NAMED to msb, not which inode is mounted.
#
# `cd && pwd -P` is the bash-3.2-portable resolver (BSD realpath has no -m,
# and ADR-008 D5 is FIRM on bash 3.2).
_up_resolve_mount_source_path() {
  local _spec="$1"
  case "$_spec" in
    /*) ;;
    *) printf '%s' "$_spec"; return 0 ;;
  esac

  local _src="${_spec%%:*}"
  local _rest="${_spec#*:}"
  # No `:` at all (not a valid mount spec) — hand it back untouched.
  if [[ "$_rest" == "$_spec" ]]; then
    printf '%s' "$_spec"
    return 0
  fi

  # SRC == DST: host-absolute projection mount, see the note above.
  if [[ "$_rest" == "$_src" || "$_rest" == "${_src}:"* ]]; then
    printf '%s' "$_spec"
    return 0
  fi

  local _real=""
  if [[ -d "$_src" ]]; then
    _real=$(cd "$_src" 2>/dev/null && pwd -P) || _real=""
  elif [[ -e "$_src" ]]; then
    local _dir _base
    _dir=$(cd "$(dirname "$_src")" 2>/dev/null && pwd -P) || _dir=""
    _base=$(basename "$_src")
    [[ -n "$_dir" ]] && _real="${_dir}/${_base}"
  fi

  # Source absent or unresolvable: emit it verbatim so msb reports the real
  # condition rather than rc swallowing it (ADR-001 fail-loud).
  if [[ -z "$_real" ]]; then
    printf '%s' "$_spec"
    return 0
  fi

  printf '%s' "${_real}:${_rest}"
}


# _up_prepare_secret_env
#
# Export the cage config's `secrets:` credentials from the host-side secrets
# files, shared by create (_up_start_container) and resume. msb re-resolves
# every secret binding from the host env at EVERY sandbox start, so a resume
# in a fresh `rc up` process needs the same exports as create.
#
# This export step checks nothing: a conf secret with no host variable and no
# secrets file fails loud at msb boot, naming it (see
# _up_prepare_conf_secret_env). The one secret preflight on this path is
# _up_check_conf_secrets, which cmd_up runs earlier.
# MUST run in the caller's shell, never via $(...), or the exports are lost.
# Always returns 0: an unexportable secret is msb's to report, not rc's.
_up_prepare_secret_env() {
  _up_prepare_conf_secret_env "${_UP_CAGE_CONF}"
  return 0
}


# _probe_tcp HOST PORT — returns 0 if TCP connection succeeds within 1s, non-zero otherwise.
# Uses bash /dev/tcp — no nc or timeout(1) dependency (macOS bash 3.2 compat).
_probe_tcp() {
  local host=$1 port=$2
  (
    exec 3<>/dev/tcp/"$host"/"$port"
  ) 2>/dev/null &
  local pid=$!
  ( sleep 1; kill "$pid" 2>/dev/null ) 2>/dev/null &
  local killer=$!
  wait "$pid" 2>/dev/null
  local rc=$?
  kill "$killer" 2>/dev/null
  return "$rc"
}


# _bd_dolt_port_inject_arg DOLT_PORT_FILE
#
# Validates .beads/dolt-server.port content BEFORE it is used to build the
# BEADS_DOLT_SERVER_PORT env-injection arg (rc:~1891 residual, rip-cage-a0h
# item (a) — ADR-007 D8 rescope). Mirrors the validation predicate already
# used by the host preflight (_bd_host_preflight, cli/up.sh) for consistency:
# an integer in 1-65535.
#
# On missing file: emits nothing (existing behavior — no file, no injection).
# On valid content: echoes "BEADS_DOLT_SERVER_PORT=<port>" to stdout.
# On invalid content (non-integer / out-of-range): emits NOTHING to stdout
# (caller skips the -e injection) and warns to stderr naming the file and the
# expected format — never exits non-zero (ADR-007 D8 warn-not-fail; bd is
# optional and must never block the container). Warning goes straight to
# stderr (not log()) so stdout stays clean for the `-e "$(...)"` capture
# pattern at the call site.
_bd_dolt_port_inject_arg() {
  local dolt_port_file="$1"
  [[ -f "$dolt_port_file" ]] || return 0
  local val
  val=$(cat "$dolt_port_file")
  if ! [[ "$val" =~ ^[0-9]+$ ]] || (( val <= 0 || val >= 65536 )); then
    echo "Warning: ${dolt_port_file} contains invalid content (expected an integer port 1-65535) — skipping BEADS_DOLT_SERVER_PORT env injection." >&2
    return 0
  fi
  echo "BEADS_DOLT_SERVER_PORT=${val}"
}


# _bd_host_preflight BEADS_DIR DOLT_MODE
#
# Logs a warning via log() when the host Dolt server's port file is missing, corrupt
# or stale; silent when healthy or the mode is embedded/unset. Always returns 0
# (warn-and-continue per ADR-007 D8).
_bd_host_preflight() {
  local beads_dir=$1
  local dolt_mode=$2

  # Skip entirely for embedded/unset
  if [[ "$dolt_mode" == "embedded" ]] || [[ -z "$dolt_mode" ]]; then
    return 0
  fi

  local port_file="${beads_dir}/dolt-server.port"

  # Case A: port file missing
  if [[ ! -f "$port_file" ]]; then
    log "Warning: beads server-mode enabled but .beads/dolt-server.port is missing.
  Likely cause: bd server has not been started yet in this project (or has never started successfully).
  Fix: on the host, run \`bd dolt start\` in $(dirname "$beads_dir")
  If that fails with \"database locked\", a stale dolt process is holding the lock.
  Check with: lsof -iTCP -sTCP:LISTEN -P -n | grep dolt
  Then kill the wedged PID and retry.
Continuing anyway — bd calls inside the container will fail until resolved."
    return 0
  fi

  # Read and validate port content
  local port
  port=$(cat "$port_file")

  # Case C: corrupt — empty, non-numeric, zero, or out of range
  if ! [[ "$port" =~ ^[0-9]+$ ]] || (( port <= 0 || port >= 65536 )); then
    log "Warning: .beads/dolt-server.port contains invalid content (expected a port number).
  Likely cause: interrupted write, disk issue, or a non-bd writer touched the file.
  Fix: on the host, delete the file and re-run \`bd dolt start\` in $(dirname "$beads_dir"):
    rm \"${beads_dir}/dolt-server.port\"
    bd dolt start
Continuing anyway — bd calls inside the container will fail until resolved."
    return 0
  fi

  # Case B: port present and valid, but nothing listening
  if ! _probe_tcp "127.0.0.1" "$port"; then
    log "Warning: .beads/dolt-server.port says port ${port}, but nothing is listening there.
  Likely cause: the bd server crashed or was killed; the port file is stale.
  Fix: on the host, run \`bd dolt start\` in $(dirname "$beads_dir")
  (this will rewrite the port file to the new port).
Continuing anyway — bd calls inside the container will fail until resolved."
    return 0
  fi

  return 0
}

# _up_attach_multiplexer NAME MUX PATH
#
# Attach the caller's terminal to running cage NAME through multiplexer MUX
# (the value of its rc.multiplexer label). none -> an interactive zsh;
# anything else -> the attach (or, with --new, new_session) hook resolved from
# the image's boot descriptor via _container_mux_hook_cmd. No hardcoded mux
# names (ADR-005 D12 FIRM); an undeclared mux fails loud (ADR-001). Without a
# TTY, prints how to attach instead. Reads cmd_up's rc_up_new_session and
# rc_up_session_name.
#
# Returns 1 when the hook cannot be resolved; otherwise the interactive exec's
# status.
_up_attach_multiplexer() {
  local name="$1" mux="$2" path="$3"
  case "$mux" in
    "")
      # _container_multiplexer could not read it (rip-cage-6cfa). The cage is up,
      # so only a caller that wanted the attach gets a failure.
      echo "Container $name is running, but its multiplexer could not be read from msb. Attach with: rc up $path" >&2
      if [[ -t 0 && -t 1 ]]; then return 1; fi
      ;;
    none)
      [[ -n "$rc_up_new_session" || -n "$rc_up_session_name" ]] && \
        echo "warning: --new/--session ignored under multiplexer=none" >&2
      if [[ -t 0 && -t 1 ]]; then
        _msb_exec_interactive "$name" -- zsh
      else
        echo "Container $name is running (multiplexer=none). Shell into it with: msb exec $name -- zsh" >&2
      fi
      ;;
    *)
      local hook_cmd
      if [[ -n "$rc_up_new_session" ]]; then
        hook_cmd=$(_container_mux_hook_cmd "$mux" "new_session" "$name") || return 1
        if [[ -z "$hook_cmd" ]]; then
          echo "warning: multiplexer '${mux}' has no new_session hook — falling back to attach" >&2
          hook_cmd=$(_container_mux_hook_cmd "$mux" "attach" "$name") || return 1
        fi
      else
        hook_cmd=$(_container_mux_hook_cmd "$mux" "attach" "$name") || return 1
      fi
      if [[ -z "$hook_cmd" ]]; then
        echo "Error: multiplexer '${mux}' has no attach hook declared in the boot descriptor for cage '$name'." >&2
        return 1
      fi
      # A multiplexer that declares a user (rip-cage-sk79 D4, rip-cage-sk79.5.8)
      # runs as that user, so its attach command does too: as the user, in its
      # home, under a fresh environment. The user comes from the same root read
      # as that command; D2's refusals are re-applied here against passwd, read as
      # guest root through absolute programs (agent processes are alive).
      local _mux_user _att_pw _att_u _att_a _att_lang _att_term
      local -a _att_cmd=(/bin/sh -c "$hook_cmd" rc-mux-hook "${rc_up_session_name:-}")
      _mux_user=$(_container_mux_hook_cmd "$mux" "user" "$name") || return 1
      if [[ -n "$_mux_user" ]]; then
        # shellcheck disable=SC2016  # the guest's sh expands $1, $LANG and $TERM
        if [[ ! "$_mux_user" =~ ^[a-z_][a-z0-9_-]*$ ]] \
           || ! _att_pw=$(_msb_exec_root "$name" --keep-env -- /bin/sh -c '/usr/bin/getent passwd "$1" && /usr/bin/getent passwd agent && printf "%s\n%s\n" "${LANG:-C.UTF-8}" "${TERM:-xterm-256color}"' rc-attach-user "$_mux_user" 2>/dev/null); then
          echo "Error: multiplexer '${mux}' declares user '${_mux_user}', which is not in the cage's passwd (ADR-001 fail-loud)." >&2
          return 1
        fi
        _att_u=$(sed -n 1p <<<"$_att_pw"); _att_a=$(sed -n 2p <<<"$_att_pw")
        _att_lang=$(sed -n 3p <<<"$_att_pw"); _att_term=$(sed -n 4p <<<"$_att_pw")
        local _u_uid _u_gid _u_home _u_shell _a_uid _a_gid
        IFS=: read -r _ _ _u_uid _u_gid _ _u_home _u_shell <<<"$_att_u"
        IFS=: read -r _ _ _a_uid _a_gid _ _ _ <<<"$_att_a"
        if [[ "$_mux_user" == root || "$_mux_user" == agent || "$_u_uid" == 0 || "$_u_uid" == "$_a_uid" \
              || "$_u_gid" == 0 || "$_u_gid" == "$_a_gid" ]] \
           || [[ ! "$_u_home" =~ ^/home/[^/]+$ || "$_u_home" == /home/. || "$_u_home" == /home/.. ]]; then
          echo "Error: multiplexer '${mux}' declares user '${_mux_user}' (uid ${_u_uid}, gid ${_u_gid}, home ${_u_home}), which a declared user must not be: root, agent, a shared primary group, or a home outside /home. Refusing to attach (rip-cage-sk79 D2)." >&2
          return 1
        fi
        [[ "$_att_lang" =~ ^[A-Za-z0-9._@-]+$ ]] || _att_lang=C.UTF-8
        [[ "$_att_term" =~ ^[A-Za-z0-9._+-]+$ ]] || _att_term=xterm-256color
        _att_cmd=(-u "$_mux_user" -w "$_u_home" -- /usr/bin/env -i
          "HOME=${_u_home}" "USER=${_mux_user}" "LOGNAME=${_mux_user}" "SHELL=${_u_shell}"
          "PATH=${_RC_ROOT_PATH}" "TMPDIR=${_u_home}/.rip-cage-run" "TERM=${_att_term}" "LANG=${_att_lang}"
          "${_att_cmd[@]}")
      else
        _att_cmd=(-- "${_att_cmd[@]}")
      fi
      if [[ -t 0 && -t 1 ]]; then
        # Forward --session NAME to the hook as $1 (mux-agnostic; hook may ignore if not applicable).
        _msb_exec_interactive "$name" "${_att_cmd[@]}"
      else
        echo "Container $name is running (multiplexer=${mux}). Attach from a terminal with: rc up $path" >&2
      fi
      ;;
  esac
  return $?
}



# _up_preflight_config: stage B1 of cmd_up (mount-side floor: config, protected paths, host-tool and projection checks).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_preflight_config() {
  local _conf_name
  _conf_name=$(container_name "$path")
  if [[ -z "$_conf_name" ]]; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cannot derive container name from path: $path" "PATH_INVALID"
    echo "Error: path components produce an empty container name: $path" >&2
    exit 1
  fi

  if ! _UP_CAGE_CONF=$(_up_resolve_conf "$path" "$_conf_name"); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "No readable cage config for $path" "CAGE_CONFIG_MISSING"
    exit 1
  fi

  # rip-cage-ely4.7.7: the egress floor. rc no longer generates a default-deny
  # flag (it wiped the config's own allow list), so the config has to carry
  # `network.policy: none` itself — and a config that does not is refused here,
  # in the same before-any-msb-call block, rather than booting open.
  if ! _up_check_network_policy "$_UP_CAGE_CONF"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} does not declare network.policy: none (default-deny egress is not optional, ADR-029 D2)" "NETWORK_POLICY_NOT_DENY"
    exit 1
  fi

  # rip-cage-ely4.7.2: a multiplexer the image does not carry is refused HERE,
  # in the same before-any-msb-call block as the mount-side floor, so the cage
  # never exists. See _up_check_multiplexer_available for why the check reads
  # the image's boot descriptor rather than a created cage.
  if ! _up_check_multiplexer_available "$_UP_CAGE_CONF"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Requested multiplexer '${RC_MULTIPLEXER:-none}' is not carried by the cage image — run rc build" "MULTIPLEXER_NOT_IN_IMAGE"
    exit 1
  fi

  # rip-cage-3nzx: every mount check below reads the config through
  # _protected_paths_conf_bind_mounts, which refuses a mount path holding ':'.
  # Parse once here, so that refusal carries its own code rather than the
  # first caller's, and hand the rows to each reader (rip-cage-kaqr.1).
  local _up_mount_rows
  if ! _up_mount_rows="$(_protected_paths_conf_bind_mounts "$_UP_CAGE_CONF")"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} has a mount line rc cannot read unambiguously (see stderr)" "MOUNT_PATH_AMBIGUOUS"
    exit 1
  fi

  # rip-cage-ely4.7.17 fix round 4: this used to be one combined check
  # (fix round 3) sharing CAGE_CONFIG_INSIDE_MOUNT for two different
  # refusals; split back into two calls with their own JSON error codes so a
  # caller can tell "the config sits inside its own mount" apart from "a
  # mount exposes the secrets dir".
  # Global: _host_tools_load judges its links too, at every check site.
  _UP_CONF_SPELLED=$(_up_resolve_conf "$path" "$_conf_name" spelled) || _UP_CONF_SPELLED="$_UP_CAGE_CONF"
  if ! _protected_paths_conf_outside_mounts "$_UP_CAGE_CONF" "$_up_mount_rows" "$_UP_CONF_SPELLED"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} sits inside a location it mounts into the cage (see stderr)" "CAGE_CONFIG_INSIDE_MOUNT"
    exit 1
  fi

  if ! _protected_paths_conf_rc_dir_mount "$_UP_CAGE_CONF" "$_up_mount_rows"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} gives the cage write access to the folder rc runs from (see stderr)" "RC_DIR_INSIDE_MOUNT"
    exit 1
  fi

  if ! _protected_paths_conf_secrets_dir_mount "$_UP_CAGE_CONF" "$_up_mount_rows"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} mounts the secrets directory (see stderr)" "SECRETS_DIR_INSIDE_MOUNT"
    exit 1
  fi

  # rip-cage-gt9j: the other msb --conf keys that read a host path (patches
  # copy srcs, patch_files, mounts[].disk, a host-path image) get the same
  # protected-paths refusal as a mount, before any msb call.
  if ! _protected_paths_conf_host_src_refuse "$_UP_CAGE_CONF"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} reads a protected host path through a non-mount key (see stderr)" "CONF_HOST_SRC_PROTECTED"
    exit 1
  fi

  # ADR-032 D2 / rip-cage-jdl2.3.1 -- check site 1 of three (this one runs on
  # every rc up, real and --dry-run, before any msb call). _UP_CONF_DIR is the
  # directory holding the config when --conf / RC_CAGE_CONF chose it, else ""
  # (the default projects directory is always an authority directory anyway);
  # it is exported for the computed-mount sites, which pass it to the same
  # predicate.
  if [[ -n "${_UP_CONF_FLAG:-}" || -n "${RC_CAGE_CONF:-}" ]]; then
    _UP_CONF_DIR="$(dirname "$_UP_CAGE_CONF")"
  else
    _UP_CONF_DIR=""
  fi
  export _UP_CONF_DIR
  _UP_WT_SKIP_NOTE="git inside the cage will see a broken repository until the main repo is moved out of the authority directory (the host .git file still points at a host path)"
  # (1) A config row that is, contains, or lies inside an authority directory:
  # every config, declaration or not (the state root is authority for all).
  if ! _protected_paths_conf_authority_dir_mount "$_UP_CAGE_CONF" "$_up_mount_rows" "$_UP_CONF_DIR"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} mounts an rc authority directory (see stderr)" "AUTHORITY_DIR_INSIDE_MOUNT"
    exit 1
  fi
  # (2) The declaration, when there is one: schema, config-row paths, then the
  # python3 prerequisite and the socket path length. Creates nothing; a
  # defect here exits with no msb call recorded.
  _UP_HOST_TOOLS_FILE=$(_host_tools_file "$_conf_name" "$_UP_CAGE_CONF")
  _UP_HOST_TOOLS_PRESENT=$(_host_tools_present "$_conf_name" "$_UP_CAGE_CONF")
  _UP_HOST_TOOLS_JSON=""
  if [[ "$_UP_HOST_TOOLS_PRESENT" == "present" ]]; then
    local _ht_mlist
    if ! _ht_mlist=$(mktemp "/tmp/rc-host-tools-mounts.XXXXXX"); then
      echo "Error: cannot create a temp file under /tmp for the host-tool mount list" >&2
      exit 1
    fi
    printf '%s\n' "$_up_mount_rows" | cut -f1 >>"$_ht_mlist"
    if ! _UP_HOST_TOOLS_JSON=$(_host_tools_load "$_UP_HOST_TOOLS_FILE" "$_ht_mlist"); then
      rm -f "$_ht_mlist"
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool declaration ${_UP_HOST_TOOLS_FILE} refused (see stderr)" "HOST_TOOLS_DECL_REFUSED"
      exit 1
    fi
    if ! _rc_python3_check "$_ht_mlist"; then
      rm -f "$_ht_mlist"
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "python3 is missing, unusable, or inside a cage mount (see stderr)" "PYTHON3_UNUSABLE"
      exit 1
    fi
    rm -f "$_ht_mlist"
    if ! _rc_socket_path_check "$_conf_name"; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "The host-tool socket path exceeds the platform limit; set a shorter RC_STATE_DIR" "STATE_DIR_SOCKET_PATH"
      exit 1
    fi
  fi

  # The secret gate -- refused here, same before-any-msb-call floor, when the
  # config declares a secret that is not available (see _up_check_conf_secrets
  # for why this runs under --dry-run too).
  if ! _up_check_conf_secrets "$_UP_CAGE_CONF"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} declares a secret that is not available -- run 'rc auth'" "AUTH_SECRET_INVALID"
    exit 1
  fi

  # rip-cage-n7kw.16.3: the rows are kept for the create path, which reads the
  # image's state declarations (tools[].state), warns and pre-creates.
  _UP_MOUNT_ROWS="$_up_mount_rows"
  _UP_MOUNT_SOURCES_DEFERRED=""

  # rip-cage-n7kw.16.2: the projection-rows list the two projection warnings
  # below read. A missing or malformed list refuses (fail closed, before any
  # msb call) rather than silently offering nothing.
  if ! _UP_PROJECTION_ROWS=$(_up_projection_rows_load); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "The projection-rows list is missing or malformed -- see stderr" "PROJECTION_ROWS_INVALID"
    exit 1
  fi

  # rip-cage-1spv: the host pieces rc used to project itself are config rows
  # now. A row whose host source is absent is REFUSED (msb would fail the boot
  # naming only a hash); a host piece or link no row reaches is WARNED, with
  # the exact line to add. All before any msb call, under --dry-run too.
  if ! _up_check_mount_sources "$_UP_CAGE_CONF" "$_up_mount_rows" "$_conf_name" "$path"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} has mount row(s) whose host source does not exist: ${_UP_ABSENT_SOURCES_SUMMARY:-see stderr}" "MOUNT_SOURCE_ABSENT"
    exit 1
  fi

  # ADR-002 D11: classify every repo nested below a read-write mount once (hide
  # or skip), refuse the mounts that would defeat a hide, and hand the result
  # to both enforcers below as an argument (they run inside $(...)).
  local _up_repo_class
  if ! _up_repo_class="$(_git_classify_repos "$_UP_CAGE_CONF" "$_up_mount_rows")"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Nested-repo check refused the cage config ${_UP_CAGE_CONF}: $(_up_refusal_reason _git_classify_repos "$_UP_CAGE_CONF" "$_up_mount_rows")" "NESTED_REPO_REFUSED"
    exit 1
  fi
  # Held for the mounts rc generates itself (_up_drop_hidden_create_flags).
  _UP_REPO_CLASS="$_up_repo_class"

  # rip-cage-1spv: the two warnings of the projection check run here, after the
  # hide classification, so a row they suggest is never one the classifier
  # would refuse (a target inside a hidden repo).
  _up_warn_missing_projection_rows "$_UP_CAGE_CONF" "$_up_mount_rows"
  _up_warn_uncovered_symlinks "$_UP_CAGE_CONF" "$_up_mount_rows"
  # rip-cage-p4ss.13: the shared pre-p4ss.2 mise volume still boots silently; name the rename.
  if grep -Eq '^[[:space:]]*-[[:space:]]*named:[[:space:]]*["'"'"']?rc-mise-cache["'"'"']?[[:space:]]*(#.*)?$' "$_UP_CAGE_CONF" 2>/dev/null; then
    echo "Warning: cage config ${_UP_CAGE_CONF} mounts the retired shared volume 'rc-mise-cache': every cage with that row shares one writable tool cache, a cross-cage channel (rip-cage-p4ss.2, ADR-015 D2). Rename the row to 'rc-mise-cache-<cage-name>' (the shipped template's form), then rc up --replace." >&2
  fi

  # The covers this produces are appended to the create argv; a refusal here
  # exits non-zero with nothing spawned.
  local _covers_out
  # Global: the covers for the mounts rc generates itself use the same file.
  _PP_COVER_KEY="${_conf_name}.$(printf '%s' "$path" | cksum | cut -d' ' -f1)"
  if ! _covers_out=$(_protected_paths_enforce "$_UP_CAGE_CONF" "$_up_mount_rows" "$_up_repo_class"); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Protected-paths check refused the cage config ${_UP_CAGE_CONF}" "PROTECTED_PATH_REFUSED"
    exit 1
  fi
  # A "--rc-guest-file-cover GUEST" pair is a protected file inside a
  # read-only mount, which msb cannot cover (rip-cage-849o): it never reaches
  # the msb argv, and _up_init_container covers it in-guest before init.
  _UP_PROTECTED_COVERS=()
  _UP_GUEST_FILE_COVERS=()
  if [[ -n "$_covers_out" ]]; then
    local _cover_line _cover_guest_next=false
    while IFS= read -r _cover_line; do
      if [[ "$_cover_guest_next" == true ]]; then
        _UP_GUEST_FILE_COVERS+=("$_cover_line")
        _cover_guest_next=false
      elif [[ "$_cover_line" == "--rc-guest-file-cover" ]]; then
        _cover_guest_next=true
      else
        _UP_PROTECTED_COVERS+=("$_cover_line")
      fi
    done <<< "$_covers_out"
  fi

  # ADR-002 D11: every repo in a rw config mount gets its .git pinned and its
  # config, info and hooks read-only, so a guest cannot write a command the
  # host's git runs (rip-cage-rsh9.2). Same before-any-msb-call floor.
  local _git_covers_out
  if ! _git_covers_out=$(_git_exec_covers "$_UP_CAGE_CONF" "$_up_mount_rows" "$_up_repo_class"); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Git config cover refused the cage config ${_UP_CAGE_CONF}: $(_up_refusal_reason _git_exec_covers "$_UP_CAGE_CONF" "$_up_mount_rows" "$_up_repo_class")" "GIT_COVER_REFUSED"
    exit 1
  fi
  # A "--rc-beads ENTRY" pair is a .beads directory (rip-cage-p4ss.14), held for
  # _up_build_msb_create_argv: it never reaches the msb argv as is.
  # So is a "--rc-above PLACE" pair, whose parent folders get pins there
  # (rip-cage-p4ss.17).
  _UP_BEADS_DIRS=()
  _UP_GIT_ABOVE=""
  if [[ -n "$_git_covers_out" ]]; then
    local _cover_held=""
    while IFS= read -r _cover_line; do
      case "$_cover_held" in
        --rc-beads) _UP_BEADS_DIRS+=("$_cover_line"); _cover_held=""; continue ;;
        --rc-above) _UP_GIT_ABOVE+="$_cover_line"$'\n'; _cover_held=""; continue ;;
      esac
      case "$_cover_line" in
        --rc-beads|--rc-above) _cover_held="$_cover_line" ;;
        *) _UP_PROTECTED_COVERS+=("$_cover_line") ;;
      esac
    done <<< "$_git_covers_out"
  fi
  _up_load_config_locks "$_UP_CAGE_CONF" "$_up_mount_rows" "$_up_repo_class" "$path"
}

# --------------------------------------------------------------------------
# Config locks (ADR-002 D11, rip-cage-p4ss.3): project config files that a
# program on the host runs commands from by itself, made read-only at the root
# of every read-write mount. Which files is data: the `lock` lines of the
# agent-config-paths list.
#
# _up_scan_config_locks CONF ROWS CLASS PATH COVERED
#
# For each lock path that exists at the root of a read-write mount, print msb
# argv tokens, one per line:
#   -v HOST:GUEST      a PIN on each folder between the root and the path: a
#                      mount point cannot be renamed, so the guest cannot move
#                      the folder away and put its own in place (measured: EBUSY)
#   -v HOST:GUEST:ro   the file, or the whole folder for a `lock DIR/` line
# msb mounts by depth, not argv order (measured, 0.8.5), so a mount or cover
# below one of these stays visible.
#
# What cannot be locked is printed as a pair, never an msb token:
#   --rc-lock-open ROOT<TAB>PATH   absent. A mount needs its target to exist, and rc makes
#                         no file in a project, so the guest can create it.
#                         Printed only for a project: the mount PATH is in, or
#                         one with a .git at its root
#   --rc-lock-odd ROOT<TAB>PATH    a symlink (the guest can replace the link itself), the
#                         wrong type, or a ':' in the path (msb has no escape)
#   --rc-lock-view HOST<TAB>GUEST<TAB>PATHS   a read-write line of the config whose
#                         source is a lock path, or a folder holding some, of another
#                         read-write mount: at GUEST they stay writable, which is
#                         the operator's choice. A line for something inside a
#                         locked folder is not reported
#
# A mount root that also lies inside another read-write mount is locked at that
# second guest path too, or the outer view would undo the lock. There every
# folder from the outer mount down to that root is pinned as well: the guest
# could move one away and build the same host path again with its own files.
# No pin is printed at or under a folder that is locked read-only in that view.
# Left alone: anything at or under a guest path in COVERED (newline-separated:
# protected-paths covers), a hidden or skipped repo, or a deeper line of the
# operator's own config, which owns its subtree.
# NOT locked: a listed file in a plain subfolder (ADR-024 residual).
# --------------------------------------------------------------------------
_up_scan_config_locks() {
  local _conf="$1" _rows="$2" _path="$4" _covers="$5" _tbl _locks _targets _owned _seen=$'\n' _held="" _ro=""
  _tbl=$(_agent_config_paths_load) || return 1
  _locks=$(printf '%s\n' "${_tbl}" | awk -F'\t' '$1 == "lock" { print $2 }')
  [[ -n "${_locks}" && -n "${_rows}" ]] || return 0
  _targets="$(_protected_paths_conf_targets "${_conf}" | cut -f2)" || return 1
  _owned="$5"$'\n'"$(_git_class_guests hide "$3")"$'\n'"$(_git_class_guests skip "$3")"

  local _host _guest _mode _phys _g2 _p2 _report _roots="" _files="" _l _names
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -n "${_host}" && "${_mode}" != "ro" ]] || continue
    if [[ -d "${_host}" ]]; then
      _roots+="$(cd -P "${_host}" 2>/dev/null && pwd -P)"$'\t'"${_guest%/}"$'\n'
    elif [[ -f "${_host}" ]]; then
      _files+="$(cd -P "$(dirname "${_host}")" 2>/dev/null && pwd -P)/${_host##*/}"$'\t'"${_guest%/}"$'\n'
    fi
  done <<< "${_rows}"

  while IFS=$'\t' read -r _phys _guest; do
    [[ -n "${_phys}" ]] || continue
    _report=""
    [[ "${_path%/}/" == "${_phys%/}/"* || -e "${_phys}/.git" ]] && _report=1
    _up_scan_config_locks_at "${_phys%/}" "${_guest}" "${_guest}" || return 1
    _report=""
    while IFS=$'\t' read -r _p2 _g2; do
      [[ -n "${_p2}" && "${_p2}" == "${_phys%/}/"* ]] || continue
      _up_scan_config_locks_at "${_p2}" "${_guest}/${_p2#"${_phys%/}/"}" "${_guest}" "${_phys%/}" || return 1
    done <<< "${_roots}"
    while IFS=$'\t' read -r _p2 _g2; do
      [[ -n "${_p2}" && "${_p2}" == "${_phys%/}/"* ]] || continue
      _names=""
      while IFS= read -r _l; do
        _l="${_l%/}"
        [[ "${_phys%/}/${_l}/" == "${_p2}/"* && -e "${_phys%/}/${_l}" && ! -L "${_phys%/}/${_l}" ]] && _names+=" ${_l}"
      done <<< "${_locks}"
      [[ -z "${_names}" ]] || _up_scan_config_locks_once --rc-lock-view "${_p2}"$'\t'"${_g2}"$'\t'"${_names}"
    done <<< "${_roots}${_files}"
  done <<< "${_roots}"
  # Last, when every read-only path is known: one may come from a later root.
  _up_scan_config_locks_pins "${_held}"
}

# _up_scan_config_locks_at HOST GUEST VIEW [OUTER] -- the locks of one root HOST seen at
# GUEST, through the mount whose target is VIEW. OUTER is that mount's host folder
# when HOST lies below it: with anything locked or covered here, each folder from
# OUTER down to HOST is pinned. Reads _locks, _targets, _owned, _covers and
# _report, keeps _seen, and adds its pins to _held and its read-only guest paths to
# _ro, all in _up_scan_config_locks.
_up_scan_config_locks_at() {
  local _h="$1" _g="$2" _t _shadow="${_owned}"$'\n' _l _dir _rel _cur _rest _odd _pins _above=""
  while IFS= read -r _t; do
    [[ -n "${_t}" && "${_t%/}" == "$3/"* ]] && _shadow+="${_t%/}"$'\n'
  done <<< "${_targets}"
  # All of this view is someone else's: a pin here would lay HOST over it.
  _git_at_or_under "${_g}" "${_shadow}" && return 0
  if [[ -n "${4:-}" ]]; then
    _cur="$4" _rest="${_h#"$4"/}/"
    while [[ -n "${_rest}" ]]; do
      _cur+="/${_rest%%/*}"; _rest="${_rest#*/}"
      _above+="${_cur}:$3${_cur#"$4"}"$'\n'
    done
  fi
  while IFS= read -r _l; do
    _dir=""; [[ "${_l}" == */ ]] && _dir=1
    _rel="${_l%/}"
    if _git_at_or_under "${_g}/${_rel}" "${_shadow}"; then
      # A protected-paths cover on the path itself needs the pins as a lock does.
      _git_set_has "${_g}/${_rel}" "${_covers}" && _held+="${_above}"
      continue
    fi
    # Walk down from the root: each folder on the way must be a real one.
    _cur="" _rest="${_rel}" _odd="" _pins=""
    while [[ "${_rest}" == */* ]]; do
      _cur+="/${_rest%%/*}"; _rest="${_rest#*/}"
      if [[ -L "${_h}${_cur}" || ( -e "${_h}${_cur}" && ! -d "${_h}${_cur}" ) ]]; then _odd="${_h}${_cur}"; break; fi
      _pins+="${_h}${_cur}:${_g}${_cur}"$'\n'
    done
    _cur="${_h}/${_rel}"
    if [[ -z "${_odd}" ]]; then
      if [[ -L "${_cur}" ]]; then _odd="${_cur}"
      elif [[ ! -e "${_cur}" ]]; then
        [[ -n "${_report}" ]] && _up_scan_config_locks_once --rc-lock-open "${_h}"$'\t'"${_rel}"
        continue
      elif [[ -n "${_dir}" && ! -d "${_cur}" ]] || [[ -z "${_dir}" && ! -f "${_cur}" ]] || [[ "${_cur}${_g}" == *:* ]]; then
        _odd="${_cur}"
      fi
    fi
    if [[ -n "${_odd}" ]]; then _up_scan_config_locks_once --rc-lock-odd "${_h}"$'\t'"${_odd#"${_h}/"}"; continue; fi
    _held+="${_above}${_pins}"
    _ro+="${_g}/${_rel}"$'\n'
    _up_scan_config_locks_once -v "${_cur}:${_g}/${_rel}:ro"
  done <<< "${_locks}"
  return 0
}

# _up_scan_config_locks_pins SPECS -- print each HOST:GUEST line as a pin, unless
# GUEST is at or under a path in _ro: a pin is writable, so it would reopen that
# folder. A line of the operator's own (_targets) below the locked folder starts a
# writable view of its own, where pins are still needed.
_up_scan_config_locks_pins() {
  local _s
  while IFS= read -r _s; do
    [[ -n "${_s}" ]] || continue
    _up_in_config_lock "${_s##*:}" "${_ro}" "${_targets}" || _up_scan_config_locks_once -v "${_s}"
  done <<< "$1"
  return 0
}

# _up_in_config_lock GUEST LOCKED TARGETS -- true when GUEST is at or under one of
# LOCKED (guest paths rc makes read-only) and no line of the operator's own config
# (TARGETS) below that one opens it again.
_up_in_config_lock() {
  local _r _t _own
  while IFS= read -r _r; do
    _git_at_or_under "$1" "${_r}" || continue
    _own=""
    while IFS= read -r _t; do
      [[ "${_t%/}" == "${_r}/"* ]] && _own+="${_t%/}"$'\n'
    done <<< "$3"
    _git_at_or_under "$1" "${_own}" || return 0
  done <<< "$2"
  return 1
}

# _up_locked_guests -- the guest paths of _UP_CONFIG_LOCKS (HOST:GUEST:ro), one per line.
_up_locked_guests() {
  sed -n 's/:ro$//; s/.*://p' <<< "${_UP_CONFIG_LOCKS:-}"
}

# _up_drop_locked_pins CONF -- rip-cage-p4ss.19: the .git and .beads mounts were
# worked out before the locks were known. Drop each writable one inside a locked
# folder, which would reopen that part. A .beads there is read-only already: no
# mount and no file created, but a symlink there is still refused, because what it
# leads to may be writable.
_up_drop_locked_pins() {
  local _i _v _locked _targets _kept=()
  _locked=$(_up_locked_guests)
  [[ -n "$_locked" ]] || return 0
  _targets="$(_protected_paths_conf_targets "$1" | cut -f2)" || return 1
  for ((_i = 0; _i < ${#_UP_PROTECTED_COVERS[@]}; _i++)); do
    _v="${_UP_PROTECTED_COVERS[_i+1]:-}"
    if [[ "${_UP_PROTECTED_COVERS[_i]}" == "-v" && "$_v" != *:ro ]] && _up_in_config_lock "${_v#*:}" "$_locked" "$_targets"; then
      _i=$((_i + 1))
      continue
    fi
    _kept+=("${_UP_PROTECTED_COVERS[_i]}")
  done
  _UP_PROTECTED_COVERS=("${_kept[@]+"${_kept[@]}"}")
  _kept=()
  for _v in ${_UP_BEADS_DIRS[@]+"${_UP_BEADS_DIRS[@]}"}; do
    if _up_in_config_lock "${_v##*$'\t'}" "$_locked" "$_targets"; then
      case "$_v" in
        full$'\t'*|mount$'\t'*) _v="locked"$'\t'"${_v#*$'\t'}" ;;
        ro$'\t'*) continue ;;
      esac
    fi
    _kept+=("$_v")
  done
  _UP_BEADS_DIRS=(${_kept[@]+"${_kept[@]}"})
}

# _up_scan_config_locks_once TOKEN VALUE -- print the pair unless VALUE was printed already.
_up_scan_config_locks_once() {
  [[ "${_seen}" == *$'\n'"$2"$'\n'* ]] && return 0
  _seen+="$2"$'\n'
  printf '%s\n' "$1" "$2"
}

# _up_load_config_locks CONF ROWS CLASS PATH -- rip-cage-p4ss.3 (ADR-002 D11):
# add the config locks (_up_scan_config_locks) to _UP_PROTECTED_COVERS, keep
# the read-only ones in _UP_CONFIG_LOCKS for the resume checks, and warn about
# what a mount cannot lock. Exits when the list cannot be read.
_up_load_config_locks() {
  local _out _tok _val _covered="" _open="" _views="" _note _last="" _list _i
  for ((_i = 0; _i < ${#_UP_PROTECTED_COVERS[@]} - 1; _i++)); do
    _val="${_UP_PROTECTED_COVERS[_i+1]}"
    case "${_UP_PROTECTED_COVERS[_i]}" in
      --tmpfs) _covered+="${_val}"$'\n' ;;
      --mount-file) _val="${_val%:ro}"; _covered+="${_val##*:}"$'\n' ;;
    esac
  done
  _UP_CONFIG_LOCKS=""
  if ! _out=$(_up_scan_config_locks "$1" "$2" "$3" "$4" "$_covered"); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Config locks refused the cage config $1 -- see stderr" "CONFIG_LOCK_REFUSED"
    exit 1
  fi
  while IFS= read -r _tok && IFS= read -r _val; do
    case "$_tok" in
      --rc-lock-view)
        _note="${_val#*$'\t'}"
        _views+=$'\n'"  ${_val%%$'\t'*} at ${_note%%$'\t'*}:${_note#*$'\t'}" ;;
      --rc-lock-*)
        _note="not there yet"; [[ "$_tok" == --rc-lock-odd ]] && _note="a symlink or not the expected type"
        _note=$'\n'"  ${_val%%$'\t'*}: ${_note}:"
        [[ "$_note" == "$_last" ]] || _open+="$_note"
        _last="$_note"; _open+=" ${_val#*$'\t'}" ;;
      -v)
        _UP_PROTECTED_COVERS+=(-v "$_val")
        [[ "$_val" == *:ro ]] && _UP_CONFIG_LOCKS+="${_val}"$'\n' ;;
    esac
  done <<< "$_out"
  if ! _up_drop_locked_pins "$1"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Config locks refused the cage config $1 -- see stderr" "CONFIG_LOCK_REFUSED"
    exit 1
  fi
  if ! _agent_config_paths_load 2>/dev/null | grep -c '^lock' >/dev/null; then
    _list=$(_agent_config_paths_resolve 2>/dev/null) || _list="the agent-config-paths list"
    echo "Warning: ${_list} has no lock lines, so a cage can write the project config files that programs on this host run commands from. Copy the lock lines from the shipped list beside rc (share/rip-cage/agent-config-paths), or keep it so knowingly." >&2
  elif [[ -n "$_open" ]]; then
    echo "Warning: this cage can write project config that programs on this host (agents, editors, shell tools) may run commands from. rc locks only a plain file or folder that exists at launch. Look at any of these that appear or change before you use the project on this host (docs/reference/safety-stack.md):${_open}" >&2
  fi
  [[ -z "$_views" ]] || echo "Warning: these lines of the cage config $1 mount project config read-write that programs on this host may run commands from, so the cage can change it there. rc keeps your lines as they are. If you did not mean that, make each one read-only (:ro) or drop it:${_views}" >&2
  return 0
}

# _up_config_locks_gone NAME -- 0, naming them through log, when cage NAME was
# created with a config lock or pin whose host path is gone or is a symlink now
# (a branch switch does that): msb cannot start on it, and rc makes no file in a
# project, so the cage has to be recreated.
_up_config_locks_gone() {
  local _h _g _l _gone=""
  while IFS=$'\t' read -r _h _g; do
    [[ -n "$_h" ]] || continue
    [[ -L "$_h" || ! -e "$_h" ]] || continue
    while IFS=$'\t' read -r _l _l; do
      _l="${_l%/}"
      while [[ -n "$_l" ]]; do
        if [[ "$_g" == */"$_l" && "$_h" == */"$_l" ]]; then _gone+=" ${_h}"; break 2; fi
        [[ "$_l" == */* ]] || break
        _l="${_l%/*}"
      done
    done < <(_agent_config_paths_load 2>/dev/null | grep '^lock')
  done < <(_msb_inspect_json "$1" 2>/dev/null | jq -r '.config.mounts[]? | [.host // "", .guest // ""] | @tsv' 2>/dev/null)
  [[ -n "$_gone" ]] || return 1
  log "Cage $1 was created with these mounted read-only, and they are gone from this host (or are symlinks now):${_gone}. It cannot start on them."
}

# _up_check_no_reload_locks NAME -- --no-reload cannot start such a cage: one
# Error: line and return 1. Same shape as _up_check_no_reload_hidden.
_up_check_no_reload_locks() {
  _up_config_locks_gone "$1" || return 0
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "--no-reload cannot resume cage $1: a read-only config mount it was created with is gone from the host" "CONFIG_LOCK_NO_RELOAD"
  echo "Error: --no-reload was given, but cage $1 has to be recreated to start without them. Drop --no-reload, or put them back." >&2
  return 1
}

# _up_report_config_locks NAME -- on resume or attach: a cage keeps the mounts it
# was created with, so say which locks of the current scan it lacks.
_up_report_config_locks() {
  local _guests _l _lack=""
  [[ -n "${_UP_CONFIG_LOCKS:-}" ]] || return 0
  _guests=$(_msb_inspect_json "$1" 2>/dev/null | jq -r '.config.mounts[]?.guest // empty' 2>/dev/null) || return 0
  while IFS= read -r _l; do
    [[ -n "$_l" ]] || continue
    _l="${_l%:ro}"
    _git_set_has "${_l##*:}" "$_guests" || _lack+=" ${_l%:*}"
  done <<< "$_UP_CONFIG_LOCKS"
  [[ -z "$_lack" ]] || echo "Warning: cage $1 was created without a read-only mount on these, so it can still write them, and programs on this host may run commands from them:${_lack}. If they appeared after the cage was created, the cage may have written them. Read them first, then lock them with rc up --replace." >&2
  return 0
}

# _up_preflight_workspace: stage B2 of cmd_up (workspace checks before any image or cage work).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_preflight_workspace() {
  # LFS advisory: warn if the project uses git-lfs and has unmaterialized
  # pointer stubs. rip-cage cannot fetch blobs (ADR-014); user must run
  # `git lfs pull` on the host. Observation-only — does not mutate.
  _check_lfs_stubs "$path"

  # Validate env-file early (before dry-run exit) to catch symlink bypasses
  if [[ -n "$env_file" ]]; then
    local resolved_env
    if [[ ! -e "$env_file" ]]; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "env file not found: $env_file" "MOUNT_PREPARATION_REFUSED"
      echo "Error: env file not found: $env_file" >&2; exit 1
    fi
    resolved_env=$(realpath "$env_file" 2>/dev/null) || {
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "env file not found: $env_file" "MOUNT_PREPARATION_REFUSED"
      echo "Error: env file not found: $env_file" >&2; exit 1
    }
    if [[ ! -f "$resolved_env" ]]; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "env file is not a regular file: $env_file" "MOUNT_PREPARATION_REFUSED"
      echo "Error: env file is not a regular file: $env_file" >&2; exit 1
    fi
    if [[ ! -r "$resolved_env" ]]; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "cannot read env file: $env_file" "MOUNT_PREPARATION_REFUSED"
      echo "Error: cannot read env file: $env_file" >&2; exit 1
    fi
    validate_path "$(dirname "$resolved_env")"
    # ADR-023 D6: denylist check — env-file surface (FIRM insertion-point discipline:
    # inside env-file branch only, after realpath, NOT at top of validate_path).
    local _denied_pattern
    if _denied_pattern=$(_protected_paths_path_match "$resolved_env"); then
      _emit_denylist_denial "$resolved_env" "${_denied_pattern}"
      # After the message: json_error exits, and ADR-023 D6 keeps it on stderr.
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "env file matched secret-path denylist pattern '${_denied_pattern}': $resolved_env" "MOUNT_PREPARATION_REFUSED"
      exit 1
    fi
    env_file="$resolved_env"
  fi

  # ADR-024 D1 / rip-cage-hhh.5: workspace-trust preflight — refuse a hostile
  # base-URL redirect in a workspace agent file BEFORE container start. An
  # unreadable agent-config-paths list refuses too, override or not.
  local _ws_rc=0
  _workspace_config_base_url_is_hostile "$path" || _ws_rc=$?
  if [[ $_ws_rc -eq 2 ]]; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "The agent-config-paths list is missing or malformed -- see stderr" "AGENT_CONFIG_PATHS_INVALID"
    exit 1
  elif [[ $_ws_rc -eq 0 ]]; then
    if [[ -n "$rc_allow_config_override" ]]; then
      # --allow-config-override: warn and proceed (per-invocation escape hatch)
      _emit_workspace_config_base_url_warning "$WS_CONFIG_HOSTILE_KEY" "$WS_CONFIG_HOSTILE_VAL" "$WS_CONFIG_HOSTILE_FILE"
    else
      _emit_workspace_config_base_url_error "$WS_CONFIG_HOSTILE_KEY" "$WS_CONFIG_HOSTILE_VAL" "$WS_CONFIG_HOSTILE_FILE"
      exit 1
    fi
  fi
}

# _up_image_sync_config (rip-cage-dgwm): _up_image_sync for a config image rc
# does not make (_UP_BOOT_IMAGE != $IMAGE). Present means msb lists it; that
# is the copy `msb create` boots, so docker is never read.
#
# VERSION: a derived image (FROM rip-cage) carries the version label of the
# base it was built on, which can trail the running rc. That is a NOTE, never
# a re-provision: rc cannot rebuild an operator's image, and docker may be
# absent. Rebuilding on the current base is the operator's call.
_up_image_sync_config() {
  _image_absent=true
  _msb_image_present "$_UP_BOOT_IMAGE" || return 0
  _image_absent=false
  [[ "${RC_VERSION:-unknown}" == "unknown" ]] && return 0
  local _label
  _label=$(msb image inspect "$_UP_BOOT_IMAGE" --format json 2>/dev/null \
    | jq -r '.config.labels["org.opencontainers.image.version"] // ""' 2>/dev/null) || _label=""
  if [[ -n "$_label" && "$_label" != "$RC_VERSION" ]]; then
    echo "Note: image '${_UP_BOOT_IMAGE}' (this cage config's image:) was built on rip-cage ${_label}; this rc is ${RC_VERSION}. Booting it as is. To pick up the current base, rebuild it: RC_IMAGE=${_UP_BOOT_IMAGE} rc build --file <your Dockerfile>" >&2
  fi
  return 0
}

# _up_provision_config_image (rip-cage-dgwm): a new cage needs the config's
# image, msb does not hold it, and it is not the image rc pulls or builds.
# Provisioning is `msb pull` of that image, no docker: the pull `msb create`
# would otherwise run itself, made explicit so a failure is named. A failed
# pull refuses before any msb create, naming the image and how to load it.
_up_provision_config_image() {
  local _img="$_UP_BOOT_IMAGE"
  log "Image '${_img}' (this cage config's image:) is not in msb's cache; pulling it with msb..."
  if msb pull "$_img" >&2; then
    return 0
  fi
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    json_error "image '${_img}' (this cage config's image:) is not in msb's image cache and 'msb pull' failed; load it with 'docker save ${_img} | msb load --tag ${_img}'" "CONFIG_IMAGE_ABSENT"
  fi
  echo "Error: image '${_img}' (this cage config's image:) is not in msb's image cache, 'msb pull ${_img}' failed, and it is not the image rc pulls or builds (${IMAGE})." >&2
  echo "  If the download broke off, run rc up again. Otherwise load it into msb, then retry:" >&2
  echo "    docker save ${_img} | msb load --tag ${_img}     # an image you built locally" >&2
  echo "  Or build it: RC_IMAGE=${_img} rc build --file <your Dockerfile>" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Refusals and cleanup that more than one stage of cmd_up ends in.
# ---------------------------------------------------------------------------

# _up_warn_create_only_flags NAME -- stderr: which of this call's flags have no
# effect because the existing cage NAME is attached to or resumed, not recreated.
_up_warn_create_only_flags() {
  local _f="${port:+ --port}${env_file:+ --env-file}${rc_cpus:+ --cpus}${rc_memory:+ --memory}"
  [[ -n "$_f" ]] || return 0
  echo "Warning: ignored for existing cage ${1}:${_f}. These apply only when the cage is created; add --replace to recreate it with them." >&2
}

# _up_refuse_host_tools_decl NAME -- exits 1. Check site 3 failed: the reason
# is already on stderr (_up_host_tools_site3_ok); JSON mode adds its error.
_up_refuse_host_tools_decl() {
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool declaration check failed for existing cage ${1} (see stderr)" "HOST_TOOLS_SITE3_REFUSED"
  exit 1
}

# _up_refuse_failed_msb_load -- call right after _build_msb_load; exits 1 if
# that load failed, else no-op. rip-cage-2ozn: a FAILED load (msb present, load
# errored -- _build_msb_load set _RC_MSB_LOAD_WARNED) leaves msb on its previous
# image or none, so the cage would boot stale or die on a registry pull. Same
# contract as cmd_build (rip-cage-14j4); a never-attempted load (msb absent) is
# not a failure.
_up_refuse_failed_msb_load() {
  [[ "${_RC_MSB_LOAD_WARNED:-0}" -eq 1 ]] || return 0
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    json_error "msb load FAILED; msb still holds the stale or missing ${IMAGE} (see warning above)" "MSB_LOAD_FAILED"
  fi
  echo "Error: msb load FAILED -- msb still holds the STALE or missing '${IMAGE}' (see warning above); refusing to create a cage from it." >&2
  exit 1
}

# _up_refuse_unrecognized_state NAME STATE PATH -- prints the refusal. JSON mode
# exits 1 here; in text mode the caller returns 1.
_up_refuse_unrecognized_state() {
  local _msg="Container $1 is in unrecognized state: state=$2. Inspect manually with: msb inspect $1  — if safe, rc destroy $1 && rc up $3"
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "$_msg" "CONTAINER_STATE_UNSUPPORTED"
  echo "Error: ${_msg}" >&2
}

# _up_refuse_unreadable_state NAME PATH -- msb could not say whether the cage
# exists, or could not give a label of one that does. Stop here: guessing could
# hide the user's existing cage behind an empty one, or recreate it without its
# multiplexer (rip-cage-6s5a, human ruling 2026-12-26). Exits 1.
_up_refuse_unreadable_state() {
  local _msg="could not read the state of cage $1 from msb, so rc stopped instead of guessing. Nothing was created or changed. Run it again: rc up $2  — if it keeps failing, check: msb inspect $1"
  [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "$_msg" "CONTAINER_STATE_UNREADABLE"
  echo "Error: ${_msg}" >&2
  exit 1
}

# _up_read_state NAME PATH -- set cmd_up's `state` and `_inspect_exit` (by
# dynamic scope) from one read: 0 the cage exists, 1 it is absent. A read that
# settles neither refuses. The `if` keeps set -e from firing on absent.
_up_read_state() {
  if state=$(_msb_sandbox_state "$1"); then
    _inspect_exit=0
  else
    _inspect_exit=$?
    state=""
    [[ "$_inspect_exit" -eq 1 ]] || _up_refuse_unreadable_state "$1" "$2"
  fi
}

# _up_stop_after_failed_init NAME PATH ACTION WHAT -- stop the gatekeeper and
# the cage, and report WHAT failed. Text mode exits 1 here; in JSON mode the
# caller returns 1. Graceful stop ONLY (ADR-029 D4 lifecycle corollary):
# _msb_stop_graceful never force-kills, so a completed guest write from this
# same failed-init session is not silently discarded.
_up_stop_after_failed_init() {
  _up_host_tools_stop "$1" || true
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    _msb_stop_graceful "$1" >/dev/null 2>&1
    _up_json_output "$1" "$3" "$2" "stopped" "failed"
    return 0
  fi
  echo "Error: ${4}. Stopping container so next 'rc up' retries." >&2
  _msb_stop_graceful "$1"
  exit 1
}

# _up_image_sync: stage C of cmd_up (image probe, and resync of a present image).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope; cmd_up declares _image_absent for it.
_up_image_sync() {
  # Check image exists and is current — pull from GHCR (with local-build
  # fallback) if missing or version label mismatches RC_VERSION (stale).
  # Provisioning fires only on the new-container (absent) path; see below.
  # See _image_is_current / _pull_or_build / ADR-008 D6. rip-cage-rj68 (S6):
  # ALSO requires the image be present in msb's LOCAL cache — the actual
  # runtime `msb create` boots from below — not just docker's. `rc up`'s own
  # provisioning ends with the image there: msb pulls it itself when docker
  # does not answer, else _build_msb_load converts docker's copy right after
  # _pull_or_build (rip-cage-0v47). A docker image present but
  # never `rc build`- or `rc up`-provisioned into msb (e.g. a stale
  # pre-cutover local image, or one built by a plain `docker build` outside
  # rc entirely) must still trigger provisioning.
  #
  # rip-cage-sygz.4: PRESENCE IS READ FROM MSB, the store `msb create` boots
  # from, so a host with no docker (or a stopped daemon) boots an image msb
  # already holds. The image counts as present when msb lists it AND either
  # msb's copy carries rc's version label or docker's copy does (the second
  # leg keeps today's resync-from-docker below for an operator who ran a plain
  # `docker build`). Docker is read only when its daemon answers; when the
  # image is absent, _up_provision_image pulls with docker, or with msb
  # when docker does not answer (rip-cage-am8h).
  #
  # rip-cage-dgwm: the image judged is the one msb boots, the config's own
  # image: key (ADR-031 D2). When that is not $IMAGE (the image rc build and
  # the GHCR pull make), rc has nothing to pull or build: _up_image_sync_config
  # judges it by msb's copy alone and never touches docker.
  _UP_BOOT_IMAGE=$(_up_conf_image "${_UP_CAGE_CONF:-}")
  if [[ "$_UP_BOOT_IMAGE" != "$IMAGE" ]]; then
    _up_image_sync_config
    return 0
  fi
  local _docker_current=false
  if _docker_usable && docker image inspect "$IMAGE" > /dev/null 2>&1 && _image_is_current; then
    _docker_current=true
  fi
  _image_absent=true
  if _msb_image_present "$IMAGE" \
      && { _msb_image_is_current "$IMAGE" || [[ "$_docker_current" == true ]]; }; then
    _image_absent=false
  fi

  # rip-cage-7bs3: image-present branch ONLY. This catches the bead's actual
  # repro: someone runs `docker build` directly, never enters `rc build`,
  # and every fresh cage boots msb's stale cached image. Advisory only, see
  # _msb_warn_image_layer_drift's own header (cli/lib/msb_runtime.sh).
  #
  # rip-cage-0v47: the image-ABSENT branch is handled separately, further
  # below at the new-container provisioning block -- `_pull_or_build` there
  # is immediately followed by `_build_msb_load` and this same emitter,
  # called AFTER the load so the two branches never race and the emitter
  # never runs twice in one invocation. Do not also call it here on the
  # absent path.
  #
  # rip-cage-47gy: A DRY RUN NEVER WRITES AN IMAGE STORE. The resync below is
  # a real `docker save` + `msb load`, and this block sits BEFORE the
  # --dry-run exit, so on 2026-09-28 a plain `rc up --dry-run` rewrote msb's
  # rip-cage:latest. The real branch is therefore gated on DRY_RUN != true;
  # under --dry-run the elif below runs the same read-only comparator and only
  # SAYS it would resync on drift (status 1). The emitter stays in the real
  # branch: its status-3/4 warnings are about a load that ran, and a dry run
  # runs none. (Host-side prep -- the state-dir host sources, the worktree
  # gitfile -- writes nothing under --dry-run either.)
  #
  # rip-cage-sygz.4: both branches need docker's copy to compare against and
  # to resync from, so they run only when docker answers and its copy is at
  # rc's version (a stale docker copy never overwrites a current msb one).
  [[ "$_docker_current" == true ]] || return 0
  if [[ "$_image_absent" == false && "${DRY_RUN:-}" != "true" ]]; then
    # rip-cage-7yvy (RULING 2026-09-05, brain:rip-cage, option (a)): this
    # branch only reaches "present" because _image_absent's own probe above
    # already required msb to list $IMAGE BY NAME (the probe above) --
    # exactly the presence-by-reference gap this bead exists to close: a
    # name match here can still hide DIFFERENT layer content. Call the
    # comparator ONCE, ourselves, to decide whether an auto-resync is owed
    # (status 1). The SECOND call inside _msb_warn_image_layer_drift just
    # below is deliberate, not duplicated work -- it re-checks AFTER the
    # resync attempt (same after-the-load ordering rip-cage-7bs3/0v47
    # already enforce in cmd_build and in the image-absent block below), so ITS
    # branches report the POST-resync state. A load that FAILED was already
    # reported loud by _build_msb_load (and _RC_MSB_LOAD_WARNED then silences
    # the emitter's layer-drift warning); one that reported success but
    # didn't land leaves msb still listing $IMAGE with the old layers, so the
    # emitter's re-check sees status 1 again (flag 0) and prints its loud
    # "different layer content" warning (tests/test-build-msb-load.sh T18c)
    # -- never a second copy of this notice.
    local _drift_status=0
    _msb_image_layer_drift_status || _drift_status=$?
    if [[ "$_drift_status" -eq 1 ]]; then
      local _drift_docker_digest _drift_msb_digest_before
      # `|| true` on both: display-only lookups for the notice text below,
      # guarded against `set -e` (the strict-mode guard at the top of `rc`, applied whenever `rc` is EXECUTED
      # rather than sourced) -- a failed digest lookup must never abort
      # `rc up` itself, only fall back to "unknown" in the message.
      _drift_docker_digest=$(docker image inspect "$IMAGE" --format '{{.Id}}' 2>/dev/null) || true
      _drift_msb_digest_before=$(_msb_current_image_digest "$IMAGE" 2>/dev/null) || true
      # rip-cage-0v47's mechanism, reused verbatim: msb-load docker's image.
      # THE SUBSHELL TRAP (tests/test-up-msb-load-wiring.sh's header): this
      # call must run in THIS shell, unwrapped -- _build_msb_load's success
      # signal is the _RC_MSB_LOAD_SUCCEEDED global, and a `( ... )` or `|`
      # around this call would still run a real `msb load` but silently
      # lose that global to the subshell, making the status-3 fallback
      # below go permanently quiet even on a genuinely failed resync.
      _build_msb_load || true
      _up_refuse_failed_msb_load
      if [[ "${_RC_MSB_LOAD_SUCCEEDED:-0}" -eq 1 ]]; then
        # "ran ... to resync", not "resynced": _RC_MSB_LOAD_SUCCEEDED only
        # says the 'msb load' COMMAND reported success, not that the cache
        # verifiably landed -- that verification is exactly what the
        # _msb_warn_image_layer_drift call below (its status-3 branch)
        # exists to catch, so this notice must not overclaim a completed
        # fact the next line may immediately contradict.
        echo "Notice: msb's cached '${IMAGE}' image (was $(_msb_short_image_id "${_drift_msb_digest_before:-unknown}")) had different layer content than docker's local image ($(_msb_short_image_id "${_drift_docker_digest:-unknown}")) -- ran 'msb load' to resync msb's cache from docker. Run 'rc doctor' if this recurs." >&2
      fi
    fi
    _msb_warn_image_layer_drift
  elif [[ "$_image_absent" == false ]]; then
    local _dry_drift_status=0
    _msb_image_layer_drift_status || _dry_drift_status=$?
    if [[ "$_dry_drift_status" -eq 1 ]]; then
      echo "Would run 'msb load' to resync msb's cached '${IMAGE}' image from docker's (their layer content differs); --dry-run loads nothing." >&2
    fi
  fi
}

# _up_resolve_cage: stage D1 of cmd_up (cage name, disambiguation, worktree detection, cage state).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope; cmd_up declares name_disambiguated, name, wt_detected, wt_name, wt_main_git, wt_error, git_hooks_ro, state, _inspect_exit for it.
_up_resolve_cage() {
  name_disambiguated=false

  name=$(container_name "$path")   # never empty: _up_preflight_config refused that

  # Check for existing container
  local existing_path
  _up_read_state "$name" "$path"

  if [[ "$_inspect_exit" -eq 0 ]]; then
    # Container exists. A label that cannot be read must not pass for "no
    # label": the cage may belong to another path (rip-cage-6s5a).
    existing_path=$(_msb_label "$name" "rc.source.path") || _up_refuse_unreadable_state "$name" "$path"
    if [[ -n "$existing_path" && "$existing_path" != "$path" ]]; then
      # Different path — disambiguate with hash suffix
      local hash
      hash=$(printf '%s' "$path" | cksum | cut -d' ' -f1)
      hash=$(printf '%s' "$hash" | tail -c 4)
      name="${name}-${hash}"
      name_disambiguated=true
      log "Warning: container '$( container_name "$path" )' exists for different path. Using: $name"
      _up_read_state "$name" "$path"
      # The suffix is four digits, so two paths can share it (rip-cage-p4ss.11).
      # A longer one would rename existing cages and orphan their state, so
      # refuse instead when the suffixed name is a third project's cage.
      if [[ "$_inspect_exit" -eq 0 ]]; then
        existing_path=$(_msb_label "$name" "rc.source.path") || _up_refuse_unreadable_state "$name" "$path"
        if [[ -n "$existing_path" && "$existing_path" != "$path" ]]; then
          local _taken="rc gives ${path} the cage name '${name}', because another project has the shorter one, but that name already belongs to the cage of ${existing_path}. Nothing was created or changed. Rename or move one of the two project folders, or remove the other cage with: rc destroy ${name}"
          [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "$_taken" "CAGE_NAME_TAKEN"
          echo "Error: ${_taken}" >&2
          exit 1
        fi
      fi
    fi
  fi

  # Git worktree: fix .git pointer for container (the .git file contains host-absolute paths)
  _up_detect_worktree "$path"
  [[ "$wt_detected" == "true" ]] && _up_refuse_rc_worktree "$path" "$wt_main_git"
  # D11: worktree mode covers the main .git rc mounts itself. Refuse here,
  # where stderr is visible; the dry-run mount preview below silences it.
  if [[ "$wt_detected" == "true" ]] && ! _git_exec_ro_covers "${wt_main_git}" /workspace/.git-main >/dev/null; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Git config cover refused the worktree's main .git ${wt_main_git}: $(_up_refusal_reason _git_exec_ro_covers "${wt_main_git}" /workspace/.git-main)" "GIT_COVER_REFUSED"
    exit 1
  fi

  # D11: compute git_hooks_ro for JSON output
  # true when the workspace's .git/hooks is mounted read-only:
  #   - worktree mode mounts hooks ro (via .git-main/hooks:ro) when present
  #   - otherwise only when _git_exec_covers emitted the cover, i.e. the
  #     config really mounts this repo rw at /workspace (rip-cage-rsh9.2: the
  #     field used to say true off the rc up argument alone)
  git_hooks_ro=false
  if [[ "$wt_detected" == "true" && -d "${wt_main_git}/hooks" ]]; then
    git_hooks_ro=true
  else
    local _ghr_tok
    for _ghr_tok in ${_UP_PROTECTED_COVERS[@]+"${_UP_PROTECTED_COVERS[@]}"}; do
      # `if`, not `&&`: this loop ends the function, and errexit is on.
      if [[ "$_ghr_tok" == *":/workspace/.git/hooks:ro" ]]; then git_hooks_ro=true; break; fi
    done
  fi
}

# _up_replace_existing: stage D2 of cmd_up (--replace: stop and remove the existing cage).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_replace_existing() {
  # `rc up --replace` IS THE EXPLICIT graceful-stop-then-recreate (ADR-031 D3),
  # and it is what `rc reload` folded into. A running cage is never recreated
  # implicitly — that kills a live agent session, and agent autonomy is the
  # product (ADR-029 D4's stopped-only rule, kept). Asking for it by name is
  # the whole difference, so it happens here, before the state branch: stop,
  # remove, and let the create path below run as if the cage were absent.
  #
  # It covers a STOPPED cage too, not only a running one (rip-cage-ely4.10).
  # A stopped cage converges on a plain `rc up` only when its CONFIG changed;
  # the other repairable drift — a stale pinned image after `rc build` — leaves
  # the config hash untouched, so the plain resume hits the image-drift
  # hard-stop instead. `rc reload` used to be that cage's repair; with the verb
  # gone, --replace has to be, or the hard-stop would name no remedy at all.
  # Under --dry-run this is announced and NOT performed.
  if [[ "${_UP_MSB_REPLACE:-false}" == "true" ]] \
      && { [[ "$state" == "running" ]] || [[ "$state" == "exited" ]]; }; then
    local _replace_state_word="running"
    [[ "$state" != "running" ]] && _replace_state_word="stopped"
    # Refusals first, for the dry run too: nothing is stopped yet. An explicit
    # RC_MULTIPLEXER replaces the stored one and passed the preflight's check.
    if [[ -z "${RC_MULTIPLEXER:-}" ]]; then
      _up_check_multiplexer_available "$_UP_CAGE_CONF" stored "$path" "$name" || exit 1
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
      log "Would graceful-stop and recreate ${_replace_state_word} cage ${name} (--replace)"
    else
      # rip-cage-ely4.10: the transcript-persistence warning `rc reload` used to
      # own. A recreate destroys the guest's ephemeral rootfs overlay, and a
      # cage predating the host-bound state-dir mount keeps its
      # conversation transcripts only there. reload REFUSED unless
      # --allow-transcript-loss was passed; --replace WARNS instead. The
      # refusal's override flag was one more surface, and a flag an operator
      # must pass to complete an operation they already asked for by name is
      # exactly the human-in-the-loop shape this CLI is shedding.
      _up_warn_transcript_loss "$name"
      # rip-cage-sfo3: unset RC_MULTIPLEXER keeps the stored multiplexer
      # through --replace, as through converge; only an explicit
      # RC_MULTIPLEXER=<x> changes it (what 1yqa's refusal tells the operator).
      _UP_KEEP_MUX=$(_container_multiplexer "$name") || _up_refuse_unreadable_state "$name" "$path"
      # The stop precondition runs BEFORE the announcement and the stop, so a
      # refusal leaves the running cage and its session untouched.
      _up_host_tools_stop_precheck "$name" || exit 1
      # The device ceiling refuses here, before any stop or remove (ADR-002 D11).
      _up_dry_run_argv "$name" "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory" quiet
      log "Recreating ${_replace_state_word} cage ${name} (--replace): graceful stop, remove, create against the current config."
      _msb_stop_graceful "$name"
      _up_host_tools_stop "$name" || exit 1
      _msb_remove "$name"
    fi
    # _inspect_exit=1, not 0 (rip-cage-ely4.10 fix). The state branch below
    # reads "absent" as `_inspect_exit != 0`, not as an empty state string:
    # with 0 here, a cleared state fell past every arm into the
    # unrecognized-state fail-loud, so `rc up --replace` removed the cage and
    # then refused to recreate it. Verified against the branch as written.
    state=""
    _inspect_exit=1
  fi
}

# _up_check_existing_cage: stage D3 of cmd_up (refusals and warnings against an existing cage).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_check_existing_cage() {
  # rip-cage-1yqa: the multiplexer is fixed at create. rc stamps RC_MULTIPLEXER
  # into the cage env and the rc.session.multiplexer label at `msb create`;
  # every later rc up reads the label. An RC_MULTIPLEXER set now that differs
  # from it used to be a silent no-op, so refuse it, before any start/exec,
  # and name the recreate that applies it. Unset keeps the stored value.
  # Refused on the stopped path too: `msb start` takes no env, so a resume
  # boots with the create-time value (msb 0.7.4, `msb start --help`).
  if [[ -n "${RC_MULTIPLEXER:-}" ]] \
      && { [[ "$state" == "running" ]] || [[ "$state" == "exited" ]]; }; then
    local _stored_mux
    _stored_mux=$(_container_multiplexer "$name") || _up_refuse_unreadable_state "$name" "$path"
    if [[ "$RC_MULTIPLEXER" != "$_stored_mux" ]]; then
      if [[ "$OUTPUT_FORMAT" == "json" ]]; then
        json_error "Cage ${name} was created with multiplexer '${_stored_mux}'; RC_MULTIPLEXER='${RC_MULTIPLEXER}' is fixed at create and cannot apply to an existing cage. Run: RC_MULTIPLEXER=${RC_MULTIPLEXER} rc up --replace ${path} (named volumes and host mounts survive, only the guest's ephemeral overlay does not); or unset RC_MULTIPLEXER to keep '${_stored_mux}'." "MULTIPLEXER_FIXED_AT_CREATE"
      fi
      echo "Error: cage ${name} was created with multiplexer '${_stored_mux}', but RC_MULTIPLEXER is '${RC_MULTIPLEXER}'." >&2
      echo "       The multiplexer is fixed when the cage is created; an existing cage cannot switch." >&2
      echo "       To recreate it with '${RC_MULTIPLEXER}' (named volumes and host mounts survive, only the guest's ephemeral overlay does not):" >&2
      echo "         RC_MULTIPLEXER=${RC_MULTIPLEXER} rc up --replace ${path}" >&2
      echo "       Or unset RC_MULTIPLEXER to resume with '${_stored_mux}'." >&2
      exit 1
    fi
  fi

  # rip-cage-h2hl: existing cage (running or stopped), real and dry-run alike.
  # Warn-only; see the function header for the unknown/no-label choices.
  if [[ "$state" == "running" || "$state" == "exited" ]]; then
    _up_warn_resume_version_skew "$name" "$path"
  fi
}

# _up_dry_run_plan_stopped: stage E1 of cmd_up (dry-run: what a stopped cage would do).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_dry_run_plan_stopped() {
      # Surface legacy/invalid-label conditions in dry-run so planners see the
      # same hard stop the actual resume would hit (ADR-001).
      # rip-cage-jnvb / D-b: image-ID drift hard-stop surfaced here too —
      # dry-run planners must see the same refusal the real resume would hit.
      # rip-cage-tsf2.9 (code-review F1) / rip-cage-y0u0 (default-on flip):
      # preview a converge HONESTLY, and in the SAME ORDER the real stopped
      # branch runs it — converge FIRST, before the abort-loud guards. That
      # ordering keeps the dry-run and the real path mirrored: on the real
      # path a converge cold-recreates and RETURNS before the guards run, so
      # a dry-run that ran the image-drift guard first would predict an abort
      # for a cage the recreate would have fixed. Converge is the DEFAULT for
      # a stopped cage (ADR-031 D3); --no-reload opts out.
      # ADR-031 D3: a STOPPED cage is recreated against the current config
      # when that config has CHANGED since the cage was created, which is a
      # content hash of one file now rather than a merged-structure diff
      # (_up_converge_needed). --no-reload opts out, but cannot apply a
      # host-tool presence change: that refuses.
      if [[ -n "$rc_up_no_reload" ]]; then
        _up_check_no_reload_presence "$name" || exit 1
        _up_check_no_reload_hidden "$name" || exit 1
        _up_check_no_reload_locks "$name" || exit 1
      fi
      if [[ -z "$rc_up_no_reload" ]] && _up_converge_needed "$name" "$_UP_CAGE_CONF"; then
        # A recreate fixes a STALE image but cannot fix an ABSENT one, so the
        # guard still runs — it just stops treating staleness as fatal.
        _up_resolve_resume_image_drift_stopped "$name" "$path" "true"
        # The real converge's own refusals, in its order (both only read).
        _up_check_multiplexer_available "$_UP_CAGE_CONF" stored "$path" "$name" || exit 1
        _up_host_tools_stop_precheck "$name" || exit 1
        would_action="would_converge"
      else
        # No converge -> mirror the real path's plain-resume: run the abort-loud
        # guards (read-only here) so planners see the same hard stops.
        # rip-cage-3y9g: RESUME-GUARDS-DRY-RUN-STOPPED BEGIN (mirrors the real
        # stopped branch below — see RESUME-GUARDS-REAL-STOPPED). All guards
        # here are read-only (label read + recompute + compare).
        _up_resolve_resume_image_drift_stopped "$name" "$path"
        # rip-cage-3y9g: RESUME-GUARDS-DRY-RUN-STOPPED END
        if ! _up_host_tools_site3_ok "$name"; then _up_refuse_host_tools_decl "$name"; fi
        _up_warn_create_only_flags "$name"
        would_action="would_resume"
      fi
}

# _up_dry_run_report: stage E2 of cmd_up (dry-run: print the plan).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_dry_run_report() {
    # rip-cage-sygz.4 / rip-cage-am8h: a create that must provision the image
    # uses docker, or an msb pull when docker does not answer; the plan says
    # which, as the real run would (both checks read, never write).
    # rip-cage-dgwm: an absent config image rc does not make is provisioned
    # by `msb pull`, never docker; the plan names that pull instead.
    local _cfg_pull=false _msb_pull=false
    [[ "$would_action" == "would_create" && "$_image_absent" == "true" \
      && "${_UP_BOOT_IMAGE:-$IMAGE}" != "$IMAGE" ]] && _cfg_pull=true
    if [[ "$would_action" == "would_create" && "$_image_absent" == "true" && "$_cfg_pull" == false ]]; then
      if _up_can_msb_pull; then _msb_pull=true; else check_docker; fi
    fi
    # A create or converge assembles the same argv the human dry-run does, so
    # it counts the devices here. Past the ceiling the plan object below
    # still prints, carrying the devices, the error and the code, and the
    # run exits 1 (rip-cage-jafw). Attach and resume count nothing: devices null.
    _UP_DEVICES_JSON=null
    _UP_DEVICE_OVER=false
    if [[ "$OUTPUT_FORMAT" == "json" ]] && [[ "$would_action" == "would_create" || "$would_action" == "would_converge" ]]; then
      _up_dry_run_argv "$name" "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory"
    fi

    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      local _dry_obj
      _dry_obj=$(_up_dry_run_json_plan)
      if [[ "$_UP_DEVICE_OVER" == true ]]; then
        jq -c --argjson devices "$_UP_DEVICES_JSON" --arg error "$_UP_DEVICE_CEILING_MSG" \
          '. + {devices: $devices, error: $error, code: "DEVICE_CEILING_EXCEEDED"}' <<<"$_dry_obj"
        exit 1
      fi
      jq -c --argjson devices "$_UP_DEVICES_JSON" '. + {devices: $devices}' <<<"$_dry_obj"
    else
      _up_dry_run_report_human
    fi
}

# _up_dry_run_json_plan: the JSON dry-run's plan object, before _up_dry_run_report
# adds its devices (and, past the ceiling, error and code). Shares cmd_up's
# locals by dynamic scope.
_up_dry_run_json_plan() {
  if [[ "$would_action" == "would_create" ]] && [[ "$_image_absent" == "true" ]]; then
    # Image absent on new-container path — emit pull/build intent in old format
    # so test-pull-first.sh assertions (would_pull / would_build fields) stay green.
    # rip-cage-dgwm: a config image rc does not make is an msb pull of
    # that image, with no build fallback.
    if [[ "$_cfg_pull" == true || -n "${RIP_CAGE_IMAGE_REGISTRY}" ]]; then
      local _pull_ref="${RIP_CAGE_IMAGE_REGISTRY}:${RC_VERSION}" _bof=true
      [[ "$_cfg_pull" == true ]] && { _pull_ref="$_UP_BOOT_IMAGE"; _bof=false; }
      [[ "$_msb_pull" == true ]] && _bof=false
      jq -nc --arg image "$_pull_ref" --argjson bof "$_bof" --argjson hidden_repos "$(_up_hidden_repos_json)" \
        '{dry_run: true, would_pull: true, would_build_on_fail: $bof, image: $image, action: "would_pull_and_create", hidden_repos: $hidden_repos}'
    else
      jq -nc --argjson hidden_repos "$(_up_hidden_repos_json)" \
        '{dry_run: true, would_build: true, action: "would_build_and_create", message: "would build rip-cage image, then create container", hidden_repos: $hidden_repos}'
    fi
  else
    _up_json_output "$name" "$would_action" "$path" "" "" "true"
  fi
}

# _up_dry_run_report_human: the human dry-run's plan. Shares cmd_up's locals
# by dynamic scope.
_up_dry_run_report_human() {
  echo "Would ${would_action#would_} container $name for $path"
  # rip-cage-tsf2.9: name the cold-recreate tradeoff in the converge preview.
  [[ "$would_action" == "would_converge" ]] && \
    echo "  (cold-recreate: guest scratch overlay discarded; host mounts, and the agent state they hold, survive)"
  # Image absent on new-container path — surface pull/build intent (test-pull-first.sh Tests 3+4).
  if [[ "$_cfg_pull" == true ]]; then
    echo "Would pull ${_UP_BOOT_IMAGE} with msb (this cage config's image:, not in msb's cache) and create container"
  elif [[ "$would_action" == "would_create" ]] && [[ "$_image_absent" == "true" ]]; then
    if [[ "$_msb_pull" == true ]]; then
      echo "Would pull ${RIP_CAGE_IMAGE_REGISTRY}:${RC_VERSION} with msb (docker is not available, so there is no local-build fallback) and create container"
    elif [[ -n "${RIP_CAGE_IMAGE_REGISTRY}" ]]; then
      echo "Would pull ${RIP_CAGE_IMAGE_REGISTRY}:${RC_VERSION} (with local-build fallback) and create container"
    else
      echo "Would build rip-cage image and create container"
    fi
  fi
  echo "Would mount $path -> /workspace"
  if [[ "$wt_detected" == "true" ]]; then
    # Mirror of the skip in _up_prepare_create_mounts (ADR-032 D2).
    if ! _mount_src_authority_warn "worktree main .git mount" "$wt_main_git" "${_UP_CONF_DIR:-}" "$_UP_WT_SKIP_NOTE"; then
      echo "Would mount worktree main .git/ ($wt_main_git) -> /workspace/.git-main (writable)"
      echo "Would mount corrected .git pointer -> /workspace/.git:ro"
      echo "Would mount hooks, config, info -> /workspace/.git-main/{hooks,config,info}:ro (D11)"
    fi
  fi
  local _dry_gc
  for _dry_gc in ${_UP_PROTECTED_COVERS[@]+"${_UP_PROTECTED_COVERS[@]}"}; do
    case "$_dry_gc" in
      *"/.git/config:ro"|*"/.git/info:ro"|*"/.git/hooks:ro") echo "Would mount ${_dry_gc} (D11)" ;;
    esac
  done
  for _dry_gc in ${_UP_GUEST_FILE_COVERS[@]+"${_UP_GUEST_FILE_COVERS[@]}"}; do
    echo "Would cover ${_dry_gc} in-guest before init (protected file inside a read-only mount, rip-cage-849o)"
  done
  echo "Would set RC_HOST_WORKSPACE=${path} (the host project path, for init hooks)"
  [[ "$would_action" != "would_attach" ]] && echo "Would run init script"

  # THE ARGV IS THE LAUNCHER'S CONTRACT. The "Would mount" lines above are
  # a readable summary; this is the exact command. It is assembled by the
  # same _up_build_msb_create_argv the real create runs, so a dry-run that
  # prints something the real launch would not do is not possible by
  # construction — not a second rendering that can drift from the first.
  #
  # _UP_DRY_RUN_NO_SIDE_EFFECTS (set in _up_dry_run_argv) makes the shared
  # preparation write nothing outside its own temp files: the worktree gitfile
  # and the state-source mkdir both read it (ADR-003 D2). A new host-side
  # write in _up_prepare_create_mounts / _up_prepare_environment must read it too.
  if [[ "$would_action" == "would_create" || "$would_action" == "would_converge" ]]; then
    # rip-cage-n7kw.16.3: the create path's state warning, previewed (a read only).
    _up_state_decls_load "$(_up_conf_image "$_UP_CAGE_CONF")" || true
    _up_warn_unpersisted_state "$_UP_CAGE_CONF" "${_UP_MOUNT_ROWS:-}"
    _up_print_hidden_repos would
    _up_dry_run_argv "$name" "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory"
  fi
}

# _up_attach_running: stage F of cmd_up (running cage: checks, then attach).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_attach_running() {
    # rip-cage-3y9g: RESUME-GUARDS-REAL-RUNNING BEGIN (mirrored by the
    # dry-run running sub-branch above — see RESUME-GUARDS-DRY-RUN-RUNNING)
    # rip-cage-jnvb / D-c: image-ID drift is warn-only on the running branch —
    # no crash path exists here (no msb start, no init script re-run;
    # exec runs against the container's OWN filesystem) — refusing attach
    # would interrupt a live agent session for no safety benefit (ADR-002 D5).
    _up_resolve_resume_image_drift_running "$name" "$path"
    # rip-cage-3y9g: RESUME-GUARDS-REAL-RUNNING END
    # Check site 3: a defective host-tool declaration refuses rc up on a
    # running cage too (no attach), the same as a defective config.
    if ! _up_host_tools_site3_ok "$name" attach; then _up_refuse_host_tools_decl "$name"; fi
    _up_warn_create_only_flags "$name"
    # Gatekeeper rules for a running cage (ADR-032 D6): presence drift is
    # announced, a dead gatekeeper restarts (site 3 above has just passed), a
    # changed file is announced; a live gatekeeper is never touched.
    if ! _up_host_tools_running_branch "$name"; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool gatekeeper for existing cage ${name} did not start (see stderr)" "HOST_TOOLS_GATEKEEPER_START"
      exit 1
    fi
    # rip-cage-y0u0: a RUNNING cage is NEVER auto-recreated, converge-on-up
    # default or not — recreating would kill a live agent session (agent
    # autonomy is the product). A plain `rc up` on a RUNNING cage with drift
    # leaves it running: the default only applies to STOPPED cages. This notice only fires when
    # the operator EXPLICITLY asked to reload (--reload) and got a running
    # cage instead (review F7); the explicit recreate for a running cage is
    # `rc up --replace`, which the operator invokes knowingly (ADR-031 D3 —
    # `rc reload` folded into exactly that flag).
    if [[ -n "$rc_up_reload" ]]; then
      if [[ -z "$rc_up_no_reload" ]]; then
        log "Notice: ${name} is RUNNING — NOT auto-recreating despite --reload"
        log "  (a running cage keeps its live session; only a STOPPED cage auto-converges)."
        log "  To apply the drift to this running cage now, cold-recreate explicitly: rc up --replace ${path}"
      fi
    fi
    # ADR-002 D11: which repos this cage was created hiding; the scan may have
    # moved on. log keeps it off stdout under --output json.
    _up_report_hidden_repos "$name"
    _up_report_config_locks "$name"
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      _up_json_output "$name" "attached" "$path" "running"
      return
    fi
    # rip-cage-1f59.2 / rip-cage-61al.3: dispatch on the multiplexer label via the boot descriptor.
    _up_attach_multiplexer "$name" "$(_container_multiplexer "$name")" "$path"
}

# _up_resume_stopped: stage G of cmd_up (stopped cage: converge or resume, init, attach).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_resume_stopped() {
    # rip-cage-y0u0: converge-on-up is DEFAULT-ON for a STOPPED cage whose
    # config changed (flipped from tsf2.9's opt-in --reload/RC_UP_CONVERGE
    # after a soak period — human sign-off 2026-07-21). Unless --no-reload opts
    # out, cold-recreate against the now-current cage config INSTEAD of
    # resuming with stale creation-time rules. --reload remains accepted as an
    # explicit-intent synonym for the default (it also gates the RUNNING-cage
    # "not auto-recreating" notice above). Any change of the config file
    # converges, mounts included, as does a changed hidden-repo set or host-tool
    # presence (_up_converge_needed), after a loud announcement. RC_UP_CONVERGE is RETIRED — no longer read.
    # Runs the cold-recreate mechanic the retired `rc reload` used (graceful
    # stop -> remove -> recreate), but recurses cmd_up in the CURRENT output
    # format so an interactive `rc up` still attaches after the cage comes
    # back (the reload verb forced json because it must NOT attach; up must).
    if [[ -n "$rc_up_no_reload" ]]; then
      _up_check_no_reload_presence "$name" || exit 1
      _up_check_no_reload_hidden "$name" || exit 1
      _up_check_no_reload_locks "$name" || exit 1
    fi
    if [[ -z "$rc_up_no_reload" ]] && _up_converge_needed "$name" "$_UP_CAGE_CONF"; then
        # Same split as the dry-run mirror above: stale is converge-able,
        # absent and unverifiable are not.
        _up_resolve_resume_image_drift_stopped "$name" "$path" "true"
        _up_warn_transcript_loss "$name"
        local _up_conv_mux
        _up_conv_mux=$(_container_multiplexer "$name") || _up_refuse_unreadable_state "$name" "$path"
        # rip-cage-7njt: the recreate keeps the stored multiplexer, so the
        # rebuilt image must still declare it; refuse before stop/remove.
        _up_check_multiplexer_available "$_UP_CAGE_CONF" stored "$path" "$name" || exit 1
        log "Converging ${name}: cold-recreating against the current cage config (ADR-031 D3). Host mounts and named volumes survive; only the guest's ephemeral rootfs scratch is lost."
        _up_host_tools_stop_precheck "$name" || exit 1
        # The device ceiling refuses here, before any stop or remove (ADR-002 D11).
        _up_dry_run_argv "$name" "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory" quiet
        _msb_stop_graceful "$name" 2>/dev/null || true
        _up_host_tools_stop "$name" || exit 1
        _msb_remove "$name"
        # The recreate re-enters cmd_up below; this stops a second converge.
        # Exported because under --output json it re-enters in a subshell.
        export _UP_CONVERGE_DONE=true
        # rip-cage-1yqa/sfo3: the recreate keeps the stored multiplexer (read
        # into _up_conv_mux before the remove). The create path uses it when
        # RC_MULTIPLEXER is unset, so a converge never flips a cage's value —
        # neither to the image's default nor back to none.
        export _UP_KEEP_MUX="$_up_conv_mux"
        # Cage now absent -> the recursive cmd_up takes the create path (which
        # stamps the new config hash) and, in a TTY, attaches.
        # rip-cage-tsf2.9 (review F2): forward THIS invocation's own runtime
        # flags into the recreate so `rc up --cpus 4 --memory 8g` (etc.) is
        # honored, not silently dropped. Unlike `rc reload` (which never
        # accepted these flags), the `up` surface does — dropping them would
        # silently downgrade an explicitly-sized converge. --reload/--no-reload
        # themselves are NOT forwarded (the recreate hits the create path, so
        # there is no drift to converge and no recursion). Note: this recovers
        # the CURRENT invocation's flags only, and only those actually given
        # (rip-cage-g3ey): a bare `rc up` recreates with the config's own
        # cpus:/memory:, never an rc default.
        local _conv_args=()
        [[ -n "$port" ]] && _conv_args+=(--port "$port")
        [[ -n "$env_file" ]] && _conv_args+=(--env-file "$env_file")
        [[ -n "$rc_cpus" ]] && _conv_args+=(--cpus "$rc_cpus")
        [[ -n "$rc_memory" ]] && _conv_args+=(--memory "$rc_memory")
        [[ -n "$rc_up_new_session" ]] && _conv_args+=(--new)
        [[ -n "$rc_up_session_name" ]] && _conv_args+=(--session "$rc_up_session_name")
        [[ -n "$rc_allow_config_override" ]] && _conv_args+=(--allow-config-override)
        # bash 3.2 + set -u: a bare converge leaves _conv_args empty (ADR-008 D5).
        cmd_up ${_conv_args[@]+"${_conv_args[@]}"} "$path"
        return
    fi
    # else: the config is unchanged since this cage was created (or the
    # operator passed --no-reload) -> plain resume. This is the branch that
    # makes `rc up` on a stopped cage cheap: start it, do not rebuild it.
    log "Resuming stopped container $name..."
    _up_warn_create_only_flags "$name"
    _up_report_hidden_repos "$name"
    _up_report_config_locks "$name"
    # rip-cage-3y9g: RESUME-GUARDS-REAL-STOPPED BEGIN (mirrored by the
    # dry-run stopped sub-branch above — see RESUME-GUARDS-DRY-RUN-STOPPED)
    # rip-cage-jnvb / D-b, D-f: image-ID drift guard — FIRST, before any other
    # resume machinery and before msb start.
    # `rc build` creates a new image but an already-existing stopped container
    # stays pinned to the OLD image ID; blind-resuming ran the NEW image's
    # resume logic (e.g. init execs a script baked into the image via msb exec)
    # against the OLD container's filesystem -> raw OCI stat crash + self-stop.
    # Aborts loud on mismatch or a missing current image — never fail-open.
    _up_resolve_resume_image_drift_stopped "$name" "$path"
    # (the config-mode mount-shape guard retired with the file it guarded)
    # rip-cage-3y9g: RESUME-GUARDS-REAL-STOPPED END
    # Check site 3: not started against a defective host-tool declaration.
    if ! _up_host_tools_site3_ok "$name"; then _up_refuse_host_tools_decl "$name"; fi
    # msb re-resolves every secret binding from the host env at START time,
    # not just at create time, so the same export create uses must run again
    # here, in THIS process, before msb start.
    _up_prepare_secret_env
    # _msb_start is a resume — a fresh kernel boot, per ADR-029 D4's
    # resume-path corollary. _up_init_container immediately after re-runs
    # the SAME init script the create path runs (cockpit
    # re-registration + git-identity re-establishment, bead criteria 3/6).
    # `git clean` on the host may have removed an empty .beads placeholder this
    # cage mounts; put it back, or the start fails on a missing source.
    local _res_h
    while IFS= read -r _res_h; do
      _beads_create_missing -v "${_res_h}:/:ro" && continue
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Beads cover refused to resume cage ${name}: ${_BEADS_REFUSAL:-see stderr}" "BEADS_COVER_REFUSED"
      exit 1
    done < <(_msb_inspect_json "$name" 2>/dev/null | jq -r '.config.mounts[]?.host // empty' 2>/dev/null)
    # The gatekeeper first (site 3 above passed): stop any still alive for this
    # cage, start a fresh one from the CURRENT file. A resume never serves the
    # old contents, and the route is up before the guest boots.
    if ! _up_host_tools_gatekeeper_fresh "$name"; then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool gatekeeper for cage ${name} did not start (see stderr)" "HOST_TOOLS_GATEKEEPER_START"
      exit 1
    fi
    local _resume_rc=0
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      _msb_start "$name" >/dev/null || _resume_rc=$?
    else
      _msb_start "$name" || _resume_rc=$?
    fi
    if [[ "$_resume_rc" -ne 0 ]]; then
      _up_host_tools_stop "$name" || true
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "msb start failed for cage ${name}" "MSB_START_FAILED"
      echo "Error: msb start failed for cage ${name} (exit ${_resume_rc}); the host-tool gatekeeper was stopped." >&2
      exit 1
    fi
    _up_init_container "$name"
    if [[ "$_UP_INIT_OK" == "false" ]]; then
      _up_stop_after_failed_init "$name" "$path" "resumed" "init failed on resume"
      return 1
    fi
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      _up_json_output "$name" "resumed" "$path" "running" "success"
      return
    fi
    # rip-cage-1f59.2 / rip-cage-61al.3: dispatch via the boot descriptor (resumed cage label is immutable).
    _up_attach_multiplexer "$name" "$(_container_multiplexer "$name")" "$path"
}

# _up_provision_image: stage I of cmd_up (absent cage: make sure the image is in msb).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_provision_image() {
  # New container — provision image now if absent/stale (ADR-008 D6).
  # All other state paths (running/exited/unknown) never need a fresh image
  # and must NOT trigger a pull/build (ADR-001: fail fast, no wasteful side-effects).
  if [[ "$_image_absent" == "true" ]]; then
    # rip-cage-bjtm: the device ceiling is knowable from the config alone, so
    # refuse an over-ceiling fresh create BEFORE the pull/build/tag/save/load
    # transfer, not after it. The quiet preflight is the same assembly the
    # --replace and converge paths run; the real create keeps its own check.
    _up_dry_run_argv "$name" "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory" quiet
    # rip-cage-dgwm: a config image rc does not make is msb's to pull, never
    # docker's to pull or build; the rest of this block is for $IMAGE.
    if [[ "${_UP_BOOT_IMAGE:-$IMAGE}" != "$IMAGE" ]]; then
      _up_provision_config_image
      return 0
    fi
    # rip-cage-am8h: with no docker, msb pulls the published image itself. It
    # lands in the store cages boot from, so there is nothing to load after.
    if _up_can_msb_pull; then
      local _pull_rc=0
      _msb_pull_published || _pull_rc=$?
      [[ "$_pull_rc" -eq 0 ]] && return 0
      if [[ "$_pull_rc" -eq 2 ]]; then
        local _pull_msg="the registry has no image ${RIP_CAGE_IMAGE_REGISTRY}:${RC_VERSION} that rc may pull (this version is not published there, or access was refused), so running rc up again will not help. Start docker and rc up will build the image locally"
        [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Image provisioning failed: ${_pull_msg}" "IMAGE_PULL_FAILED"
        echo "Error: image provisioning failed: ${_pull_msg}." >&2
        exit 1
      fi
      if [[ "$OUTPUT_FORMAT" == "json" ]]; then
        json_error "Image provisioning failed: msb could not pull the published image (see stderr), and building it locally needs docker, which is not available" "IMAGE_PULL_FAILED"
      fi
      echo "Error: image provisioning failed. Run 'rc up' again to resume the pull, or start docker and rc up will pull or build with it." >&2
      exit 1
    fi
    # rip-cage-sygz.4: the one place `rc up` needs docker -- docker answered
    # above, or the pull is opted out and only docker can build. check_docker
    # exits with the same prerequisite message the old dispatcher preflight gave.
    check_docker
    if ! _pull_or_build; then
      if [[ "$OUTPUT_FORMAT" == "json" ]]; then
        json_error "Image provisioning failed (pull and build both failed)" "BUILD_FAILED"
      else
        echo "Error: Image provisioning failed (pull and build both failed)." >&2
        exit 1
      fi
    fi
    # rip-cage-0v47: _pull_or_build's success legs -- the local-build leg
    # (_pull_or_build_local) and the GHCR pull+tag leg (cli/build.sh
    # ~975-979) -- never themselves convert the image into msb's cache;
    # unlike `cmd_build`, `rc up` does not route through _build_msb_load at
    # all. Placed HERE at the caller (_pull_or_build's one and only caller)
    # rather than inside _pull_or_build_local so it dominates BOTH legs, not
    # just the local-build one -- a GHCR-pulled image is exactly as absent
    # from msb's cache as a built one. A failed load stops rc up
    # just below (rip-cage-2ozn), the same contract cmd_build holds (14j4).
    _build_msb_load || true
    _up_refuse_failed_msb_load
    # rip-cage-0v47: AFTER _build_msb_load, never before -- same ordering
    # rip-cage-7bs3 already enforces in cmd_build (pre-load, msb's
    # cache still holds whatever it held before, so a pre-load compare is
    # divergent by construction). This is the image-ABSENT counterpart to the
    # image-PRESENT emitter call below -- a deliberate posture change
    # (rip-cage-0v47 acceptance criterion 2): a load that reports success but
    # doesn't land is now surfaced on the `rc up` path too, not just
    # `rc build`. Stays advisory -- stderr only, exit status untouched. The
    # status-3 branch inside _msb_warn_image_layer_drift stays gated on
    # _RC_MSB_LOAD_SUCCEEDED, so a Docker-only host, or any of
    # _build_msb_load's never-attempted-load paths (msb absent, a
    # sub-threshold fixture archive), still emits nothing here. A load that
    # FAILED is reported by _build_msb_load itself on this path too (its
    # CANNOT CHECK / `msb load` failure warnings reach rc up's stderr; the
    # emitter then skips its layer-drift warning via _RC_MSB_LOAD_WARNED).
    _msb_warn_image_layer_drift
  fi
}

# _up_create_cage: stage J of cmd_up (absent cage: create, gatekeeper, init, attach).
# Called once, as a plain statement, so errexit stays on inside it. It shares
# cmd_up's locals by dynamic scope.
_up_create_cage() {
  log "Creating container $name for $path..."
  local _UP_CREATE_FLAGS=()
  # Every token appended from here on is an `msb create` flag, passed to msb as
  # it stands (rip-cage-x2p1.3). _up_build_msb_create_argv adds --conf and --name.
  _UP_CREATE_FLAGS+=(--label "rc.source.path=$path")

  # Credential-mount label, a constant: the switches (auth.credential_mounts,
  # auth.per_tool) retired with the schema (ADR-031 D2), and no agent
  # credential file is ever mounted; a cage that wants a credential declares a
  # `secrets:` binding in its own config (ADR-029 D3/D5). The per-agent
  # credential labels are deleted (rip-cage-n7kw.16.1 (d)); nothing in
  # rc reads them, and a cage created before keeps them harmlessly.
  _UP_CREATE_FLAGS+=(--label "rc.auth.credential-mounts=real")

  # The rc.config-mode and rc.config-loaded labels are gone with the file they
  # described (ADR-031 D2). rc.cage-conf replaces them: which config file this
  # cage was launched from, so `rc doctor` and a resume can say where to look.
  _UP_CREATE_FLAGS+=(--label "rc.cage-conf=${_UP_CAGE_CONF}")
  # ...and its CONTENT hash. This is what makes "has the config changed since
  # this cage was created?" answerable without a merge engine: one file, one
  # sha. It is the termination condition for converge-on-resume (below) and
  # the reason a stopped cage with an unchanged config is RESUMED rather than
  # recreated.
  _UP_CREATE_FLAGS+=(--label "rc.cage-conf-sha=$(_up_cage_conf_sha "${_UP_CAGE_CONF}")")
  # The hidden-repo set's hash (ADR-002 D11): a stopped cage whose label differs
  # from the current scan is recreated (_up_converge_needed).
  _up_add_hidden_repos_label
  # The host-tool presence (and, when present, state directory) labels: the
  # same producer the --dry-run preview uses.
  _up_add_host_tools_labels "$name"

  # rip-cage-1f59.1: which multiplexer this cage runs, threaded in as
  # RC_MULTIPLEXER (read by init-rip-cage.sh) and stamped as the
  # rc.session.multiplexer label (for attach helpers + rc ls). The provider
  # contract is unchanged; rc names no multiplexer, it forwards the name it
  # is given (ADR-005 D12).
  # session.multiplexer retired with the schema (ADR-031 D2).
  # $RC_MULTIPLEXER selects a provider by name, "none" included. Unset, a
  # converge or --replace recreate keeps the cage's stored value (_UP_KEEP_MUX:
  # the multiplexer is fixed at create, rip-cage-1yqa), and a fresh create takes
  # the sole multiplexer the image declares, else none (rip-cage-sfo3,
  # _up_default_multiplexer). rc names none of them (ADR-005 D12).
  local _rc_multiplexer="${RC_MULTIPLEXER:-${_UP_KEEP_MUX:-}}"
  if [[ -z "$_rc_multiplexer" ]]; then
    _rc_multiplexer=$(_up_default_multiplexer "$_UP_CAGE_CONF")
    [[ "$_rc_multiplexer" != "none" ]] && \
      log "multiplexer: ${_rc_multiplexer} (the only one the image's boot descriptor declares; RC_MULTIPLEXER=none rc up --replace for a plain shell)"
  elif [[ -z "${RC_MULTIPLEXER:-}" ]]; then
    # rip-cage-kaqe: a recreate kept the stored value. When the image declares
    # exactly one multiplexer and it is not that value, the cage boots without
    # it and nothing else says so -- note it and name the switch. Warning
    # only: the stored value still wins (sfo3). Several or zero declared reads
    # as none here, so no note (stderr dropped: the several-declared line is
    # the create default's, not this note's).
    local _img_sole_mux
    _img_sole_mux=$(_up_default_multiplexer "$_UP_CAGE_CONF" 2>/dev/null)
    if [[ "$_img_sole_mux" != "none" && "$_img_sole_mux" != "$_rc_multiplexer" ]]; then
      log "note: this cage keeps multiplexer '${_rc_multiplexer}' from its creation, but its image declares only '${_img_sole_mux}'; to switch: RC_MULTIPLEXER=${_img_sole_mux} rc up --replace ${path}"
    fi
  fi
  _UP_CREATE_FLAGS+=(-e "RC_MULTIPLEXER=${_rc_multiplexer}")
  _UP_CREATE_FLAGS+=(--label "rc.session.multiplexer=${_rc_multiplexer}")
  log "session.multiplexer: ${_rc_multiplexer}"
  # rip-cage-1f59.2: _rc_multiplexer intentionally NOT unset here — used by the new-container
  # attach block below. It is unset after that block.

  # rip-cage-n7kw.16.3: the image exists now; read its state declarations (one
  # read per rc up, cached) and warn, before any msb create, about a declared
  # dir the config persists from no host mount.
  _up_state_decls_load "$(_up_conf_image "$_UP_CAGE_CONF")" || true
  _up_warn_unpersisted_state "$_UP_CAGE_CONF" "${_UP_MOUNT_ROWS:-}"

  _up_prepare_create_mounts "$path" "$name"

  # The absent-source refusal preflight deferred (see _up_check_mount_sources),
  # now final: state sources exist, so an absent row is a real miss.
  if [[ -n "${_UP_MOUNT_SOURCES_DEFERRED:-}" ]] \
      && ! _UP_MOUNT_SOURCES_FINAL=1 _up_check_mount_sources "$_UP_CAGE_CONF" "${_UP_MOUNT_ROWS:-}" "$name" "$path"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Cage config ${_UP_CAGE_CONF} has mount row(s) whose host source does not exist: ${_UP_ABSENT_SOURCES_SUMMARY:-see stderr}" "MOUNT_SOURCE_ABSENT"
    exit 1
  fi

  _up_prepare_environment "$path" "$port" "$env_file" "$rc_cpus" "$rc_memory"

  # rip-cage-hhh.6 D3 (evolved, ADR-029 D2): rc.egress.config-override label so
  # rc doctor can surface the ADR-024 D1 workspace-base-URL-override posture
  # without a per-cage docker exec. (rc.egress.mode retired with the deleted
  # in-cage router — mode was the router's observe/block posture.)
  _UP_CREATE_FLAGS+=(--label "rc.egress.config-override=${rc_allow_config_override:-false}")

  # DCG POLICY RIDES THE RECIPE'S OWN MOUNT NOW (ADR-025 D1 transport note, as
  # ADR-031 D2 puts it: DCG policy is the recipe's business and was never rc's).
  # rc used to translate dcg.* from the retired schema into a merged TOML and
  # mount it here; with no dcg.* to read, a recipe that wants a policy file
  # declares the mount line in its own cage config — the same place every other
  # mount is declared, rather than a special case inside the launcher.

  # rip-cage-rj68 (S6): NO trailing "$IMAGE sleep infinity" positional here
  # (docker-specific CMD override — msb create has no command-override
  # positional at all; the image's own baked CMD keeps the sandbox alive,
  # confirmed live). The image comes from the config's own `image:` key,
  # not from any argv positional.

  _up_print_hidden_repos
  if ! _up_start_container "$name"; then
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      _up_json_output "$name" "created" "$path" "stopped" "failed"
      return 1
    fi
    exit 1
  fi
  # The gatekeeper, after a successful create and before init: a failed create
  # started nothing; a failed start stops the cage (kept, not removed) so the next rc up retries.
  if ! _up_host_tools_gatekeeper_fresh "$name"; then
    # Like a failed init: stop the cage (gracefully, never removed) so the next
    # rc up takes the stopped path (site 3, fresh gatekeeper, start, init)
    # instead of attaching to a cage whose init never ran.
    local _ht_log
    _ht_log="$(_up_host_tools_cage_state_dir "$name")/gatekeeper.log"
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      _msb_stop_graceful "$name" >/dev/null 2>&1
      _up_json_output "$name" "created" "$path" "stopped" "not-run" "" "$_ht_log"
      return 1
    fi
    echo "rc up: the host-tool gatekeeper did not start (log: ${_ht_log}). Stopping cage ${name}, init not run, so the next 'rc up' retries." >&2
    _msb_stop_graceful "$name"
    exit 1
  fi
  _up_init_container "$name"

  if [[ "$_UP_INIT_OK" == "false" ]]; then
    _up_stop_after_failed_init "$name" "$path" "created" "init failed"
    return 1
  fi

  # The applied-config snapshot is gone with the thing it snapshotted
  # (ADR-031 D2). It existed so `rc reload` could diff a MERGED effective
  # config against create-time intent; with one unmerged file read fresh at
  # every launch, the file on disk IS the current intent and the rc.cage-conf
  # label says which file that is.
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    _up_json_output "$name" "created" "$path" "running" "success"
    return
  fi
  # rip-cage-1f59.2 / rip-cage-61al.3: dispatch via the boot descriptor (new container — value still in _rc_multiplexer).
  local _att_rc=0
  _up_attach_multiplexer "$name" "${_rc_multiplexer:-none}" "$path" || _att_rc=$?
  unset _rc_multiplexer
  return "$_att_rc"
}

cmd_up() {
  local path="" port="" env_file=""
  # Empty = not given: the cage config's cpus:/memory: apply (rip-cage-g3ey).
  local rc_cpus="" rc_memory=""
  # Multi-session flags: --new calls the new_session hook for a new auto-named session;
  # --session <name> forwards NAME to the attach hook.  Mutually exclusive.
  local rc_up_new_session="" rc_up_session_name=""
  # ADR-024 D1 / rip-cage-hhh.5: per-invocation bypass for workspace base-URL redirect check.
  # When set, validator emits a warning instead of refusing.
  local rc_allow_config_override=""
  # rip-cage-y0u0: converge-on-up is DEFAULT-ON for a STOPPED cage: it
  # cold-recreates against the current cage config (loud announcement), and is
  # a plain resume when nothing changed (_up_converge_needed). --no-reload opts out (the old
  # resume-stale-with-a-hint behavior tsf2.9 shipped as the default). --reload
  # is kept as an explicit-intent synonym for the default on stopped cages
  # (it also gates the RUNNING-cage "not auto-recreating" notice below). A
  # RUNNING cage is NEVER auto-recreated regardless (warn-only). RC_UP_CONVERGE
  # is RETIRED (2026-07-21 flip decision, human sign-off) — no longer read
  # anywhere; the env var is now inert.
  local rc_up_reload="" rc_up_no_reload=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --conf) [[ $# -ge 2 ]] || _flag_needs_value "--conf" "a path"; _UP_CONF_FLAG="$2"; shift 2 ;;
      --replace) _UP_MSB_REPLACE="true"; shift ;;
      --port) [[ $# -ge 2 ]] || _flag_needs_value "--port" "a value"; port="$2"; shift 2 ;;
      --env-file) [[ $# -ge 2 ]] || _flag_needs_value "--env-file" "a value"; env_file="$2"; shift 2 ;;
      --cpus) [[ $# -ge 2 ]] || _flag_needs_value "--cpus" "a value"; rc_cpus="$2"; shift 2 ;;
      --memory) [[ $# -ge 2 ]] || _flag_needs_value "--memory" "a value"; rc_memory="$2"; shift 2 ;;
      --new) rc_up_new_session="true"; shift ;;
      --session) [[ $# -ge 2 ]] || _flag_needs_value "--session" "a value"; rc_up_session_name="$2"; shift 2 ;;
      --allow-config-override) rc_allow_config_override="true"; shift ;;
      --reload) rc_up_reload="true"; shift ;;
      --no-reload) rc_up_no_reload="true"; shift ;;
      # rip-cage-btgb (ADR-001 fail-loud): an unknown or retired flag used to
      # fall into the catch-all and be overwritten as the path, silently.
      -*)
        [[ "${OUTPUT_FORMAT:-human}" == "json" ]] && json_error "rc up: unknown flag '$1'" "UNKNOWN_FLAG"
        echo "Error: rc up: unknown flag '$1'. See 'rc --help' or docs/reference/cli-reference.md for the flags rc up takes." >&2
        exit 2 ;;
      *)
        # Keeping only the last of two paths would start the wrong project's cage.
        if [[ -n "$path" ]]; then
          [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "rc up: unexpected argument '$1'" "UNEXPECTED_ARGUMENT"
          echo "Error: rc up: unexpected argument '$1'. It takes one path, and already has '${path}'." >&2
          exit 2
        fi
        path="$1"; shift ;;
    esac
  done
  # --new and --session are mutually exclusive
  if [[ -n "$rc_up_new_session" ]] && [[ -n "$rc_up_session_name" ]]; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "--new and --session are mutually exclusive. Use one or the other." "FLAGS_CONFLICT"
    echo "Error: --new and --session are mutually exclusive. Use one or the other." >&2
    exit 2
  fi
  # rip-cage-y0u0 point 4: --reload and --no-reload are mutually exclusive
  # (one asks to converge explicitly, the other opts out of the default).
  if [[ -n "$rc_up_reload" ]] && [[ -n "$rc_up_no_reload" ]]; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "--reload and --no-reload are mutually exclusive. Use one or the other." "FLAGS_CONFLICT"
    echo "Error: --reload and --no-reload are mutually exclusive. Use one or the other." >&2
    exit 2
  fi
  if [[ -z "$path" ]]; then
    path="."
  fi

  validate_path "$path"
  path="$VALIDATED_PATH"

  # ---------------------------------------------------------------------
  # THE MOUNT-SIDE FLOOR. Everything in this block runs BEFORE any msb call
  # — before the image probes, before any label read, before create. That
  # ordering is the whole point: a config that would show a credential store
  # into a cage, or a protected-paths list rc cannot read, must stop rc
  # while the cage still does not exist (ADR-031 D2, D5(a)/D5(d)).
  # ---------------------------------------------------------------------
  _up_preflight_config

  _up_preflight_workspace

  local _image_absent _UP_BOOT_IMAGE=""
  _up_image_sync

  local name_disambiguated name wt_detected wt_name wt_main_git wt_error git_hooks_ro state _inspect_exit
  _up_resolve_cage
  _up_warn_beads_hooks "$path"

  _up_replace_existing

  _up_check_existing_cage

  if [[ "$DRY_RUN" == "true" ]]; then
    local would_action
    if [[ "$state" == "running" ]]; then
      # rip-cage-3y9g: RESUME-GUARDS-DRY-RUN-RUNNING BEGIN (mirrors the real
      # running branch below — see RESUME-GUARDS-REAL-RUNNING). All guards
      # here are read-only (label read + recompute + compare) —
      # safe under --dry-run.
      _up_resolve_resume_image_drift_running "$name" "$path"
      # rip-cage-3y9g: RESUME-GUARDS-DRY-RUN-RUNNING END
      # Check site 3 (read-only): a defective declaration refuses rc up here
      # exactly as the real attach would.
      if ! _up_host_tools_site3_ok "$name" attach; then _up_refuse_host_tools_decl "$name"; fi
      _up_warn_create_only_flags "$name"
      would_action="would_attach"
    elif [[ "$state" == "exited" ]]; then
      _up_dry_run_plan_stopped
    elif [[ "$_inspect_exit" -ne 0 ]]; then
      # msb inspect failed → container is absent; create new.
      would_action="would_create"
    else
      # Unrecognized state (allowlist exhausted) — fail loud per ADR-001.
      # Reachable under msb (_msb_sandbox_state's "unknown" fallback).
      _up_refuse_unrecognized_state "$name" "$state" "$path"
      return 1
    fi

    _up_dry_run_report
    return 0
  fi

  if [[ "$state" == "running" ]]; then
    _up_attach_running
    return
  elif [[ "$state" == "exited" ]]; then
    _up_resume_stopped
    return
  elif [[ "$_inspect_exit" -ne 0 ]]; then
    : # container absent — fall through to "New container" block below
  else
    # Unrecognized state (allowlist exhausted) — fail loud per ADR-001. This
    # IS reachable under msb (_msb_sandbox_state's "unknown" fallback for
    # any status besides Running/Stopped).
    _up_refuse_unrecognized_state "$name" "$state" "$path"
    return 1
  fi

  _up_provision_image

  _up_create_cage
}


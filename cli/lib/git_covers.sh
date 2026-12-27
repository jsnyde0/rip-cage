#!/usr/bin/env bash
# cli/lib/git_covers.sh -- the nested-repo rules of the mount-side floor: the
# classification of repos below a read-write mount (hide / skip) and the
# exec-cover lines rc up emits for them (ADR-002 D11, rip-cage-rsh9.17).
#
# Sourced by cli/lib/protected_paths.sh, never by rc directly. At call time it
# needs functions from protected_paths.sh (_protected_paths_enforce,
# _protected_paths_conf_targets, _protected_paths_hidden_repo_dir and the
# others its bodies name); it defines only functions and runs nothing on load.
# Bash 3.2 compatible (ADR-008 D5).

# --------------------------------------------------------------------------
# _git_class_guests KIND CLASSIFICATION -- the guest paths of the KIND ("hide"
# or "skip") lines of a _git_classify_repos result, one per line.
# --------------------------------------------------------------------------
_git_class_guests() {
  printf '%s\n' "$2" | awk -F'\t' -v k="$1" '$1 == k { print $3 }'
}

# --------------------------------------------------------------------------
# _git_classify_repos CONF_FILE [ROWS]
#
# ADR-002 D11 (evolved 2026-11-11, rip-cage-rsh9.17). Classify every repo
# nested below a read-write mount ONCE, before either enforcer runs; rc up
# passes the result to both as an argument (the enforcers run inside $(...),
# so data handed in crosses it and a temp file would not need to). Prints one
# line per entry, TAB-separated:
#
#   hide<TAB>HOST_REPO_DIR<TAB>GUEST_REPO_PATH   hidden: one ro README mount
#   skip<TAB>HOST_REPO_DIR<TAB>GUEST_REPO_PATH   under (or on) a directory that
#                                                gets a protected-name tmpfs:
#                                                both enforcers emit nothing
#                                                at or under it
#
# The hide lines are the hidden set the converge label hashes and `rc up`
# prints (rip-cage-rsh9.17.3.3); no caller needs to scan again.
#
# For a repo at relative path r of a read-write view (host root H, guest G):
# the guest path is P = G/r.
#   - r empty: the view's mount root, D11 treatment, not classified here.
#   - another mount's target lies strictly between G and P, or equals P, from
#     any source: that deeper mount owns it -- nothing for this view.
#   - P under a tmpfs the protected-paths pass places: skip.
#   - some read-write config line has the repo's directory as its source: a
#     mount root everywhere, covered by _git_exec_covers, never hidden.
#   - otherwise hidden at P. A hide outranks everything beneath it.
# Refuses, before any msb call, naming the mount, the repo and the two fixes:
#   (a) a config mount whose target lies strictly inside a hidden repo;
#   (b) a read-write config mount whose source is, or lies inside, a .git
#       directory (any repo, whatever its target).
#
# debt: runs _protected_paths_enforce once more (no sets) to learn which
# directories get a tmpfs, and walks each view for .git beside the later
# covers walk. Ceiling: a tree whose walk takes seconds pays it three times;
# upgrade when one scan can feed all three.
# --------------------------------------------------------------------------
_git_classify_repos() {
  local _conf="$1"
  local -a _depth_args=()
  # The enforcers refuse a bad depth, under their own JSON codes; the
  # classifier only ever refuses for the two nested-repo rules below.
  _protected_paths_depth_args "" 2>/dev/null || return 0
  local _mounts
  _mounts="$(_protected_paths_conf_rows "$@")" || return 1
  [[ -z "${_mounts}" ]] && return 0

  local _host _guest _mode _t _c _label
  local _targets="" _rw_phys=$'\n' _tmpfs="" _hidden="" _skipped=""

  # (b) a read-write source with a .git path component.
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -n "${_host}" && "${_mode}" != "ro" ]] || continue
    # .git matches case-insensitively: a case-insensitive host FS (macOS) opens
    # .GIT/hooks as the real thing (rip-cage-knve).
    case "/$(printf '%s' "${_host}" | tr '[:upper:]' '[:lower:]')/" in
      */.git/*)
        echo "Error: the cage config ${_conf} mounts ${_host} read-write at ${_guest}, and that source is, or lies inside, a .git directory. A guest could write the repo's config or hooks through it, which the host's git runs. Refusing to launch before any msb call (ADR-002 D11). Fix: mount it read-only, or drop the line." >&2
        return 1 ;;
    esac
  done <<< "${_mounts}"

  # (b2) the same for .beads (rip-cage-p4ss.14): a source that IS one is covered
  # by _git_exec_covers; one that lies inside, or spells it `.beads/.`, is not.
  local _phys
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -n "${_host}" && "${_mode}" != "ro" ]] || continue
    while [[ "${_host}" == */ && "${_host}" != "/" ]]; do _host="${_host%/}"; done
    if [[ -d "${_host}" ]]; then
      _phys="$(cd -P "${_host}" 2>/dev/null && pwd -P)" || _phys="${_host}"
    else
      _phys="$(cd -P "$(dirname "${_host}")" 2>/dev/null && pwd -P)/${_host##*/}"
    fi
    [[ "${_phys##*/}" == .beads && "${_host##*/}" == .beads ]] && _phys="${_phys%/.beads}"
    case "$(printf '%s' "${_phys}" | tr '[:upper:]' '[:lower:]')/" in
      */.beads/*)
        echo "Error: the cage config ${_conf} mounts ${_host} read-write at ${_guest}, and that source lies inside a .beads directory. A guest could write a hook or a redirection through it, which the host's bd runs. Refusing to launch before any msb call (ADR-002 D11). Fix: mount it read-only, mount the .beads directory itself, or drop the line." >&2
        return 1 ;;
    esac
  done <<< "${_mounts}"

  # Every config mount target, whatever its kind, owns its subtree.
  local _all_targets
  _all_targets="$(_protected_paths_conf_targets "${_conf}")" || return 1
  while IFS=$'\t' read -r _label _guest; do
    [[ -n "${_guest}" ]] && _targets+="${_guest%/}"$'\n'
  done <<< "${_all_targets}"
  while IFS=$'\t' read -r _host _guest _mode; do
    if [[ -n "${_host}" && "${_mode}" != "ro" && -d "${_host}" ]]; then
      _rw_phys+="$(cd -P "${_host}" 2>/dev/null && pwd -P)"$'\n'
    fi
  done <<< "${_mounts}"

  # Which directories get a tmpfs (the skip set's source of truth), asked of
  # the protected-paths pass in a mode that cannot refuse: content a hide makes
  # invisible must not stop the launch, and a real refusal belongs to the
  # enforcer's own call under its own JSON code.
  _c="$(_protected_paths_enforce "${_conf}" "${_mounts}" --tmpfs-only 2>/dev/null)" || return 0
  _tmpfs="$(printf '%s\n' "${_c}" | awk '$0 == "--tmpfs" { getline; print }')"

  local _entry _rel _rdir _p _deeper
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" || "${_mode}" == "ro" ]] && continue
    while [[ "${_host}" == */ && "${_host}" != "/" ]]; do _host="${_host%/}"; done
    [[ -d "${_host}" ]] || continue
    while IFS= read -r _entry; do
      [[ -z "${_entry}" ]] && continue
      _rel="${_entry#"${_host}/"}"
      # Unplaceable: _git_exec_covers refuses it under its own code.
      [[ "${_rel}" == "${_entry}" ]] && continue
      [[ "${_rel}" == ".git" ]] && continue
      _rdir="$(dirname "${_rel}")"
      _p="${_guest%/}/${_rdir}"
      # The deepest mount owns its subtree.
      _deeper=false
      while IFS= read -r _t; do
        [[ -n "${_t}" && "${_t}" == "${_guest%/}/"* ]] && _git_at_or_under "${_p}" "${_t}" && { _deeper=true; break; }
      done <<< "${_targets}"
      [[ "${_deeper}" == true ]] && continue
      if _git_at_or_under "${_p}" "${_tmpfs}"; then
        _skipped+="skip"$'\t'"${_host}/${_rdir}"$'\t'"${_p}"$'\n'
        continue
      fi
      # A .git pointer FILE (submodule, --separate-git-dir) is never hidden:
      # _git_exec_covers keeps its ro line unless the skip set above applies.
      [[ -d "${_entry}" ]] || continue
      # A repo some read-write line mounts by its own directory is a mount
      # root everywhere: _git_exec_covers covers it, nothing hides it.
      _phys="$(cd -P "${_host}/${_rdir}" 2>/dev/null && pwd -P)"
      [[ -n "${_phys}" && "${_rw_phys}" == *$'\n'"${_phys}"$'\n'* ]] && continue
      _hidden+="hide"$'\t'"${_host}/${_rdir}"$'\t'"${_p}"$'\n'
    done < <(find "${_host}" ${_depth_args[@]+"${_depth_args[@]}"} -name .git -print -prune 2>/dev/null | LC_ALL=C sort)
  done <<< "${_mounts}"

  # A hide outranks everything beneath it: drop a hidden entry under another.
  local _line _hg _kept="" _other
  while IFS= read -r _line; do
    [[ -z "${_line}" ]] && continue
    _hg="${_line##*$'\t'}"
    _other=""
    while IFS= read -r _c; do
      [[ -n "${_c}" && "${_c}" != "${_hg}" && "${_hg}" == "${_c}/"* ]] && { _other=1; break; }
    done < <(_git_class_guests hide "${_hidden}")
    [[ -z "${_other}" ]] && _kept+="${_line}"$'\n'
  done <<< "${_hidden}"
  _hidden="${_kept}"

  # (a) a config mount targeted strictly inside a hidden repo.
  local _hh _hg2
  while IFS=$'\t' read -r _label _guest; do
    [[ -n "${_guest}" ]] || continue
    while IFS=$'\t' read -r _c _hh _hg2; do
      [[ -n "${_hg2}" && "${_guest%/}" == "${_hg2}/"* ]] || continue
      echo "Error: the cage config ${_conf} mounts ${_label} at ${_guest}, inside ${_hg2}, which rc hides (the repo ${_hh}, ADR-002 D11): a mount inside a hidden repo would defeat the hide. Refusing to launch before any msb call. Fix: mount that repo by its own read-write line, or drop the inner line." >&2
      return 1
    done <<< "${_hidden}"
  done <<< "${_all_targets}"

  printf '%s' "${_hidden}" | LC_ALL=C sort -u
  printf '%s' "${_skipped}" | LC_ALL=C sort -u
  return 0
}

# --------------------------------------------------------------------------
# _git_exec_covers CONF_FILE ROWS CLASS
#
# ADR-002 D11 (evolved 2026-10-16, rip-cage-rsh9.2). A guest that can write a
# repo's .git/config can name a command the HOST runs: core.fsmonitor fires on
# the host's next `git status` or IDE refresh, and filter drivers, `!` aliases,
# core.hooksPath and core.sshCommand do the same on other verbs. So for every
# git repo inside a read-write bind mount of the cage config -- not only the
# `rc up` argument -- this prints mounts that make the exec-bearing parts
# read-only:
#
#   <repo>/.git          rw, over itself -- a PIN: a mount point cannot be
#                        renamed, so `mv .git elsewhere && git init` fails
#                        (measured: EBUSY) instead of handing the host a
#                        fresh .git/config the guest wrote
#   <repo>/.git/...      ro: every config source and pointer file git reads
#                        that exists at launch (_git_exec_ro_covers)
#
# and the same for each submodule gitdir under .git/modules (the host's `git
# status` recurses into submodules and reads their config). A `.git` FILE -- a
# submodule's or linked worktree's `gitdir:` pointer -- is mounted ro over
# itself, so it cannot be repointed at a gitdir the guest wrote; besides the
# scan, each repo's .gitmodules names where those files sit. Repos are found to
# the same depth the protected-paths scan walks: unlimited unless
# $RC_PROTECTED_SCAN_DEPTH caps it. Read-only mounts are skipped, and so is anything
# under a read-only mount mounted on top of this rw one (its target deeper than
# this mount's): a rw pin there would re-expose it. A ro mount BENEATH a rw one
# shadows nothing -- the guest sees the rw mount's repos, so they are covered.
#
# CLASS is the _git_classify_repos result: a repo nested below the view's root
# is not covered: a hidden one gets one -v <rc-cache>/hidden-repo:<guest
# path>:ro line and nothing beneath it, a skipped one (under a protected-name
# tmpfs) gets nothing, and every deeper mount of ANY mode owns its subtree.
#
# Prints msb argv tokens, one per line, for _UP_PROTECTED_COVERS.
#
# The same walk finds every .beads directory (rip-cage-p4ss.14): the host's bd
# runs scripts a guest can write there. Each is one `--rc-beads` line followed
# by KIND<TAB>HOST<TAB>GUEST, never an msb token: the caller keeps them in
# _UP_BEADS_DIRS and _up_beads_argv turns them into mounts once the .beads mounts
# rc itself adds are known. KIND is
#   mount  the config line mounts the .beads itself: covers, no pin
#   full   pin plus covers (_beads_exec_covers): it holds a database, or it
#          sits at the mount root of a tree that is no linked worktree, where
#          an agent may still create one
#   ro     the whole directory read-only: no database, so no bd state to write,
#          and an empty redirect file there would break the host's bd (it reads
#          one as "this worktree has its own .beads")
#
# COSTS, accepted by the human ruling: in-cage git cannot write repo config, so
# `git push -u`, `--set-upstream-to` and `--track` push or branch but record
# no upstream (git prints "could not write config file", exits 0), `git remote
# add` fails, and a repo-local `git config` fails. The image's system gitconfig
# sets push.default=current so a bare `git push` still works.
#
# NOT COVERED: msb can only cover a path that exists, and the pinned .git stays
# writable, so a file git honours that is ABSENT at launch can be created:
# .git/commondir (redirects the whole config to a dir the guest wrote),
# .git/hooks or .git/info when missing. Also a repo or submodule the guest
# creates after launch, and any repo past a set $RC_PROTECTED_SCAN_DEPTH cap. Like every
# cover, a guest root can umount it (see the header of cli/lib/protected_paths.sh). Follow-up:
# rip-cage-rsh9.14.
# --------------------------------------------------------------------------
_git_exec_covers() {
  local _conf="$1"
  # Same depth bound, and the same fail-closed check, as
  # _protected_paths_enforce's scan. No prune: lines here: a repo under
  # node_modules still has a config the host's tools may read.
  local -a _depth_args=()
  _protected_paths_depth_args "ADR-002 D11" || return 1
  local _mounts="$2"
  [[ -z "${_mounts}" ]] && return 0

  # The deepest mount of ANY mode owns its subtree, a hidden repo gets exactly
  # one hide line and nothing beneath it, and a skipped repo gets nothing.
  local _host _guest _mode _hide_g _skip_g _all_targets="" _hide_done=""
  _hide_g="$(_git_class_guests hide "$3")"
  _skip_g="$(_git_class_guests skip "$3")"
  # Every config mount target, whatever its kind (a named volume or tmpfs
  # laid on a nested repo owns it as a bind would).
  local _tlabel _tlist
  _tlist="$(_protected_paths_conf_targets "${_conf}")" || return 1
  while IFS=$'\t' read -r _tlabel _guest; do
    [[ -n "${_guest}" ]] && _all_targets+="${_guest%/}"$'\n'
  done <<< "${_tlist}"

  local _entry _rel _g _sub _gitfiles _root _p _pg _queue _shadow _t _beads_ro _kind
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" ]] && continue
    [[ "${_mode}" == "ro" ]] && continue
    # Only a mount DEEPER than this one shadows it (the deepest mount owns its
    # subtree): a ro mount above a rw one leaves the rw repos writable.
    _shadow=""
    while IFS= read -r _t; do
      [[ -n "${_t}" && "${_t}" == "${_guest%/}/"* ]] && _shadow+="${_t}"$'\n'
    done <<< "${_all_targets}"
    while [[ "${_host}" == */ && "${_host}" != "/" ]]; do _host="${_host%/}"; done
    [[ -d "${_host}" ]] || continue

    _gitfiles=""
    _queue=""
    _beads_ro=""
    while IFS= read -r _entry; do
      [[ -z "${_entry}" ]] && continue
      if [[ "${_entry}" == "${_host}" && "${_entry##*/}" == .beads ]]; then
        printf '%s\n' --rc-beads "mount"$'\t'"${_entry}"$'\t'"${_guest%/}"
        continue
      fi
      _rel="${_entry#"${_host}/"}"
      if [[ "${_rel}" == "${_entry}" ]]; then
        echo "Error: the cage config ${_conf} mounts ${_host}, and rc found the git dir ${_entry} but could not place it under that mount to cover its config. Refusing to launch rather than leaving it writable (ADR-002 D11, fail closed)." >&2
        return 1
      fi
      _g="${_guest%/}/${_rel}"
      _git_at_or_under "${_g}" "${_shadow}" && continue
      if [[ "${_entry##*/}" == .beads ]]; then
        [[ -L "${_entry}" || -d "${_entry}" ]] || continue
        _git_at_or_under "${_g}" "${_hide_g}" && continue
        _git_at_or_under "${_g}" "${_skip_g}" && continue
        _git_at_or_under "${_g}" "${_beads_ro}" && continue
        if [[ "${_entry}${_g}" == *:* ]]; then
          echo "Error: ${_entry} has ':' in its path. The host's bd runs hooks from a .beads directory, and rc cannot make this one read-only: msb rejects ':' in a mount path and has no escape for it. Refusing to launch before any msb call (ADR-002 D11, fail closed). Fix: rename the folder, or mount the folder it is in read-only." >&2
          return 1
        fi
        _kind=ro
        if [[ -L "${_entry}" ]]; then
          _kind=link
        elif _beads_has_db "${_entry}" || { [[ "${_rel}" == .beads ]] && ! _git_is_linked_worktree "${_host}"; }; then
          _kind=full
        else
          _beads_ro+="${_g}"$'\n'
        fi
        printf '%s\n' --rc-beads "${_kind}"$'\t'"${_entry}"$'\t'"${_g}"
        continue
      fi
      # Inside a .beads mounted read-only as a whole: a rw pin would re-expose it.
      _git_at_or_under "${_g}" "${_beads_ro}" && continue
      _pg="${_g%/.git}"
      if [[ -d "${_entry}" ]] && _git_set_has "${_pg}" "${_hide_g}"; then
        # One hide per (repo, guest path); nothing else for it.
        if [[ "${_hide_done}" != *$'\n'"${_pg}"$'\n'* ]]; then
          _protected_paths_hidden_repo_ensure || return 1
          printf '%s\n' -v "$(_protected_paths_hidden_repo_dir):${_pg}:ro"
          _hide_done+=$'\n'"${_pg}"$'\n'
        fi
        continue
      fi
      _git_at_or_under "${_pg}" "${_hide_g}" && continue
      _git_at_or_under "${_pg}" "${_skip_g}" && continue
      _queue+="$(dirname "${_entry}")"$'\n'
      if [[ -f "${_entry}" ]]; then
        _gitfiles+="${_entry}"$'\t'"${_g}"$'\n'
        continue
      fi
      [[ -d "${_entry}" ]] || continue
      _git_exec_covers_one "${_entry}" "${_g}" || return 1
      # Submodule gitdirs, at any nesting: a dir under .git/modules holding a
      # config beside HEAD and objects (a branch named `config` is a file
      # under refs/, with no HEAD beside it).
      if [[ -d "${_entry}/modules" ]]; then
        while IFS= read -r _sub; do
          [[ -z "${_sub}" ]] && continue
          _sub="$(dirname "${_sub}")"
          [[ -f "${_sub}/HEAD" && -d "${_sub}/objects" ]] || continue
          _git_exec_covers_one "${_sub}" "${_g}${_sub#"${_entry}"}" || return 1
        done < <(find "${_entry}/modules" -name objects -prune -o -type f -name config -print 2>/dev/null | LC_ALL=C sort)
      fi
    done < <(find "${_host}" ${_depth_args[@]+"${_depth_args[@]}"} \( -name .git -prune -o -name .beads \) -print 2>/dev/null | LC_ALL=C sort)

    # Submodule .git files a capped scan missed: each repo's .gitmodules
    # names their paths. Walked as a queue so nested submodules are found.
    while [[ -n "${_queue}" ]]; do
      _root="${_queue%%$'\n'*}"
      _queue="${_queue#*$'\n'}"
      [[ -f "${_root}/.gitmodules" ]] || continue
      while IFS= read -r _p; do
        [[ -z "${_p}" ]] && continue
        _entry="${_root}/${_p}/.git"
        [[ -f "${_entry}" ]] || continue
        _rel="${_entry#"${_host}/"}"
        [[ "${_rel}" == "${_entry}" ]] && continue
        _g="${_guest%/}/${_rel}"
        _git_at_or_under "${_g}" "${_shadow}" && continue
        _git_at_or_under "${_g%/.git}" "${_hide_g}" && continue
        _git_at_or_under "${_g%/.git}" "${_skip_g}" && continue
        _gitfiles+="${_entry}"$'\t'"${_g}"$'\n'
        _queue+="${_root}/${_p}"$'\n'
      done < <(git config -f "${_root}/.gitmodules" --get-regexp '^submodule\..*\.path$' 2>/dev/null | cut -d' ' -f2-)
    done

    while IFS=$'\t' read -r _entry _g; do
      [[ -n "${_entry}" ]] && printf '%s\n' -v "${_entry}:${_g}:ro"
    done < <(printf '%s' "${_gitfiles}" | LC_ALL=C sort -u)
  done <<< "${_mounts}"
  return 0
}

# _git_is_linked_worktree DIR -- DIR/.git is a pointer file to a gitdir that
# names a common dir. A submodule's or a --separate-git-dir pointer does not.
# A pointer that does not resolve counts as linked, the read-only side.
_git_is_linked_worktree() {
  local _gd
  [[ -f "$1/.git" ]] || return 1
  _gd="$(sed -n 's/^gitdir: //p' "$1/.git" 2>/dev/null | head -1)"
  [[ "${_gd}" == /* ]] || _gd="$1/${_gd}"
  [[ ! -d "${_gd}" || -f "${_gd}/commondir" ]]
}

# _beads_has_db DIR -- true when DIR holds a bd database (bd's own test,
# hasBeadsDatabase, plus the proxied-server directory), or is in use by a
# running Dolt server.
_beads_has_db() {
  local _f
  [[ -d "$1/embeddeddolt" || -d "$1/dolt" || -d "$1/proxieddb" || -f "$1/dolt-server.port" ]] && return 0
  for _f in "$1"/*.db; do [[ -f "${_f}" ]] && return 0; done
  return 1
}

# --------------------------------------------------------------------------
# _beads_exec_covers HOST_BEADS GUEST_BEADS [COVERED]
#
# rip-cage-p4ss.14 (ADR-002 D11). Read-only mounts over every file in one
# .beads directory that makes the host's bd run a script the guest wrote.
# Measured on bd 1.3.4, each with a plain host `bd create`:
#   hooks/              on_create, on_update and on_close are run
#   redirect            names another .beads, whose hooks are run
#   .env                may set BEADS_DIR, the same redirection
#   config.yaml,        a `db:` key does the same; dolt.auto-push would make
#   config.local.yaml   every write also run git
# A missing one could be created by the guest, so rc creates it EMPTY on the
# host first (bd reads an empty one as absent), says so in one line, and covers
# it; it creates only where nothing exists, and refuses on a symlink or any
# other odd type. --dry-run writes nothing and says "Would create". Same rules
# as config.worktree in _git_exec_ro_covers.
#
# COVERED lists guest paths that already have a protected-paths cover (a .env
# with content in it): that cover hides the content, so it stays.
#
# COST: in a cage, `bd config set` and `bd dolt remote add` cannot write
# config.yaml. NOT COVERED: Dolt's own state, which bd must write. A host
# `bd dolt push` or `bd dolt pull` runs git on a remote and a git cache named
# there, so a guest can still reach a command through those two verbs.
# --------------------------------------------------------------------------
_beads_exec_covers() {
  local _h="$1" _g="$2" _n _p _odd="" _would="" _missing=""
  for _n in hooks redirect .env config.yaml config.local.yaml; do
    _git_set_has "${_g}/${_n}" "${3:-}" && continue
    _p="${_h}/${_n}"
    if [[ ! -e "${_p}" && ! -L "${_p}" ]]; then
      # Named here, made by _beads_create_missing once nothing can refuse the
      # launch any more: a preview or a refused launch leaves no file behind.
      if [[ ! -w "${_h}" ]]; then _missing+=" ${_p}"; continue; fi
      _would+=" ${_p}"
      printf '%s\n' -v "${_p}:${_g}/${_n}:ro"
      continue
    fi
    if [[ -L "${_p}" ]] || { [[ "${_n}" == hooks ]] && [[ ! -d "${_p}" ]]; } || { [[ "${_n}" != hooks ]] && [[ ! -f "${_p}" ]]; }; then
      _odd+=" ${_p}"
      continue
    fi
    printf '%s\n' -v "${_p}:${_g}/${_n}:ro"
  done
  if [[ -n "${_odd}" ]]; then
    echo "Error: the host's bd reads these to decide which scripts to run, and each is a symlink or not the expected type:${_odd}. rc can only make a plain directory (hooks) or a plain file (the others) read-only. Replace each with a plain one on the host and rerun. Refusing to launch rather than leaving them writable (ADR-002 D11, fail closed)." >&2
    return 1
  fi
  if [[ -n "${_missing}" ]]; then
    echo "Error: rc could not create these empty:${_missing}. A guest could create one and make the host's bd run its script, and rc can only make a path that exists read-only. Create them on the host (hooks is a directory, the rest are empty files) and rerun. Refusing to launch rather than leaving them open (ADR-002 D11, fail closed)." >&2
    return 1
  fi
  [[ -n "${_would}" && "${DRY_RUN:-}" == "true" ]] && echo "Would create${_would} empty: the host's bd takes hooks and redirections from them (--dry-run writes nothing; the real launch creates them and mounts them read-only)." >&2
  return 0
}

# _beads_create_missing ARGV... -- make, empty, the files the read-only .beads
# lines of the final `msb create` argv name and the host lacks. Called right
# before that create, after every check that can refuse it. Exclusive create:
# mkdir and noclobber both refuse a name that appears in between. A .beads that
# became a symlink since the scan refuses: the files would land elsewhere.
_beads_create_missing() {
  local _t _prev="" _p _created=""
  for _t in "$@"; do
    if [[ "${_prev}" == "-v" && "${_t}" == *:ro ]]; then
      _p="${_t%%:*}"
      case "${_p}" in
        */.beads/hooks|*/.beads/redirect|*/.beads/.env|*/.beads/config.yaml|*/.beads/config.local.yaml)
          if [[ -L "${_p%/*}" || -L "${_p}" ]]; then
            echo "Error: ${_p} or its .beads directory became a symlink while rc was starting. Refusing to launch (ADR-002 D11, fail closed). Check what is there, then rerun." >&2
            return 1
          fi
          if [[ ! -e "${_p}" ]]; then
            if [[ "${_p##*/}" == hooks ]]; then mkdir "${_p}" 2>/dev/null; else ( set -C; : > "${_p}" ) 2>/dev/null; fi || {
              echo "Error: rc could not create ${_p} empty, and it can only make a path that exists read-only. Create it on the host (hooks is a directory, the rest are empty files) and rerun. Refusing to launch (ADR-002 D11, fail closed)." >&2
              return 1
            }
            _created+=" ${_p}"
          fi ;;
      esac
    fi
    _prev="${_t}"
  done
  [[ -n "${_created}" ]] && echo "Note: rc created these empty (bd reads an empty one as absent) to mount them read-only, so a cage cannot make the host's bd run a script:${_created}" >&2
  return 0
}

# _beads_stray_store BEADS_DIR RW_ROOTS -- bd also takes hooks from the folder
# a .beads names in redirect, in .env (BEADS_DIR) or in its config (db:, whose
# parent it is). rc does not copy how bd reads those; it accepts a value only
# when it can prove no cage writes there, and prints "FILE<TAB>VALUE<TAB>WHY"
# for the first one it cannot. Accepted:
#   - this .beads itself (for db:, a database directly inside it)
#   - the existing .beads at the top of a RW_ROOTS folder: pinned and covered,
#     and with no parent folder a guest could rename
#   - a path no component of which lies in a RW_ROOTS folder, so no guest can
#     swap one for a symlink or a folder of its own
# Only the value is printed, never another line of .env.
_beads_stray_store() {
  local _self _f _v _why
  _self="$(cd -P "$1" 2>/dev/null && pwd -P)" || return 0
  while IFS=$'\t' read -r _f _v; do
    [[ -n "${_v}" ]] || continue
    _why="$(_beads_pointer_why "${_self}" "${_f}" "${_v}" "$2")"
    if [[ -n "${_why}" ]]; then
      printf '%s\t%s\t%s\n' "${_f}" "${_v}" "${_why}"
      return 0
    fi
  done < <(
    [[ -f "$1/redirect" ]] && awk '{ sub(/^[ \t]+/, ""); sub(/[ \t\r]+$/, "") } $0 != "" && !/^#/ { print "redirect\t" $0; exit }' "$1/redirect" 2>/dev/null
    # KEY=value and KEY: value, an optional export, quotes, a trailing comment.
    [[ -f "$1/.env" ]] && awk -v q="[\"']" '/^[ \t]*(export[ \t]+)?BEADS_DIR[ \t]*[=:]/ {
        sub(/^[ \t]*(export[ \t]+)?BEADS_DIR[ \t]*[=:][ \t]*/, ""); sub(/[ \t\r]+$/, "")
        c = substr($0, 1, 1)
        if (c ~ q) { $0 = substr($0, 2); n = index($0, c); if (n) $0 = substr($0, 1, n - 1) } else sub(/[ \t]+#.*$/, "")
        print ".env\t" $0 }' "$1/.env" 2>/dev/null
    for _f in config.yaml config.local.yaml; do
      [[ -s "$1/${_f}" ]] && yq -o=json '.' "$1/${_f}" 2>/dev/null \
        | jq -r --arg f "${_f}" 'objects | to_entries[] | select(.key | ascii_downcase == "db") | "\($f)\t\(.value | strings)"' 2>/dev/null
    done
    true
  )
  return 0
}

# _beads_pointer_why SELF FILE VALUE RW_ROOTS -- print why VALUE is not accepted
# (see _beads_stray_store); nothing when it is. SELF is a physical path.
_beads_pointer_why() {
  local _self="$1" _f="$2" _v="$3" _roots="$4" _db="" _p _cur="" _c _rest _ph _t _store
  [[ "${_f}" == config* ]] && _db=1
  if [[ "${_v}" == *[\$\`\\\"\']* || "${_v}" == "~"* ]]; then
    echo "rc cannot tell which folder that is"; return 0
  fi
  if [[ "${_v}" != /* ]]; then
    if [[ "${_f}" == redirect ]]; then
      # bd joins it to the project folder and drops each .. by name.
      _p="${_self%/*}"
      while :; do
        case "${_v}" in
          ./*) _v="${_v#./}" ;;
          ../*) _v="${_v#../}"; _p="${_p%/*}" ;;
          ..) _v=""; _p="${_p%/*}" ;;
          *) break ;;
        esac
      done
      _v="${_p}/${_v}"
    else
      while [[ "${_v}" == ./* ]]; do _v="${_v#./}"; done
      _v="${_v%/}"
      [[ "${_v}" == .beads ]] && return 0
      [[ -n "${_db}" && "${_v}" == .beads/* && "${_v#.beads/}" != */* && "${_v}" != .beads/.. ]] && return 0
      echo "a relative path, which bd reads from whatever folder it is run in"; return 0
    fi
  fi
  if [[ "${_v}/" == */../* ]]; then
    echo "rc cannot tell which folder that is"; return 0
  fi
  _v="$(printf '%s' "${_v}/" | sed -e 's#/\(\./\)\{1,\}#/#g' -e 's#//*#/#g')"
  _v="${_v%/}"
  # Itself, by its own path.
  [[ "${_v}" == "${_self}" ]] && return 0
  [[ -n "${_db}" && "${_v%/*}" == "${_self}" ]] && return 0
  # Walk it: the first component that is in a folder a cage can write decides.
  _rest="${_v#/}/"
  while [[ -n "${_rest}" ]]; do
    _c="${_rest%%/*}"; _rest="${_rest#*/}"
    _cur+="/${_c}"
    _ph="$(cd -P "${_cur}" 2>/dev/null && pwd -P)" || break
    while IFS= read -r _t; do
      [[ -n "${_t}" ]] || continue
      [[ "${_ph}" == "${_t}" || "${_ph}" == "${_t%/}/"* ]] || continue
      if [[ "${_ph}" == "${_t}" && -d "${_ph}/.beads" && ! -L "${_ph}/.beads" ]]; then
        [[ "${_rest}" == .beads/ ]] && return 0
        [[ -n "${_db}" && "${_rest}" == .beads/*/ && "${_rest#.beads/}" != */*/ ]] && return 0
      fi
      if [[ "${_ph}" == "${_self}" ]]; then
        [[ -z "${_rest}" ]] && return 0
        [[ -n "${_db}" && "${_rest}" != */*/ ]] && return 0
      fi
      echo "a cage can write there, and it is not a .beads that rc covers"; return 0
    done <<< "${_roots}"$'\n'"${_self}"
  done
  # Out of every cage's reach, unless a config line opens a part bd reads.
  for _store in "${_v}" ${_db:+"${_v%/*}"}; do
    _ph="$(cd -P "${_store}" 2>/dev/null && pwd -P)" || continue
    while IFS= read -r _t; do
      case "${_t}" in
        "${_ph}/hooks"|"${_ph}/hooks/"*|"${_ph}/.env"|"${_ph}/config.yaml"|"${_ph}/config.local.yaml")
          echo "the config mounts ${_t} read-write"; return 0 ;;
      esac
    done <<< "${_roots}"
  done
  return 0
}

# _git_set_has GUEST SET -- true when GUEST is exactly one of SET (newline-separated
# guest paths).
_git_set_has() {
  local _t
  while IFS= read -r _t; do
    [[ -n "${_t}" && "$1" == "${_t}" ]] && return 0
  done <<< "$2"
  return 1
}

# _git_at_or_under GUEST_PATH TARGETS -- true when GUEST_PATH is at or under
# one of TARGETS (newline-separated guest paths).
_git_at_or_under() {
  local _t
  while IFS= read -r _t; do
    [[ -n "${_t}" && ( "$1" == "${_t}" || "$1" == "${_t}/"* ) ]] && return 0
  done <<< "$2"
  return 1
}

# _git_exec_covers_one HOST_GITDIR GUEST_GITDIR -- the pin plus the ro covers
# for one gitdir (see _git_exec_covers).
_git_exec_covers_one() {
  printf '%s\n' -v "$1:$2"
  _git_exec_ro_covers "$1" "$2"
}

# _git_exec_ro_covers HOST_GITDIR GUEST_GITDIR -- ro mounts over every config
# source and pointer file git reads in one gitdir, when present:
#   config, config.worktree      the config this gitdir's git runs
#   commondir                    redirects that config to another gitdir
#   info/, hooks/                hooks are executed by git
#   worktrees/*/commondir,       the same two, per linked worktree
#   worktrees/*/config.worktree
# config.worktree is read only under extensions.worktreeConfig=true; then a
# missing one could be created by the guest. So rc creates it EMPTY on the host
# first (git reads an empty file as no config), says so in one stderr line, and
# covers it read-only like the others (rip-cage-npbb ruling). It creates only
# when NOTHING is at the name, and re-checks for a regular file after; anything
# else there (a symlink, a FIFO, ...) refuses, so it never writes through or
# blocks on one. If rc cannot create one, it refuses, naming the one touch
# command that fixes every missing file. Under --dry-run it writes nothing: it
# says "Would create" and still prints the cover, so the preview matches.
# Worktree mode calls this for the main .git rc mounts itself (cli/up.sh).
_git_exec_ro_covers() {
  local _h="$1" _g="$2" _wtc="" _missing="" _created="" _would="" _odd="" _w _n _wt=""
  [[ "$(git config -f "${_h}/config" --bool extensions.worktreeConfig 2>/dev/null)" == "true" ]] && _wtc=1
  [[ -f "${_h}/config" ]] && printf '%s\n' -v "${_h}/config:${_g}/config:ro"
  # config.worktree for this gitdir and each linked worktree, as HOST<TAB>GUEST.
  _wt="${_h}/config.worktree"$'\t'"${_g}/config.worktree"$'\n'
  [[ -f "${_h}/commondir" ]] && printf '%s\n' -v "${_h}/commondir:${_g}/commondir:ro"
  [[ -d "${_h}/info" ]] && printf '%s\n' -v "${_h}/info:${_g}/info:ro"
  [[ -d "${_h}/hooks" ]] && printf '%s\n' -v "${_h}/hooks:${_g}/hooks:ro"
  for _w in "${_h}"/worktrees/*/; do
    [[ -d "${_w}" ]] || continue
    _w="${_w%/}"
    _n="${_w##*/}"
    [[ -f "${_w}/commondir" ]] && printf '%s\n' -v "${_w}/commondir:${_g}/worktrees/${_n}/commondir:ro"
    _wt+="${_w}/config.worktree"$'\t'"${_g}/worktrees/${_n}/config.worktree"$'\n'
  done
  while IFS=$'\t' read -r _w _n; do
    [[ -n "${_w}" ]] || continue
    # Anything at that name but a regular, non-symlink file: a symlink (even
    # to /dev/null or to a real file), a FIFO, a socket, a device, a dir. Git
    # reads it only under worktreeConfig; then refuse, since rc can neither
    # cover it (msb refuses a symlink source) nor safely create over it.
    if [[ -L "${_w}" || ( -e "${_w}" && ! -f "${_w}" ) ]]; then
      [[ -n "${_wtc}" ]] && _odd+=" ${_w}"
      continue
    fi
    if [[ ! -e "${_w}" ]]; then
      [[ -n "${_wtc}" ]] || continue
      if [[ "${DRY_RUN:-}" == "true" ]]; then
        # --dry-run writes nothing (output.sh: "Preview what would happen
        # without executing"): name it and preview the cover the real
        # launch would emit, refusing as the real launch would.
        if [[ -w "${_w%/*}" ]]; then
          _would+=" ${_w}"
          printf '%s\n' -v "${_w}:${_n}:ro"
        else
          _missing+=" ${_w}"
        fi
        continue
      fi
      # Exclusive create: nothing exists at the name (checked above), and
      # noclobber refuses a regular file that appears in between.
      if ! ( set -C; : > "${_w}" ) 2>/dev/null; then
        _missing+=" ${_w}"
        continue
      fi
      if [[ -L "${_w}" || ! -f "${_w}" ]]; then
        _odd+=" ${_w}"
        continue
      fi
      _created+=" ${_w}"
    fi
    printf '%s\n' -v "${_w}:${_n}:ro"
  done <<< "${_wt}"
  if [[ -n "${_odd}" ]]; then
    echo "Error: ${_h}/config sets extensions.worktreeConfig=true, so git also reads config.worktree, and these are not regular files (a symlink, FIFO, socket, device or directory):${_odd}. rc can only cover a regular file, and will not create one through or over anything else. Replace each with an empty regular file on the host (rm, then touch) and rerun. Refusing to launch rather than leaving them writable (ADR-002 D11, fail closed)." >&2
    return 1
  fi
  if [[ -n "${_would}" ]]; then
    echo "Would create${_would} empty: ${_h}/config sets extensions.worktreeConfig=true and they are missing (--dry-run writes nothing; the real launch creates them and mounts them read-only)." >&2
  fi
  if [[ -n "${_created}" ]]; then
    echo "Note: ${_h}/config sets extensions.worktreeConfig=true and config.worktree was missing, so rc created it empty (git reads an empty file as no config) and mounts it read-only:${_created}" >&2
  fi
  if [[ -n "${_missing}" ]]; then
    echo "Error: ${_h}/config sets extensions.worktreeConfig=true, so git also reads config.worktree, and rc could not create these empty:${_missing}. A guest could create one and set a key the host's git runs, and rc can only make a file that exists read-only. Create them empty on the host (touch${_missing}) and rerun. Refusing to launch rather than leaving them writable (ADR-002 D11, fail closed)." >&2
    return 1
  fi
  return 0
}

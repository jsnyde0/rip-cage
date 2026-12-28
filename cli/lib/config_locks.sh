#!/usr/bin/env bash
# cli/lib/config_locks.sh -- project config files that a program on the host
# runs commands from by itself, made read-only at the root of every read-write
# mount (ADR-002 D11, rip-cage-p4ss.3). Which files is data: the `lock` lines of
# the agent-config-paths list.
#
# Sourced by cli/lib/protected_paths.sh, never by rc directly; it needs that
# file's functions at call time, defines only functions and runs nothing on
# load. Bash 3.2 compatible (ADR-008 D5).

# --------------------------------------------------------------------------
# _config_locks CONF ROWS CLASS PATH COVERED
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
#   --rc-lock-open HOST   absent. A mount needs its target to exist, and rc makes
#                         no file in a project, so the guest can create it.
#                         Printed only for a project: the mount PATH is in, or
#                         one with a .git at its root
#   --rc-lock-odd HOST    a symlink (the guest can replace the link itself), the
#                         wrong type, or a ':' in the path (msb has no escape)
#
# A mount root that also lies inside another read-write mount is locked at that
# second guest path too, or the outer view would undo the lock.
# Left alone: anything at or under a guest path in COVERED (newline-separated:
# protected-paths covers), a hidden or skipped repo, or a deeper line of the
# operator's own config, which owns its subtree.
# NOT locked: a listed file in a plain subfolder (ADR-024 residual).
# --------------------------------------------------------------------------
_config_locks() {
  local _conf="$1" _rows="$2" _path="$4" _tbl _locks _targets _owned _seen=$'\n'
  _tbl=$(_agent_config_paths_load) || return 1
  _locks=$(printf '%s\n' "${_tbl}" | awk -F'\t' '$1 == "lock" { print $2 }')
  [[ -n "${_locks}" && -n "${_rows}" ]] || return 0
  _targets="$(_protected_paths_conf_targets "${_conf}" | cut -f2)" || return 1
  _owned="$5"$'\n'"$(_git_class_guests hide "$3")"$'\n'"$(_git_class_guests skip "$3")"

  local _host _guest _mode _phys _h2 _g2 _m2 _p2 _report _roots=""
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -n "${_host}" && "${_mode}" != "ro" && -d "${_host}" ]] || continue
    _roots+="$(cd -P "${_host}" 2>/dev/null && pwd -P)"$'\t'"${_guest%/}"$'\n'
  done <<< "${_rows}"

  while IFS=$'\t' read -r _phys _guest; do
    [[ -n "${_phys}" ]] || continue
    _report=""
    [[ "${_path%/}/" == "${_phys%/}/"* || -e "${_phys}/.git" ]] && _report=1
    _config_locks_at "${_phys%/}" "${_guest}" "${_guest}" || return 1
    _report=""
    while IFS=$'\t' read -r _p2 _g2; do
      [[ -n "${_p2}" && "${_p2}" == "${_phys%/}/"* ]] || continue
      _config_locks_at "${_p2}" "${_guest}/${_p2#"${_phys%/}/"}" "${_guest}" || return 1
    done <<< "${_roots}"
  done <<< "${_roots}"
  return 0
}

# _config_locks_at HOST GUEST VIEW -- the locks of one root HOST seen at GUEST,
# through the mount whose target is VIEW. Reads _locks, _targets, _owned and
# _report, and keeps _seen, all in _config_locks.
_config_locks_at() {
  local _h="$1" _g="$2" _t _shadow="${_owned}"$'\n' _l _dir _rel _cur _rest _odd _pins _s
  while IFS= read -r _t; do
    [[ -n "${_t}" && "${_t%/}" == "$3/"* ]] && _shadow+="${_t%/}"$'\n'
  done <<< "${_targets}"
  while IFS= read -r _l; do
    _dir=""; [[ "${_l}" == */ ]] && _dir=1
    _rel="${_l%/}"
    _git_at_or_under "${_g}/${_rel}" "${_shadow}" && continue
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
        [[ -n "${_report}" ]] && _config_locks_once --rc-lock-open "${_cur}"
        continue
      elif [[ -n "${_dir}" && ! -d "${_cur}" ]] || [[ -z "${_dir}" && ! -f "${_cur}" ]] || [[ "${_cur}${_g}" == *:* ]]; then
        _odd="${_cur}"
      fi
    fi
    if [[ -n "${_odd}" ]]; then _config_locks_once --rc-lock-odd "${_odd}"; continue; fi
    while IFS= read -r _s; do
      [[ -n "${_s}" ]] && _config_locks_once -v "${_s}"
    done <<< "${_pins}"
    _config_locks_once -v "${_cur}:${_g}/${_rel}:ro"
  done <<< "${_locks}"
  return 0
}

# _config_locks_once TOKEN VALUE -- print the pair unless VALUE was printed already.
_config_locks_once() {
  [[ "${_seen}" == *$'\n'"$2"$'\n'* ]] && return 0
  _seen+="$2"$'\n'
  printf '%s\n' "$1" "$2"
}

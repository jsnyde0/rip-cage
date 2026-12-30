#!/usr/bin/env bash
# cli/lib/protected_paths.sh -- the mount-side containment floor (ADR-031 D2,
# D5(a) and D5(d); ADR-023 D2 evolved in place, D3's single-layer timing kept).
#
# THE RULE, in one paragraph. `rc up` reads a plain list of protected path
# names and, for the cage config it is about to launch: (a) REFUSES to launch a
# config that mounts a listed path directly; (b) AUTO-COVERS a listed path
# found inside a mounted tree -- an empty read-only file mount over a file, an
# empty tmpfs mount over a directory -- so the guest sees the name and none of
# the content; (c) ABORTS before any msb call if the list file is unreadable.
# If a cover cannot be expressed for an entry, `rc up` refuses rather than
# launching uncovered. Fail closed, never fail open. There is no opt-out. One
# cover msb cannot place -- a listed FILE inside a read-only mount -- is
# applied from inside the cage instead, as root before init, and a failure
# there stops the cage (rip-cage-849o; share/rip-cage/guest-file-covers.sh).
#
# WHERE THE LIST LIVES (ADR-031 D5(a), amended 2026-09-15 by rip-cage-ely4.9).
# The list file is a COMPOSITION INPUT alongside the Dockerfile, the boot
# descriptor and the msb config: it is read from rc's own install or the
# operator's host config directory, and NEVER from a path inside a cage mount.
# A caged agent that could edit the list could delete the line protecting the
# thing it wants, which would make the floor self-serve.
#
# WHAT THIS IS NOT. A cover is a VISIBILITY default, not a boundary: an
# in-guest root can `umount` a covered directory in one command and read the
# host content underneath. The agent's own sudo grant reaches no root
# (ADR-002 D12: no package manager, no raw chown), but anything else in the
# guest that does undoes the cover. That is the cage's blast-radius posture,
# stated rather than papered over -- this layer stops the accident and the
# injected instruction, not the motivated attacker.
#
# NESTED REPOS ARE HIDDEN (ADR-002 D11, rip-cage-rsh9.17.3.1). A git repo found
# below a read-write mount's root is not covered: rc up lays one read-only
# mount of an rc-owned README directory over it (_git_classify_repos picks the
# repos once, _git_exec_covers emits the line), so the guest sees only
# README.md. A hide outranks everything beneath it -- no pin, no pointer-file
# mount, no protected-name cover -- and rc up REFUSES a config mount targeted
# strictly inside a hidden repo, or a read-write mount whose source is, or lies
# inside, a .git directory. A hide, like every cover, is removable by guest
# root (see WHAT THIS IS NOT); it holds because the agent's sudo is scoped
# (ADR-002 D12, cage/Dockerfile).
#
# The nested-repo rules (_git_classify_repos, _git_exec_covers and their
# helpers) live in cli/lib/git_covers.sh, sourced below.
#
# Bash 3.2 compatible (ADR-008 D5): no bash-4-only builtins or array types.

# shellcheck source=cli/lib/git_covers.sh
source "$(dirname "${BASH_SOURCE[0]}")/git_covers.sh"

# --------------------------------------------------------------------------
# Dependencies. yq reads the native msb config; jq normalizes its mount list.
# --------------------------------------------------------------------------
_protected_paths_check_deps() {
  if ! command -v yq &>/dev/null; then
    echo "Error: yq not found on PATH. yq reads the native msb cage config — install it: brew install yq (macOS) or the mikefarah/yq release binary (Linux: https://github.com/mikefarah/yq/releases) — NOT apt's yq, which is the incompatible python-yq." >&2
    return 1
  fi
  if ! command -v jq &>/dev/null; then
    echo "Error: jq not found on PATH. jq normalizes the cage config's mount list — install it: brew install jq (macOS) or your distro's jq package." >&2
    return 1
  fi
  return 0
}

# The one spelling of a guest path, as a jq prelude for every reader of the
# mounts list: // collapsed, /./ dropped, .. resolved lexically, no trailing /.
# shellcheck disable=SC2016  # jq program: its $s is not the shell's
_PP_JQ_CANON='
    def canon: if startswith("/") then
        split("/") | reduce .[] as $s ([]; if $s == "" or $s == "." then . elif $s == ".." then .[:-1] else . + [$s] end)
        | "/" + join("/")
      else gsub("/+"; "/") | gsub("(/\\.)+(/|$)"; "/") | if length > 1 then sub("/$"; "") else . end end;
'

# --------------------------------------------------------------------------
# _protected_paths_resolve
#
# Echo the path of the list file rc will read. Precedence, first hit wins:
#   1. $RC_PROTECTED_PATHS          -- explicit override (tests, operators)
#   2. $XDG_CONFIG_HOME/rip-cage/protected-paths (default ~/.config/...)
#   3. <rc install dir>/share/rip-cage/protected-paths -- the shipped default
#
# Fail-closed shape: an EXPLICIT override that does not exist is an error, not
# a fall-through to the shipped default. Pointing rc at a list and silently
# getting a different one is the quiet failure this whole module exists to
# prevent.
# --------------------------------------------------------------------------
_protected_paths_resolve() {
  _rc_list_resolve protected-paths RC_PROTECTED_PATHS \
    "an explicit protected-paths override must resolve, and falling back to the shipped default would silently apply a list you did not ask for." \
    "rip-cage will not start a cage with the mount-side floor absent (ADR-031 D2)."
}

# _rc_list_resolve NAME ENV_VAR WHY_NO_FALLBACK [WHY_REQUIRED] -- print the path
# of the one copy rc reads of a list it ships (share/rip-cage/NAME), by the
# precedence and fail-closed shape above. The last two arguments end the two
# refusals; without WHY_REQUIRED the second says how to repair the install.
_rc_list_resolve() {
  local _override="${!2:-}"
  if [[ -n "${_override}" ]]; then
    if [[ ! -e "${_override}" ]]; then
      echo "Error: $2 names '${_override}', which does not exist. Refusing to launch: $3" >&2
      return 1
    fi
    printf '%s\n' "${_override}"
    return 0
  fi
  local _operator="${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/$1" _shipped="${SCRIPT_DIR}/share/rip-cage/$1"
  if [[ -e "${_operator}" ]]; then printf '%s\n' "${_operator}"; return 0; fi
  if [[ -e "${_shipped}" ]]; then printf '%s\n' "${_shipped}"; return 0; fi
  echo "Error: no $1 list found. Looked at \$$2, ${_operator}, and the shipped default ${_shipped}. Refusing to launch: ${4:-the rc install is missing a file it ships; reinstall, or copy the list to ${_operator}.}" >&2
  return 1
}

# --------------------------------------------------------------------------
# _protected_paths_load
#
# Echo one protected name per line, comments and blanks stripped. Aborts (and
# says why) when the file is unreadable or carries no entries.
#
# An EMPTY readable list is refused on purpose. ADR-031 D2 gives the rule no
# opt-out, so a zero-entry list is an opt-out spelled sideways -- if it were
# accepted, blanking the file would be the disable switch the decision says
# does not exist.
# --------------------------------------------------------------------------
_protected_paths_load() {
  local _file
  _file="$(_protected_paths_resolve)" || return 1

  if [[ ! -r "${_file}" ]]; then
    echo "Error: the protected-paths list at ${_file} exists but is not readable. Refusing to launch before any msb call — rip-cage will not start a cage while the mount-side floor cannot be read (ADR-031 D2c). Fix the file's permissions, or point \$RC_PROTECTED_PATHS at a readable copy." >&2
    return 1
  fi

  local _entries
  _entries="$(sed -e 's/[[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "${_file}" | grep -v '^$' || true)"

  if [[ -z "${_entries}" ]]; then
    echo "Error: the protected-paths list at ${_file} has no entries. Refusing to launch — an empty list is an opt-out, and the mount-side floor has none (ADR-031 D2). Restore the entries, or point \$RC_PROTECTED_PATHS at a populated list." >&2
    return 1
  fi

  # A malformed prefixed line protects nothing in silence: a bare "file:", a
  # space after the colon, an unknown PREFIX:, or a prune: glob (find -name
  # globs, so "prune:*" would stop the scan everywhere). Refuse, naming each.
  local _line _bad=""
  while IFS= read -r _line; do
    case "${_line}" in
      file:|prune:|file:[[:space:]]*|prune:[[:space:]]*) _bad+=$'\n'"  ${_line}" ;;
      prune:*[*?[]*|prune:*/*) _bad+=$'\n'"  ${_line}" ;;
      file:/*|file:*/|/*|*/) _bad+=$'\n'"  ${_line}" ;;
      file:*|prune:*) ;;
      [A-Za-z]*:*) [[ "${_line%%:*}" =~ ^[A-Za-z]+$ ]] && _bad+=$'\n'"  ${_line}" ;;
    esac
  done <<< "${_entries}"
  if [[ -n "${_bad}" ]]; then
    echo "Error: the protected-paths list at ${_file} has malformed lines, which would protect nothing:${_bad}"$'\n'"The only prefixes are file:NAME and prune:NAME, with no space after the colon, a prune: name takes no glob characters (* ? [) and no '/', and no entry starts or ends with '/'. Fix those lines (the shipped list's header documents the format). Refusing to launch before any msb call (ADR-031 D2, fail closed)." >&2
    return 1
  fi

  printf '%s\n' "${_entries}"
}

# --------------------------------------------------------------------------
# _protected_paths_entry_hit PATH ENTRY
#
# One list entry (its file: prefix already stripped) against one path; return
# 0 on a hit. The caller lowercases both (names compare case-insensitively).
# The grammar, shared with the list file's header:
#   - a NAME (no '/') is a glob matched against whole path COMPONENTS, never a
#     substring: `.env.*` would hit a component `.env.production`;
#   - a SUFFIX (holds a '/') is a glob matched against a run of whole
#     consecutive components: `gh/hosts.yml` hits .../gh/hosts.yml, and
#     `.config/gcloud` hits .../.config/gcloud and everything beneath it.
# A plain name is a one-component suffix, so nothing changed for old lists.
# --------------------------------------------------------------------------
_protected_paths_entry_hit() {
  local _p="${1%/}" _e="$2" _c
  if [[ "${_e}" == */* ]]; then
    # shellcheck disable=SC2053
    [[ "${_p}/" == */${_e}/* ]]
    return
  fi
  local _oldifs="$IFS"
  IFS='/'
  # shellcheck disable=SC2206
  local -a _parts=(${_p})
  IFS="$_oldifs"
  for _c in "${_parts[@]}"; do
    # shellcheck disable=SC2053
    [[ "${_c}" == ${_e} ]] && return 0
  done
  return 1
}

# --------------------------------------------------------------------------
# _protected_paths_path_match PATH
#
# If any COMPONENT of PATH equals a protected entry, echo that entry and
# return 0; otherwise echo nothing and return 1. Matching is component-equals,
# never substring (ADR-023 D4's rule, kept). A "file:NAME" entry matches only
# PATH's last component, and only when PATH is not a directory; a
# "prune:NAME" entry never matches (see the list file's header).
#
# This is the single-path form, for paths rc computes from the host filesystem
# rather than reads from the cage config. Callers split by what a hit means:
#   - generated best-effort mounts (the read-only parent mounts behind a
#     symlinked skill or agent, the worktree auto-redirect to the main repo's
#     .beads, and similar): ADR-023 D6's warn-and-skip, so a protected parent
#     drops out of the mount set with a warning rather than failing the launch;
#   - a target the workspace or operator names (an explicit .beads/redirect,
#     via _beads_redirect_refusal below; an --env-file path or an env-file
#     pointer, via _emit_denylist_denial in cli/up.sh): a hard refusal.
# The config's own mount list is the strict surface; that is
# _protected_paths_enforce.
# --------------------------------------------------------------------------
_protected_paths_path_match() {
  local _path="$1"
  local _entries _lentries _entry _lpath _lentry _last
  # Names compare case-insensitively (QA F6): on a case-insensitive volume
  # (macOS default) ~/.SSH is the same dir. tr, never a bash-4 expansion: bash 3.2.
  # The whole list is lowercased in ONE tr and read in lockstep with the
  # original (fd 3): a tr per entry forked ~40 times per path and made a
  # 100-mount launch spend ~10 s here (rip-cage-1as6.33). A per-mount scan
  # that already loaded the list hands it down through the dynamically
  # scoped locals _pp_scan_entries / _pp_scan_lentries
  # (set right after each scan's own load), so a scan reads the file once, not per path.
  if [[ -n "${_pp_scan_entries:-}" ]]; then
    _entries="${_pp_scan_entries}"
    _lentries="${_pp_scan_lentries}"
  else
    _entries="$(_protected_paths_load)" || return 1
    _lentries="$(printf '%s' "${_entries}" | tr '[:upper:]' '[:lower:]')"
  fi
  _lpath="$(printf '%s' "${_path}" | tr '[:upper:]' '[:lower:]')"

  while IFS= read -r _entry && IFS= read -r _lentry <&3; do
    [[ -z "${_entry}" ]] && continue
    case "${_entry}" in
      # A prune: line names no secret; it only steers the scan.
      prune:*) continue ;;
      # A file: line protects a FILE so named: the last component(s), never a
      # directory.
      file:*)
        [[ -d "${_path}" ]] && continue
        _lentry="${_lentry#file:}"
        if [[ "${_lentry}" == */* ]]; then
          # shellcheck disable=SC2053
          [[ "${_lpath%/}" == */${_lentry} ]] || continue
        else
          _last="${_lpath%/}"
          _last="${_last##*/}"
          # shellcheck disable=SC2053
          [[ "${_last}" == ${_lentry} ]] || continue
        fi
        printf '%s' "${_entry}"
        return 0 ;;
    esac
    if _protected_paths_entry_hit "${_lpath}" "${_lentry}"; then
      printf '%s' "${_entry}"
      return 0
    fi
  done <<< "${_entries}" 3<<< "${_lentries}"
  return 1
}

# --------------------------------------------------------------------------
# _protected_paths_conf_bind_mounts CONF_FILE
#
# Echo one TAB-separated "HOST<TAB>GUEST<TAB>MODE" row per BIND mount declared
# in the native msb config, MODE being "ro" or "rw". Both declaration forms are
# read:
#   - string form: "HOST:/GUEST[:opts]"  (ro when "ro" is one of the
#                  comma-separated opts, e.g. ":ro" or ":ro,uid=1000,gid=1000")
#   - map form:    { bind: HOST, target: GUEST, ... }   (any readonly value but
#                  absent/false -> ro: "yes" or "true" fail closed, not open)
# Named-volume and tmpfs entries have no host path, so they carry nothing to
# protect and are skipped.
#
# FAILS CLOSED (non-zero, every offending line named on stderr) when a bind
# mount's host or guest path contains ':' (rip-cage-3nzx). A string form is
# then ambiguous: splitting on the first ':' read "/x/a:b:/ref" as host /x/a,
# so the protected-paths scan walked the wrong tree. msb 0.7.8 refuses every
# such path in both forms and has no escape syntax (measured, on the bead),
# so rc refuses the same lines by name rather than guessing a parse. Every
# caller of this reader inherits the refusal.
# --------------------------------------------------------------------------
_protected_paths_conf_bind_mounts() {
  local _conf="$1"
  local _json
  if ! _json="$(yq -o=json '.mounts // []' "${_conf}" 2>&1)"; then
    echo "Error: could not parse the mounts list in the cage config ${_conf}: ${_json}" >&2
    return 1
  fi

  # A string form is unambiguous only as exactly HOST:/GUEST or
  # HOST:/GUEST:OPTS, every comma-separated OPTS element "ro", "rw", "nosuid",
  # "noexec", "nodev" or key=value -- msb's own rule; anything else may be a guest-path fragment
  # ("/x:/ref/a:b"), and rc could not classify the mount ro or rw from it.
  # nosuid is a real msb option an operator may still carry (it was the msb
  # #2121 workaround through msb 0.8.4; rip-cage-azco, removed by
  # rip-cage-t4d9), so rc keeps reading it rather than refusing those configs.
  local _bad
  _bad="$(printf '%s\n' "${_json}" | jq -r '
    .[]?
    | if type == "string" then
        split(":") as $f
        | select(($f | length) > 1)
        | select(contains("\\") or contains("\t") or contains("\n") or contains("\r")
                 or ($f | length) > 3
                 or ($f[1] | startswith("/") | not)
                 or (($f | length) == 3
                     and ($f[2] | split(",") | any(IN("ro", "rw", "nosuid", "noexec", "nodev") or test("^[^=]+=") | not))))
      elif type == "object" and (.bind // null) != null then
        select(((.bind | tostring) + "\n" + ((.target // "") | tostring)) | (contains(":") or contains("\\") or contains("\t") or contains("\r")))
        | "bind: \(.bind), target: \(.target // "")"
      else empty end
  ')" || { echo "Error: could not read the mounts list in the cage config ${_conf}." >&2; return 1; }
  if [[ -n "${_bad}" ]]; then
    echo "Error: the cage config ${_conf} has a mount whose host or guest path contains ':', a backslash, a tab or a line break (or whose guest path is not absolute, or whose last field holds an option rc does not know), so rc cannot tell where its host path ends or check the path as written:" >&2
    printf '  %s\n' "${_bad}" >&2
    echo "Refusing to launch before any msb call: rc's protected-paths scan could walk the wrong tree (ADR-031 D2, fail closed), and msb itself rejects ':' in a mount path, with no escape syntax. Rename the directory so its path carries no ':', backslash, tab or line break, or mount a parent or subdirectory without one instead." >&2
    return 1
  fi

  # Both forms are normalized in jq rather than in shell. A string form is now
  # HOST:/GUEST[:OPTS] with no ':' inside either path.
  # The guest path is canonicalized (// collapsed, /./ dropped, .. resolved
  # lexically, no trailing /) so every hide/refuse string compare sees one
  # spelling (rip-cage-knve, rip-cage-wz81).
  printf '%s\n' "${_json}" | jq -r "${_PP_JQ_CANON}"'
    .[]?
    | if type == "string" then
        split(":") as $f
        | [ $f[0], ($f[1] // "" | canon),
            (if (($f[2] // "") | split(",") | index("ro")) != null then "ro" else "rw" end) ]
      elif type == "object" and (.bind // null) != null then
        [ .bind, ((.target // "") | canon), (if (.readonly // false) != false then "ro" else "rw" end) ]
      else empty end
    | select(.[0] != "" and .[1] != "")
    | @tsv
  '
}

# --------------------------------------------------------------------------
# _protected_paths_conf_rows CONF_FILE [ROWS]
#
# Echo the config's bind-mount rows (the _protected_paths_conf_bind_mounts
# output) for a reader: ROWS verbatim when a second argument is given -- even
# empty, which means zero mounts -- else parsed from CONF_FILE (non-zero on the
# reader's fail-closed refusal). `rc up` parses once and passes the rows down;
# a reader called with CONF_FILE only still parses and refuses for itself.
# --------------------------------------------------------------------------
_protected_paths_conf_rows() {
  if [[ $# -ge 2 ]]; then
    printf '%s' "$2"
  else
    _protected_paths_conf_bind_mounts "$1"
  fi
}

# --------------------------------------------------------------------------
# _protected_paths_secrets_dir
#
# Echo the secrets directory path ($XDG_CONFIG_HOME/rip-cage/secrets),
# unresolved. The single source of that expression: every refusal/warning
# message that names the directory, and _mount_src_exposes_secrets_dir below,
# all call this rather than repeating the expression, so the path a message
# names and the path the predicate tested can never drift apart.
# --------------------------------------------------------------------------
_protected_paths_secrets_dir() {
  printf '%s\n' "${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/secrets"
}

# --------------------------------------------------------------------------
# _mount_src_exposes_secrets_dir HOST_SRC
#
# ONE predicate for "does mounting HOST_SRC into a cage expose the
# secrets directory" ($XDG_CONFIG_HOME/rip-cage/secrets -- the host file msb
# --secret reads the real secret value from, cli/up.sh:_up_prepare_conf_secret_env
# / cli/auth.sh:_auth_secret_file). True (exit 0) only when BOTH hold:
#   1. The secrets directory EXISTS. A nonexistent directory is always
#      false -- an unresolved fallback path would otherwise prefix-match
#      every ancestor of a directory that has never been created (e.g.
#      refusing an API-key-only user's plain `~/.config` mount for a tool
#      like nvim, naming a directory that isn't even there, with no way
#      past it -- rip-cage-ely4.7.17 fix round 4, the over-broad half of
#      the defect this predicate replaces).
#   2. HOST_SRC, resolved with the same real-path resolution used
#      throughout this file, equals the secrets directory, is an
#      ancestor of it (the secrets directory sits inside the tree
#      HOST_SRC would mount), or lies inside it (the token file, a
#      subdirectory, a symlink resolving there; rip-cage-1spv QA fold-in).
#
# Called at EVERY mount site that can expose the secrets dir -- the config's
# own mounts AND every rc-generated mount whose source can resolve to $HOME,
# $XDG_CONFIG_HOME, or an ancestor of either (the worktree mounts, and the row
# rc SUGGESTS for a skill symlink, _up_row_suggestable in cli/up.sh -- see the
# cli/up.sh call sites; the beads redirect mount is checked through
# _beads_redirect_refusal below). One predicate, one existence
# rule, one ancestor rule: the too-narrow half of the defect this predicate
# replaces was exactly that only the config-mount site had ANY secrets-dir
# check, leaving rc's own generated mounts (e.g. a skill symlink whose target
# lives under $HOME/.config) able to expose the same directory unchecked.
# --------------------------------------------------------------------------
_mount_src_exposes_secrets_dir() {
  local _host_src="$1"
  local _secrets_dir
  _secrets_dir="$(_protected_paths_secrets_dir)"

  # Rule 1: nonexistent secrets dir -> always false, no exceptions.
  [[ -d "${_secrets_dir}" ]] || return 1

  local _secrets_real
  _secrets_real="$(cd "${_secrets_dir}" 2>/dev/null && pwd -P)" || return 1

  # Rule 2: HOST_SRC equals the secrets dir, is an ancestor of it (HOST_SRC
  # must then resolve to an existing directory), or lies INSIDE it -- the token
  # file itself, or a symlink that resolves there (rip-cage-1spv QA fold-in: a
  # file or subdirectory of the secrets dir hands the guest the same value).
  [[ -n "${_host_src}" ]] || return 1
  local _host_real _walked
  if _host_real="$(cd "${_host_src}" 2>/dev/null && pwd -P)"; then
    [[ "${_secrets_real}" == "${_host_real}" || "${_secrets_real}" == "${_host_real}"/* || "${_host_real}" == "${_secrets_real}"/* ]] && return 0
  fi
  # A file, or a path that does not exist yet: resolve it component by component
  # (symlink final component included) and compare as a path under the dir.
  _walked="$(_protected_paths_walk_path "${_host_src}" 2>/dev/null)" || true
  [[ -n "${_walked}" && "${_walked}" == "${_secrets_real}"/* ]]
}

# --------------------------------------------------------------------------
# _protected_paths_walk_path ABS_PATH
#
# Resolve ABS_PATH component by component without realpath -m (absent on
# bash 3.2 / macOS): a symlink component is followed (relative targets join
# onto the prefix walked so far); a component that does not exist ends the
# walk -- the longest existing ancestor plus the remaining suffix, verbatim.
# Prints the resolution ("/" for the root). Exit 0 ok.
#
# Exit 2 means a symlink whose target resolves to nothing (dangling), or a
# loop / chain longer than 40 symlink follows IN TOTAL across the whole
# resolution (one counter, reset at each top-level call, so a fan-out of links
# that each follow two others is bounded too). On exit 2 the BEST LEXICAL
# resolution is still printed (the joined target plus the remaining suffix):
# a dangling link is a place the cage could create, so callers that must fail
# closed compare that path instead of dropping the case.
#
# Shared by the authority-directory predicate and cli/lib/host_tools.sh
# (ADR-032 D2). The recursion runs in this shell, not in $( ), so the counter
# and the result survive the call.
# --------------------------------------------------------------------------
_PP_HOPS=0
_PP_RES=''
# The outermost DANGLING link's own location (its resolved parent plus the
# link name plus the remaining suffix). A dangling link is retargetable by
# whoever can write its parent, so the authority predicate compares this path
# as well as the lexical target. Empty when no dangling link was met.
_PP_LINKLOC=''
# Where each symlink the walk followed sits, in order: directories and the final
# component alike. Whoever can write one of these places can redirect the path.
_PP_LINKS=()

_protected_paths_walk_path() {
  _PP_HOPS=0
  _PP_RES=''
  _PP_LINKLOC=''
  _PP_LINKS=()
  local _rc=0
  _protected_paths_walk_inner "$1" || _rc=$?
  printf '%s\n' "${_PP_RES:-/}"
  return "${_rc}"
}

_protected_paths_walk_inner() {
  local _path="$1"
  local _prefix="" _rest _comp _cand _tgt _full _r
  [[ "${_path}" == /* ]] || _path="${PWD}/${_path}"
  _rest="${_path#/}"
  while [[ -n "${_rest}" ]]; do
    _comp="${_rest%%/*}"
    if [[ "${_rest}" == */* ]]; then _rest="${_rest#*/}"; else _rest=""; fi
    case "${_comp}" in
      "" | .) continue ;;
      ..) _prefix="${_prefix%/*}"; continue ;;
    esac
    _cand="${_prefix}/${_comp}"
    if [[ -L "${_cand}" ]]; then
      _PP_LINKS+=("${_cand}")
      _PP_HOPS=$((_PP_HOPS + 1))
      if [[ "${_PP_HOPS}" -gt 40 ]]; then
        # symlink loop or chain too long
        _PP_RES="${_cand}${_rest:+/${_rest}}"
        return 2
      fi
      _tgt="$(readlink "${_cand}")" || { _PP_RES="${_cand}${_rest:+/${_rest}}"; return 2; }
      case "${_tgt}" in
        /*) _full="${_tgt}" ;;
        *) _full="${_prefix}/${_tgt}" ;;
      esac
      _r=0
      _protected_paths_walk_inner "${_full}" || _r=$?
      if [[ "${_r}" -ne 0 || ! -e "${_PP_RES}" ]]; then
        _PP_RES="${_PP_RES%/}${_rest:+/${_rest}}"
        # Outermost wins: the frames unwind outward, each overwriting.
        _PP_LINKLOC="${_cand}${_rest:+/${_rest}}"
        return 2
      fi
      _prefix="${_PP_RES%/}"
    elif [[ -e "${_cand}" ]]; then
      _prefix="${_cand}"
    else
      _prefix="${_cand}${_rest:+/${_rest}}"
      break
    fi
  done
  _PP_RES="${_prefix:-/}"
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_authority_dirs CONF_DIR
#
# The rc authority directories (ADR-032 Terms), one per line, as spelled
# (unresolved) so a refusal names the path the predicate tested:
#   1. the default projects directory -- always, whatever --conf points at;
#   2. CONF_DIR, when non-empty and not the projects directory, printed as
#      "conf:<dir>" so the predicate can tell it apart: for that one entry only
#      equals-or-contains applies (a mount strictly inside it cannot expose the
#      config or its sibling declaration; ruling 2026-11-09);
#   3. the state directory root.
# The secrets directory keeps its own predicate and existence rule.
#
# _rc_state_root_spelled prints entry 3. A relative RC_STATE_DIR is resolved
# against $PWD once, there, so the predicate and its message agree on one
# absolute path; _rc_state_root (host_tools.sh) canonicalizes the same value.
# --------------------------------------------------------------------------
_rc_state_root_spelled() {
  local _root="${RC_STATE_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/rip-cage}"
  [[ "${_root}" == /* ]] || _root="${PWD}/${_root}"
  printf '%s\n' "${_root}"
}

_protected_paths_authority_dirs() {
  local _conf_dir="${1:-}"
  local _projects _state _a _b
  _projects="${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/projects"
  _state="$(_rc_state_root_spelled)"
  printf '%s\n' "${_projects}"
  if [[ -n "${_conf_dir}" ]]; then
    _a="$(_protected_paths_walk_path "${_conf_dir}")" || true
    _b="$(_protected_paths_walk_path "${_projects}")" || true
    [[ "${_a}" == "${_b}" ]] || printf 'conf:%s\n' "${_conf_dir}"
  fi
  printf '%s\n' "${_state}"
}

# --------------------------------------------------------------------------
# _mount_src_overlaps_authority_dir HOST_SRC CONF_DIR
#
# True (exit 0) when HOST_SRC's real path equals, contains, or lies inside
# any directory _protected_paths_authority_dirs names (ADR-032 D2); for the
# --conf directory entry only, equals or contains. Unlike
# _mount_src_exposes_secrets_dir there is NO existence rule: each authority
# directory is resolved whether or not it exists (the state root is created by
# the first declaration, so a mount that would contain it is refused up
# front), and a FILE source is compared by its real parent plus basename so
# "lies inside" holds for files. A HOST_SRC that cannot be resolved (dangling
# symlink, loop) is treated as overlapping -- fail closed. An AUTHORITY dir
# that dangles is compared by its printed best lexical resolution (a dangling
# ~/.local/state -> <ws>/not-yet still protects <ws>); only an empty
# resolution -- the walker has no hard-error exit today -- is skipped.
# Empty source: false.
# --------------------------------------------------------------------------
# On a true return, _PP_AUTH_HIT holds the authority directory (as spelled by
# _protected_paths_authority_dirs) that matched, or '' when HOST_SRC itself
# could not be resolved -- so a caller's message can name it. The predicate
# must be called in the caller's shell (not inside $( )) for it to survive.
_PP_AUTH_HIT=''
_mount_src_overlaps_authority_dir() {
  local _host_src="${1:-}" _conf_dir="${2:-}"
  [[ -n "${_host_src}" ]] || return 1
  local _src _dir _auth _loc _dirs _is_conf
  _PP_AUTH_HIT=''
  _src="$(_protected_paths_walk_path "${_host_src}")" || return 0
  _dirs="$(_protected_paths_authority_dirs "${_conf_dir}")"
  while IFS= read -r _dir; do
    [[ -n "${_dir}" ]] || continue
    _is_conf=0
    if [[ "${_dir}" == conf:* ]]; then _is_conf=1; _dir="${_dir#conf:}"; fi
    # Called in THIS shell (no $( )) so _PP_RES and _PP_LINKLOC survive: on a
    # dangling component both the lexical target and the dangling link's own
    # location are authority -- a mount holding the link's parent would let
    # the guest retarget it (review of rip-cage-jdl2.1, residue 4).
    _protected_paths_walk_path "${_dir}" >/dev/null || true
    _auth="${_PP_RES:-/}"
    _loc="${_PP_LINKLOC}"
    if [[ "${_src}" == "${_auth}" || "${_auth}" == "${_src%/}"/* ]]; then
      _PP_AUTH_HIT="${_auth}"   # canonical: ../ and links resolved
      return 0
    fi
    # "lies inside" applies to every authority directory but the --conf one.
    if [[ "${_is_conf}" -eq 0 && "${_src}" == "${_auth%/}"/* ]]; then
      _PP_AUTH_HIT="${_auth}"
      return 0
    fi
    if [[ "${_is_conf}" -eq 0 && -n "${_loc}" ]]; then
      if [[ "${_src}" == "${_loc}" || "${_src}" == "${_loc%/}"/* || "${_loc}" == "${_src%/}"/* ]]; then
        _PP_AUTH_HIT="${_dir}"
        return 0
      fi
    fi
  done <<EOF_DIRS
${_dirs}
EOF_DIRS
  return 1
}

# _up_projection_rows_resolve -- print the projection-rows list rc reads
# (rip-cage-n7kw.16.2, ADR-027 D5): the first of $RC_PROJECTION_ROWS,
# $XDG_CONFIG_HOME/rip-cage/projection-rows, the copy shipped beside rc. The
# same precedence as _protected_paths_resolve, and the same fail-closed shape:
# a named override that does not exist, or no list anywhere, is an error,
# never a silent fall-through to another copy or to an empty list. It lives in
# this library so _protected_paths_conf_outside_mounts reaches it whatever
# sources the library; the loader and the checks that use the rows stay in
# cli/up.sh (rip-cage-qc2n).
_up_projection_rows_resolve() {
  _rc_list_resolve projection-rows RC_PROJECTION_ROWS \
    "falling back to another projection-rows list would offer rows you did not ask for."
}

# --------------------------------------------------------------------------
# _agent_config_paths_resolve / _agent_config_paths_load
#
# The file, key and directory names three safety checks read: the config locks
# (_up_scan_config_locks in cli/up.sh, rip-cage-p4ss.3), and two older ones
# (rip-cage-n7kw.16.1 (e), ADR-031 D3): the workspace-trust base-URL check
# (cli/up.sh, ADR-024 D1) and the beads-redirect dotdir rule below. The checks
# stay here and fail closed; only the names are data. Precedence and failure
# shape match _protected_paths_resolve: $RC_AGENT_CONFIG_PATHS, then
# $XDG_CONFIG_HOME/rip-cage/agent-config-paths, then the shipped copy. A named
# override that does not exist, no list at all, an unreadable file, a
# malformed line or a list with no entries is an error on stderr, return 1.
#
# _agent_config_paths_load prints one TAB-separated entry per line:
# `redirect FILE KEY`, `lock PATH` (as written) or `dotdir PATH` (PATH with
# `~/` expanded against $HOME, trailing `/` dropped). Grammar: the shipped file's header.
# --------------------------------------------------------------------------
_agent_config_paths_resolve() {
  _rc_list_resolve agent-config-paths RC_AGENT_CONFIG_PATHS \
    "falling back to another agent-config-paths list would apply checks you did not ask for."
}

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
# caller frames the reason (rc up refuses to launch, rc test reports a FAIL
# line). The exit status says which advice fits, so callers test it with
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

# --------------------------------------------------------------------------
# _protected_paths_conf_outside_mounts CONF_FILE [ROWS [SPELLED]]
#
# Refuse (non-zero, reason on stderr) when the cage config file itself resolves
# INSIDE one of the trees it mounts. ADR-031 D5(a): the composition inputs are
# authored where the caged agent cannot reach them. A config that mounts its own
# directory hands the agent inside the cage an edit on the file that decides
# what the next cage mounts -- which makes every other rule here advisory.
#
# The list files get the same check in the body: the protected-paths list (the
# fourth D5(a) input), projection-rows and agent-config-paths.
#
# rip-cage-ely4.7.17 fix round 4: the secrets directory (the fifth D5(a)
# input) moved OUT of this function into its own
# _protected_paths_conf_secrets_dir_mount below, with its own JSON error code
# (SECRETS_DIR_INSIDE_MOUNT, cli/up.sh) -- fix round 3 folded it in here under
# the shared CAGE_CONFIG_INSIDE_MOUNT code, which meant a caller could not
# tell the two refusals apart.
# --------------------------------------------------------------------------
_protected_paths_conf_outside_mounts() {
  local _conf="$1"
  # FULL realpath, the final symlink component included (rip-cage-rsh9.8): a
  # config that is itself a link into a mounted tree is a file the cage can
  # rewrite. The walker also resolves a FILE mount source, which the old
  # `cd` + `pwd -P` could not (a file source was silently skipped).
  #
  # SPELLED is the config path as the operator gave it (default CONF_FILE).
  # Every symlink on the way counts, folders included (rip-cage-r69f.48): a
  # link the cage can write is a link it can aim at its own config. Walked
  # without a subshell, so _PP_LINKS survives.
  local _conf_real _loc
  _protected_paths_walk_path "${3:-${_conf}}" >/dev/null || true
  _conf_real="${_PP_RES}"
  local _conf_links=(${_PP_LINKS[@]+"${_PP_LINKS[@]}"})

  # The protected-paths list is the fourth composition input: the file this run
  # resolved must lie outside every mount too, or a cage that mounts its
  # directory (or the file) edits the line that protects a credential. A list
  # that resolves under rc's own install directory is the shipped default: a
  # writable mount that reaches it is refused by
  # _protected_paths_conf_rc_dir_mount, a read-only one is allowed. An
  # unresolvable list is _protected_paths_enforce's refusal, not this one's.
  #
  # The projection-rows list (rip-cage-3egg) and the agent-config-paths list
  # (rip-cage-3egg.1) get the same leg: the first decides which rows rc up
  # suggests (the cage-config skill appends them), the second names what two
  # safety checks read. Each one's own loader refuses a missing or broken list,
  # so an unresolvable list is skipped here, as for protected-paths.
  # Each spec: NAME TAB RESOLVER TAB ENV-VAR TAB WHAT-AN-EDIT-REACHES (fixed
  # text). The list paths are operator data and may hold any byte, so they sit
  # in their own arrays, never packed into the spec.
  local _sd_real _spec _name _fn _env _what _l _lr _i
  local _lspecs=() _lpaths=() _lreals=()
  _sd_real="$(_protected_paths_walk_path "${SCRIPT_DIR:-/nonexistent-rc-install}")" || _sd_real=""
  for _spec in \
    "protected-paths"$'\t'"_protected_paths_resolve"$'\t'"RC_PROTECTED_PATHS"$'\t'"delete the line that protects a credential" \
    "projection-rows"$'\t'"_up_projection_rows_resolve"$'\t'"RC_PROJECTION_ROWS"$'\t'"change which mount rows rc up suggests" \
    "agent-config-paths"$'\t'"_agent_config_paths_resolve"$'\t'"RC_AGENT_CONFIG_PATHS"$'\t'"change the names two safety checks read"; do
    IFS=$'\t' read -r _name _fn _env _what <<<"${_spec}"
    _l="$("${_fn}" 2>/dev/null)" || continue
    [[ -n "${_l}" ]] || continue
    _protected_paths_walk_path "${_l}" >/dev/null || continue
    # Links on the way to rc's own install: the rc-folder check covers them.
    [[ -n "${SCRIPT_DIR:-}" && "${_l}" == "${SCRIPT_DIR}"/* ]] && _PP_LINKS=()
    # One entry per location an edit could reach: each link, then the file.
    for _lr in ${_PP_LINKS[@]+"${_PP_LINKS[@]}"} "${_PP_RES}"; do
      [[ -n "${_sd_real}" && "${_lr}" == "${_sd_real}"/* ]] && continue
      _lspecs+=("${_spec}"); _lpaths+=("${_l}"); _lreals+=("${_lr}")
    done
  done

  local _mounts _host _guest _mode _host_real
  _mounts="$(_protected_paths_conf_rows "$@")" || return 1
  [[ -z "${_mounts}" ]] && return 0

  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" ]] && continue
    _host_real="$(_protected_paths_walk_path "${_host}")" || continue
    if [[ "${_conf_real}" == "${_host_real}" || "${_conf_real}" == "${_host_real}"/* ]]; then
      echo "Error: the cage config ${_conf} sits inside ${_host}, which that same config mounts into the cage. Refusing to launch before any msb call: an agent inside the cage could edit the file that decides what the next cage mounts (ADR-031 D5(a)). Move the config to ${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/projects/ and point rc at it there." >&2
      return 1
    fi
    for _loc in ${_conf_links[@]+"${_conf_links[@]}"}; do
      if [[ "${_loc}" == "${_host_real}" || "${_loc}" == "${_host_real}"/* ]]; then
        echo "Error: the cage config ${3:-${_conf}} is reached through the symlink ${_loc}, which sits inside ${_host}, and that same config mounts ${_host} into the cage. Refusing to launch before any msb call: an agent inside the cage could aim the link at a config of its own (ADR-031 D5(a)). Point rc at the real file, ${_conf_real}, or move the link outside every mount." >&2
        return 1
      fi
    done
    for (( _i = 0; _i < ${#_lspecs[@]}; _i++ )); do
      IFS=$'\t' read -r _name _fn _env _what <<<"${_lspecs[_i]}"
      _l="${_lpaths[_i]}"; _lr="${_lreals[_i]}"
      if [[ "${_lr}" == "${_host_real}" || "${_lr}" == "${_host_real}"/* ]]; then
        echo "Error: the cage config ${_conf} mounts ${_host}, which is or contains the ${_name} list this run read (${_l}$([[ "${_l}" == "${_lr}" ]] || printf ', by way of %s' "${_lr}")). Refusing to launch before any msb call: an agent inside the cage could ${_what} (ADR-031 D5(a)). Remove that mount line from ${_conf}, or move the list outside every mount (\$${_env} or ${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/${_name})." >&2
        return 1
      fi
    done
  done <<< "${_mounts}"
  return 0
}

# _protected_paths_rc_dir -- the folder rc runs from, by full realpath; non-zero
# when it cannot be resolved.
_protected_paths_rc_dir() {
  local _sd
  [[ -n "${SCRIPT_DIR:-}" ]] && _sd="$(_protected_paths_walk_path "${SCRIPT_DIR}")" && [[ -n "${_sd}" ]] || return 1
  printf '%s\n' "${_sd}"
}

# --------------------------------------------------------------------------
# _protected_paths_conf_rc_dir_mount CONF_FILE [ROWS]
#
# Refuse (non-zero, reason on stderr) when CONF_FILE mounts, with write access,
# a place that equals, contains, or lies inside the folder rc runs from
# ($SCRIPT_DIR), by full realpath (ADR-031 D5(a); rip-cage-rsh9.8, ruled
# 2026-12-27). That folder holds rc, the shipped lists and the base Dockerfile:
# an agent that can write there edits what the host runs on its next rc call.
# A read-only mount of it stays allowed. Own JSON error code
# (RC_DIR_INSIDE_MOUNT, cli/up.sh). An unresolvable SCRIPT_DIR refuses: the
# check cannot be made.
# --------------------------------------------------------------------------
_protected_paths_conf_rc_dir_mount() {
  local _conf="$1" _sd _mounts _host _guest _mode _real
  _mounts="$(_protected_paths_conf_rows "$@")" || return 1
  [[ -z "${_mounts}" ]] && return 0
  if ! _sd="$(_protected_paths_rc_dir)"; then
    echo "Error: rc could not resolve the folder it runs from (${SCRIPT_DIR:-unset}), so it cannot tell whether ${_conf} gives the cage write access to it. Refusing to launch before any msb call (ADR-031 D5(a))." >&2
    return 1
  fi
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" || "${_mode}" == "ro" ]] && continue
    # On a dangling link the walker still prints its best lexical resolution.
    _real="$(_protected_paths_walk_path "${_host}")" || true
    if [[ "${_real}" == "/" || "${_real}" == "${_sd}" || "${_real}" == "${_sd}"/* || "${_sd}" == "${_real}"/* ]]; then
      echo "Error: the cage config ${_conf} mounts ${_host} with write access, and that is, contains, or lies inside ${_sd}, the folder this rc runs from. Refusing to launch before any msb call: an agent inside the cage could edit the code and the lists the host runs on its next rc call (ADR-031 D5(a)). To work on rip-cage in a cage, mount a second clone of it (git clone ${_sd} <another folder>) and keep running rc from ${_sd}. If the cage only needs to read it, add :ro to that mount line." >&2
      return 1
    fi
  done <<< "${_mounts}"
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_conf_secrets_dir_mount CONF_FILE [ROWS]
#
# Refuse (non-zero, reason on stderr) when a mount declared in the cage
# config equals, lies inside, or contains the secrets directory
# ($XDG_CONFIG_HOME/rip-cage/secrets) -- the fifth D5(a) composition input
# (ADR-031 D5(a); see _mount_src_exposes_secrets_dir above for the predicate
# and the over-broad/too-narrow history it replaces). Own JSON error code
# (SECRETS_DIR_INSIDE_MOUNT, cli/up.sh) -- kept out of
# _protected_paths_conf_outside_mounts's CAGE_CONFIG_INSIDE_MOUNT so a caller
# can tell "the config sits inside its own mount" apart from "a mount exposes
# the secrets dir" (rip-cage-ely4.7.17 fix round 4).
#
# Runs before any msb call, over the config's own mounts (CONF_FILE [ROWS]:
# see _protected_paths_conf_rows); the predicate's own existence check means
# this returns 0 (no refusal) whenever the secrets directory has never been created -- an
# API-key-only user's plain `~/.config` mount is never touched.
# --------------------------------------------------------------------------
_protected_paths_conf_secrets_dir_mount() {
  local _conf="$1"
  local _secrets_dir
  _secrets_dir="$(_protected_paths_secrets_dir)"

  local _mounts _host _guest _mode
  _mounts="$(_protected_paths_conf_rows "$@")" || return 1
  [[ -z "${_mounts}" ]] && return 0

  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" ]] && continue
    if _mount_src_exposes_secrets_dir "${_host}"; then
      echo "Error: the cage config ${_conf} mounts ${_host}, which is, is inside, or contains ${_secrets_dir} -- the secrets directory msb --secret reads the real token value from. Refusing to launch before any msb call: mounting it into the cage would hand the guest the same value msb --secret exists to keep non-possessed (ADR-031 D5(a)). Remove that mount line from ${_conf}." >&2
      return 1
    fi
  done <<< "${_mounts}"
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_conf_authority_dir_mount CONF_FILE [ROWS [CONF_DIR]]
#
# Refuse (non-zero, one Error: line on stderr naming the authority directory
# and the mount row) when a mount declared in the cage config equals,
# contains, or lies inside an rc authority directory (ADR-032 D2): the default
# projects directory, CONF_DIR (the directory holding the config when --conf
# or RC_CAGE_CONF chose it; empty otherwise), or the state directory root.
# Same shape as _protected_paths_conf_secrets_dir_mount, own JSON code
# (AUTHORITY_DIR_INSIDE_MOUNT, cli/up.sh). Runs for every config, declaration
# or not: the state root is authority for every cage. ROWS is the
# _protected_paths_conf_bind_mounts output (may be empty: zero mounts); omit it
# and CONF_FILE is parsed, as _protected_paths_conf_rows does.
# --------------------------------------------------------------------------
_protected_paths_conf_authority_dir_mount() {
  local _conf="$1" _conf_dir="${3:-}"
  local _mounts _host _guest _mode
  # Forward ROWS only when the caller passed it: a CONF-only call parses the
  # config itself instead of checking zero mounts.
  _mounts="$(_protected_paths_conf_rows "${@:1:2}")" || return 1
  [[ -z "${_mounts}" ]] && return 0

  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" ]] && continue
    if _mount_src_overlaps_authority_dir "${_host}" "${_conf_dir}"; then
      if [[ -n "${_PP_AUTH_HIT}" ]]; then
        echo "Error: the cage config ${_conf} mount row ${_host}:${_guest} equals, contains, or lies inside the rc authority directory ${_PP_AUTH_HIT} (rc authority directories are the projects directory, this config's directory, or the state directory root). Refusing to launch before any msb call: a cage that can write there decides what the next cage may do (ADR-032 D2). Remove or narrow that mount line in ${_conf}." >&2
      else
        echo "Error: the cage config ${_conf} mount row ${_host}:${_guest} cannot be resolved (dangling symlink or loop), so rc cannot rule out that it covers an rc authority directory. Refusing to launch before any msb call (ADR-032 D2). Fix or remove that mount line in ${_conf}." >&2
      fi
      return 1
    fi
  done <<< "${_mounts}"
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_conf_host_srcs CONF_FILE
#
# Echo, NUL-delimited, a KEY then an ABSOLUTE_PATH for every host path the cage config
# reads through a key OTHER than .mounts bind rows (rip-cage-gt9j). msb 0.7.8's
# --conf schema, measured (bead rip-cage-gt9j): a protected file reaches the
# guest through
#   mounts[].disk                 {disk: HOST_IMG, target}
#   image                         a string that is exactly "." or "..", or starts
#                                 / ./ ../ (host rootfs), or {bind: DIR} /
#                                 {disk: IMG}. A bare name ("ubuntu") is an OCI
#                                 ref even beside a same-named local dir: msb
#                                 0.7.8 pulls it from the registry (measured,
#                                 rip-cage-gt9j QA fold-in); "./name" is the path.
#   patches[].copy_file.src       copied into the rootfs before boot
#   patches[].copy_dir.src        likewise, a whole tree
#   patch_files[]                 a file of {patches: [...]} whose own copy srcs
#                                 count (reported as "patch_files[FILE]
#                                 patches[]...")
# `scripts` values are inline bodies and network/secrets/registry carry env
# names or allow-lists, never a host file: nothing to enforce there. Re-measure when
# the pinned msb version changes (a new key that reads a host path must be added
# here AND to tests/test-conf-host-src-floor.sh).
#
# A relative path resolves against the config file's directory (a patch_files
# entry's against that file's directory), as msb does; "~/" expands to $HOME.
# Paths travel NUL-delimited (jq --raw-output0, jq >= 1.7), never through @tsv,
# which escapes backslash, tab and newline and so changes the path the walk
# checks. Fails closed (non-zero, reason on stderr) when the config or a patch_files
# file cannot be read or parsed: rc cannot rule out what it copies.
# --------------------------------------------------------------------------
_protected_paths_conf_host_srcs() {
  local _conf="$1"
  local _jq_patches='
    (.patches // [])[]? | objects
    | ( (.copy_file | objects | .src // empty | ["patches[].copy_file.src", tostring]),
        (.copy_dir  | objects | .src // empty | ["patches[].copy_dir.src",  tostring]) )'
  local _json _rowsf _key _path _dir
  _rowsf="$(mktemp)" || return 1
  if ! _json="$(yq -o=json '.' "${_conf}" 2>&1)"; then
    echo "Error: could not parse the cage config ${_conf}: ${_json}" >&2
    rm -f "${_rowsf}"; return 1
  fi
  if ! printf '%s\n' "${_json}" | jq --raw-output0 '
    ( .image
      | if type == "string" then (select(test("^(/|\\./|\\.\\./|\\.\\.?$)")) | ["image", .])
        elif type == "object" then
          ( (.bind // empty | ["image.bind", tostring]), (.disk // empty | ["image.disk", tostring]) )
        else empty end ),
    ( (.mounts // [])[]? | objects | .disk // empty | ["mounts[].disk", tostring] ),
    ( '"${_jq_patches}"' ),
    ( (.patch_files // [])[]? | ["patch_files", tostring] )
    | .[]' > "${_rowsf}"; then
    echo "Error: could not read the host-path keys of the cage config ${_conf}." >&2
    rm -f "${_rowsf}"; return 1
  fi
  [[ -s "${_rowsf}" ]] || { rm -f "${_rowsf}"; return 0; }

  local _confdir _pf _pfjson _pfrowsf _pfkey
  _confdir="$(dirname "${_conf}")"
  # shellcheck disable=SC2094 # the early-exit rm only drops the file the loop reads
  while IFS= read -r -d '' _key && IFS= read -r -d '' _path; do
    [[ -z "${_path}" ]] && continue
    case "${_path}" in [~]/*) _path="${HOME}/${_path:2}" ;; esac
    [[ "${_path}" == /* ]] || _path="${_confdir}/${_path}"
    if [[ "${_key}" != patch_files ]]; then
      printf '%s\0%s\0' "${_key}" "${_path}"
      continue
    fi
    # A patch_files entry is itself read as {patches: [...]}; its copy srcs
    # are host reads too, relative to that file's directory.
    _pf="${_path}"
    if [[ ! -r "${_pf}" ]] || ! _pfjson="$(yq -o=json '.' "${_pf}" 2>&1)"; then
      echo "Error: the cage config ${_conf} lists patch_files entry ${_pf}, which rc cannot read or parse, so rc cannot rule out that it copies a protected path into the cage. Refusing to launch before any msb call (ADR-031 D2, fail closed). Fix or remove that entry." >&2
      rm -f "${_rowsf}"; return 1
    fi
    _pfrowsf="$(mktemp)" || { rm -f "${_rowsf}"; return 1; }
    if ! printf '%s\n' "${_pfjson}" | jq --raw-output0 "${_jq_patches} | .[]" > "${_pfrowsf}"; then
      echo "Error: could not read the patches of patch_files entry ${_pf} (cage config ${_conf})." >&2
      rm -f "${_rowsf}" "${_pfrowsf}"; return 1
    fi
    _dir="$(dirname "${_pf}")"
    while IFS= read -r -d '' _pfkey && IFS= read -r -d '' _path; do
      [[ -z "${_path}" ]] && continue
      case "${_path}" in [~]/*) _path="${HOME}/${_path:2}" ;; esac
      [[ "${_path}" == /* ]] || _path="${_dir}/${_path}"
      printf 'patch_files[%s] %s\0%s\0' "${_pf}" "${_pfkey}" "${_path}"
    done < "${_pfrowsf}"
    rm -f "${_pfrowsf}"
  done < "${_rowsf}"
  rm -f "${_rowsf}"
}

# --------------------------------------------------------------------------
# _protected_paths_conf_host_src_refuse CONF_FILE
#
# Refuse (non-zero, one Error: line on stderr naming the key and the path) when
# any host src _protected_paths_conf_host_srcs reports is protected, before any
# msb call. Same rule as a mount source, minus the cover: a copy or an attached
# rootfs/disk has no guest path msb can overlay with a tmpfs.
#   (a) the path itself, resolved (symlinks, final component too) and compared
#       case-insensitively, matches a list entry -- _protected_paths_path_match;
#   (b) a directory src that CONTAINS a listed name anywhere below it is refused
#       (the mount walk's find expression, prune: lines honoured);
#   (c) the path equals, lies inside, or contains the secrets directory.
# A src that does not exist is not refused here: msb fails on it itself.
# --------------------------------------------------------------------------
_protected_paths_conf_host_src_refuse() {
  local _conf="$1"
  local _rowsf _rc
  _rowsf="$(mktemp)" || return 1
  # NUL-delimited rows (see _protected_paths_conf_host_srcs); a temp file, as
  # a command substitution drops NUL.
  _protected_paths_conf_host_srcs "${_conf}" > "${_rowsf}" || { rm -f "${_rowsf}"; return 1; }
  [[ -s "${_rowsf}" ]] || { rm -f "${_rowsf}"; return 0; }
  _protected_paths_conf_host_src_scan "${_conf}" "${_rowsf}"; _rc=$?
  rm -f "${_rowsf}"
  return "${_rc}"
}

# _protected_paths_conf_host_src_scan CONF_FILE ROWS_FILE -- the body of
# _protected_paths_conf_host_src_refuse, over the NUL-delimited rows file.
_protected_paths_conf_host_src_scan() {
  local _conf="$1" _rowsf="$2"
  local _key _path _real _resolved _entry _found _list _e
  _protected_paths_check_deps || return 1
  local _entries
  _entries="$(_protected_paths_load)" || return 1
  # Seen by _protected_paths_path_match below through dynamic scope (rip-cage-1as6.33).
  local _pp_scan_entries="${_entries}" _pp_scan_lentries
  _pp_scan_lentries="$(printf '%s' "${_entries}" | tr '[:upper:]' '[:lower:]')"
  _list="$(_protected_paths_resolve 2>/dev/null)" || _list=""

  local -a _find_expr=() _prune_expr=() _not_dir=()
  while IFS= read -r _e; do
    [[ -z "${_e}" ]] && continue
    _not_dir=()
    case "${_e}" in
      prune:*)
        if [[ ${#_prune_expr[@]} -gt 0 ]]; then _prune_expr+=(-o); fi
        _prune_expr+=(-name "${_e#prune:}")
        continue ;;
      # A file: name never matches a directory. A link ending at one still does,
      # unlike in the mount walk: a copy may follow the link out of the tree.
      file:*) _e="${_e#file:}"; _not_dir=(! -type d) ;;
    esac
    if [[ ${#_find_expr[@]} -gt 0 ]]; then _find_expr+=(-o); fi
    if [[ "${_e}" == */* ]]; then _find_expr+=(\( -ipath "*/${_e}"); else _find_expr+=(\( -iname "${_e}"); fi
    _find_expr+=(${_not_dir[@]+"${_not_dir[@]}"} \))
  done <<< "${_entries}"
  if [[ ${#_prune_expr[@]} -gt 0 ]]; then _prune_expr=(-o \( "${_prune_expr[@]}" \) -prune); fi

  while IFS= read -r -d '' _key && IFS= read -r -d '' _path; do
    [[ -z "${_path}" ]] && continue
    while [[ "${_path}" == */ && "${_path}" != "/" ]]; do _path="${_path%/}"; done
    _real="$(cd "$(dirname "${_path}")" 2>/dev/null && printf '%s/%s\n' "$(pwd -P)" "$(basename "${_path}")")" || _real="${_path}"
    _resolved="$(_protected_paths_walk_path "${_path}")" || true
    if _entry="$(_protected_paths_path_match "${_real}")" || _entry="$(_protected_paths_path_match "${_resolved}")"; then
      echo "Error: the cage config ${_conf} key ${_key} names ${_path}, which is a protected path ('${_entry}'). Refusing to launch before any msb call: rip-cage does not copy or attach a credential store into a cage through any config key (ADR-031 D2a). Remove that entry from ${_conf}, or — if you have decided '${_entry}' is not a secret — remove that line from the protected-paths list this run read: ${_list:-\$RC_PROTECTED_PATHS, \$XDG_CONFIG_HOME/rip-cage/protected-paths, or the copy shipped beside rc}" >&2
      return 1
    fi
    if _mount_src_exposes_secrets_dir "${_resolved}"; then
      echo "Error: the cage config ${_conf} key ${_key} names ${_path}, which is or contains $(_protected_paths_secrets_dir) -- the secrets directory msb --secret reads the real token value from. Refusing to launch before any msb call (ADR-031 D5(a)). Remove that entry from ${_conf}." >&2
      return 1
    fi
    [[ -d "${_resolved}" && ${#_find_expr[@]} -gt 0 ]] || continue
    _found="$(find "${_resolved}" -mindepth 1 \( "${_find_expr[@]}" \) -print ${_prune_expr[@]+"${_prune_expr[@]}"} 2>/dev/null | LC_ALL=C sort | head -n 1)"
    if [[ -n "${_found}" ]]; then
      echo "Error: the cage config ${_conf} key ${_key} names the directory ${_path}, which contains the protected path ${_found}. Refusing to launch before any msb call: a copied or attached tree cannot be covered the way a mount can, so rip-cage does not let one carry a credential store into a cage (ADR-031 D2a). Narrow ${_key} to a tree without it, or remove that entry from ${_conf}. Protected-paths list this run read: ${_list:-\$RC_PROTECTED_PATHS, \$XDG_CONFIG_HOME/rip-cage/protected-paths, or the copy shipped beside rc}" >&2
      return 1
    fi
  done < "${_rowsf}"
  return 0
}

# --------------------------------------------------------------------------
# _mount_src_authority_warn KIND HOST_SRC CONF_DIR
#
# The warn-and-skip posture for an rc-COMPUTED mount (ADR-032 D2; ADR-023 D6):
# when HOST_SRC overlaps an authority directory, print one Warning: line on
# stderr naming that directory and the dropped mount, and return 0 so the
# caller skips the mount; return 1 (silently) when it does not overlap.
# Optional 4th argument: a note appended to the warning.
# Call as `if _mount_src_authority_warn "skill symlink mount" "$src" "$dir"; then continue; fi`.
# --------------------------------------------------------------------------
_mount_src_authority_warn() {
  local _kind="$1" _src="$2" _conf_dir="${3:-}" _note="${4:-}"
  _mount_src_overlaps_authority_dir "${_src}" "${_conf_dir}" || return 1
  if [[ -n "${_PP_AUTH_HIT}" ]]; then
    echo "Warning: skipping ${_kind} ${_src} -- it equals, contains, or lies inside the rc authority directory ${_PP_AUTH_HIT}, which a cage must not reach (ADR-032 D2)${_note:+; ${_note}}" >&2
  else
    echo "Warning: skipping ${_kind} ${_src} -- its path cannot be resolved (dangling symlink or loop), so rc cannot rule out that it reaches an rc authority directory (ADR-032 D2)" >&2
  fi
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_breadcrumb
#
# Echo the path of the rc-owned empty file used as a read-only cover over a
# protected FILE. One file per cage (rip-cage-rsh9.13): rc up sets _PP_COVER_KEY
# from the project path, so a cage that ever got write access to its own cover
# source could not put content in front of another cage's credentials. A file
# that is no longer empty is replaced, never reused. Without a key (a direct
# call) the name is the plain protected-cover.empty. The files are zero bytes,
# one per project path, and rc destroy leaves them.
# --------------------------------------------------------------------------
_protected_paths_breadcrumb() {
  local _dir="${HOME}/.cache/rc"
  local _file="${_dir}/protected-cover${_PP_COVER_KEY:+.${_PP_COVER_KEY}}.empty"
  if [[ -s "${_file}" || -L "${_file}" ]]; then
    rm -f "${_file}" || {
      echo "Error: the protected-path cover ${_file} is not an empty file and could not be replaced." >&2
      return 1
    }
  fi
  if [[ ! -f "${_file}" ]]; then
    mkdir -p "${_dir}" || {
      echo "Error: could not create ${_dir} for the protected-path cover breadcrumb." >&2
      return 1
    }
    : > "${_file}" || {
      echo "Error: could not create the protected-path cover breadcrumb at ${_file}." >&2
      return 1
    }
    chmod 0444 "${_file}" 2>/dev/null || true
  fi
  printf '%s\n' "${_file}"
}

# --------------------------------------------------------------------------
# _protected_paths_plain_hit PATH PLAIN_SET
#
# Does PATH hit a plain (non-file:) entry in PLAIN_SET (newline-framed)? The
# leg (b) directory rule: a DIRECTORY found by a file: entry stays visible
# unless a plain entry names it too. Case-insensitive, like the scan.
# --------------------------------------------------------------------------
_protected_paths_plain_hit() {
  local _p _e
  _p="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  while IFS= read -r _e; do
    [[ -z "${_e}" ]] && continue
    _e="$(printf '%s' "${_e}" | tr '[:upper:]' '[:lower:]')"
    _protected_paths_entry_hit "${_p}" "${_e}" && return 0
  done <<< "$2"
  return 1
}

# --------------------------------------------------------------------------
# _protected_paths_depth_cut HOST DEPTH ENTRIES
#
# Echo one entry at depth DEPTH+1 below HOST (so the cap really did truncate
# the walk), not inside a prune: directory, or nothing. Non-zero never.
# --------------------------------------------------------------------------
_protected_paths_depth_cut() {
  local _h="$1" _d="$2" _ent="$3" _names _re
  while [[ "${_h}" == */ && "${_h}" != "/" ]]; do _h="${_h%/}"; done
  _names="$(printf '%s\n' "${_ent}" | sed -n 's/^prune://p' | sed 's/[][*.^$\\]/\\&/g' | paste -sd'|' -)"
  _re="(^|/)(${_names:-@@none@@})(/|$)"
  find -H "${_h}" -mindepth "$(( _d + 1 ))" -maxdepth "$(( _d + 1 ))" -print 2>/dev/null \
    | PP_RE="${_re}" PP_N="$(( ${#_h} + 2 ))" awk 'substr($0, ENVIRON["PP_N"]) !~ ENVIRON["PP_RE"] { print; exit }'
  return 0
}

# _protected_paths_depth_args DECISION -- set the caller's _depth_args array
# (dynamic scope) to find's depth cap; left alone when RC_PROTECTED_SCAN_DEPTH
# is unset. Fail closed, naming DECISION: 0, a negative or a non-integer would
# make find cover nothing.
_protected_paths_depth_args() {
  [[ -n "${RC_PROTECTED_SCAN_DEPTH:-}" ]] || return 0
  if [[ ! "${RC_PROTECTED_SCAN_DEPTH}" =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: RC_PROTECTED_SCAN_DEPTH='${RC_PROTECTED_SCAN_DEPTH}' is not a positive integer. Unset it to scan each mounted tree whole (the default), or set it to a whole number 1 or more to cap the scan at that depth. Refusing to launch before any msb call ($1, fail closed)." >&2
    return 1
  fi
  _depth_args=(-maxdepth "${RC_PROTECTED_SCAN_DEPTH}")
}

# --------------------------------------------------------------------------
# _protected_paths_enforce CONF_FILE ROWS CLASS
#
# ROWS: the config's bind-mount rows (_protected_paths_conf_bind_mounts); empty
# means zero mounts. CLASS: the _git_classify_repos result, or --tmpfs-only
# from the classifier itself (see below).
#
# The whole rule, run once per `rc up` before any msb call. Prints the cover
# flags it generated to STDOUT, one msb argv token per line. Returns
# non-zero, with the reason on stderr, on any refusal.
#
# SCAN DEPTH. Leg (b) walks each mounted tree to any depth by default, so a
# workbench cage mounting ~/code covers the credentials in ~/code/<group>/
# <repo>/ (rip-cage-npbb). The walk is paid on EVERY rc up. Measured
# 2026-11-09, GNU find in a plain non-interactive bash, ~/code (545k files):
# ~/code alone, 1.6s (2.2s before the prune: lines; the 7 covers that change
# dropped came from file:credentials, which stopped covering SDK and source
# DIRECTORIES named credentials). The workbench shape -- ~/code rw plus two
# repos in it :ro on top -- costs 1.9s here plus 0.7s for _git_exec_covers'
# .git walk, about 2.6s per rc up: each ro overlay is walked twice, once by
# its own scan and once by the rw scan beneath it (whose findings there are
# then dropped, see THE DEEPEST MOUNT below). A set
# $RC_PROTECTED_SCAN_DEPTH (a positive integer; anything else refuses) caps
# the walk (find -maxdepth) for a tree too large to walk every launch;
# anything past the cap is then uncovered.
#
# LIST PREFIXES (the list file's header has the operator's version): a
# "file:NAME" line covers a FILE so named and never a directory, though the
# scan still descends into such a directory; a "prune:NAME" line protects
# nothing and stops the scan descending into a directory so named.
# --------------------------------------------------------------------------
_protected_paths_enforce() {
  local _conf="$1"
  # Depth bound for find: none unless RC_PROTECTED_SCAN_DEPTH is set (see
  # SCAN DEPTH above). Expanded as ${_depth_args[@]+...}: bash 3.2 + set -u
  # rejects a bare empty-array expansion (ADR-008 D5).
  local -a _depth_args=()
  _protected_paths_depth_args "ADR-031 D2" || return 1

  _protected_paths_check_deps || return 1

  local _entries
  _entries="$(_protected_paths_load)" || return 1
  # Seen by _protected_paths_path_match below through dynamic scope (rip-cage-1as6.33).
  local _pp_scan_entries="${_entries}" _pp_scan_lentries
  _pp_scan_lentries="$(printf '%s' "${_entries}" | tr '[:upper:]' '[:lower:]')"

  # NAME THE FILE THIS RUN READ in any refusal below (rip-cage-ely4.7.14). The
  # list's location depends on $RC_PROTECTED_PATHS / $XDG_CONFIG_HOME, so
  # "your protected-paths list" alone leaves the operator guessing which of the
  # three candidates rc actually resolved.
  local _list
  _list="$(_protected_paths_resolve 2>/dev/null)" || _list=""

  # rc never merges the shipped list into an operator's own copy, so a copy made
  # before a shipped entry existed silently lacks it (rip-cage-p4ss.8). Print one
  # stderr notice naming the shipped lines the copy lacks, once per `rc up` (not
  # on the --tmpfs-only classification call). Notice only: nothing is merged and
  # the launch proceeds, so keeping the old list is a knowing act. Silent when
  # the list in use IS the shipped one.
  if [[ "$3" != "--tmpfs-only" ]]; then
    local _ship="${SCRIPT_DIR:-}/share/rip-cage/protected-paths" _strip _missing
    if [[ -n "${_list}" && -r "${_list}" && -r "${_ship}" && ! "${_list}" -ef "${_ship}" ]]; then
      _strip='s/[[:space:]]*#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//'
      _missing="$(sed -e "${_strip}" "${_ship}" | grep -v '^$' | sort -u \
        | comm -23 - <(sed -e "${_strip}" "${_list}" | grep -v '^$' | sort -u) | paste -sd' ' -)"
      if [[ -n "${_missing}" ]]; then
        echo "Notice: your protected-paths list at ${_list} lacks shipped entries: ${_missing}. rc never merges the two lists, so those names are not protected in this cage. Copy the lines from ${_ship} into your list, or keep the old list knowingly." >&2
      fi
    fi
  fi

  # Classified repos (_git_classify_repos), passed in by rc up as the third
  # argument: nothing at or under a hidden repo gets a cover, and nothing
  # strictly under a skipped one (a --tmpfs inside the read-only README bind,
  # or a bind inside a tmpfs, aborts boot; a skipped repo's own tmpfs is the
  # cover the skip leaves it to).
  # A third argument of --tmpfs-only is _git_classify_repos asking which
  # directories get a tmpfs: it prints only those --tmpfs lines and never
  # refuses for what it finds (no direct-mount refusal, no file cover, no
  # unplaceable or non-regular finding), so content a hide makes invisible
  # cannot stop the launch. The real call refuses under its own code.
  local _hide_g="" _skip_g="" _tmpfs_only=false
  if [[ "$3" == "--tmpfs-only" ]]; then
    _tmpfs_only=true
  else
    _hide_g="$(_git_class_guests hide "$3")"
    _skip_g="$(_git_class_guests skip "$3")"
  fi

  local _mounts="$2"
  [[ -z "${_mounts}" ]] && return 0

  # Build the find expressions once: -name a -o -name b -o ... for the
  # protected names, and the same for the prune: names. A file: name is
  # searched like any other; a directory it finds is dropped in the loop
  # below, so the scan still descends into it. _plain and _fileonly hold
  # newline-framed name sets for that check.
  local -a _find_expr=() _prune_expr=()
  local _entry _plain=$'\n' _fileonly=$'\n'
  while IFS= read -r _entry; do
    [[ -z "${_entry}" ]] && continue
    case "${_entry}" in
      prune:*)
        if [[ ${#_prune_expr[@]} -gt 0 ]]; then _prune_expr+=(-o); fi
        _prune_expr+=(-name "${_entry#prune:}")
        continue ;;
      file:*) _entry="${_entry#file:}"; _fileonly+="${_entry}"$'\n' ;;
      *) _plain+="${_entry}"$'\n' ;;
    esac
    if [[ ${#_find_expr[@]} -gt 0 ]]; then _find_expr+=(-o); fi
    # A name with a '/' is a path SUFFIX: -ipath "*/ENTRY".
    if [[ "${_entry}" == */* ]]; then _find_expr+=(-ipath "*/${_entry}"); else _find_expr+=(-iname "${_entry}"); fi
  done <<< "${_entries}"
  # A name match prints and keeps descending; only a non-matching prune:
  # name stops the walk. -mindepth 1 keeps a mount root that carries a
  # prune: name scanned (leg (a) already checked the root itself).
  if [[ ${#_prune_expr[@]} -gt 0 ]]; then
    _prune_expr=(-o \( "${_prune_expr[@]}" \) -prune)
  fi
  # A list of prune: lines alone protects nothing: the empty-list opt-out
  # again, which _protected_paths_load refuses for the same reason.
  if [[ ${#_find_expr[@]} -eq 0 ]]; then
    echo "Error: the protected-paths list at ${_list:-\$RC_PROTECTED_PATHS} has only prune: lines, so it protects nothing. Refusing to launch — the mount-side floor has no opt-out (ADR-031 D2). Restore the protected names." >&2
    return 1
  fi

  local _breadcrumb=""
  local _host _guest _mode _real _resolved _found _rel _guest_target
  local _targets="" _shadow _t _skipped_here
  local -a _covers=()

  # THE DEEPEST MOUNT OWNS ITS SUBTREE (rip-cage-npbb round 3). When one mount
  # sits on top of another (~/code rw at /code, a repo in it :ro at
  # /code/<group>/<repo>), the guest sees only the top one there, so only its
  # scan may cover that subtree: a --mount-file cover from the rw scan would
  # land inside the ro share and kill agentd at boot. _shadow is, per mount,
  # every other target strictly below its own.
  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -n "${_guest}" ]] && _targets+="${_guest%/}"$'\n'
  done <<< "${_mounts}"

  while IFS=$'\t' read -r _host _guest _mode; do
    [[ -z "${_host}" ]] && continue
    _shadow=""
    while IFS= read -r _t; do
      [[ -n "${_t}" && "${_t}" == "${_guest%/}/"* ]] && _shadow+="${_t}"$'\n'
    done <<< "${_targets}"

    # Normalise the source's trailing slashes (rip-cage-rsh9.3): leg (b) strips
    # "${_host}/" off each finding, and a source written proj/ or proj// made
    # that pattern never match, so every cover was silently skipped.
    while [[ "${_host}" == */ && "${_host}" != "/" ]]; do _host="${_host%/}"; done
    local _prefix="${_host%/}/"

    # --- (a) refuse a DIRECT mount of a listed path ------------------------
    # Component-equals against two spellings of the source, each tested: the
    # dirname-resolved path with the source's own last component as written
    # (_real: a link NAMED .ssh is refused even if it points somewhere
    # harmless) and the FULL realpath (_resolved, below: lnk -> ~/.ssh is
    # refused). rc refuses before any msb call, and the message never echoes
    # the mount's contents.
    _real="$(cd "$(dirname "${_host}")" 2>/dev/null && printf '%s/%s\n' "$(pwd -P)" "$(basename "${_host}")")" || _real="${_host}"
    # A symlinked FINAL component is followed too (QA F1): msb follows a
    # symlinked file source, so /tmp/x -> ~/.netrc must match on the
    # resolved path, not only on the link's own name.
    _resolved="$(_protected_paths_walk_path "${_host}")" || true
    if [[ "${_tmpfs_only}" != true ]] && { _entry="$(_protected_paths_path_match "${_real}")" || _entry="$(_protected_paths_path_match "${_resolved}")"; }; then
      echo "Error: the cage config ${_conf} mounts ${_host}, which is a protected path ('${_entry}'). Refusing to launch before any msb call: rip-cage does not show a credential store into a cage (ADR-031 D2a). Remove that mount line from ${_conf}, or — if you have decided '${_entry}' is not a secret — remove that line from the protected-paths list this run read: ${_list:-\$RC_PROTECTED_PATHS, \$XDG_CONFIG_HOME/rip-cage/protected-paths, or the copy shipped beside rc}" >&2
      return 1
    fi

    # --- (b) AUTO-COVER a listed path found inside the tree ----------------
    [[ ! -d "${_host}" ]] && continue

    # A directory cover already hides everything beneath it, so a second cover
    # for a listed path INSIDE it is both redundant and broken: its target sits
    # under a tmpfs msb has just created, and mounting into that tmpfs aborts
    # the boot. Findings are walked parent-first (sort) so an ancestor's cover
    # is always recorded before its children are considered.
    local -a _dir_covered=()
    local _ancestor _skip

    # A set depth cap is the one way this walk can leave something unexplored:
    # say so, once per mount, rather than cutting in silence.
    if [[ "${_tmpfs_only}" != true && ${#_depth_args[@]} -gt 0 ]]; then
      local _cut
      _cut="$(_protected_paths_depth_cut "${_host}" "${RC_PROTECTED_SCAN_DEPTH}" "${_entries}")" || _cut=""
      if [[ -n "${_cut}" ]]; then
        echo "Warning: RC_PROTECTED_SCAN_DEPTH=${RC_PROTECTED_SCAN_DEPTH} stopped the protected-paths scan of ${_host} at depth ${RC_PROTECTED_SCAN_DEPTH}: directories below (for example ${_cut}) were not scanned, so a credential file there is NOT covered. Unset RC_PROTECTED_SCAN_DEPTH to scan the whole tree, or raise it (ADR-031 D2)." >&2
      fi
    fi

    while IFS= read -r _found; do
      [[ -z "${_found}" ]] && continue
      _rel="${_found#"${_prefix}"}"
      if [[ "${_rel}" == "${_found}" ]]; then
        [[ "${_tmpfs_only}" == true ]] && continue
        # find walked ${_host}, so every finding is under it. A strip failure
        # means the cover target is unknown: refuse, never skip (fail closed).
        echo "Error: the cage config ${_conf} mounts ${_host}, and rc found the protected path ${_found} but could not place it under that mount to cover it. Refusing to launch rather than leaving it exposed (ADR-031 D2, fail closed). Check that mount line's source path." >&2
        return 1
      fi

      _skip=false
      for _ancestor in ${_dir_covered[@]+"${_dir_covered[@]}"}; do
        if [[ "${_found}" == "${_ancestor}"/* ]]; then _skip=true; break; fi
      done
      [[ "${_skip}" == "true" ]] && continue

      # A file: name covers files only (~/.aws/credentials), not a directory
      # such as an SDK's lib/credentials/ -- unless a plain line names it too.
      if [[ -d "${_found}" ]] && ! _protected_paths_plain_hit "${_found}" "${_plain}"; then
        continue
      fi

      _guest_target="${_guest%/}/${_rel}"
      _git_at_or_under "${_guest_target}" "${_hide_g}" && continue
      _skipped_here=false
      while IFS= read -r _t; do
        [[ -n "${_t}" && "${_guest_target}" == "${_t}/"* ]] && _skipped_here=true
      done <<< "${_skip_g}"
      [[ "${_skipped_here}" == true ]] && continue
      # Under a deeper mount's target: that mount's own scan covers it.
      [[ -n "${_shadow}" ]] && _git_at_or_under "${_guest_target}" "${_shadow}" && continue

      # Only directories get a tmpfs; the file covers and the refusal that
      # follow are not this mode's business.
      [[ "${_tmpfs_only}" == true && ! -d "${_found}" ]] && continue
      if [[ -d "${_found}" ]]; then
        # A directory reads empty under a tmpfs; siblings stay visible.
        _covers+=(--tmpfs "${_guest_target}")
        _dir_covered+=("${_found}")
      elif [[ -f "${_found}" ]]; then
        # A regular file is shadowed by an empty read-only file mount. A tmpfs
        # cannot do this job: msb creates a tmpfs target as a DIRECTORY, so a
        # tmpfs over an existing file aborts the boot (measured, ely4.16 Q7).
        #
        # Inside a READ-ONLY mount msb cannot place this cover: it must create
        # the bind target in the ro share, and agentd dies at boot ("failed to
        # create bind target ...: Read-only file system", msb 0.7.4-0.7.13,
        # rip-cage-dnwv / rip-cage-2wsi). So the file becomes an IN-GUEST
        # cover target instead (rip-cage-849o): the token pair below never
        # reaches msb; rc applies it as root before init, fail closed
        # (share/rip-cage/guest-file-covers.sh). A directory cover over an existing
        # dir boots fine in an ro share, so only the file case goes in-guest.
        # When msb fixes superradcompany/microsandbox#2000, delete this branch
        # and guest-file-covers.sh: the --mount-file line below then serves
        # ro mounts too.
        if [[ "${_mode}" == "ro" ]]; then
          _covers+=(--rc-guest-file-cover "${_guest_target}")
          continue
        fi
        if [[ -z "${_breadcrumb}" ]]; then
          _breadcrumb="$(_protected_paths_breadcrumb)" || return 1
        fi
        _covers+=(--mount-file "${_breadcrumb}:${_guest_target}:ro")
      else
        # Socket, fifo, device: msb has no cover primitive for these, and
        # leaving it uncovered would be failing open.
        echo "Error: the cage config ${_conf} mounts ${_host}, which contains the protected path ${_found} — and that is neither a regular file nor a directory, so msb has no mount that can cover it. Refusing to launch rather than leaving it exposed (ADR-031 D2, fail closed). Move it out of the mounted tree, or narrow the mount." >&2
        return 1
      fi
    done < <(find -H "${_host}" -mindepth 1 ${_depth_args[@]+"${_depth_args[@]}"} \( "${_find_expr[@]}" \) -print ${_prune_expr[@]+"${_prune_expr[@]}"} 2>/dev/null | LC_ALL=C sort)
  done <<< "${_mounts}"

  if [[ ${#_covers[@]} -gt 0 ]]; then
    printf '%s\n' "${_covers[@]}"
  fi
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_hidden_repo_dir / _protected_paths_hidden_repo_ensure
#
# The rc-owned host directory every hide mounts read-only over a nested repo:
# <rc-cache>/hidden-repo/, holding one README.md with fixed text. It lives
# beside protected-cover.empty. _ensure creates it only when missing, and never
# under --dry-run (a running cage's mount source is never rewritten, and the
# hide adds no dry-run write).
# --------------------------------------------------------------------------
_protected_paths_hidden_repo_dir() {
  printf '%s\n' "${HOME}/.cache/rc/hidden-repo"
}

_protected_paths_hidden_repo_ensure() {
  local _dir
  _dir="$(_protected_paths_hidden_repo_dir)"
  [[ "${DRY_RUN:-}" == "true" ]] && return 0
  [[ -f "${_dir}/README.md" ]] && return 0
  mkdir -p "${_dir}" || {
    echo "Error: could not create ${_dir} for the hidden-repo README (ADR-002 D11)." >&2
    return 1
  }
  printf '%s\n' \
    '# This directory is a git repo that rip-cage hides' \
    '' \
    'This is a host git repo rip-cage hides: clone it onto your volume instead. See the cage-config skill.' \
    > "${_dir}/README.md" || {
    echo "Error: could not write the hidden-repo README at ${_dir}/README.md (ADR-002 D11)." >&2
    return 1
  }
  chmod 0755 "${_dir}" 2>/dev/null || true
  chmod 0444 "${_dir}/README.md" 2>/dev/null || true
  return 0
}

# --------------------------------------------------------------------------
# _protected_paths_conf_targets CONF_FILE
#
# Echo one line per entry of the config's mounts list, whatever its kind (bind,
# named volume, tmpfs): SOURCE-LABEL<TAB>GUEST_TARGET. _protected_paths_conf_
# bind_mounts keeps only binds; the nested-repo rules need every target, since
# a volume or tmpfs laid over or inside a nested repo defeats a hide as surely
# as a bind does. Non-zero when the list cannot be parsed.
# --------------------------------------------------------------------------
_protected_paths_conf_targets() {
  local _json
  _json="$(yq -o=json '.mounts // []' "$1" 2>/dev/null)" || return 1
  printf '%s\n' "${_json}" | jq -r "${_PP_JQ_CANON}"'
    .[]?
    | if type == "string" then
        split(":") as $f | [ $f[0], ($f[1] // "" | canon) ]
      elif type == "object" then
        [ ((.bind // .named // "tmpfs") | tostring),
          ((.target // (.tmpfs | strings | select(startswith("/"))) // "") | tostring | canon) ]
      else empty end
    | select(.[1] != "")
    | @tsv
  '
}

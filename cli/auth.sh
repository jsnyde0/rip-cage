#!/usr/bin/env bash
# cli/auth.sh -- extracted from rc (behavior-preserving decomposition, rip-cage-gto1).
# NOTE: sourced by the rc shim; must NOT set -euo pipefail (shim owns strict mode once).
#
# The host-side secret gate (rip-cage-n7kw.12.2). A cage config's `secrets:`
# block binds each credential to its allowed hosts (msb --secret, ADR-031
# D1/D5(a)); `_up_prepare_conf_secret_env` (cli/up.sh) reads each real value
# from $XDG_CONFIG_HOME/rip-cage/secrets/<NAME>. `rc auth`, `rc up` and
# `rc doctor` check every declared secret the same way and name none of them:
# present, a regular file (never a symlink), owned by you, mode 0600,
# readable, non-empty. A name already exported in the host shell passes.
#
# `rc auth` never reads a keychain, never runs a login flow and never
# prompts -- it is a no-prompt check (agent-first: no human in the loop).

# Setup-token shape floor. `claude setup-token` prints a long-lived OAuth
# token with an "sk-ant-oat" prefix followed by ~108 characters drawn only
# from [A-Za-z0-9_-] (observed shape); real tokens run to ~118 characters
# total. 80 is well below that while far above a truncated paste. Used only
# for SHAPE; the value is never printed, logged, or compared.
_AUTH_SHAPE_MIN_LEN=80

# _auth_secret_file NAME — echo the host-side file for secret NAME: the
# directory comes from _protected_paths_secrets_dir (cli/lib/protected_paths.sh),
# the one place that derives it (ADR-031 D5(a): outside every cage mount).
_auth_secret_file() {
  local _dir
  _dir="$(_protected_paths_secrets_dir)" || return 1
  echo "${_dir}/$1"
}

# _auth_file_mode FILE — echo FILE's permission bits as a bare octal string
# ("600"), portable across GNU stat (Linux) and BSD stat (macOS). Echoes
# nothing and returns non-zero if stat is unavailable or FILE vanished
# between the caller's existence check and this call.
#
# rip-cage-ely4.7.17 fix round 3, finding 1: GNU coreutils' `stat -f` is a
# DIFFERENT flag from BSD's -- "-f" means "report the FILESYSTEM, not the
# file" on GNU, so `stat -f '%Lp' FILE` there prints filesystem status to
# STDOUT and still exits 1 (wrong output, not a clean failure). The old
# `stat -f ... || stat -c ...` one-liner ran both on GNU (the `||` only
# short-circuits on the first's exit code) and its stdout was the
# CONCATENATION of the filesystem-status junk AND the real "600" -- which
# never string-equals "600", so `rc auth` and `rc up`'s gate failed on every
# Linux host. Each branch below is captured SEPARATELY and only returned on
# its OWN success, so the two invocations' stdout can never mix. GNU's -c
# form is tried first (this is the common case, Linux); BSD's `stat -c`
# fails fast with empty stdout and a non-zero exit, so the `&&` falls
# through to the BSD -f form cleanly.
_auth_file_mode() {
  local _mode
  if _mode=$(stat -c '%a' "$1" 2>/dev/null) && [[ -n "$_mode" ]]; then
    printf '%s' "$_mode"
    return 0
  fi
  if _mode=$(stat -f '%Lp' "$1" 2>/dev/null) && [[ -n "$_mode" ]]; then
    printf '%s' "$_mode"
    return 0
  fi
  return 1
}

# _auth_setup_token_shape_ok VALUE — PENDING EXCEPTION, NOT GENERIC.
# debt: the setup-token shape check (ADR-031 D3) stays exactly as it was
# until the human rules on it (rip-cage-n7kw.12.2 notes). It is the ONE
# place cli/ names a secret: `_auth_secret_check` applies it to the Claude
# login secret alone (named at its one call site). Rules: "sk-ant-oat" prefix,
# only [A-Za-z0-9_-] after
# it, total length >= _AUTH_SHAPE_MIN_LEN, single line. Delete this function
# and its one call site when the ruling lands.
_auth_setup_token_shape_ok() {
  local _value="$1"
  [[ "$_value" == *$'\n'* ]] && return 1
  [[ "$_value" =~ ^sk-ant-oat[A-Za-z0-9_-]*$ ]] || return 1
  [[ "${#_value}" -ge "$_AUTH_SHAPE_MIN_LEN" ]] || return 1
  return 0
}

# _auth_secrets_dir_problem — the ONE predicate for the secrets directory's
# posture, shared by this gate and `_up_prepare_conf_secret_env` (cli/up.sh),
# which will not read a file under a directory another user owns or can write
# into (that user could swap a file). Echoes the problem and returns 0 when
# the directory is bad; returns 1 (silent) when it is fine or absent. The
# dir's read bits are NOT required closed: `mkdir -p` makes 0755 and the
# files are 0600 (deferred, not forgotten).
_auth_secrets_dir_problem() {
  local _dir _mode
  _dir="$(_protected_paths_secrets_dir)" || return 1
  [[ -d "$_dir" ]] || return 1
  if [[ ! -O "$_dir" ]]; then
    echo "${_dir} is not owned by you"
    return 0
  fi
  _mode=$(_auth_file_mode "$_dir" 2>/dev/null || echo "")
  if [[ -n "$_mode" && "${_mode: -2}" =~ [2367] ]]; then
    echo "${_dir} is writable by group or others (mode ${_mode}); use chmod 700"
    return 0
  fi
  return 1
}

# _auth_secret_check NAME — verify secret NAME's host file. A name already
# exported in the host environment passes (msb reads the live variable).
# NEVER prints the value. Sets _AUTH_SECRET_REASON on failure to one of:
#   bad_name | dir_bad | missing | not_regular_file | not_owner | bad_mode |
#   not_readable | empty | malformed
# Returns 0 (valid) or 1 (invalid, reason set).
_auth_secret_check() {
  local _name="$1" _file _mode _value
  _AUTH_SECRET_REASON=""
  # A name becomes a path component and a variable name: trust boundary.
  if [[ ! "$_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    _AUTH_SECRET_REASON="bad_name"
    return 1
  fi
  # Exported means in the ENVIRONMENT msb inherits: a shell variable that is
  # merely set (rc's own SCRIPT_DIR, a caller's local) is not exported.
  [[ -n "$(printenv "$_name" 2>/dev/null)" ]] && return 0
  if _auth_secrets_dir_problem >/dev/null; then
    _AUTH_SECRET_REASON="dir_bad"
    return 1
  fi
  _file=$(_auth_secret_file "$_name")
  if [[ -L "$_file" ]]; then
    _AUTH_SECRET_REASON="not_regular_file"
    return 1
  fi
  if [[ ! -e "$_file" ]]; then
    _AUTH_SECRET_REASON="missing"
    return 1
  fi
  if [[ ! -f "$_file" ]]; then
    _AUTH_SECRET_REASON="not_regular_file"
    return 1
  fi
  if [[ ! -O "$_file" ]]; then
    _AUTH_SECRET_REASON="not_owner"
    return 1
  fi
  _mode=$(_auth_file_mode "$_file")
  if [[ "$_mode" != "600" ]]; then
    _AUTH_SECRET_REASON="bad_mode"
    return 1
  fi
  if [[ ! -r "$_file" ]]; then
    _AUTH_SECRET_REASON="not_readable"
    return 1
  fi
  _value="$(cat "$_file" 2>/dev/null)"
  if [[ -z "$_value" ]]; then
    _AUTH_SECRET_REASON="empty"
    return 1
  fi
  if [[ "$_name" == "CCTOK" ]] && ! _auth_setup_token_shape_ok "$_value"; then
    _AUTH_SECRET_REASON="malformed"
    return 1
  fi
  return 0
}

# _auth_secret_fail_message NAME REASON — the operator-facing text for a
# _auth_secret_check failure: line 1 names the secret, the file and the
# problem; line 2 says what to do. Never the value. The one message home,
# shared by `rc auth`, the `rc up` gate and `rc doctor`.
_auth_secret_fail_message() {
  local _name="$1" _reason="$2" _file
  _file=$(_auth_secret_file "$_name" 2>/dev/null || echo "<secrets dir>/${_name}")
  case "$_reason" in
    bad_name) echo "Secret '${_name}' is not a valid name (letters, digits and underscore only; it becomes a file name and a variable name)."; return ;;
    missing) echo "Secret ${_name}: no file at ${_file}." ;;
    not_regular_file) echo "Secret ${_name}: ${_file} is not a regular file (a symlink is refused)." ;;
    not_owner) echo "Secret ${_name}: ${_file} is not owned by you." ;;
    bad_mode) echo "Secret ${_name}: ${_file} is mode $(printf '%04d' "$(_auth_file_mode "$_file" 2>/dev/null || echo 0)"), not 0600." ;;
    dir_bad) echo "Secret ${_name}: the secrets directory is unsafe: $(_auth_secrets_dir_problem)."; echo "Fix the directory (chown/chmod 700) before rc reads any secret under it."; return ;;
    not_readable) echo "Secret ${_name}: ${_file} exists but rc cannot read it." ;;
    empty) echo "Secret ${_name}: ${_file} is empty." ;;
    malformed) echo "Secret ${_name}: ${_file} does not hold a setup-token-shaped value ('sk-ant-oat' prefix, only [A-Za-z0-9_-] after it, at least ${_AUTH_SHAPE_MIN_LEN} characters total)." ;;
    *) echo "Secret ${_name}: ${_file}: check failed." ;;
  esac
  echo "Save the value to ${_file} and chmod 600 it, or export ${_name} in your shell."
}

# _auth_check_conf_secrets CONF — check every secret CONF declares, in order.
# On the first bad one sets _AUTH_BAD_NAME and _AUTH_SECRET_REASON, returns 1.
# On success sets _AUTH_CHECKED_NAMES (space-separated), returns 0. Returns 2
# when CONF is unreadable or its YAML cannot be parsed (nothing was checked;
# callers fail closed), 3 when yq is not installed.
_auth_check_conf_secrets() {
  local _conf="$1" _n _names
  _AUTH_BAD_NAME=""
  _AUTH_CHECKED_NAMES=""
  command -v yq &>/dev/null || return 3
  [[ -r "$_conf" ]] || return 2
  _names=$(yq -r '.secrets // {} | keys | .[]' "$_conf" 2>/dev/null) || return 2
  while IFS= read -r _n; do
    [[ -z "$_n" ]] && continue
    if ! _auth_secret_check "$_n"; then
      _AUTH_BAD_NAME="$_n"
      return 1
    fi
    _AUTH_CHECKED_NAMES+="${_AUTH_CHECKED_NAMES:+ }${_n}"
  done <<< "$_names"
  return 0
}

# _auth_conf_unreadable_message CONF RC — text for _auth_check_conf_secrets
# returning 2 (unreadable or unparseable config) or 3 (no yq).
_auth_conf_unreadable_message() {
  if [[ "$2" -eq 3 ]]; then
    echo "Cannot read secrets from $1: yq is not installed."
  else
    echo "Cannot read secrets from $1: the file is unreadable or its YAML does not parse."
  fi
}

# cmd_auth [--conf FILE] [PATH] — check every secret the cage config declares.
# Config resolution is `rc up`'s own: PATH (default ".") goes through
# validate_path, then _up_resolve_conf (--conf, else RC_CAGE_CONF, else
# projects/<cage>.yaml). Onboarding: with none of those set and no project
# config yet, the shipped template's secrets are checked, and one line says so.
cmd_auth() {
  local _path="" _UP_CONF_FLAG=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --conf) [[ $# -ge 2 ]] || { echo "Error: --conf requires a path" >&2; exit 1; }; _UP_CONF_FLAG="$2"; shift 2 ;;
      -*)
        [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "rc auth: unknown flag '$1'" "UNKNOWN_FLAG"
        echo "Error: rc auth: unknown flag '$1'. Usage: rc auth [--conf FILE] [PATH]" >&2
        exit 2 ;;
      *) _path="$1"; shift ;;
    esac
  done
  [[ -n "$_path" ]] || _path="."
  validate_path "$_path"
  _path="$VALIDATED_PATH"

  local _conf _cname _rc=0 _template=false
  _cname=$(container_name "$_path")
  if [[ -z "$_UP_CONF_FLAG" && -z "${RC_CAGE_CONF:-}" && ! -e "${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/projects/${_cname}.yaml" ]]; then
    _conf="${SCRIPT_DIR}/share/rip-cage/cage.yaml.template"
    _template=true
    [[ "$OUTPUT_FORMAT" == "json" ]] || echo "no project config yet; checking the shipped template's secrets"
  elif ! _conf=$(_up_resolve_conf "$_path" "$_cname"); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "No readable cage config for $_path" "CAGE_CONFIG_MISSING"
    exit 1
  fi
  _auth_check_conf_secrets "$_conf" || _rc=$?
  if [[ $_rc -eq 0 ]]; then
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      jq -nc --arg conf "$_conf" --arg names "$_AUTH_CHECKED_NAMES" --argjson tpl "$_template" '{"status": "ok", "config": $conf, "template": $tpl, "secrets": ($names | split(" ") | map(select(. != "")))}'
    elif [[ -z "$_AUTH_CHECKED_NAMES" ]]; then
      echo "OK — ${_conf} declares no secrets"
    else
      echo "OK — ${_AUTH_CHECKED_NAMES} (0600 files or exported)"
    fi
    return 0
  fi
  local _msg
  if [[ $_rc -ge 2 ]]; then
    _msg=$(_auth_conf_unreadable_message "$_conf" "$_rc")
  else
    _msg=$(_auth_secret_fail_message "$_AUTH_BAD_NAME" "$_AUTH_SECRET_REASON")
  fi
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    json_error "$_msg" "AUTH_SECRET_INVALID"
  else
    echo "Error: secret check failed for ${_conf}." >&2
    echo "$_msg" >&2
    exit 1
  fi
}

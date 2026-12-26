#!/usr/bin/env bash
# tests/_protected-paths-lib.sh -- run a config through the protected-paths
# check the way rc up does. Source it after cli/lib/protected_paths.sh, with T
# set to the suite's temp dir.
#
# run CONF_FILE -> _out (stdout of the enforce call), _err (stderr), _rc.

# shellcheck disable=SC2034  # _out, _err and _rc are read by the sourcing suite
run() {  # as rc up: parse the rows once (a parse refusal stops there), then enforce
  local _r
  _out=""; _r=$(_protected_paths_conf_bind_mounts "$1" 2>"$T/err"); _rc=$?
  if [[ $_rc -eq 0 ]]; then _out=$(_protected_paths_enforce "$1" "$_r" "" 2>"$T/err"); _rc=$?; fi
  _err=$(cat "$T/err")
}

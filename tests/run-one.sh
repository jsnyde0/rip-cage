#!/usr/bin/env bash
# tests/run-one.sh — hermetic single-test-file wrapper (rip-cage-w3lq).
#
# Bare per-file test runs (`bash tests/test-foo.sh`) are non-hermetic: only
# the full-suite driver (tests/run-host.sh) builds the config sandbox that
# points XDG_CONFIG_HOME at a scratch dir, so a test run bare reads the
# developer's real ~/.config/rip-cage/ (rc build's containment check and the
# protected-paths resolver both read it). This wrapper builds the SAME
# sandbox tests/run-host.sh does (via the shared tests/_host-sandbox-lib.sh)
# around exactly ONE test file, so a single-file red/green cycle is as
# trustworthy as a full-suite run.
#
# Usage:
#   bash tests/run-one.sh <test-file>                 # sandboxed run (no scratch-cage detect)
#   bash tests/run-one.sh --sweep <test-file>          # + leaked-scratch-cage detect-and-warn (read-only, slower)
#   RC_E2E=1 bash tests/run-one.sh <test-file>          # pass through to the test
#   RC_TEST_CONTAINER=name RC_IMAGE=tag bash tests/run-one.sh <test-file>  # pass through
#
# Env vars forwarded to the test file unchanged (this wrapper does not set,
# clear, or interpret them itself): RC_E2E, RC_TEST_CONTAINER, RC_IMAGE.
#
# Exit code: propagates the wrapped test file's exit code verbatim.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

RO_SWEEP=false
RO_TEST_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sweep)
      RO_SWEEP=true
      shift
      ;;
    -h|--help)
      echo "Usage: bash tests/run-one.sh [--sweep] <test-file>" >&2
      exit 0
      ;;
    *)
      if [[ -n "$RO_TEST_FILE" ]]; then
        echo "ERROR: run-one.sh wraps exactly ONE test file; got a second argument: $1" >&2
        exit 2
      fi
      RO_TEST_FILE="$1"
      shift
      ;;
  esac
done

if [[ -z "$RO_TEST_FILE" ]]; then
  echo "ERROR: run-one.sh requires a test-file argument" >&2
  echo "Usage: bash tests/run-one.sh [--sweep] <test-file>" >&2
  exit 2
fi

if [[ ! -f "$RO_TEST_FILE" ]]; then
  echo "ERROR: test file not found: $RO_TEST_FILE" >&2
  exit 2
fi

# rip-cage-1as6.16: the suite driver is not a test file. Wrapped here it would run a
# whole suite inside this wrapper's sandbox; run it directly so it takes the host lock.
if [[ "$(basename "$RO_TEST_FILE")" == "run-host.sh" ]]; then
  echo "ERROR: run-one.sh wraps one test file, not the suite driver; run: bash tests/run-host.sh [flags]" >&2
  exit 2
fi

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
_host_sandbox_setup

# --sweep names leftover scratch cages before and after the run, read-only, with
# the suite runner's own function. Off by default: it asks msb about every
# sandbox, which most single-file runs do not need.
if [[ "$RO_SWEEP" == "true" ]]; then
  # shellcheck source=tests/_scratch-cage-lib.sh
  source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
fi

# shellcheck disable=SC2329  # invoked indirectly via trap
_run_one_cleanup() {
  _host_sandbox_cleanup
  if [[ "$RO_SWEEP" == "true" ]]; then
    _warn_leftover_scratch_cages
  fi
}
trap '_run_one_cleanup' EXIT INT TERM

if [[ "$RO_SWEEP" == "true" ]]; then
  _warn_leftover_scratch_cages
fi

# Exec-and-propagate: run the ONE test file under the sandbox, with RC_E2E /
# RC_TEST_CONTAINER / RC_IMAGE passed through from this process's own
# environment (whatever the caller set/left unset — not touched here).
bash "$RO_TEST_FILE"
exit $?

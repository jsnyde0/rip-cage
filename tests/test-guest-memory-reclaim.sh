#!/usr/bin/env bash
# test-guest-memory-reclaim.sh — rc up hands init's leftover page cache back to
# the host (rip-cage-ky99).
#
# WHY: a cage's host cost is every guest page it ever touched. Init runs
# `claude --version` and `pi --version`, which pull ~160 MB of binaries into the
# guest page cache, and nothing reads them again until an agent starts. msb's
# balloon reports free guest pages back to the host, so dropping that clean cache
# after init cut an idle cage from ~545 MB to ~320 MB host RSS (measured on the
# bead). The reclaim is an optimisation: it must never fail the launch.
#
# Host-only: sources rc and stubs _msb_exec, so no cage or msb is needed.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"

FAILURES=0
pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2 -- $3"; FAILURES=$((FAILURES + 1)); }

W=$(mktemp -d "${TMPDIR:-/tmp}/rc-reclaim-XXXXXX")
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

# run_case INIT_RC RECLAIM_RC — print the recorded exec log, then _UP_INIT_OK.
run_case() {
  bash -c '
    source "$1" >/dev/null 2>&1
    OUTPUT_FORMAT=json
    INIT_RC=$2 RECLAIM_RC=$3 EXEC_LOG=$4
    _up_apply_guest_file_covers() { return 0; }
    _msb_exec() {
      echo "EXEC $*" >>"$EXEC_LOG"
      case "$*" in
        *init-rip-cage.sh*) return "$INIT_RC" ;;
        *drop_caches*)      return "$RECLAIM_RC" ;;
      esac
      return 0
    }
    _up_init_container cage-x
    cat "$EXEC_LOG"
    echo "INIT_OK=$_UP_INIT_OK"
  ' _ "$RC" "$1" "$2" "$(mktemp "$W/exec-XXXXXX")" 2>&1
}

out=$(run_case 0 0)
init_line=$(grep -n "init-rip-cage.sh" <<<"$out" | head -1 | cut -d: -f1)
drop_line=$(grep -n "drop_caches" <<<"$out" | head -1 | cut -d: -f1)
if [[ -n "$init_line" && -n "$drop_line" && "$drop_line" -gt "$init_line" ]]; then
  pass M1 "the cache drop runs after init"
else fail M1 "no cache drop after init" "$out"; fi

if grep "drop_caches" <<<"$out" | grep -q -- "cage-x -u root --"; then
  pass M2 "the cache drop runs as guest root in the named cage"
else fail M2 "cache drop not run as root in cage-x" "$out"; fi

if grep "drop_caches" <<<"$out" | grep -q "sync" && grep "drop_caches" <<<"$out" | grep -q "compact_memory"; then
  pass M3 "dirty pages are synced first, then memory is compacted for page reporting"
else fail M3 "sync or compact_memory missing" "$out"; fi

if grep -q "INIT_OK=true" <<<"$out"; then
  pass M4 "a clean init still reports success"
else fail M4 "clean init reported failure" "$out"; fi

out=$(run_case 0 1)
if grep -q "INIT_OK=true" <<<"$out"; then
  pass M5 "a failed cache drop never fails the launch"
else fail M5 "a failed cache drop flipped init to failed" "$out"; fi

out=$(run_case 1 0)
if grep -q "INIT_OK=false" <<<"$out" && ! grep -q "drop_caches" <<<"$out"; then
  pass M6 "a failed init skips the cache drop and still reports failure"
else fail M6 "failed init path" "$out"; fi

if [[ "$FAILURES" -eq 0 ]]; then echo "ALL PASS"; exit 0; fi
echo "$FAILURES FAILURE(S)"; exit 1

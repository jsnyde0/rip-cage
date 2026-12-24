#!/usr/bin/env bash
# tests/test-up-protected-hardlinks.sh -- host-tier proof for rip-cage-sk79.17:
# rc up sets fs.protected_hardlinks=1 as guest root, as the FIRST exec of
# _up_init_container (cli/up.sh), and a failure to set it stops the boot before
# any other step. The floor probe's refusal of any other value is driven in
# test-floor-probe-source.sh.
#
# Drives the real _up_init_container, sourced from rc, with msb as a function
# that logs each exec's argv. No docker, no msb.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d /tmp/rc-hardlinks-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

# drive FAIL(0|1) OUTPUT_FORMAT: run the boot steps; with FAIL=1 the sysctl
# exec returns 1. Writes one line per msb exec to $T/calls.log.
drive() {
  : > "$T/calls.log"
  FAIL_SYSCTL="$1" bash -c '
    source "$1" >/dev/null 2>&1
    LOG="$2"
    OUTPUT_FORMAT="$3"
    _UP_GUEST_FILE_COVERS=()
    log() { :; }
    msb() {
      printf "%s\n" "$*" | tr "\n" " " >> "$LOG"; printf "\n" >> "$LOG"
      case "$*" in
        *fs.protected_hardlinks=1*)
          echo "fs.protected_hardlinks = 1"
          [[ "$FAIL_SYSCTL" == 1 ]] && return 1 ;;
      esac
      return 0
    }
    _up_init_container cage
    echo "INIT_OK=$_UP_INIT_OK" >> "$LOG"
  ' _ "${REPO_ROOT}/rc" "$T/calls.log" "$2" >"$T/drive.out" 2>"$T/drive.err"
}

WANT='exec cage -u root -w / -- /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /usr/sbin/sysctl -w fs.protected_hardlinks=1 '

drive 0 text
first=$(head -1 "$T/calls.log")
if [[ "$first" == "$WANT" ]]; then pass "the first exec is the sysctl, as guest root, PATH-proof, absolute"
else fail "first exec: ${first:0:200}"; fi
if [[ $(grep -c . "$T/calls.log") -gt 2 && $(tail -1 "$T/calls.log") == "INIT_OK=true" ]]; then
  pass "the other boot steps follow and init succeeds"
else fail "steps after the sysctl: $(cat "$T/calls.log" | cut -c1-120) ($(cat "$T/drive.err"))"; fi

for fmt in text json; do
  drive 1 "$fmt"
  if [[ $(grep -c . "$T/calls.log") -eq 2 && $(head -1 "$T/calls.log") == "$WANT" \
        && $(tail -1 "$T/calls.log") == "INIT_OK=false" ]]; then
    pass "${fmt}: a failed sysctl sets _UP_INIT_OK=false before any other step"
  else fail "${fmt}: after a failed sysctl: $(cut -c1-120 "$T/calls.log" | tr '\n' '|')"; fi
  if grep -q 'fs.protected_hardlinks' "$T/drive.err"; then pass "${fmt}: the failure is named on stderr"
  else fail "${fmt}: the failure is not named: $(cat "$T/drive.err")"; fi
  if [[ ! -s "$T/drive.out" ]]; then pass "${fmt}: sysctl's own stdout is not passed through"
  else fail "${fmt}: stdout: $(cat "$T/drive.out")"; fi
done

if [ "$FAILURES" -eq 0 ]; then echo "=== all protected-hardlinks boot cases PASS ==="; exit 0; fi
echo "=== ${FAILURES} protected-hardlinks boot case(s) FAILED ==="; exit 1

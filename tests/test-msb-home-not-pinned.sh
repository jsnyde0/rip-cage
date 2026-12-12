#!/usr/bin/env bash
# rip-cage-uljh: no test may pin MSB_HOME to a .microsandbox home
# unconditionally. A live test that fakes HOME still needs a short msb home
# (the AF_UNIX relay socket path limit, see test-claude-json-seed-synthesis.sh)
# and falls back to the real one -- but it must take the caller's MSB_HOME
# first, so a side-by-side run with an isolated MSB_HOME and a different msb
# on PATH never drives (and migrates) the host's real store. Incident
# 2026-12-10 (rip-cage-i66t): a 0.8.4 suite run migrated the host's 0.7.8
# catalog because thirteen tests pinned ${REAL_HOME}/.microsandbox.
#
# The allowed shape:  MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
# (the same for any *MSB_HOME variable, e.g. REAL_MSB_HOME).
#
# Host-only, hermetic: greps tests/ and two scratch fixtures, touches no msb.
#
#   G1  the scan flags an unconditional pin in a fixture (the guard can fail)
#   G2  the scan passes the ${MSB_HOME:-...} fallback and comment lines
#   G3  no file under tests/ carries an unconditional pin

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$(basename "${BASH_SOURCE[0]}")"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1${2:+ -- $2}"; FAILURES=$((FAILURES + 1)); }

# _scan DIR -- print file:line of every non-comment line under DIR that assigns
# a *MSB_HOME variable a .microsandbox path without the ${MSB_HOME:-...} guard.
_scan() {
  grep -rnE --include='*.sh' '[A-Za-z_]*MSB_HOME=[^[:space:]]*\.microsandbox' "$1" 2>/dev/null \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' \
    | grep -vF 'MSB_HOME:-' \
    | grep -v "/${SELF}:" || true
}

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/rc-msbhome-XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT
mkdir -p "${WORKDIR}/bad" "${WORKDIR}/good"
# The fixture text is assembled at runtime so this file's own source never
# carries a pin for G3 to find.
_v='MSB_HOME'
# shellcheck disable=SC2016 # the ${...} are fixture text, written literally
printf 'export %s="${REAL_HOME}/.microsandbox"\nREAL_%s="${HOME}/.microsandbox"\n' "$_v" "$_v" \
  > "${WORKDIR}/bad/test-x.sh"
# shellcheck disable=SC2016 # the ${...} are fixture text, written literally
printf 'export %s="${%s:-${REAL_HOME}/.microsandbox}"\nREAL_%s="${%s:-${HOME}/.microsandbox}"\n# %s="${HOME}/.microsandbox" (old pin)\n' \
  "$_v" "$_v" "$_v" "$_v" "$_v" > "${WORKDIR}/good/test-x.sh"

# G1
_bad="$(_scan "${WORKDIR}/bad")"
if [[ "$(printf '%s\n' "$_bad" | grep -c .)" -eq 2 ]]; then
  pass "G1: the scan flags both unconditional pins in the fixture"
else
  fail "G1: the scan missed an unconditional pin" "got: ${_bad:-nothing}"
fi

# G2
_good="$(_scan "${WORKDIR}/good")"
if [[ -z "$_good" ]]; then
  pass "G2: the scan passes the \${MSB_HOME:-...} fallback and comment lines"
else
  fail "G2: the scan flagged an allowed line" "got: ${_good}"
fi

# G3
_hits="$(_scan "$SCRIPT_DIR")"
if [[ -z "$_hits" ]]; then
  pass "G3: no test under tests/ pins MSB_HOME to .microsandbox unconditionally"
else
  fail "G3: unconditional MSB_HOME pin(s) -- use \"\${MSB_HOME:-<real home>/.microsandbox}\"" "$(printf '\n  %s' "$_hits")"
fi

if [[ "$FAILURES" -gt 0 ]]; then
  echo "=== ${SELF}: ${FAILURES} failure(s) ==="
  exit 1
fi
echo "=== ${SELF}: all checks passed ==="

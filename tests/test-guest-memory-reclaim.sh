#!/usr/bin/env bash
# test-guest-memory-reclaim.sh — init hands its own leftover page cache back to
# the host, from an image file the operator can remove (rip-cage-ky99).
#
# WHY: a cage's host cost is every guest page it holds. Init runs
# `claude --version` and `pi --version`, which pull ~160 MB of binaries into the
# guest page cache, and nothing reads them again until an agent starts. msb's
# balloon reports free guest pages back to the host, so dropping that clean
# cache after init cut an idle cage from ~540 MB to ~240-275 MB host RSS
# (measured on the bead). It is a default, not floor (ADR-005 D12): the step is
# its own image file, /usr/local/lib/rip-cage/drop-init-cache, that init runs
# last only if present — an operator's `RUN rm` drops it with no rc edit. Root
# comes from two exact-argv sysctl sudo lines (ADR-002 D12's shape). It must
# never fail init.
#
# Host-only: static checks on the image sources plus the script run against
# stub sudo/sync on PATH.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
DOCKERFILE="${REPO_ROOT}/cage/Dockerfile"
INIT="${REPO_ROOT}/cage/init/init-rip-cage.sh"
STEP_SRC="${REPO_ROOT}/cage/init/drop-init-cache"
STEP_DST=/usr/local/lib/rip-cage/drop-init-cache
DROP='/usr/sbin/sysctl -w vm.drop_caches=3'
COMPACT='/usr/sbin/sysctl -w vm.compact_memory=1'

FAILURES=0
pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2"; FAILURES=$((FAILURES + 1)); }

W=$(mktemp -d "${TMPDIR:-/tmp}/rc-reclaim-XXXXXX")
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

# --- R1: the step is its own image file, installed where init looks ---
if [[ ! -f "$STEP_SRC" ]]; then
  fail R1 "${STEP_SRC} missing — the step must be its own image file"
elif ! grep -qE "^COPY( --chmod=0755)? cage/init/drop-init-cache ${STEP_DST}\$" "$DOCKERFILE"; then
  fail R1 "Dockerfile does not COPY cage/init/drop-init-cache to ${STEP_DST} (0755)"
else
  pass R1 "step ships as ${STEP_DST}"
fi

# --- R2: init runs it last, only if present ---
# The call must come after the daemons start (their page cache counts too) and
# be guarded by -x, so an image that removed the file boots silently.
_call_line=$(grep -nF "$STEP_DST" "$INIT" | grep -v '^[0-9]*:[[:space:]]*#' | head -1 | cut -d: -f1)
# shellcheck disable=SC2016  # literal $ — matching the source text of init, not expanding it
_daemons_line=$(grep -n '_rc_start_daemons "\$_rc_boot_descriptor"' "$INIT" | head -1 | cut -d: -f1)
_done_line=$(grep -n 'Initialization complete' "$INIT" | tail -1 | cut -d: -f1)
if [[ -z "$_call_line" ]]; then
  fail R2 "init-rip-cage.sh never calls ${STEP_DST}"
elif ! grep -qE "\[ -x ${STEP_DST} \]|\[\[ -x ${STEP_DST} \]\]" "$INIT"; then
  fail R2 "init calls the step without an -x presence guard — removing the file would break boot"
elif [[ -z "$_daemons_line" || -z "$_done_line" ]] || (( _call_line < _daemons_line || _call_line > _done_line )); then
  fail R2 "the call (line ${_call_line}) is not between the daemon start (${_daemons_line}) and 'Initialization complete' (${_done_line})"
else
  pass R2 "init runs the step last (line ${_call_line}), guarded by -x"
fi

# --- R3: root comes only from two exact-argv sysctl sudo lines ---
SUDOERS_LINE=$(grep 'sudoers.d/agent' "$DOCKERFILE")
GRANT=$(echo "$SUDOERS_LINE" \
  | sed -n 's/.*NOPASSWD:[[:space:]]*\(.*\)" > \/etc\/sudoers.d\/agent.*/\1/p' \
  | tr ',' '\n' | sed 's/\\//g; s/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$')
if ! echo "$GRANT" | grep -qxF "$DROP" || ! echo "$GRANT" | grep -qxF "$COMPACT"; then
  fail R3 "sudoers lacks the exact '${DROP}' and '${COMPACT}' grants"
elif [[ -f "$STEP_SRC" ]] && { ! grep -qF "sudo -n ${DROP}" "$STEP_SRC" || ! grep -qF "sudo -n ${COMPACT}" "$STEP_SRC"; }; then
  fail R3 "the step does not call the two pinned argvs via sudo -n"
else
  pass R3 "two pinned sysctl grants; the step calls exactly those"
fi

# --- R4/R5: behaviour against stub sudo/sync ---
# run_step SUDO_RC — run the step with stubs logging their argv; prints the log,
# then "exit=<rc>", then stderr.
run_step() {
  local bin="$W/bin" log="$W/log"
  rm -rf "$bin" "$log"; mkdir -p "$bin"; : > "$log"
  printf '#!/bin/sh\necho "sync" >> "%s"\n' "$log" > "$bin/sync"
  printf '#!/bin/sh\necho "sudo $*" >> "%s"\nexit %s\n' "$log" "$1" > "$bin/sudo"
  chmod +x "$bin/sync" "$bin/sudo"
  local err rc
  err=$(PATH="$bin:$PATH" sh "$STEP_SRC" 2>&1 >/dev/null) && rc=0 || rc=$?
  cat "$log"; echo "exit=$rc"; printf '%s\n' "$err"
}
if [[ ! -f "$STEP_SRC" ]]; then
  fail R4 "step missing — cannot run"
  fail R5 "step missing — cannot run"
else
  _ok=$(run_step 0)
  _want=$(printf 'sync\nsudo -n %s\nsudo -n %s\nexit=0' "$DROP" "$COMPACT")
  if [[ "$(echo "$_ok" | head -4)" == "$_want" ]]; then
    pass R4 "sync, then drop, then compact; exit 0"
  else
    fail R4 "unexpected order/exit: $(echo "$_ok" | tr '\n' '|')"
  fi
  _bad=$(run_step 1)
  if echo "$_bad" | grep -qx 'exit=0' && echo "$_bad" | grep -q 'WARN' && [[ $(echo "$_bad" | grep -c 'WARN') -eq 1 ]]; then
    pass R5 "a refused sudo is one WARN line, exit 0 — never fails init"
  else
    fail R5 "a refused sudo must exit 0 with one WARN line: $(echo "$_bad" | tr '\n' '|')"
  fi
fi

# --- R6: rc itself carries no guest-root cache step ---
_rc_hits=$(grep -rnE 'drop_caches|compact_memory' "${REPO_ROOT}/rc" "${REPO_ROOT}/cli" 2>/dev/null || true)
if [[ -n "$_rc_hits" ]]; then
  fail R6 "rc still drops guest caches itself: $(echo "$_rc_hits" | head -2 | tr '\n' '|')"
else
  pass R6 "rc carries no guest-root cache step"
fi

echo ""
if [[ "$FAILURES" -gt 0 ]]; then
  echo "FAILURES: $FAILURES"
  exit 1
fi
echo "ALL PASS"

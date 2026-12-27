#!/usr/bin/env bash
set -uo pipefail

# tests/test-msb-crashed-state.sh -- host-tier proof for rip-cage-4ev0: msb's
# "Crashed" sandbox status reads as the stopped state ("exited"), so rc up
# resumes it and rc up --replace recreates it like any stopped cage, instead of
# refusing it with CONTAINER_STATE_UNSUPPORTED. A status rc has never seen
# still reads "unknown" and is still refused. Runs the REAL rc behind the fake
# runtime (tests/_fake-runtime-lib.sh); no cage, no docker daemon, no msb.
#
#   C1  _msb_sandbox_state: Running->running, Stopped->exited, Crashed->exited,
#       Paused->unknown, absent->"" with non-zero return
#   C2  rc up --replace --dry-run (human and --output json) over a Crashed cage
#       plans the recreate, no CONTAINER_STATE_UNSUPPORTED, no msb stop/remove/create
#   C3  plain rc up --dry-run over a Crashed cage plans a resume, no refusal
#   C4  rc up --replace --dry-run over a Paused cage is still refused as
#       CONTAINER_STATE_UNSUPPORTED (the unknown fallback stays live)
#   C5  (rip-cage-6s5a) _msb_sandbox_state returns 1 only when `msb list` answers
#       and omits the name; a failed inspect with no such witness returns 2
#   C6  rc up on an existing cage whose state cannot be read stops with
#       CONTAINER_STATE_UNREADABLE and makes no mutating msb call; an absent
#       cage still plans a create
#   C7  whichever inspect of a real rc up is the first to fail, a cage that
#       exists is never created over or removed
#   C8  (rip-cage-6cfa) whichever single inspect fails while a recreate is due
#       (changed config, or --replace), a create always carries the cage's
#       stored multiplexer; an attach never calls an unread one "none"
#   C9  (rip-cage-1u2c) two readers C8 cannot tell apart from a later read: the
#       stored-multiplexer check refuses an unread label, and an attach handed
#       '' says the multiplexer could not be read and execs nothing

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

T=$(mktemp -d /tmp/rc-crashed-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
LOG="${T}/calls.log"
: > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
trap 'rm -rf "$T" "$FAKE_BIN"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
export PATH="${FAKE_BIN}:${PATH}"
# rip-cage-n7kw.16.3: the stock image's descriptor, so rc knows its state dirs
# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="$T/default-boot.json"
rc_default_descriptor "$FAKE_DOCKER_BOOT_DESCRIPTOR_FILE" || exit 1
export FAKE_DOCKER_BOOT_DESCRIPTOR_FILE
unset RC_STATE_DIR RC_CAGE_CONF FAKE_MSB_INSPECT_FILE FAKE_MSB_IMAGE_LIST_FILE

PROJ="$T/ws"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$PROJ" "$T/cwd"
C="$T/cage.yaml"
{
  printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$PROJ"
  _k=$(printf '%s' "$PROJ" | tr -c 'A-Za-z0-9' '-')
  printf '  - "%s/.claude/projects/%s:/home/agent/.claude/projects/%s"\n  - "%s/.claude/sessions/t:/home/agent/.claude/sessions"\n' "$HOME" "$_k" "$_k" "$HOME"
  printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
} > "$C"

sha_of() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }
DIGEST="sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
printf '[{"reference":"rip-cage:latest","digest":"%s"}]\n' "$DIGEST" > "$T/images.json"
mk_inspect() { # STATUS -> $T/inspect.json, an rc-made cage for $PROJ on the current config
  jq -n --arg st "$1" --arg dg "$DIGEST" --arg path "$PROJ" --arg sha "$(sha_of "$C")" '
    {status: $st, config: {manifest_digest: $dg, labels: {"rc.source.path": $path, "rc.cage-conf-sha": $sha, "rc.session.multiplexer": "none", "rc.host-tools": "absent"}, mounts: []}}' > "$T/inspect.json"
}
export FAKE_MSB_INSPECT_FILE="$T/inspect.json" FAKE_MSB_IMAGE_LIST_FILE="$T/images.json"

OUT=''; EX=0
run_up() { # ARGS... -> OUT, EX; the call log holds this run only
  : > "$LOG"
  rm -f "${T}/inspect.json.removed"
  OUT=$(cd "$T/cwd" && "$RC" "$@" 2>&1)
  EX=$?
}
mutating_calls() { grep -E '^msb (stop|remove|create|start)' "$LOG"; }

# ============================================================================
echo "=== C1: _msb_sandbox_state maps msb statuses ==="
# shellcheck source=cli/lib/msb_runtime.sh
source "${REPO_ROOT}/cli/lib/msb_runtime.sh"
for _pair in Running:running Stopped:exited Crashed:exited Paused:unknown; do
  mk_inspect "${_pair%%:*}"
  _got=$(_msb_sandbox_state any-name); _rc=$?
  if [[ "$_rc" -eq 0 && "$_got" == "${_pair#*:}" ]]; then pass "C1 ${_pair%%:*} -> ${_pair#*:}"; else fail "C1 ${_pair%%:*}: got '${_got}' rc=${_rc}, want '${_pair#*:}'"; fi
done
: > "$T/inspect.json.removed"
_got=$(_msb_sandbox_state any-name); _rc=$?
if [[ "$_rc" -ne 0 && -z "$_got" ]]; then pass "C1 absent -> '' non-zero"; else fail "C1 absent: got '${_got}' rc=${_rc}"; fi
rm -f "$T/inspect.json.removed"

# ============================================================================
echo "=== C2: rc up --replace --dry-run over a Crashed cage plans the recreate ==="
mk_inspect Crashed
run_up up --replace --dry-run --conf "$C" "$PROJ"
if [[ "$EX" -eq 0 && "$OUT" == *"Would graceful-stop and recreate stopped cage"* && "$OUT" != *"unrecognized state"* ]] && ! mutating_calls >/dev/null; then
  pass "C2a human: plans recreate, no refusal, no msb stop/remove/create/start"
else fail "C2a (ex=${EX}): ${OUT} | calls: $(mutating_calls | tr '\n' ';')"; fi
run_up --output json up --replace --dry-run --conf "$C" "$PROJ"
if [[ "$EX" -eq 0 && "$OUT" != *"CONTAINER_STATE_UNSUPPORTED"* ]] && ! mutating_calls >/dev/null; then
  pass "C2b --output json: no CONTAINER_STATE_UNSUPPORTED, exit 0"
else fail "C2b (ex=${EX}): ${OUT}"; fi

# ============================================================================
echo "=== C3: plain rc up --dry-run over a Crashed cage plans a resume ==="
mk_inspect Crashed
run_up up --dry-run --conf "$C" "$PROJ"
if [[ "$EX" -eq 0 && "$OUT" != *"unrecognized state"* ]] && ! mutating_calls >/dev/null; then
  pass "C3 plain dry-run: no refusal, no mutating msb call"
else fail "C3 (ex=${EX}): ${OUT}"; fi

# ============================================================================
echo "=== C4: an unseen status (Paused) is still refused ==="
mk_inspect Paused
run_up --output json up --replace --dry-run --conf "$C" "$PROJ"
if [[ "$EX" -ne 0 && "$OUT" == *"CONTAINER_STATE_UNSUPPORTED"* && "$OUT" == *"state=unknown"* ]] && ! mutating_calls >/dev/null; then
  pass "C4 Paused: CONTAINER_STATE_UNSUPPORTED state=unknown, cage untouched"
else fail "C4 (ex=${EX}): ${OUT}"; fi

# ============================================================================
# An msb in front of the fake: `inspect` fails from call number INSPECT_FAIL_FROM
# on, or only that one call with INSPECT_FAIL_ONCE=1 (counted in $T/inspects), `list` prints MSB_LIST_OUT or fails on FAIL.
WRAP="$T/wrap"; mkdir -p "$WRAP"
cat > "$WRAP/msb" <<WRAPPER
#!/usr/bin/env bash
if [[ "\${1:-}" == inspect ]]; then
  echo x >> "$T/inspects"
  n=\$(wc -l < "$T/inspects"); from="\${INSPECT_FAIL_FROM:-999999}"
  if [[ "\$n" -eq "\$from" || ( "\$n" -gt "\$from" && -z "\${INSPECT_FAIL_ONCE:-}" ) ]]; then echo "error: database is locked" >&2; exit 1; fi
fi
if [[ "\${1:-}" == list ]]; then
  [[ "\${MSB_LIST_OUT:-FAIL}" == FAIL ]] && exit 1
  [[ -e "$T/inspect.json.removed" ]] && { echo '[]'; exit 0; }
  printf '%s\n' "\${MSB_LIST_OUT}"; exit 0
fi
exec "$FAKE_BIN/msb" "\$@"
WRAPPER
chmod +x "$WRAP/msb"
export PATH="${WRAP}:${PATH}"
# shellcheck source=cli/lib/container.sh
CNAME=$(source "${REPO_ROOT}/cli/lib/container.sh"; container_name "$PROJ")
[[ -n "$CNAME" ]] || fail "setup: no cage name for $PROJ"
LISTED="[{\"name\":\"${CNAME}\",\"status\":\"Running\"}]"

echo "=== C5: a failed inspect is absent only when msb list says so ==="
c5() { # LABEL WANT_RC LIST_OUT
  rm -f "$T/inspects"
  _got=$(INSPECT_FAIL_FROM=1 MSB_LIST_OUT="$3" _msb_sandbox_state "$CNAME"); _rc=$?
  if [[ "$_rc" -eq "$2" && -z "$_got" ]]; then pass "C5 $1 -> $2"; else fail "C5 $1: got '${_got}' rc=${_rc}, want $2"; fi
}
c5 "list omits it" 1 '[{"name":"other"}]'
c5 "list is empty" 1 '[]'
c5 "list names it" 2 "$LISTED"
c5 "list fails" 2 FAIL
c5 "list is not JSON" 2 'oops'
# inspect answered, so the cage exists, even though its document has no status
printf '{"config":{"labels":{}}}\n' > "$T/nostatus.json"
_got=$(FAKE_MSB_INSPECT_FILE="$T/nostatus.json" MSB_LIST_OUT='[]' _msb_sandbox_state "$CNAME"); _rc=$?
if [[ "$_rc" -eq 2 && -z "$_got" ]]; then pass "C5 inspect answers without a status -> 2"; else fail "C5 inspect answers without a status: got '${_got}' rc=${_rc}, want 2"; fi

echo "=== C6: rc up stops when the state of a cage cannot be read ==="
mk_inspect Running
for _l in "$LISTED" FAIL; do
  rm -f "$T/inspects"
  INSPECT_FAIL_FROM=1 MSB_LIST_OUT="$_l" run_up up --conf "$C" "$PROJ"
  if [[ "$EX" -ne 0 && "$OUT" == *"could not read the state of cage ${CNAME}"*"rc up ${PROJ}"* ]] && ! mutating_calls >/dev/null; then
    pass "C6 human (list: ${_l:0:4}): refused, says to run rc up again, no mutating msb call"
  else fail "C6 human (list: ${_l:0:4}, ex=${EX}): ${OUT} | calls: $(mutating_calls | tr '\n' ';')"; fi
done
rm -f "$T/inspects"
INSPECT_FAIL_FROM=1 MSB_LIST_OUT="$LISTED" run_up --output json up --conf "$C" "$PROJ"
if [[ "$EX" -ne 0 && "$OUT" == *'"code":"CONTAINER_STATE_UNREADABLE"'* ]] && ! mutating_calls >/dev/null; then
  pass "C6 --output json: CONTAINER_STATE_UNREADABLE"
else fail "C6 json (ex=${EX}): ${OUT}"; fi
rm -f "$T/inspects"
INSPECT_FAIL_FROM=1 MSB_LIST_OUT='[]' run_up up --dry-run --conf "$C" "$PROJ"
if [[ "$EX" -eq 0 && "$OUT" == *"Would create"* ]]; then pass "C6 control: an absent cage still plans a create"; else fail "C6 control (ex=${EX}): ${OUT}"; fi

echo "=== C7: no inspect failure point leads to a create or remove ==="
for _st in Running Stopped; do
  mk_inspect "$_st"
  rm -f "$T/inspects"
  MSB_LIST_OUT="$LISTED" run_up up --conf "$C" "$PROJ"
  _total=$(wc -l < "$T/inspects")
  if [[ "$_total" -lt 2 ]]; then fail "C7 ${_st}: expected several inspect calls, saw ${_total}: ${OUT}"; continue; fi
  for _once in "" 1; do
    _bad=""
    _n=1
    while [[ "$_n" -le "$_total" ]]; do
      rm -f "$T/inspects"
      INSPECT_FAIL_ONCE="$_once" INSPECT_FAIL_FROM="$_n" MSB_LIST_OUT="$LISTED" run_up up --conf "$C" "$PROJ"
      if grep -qE '^msb (create|remove)' "$LOG"; then _bad="${_bad} ${_n}"; fi
      _n=$((_n + 1))
    done
    _how="every inspect from"; [[ -n "$_once" ]] && _how="only inspect"
    if [[ -z "$_bad" ]]; then pass "C7 ${_st}, ${_how} N fails: ${_total} points, never created over or removed"; else fail "C7 ${_st}, ${_how} N fails: created or removed at N =${_bad} (of ${_total})"; fi
  done
done

echo "=== C8: a failed inspect never loses the stored multiplexer ==="
# Two names, so the image has no default that could stand in for a lost one.
jq '.multiplexers = [{"name":"fakemux","start":"true","attach":"true"},{"name":"othermux","start":"true","attach":"true"}]' "$FAKE_DOCKER_BOOT_DESCRIPTOR_FILE" > "$T/mux-boot.json" || fail "C8 setup: descriptor"
export FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="$T/mux-boot.json" FAKE_MSB_BOOT_DESCRIPTOR_FILE="$T/mux-boot.json"
c8() { # LABEL STATUS CONF_SHA WANT_CREATES [UP_FLAG]
  local _n _total _bad="" _creates
  mk_inspect "$2"
  jq --arg s "$3" '.config.labels["rc.session.multiplexer"]="fakemux" | .config.labels["rc.cage-conf-sha"]=$s' "$T/inspect.json" > "$T/mux-inspect.json"
  mv "$T/mux-inspect.json" "$T/inspect.json"
  rm -f "$T/inspects"
  MSB_LIST_OUT="$LISTED" run_up up ${5:+"$5"} --conf "$C" "$PROJ"
  _total=$(grep -c . "$T/inspects")
  _creates=$(grep -c '^msb create .*rc.session.multiplexer=fakemux' "$LOG")
  if [[ "$EX" -ne 0 || "$_creates" -ne "$4" || "$_total" -lt 3 ]]; then
    fail "C8 $1 control: ex=${EX} creates=${_creates} inspects=${_total}: ${OUT}"; return
  fi
  for (( _n = 1; _n <= _total; _n++ )); do
    rm -f "$T/inspects"
    INSPECT_FAIL_ONCE=1 INSPECT_FAIL_FROM="$_n" MSB_LIST_OUT="$LISTED" run_up up ${5:+"$5"} --conf "$C" "$PROJ"
    if [[ "$OUT" == *"multiplexer=none"* ]] \
        || [[ "$(grep -c '^msb create' "$LOG")" -ne "$(grep -c '^msb create .*rc.session.multiplexer=fakemux' "$LOG")" ]]; then
      _bad="${_bad} ${_n}"
    fi
  done
  if [[ -z "$_bad" ]]; then pass "C8 $1: ${_total} failure points, multiplexer never lost"; else fail "C8 $1: lost at inspect${_bad} (of ${_total})"; fi
}
c8 "converge" Stopped stale-hash 1
c8 "--replace" Running "$(sha_of "$C")" 1 --replace
c8 "attach" Running "$(sha_of "$C")" 0

echo "=== C9: an unread multiplexer is refused by the check and named by the attach ==="
c9() { # CALL... -> OUT, EX; one rc function in a sourced rc, inspects failing from C9_FROM on
  : > "$LOG"
  rm -f "$T/inspects"
  # shellcheck disable=SC2016  # expanded by the inner bash
  OUT=$(cd "$T/cwd" && INSPECT_FAIL_FROM="${C9_FROM:-1}" MSB_LIST_OUT="$LISTED" \
    bash -c 'source "$1" >/dev/null 2>&1; OUTPUT_FORMAT=human; shift; "$@"' _ "$RC" "$@" 2>&1 </dev/null)
  EX=$?
}
mk_inspect Stopped
c9 _up_check_multiplexer_available "$C" stored "$PROJ" "$CNAME"
if [[ "$EX" -eq 1 && "$OUT" == *"could not read the state of cage ${CNAME}"* && "$OUT" != *"already exists"* ]]; then
  pass "C9 stored check: an unread label is refused, and the text does not doubt that the cage exists"
else fail "C9 stored check (ex=${EX}): ${OUT}"; fi
C9_FROM=999999 c9 _up_check_multiplexer_available "$C" stored "$PROJ" "$CNAME"
if [[ "$EX" -eq 0 && -s "$T/inspects" ]]; then pass "C9 stored check control: a readable label passes"; else fail "C9 stored check control (ex=${EX}): ${OUT}"; fi
c9 _up_attach_multiplexer "$CNAME" "" "$PROJ"
if [[ "$EX" -eq 0 && "$OUT" == *"its multiplexer could not be read from msb"*"rc up ${PROJ}"* ]] && ! grep -q '^msb exec' "$LOG"; then
  pass "C9 attach '': says it could not be read, execs nothing"
else fail "C9 attach '' (ex=${EX}): ${OUT} | calls: $(tr '\n' ';' < "$LOG")"; fi

echo
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed"; exit 0; fi
echo "${FAILURES} test(s) failed"; exit 1

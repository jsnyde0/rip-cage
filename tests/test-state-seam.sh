#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && pass || fail is the file idiom; single-quoted stub bodies expand at stub run time
# tests/test-state-seam.sh -- rip-cage-n7kw.16.3: the persistent agent-state
# seam is generic. A made-up tool, faketool, declares its state dir ONLY in
# data (a boot descriptor's tools[].state), and every rc behaviour the claude
# recipe relies on fires for it, with no rc code naming it:
#
#   S1 a config with no row at the declared dir: rc up --dry-run WARNS, naming
#      the tool and the dir, before any msb call (and still exits 0)
#   S2 a row below the declared dir whose host source is absent: no warning,
#      no refusal, and the source is created (pre-create)
#   S3 the same absent source under a descriptor that declares nothing: REFUSED
#      (only declared state is created for the operator), naming rc build
#   S4 live mounts lack the dir: the recreate guard WARNS naming tool and dir,
#      and proceeds (returns 0); _cage_state_host_bound returns 1
#   S5 inspect fails, or the descriptor is unreadable: the guard says it could
#      not check (return 2), never the data-loss line
#   S6 an ancestor bind and a child bind both count as persisted
#   S7 rc-boot-merge refuses a relative or `..` tools[].state entry, accepts an
#      absolute one
#   S9 the image is local but its descriptor unreadable: fail closed, refused
#   S8 the descriptor unreadable at preflight (image not built yet): an absent
#      row is not refused by the dry run, which names it in a Note instead
# Real rc behind the fake runtime (tests/_fake-runtime-lib.sh): no cage, no image.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${RC_UNDER_TEST:-${REPO_ROOT}/rc}"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
T=$(mktemp -d /tmp/rc-stateseam-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P)
LOG="${T}/calls.log"
: > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
trap 'rm -rf "$T" "$FAKE_BIN"' EXIT
export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
export PATH="${FAKE_BIN}:${PATH}"
unset RC_STATE_DIR RC_CAGE_CONF RC_IMAGE
mkdir -p "$HOME" "$T/ws" "$T/conf" "$T/cwd"

FAKE_DIR=/home/agent/.faketool/data
DESC="${T}/boot.json"
printf '{"tools":[{"name":"faketool","state":["%s"]}]}\n' "$FAKE_DIR" > "$DESC"
printf '{"tools":[{"name":"faketool"}]}\n' > "${T}/boot-nostate.json"
export FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="$DESC"

mk_conf() { # FILE [EXTRA_ROW...]
  local _f="$1" _r; shift
  {
    printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$T/ws"
    for _r in "$@"; do printf '  - "%s"\n' "$_r"; done
    printf 'network:\n  policy: none\n  strict: false\n'
  } > "$_f"
}
ERR=''; EX=0
run_up() {
  : > "$LOG"
  local _o _e
  _o=$(mktemp "$T/o.XXXXXX"); _e=$(mktemp "$T/e.XXXXXX")
  (cd "$T/cwd" && "$RC" "$@" >"$_o" 2>"$_e")
  EX=$?
  ERR=$(cat "$_e")
  rm -f "$_o" "$_e"
}
launch_calls() { grep -E '^msb (create|start|load|pull)' "$LOG" || true; }

echo "=== S1: no row at the declared dir -> warned ==="
mk_conf "$T/conf/s1.yaml"
run_up up --dry-run --conf "$T/conf/s1.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" == *"faketool keeps state at ${FAKE_DIR}"* && "$ERR" == *"$T/conf/s1.yaml"* && -z "$(launch_calls)" ]]; then
  pass "S1: warns naming faketool and ${FAKE_DIR}, exit 0, no launch call"
else
  fail "S1: exit=${EX} launch=$(launch_calls) err=${ERR}"
fi

echo "=== S2: a row below the declared dir -> no warning, source created ==="
SRC="${HOME}/.faketool-host/data/proj"
mk_conf "$T/conf/s2.yaml" "${SRC}:${FAKE_DIR}/proj"
run_up up --dry-run --conf "$T/conf/s2.yaml" "$T/ws"
if [[ "$EX" -eq 0 && ! -e "${HOME}/.faketool-host" ]]; then
  pass "S2: the dry run makes no host dir (rip-cage-b8kd.6)"
else
  fail "S2: dry run exit=${EX} src-exists=$([[ -e "${HOME}/.faketool-host" ]] && echo yes || echo no) err=${ERR}"
fi
run_up up --conf "$T/conf/s2.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" != *"keeps state at"* && "$ERR" != *"Error:"* && -d "$SRC" ]]; then
  pass "S2: no warning, no refusal, pre-create made ${SRC}"
else
  fail "S2: exit=${EX} src-exists=$([[ -d $SRC ]] && echo yes || echo no) err=${ERR}"
fi

echo "=== S3: same absent row, descriptor declares nothing -> refused ==="
SRC3="${HOME}/.faketool-host/other"
mk_conf "$T/conf/s3.yaml" "${SRC3}:${FAKE_DIR}"
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="${T}/boot-nostate.json" run_up up --dry-run --conf "$T/conf/s3.yaml" "$T/ws"
if [[ "$EX" -ne 0 && "$ERR" == *"Error:"*"host source does not exist"* && "$ERR" == *"$SRC3"* && "$ERR" == *"rc build"* && ! -e "$SRC3" ]]; then
  pass "S3: refused, names the source and rc build, created nothing"
else
  fail "S3: exit=${EX} src-exists=$([[ -e $SRC3 ]] && echo yes || echo no) err=${ERR}"
fi

# guard CASE: run the recreate guard against a stubbed inspect; MOUNTS is the
# mounts[] JSON body, or FAIL. Sets GOUT (log output) and GRC (predicate rc).
guard() {
  local _mounts="$1" _desc="${2:-$DESC}" _stub="$T/gstub"
  mkdir -p "$_stub"
  if [[ "$_mounts" == FAIL ]]; then
    printf '#!/usr/bin/env bash\nexit 1\n' > "$_stub/msb"
  else
    printf '#!/usr/bin/env bash\n[[ "$1" == inspect ]] && { cat <<'"'"'J'"'"'\n{"config":{"image":{"Oci":{"reference":"x:1"}},"mounts":[%s]}}\nJ\nexit 0; }\nexit 1\n' "$_mounts" > "$_stub/msb"
  fi
  chmod +x "$_stub/msb"
  local _o
  _o=$(PATH="$_stub:$PATH" D="$_desc" bash -c '
    source "$1"
    _up_read_boot_descriptor() { [[ -r "$D" ]] && cat "$D"; }
    OUTPUT_FORMAT=human
    r=0; _cage_state_host_bound c || r=$?
    echo "PRED=$r"
    _up_warn_transcript_loss c; echo "WARNRC=$?"' _ "$RC" 2>&1)
  GOUT="$_o"
  GRC=$(sed -n 's/^PRED=//p' <<<"$_o")
}

echo "=== S4: live mounts lack the dir -> recreate guard warns, proceeds ==="
guard '{"type":"bind","host":"/h/ws","guest":"/workspace"}'
if [[ "$GRC" == 1 && "$GOUT" == *"WARNING:"*"${FAKE_DIR}"*"faketool"*"LOST"* && "$GOUT" == *"WARNRC=0"* ]]; then
  pass "S4: predicate 1; WARNING names ${FAKE_DIR} and faketool; guard returns 0 (warn, never refuse)"
else
  fail "S4: pred=${GRC} out=${GOUT}"
fi

echo "=== S5: could not check -> rc 2, no data-loss line ==="
guard FAIL
_s5a="$GRC|$GOUT"
guard '{"type":"bind","host":"/h/ws","guest":"/workspace"}' "$T/absent.json"
_s5b="$GRC|$GOUT"
if [[ "$_s5a" == 2\|* && "$_s5b" == 2\|* && "$_s5a$_s5b" == *"could not determine"* && "$_s5a$_s5b" != *"LOST"* ]]; then
  pass "S5: inspect failure and unreadable descriptor both return 2 and say 'could not determine'"
else
  fail "S5: a=${_s5a} b=${_s5b}"
fi

echo "=== S6: ancestor and child binds persist the dir ==="
guard '{"type":"bind","host":"/h/ft","guest":"/home/agent/.faketool"}'
_a="$GRC"
guard '{"type":"bind","host":"/h/ft/p","guest":"'"$FAKE_DIR"'/p"}'
_c="$GRC"
guard '{"type":"bind","host":"/h/ft2","guest":"/home/agent/.faketool/data2"}'
_sib="$GRC"
if [[ "$_a" == 0 && "$_c" == 0 && "$_sib" == 1 ]]; then
  pass "S6: ancestor bind 0, child bind 0, sibling-prefix bind 1"
else
  fail "S6: ancestor=${_a} child=${_c} sibling=${_sib}"
fi

echo "=== S7: rc-boot-merge validates tools[].state ==="
_b="$T/merge-base.json"; cp "${REPO_ROOT}/cage/boot/boot.json" "$_b"
_m() { printf '{"tools":[{"name":"faketool","state":%s}]}\n' "$1" > "$T/frag.json"; RC_BOOT_DESCRIPTOR="$_b" sh "${REPO_ROOT}/cage/boot/rc-boot-merge" "$T/frag.json" >/dev/null 2>"$T/merge.err"; echo $?; }
_rel=$(_m '["rel/dir"]'); _dd=$(_m '["/home/agent/../etc"]'); _str=$(_m '"/home/agent/x"')
_ok=$(_m "[\"${FAKE_DIR}\"]")
if [[ "$_rel" != 0 && "$_dd" != 0 && "$_str" != 0 && "$_ok" == 0 ]] \
    && jq -e --arg d "$FAKE_DIR" '.tools[] | select(.name == "faketool") | .state == [$d]' "$_b" >/dev/null; then
  pass "S7: relative, '..' and non-list refused; absolute merged"
else
  fail "S7: rel=${_rel} dotdot=${_dd} str=${_str} ok=${_ok} err=$(cat "$T/merge.err")"
fi

echo "=== S8: descriptor unreadable at preflight -> dry run notes, does not refuse ==="
SRC8="${HOME}/.faketool-host/s8"
mk_conf "$T/conf/s8.yaml" "${SRC8}:${FAKE_DIR}"
# an image not built yet: docker has no such image (msb's fake lists none)
mkdir -p "$T/noimg"
printf '#!/usr/bin/env bash\n[[ "$1" == image && "$2" == inspect ]] && exit 1\nexec %q "$@"\n' "${FAKE_BIN}/docker" > "$T/noimg/docker"
chmod +x "$T/noimg/docker"
PATH="$T/noimg:$PATH" FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="${T}/absent.json" run_up up --dry-run --conf "$T/conf/s8.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" == *"Note:"*"could not be read yet"* && "$ERR" == *"$SRC8"* && "$ERR" != *"Error:"* ]]; then
  pass "S8: exit 0, the Note names the absent source"
else
  fail "S8: exit=${EX} err=${ERR}"
fi
# S9: the image IS local but its descriptor cannot be read: fail closed (refused)
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="${T}/absent.json" run_up up --dry-run --conf "$T/conf/s8.yaml" "$T/ws"
if [[ "$EX" -ne 0 && "$ERR" == *"Error:"*"$SRC8"* && ! -e "$SRC8" ]]; then
  pass "S9: image local, descriptor unreadable: refused, nothing created"
else
  fail "S9: exit=${EX} err=${ERR}"
fi

echo "=== S10: tools but no state key (image predates tools[].state) -> create and recreate warn, name rc build ==="
# rip-cage-n7kw.16.3 review R1: an image built before this change still runs
# the old claude hook, which reads RC_HOST_PROJECT_KEY (rc no longer exports
# it) and so keeps transcripts on the overlay. rc cannot see that, so it says
# it cannot check and names rc build -- on create, on recreate, in doctor.
mk_conf "$T/conf/s10.yaml"
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="${T}/boot-nostate.json" run_up up --dry-run --conf "$T/conf/s10.yaml" "$T/ws"
_s10c="$EX|$ERR"
guard '{"type":"bind","host":"/h/ft","guest":"/home/agent/.faketool"}' "${T}/boot-nostate.json"
if [[ "$_s10c" == 0\|* && "$_s10c" == *"cannot check"*"rc build"* && "$_s10c" == *'"state": []'* \
      && "$GRC" == 3 && "$GOUT" == *"WARNING:"*"cannot check"*"rc build"* && "$GOUT" == *"WARNRC=0"* && "$GOUT" != *"LOST"* ]]; then
  pass "S10: create warns (exit 0) and the recreate guard returns 3, warns naming rc build, proceeds"
else
  fail "S10: create=${_s10c} pred=${GRC} guard=${GOUT}"
fi

echo "=== S11: a tool declaring \"state\": [] or no tools at all -> no such warning ==="
printf '{"tools":[{"name":"faketool","state":[]}]}\n' > "${T}/boot-empty.json"
printf '{"daemons":[]}\n' > "${T}/boot-notools.json"
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="${T}/boot-empty.json" run_up up --dry-run --conf "$T/conf/s10.yaml" "$T/ws"
_s11a="$EX|$ERR"
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="${T}/boot-notools.json" run_up up --dry-run --conf "$T/conf/s10.yaml" "$T/ws"
_s11b="$EX|$ERR"
guard '{"type":"bind","host":"/h/ws","guest":"/workspace"}' "${T}/boot-empty.json"
if [[ "$_s11a" == 0\|* && "$_s11b" == 0\|* && "$_s11a$_s11b" != *"cannot check"* && "$GRC" == 0 ]]; then
  pass "S11: state [] and no tools: no cannot-check warning, guard 0"
else
  fail "S11: empty=${_s11a} notools=${_s11b} pred=${GRC}"
fi

echo "=== S12: malformed descriptor -> could not check (2), never 'declares nothing' ==="
printf '{"tools":[{"name":"faketool","state":["%s"\n' "$FAKE_DIR" > "${T}/boot-bad.json"
guard '{"type":"bind","host":"/h/ws","guest":"/workspace"}' "${T}/boot-bad.json"
_rd=$(bash -c 'source "$1"; _rc_state_decls "$(cat "$2")"; echo "RC=$?"' _ "$RC" "${T}/boot-bad.json" 2>/dev/null)
if [[ "$GRC" == 2 && "$GOUT" == *"could not determine"* && "$_rd" == *"RC=1"* ]]; then
  pass "S12: _rc_state_decls fails on malformed JSON; guard returns 2 'could not determine'"
else
  fail "S12: pred=${GRC} decls=${_rd} guard=${GOUT}"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All checks passed"; exit 0; fi
echo "${FAILURES} check(s) FAILED"; exit 1

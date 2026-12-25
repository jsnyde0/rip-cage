#!/usr/bin/env bash
# tests/test-own-dir.sh -- host-tier proof for rip-cage-sk79.3: folders the boot
# descriptor declares are handed to their users by the host, as guest root,
# before init, and the agent holds no ownership door.
#   O1 own-dir's refusal and no-follow core (tests/own-dir-check.py)
#   O2 rc-boot-merge appends owned_dirs[] and refuses a malformed fragment
#   O3 _up_init_container's order: covers -> cage-env -> agent-env (sk79.5.6) -> floor probe as agent ->
#      own-dir as guest root -> init (shimmed msb, real rc)
#   O4 own-dir's exact argv: /usr/bin/env -i, fixed PATH, -w /, absolute
#      /usr/bin/python3 -I, the host-side text
#   O5 a failing floor probe stops rc up before own-dir; a failing own-dir
#      stops it before init
#   O6 own-dir's refusal, with its recovery hint, reaches stderr in both output
#      modes and init_reason in the JSON; its skip lines and any control bytes
#      stay out of init_reason (rip-cage-5d3q)
#   O7 each other step that stops the boot puts its last refusal line in
#      init_reason: sysctl, covers, cage-env, agent-env, floor probe, init (a
#      hook refusal included), launcher (rip-cage-ud0t)
# The in-cage halves (owners after init, the plant marker, sudo -n -l) are the
# fresh-cage drive in the bead's ship-record and tests/test-safety-stack.sh.
# shellcheck disable=SC2016  # single-quoted literals are deliberate
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OWN_DIR="${REPO_ROOT}/share/rip-cage/guest-own-dir.py"
MERGE="${REPO_ROOT}/cage/boot/rc-boot-merge"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d /tmp/rc-owndir-XXXXXX) || exit 1
trap 'rm -rf "$T"' EXIT

echo "=== O1: own-dir refuses each bad input and keeps the no-follow core ==="
if out=$(python3 -I "${SCRIPT_DIR}/own-dir-check.py" "$OWN_DIR" 2>&1); then
  pass "O1: own-dir-check.py: $out"
else fail "O1: own-dir-check.py: $out"; fi

echo "=== O2: rc-boot-merge composes owned_dirs[] ==="
B="$T/boot.json"; cp "${REPO_ROOT}/cage/boot/boot.json" "$B"
_m() { printf '%s\n' "$1" > "$T/frag.json"; RC_BOOT_DESCRIPTOR="$B" sh "$MERGE" "$T/frag.json" >/dev/null 2>"$T/merge.err"; echo $?; }
_before=$(jq '.owned_dirs // [] | length' "$B")
r1=$(_m '{"owned_dirs":[{"user":"agent","path":"/home/agent/.fake-one"}]}')
r2=$(_m '{"owned_dirs":[{"user":"agent","path":"/home/agent/.fake-two","recursive":true}]}')
if [[ "$r1" == 0 && "$r2" == 0 ]] && jq -e --argjson n "$_before" '
     (.owned_dirs | length) == ($n + 2)
     and (.owned_dirs[-2] == {"user":"agent","path":"/home/agent/.fake-one"})
     and (.owned_dirs[-1].recursive == true)' "$B" >/dev/null; then
  pass "O2: two fragments' owned_dirs are appended in order"
else fail "O2: owned_dirs append (r1=$r1 r2=$r2): $(jq -c '.owned_dirs' "$B")"; fi
for bad in '{"owned_dirs":{"user":"agent","path":"/home/agent/x"}}' \
           '{"owned_dirs":[{"path":"/home/agent/x"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"home/agent/x"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/home/agent/../etc"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/home/agent/x/"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/home/agent/x\ty"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/home/agent"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/srv/x"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/home/agent/x","recursive":"yes"}]}' \
           '{"owned_dirs":[{"user":"agent","path":"/home/agent/x","mode":7}]}' \
           '{"owned_dirs":[{"user":"bad name","path":"/home/agent/x"}]}' \
           '{"owned_dirs":[{"user":"-agent","path":"/home/agent/x"}]}' \
           '{"owned_dirs":[{"user":"agent\n","path":"/home/agent/x"}]}' \
           '{"owned_dirs":[{"user":"","path":"/home/agent/x"}]}'; do
  rm -f "$T/keep.json"; cp "$B" "$T/keep.json"
  rc=$(_m "$bad")
  if [[ "$rc" != 0 ]] && grep -q 'owned_dirs' "$T/merge.err" && cmp -s "$B" "$T/keep.json"; then
    pass "O2: refuses $bad, descriptor untouched"
  else fail "O2: did not refuse $bad (rc=$rc): $(cat "$T/merge.err")"; fi
done

echo "=== O3-O5: rc up's boot order, against a shimmed msb ==="
# Drive the real _up_init_container (cli/up.sh, sourced from rc) with msb as a
# function that logs each exec's argv and fails the step named in FAIL_STEP.
_drive() {
  FAIL_STEP="$1" bash -c '
    source "$1" >/dev/null 2>&1
    LOG="$2"
    OUTPUT_FORMAT=text
    _UP_GUEST_FILE_COVERS=()
    log() { :; }
    msb() {
      printf "%s\n" "$*" | tr "\n" " " >> "$LOG"; printf "\n" >> "$LOG"
      local step=""
      case "$*" in
        *rc-cover*) step=covers ;;
        *rc-cage-env*) step=cage-env ;;
        *guest-agent-env.py*) step=agent-env ;;
        *guest-launch-declared.py*) step=launch ;;
        *floor-probe.sh*) step=probe ;;
        *python3*) step=own-dir ;;
        *init-rip-cage.sh*) step=init ;;
      esac
      [[ -n "$step" && "$step" == "${FAIL_STEP:-}" ]] && return 1
      return 0
    }
    _up_init_container cage
    echo "INIT_OK=$_UP_INIT_OK" >> "$LOG"
  ' _ "${REPO_ROOT}/rc" "$T/calls.log" >/dev/null 2>"$T/drive.err"
}
_steps() {
  local l
  while IFS= read -r l; do
    case "$l" in
      *rc-cover*) echo covers ;;
      *rc-cage-env*) echo cage-env ;;
      *guest-agent-env.py*) echo agent-env ;;
      *guest-launch-declared.py*) echo launch ;;
      *floor-probe.sh*) echo probe ;;
      *python3*) echo own-dir ;;
      *init-rip-cage.sh*) echo init ;;
      INIT_OK=*) echo "$l" ;;
    esac
  done < "$T/calls.log" | tr '\n' ' '
}

: > "$T/calls.log"; _drive ""
got=$(_steps)
if [[ "$got" == "covers cage-env agent-env probe own-dir init launch INIT_OK=true " ]]; then
  pass "O3: covers -> cage-env -> agent-env -> floor probe -> own-dir -> init"
else fail "O3: order was: $got ($(cat "$T/drive.err"))"; fi

probe_line=$(grep -F 'floor-probe.sh' "$T/calls.log" | head -1)
if [[ "$probe_line" == "exec cage -- /bin/bash /usr/local/lib/rip-cage/floor-probe.sh " ]]; then
  pass "O3: the floor probe runs as agent (no -u), by absolute path"
else fail "O3: floor probe argv: $probe_line"; fi

own_line=$(grep -F 'python3' "$T/calls.log" | grep -vF 'guest-agent-env.py' | head -1)
want_prefix='exec cage -u root -w / -- /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /usr/bin/python3 -I -c '
if [[ "$own_line" == "$want_prefix"* ]]; then
  pass "O4: own-dir runs as root under env -i, fixed PATH, cwd /, /usr/bin/python3 -I -c"
else fail "O4: own-dir argv: ${own_line:0:200}"; fi
if [[ "$own_line" == *'DESCRIPTOR = "/etc/rip-cage/boot.json"'* ]]; then
  pass "O4: the -c text is share/rip-cage/guest-own-dir.py's"
else fail "O4: the -c text is not guest-own-dir.py's"; fi

: > "$T/calls.log"; _drive probe
got=$(_steps)
if [[ "$got" == "covers cage-env agent-env probe INIT_OK=false " ]]; then
  pass "O5: a failing floor probe stops before own-dir and init"
else fail "O5: after a probe failure the steps were: $got"; fi
if grep -q 'floor probe' "$T/drive.err"; then pass "O5: the probe failure is named"
else fail "O5: the probe failure is not named: $(cat "$T/drive.err")"; fi

: > "$T/calls.log"; _drive own-dir
got=$(_steps)
if [[ "$got" == "covers cage-env agent-env probe own-dir INIT_OK=false " ]]; then
  pass "O5: a failing own-dir stops before init"
else fail "O5: after an own-dir failure the steps were: $got"; fi
if grep -q 'own-dir' "$T/drive.err"; then pass "O5: the own-dir failure is named"
else fail "O5: the own-dir failure is not named: $(cat "$T/drive.err")"; fi

echo "=== O6: the refusal and its recovery hint reach the caller, JSON included ==="
# The refusal text is the real one: own-dir's own apply() on a planted symlink.
mkdir -p "$T/root/home/agent"; ln -s /etc "$T/root/home/agent/.claude"
REFUSAL=$(python3 -I - "$OWN_DIR" "$T/root" <<'PY'
import importlib.machinery, importlib.util, json, os, sys
loader = importlib.machinery.SourceFileLoader("own_dir", sys.argv[1])
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("own_dir", loader))
loader.exec_module(mod)
desc = os.path.join(sys.argv[2], "boot.json")
with open(desc, "w") as f:
    json.dump({"owned_dirs": [{"user": "agent", "path": "/home/agent/.claude"}]}, f)
sys.exit(0 if mod.run(desc, lambda n: (1000, 1000, "/home/agent"), root=sys.argv[2], out=sys.stdout) == 2 else 1)
PY
) || fail "O6: own-dir did not refuse the planted symlink"
if [[ "$REFUSAL" == *"host folder or named volume"*"delete the symlink there"*"rc up --replace <project>"* ]]; then
  pass "O6: the refusal names both recoveries"
else fail "O6: no recovery hint in: $REFUSAL"; fi

# _drive_json FORMAT RC TEXT: the real boot steps, then rc's real JSON builder.
# own-dir prints TEXT on stderr and exits RC. Leaves drive.out and drive.err.
_drive_json() {
  FMT="$1" OWN_RC="$2" OWN_ERR="$3" bash -c '
    source "$1" >/dev/null 2>&1
    OUTPUT_FORMAT="$FMT"; _UP_GUEST_FILE_COVERS=()
    wt_detected=false; wt_error=""; git_hooks_ro=false; name_disambiguated=false
    log() { :; }
    msb() {
      case "$*" in
        # the covers text names init-rip-cage.sh, so it goes before that pattern
        *rc-cover*|*rc-cage-env*|*guest-agent-env.py*|*guest-launch-declared.py*) return 0 ;;
        *python3*) echo "own-dir stdout"; printf "%s\n" "$OWN_ERR" >&2; return "$OWN_RC" ;;
        *init-rip-cage.sh*) return "${INIT_RC:-0}" ;;
      esac
    }
    _up_init_container cage
    [[ "$_UP_INIT_OK" == true ]] && s=success || s=failed
    _up_json_output cage created /p running "$s"
  ' _ "${REPO_ROOT}/rc" >"$T/drive.out" 2>"$T/drive.err"
}
SKIP=$'own-dir: skipped /home/agent/x\e[31m (symlink, hardlink or other filesystem)'
for fmt in text json; do
  _drive_json "$fmt" 2 "${SKIP}"$'\n'"${REFUSAL}"
  if grep -qF -- "$REFUSAL" "$T/drive.err" && ! grep -q $'\e' "$T/drive.err"; then
    pass "O6 ${fmt}: stderr carries the refusal, with no control byte"
  else fail "O6 ${fmt}: stderr: $(cat -v "$T/drive.err")"; fi
done
if jq -e --arg r "$REFUSAL" '.init == "failed" and .init_reason == $r' "$T/drive.out" >/dev/null; then
  pass "O6 json: init_reason is the refusal alone, without the skip line"
else fail "O6 json: $(cat "$T/drive.out")"; fi
_drive_json json 137 ""
if jq -e '.init == "failed" and (.init_reason | test("exit 137"))' "$T/drive.out" >/dev/null; then
  pass "O6 json: a silent own-dir failure still gives a reason, with its exit code"
else fail "O6 json: silent failure: $(cat "$T/drive.out")"; fi
_drive_json json 0 "$SKIP"
if jq -e '.init == "success" and (has("init_reason") | not)' "$T/drive.out" >/dev/null; then
  pass "O6 json: a boot that succeeds carries no init_reason"
else fail "O6 json: success: $(cat "$T/drive.out")"; fi
INIT_RC=1 _drive_json json 0 "$SKIP"
if jq -e '.init == "failed" and .init_reason == "init failed (exit 1) and printed no reason"' "$T/drive.out" >/dev/null; then
  pass "O6 json: an init failure is not blamed on own-dir's skip line"
else fail "O6 json: init failure: $(cat "$T/drive.out")"; fi

echo "=== O7: every other failing boot step gives its last refusal line (rip-cage-ud0t) ==="
# _drive_step STEP OUT ERR: STEP prints OUT and ERR and exits 1; every other step succeeds.
_drive_step() {
  STEP="$1" STEP_OUT="$2" STEP_ERR="$3" bash -c '
    source "$1" >/dev/null 2>&1
    OUTPUT_FORMAT=json; _UP_GUEST_FILE_COVERS=()
    wt_detected=false; wt_error=""; git_hooks_ro=false; name_disambiguated=false
    log() { :; }
    msb() {
      local s=""
      case "$*" in
        *rc-cover*) s=covers ;;
        *rc-cage-env*) s=cage-env ;;
        *guest-agent-env.py*) s=agent-env ;;
        *guest-launch-declared.py*) s=launch ;;
        *floor-probe.sh*) s=probe ;;
        *python3*) s=own-dir ;;
        *init-rip-cage.sh*) s=init ;;
        *"sysctl -w fs.protected_hardlinks=1") s=sysctl ;;
      esac
      [[ "$s" == "$STEP" ]] || return 0
      printf "%s\n" "$STEP_OUT"; printf "%s\n" "$STEP_ERR" >&2; return 1
    }
    _up_init_container cage
    [[ "$_UP_INIT_OK" == true ]] && s=success || s=failed
    _up_json_output cage created /p stopped "$s"
  ' _ "${REPO_ROOT}/rc" >"$T/drive.out" 2>"$T/drive.err"
}
# _want_reason LABEL REASON: stdout is one JSON object naming REASON, and stderr carries it.
_want_reason() {
  if jq -es --arg r "$2" 'length == 1 and .[0].init == "failed" and .[0].init_reason == $r' "$T/drive.out" >/dev/null \
     && grep -qF -- "$2" "$T/drive.err" && ! grep -q $'\e' "$T/drive.err"; then
    pass "O7 $1: $2"
  else fail "O7 $1 (want: $2): $(cat -v "$T/drive.out" "$T/drive.err")"; fi
}
# The probe's and init's real shapes: closing lines after the refusal, a warning before it.
_drive_step probe \
  $'PASS  [1] floor: egress\nFAIL  [2] floor: sudo-grants — agent holds a\e[31m chown grant\n=== Floor: 1 passed, 1 failed (of 2) ===\n\nFAIL: floor: sudo-grants' \
  $'[rip-cage] The image does not meet the containment floor. Refusing to start the agent shell.\n[rip-cage] Fix the Dockerfile that built this image and rebuild; there is no way to skip this check (ADR-031 D5b).'
_want_reason "floor probe" 'FAIL  [2] floor: sudo-grants — agent holds a[31m chown grant'
HOOK_ERR='[rip-cage] ERROR: init hook 80-guard refused the boot (exit 100). Fix what it names, or remove the hook from the image, and rebuild.'
WARN='[rip-cage] WARNING: init hook 10-a failed (exit 1) — cage continues without it.'
_drive_step init '[rip-cage] init hook 80-guard: running...' "${WARN}"$'\n[guard] no policy file\n'"${HOOK_ERR}"
_want_reason "init hook refusal" "$HOOK_ERR"
if grep -qF '[guard] no policy file' "$T/drive.err"; then pass "O7 init hook refusal: the hook's own line reaches stderr"
else fail "O7 init hook refusal: stderr: $(cat -v "$T/drive.err")"; fi
_drive_step init "" "$WARN"
if jq -e '.init_reason == "init failed (exit 1) and printed no reason"' "$T/drive.out" >/dev/null; then
  pass "O7 init: a silent failure is not blamed on an earlier warning"
else fail "O7 init, silent: $(cat "$T/drive.out")"; fi
for step in sysctl covers cage-env agent-env launch; do
  _drive_step "$step" "some stdout" $'a first line\nERROR: refused by '"$step"
  _want_reason "$step" "ERROR: refused by $step"
done

echo "=== test-own-dir.sh: ${FAILURES} failure(s) ==="
[ "$FAILURES" -eq 0 ]

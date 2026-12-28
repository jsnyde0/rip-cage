#!/usr/bin/env bash
# tests/test-codex-hook-moved.sh -- the codex placeholder copy lives in the hook
# examples/codex/init.d/50-codex, and the boot descriptor's tools[].init is retired
# (rip-cage-n7kw.12.7). Host-only: structure, the fail-closed prologue, the hook's own
# behaviour run against a scratch HOME, rc-boot-merge refusing a fragment that carries init,
# and init's section-1b loop gone, leaving only a WARNING for a stray init field. The boot of
# a codex-composed image (auth.json mode 0600 in a live cage) is the live proof, not this file.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/.."
INIT="${REPO}/cage/init/init-rip-cage.sh"
HOOK="${REPO}/examples/codex/init.d/50-codex"
SNIPPET="${REPO}/examples/codex/Dockerfile.snippet"
DOCKERFILE="${REPO}/cage/Dockerfile"
MERGE="${REPO}/cage/boot/rc-boot-merge"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

[[ -f "$HOOK" && -x "$HOOK" ]] && pass "H1 hook exists and is executable" || fail "H1 hook" "missing or not executable: $HOOK"
[[ -f "$HOOK" ]] || { echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
# Absence checks pass on a missing file; a lost section marker would run the rest of init on the host.
for f in "$INIT" "$DOCKERFILE"; do
  [[ -s "$f" ]] || { fail "F0 subject" "missing or empty: $f"; echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
done
grep -q '^# 1b\.' "$INIT" && grep -q '^# ssh-agent forwarding' "$INIT" \
  || { fail "F0 section 1b" "init lacks its start or end marker"; echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
bash -n "$HOOK" && pass "H2 hook parses" || fail "H2 hook" "bash -n failed"
grep -q '^set -Eeuo pipefail$' "$HOOK" && pass "H3 prologue: set -Eeuo pipefail" || fail "H3 prologue" "no set -Eeuo pipefail"
grep -qE "^trap 'rc=\\\$\?; \[ \"?\\\$rc\"? -eq 0 \] \|\| .*exit 100.*' EXIT" "$HOOK" \
  && pass "H4 prologue: EXIT trap maps non-zero to 100" || fail "H4 prologue" "no EXIT trap mapping to exit 100"
grep -q 'init hook 50-codex failed' "$HOOK" && pass "H5 EXIT trap names the hook" || fail "H5" "trap does not name 50-codex"

# Installed by the codex snippet only, root-owned 0555; the base image carries no codex.
grep -qE '^COPY --chmod=0555 init.d/50-codex /etc/rip-cage/init.d/50-codex' "$SNIPPET" \
  && pass "I1 snippet installs 50-codex 0555" || fail "I1 snippet" "no COPY --chmod=0555 init.d/50-codex ..."
if grep -q '50-codex' "$DOCKERFILE"; then fail "I2 cage/Dockerfile" "names 50-codex; codex is not in the default image"
else pass "I2 cage/Dockerfile has no 50-codex line"; fi

# Acceptance 1: no boot descriptor or shipped fragment carries an init field.
_hits=$(grep -n '"init"' "${REPO}"/examples/*/boot-fragment.json "${REPO}/cage/boot/boot.json" || true)
[[ -z "$_hits" ]] && pass 'A1 no "init" in any shipped fragment or boot.json' || fail 'A1 "init" still shipped' "$_hits"
jq -e '.tools | map(select(.name=="codex")) | length == 1' "${REPO}/examples/codex/boot-fragment.json" >/dev/null \
  && pass "A1b codex fragment keeps its tools[] entry (the floor probe needs it)" || fail "A1b" "codex entry missing"

# Acceptance 2: init has no tools[].init loop.
# shellcheck disable=SC2016  # a literal pattern for grep
if grep -qE '_rc_tool_init_cmd|eval "\$_rc_tool_init' "$INIT"; then fail "A2 init loop" "init still evals tools[].init"
else pass "A2 init has no tools[].init eval loop"; fi
# Section 1b's behaviour, run from init itself: _rc_boot_require plus the block between the
# "# 1b." marker and the next section, against scratch descriptors (comments cannot satisfy it).
_s1b="$(mktemp -d "${TMPDIR:-/tmp}/rc-codex-s1b-XXXXXX")"
# shellcheck disable=SC2016  # the echoed lines are script text for the child bash
{ echo 'set -euo pipefail'
  sed -n '/^_rc_boot_require() {/,/^}/p' "${REPO}/cage/init/daemon-lib.sh"  # init sources it
  echo '_rc_boot_descriptor="$1"'
  sed -n '/^# 1b\./,/^# ssh-agent forwarding/p' "$INIT"
  echo 'echo SECTION-1B-DONE'; } > "$_s1b/run.sh"
_s1b_run() { # DESCRIPTOR-JSON -> sets _o (stderr+stdout) and _r (exit)
  printf '%s\n' "$1" > "$_s1b/d.json"
  _r=0; _o="$(bash "$_s1b/run.sh" "$_s1b/d.json" 2>&1 </dev/null)" || _r=$?
}
_s1b_run '{"tools":[{"name":"a","init":"touch '"$_s1b"'/ran"},{"name":"b"},{"name":"c","init":"x"}]}'
if [[ $_r -eq 0 && "$_o" == *SECTION-1B-DONE* && "$_o" == *"tools[].init for 'a' is ignored"* \
      && "$_o" == *"tools[].init for 'c' is ignored"* && "$_o" != *"for 'b'"* && ! -e "$_s1b/ran" ]]; then
  pass "A3a init warns for every tools[] entry carrying init, ignores the command, boots on"
else fail "A3a" "exit $_r: $_o"; fi
_s1b_run '{"tools":[{"name":"a"},{"launch":"x"}]}'
[[ $_r -ne 0 && "$_o" == *"tools[1] is missing required field 'name'"* ]] \
  && pass "A3f a nameless tools[] entry fails the boot naming it" || fail "A3f" "exit $_r: $_o"
_s1b_run '{"tools":["notanobject"]}'
[[ $_r -ne 0 && "$_o" == *"missing required field 'name'"* ]] \
  && pass "A3g a non-object tools[] entry fails the boot" || fail "A3g" "exit $_r: $_o"
_s1b_run '{"daemons":[]}'
[[ $_r -eq 0 && "$_o" == *SECTION-1B-DONE* ]] && pass "A3h a descriptor with no tools[] boots" || fail "A3h" "exit $_r: $_o"
rm -rf "$_s1b"

# The _readme schema row and prose no longer offer init (a bare word, not only a quoted one).
_readme=$(jq -r '._readme[]' "${REPO}/cage/boot/boot.json")
_rm_hits=$(grep -nE '^ *tools\[\].*\binit\b|launch/init' <<<"$_readme" || true)
grep -qE '^ *tools\[\] ' <<<"$_readme" || _rm_hits="no tools[] row read from boot.json _readme"
[[ -z "$_rm_hits" ]] && pass "A1c boot.json _readme tools row and value list do not name init" || fail "A1c" "$_rm_hits"

# Acceptance 3 (build time): rc-boot-merge refuses a fragment carrying init, naming init.d.
_tmp="$(mktemp -d "${TMPDIR:-/tmp}/rc-codex-hook-XXXXXX")"
trap 'rm -rf "$_tmp"' EXIT
echo '{"daemons":[],"multiplexers":[],"tools":[{"name":"base"}]}' > "$_tmp/boot.json"
cp "$_tmp/boot.json" "$_tmp/boot.before"
echo '{"tools":[{"name":"x","init":"true"}]}' > "$_tmp/frag.json"
_out="$(RC_BOOT_DESCRIPTOR="$_tmp/boot.json" sh "$MERGE" "$_tmp/frag.json" 2>&1)"; _rc=$?
[[ $_rc -ne 0 ]] && pass "A3b rc-boot-merge refuses a fragment with init (exit $_rc)" || fail "A3b" "exit 0"
grep -q '/etc/rip-cage/init.d' <<<"$_out" && pass "A3c message points to /etc/rip-cage/init.d" || fail "A3c" "$_out"
cmp -s "$_tmp/boot.json" "$_tmp/boot.before" && pass "A3d descriptor left untouched on refusal" || fail "A3d" "descriptor changed"
echo '{"tools":[{"name":"codex"}]}' > "$_tmp/ok.json"
RC_BOOT_DESCRIPTOR="$_tmp/boot.json" sh "$MERGE" "$_tmp/ok.json" >/dev/null 2>&1 \
  && pass "A3e rc-boot-merge still merges a fragment without init" || fail "A3e" "merge failed"

# Prologue behaviour, taken from the hook file itself.
PRO="$_tmp/prologue"
{ echo '#!/usr/bin/env bash'; grep -E "^(set -Eeuo pipefail|trap 'rc=|trap 'exit 100')" "$HOOK"; } > "$PRO"
[[ "$(grep -c . "$PRO")" -eq 4 ]] && pass "P0 prologue extracted (4 lines)" || fail "P0 prologue" "expected 4 lines: $(cat "$PRO")"
_run() { # WANT NAME BODY
  local _got=0
  { cat "$PRO"; printf '%s\n' "$3"; } > "$PRO.run"
  # A signal ignored when bash starts cannot be trapped: CI runners start with SIGPIPE ignored,
  # and a job started with & has SIGINT ignored.
  env --default-signal=PIPE,INT bash "$PRO.run" >/dev/null 2>&1 </dev/null || _got=$?
  if [[ "$_got" -eq "$1" ]]; then pass "P $2 -> exit $1"; else fail "P $2" "wanted $1, got $_got"; fi
}
# shellcheck disable=SC2016  # the body is script text for the child bash
_run 100 "unbound variable inside a function" '_f() { echo "$UNSET_NAME_XYZ"; }; _f'
_run 100 "top-level failing command" 'false'
_run 0 "clean run stays 0" 'true'
for _sig in TERM INT HUP PIPE; do
  _run 100 "SIG${_sig} sent to the hook" "kill -${_sig} \$\$; sleep 1"
done

# Behaviour, against a scratch HOME (the hook reads $HOME/rc-codex-placeholder).
_h="$_tmp/home"; mkdir -p "$_h/rc-codex-placeholder"
printf '{"tokens":{"access_token":"PLACEHOLDER"}}\n' > "$_h/rc-codex-placeholder/auth.json"
chmod 0444 "$_h/rc-codex-placeholder/auth.json"
_hook() { env -u CODEX_HOME HOME="$_h" bash "$HOOK" 2>"$_tmp/err"; }
_hook; _rc=$?
[[ $_rc -eq 0 ]] && pass "B1 hook exits 0 with a placeholder" || fail "B1" "exit $_rc: $(cat "$_tmp/err")"
[[ "$(stat -c %a "$_h/.codex/auth.json" 2>/dev/null)" == "600" ]] && pass "B2 auth.json is mode 0600" || fail "B2" "mode $(stat -c %a "$_h/.codex/auth.json" 2>&1)"
cmp -s "$_h/rc-codex-placeholder/auth.json" "$_h/.codex/auth.json" && pass "B3 content copied" || fail "B3" "content differs"
[[ ! -e "$_h/.codex/auth.json.tmp" ]] && pass "B4 no .tmp left behind (atomic mv)" || fail "B4" "tmp left"
_hook; _rc=$?
[[ $_rc -eq 0 && "$(stat -c %a "$_h/.codex/auth.json")" == "600" ]] && pass "B5 second run idempotent, still 0600" || fail "B5" "rc=$_rc"
rm -f "$_h/rc-codex-placeholder/auth.json"; printf '{"changed":1}\n' > "$_h/rc-codex-placeholder/auth.json"
_hook
cmp -s "$_h/rc-codex-placeholder/auth.json" "$_h/.codex/auth.json" && pass "B6 every boot re-copies (placeholder change lands)" || fail "B6" "stale"
CODEX_HOME="$_tmp/ch" HOME="$_h" bash "$HOOK" 2>/dev/null
[[ "$(stat -c %a "$_tmp/ch/auth.json" 2>/dev/null)" == "600" ]] && pass "B7 CODEX_HOME honoured" || fail "B7" "no auth.json in CODEX_HOME"
_h2="$_tmp/home2"; mkdir -p "$_h2"
env -u CODEX_HOME HOME="$_h2" bash "$HOOK" 2>"$_tmp/err"; _rc=$?
[[ $_rc -eq 0 ]] && grep -q 'WARNING' "$_tmp/err" && pass "B8 no placeholder: WARNING, exit 0 (fail-warn)" || fail "B8" "rc=$_rc err=$(cat "$_tmp/err")"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

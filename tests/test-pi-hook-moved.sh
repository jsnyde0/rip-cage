#!/usr/bin/env bash
# tests/test-pi-hook-moved.sh -- the pi wiring that init used to do lives in
# examples/pi/init.d/20-pi (rip-cage-n7kw.12.5). Host-only STRUCTURE check: the hook
# exists and is executable, its prologue refuses the boot (exit 100) on any failure,
# both the recipe snippet and cage/Dockerfile install it root-owned 0555, init no
# longer carries the moved blocks, and the pi boot fragment's init field is gone.
# Its project-trust block and its link loop also run here, cut out and pointed at a scratch
# dir (rip-cage-r2rq, rip-cage-mshe); the rest of what it does is proven live, in a cage.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/.."
INIT="${REPO}/cage/init/init-rip-cage.sh"
HOOK="${REPO}/examples/pi/init.d/20-pi"
SNIPPET="${REPO}/examples/pi/Dockerfile.snippet"
DOCKERFILE="${REPO}/cage/Dockerfile"
FRAGMENT="${REPO}/examples/pi/boot-fragment.json"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

[[ -f "$HOOK" && -x "$HOOK" ]] && pass "H1 hook exists and is executable" || fail "H1 hook" "missing or not executable: $HOOK"
[[ -f "$HOOK" ]] || { echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
# The absence checks on init would pass on a missing or empty file.
[[ -s "$INIT" ]] || { fail "F0 subject" "missing or empty: $INIT"; echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
bash -n "$HOOK" && pass "H2 hook parses" || fail "H2 hook" "bash -n failed"
grep -q '^set -Eeuo pipefail$' "$HOOK" && pass "H3 prologue: set -Eeuo pipefail" || fail "H3 prologue" "no set -Eeuo pipefail"
grep -qE "^trap 'rc=\\\$\?; \[ \"?\\\$rc\"? -eq 0 \] \|\| .*exit 100.*' EXIT" "$HOOK" \
  && pass "H4 prologue: EXIT trap maps non-zero to 100" || fail "H4 prologue" "no EXIT trap mapping to exit 100"
grep -q '^# debt:' "$HOOK" && pass "H5 copied mount helper carries a debt: marker" || fail "H5 debt" "no debt: comment"

# Install by both the recipe snippet and the base Dockerfile, root-owned 0555.
for f in "$SNIPPET" "$DOCKERFILE"; do
  grep -qE '^COPY --chmod=0555 .*20-pi /etc/rip-cage/init.d/20-pi' "$f" \
    && pass "I1 ${f##*/} installs 20-pi 0555" || fail "I1 ${f##*/}" "no COPY --chmod=0555 ... /etc/rip-cage/init.d/20-pi"
done

# Moved out of init (acceptance 1).
# shellcheck disable=SC2016  # literal markers, not expansions
for m in 'own-agent-dir' 'Cage-pi topology available' 'for _pi_substrate in' \
         'pi not found in image' '_rc_mount_holding' 'pi ${_pi_substrate' 'rc-pi-ext'; do
  if grep -qF -- "$m" "$INIT"; then fail "M1 init no longer has '$m'" "still in init"; else pass "M1 init no longer has '$m'"; fi
done
# shellcheck disable=SC2016  # literal markers, not expansions
for m in 'Cage-pi topology available' 'for _pi_substrate in' \
         'pi not found in image' '_rc_mount_holding()' 'rc-pi-ext-mkdir-err' 'pi --version'; do
  grep -qF -- "$m" "$HOOK" && pass "M2 hook has '$m'" || fail "M2 hook has '$m'" "absent"
done
# rip-cage-sk79.3: ~/.pi/agent is handed over by rc's own-dir step before init, from the
# fragment's owned_dirs[]; the hook calls no sudo helper.
FRAG="$(dirname "$HOOK")/../boot-fragment.json"
if ! grep -q 'own-agent-dir' "$HOOK" \
   && jq -e '[.owned_dirs[]?.path] | index("/home/agent/.pi/agent") != null' "$FRAG" >/dev/null 2>&1; then
  pass "O1 the pi fragment declares ~/.pi/agent in owned_dirs; the hook calls no own-agent-dir"
else fail "O1 owned_dirs" "fragment lacks ~/.pi/agent, or the hook still calls own-agent-dir"; fi
# rip-cage-sk79.3: run the snippet's boot-merge RUN against a scratch descriptor. Whether or
# not the descriptor already names pi (the base boot.json does; a guard recipe may have set
# its launch), the merged descriptor must hand ~/.pi/agent over, and a launch line set
# earlier must survive.
SNIP="$(dirname "$HOOK")/../Dockerfile.snippet"
_o2=$(mktemp -d "${TMPDIR:-/tmp}/rc-pi-o2-XXXXXX")
mkdir -p "${_o2}/bin"   # the repo copy has no x bit (the Dockerfile sets it on COPY)
printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "${REPO}/cage/boot/rc-boot-merge" > "${_o2}/bin/rc-boot-merge"
chmod +x "${_o2}/bin/rc-boot-merge"
# /tmp/ is rewritten before the descriptor path, whose scratch dir itself sits under /tmp.
awk '/^RUN .*any\(\.name == "pi"\)/ { on = 1 } on { print } on && !/\\$/ { exit }' "$SNIP" \
  | sed -e 's/^RUN //' -e "s#/tmp/#${_o2}/#g" -e "s#/etc/rip-cage/boot.json#${_o2}/boot.json#g" > "${_o2}/run.sh"
# rip-cage-t9kj: the merge leaves the descriptor 0444, so each case starts from a new file; a
# case that cannot write its own input fails. "Never named" must add the pi entry, and neither
# case may name the moved hook (a tools[] init field, or an init.d path).
for _case in named "never named"; do
  rm -f "${_o2}/boot.json"
  if [[ "$_case" == named ]]; then echo '{"tools":[{"name":"pi","launch":"pi-real -e /g.ts"}]}' > "${_o2}/boot.json"
  else echo '{"tools":[]}' > "${_o2}/boot.json"; fi || { fail "O2 input (${_case})" "cannot write ${_o2}/boot.json"; continue; }
  cp "$FRAG" "${_o2}/pi-boot.json"
  if PATH="${_o2}/bin:$PATH" RC_BOOT_DESCRIPTOR="${_o2}/boot.json" bash "${_o2}/run.sh" >/dev/null 2>&1 \
     && jq -e '[.owned_dirs[]?.path] | index("/home/agent/.pi/agent") != null' "${_o2}/boot.json" >/dev/null \
     && jq -e '([.. | objects | has("init")] | any | not) and ([.. | strings | test("init\\.d|20-pi")] | any | not)' "${_o2}/boot.json" >/dev/null \
     && if [[ "$_case" == named ]]; then jq -e '[.tools[] | select(.name == "pi") | .launch] == ["pi-real -e /g.ts"]' "${_o2}/boot.json" >/dev/null
        else jq -e '[.tools[] | select(.name == "pi") | has("launch")] == [false]' "${_o2}/boot.json" >/dev/null; fi; then
    pass "O2 the snippet's merge declares ~/.pi/agent (descriptor ${_case} pi before it)"
  else fail "O2 snippet merge (${_case})" "$(cat "${_o2}/boot.json")"; fi
done
rm -rf "$_o2"
# Section 5b moved to examples/dcg/init.d/80-dcg-guard (rip-cage-n7kw.12.6): init names no
# pi / PI_CODING_AGENT_DIR as code anywhere now.
_outside=$(grep -n -E '\bpi\b|PI_CODING_AGENT_DIR' "$INIT" | grep -v -E '^[0-9]+:\s*#' || true)
[[ -z "$_outside" ]] && pass "S1 init names no pi / PI_CODING_AGENT_DIR as code" \
  || fail "S1 init pi strings (code lines)" "$_outside"

# The pi boot fragment's init field is gone (rip-cage-n7kw.12.7). The fragment came back
# without it in rip-cage-n7kw.11.1: a pi entry with no launch, whose state names pi's sessions
# dir (rip-cage-78m3; a state key also keeps rc from reading a pi-only image as pre-state-key,
# rip-cage-n7kw.11.6), so a floor image composed
# with this recipe declares pi to the floor probe's path-resolution check.
if [[ -e "$FRAGMENT" ]]; then
  jq -e '[.tools[] | select(.name == "pi")] == [{"name":"pi","state":["/home/agent/.pi/agent/sessions"]}]' "$FRAGMENT" >/dev/null 2>&1 \
    && pass "F1 examples/pi/boot-fragment.json is a pi entry with no init or launch, state = its sessions dir" || fail "F1 fragment" "not exactly {\"name\":\"pi\",\"state\":[\"/home/agent/.pi/agent/sessions\"]}: $(cat "$FRAGMENT")"
else fail "F1 fragment" "missing: $FRAGMENT"; fi
jq -e '[.tools[]? | has("init")] | any | not' "$FRAGMENT" >/dev/null 2>&1 && pass "F2 the pi fragment carries no init field" || fail "F2 fragment" "carries init"

# The fail-closed prologue, taken from the hook file itself (never retyped), run in front
# of small bodies. An unbound variable inside a function must exit 100, which an ERR trap
# alone misses (exit 1). Fail-warn steps keep `||` and must exit 0.
PRO="$(mktemp "${TMPDIR:-/tmp}/rc-hook-prologue-XXXXXX")"
trap 'rm -f "$PRO" "$PRO.run"' EXIT
{ echo '#!/usr/bin/env bash'; grep -E "^(set -Eeuo pipefail|trap 'rc=|trap 'exit 100')" "$HOOK"; } > "$PRO"
[[ "$(grep -c . "$PRO")" -eq 4 ]] && pass "P0 prologue extracted (shebang + set + EXIT trap + signal trap)" || fail "P0 prologue" "expected 4 lines: $(cat "$PRO")"
_run() { # WANT NAME BODY
  local _got=0
  { cat "$PRO"; printf '%s\n' "$3"; } > "$PRO.run"
  # A signal ignored when bash starts cannot be trapped: CI runners start with SIGPIPE ignored,
  # and a job started with & has SIGINT ignored.
  env --default-signal=PIPE,INT bash "$PRO.run" >/dev/null 2>&1 </dev/null || _got=$?
  if [[ "$_got" -eq "$1" ]]; then pass "P $2 -> exit $1"; else fail "P $2" "wanted $1, got $_got"; fi
}
# shellcheck disable=SC2016  # the body is script text for the child bash, not for this shell
_run 100 "unbound variable inside a function" '_f() { echo "$UNSET_NAME_XYZ"; }; _f'
_run 100 "top-level failing command" 'false'
_run 100 "failure inside a pipeline" 'true | false'
_run 100 "explicit exit 100 stays 100" 'exit 100'
_run 100 "any other non-zero exit becomes 100" 'exit 3'
_run 0 "fail-warn step with || stays 0" 'false || echo warned'
# Signals: TERM / INT / HUP / PIPE would end the hook 143/130/129/141, a WARNING to init's runner.
for _sig in TERM INT HUP PIPE; do
  _run 100 "SIG${_sig} sent to the hook" "kill -${_sig} \$\$; sleep 1"
done
_run 0 "clean run stays 0" 'true'

# pi 1.x asks "Trust project folder?" before it loads a project's .pi files; the hook answers
# for /workspace only (rip-cage-r2rq). Runs the hook's own block, cut out by its markers,
# against a scratch agent dir. The mount helper is stubbed: the scratch dir may sit on a
# tmpfs, which the real one would report as a mount.
_t=$(mktemp -d "${TMPDIR:-/tmp}/rc-pi-trust-XXXXXX")
awk '/^# >>> project trust/ { on = 1 } on { print } /^# <<< project trust/ { exit }' "$HOOK" > "${_t}/block.sh"
grep -q '^# <<< project trust' "${_t}/block.sh" && pass "T0 trust block found in the hook" || fail "T0 trust block" "markers missing in $HOOK"
_trust() { # NAME WANT(trust.json or absent) TRUST_BEFORE|- SETTINGS|- [MOUNT]
  local _d="${_t}/agent" _got=absent _rc=0
  rm -rf "$_d"; mkdir -p "$_d"
  [[ "$3" == - ]] || printf '%s' "$3" > "${_d}/trust.json"
  [[ "$4" == - ]] || printf '%s' "$4" > "${_d}/settings.json"
  { cat "$PRO"; printf '_rc_mount_holding() { [ -n "%s" ] && echo "%s"; }\n' "${5:-}" "${5:-}"; cat "${_t}/block.sh"; } > "${_t}/run.sh"
  PI_CODING_AGENT_DIR="$_d" bash "${_t}/run.sh" >"${_t}/out" 2>&1 </dev/null || _rc=$?
  [[ ! -e "${_d}/trust.json" ]] || _got=$(jq -Sc . "${_d}/trust.json" 2>/dev/null || cat "${_d}/trust.json")
  if [[ $_rc -eq 0 && "$_got" == "$2" ]]; then pass "T $1"; else fail "T $1" "rc=$_rc want=$2 got=$_got: $(cat "${_t}/out")"; fi
}
_trust "fresh cage: /workspace alone is trusted" '{"/workspace":true}' - -
_trust "other saved answers are kept" '{"/workspace":true,"/x":false}' '{"/x":false}' -
_trust "a saved no for /workspace stays no" '{"/workspace":false}' '{"/workspace":false}' -
_trust "a cleared (null) /workspace answer stays" '{"/workspace":null}' '{"/workspace":null}' -
_trust "an explicit defaultProjectTrust setting wins" absent - '{"defaultProjectTrust":"never"}'
_trust "settings without that key do not block it" '{"/workspace":true}' - '{"theme":"dark"}'
_trust "an operator mount is never written" absent - - /home/agent/.pi/agent
_trust "a no saved for / covers /workspace and stays" '{"/":false}' '{"/":false}' -
_trust "an unreadable settings.json is not taken as no opinion" absent - '{"defaultProjectTrust":"never",}'
_trust "an empty trust.json is left alone, with a warning" '' '' -
grep -q 'WARNING: could not write project trust' "${_t}/out" && pass "T the empty file warns" || fail "T the empty file warns" "$(cat "${_t}/out")"
# The agent dir is a symlink into a mount: only its resolved path names the mount.
mkdir -p "${_t}/hostdir"; ln -s "${_t}/hostdir" "${_t}/link"
  # shellcheck disable=SC2016 # the $1 is for the generated script, not this one
{ cat "$PRO"; printf '_rc_mount_holding() { case "$1" in "%s"/*) echo mount;; *) return 1;; esac; }\n' "$(cd "${_t}/hostdir" && pwd -P)"; cat "${_t}/block.sh"; } > "${_t}/run.sh"
if PI_CODING_AGENT_DIR="${_t}/link" bash "${_t}/run.sh" >"${_t}/out" 2>&1 </dev/null && [[ ! -e "${_t}/hostdir/trust.json" ]]; then
  pass "T an agent dir symlinked into a mount is never written"
else fail "T an agent dir symlinked into a mount is never written" "$(cat "${_t}/out")"; fi
_trust "an unreadable trust.json is left alone and the boot goes on" 'not json' 'not json' -
rm -rf "$_t"

# The substrate link loop (ADR-027 D2/D5, rip-cage-mshe): each host piece that a config row
# mounts at .rc-context/pi-<piece> is linked into pi's agent dir. The rows themselves are
# covered by tests/test-up-projection-rows.sh. The stage path is rewritten to a scratch dir.
_l=$(mktemp -d "${TMPDIR:-/tmp}/rc-pi-link-XXXXXX")
awk '/^for _pi_substrate in / { on = 1 } on { print } on && /^done$/ { exit }' "$HOOK" > "${_l}/loop.sh"
if grep -q '/home/agent/.rc-context/' "${_l}/loop.sh" && grep -q '^done$' "${_l}/loop.sh"; then
  pass "L0 link loop found in the hook"
else fail "L0 link loop" "not found in $HOOK"; fi
_link() { # [MOUNT] -- a target at or under MOUNT counts as inside an operator mount
  {
    cat "$PRO"
    # shellcheck disable=SC2016 # $1 and $LINK_TEST_MOUNT are for the generated script
    echo '_rc_mount_holding() { [ -n "$LINK_TEST_MOUNT" ] || return 1; case "$1" in "$LINK_TEST_MOUNT"|"$LINK_TEST_MOUNT"/*) echo "$LINK_TEST_MOUNT";; *) return 1;; esac; }'
    sed "s#/home/agent/.rc-context/#${_l}/stage/#g" "${_l}/loop.sh"
  } > "${_l}/run.sh"
  LINK_TEST_MOUNT="${1:-}" PI_CODING_AGENT_DIR="${_l}/agent" bash "${_l}/run.sh" > "${_l}/out" 2>&1 </dev/null
}
_pi_dirs="skills prompts roles"
_pi_files="AGENTS.md SYSTEM.md APPEND_SYSTEM.md"
_stage() { # an empty agent dir, and every piece staged holding its own name
  local _p
  rm -rf "${_l}/stage" "${_l}/agent"
  mkdir -p "${_l}/stage" "${_l}/agent"
  for _p in $_pi_dirs; do mkdir "${_l}/stage/pi-$_p"; echo "$_p" > "${_l}/stage/pi-$_p/f"; done
  for _p in $_pi_files; do echo "$_p" > "${_l}/stage/pi-$_p"; done
}
_linked() { # every piece reads back through a link; prints the first that does not
  local _p
  for _p in $_pi_dirs; do [[ -L "${_l}/agent/$_p" && "$(cat "${_l}/agent/$_p/f")" == "$_p" ]] || { echo "$_p"; return 1; }; done
  for _p in $_pi_files; do [[ -L "${_l}/agent/$_p" && "$(cat "${_l}/agent/$_p")" == "$_p" ]] || { echo "$_p"; return 1; }; done
}
_miss=""
_stage
if _link && _miss=$(_linked); then pass "L1 all six pieces are linked, SYSTEM.md and APPEND_SYSTEM.md included"
else fail "L1 links" "missing '${_miss}': $(cat "${_l}/out")"; fi
if _link && _miss=$(_linked) && [[ ! -e "${_l}/stage/pi-skills/pi-skills" ]]; then pass "L2 a second boot leaves the same links, nothing nested"
else fail "L2 second boot" "missing '${_miss}': $(cat "${_l}/out")"; fi
_stage; mkdir "${_l}/agent/skills"; echo old > "${_l}/agent/skills/old"
if _link && _miss=$(_linked) && [[ ! -e "${_l}/agent/skills/old" ]]; then pass "L3 a real dir at the target is replaced by the link"
else fail "L3 real dir" "missing '${_miss}': $(cat "${_l}/out")"; fi
_stage; mkdir "${_l}/agent/skills"; echo host > "${_l}/agent/skills/keep"
if _link "${_l}/agent/skills" && [[ ! -L "${_l}/agent/skills" && "$(cat "${_l}/agent/skills/keep")" == host && -L "${_l}/agent/SYSTEM.md" ]] \
   && grep -q "WARNING: pi .*sits inside the cage-config mount" "${_l}/out"; then
  pass "L4 a target inside an operator mount is kept and named; the other pieces are linked"
else fail "L4 operator mount" "$(ls -la "${_l}/agent"; cat "${_l}/out")"; fi
_stage; rm -rf "${_l}"/stage/pi-*; echo s > "${_l}/stage/pi-SYSTEM.md"
if _link && [[ "$(ls "${_l}/agent")" == SYSTEM.md ]]; then pass "L5 only a mounted piece is linked"
else fail "L5 one piece" "$(ls "${_l}/agent"; cat "${_l}/out")"; fi
rm -rf "$_l"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

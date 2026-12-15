#!/usr/bin/env bash
# tests/test-pi-hook-moved.sh -- the pi wiring that init used to do lives in
# examples/pi/init.d/20-pi (rip-cage-n7kw.12.5). Host-only STRUCTURE check: the hook
# exists and is executable, its prologue refuses the boot (exit 100) on any failure,
# both the recipe snippet and cage/Dockerfile install it root-owned 0555, init no
# longer carries the moved blocks, and the pi boot fragment's init field is gone.
# What the hook DOES is proven live, in a cage booted from a built image (the bead's
# verification target), never by sourcing it here.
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
for m in 'own-agent-dir pi-agent' 'Cage-pi topology available' 'for _pi_substrate in' \
         'pi not found in image' '_rc_mount_holding' 'pi ${_pi_substrate' 'rc-pi-ext'; do
  if grep -qF -- "$m" "$INIT"; then fail "M1 init no longer has '$m'" "still in init"; else pass "M1 init no longer has '$m'"; fi
done
# shellcheck disable=SC2016  # literal markers, not expansions
for m in 'own-agent-dir pi-agent' 'Cage-pi topology available' 'for _pi_substrate in' \
         'pi not found in image' '_rc_mount_holding()' 'rc-pi-ext-mkdir-err' 'pi --version'; do
  grep -qF -- "$m" "$HOOK" && pass "M2 hook has '$m'" || fail "M2 hook has '$m'" "absent"
done
# Section 5b moved to examples/dcg/init.d/80-dcg-guard (rip-cage-n7kw.12.6): init names no
# pi / PI_CODING_AGENT_DIR as code anywhere now.
_outside=$(grep -n -E '\bpi\b|PI_CODING_AGENT_DIR' "$INIT" | grep -v -E '^[0-9]+:\s*#' || true)
[[ -z "$_outside" ]] && pass "S1 init names no pi / PI_CODING_AGENT_DIR as code" \
  || fail "S1 init pi strings (code lines)" "$_outside"

# The pi boot fragment's init field is gone (rip-cage-n7kw.12.7). The fragment came back
# without it in rip-cage-n7kw.11.1: a bare {"name":"pi","state":[]} entry (state: [] keeps rc from
# reading a pi-only image as pre-state-key, rip-cage-n7kw.11.6), so a floor image composed
# with this recipe declares pi to the floor probe's path-resolution check.
if [[ -e "$FRAGMENT" ]]; then
  jq -e '[.tools[] | select(.name == "pi")] == [{"name":"pi","state":[]}]' "$FRAGMENT" >/dev/null 2>&1 \
    && pass "F1 examples/pi/boot-fragment.json is a bare pi entry (no init, no launch, empty state)" || fail "F1 fragment" "not exactly {\"name\":\"pi\",\"state\":[]}: $(cat "$FRAGMENT")"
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
  # A signal ignored when bash starts cannot be trapped; CI runners start with SIGPIPE ignored.
  env --default-signal=PIPE bash "$PRO.run" >/dev/null 2>&1 </dev/null || _got=$?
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

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

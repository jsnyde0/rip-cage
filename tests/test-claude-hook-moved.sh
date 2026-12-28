#!/usr/bin/env bash
# tests/test-claude-hook-moved.sh -- the claude wiring that init used to do lives in
# examples/claude/init.d/10-claude (rip-cage-n7kw.12.3). Host-only STRUCTURE check:
# the hook exists and is executable, its prologue refuses the boot (exit 100) on any
# failure, both the recipe snippet and cage/Dockerfile install it root-owned 0555, and
# init no longer carries the moved blocks. What the hook DOES is proven live, in a
# cage booted from a built image (the bead's verification target), never by sourcing
# it here.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/.."
INIT="${REPO}/cage/init/init-rip-cage.sh"
HOOK="${REPO}/examples/claude/init.d/10-claude"
SNIPPET="${REPO}/examples/claude/Dockerfile.snippet"
DOCKERFILE="${REPO}/cage/Dockerfile"
ADR="${REPO}/docs/decisions/ADR-027-agent-substrate-projection.md"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

[[ -f "$HOOK" && -x "$HOOK" ]] && pass "H1 hook exists and is executable" || fail "H1 hook" "missing or not executable: $HOOK"
[[ -f "$HOOK" ]] || { echo "--- Results: ${FAILURES} failure(s) ---"; exit 1; }
bash -n "$HOOK" && pass "H2 hook parses" || fail "H2 hook" "bash -n failed"
grep -q '^set -Eeuo pipefail$' "$HOOK" && pass "H3 prologue: set -Eeuo pipefail" || fail "H3 prologue" "no set -Eeuo pipefail"
grep -qE "^trap 'rc=\\\$\?; \[ \"?\\\$rc\"? -eq 0 \] \|\| .*exit 100.*' EXIT" "$HOOK" \
  && pass "H4 prologue: EXIT trap maps non-zero to 100" || fail "H4 prologue" "no EXIT trap mapping to exit 100"
grep -q '^# debt:' "$HOOK" && pass "H5 copied mount helpers carry a debt: marker" || fail "H5 debt" "no debt: comment"

# Install by both the recipe snippet and the base Dockerfile, root-owned 0555.
for f in "$SNIPPET" "$DOCKERFILE"; do
  grep -qE '^COPY --chmod=0555 .*10-claude /etc/rip-cage/init.d/10-claude' "$f" \
    && pass "I1 ${f##*/} installs 10-claude 0555" || fail "I1 ${f##*/}" "no COPY --chmod=0555 ... /etc/rip-cage/init.d/10-claude"
done

# Moved out of init (acceptance 1); the guard and the mount helpers stay.
for m in '_rc_apply_preferences()' '_is_mountpoint()' '_rc_settings_cage_local' 'Settings installed' \
         'Global CLAUDE.md copied' 'Home CLAUDE.md copied' 'for _rc_asset in skills commands' \
         'Sessions persisted to host' 'CAGE_HOST_ADDR injected' 'rip-cage-topology' \
         'claude.json.seed <<' 'claude --version' 'No auth found'; do
  if grep -qF -- "$m" "$INIT"; then fail "M1 init no longer has '$m'" "still in init"; else pass "M1 init no longer has '$m'"; fi
  grep -qF -- "$m" "$HOOK" && pass "M2 hook has '$m'" || fail "M2 hook has '$m'" "absent"
done
# rip-cage-sk79.3: the folders are handed over by rc's own-dir step before init, from
# owned_dirs[] in the recipe's fragment; neither the hook nor init calls a sudo helper.
FRAG="$(dirname "$HOOK")/../boot-fragment.json"
if ! grep -q 'own-agent-dir' "$HOOK" "$INIT" \
   && jq -e '[.owned_dirs[]?.path] | index("/home/agent/.claude") != null and index("/home/agent/.claude-state") != null' "$FRAG" >/dev/null 2>&1; then
  pass "O1 the claude fragment declares ~/.claude and ~/.claude-state in owned_dirs; no sudo own-agent-dir"
else fail "O1 owned_dirs" "fragment lacks the two owned_dirs, or the hook or init still calls own-agent-dir"; fi
grep -q 'RC_INIT_LIB_ONLY' "$INIT" && ! grep -q '^_rc_mount_holding()' "$INIT" \
  && pass "K1 init keeps the RC_INIT_LIB_ONLY guard; _rc_mount_holding left with pi's links (rip-cage-n7kw.12.5)" || fail "K1 init" "the guard is gone or _rc_mount_holding is still in init"
grep -q '^_rc_leave_mounted()' "$INIT" && fail "K3 init" "_rc_leave_mounted has no init caller left; it belongs to the hook" || pass "K3 init dropped the unused _rc_leave_mounted"
grep -q 'claude setup-token' "$HOOK" && grep -q 'secrets/CCTOK' "$HOOK" && ! grep -q 'sk-ant' "$HOOK" \
  && pass "N1 the no-auth warning names the token path and claude setup-token, no shape check" || fail "N1 no-auth warning" "message or path missing, or a shape check crept in"

# The fail-closed prologue, taken from the hook file itself (never retyped), run in front
# of small bodies. REVISION 2: an unbound variable inside a function must exit 100, which
# an ERR trap alone misses (exit 1). Fail-warn steps keep `||` and must exit 0.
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

# ADR-027 D3 records CAGE_HOST_ADDR as a shared variable.
grep -q 'CAGE_HOST_ADDR' <<<"$(grep -E 'Shared variables' "$ADR")" \
  && pass "A1 ADR-027 D3 Shared variables names CAGE_HOST_ADDR" || fail "A1 ADR" "CAGE_HOST_ADDR not in the Shared variables bullet"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

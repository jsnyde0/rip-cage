#!/usr/bin/env bash
# tests/test-beads-dev-tools-recipes.sh -- bd and Dolt live in examples/beads, in neither
# image (rip-cage-0xm8.2); gh, uv and the C toolchain live in examples/dev-tools, which
# the default image pastes and the floor does not carry (rip-cage-0xm8.1.2). Host-only.
#
#   A   nothing under cage/ or share/ names bd, Dolt or beads outside a # comment.
#       (The Dockerfile's floor stage and the dev-tools paste are
#       test-default-stage-recipe-drift.sh's.)
#   S   each snippet ends on USER agent and COPYs only files that exist; the beads one
#       pins a sha256 per CPU type and installs the hook 0555.
#   H   the 40-beads hook against a stub bd: no .beads/, embedded, server mode, and a
#       failing bd, which warns and still exits 0.
#   D   rc doctor's workspace-resolution line for a cage whose project has a .beads/
#       but whose image has no bd: a skip naming the recipe, not a FAIL.
#   R   the A check goes red on a bd install put back.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="${REPO}/examples/beads/init.d/40-beads"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-beads-recipe-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# --- A: absent from the base ------------------------------------------------------------
_named() { grep -rnwiE 'bd|bd-real|dolt|beads|BEADS_[A-Z_]+|[a-z.]*dolthub[a-z.]*' "$@" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#'; }
_hits=$(_named "${REPO}/cage" "${REPO}/share")
[[ -z "$_hits" ]] && pass "A1 nothing under cage/ or share/ names bd, Dolt or beads outside a comment" || fail "A1 base names them" "$_hits"
mkdir "${WORK}/base"
{ cat "${REPO}/cage/Dockerfile"; echo 'COPY bd-wrapper.sh /usr/local/bin/bd'; } > "${WORK}/base/Dockerfile"
[[ -n "$(_named "${WORK}/base")" ]] && pass "R1 a bd install put back is caught" || fail "R1" "not caught"

# --- S: the snippets --------------------------------------------------------------------
# _snippet RECIPE COPY-ROOT
_snippet() {
  local d="${REPO}/examples/$1" src missing=""
  [[ -s "${d}/Dockerfile.snippet" && -s "${d}/README.md" ]] && pass "S1 $1 has a snippet and a README" || fail "S1 $1" "one is missing"
  [[ "$(grep -E '^USER ' "${d}/Dockerfile.snippet" | tail -n1)" == "USER agent" ]] && pass "S2 $1 ends on USER agent" || fail "S2 $1" "last USER is not agent"
  while read -r src; do [[ -e "$2/${src}" ]] || missing+=" ${src}"; done \
    < <(grep -E '^COPY ' "${d}/Dockerfile.snippet" | awk '{ for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i }')
  [[ -z "$missing" ]] && pass "S3 $1 COPYs only files that exist" || fail "S3 $1" "missing:${missing}"
}
_snippet beads "${REPO}/examples/beads"
_snippet dev-tools "$REPO"
_snip="${REPO}/examples/beads/Dockerfile.snippet"
[[ "$(grep -cE '^ARG BEADS_SHA256_(AMD64|ARM64)=[0-9a-f]{64}$' "$_snip")" == 2 ]] && grep -qF 'sha256sum -c -' "$_snip" \
  && pass "S4 beads checks a pinned sha256 for amd64 and arm64" || fail "S4 beads checksum" "not two pinned sums and a check"
for l in 'COPY --chmod=0755 bd-wrapper.sh /usr/local/bin/bd' \
         'COPY --chmod=0555 init.d/40-beads /etc/rip-cage/init.d/40-beads' \
         'RUN install -d -m 0755 /etc/claude-code /etc/claude-code/managed-settings.d' \
         'COPY --chmod=0644 claude-hooks.json /etc/claude-code/managed-settings.d/40-beads.json' \
         'COPY --chmod=0755 beads-smoke.sh /usr/local/lib/rip-cage/recipe-tests/beads-smoke.sh'; do
  grep -qxF -- "$l" "$_snip" && pass "S5 beads has: ${l}" || fail "S5 beads snippet" "line missing: $l"
done
jq -e '[.hooks.SessionStart, .hooks.PreCompact | .[0].hooks[0].command] | length == 2 and all(test("bd prime"))' \
  "${REPO}/examples/beads/claude-hooks.json" >/dev/null 2>&1 \
  && pass "S6 the Claude Code drop-in runs bd prime at session start and before compaction" || fail "S6 claude-hooks.json" "not the two hooks"

# --- H: the hook ------------------------------------------------------------------------
[[ -x "$HOOK" ]] && bash -n "$HOOK" && pass "H1 hook is executable and parses" || fail "H1 hook" "not executable, or bash -n failed"
mkdir "${WORK}/bin"
cat > "${WORK}/bin/bd" <<'STUB'
#!/usr/bin/env bash
echo "$* mode=${BEADS_DOLT_SERVER_MODE:-} host=${BEADS_DOLT_SERVER_HOST:-}" >> "$STUB_LOG"
exit "${STUB_RC:-0}"
STUB
chmod +x "${WORK}/bin/bd"
# _hook METADATA|none [STUB_RC] -> runs the hook; sets OUT, RC, LOG, WS.
_hook() {
  WS="$(mktemp -d "${WORK}/ws-XXXXXX")"
  [[ "$1" == none ]] || { mkdir -m 0750 "${WS}/.beads"; printf '%s\n' "$1" > "${WS}/.beads/metadata.json"; }
  : > "${WORK}/log"; RC=0
  OUT=$(env -u BEADS_DOLT_SERVER_MODE -u BEADS_DOLT_SERVER_HOST PATH="${WORK}/bin:$PATH" STUB_LOG="${WORK}/log" \
    STUB_RC="${2:-0}" RC_WORKSPACE="$WS" "$HOOK" </dev/null 2>&1) || RC=$?
  LOG=$(cat "${WORK}/log")
}
_hook none
[[ $RC -eq 0 && -z "$LOG" && "$OUT" == *skipping* ]] && pass "H2 no .beads/: bd is not run" || fail "H2" "exit ${RC}: ${OUT} / ${LOG}"
_hook '{"dolt_mode":"embedded"}'
[[ $RC -eq 0 && "$LOG" == "prime mode= host=" && "$OUT" == *ready* ]] && pass "H3 embedded: bd prime, no server variables" || fail "H3" "exit ${RC}: ${OUT} / ${LOG}"
[[ "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "${WS}/.beads")" == 0o700 ]] \
  && pass "H4 .beads/ is set to 0700" || fail "H4 mode" "not 0700"
_hook '{"dolt_mode":"server"}'
[[ $RC -eq 0 && "$LOG" == "prime mode=1 host=host.microsandbox.internal" ]] && pass "H5 server mode: bd gets the host server's variables" || fail "H5" "exit ${RC}: ${OUT} / ${LOG}"
_hook '{"dolt_mode":"embedded"}' 3
[[ $RC -eq 0 && "$OUT" == *WARNING* && "$OUT" != *ready* ]] && pass "H6 a failing bd warns and the hook exits 0" || fail "H6" "exit ${RC}: ${OUT}"

# --- D: rc doctor on a cage with .beads/ and no bd --------------------------------------
_fn() { awk -v f="^$1\\\\(\\\\)" '$0 ~ f { on = 1 } on { print } on && /^}$/ { exit }' "${REPO}/cli/doctor.sh"; }
eval "$(_fn _doctor_status_leg)"
eval "$(_fn _cage_lacks_bd)"
eval "$(_fn _doctor_format_workspace_resolution_probe)"
_rc_sanitize() { printf '%s' "$1"; }
CAGE_HAS_BD=0   # 0 no, 1 yes, broken = the exec fails
BD_STATUS_RC=0
GIT_STATUS_RC=0
_msb_exec() {
  case "$*" in
    *"command -v bd"*) case "$CAGE_HAS_BD" in 0) echo no-bd ;; 1) echo has-bd ;; *) return 1 ;; esac ;;
    *"bd status") echo "bd says ${BD_STATUS_RC}"; return "$BD_STATUS_RC" ;;
    *"git status") echo "git says ${GIT_STATUS_RC}"; return "$GIT_STATUS_RC" ;;
    *) return 0 ;;
  esac
}
_out=$(_doctor_format_workspace_resolution_probe c)
[[ "$_out" == OK* && "$_out" == *"no bd"*"examples/beads"* ]] && pass "D1 no bd in the image is a skip that names the recipe" || fail "D1" "$_out"
GIT_STATUS_RC=1
_out=$(_doctor_format_workspace_resolution_probe c)
[[ "$_out" == FAIL*"git status failed"* && "$_out" != *BEADS_VERSION* ]] && pass "D5 a git failure is not blamed on bd" || fail "D5" "$_out"
GIT_STATUS_RC=0
CAGE_HAS_BD=1; BD_STATUS_RC=1
_out=$(_doctor_format_workspace_resolution_probe c)
[[ "$_out" == FAIL*BEADS_VERSION* ]] && pass "D2 a bd that cannot read the store still fails and names the version fix" || fail "D2" "$_out"
BD_STATUS_RC=0
_out=$(_doctor_format_workspace_resolution_probe c)
[[ "$_out" == "OK — bd status OK"* ]] && pass "D3 a bd that reads the store is OK" || fail "D3" "$_out"

CAGE_HAS_BD=broken; BD_STATUS_RC=1
_out=$(_doctor_format_workspace_resolution_probe c)
[[ "$_out" == FAIL* ]] && pass "D4 a failed question about bd is not read as no bd" || fail "D4" "$_out"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

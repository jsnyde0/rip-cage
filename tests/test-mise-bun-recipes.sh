#!/usr/bin/env bash
# tests/test-mise-bun-recipes.sh -- mise and bun live in examples/mise and examples/bun,
# not in the base image (rip-cage-0xm8.4). Host-only.
#
#   A   no instruction under cage/ installs, configures or names mise or bun, and
#       the shipped template's mise volume row is commented out.
#   S   each snippet ends on USER agent and COPYs only files that sit beside it; the
#       mise one pins /workspace as the trusted path and installs the hook 0555.
#   H   the 05-mise hook, run against a scratch workspace with a stub mise: which files
#       trigger it, where it runs, that a failed install warns and exits 0, and that a
#       file mise ignores warns instead of claiming an install. Which files real mise
#       reads is not proven here: the live e2e covers .nvmrc and packageManager.
#   R   the A check goes red on a Dockerfile that installs mise again.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="${REPO}/examples/mise/init.d/05-mise"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-mise-recipe-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# --- A: absent from the base ------------------------------------------------------------
# _named FILE... -> lines naming mise or bun outside a # comment.
_named() { grep -HnwiE 'mise|bun|MISE_[A-Z_]+|BUN_[A-Z_]+' "$@" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#'; }
_base=("${REPO}/cage/Dockerfile" "${REPO}/cage/init/init-rip-cage.sh" "${REPO}/cage/boot/boot.json"
       "${REPO}/cage/agent/zshrc" "${REPO}/cage/agent/settings.json" "${REPO}/cage/floor/floor-probe.sh")
for f in "${_base[@]}"; do [[ -s "$f" ]] || fail "A0 subject" "missing or empty: $f"; done
_hits=$(_named "${_base[@]}")
[[ -z "$_hits" ]] && pass "A1 no base file names mise or bun outside a comment" || fail "A1 base names them" "$_hits"
_hits=$(grep -nE '^[[:space:]]*-[[:space:]]*named:.*mise' "${REPO}/share/rip-cage/cage.yaml.template")
[[ -z "$_hits" ]] && pass "A2 the template's mise volume row is commented out" || fail "A2 template" "$_hits"

{ cat "${REPO}/cage/Dockerfile"; echo 'RUN curl -fsSL https://mise.run | sh'; } > "${WORK}/Dockerfile"
[[ -n "$(_named "${WORK}/Dockerfile")" ]] && pass "R1 a mise install put back is caught" || fail "R1" "not caught"

# --- S: the snippets --------------------------------------------------------------------
for r in mise bun; do
  d="${REPO}/examples/${r}"
  [[ -s "${d}/Dockerfile.snippet" && -s "${d}/README.md" ]] && pass "S1 ${r} has a snippet and a README" || fail "S1 ${r}" "one is missing"
  [[ "$(grep -E '^USER ' "${d}/Dockerfile.snippet" | tail -n1)" == "USER agent" ]] && pass "S2 ${r} ends on USER agent" || fail "S2 ${r}" "last USER is not agent"
  _missing=""
  while read -r src; do [[ -e "${d}/${src}" ]] || _missing+=" ${src}"; done \
    < <(grep -E '^COPY ' "${d}/Dockerfile.snippet" | awk '{ for (i = 2; i < NF; i++) if ($i !~ /^--/) print $i }')
  [[ -z "$_missing" ]] && pass "S3 ${r} COPYs only files beside it" || fail "S3 ${r}" "missing:${_missing}"
done
_snip="${REPO}/examples/mise/Dockerfile.snippet"
[[ "$(grep -c 'MISE_TRUSTED_CONFIG_PATHS' "$_snip")" == 1 ]] && grep -qxF 'ENV MISE_TRUSTED_CONFIG_PATHS=/workspace' "$_snip" \
  && pass "S4 mise trusts /workspace and nothing else" || fail "S4 trusted path" "not exactly ENV MISE_TRUSTED_CONFIG_PATHS=/workspace"
grep -qxF 'COPY --chmod=0555 init.d/05-mise /etc/rip-cage/init.d/05-mise' "$_snip" \
  && pass "S5 the hook is installed 0555" || fail "S5 hook COPY" "line missing"
for l in 'COPY boot-fragment.json /tmp/mise-boot.json' \
         'RUN rc-boot-merge /tmp/mise-boot.json && rm -f /tmp/mise-boot.json' \
         'COPY --chmod=0755 smoke.sh /usr/local/lib/rip-cage/recipe-tests/mise-smoke.sh'; do
  grep -qxF "$l" "$_snip" && pass "S7 mise has: ${l}" || fail "S7 mise snippet" "line missing: $l"
done
grep -qF 'mise activate zsh)' "$_snip" && pass "S8 mise is activated in zsh" || fail "S8 activation" "line missing"
_node_block() { sed -n '/^# Node 22 LTS/,/fetch-retry-maxtimeout/p' "${REPO}/examples/$1/Dockerfile.snippet"; }
[[ -n "$(_node_block bun)" && "$(_node_block bun)" == "$(_node_block claude)" ]] \
  && pass "S6 bun's node block is byte-identical to claude's" || fail "S6 bun node block" "differs"

# --- H: the hook ------------------------------------------------------------------------
[[ -x "$HOOK" ]] && bash -n "$HOOK" && pass "H1 hook is executable and parses" || fail "H1 hook" "not executable, or bash -n failed"
mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/mise" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = ls ]; then [ -n "${STUB_NONE:-}" ] || echo "tool 1.0"; exit "${STUB_RC:-0}"; fi
echo "stub mise $* in $PWD"
exit "${STUB_RC:-0}"
STUB
chmod +x "${WORK}/bin/mise"
# _hook FILE CONTENT [STUB_RC] -> runs the hook on a workspace holding FILE; sets OUT, RC.
_hook() {
  WS="$(mktemp -d "${WORK}/ws-XXXXXX")"
  [[ -z "$1" ]] || printf '%s\n' "$2" > "${WS}/$1"
  RC=0
  OUT=$(PATH="${WORK}/bin:$PATH" RC_WORKSPACE="$WS" STUB_RC="${3:-0}" "$HOOK" </dev/null 2>&1) || RC=$?
}
for f in .mise.toml mise.toml .tool-versions .nvmrc .node-version .python-version .ruby-version rust-toolchain.toml go.mod; do
  _hook "$f" x
  [[ $RC -eq 0 && "$OUT" == *"stub mise install in ${WS}"* && "$OUT" == *"mise install complete"* ]] \
    && pass "H2 ${f} runs mise install in the workspace" || fail "H2 ${f}" "exit ${RC}: ${OUT}"
done
for j in '{"packageManager":"yarn@1.22.22"}' '{"engines":{"node":"20"}}'; do
  _hook package.json "$j"
  [[ $RC -eq 0 && "$OUT" == *"stub mise install"* ]] && pass "H3 package.json ${j} runs it" || fail "H3 ${j}" "exit ${RC}: ${OUT}"
done
for j in '{"name":"x"}' 'not json'; do
  _hook package.json "$j"
  [[ $RC -eq 0 && "$OUT" != *"stub mise"* && "$OUT" == *skipping* ]] && pass "H4 package.json ${j} is skipped" || fail "H4 ${j}" "exit ${RC}: ${OUT}"
done
_hook "" ""
[[ $RC -eq 0 && "$OUT" != *"stub mise"* && "$OUT" == *skipping* ]] && pass "H5 a workspace with no tool file is skipped" || fail "H5" "exit ${RC}: ${OUT}"
_hook .nvmrc 20 7
[[ $RC -eq 0 && "$OUT" == *"WARNING: mise install failed"* && "$OUT" != *complete* ]] \
  && pass "H6 a failed install warns and exits 0" || fail "H6" "exit ${RC}: ${OUT}"

STUB_NONE=1 _hook go.mod x
[[ $RC -eq 0 && "$OUT" == *"WARNING: mise reads no tool version"* && "$OUT" != *"stub mise install"* && "$OUT" != *complete* ]] \
  && pass "H7 a file mise ignores warns and claims no install" || fail "H7" "exit ${RC}: ${OUT}"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

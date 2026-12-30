#!/usr/bin/env bash
# tests/test-argv-ratchet.sh -- rip-cage-vgtv.7: a launch argument rc adds must
# be named in docs/reference/config.md's list ("What `rc up` adds to the `msb
# create` argv"), or the host gate goes red naming it. ADR-005 D12's test is
# "can the person see it in a file"; this is the ratchet that keeps the answer
# yes. It reads the LIVE argv (the real cmd_up behind the fake msb, empty HOME
# and populated HOME), never the recorded golden snapshots, so an argument added
# to cli/ is named before anyone re-records.
#
#   A1  the list parses clean: every Kind is floor, mechanic or `default <bead>`
#       (a default entry without a bead fails), a D5 row is `default`, and an
#       entry mounting an ADR-027 D5 projection guest path is `default` whatever
#       its D5 column says (tests/lib/config-list-match.py)
#   A2  every token of the four live argvs (empty HOME, populated HOME, the full
#       scenario that lights --port/--cpus/--memory/--replace, a host-tool
#       declaration, a nested repo and protected names, and its --dry-run argv)
#       matches a row: an added -v/-e/--label/flag, or a deleted row whose
#       argument still appears, is a MISS naming it; an identical argument twice,
#       or a second one for a row naming one, is a DUP; a D5 projection mount no
#       `default <bead>` row names is a KIND error. A2c checks the full scenario
#       holds each optional branch, so it cannot go vacuous
#   A3  fixture honesty: a host condition cli/ spells in code (a ${HOME}, ~ or
#       $XDG_* path, an absolute path in a file test, an /etc read on a guard
#       line, a git config key) has a fixture line in test-up-run-args-e2e.sh's
#       populated HOME, or an EXEMPT reason; and a place cli/ appends a launch
#       argument is named by a row, whatever condition guards it. A text scan of
#       common spellings, not a proof: tests/lib/home-fixture-check.py lists its
#       LIMITS, and A2's live argv is the backstop
#   A4  negative controls: A3 goes red on a synthetic cli/ naming an unplanted
#       path; A1 goes red on a synthetic relabelled D5 row (the six mutation
#       runs on the real tree are recorded on the bead)
#   A5  every mount a floor row names comes from the host path the row is about
#       (rip-cage-yw9a): a git piece from the same path in the mounted repo, a
#       hidden repo and a protected file from rc's empty placeholders. Read off
#       the live argvs, and off the cover functions over a repo that lights
#       every floor .git row (linked worktree, submodule, config.worktree)
#   A6  negative controls for A3's wider conditions and for A5
#
# Host-only; needs uv and the fake docker+msb the e2e test already uses.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
MATCH="${SCRIPT_DIR}/lib/config-list-match.py"
HOMECHECK="${SCRIPT_DIR}/lib/home-fixture-check.py"
LIST="${REPO_ROOT}/docs/reference/config.md"
E2E="${SCRIPT_DIR}/test-up-run-args-e2e.sh"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 -- $2"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-argv-ratchet-XXXXXX")
trap 'rm -rf "$T"' EXIT

OUT="" EX=0
run_py() { # SCRIPT ARGS...
  local _s="$1"; shift
  OUT=$(uv run --no-project python -I "$_s" "$@" 2>&1)
  EX=$?
}

echo "=== A1: the list parses clean ==="
run_py "$MATCH" --list "$LIST"
if [[ "$EX" -eq 0 && "$OUT" != *"LIST-ERROR"* ]]; then pass "A1 config.md list: Kinds valid, D5 rows default, no bare default"; else fail "A1 (ex=${EX})" "$OUT"; fi

echo "=== A2: every token of the live argv is named in the list ==="
mkdir -p "$T/dump"
RC_ARGV_DUMP_DIR="$T/dump" bash "$E2E" >"$T/e2e.out" 2>&1
_dumps_ok=true
for _d in empty-home populated-home full dry-run; do [[ -s "$T/dump/${_d}.argv" ]] || _dumps_ok=false; done
if [[ "$_dumps_ok" == true ]]; then
  run_py "$MATCH" --list "$LIST" --argv "$T/dump/empty-home.argv" --argv "$T/dump/populated-home.argv" --argv "$T/dump/full.argv" --argv "$T/dump/dry-run.argv"
  if [[ "$EX" -eq 0 && "$OUT" == *"0 misses"* && "$OUT" != *"MISS"* && "$OUT" != *"DUP"* && "$OUT" != *"KIND"* ]]; then
    pass "A2 zero misses, duplicates and kind errors over the live empty-HOME, populated-HOME, full-scenario and --dry-run argv"
  else
    fail "A2 (ex=${EX})" "$(printf '%s\n' "$OUT" | sed -e "s|$T/dump/||g")
An rc-added argument above is not named in docs/reference/config.md: add a row (Kind floor, mechanic or default <bead>), or remove the argument."
  fi
  _n=$(grep -c '' "$T/dump/populated-home.argv")
  if [[ "$_n" -ge 40 ]]; then pass "A2b the live populated argv has ${_n} lines (not vacuous)"; else fail "A2b" "live populated argv has ${_n} lines"; fi
  _absent=""
  for _w in "-p" "--cpus=2" "--memory=2G" "--replace" "--vsock" "--tmpfs" "--mount-file" "rc.state-dir=" ":/workspace/nested-repo:ro" \
    ":/workspace/.claude" ":/workspace/.claude/settings.json:ro" ":/workspace/.claude/settings.local.json:ro" \
    ":/workspace/.mcp.json:ro" ":/workspace/.pi:ro" ":/workspace/.vscode:ro" ":/workspace/.mise.toml:ro"; do
    grep -qF -- "$_w" "$T/dump/full.argv" || _absent+=" [full.argv lacks $_w]"
  done
  for _w in "-p" "--cpus=2" "--vsock" "--tmpfs" "--mount-file" "--replace"; do
    grep -qxF -- "$_w" "$T/dump/dry-run.argv" || _absent+=" [dry-run.argv lacks $_w]"
  done
  if [[ -z "$_absent" ]]; then pass "A2c the full scenario and its --dry-run argv hold every optional branch"; else fail "A2c vacuous scenario" "$_absent"; fi
else
  fail "A2 live argv captured" "test-up-run-args-e2e.sh wrote no dump of: $(for _d in empty-home populated-home full dry-run; do [[ -s "$T/dump/${_d}.argv" ]] || printf '%s ' "$_d"; done): $(tail -5 "$T/e2e.out")"
fi

echo "=== A3: the populated-HOME fixture plants every host path cli/ tests ==="
run_py "$HOMECHECK" --cli "${REPO_ROOT}/cli" --fixture "$E2E" --list "$LIST"
if [[ "$EX" -eq 0 ]]; then pass "A3 ${OUT##*$'\n'}"; else fail "A3 (ex=${EX})" "$OUT"; fi

echo "=== A4: negative controls ==="
mkdir -p "$T/cli"
# shellcheck disable=SC2016  # literal text of a synthetic cli/ file
printf '%s\n' '_x() { [[ -e "${HOME}/.zz-unplanted/thing" ]] && args+=(-v a:b); }' > "$T/cli/a.sh"
run_py "$HOMECHECK" --cli "$T/cli" --fixture "$E2E"
if [[ "$EX" -ne 0 && "$OUT" == *"NO-FIXTURE-LINE"*".zz-unplanted/thing"* ]]; then pass "A4a an unplanted \${HOME} path in cli/ is named"; else fail "A4a (ex=${EX})" "$OUT"; fi
# shellcheck disable=SC2016
printf '%s\n' '# a comment naming ${HOME}/.zz-comment is not code' > "$T/cli/a.sh"
run_py "$HOMECHECK" --cli "$T/cli" --fixture "$E2E"
if [[ "$EX" -eq 0 ]]; then pass "A4b a comment naming a path is not code"; else fail "A4b (ex=${EX})" "$OUT"; fi
# shellcheck disable=SC2016
{ printf '%s\n' '## What `rc up` adds to the `msb create` argv' '' '| Token | Kind | D5 row | When it appears |' '|---|---|---|---|' \
  '| `-v /home/agent/.rc-context/skills:ro` | mechanic | - | relabelled |'; printf '\n%s\n' '## Next'; } > "$T/relabel.md"
run_py "$MATCH" --list "$T/relabel.md"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"/home/agent/.rc-context/skills"*"default"* ]]; then pass "A4c a D5 projection path labelled mechanic with a '-' D5 cell is refused"; else fail "A4c (ex=${EX})" "$OUT"; fi

echo "=== A5: each floor mount comes from the host path its row is about ==="
# The e2e scrub writes the fixture HOME as <TEST_HOME>.
_src_args=(--list "$LIST" --root "<TEST_HOME>/workspace=/workspace"
  --hidden-src "<TEST_HOME>/.cache/rc/hidden-repo" --cover-src "<TEST_HOME>/.cache/rc/protected-cover.*.empty")
_need=('--need-row=-v hidden:*:ro' '--need-row=--mount-file /*/{protected}:ro' '--need-row=-v [=/]*/.git/hooks:ro'
  '--need-row=-v [=/]*/.claude' '--need-row=-v [=/]*/.mcp.json:ro')
for _d in empty-home populated-home full dry-run; do
  if [[ "$_d" == full || "$_d" == dry-run ]]; then
    run_py "$HOMECHECK" "${_src_args[@]}" --sources "$T/dump/${_d}.argv" "${_need[@]}"
  else
    run_py "$HOMECHECK" "${_src_args[@]}" --sources "$T/dump/${_d}.argv"
  fi
  if [[ "$EX" -eq 0 ]]; then pass "A5a ${_d}: ${OUT##*$'\n'}"; else fail "A5a ${_d} (ex=${EX})" "$OUT"; fi
done
# A repo with every git piece rc covers, laid out by hand.
S="$T/src"
for _g in "$S/.git" "$S/.git/modules/sub"; do
  mkdir -p "$_g/objects" "$_g/info" "$_g/hooks" "$_g/worktrees/wt"
  printf '[extensions]\n\tworktreeConfig = true\n' > "$_g/config"
  echo "ref: refs/heads/main" > "$_g/HEAD"
  echo "." > "$_g/commondir"; echo "../.." > "$_g/worktrees/wt/commondir"
  : > "$_g/config.worktree"; : > "$_g/worktrees/wt/config.worktree"
done
mkdir -p "$S/sub"; echo "gitdir: ../.git/modules/sub" > "$S/sub/.git"
printf 'mounts:\n  - "%s:/workspace"\n' "$S" > "$T/covers.yaml"
_covers() (
  # shellcheck source=/dev/null
  source "${REPO_ROOT}/cli/lib/protected_paths.sh"
  _git_exec_covers "$T/covers.yaml" "$(printf '%s\t/workspace\trw' "$S")" "" \
    && _git_exec_ro_covers "$S/.git" /workspace/.git-main
)
_covers > "$T/covers.argv" 2>"$T/covers.err"
_ex=$?
run_py "$HOMECHECK" --list "$LIST" --sources "$T/covers.argv" --need-git-rows --root "$S=/workspace" --root "$S/.git=/workspace/.git-main"
if [[ "$_ex" -eq 0 && "$EX" -eq 0 ]]; then pass "A5b cover functions: ${OUT##*$'\n'}"; else fail "A5b (covers ex=${_ex}, check ex=${EX})" "$OUT $(cat "$T/covers.err")"; fi

echo "=== A6: negative controls for the wider conditions and the sources ==="
# want_named ID NEEDLE LINE -- a cli/ holding LINE goes red naming NEEDLE.
want_named() {
  printf '%s\n' "$3" > "$T/cli/a.sh"
  run_py "$HOMECHECK" --cli "$T/cli" --fixture "$E2E" --list "$LIST"
  if [[ "$EX" -ne 0 && "$OUT" == *"$2"* ]]; then pass "$1 is named: $2"; else fail "$1 (ex=${EX}, want '$2')" "$OUT"; fi
}
# shellcheck disable=SC2016  # literal text of a synthetic cli/ file
{
  _nl=$'\\\n'   # a backslash line continuation
  _row='_UP_CREATE_FLAGS+=(-e "GIT_AUTHOR_NAME=x")'   # a named argument, so only its condition can be red
  want_named "A6a an XDG_CONFIG_HOME file test" 'NO-FIXTURE-LINE ${HOME}/.config/zz-tool/on' '[[ -f "${XDG_CONFIG_HOME:-${HOME}/.config}/zz-tool/on" ]] && '"$_row"
  want_named "A6b a git config key" 'NO-FIXTURE-LINE git config user.signingkey' '_k=$(git config --get user.signingkey 2>/dev/null) && '"$_row"
  want_named "A6c an /etc file test" 'NO-FIXTURE-LINE /etc/zz-host' '[[ -r /etc/zz-host ]] && '"$_row"
  want_named "A6d a ~ path" 'NO-FIXTURE-LINE ${HOME}/.zz-tilde' '[[ -e ~/.zz-tilde ]] && '"$_row"
  want_named "A6e an argument behind an env variable" 'UNNAMED-ARG -e ZZ_NEW=1' '[[ -n "${ZZ:-}" ]] && _UP_CREATE_FLAGS+=(-e "ZZ_NEW=1")'
  want_named "A6f an argument behind a workspace file" 'UNNAMED-ARG -v /home/agent/.zz:ro' '[[ -f "${_path}/.zz" ]] && _UP_CREATE_FLAGS+=(-v "${_path}/.zz:/home/agent/.zz:ro")'
  want_named "A6g an all-variable argument" 'OPAQUE-SITE a.sh: _UP_CREATE_FLAGS+=("${_zz[@]}")' '_UP_CREATE_FLAGS+=("${_zz[@]}")'
  # Spellings the review of 36d23ba planted, one control per kind.
  want_named "A6i a new file in rc's own config dir" 'NO-FIXTURE-LINE ${HOME}/.config/rip-cage/zz-on' '[[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/rip-cage/zz-on" ]] && '"$_row"
  want_named "A6j a computed env name" 'OPAQUE-SITE a.sh: _UP_CREATE_FLAGS+=(-e "${_k}=1")' '[[ -n "${ZZ:-}" ]] && _UP_CREATE_FLAGS+=(-e "${_k}=1")'
  want_named "A6k a computed guest path" 'OPAQUE-SITE a.sh: _UP_CREATE_FLAGS+=(-v "${_s}:/workspace/${_n}")' '[[ -n "${ZZ:-}" ]] && _UP_CREATE_FLAGS+=(-v "${_s}:/workspace/${_n}")'
  want_named "A6l an append by index" 'OPAQUE-SITE a.sh: _UP_CREATE_FLAGS[${#_UP_CREATE_FLAGS[@]}]=-e' '[[ -n "${ZZ:-}" ]] && { _UP_CREATE_FLAGS[${#_UP_CREATE_FLAGS[@]}]=-e; }'
  want_named "A6m \"\$HOME\"/" 'NO-FIXTURE-LINE ${HOME}/.zz-a' '[[ -f "$HOME"/.zz-a ]] && '"$_row"
  want_named "A6n \${HOME:-}/" 'NO-FIXTURE-LINE ${HOME}/.zz-b' '[[ -f "${HOME:-}/.zz-b" ]] && '"$_row"
  want_named "A6o \${HOME%/}/" 'NO-FIXTURE-LINE ${HOME}/.zz-c' '[[ -f ${HOME%/}/.zz-c ]] && '"$_row"
  want_named "A6x \$HOME as another expansion's default" 'NO-FIXTURE-LINE ${HOME}/.zz-d' '[[ -f "${RC_ZZ_DIR:-$HOME}/.zz-d" ]] && '"$_row"
  want_named "A6y \${HOME} as another expansion's default" 'NO-FIXTURE-LINE ${HOME}/.zz-e' '[[ -f "${RC_ZZ_DIR:-${HOME}}/.zz-e" ]] && '"$_row"
  want_named "A6p an option between git and config" 'NO-FIXTURE-LINE git config user.signingkey' 'git --no-pager config --get user.signingkey >/dev/null && '"$_row"
  want_named "A6q the whole git config" 'NO-FIXTURE-LINE git config --list' "git config --list | grep '^user.signingkey=' >/dev/null && $_row"
  want_named "A6r a repo-file key read from the host's config" 'NO-FIXTURE-LINE git config extensions.worktreeConfig' 'git config --global --get extensions.worktreeConfig >/dev/null && '"$_row"
  want_named "A6s a git call over two lines" 'NO-FIXTURE-LINE git config user.signingkey  ('"$T"'/cli/a.sh:2)' $'\n''git '"$_nl"'  config --get user.signingkey >/dev/null && '"$_row"
  want_named "A6t stat on an /etc path" 'NO-FIXTURE-LINE /etc/zz-host' 'stat /etc/zz-host >/dev/null 2>&1 && '"$_row"
  want_named "A6u grep on an /etc path" 'NO-FIXTURE-LINE /etc/zz-host' 'grep -q on /etc/zz-host && '"$_row"
  want_named "A6w a host file test after a guest command" 'NO-FIXTURE-LINE /etc/zz-host' '_msb_exec "$n" -- true '"$_nl"'  && [[ -e /etc/zz-host ]] && '"$_row"
  want_named "A6v a file test over two lines" 'NO-FIXTURE-LINE /etc/zz-host' '[[ -e '"$_nl"'/etc/zz-host ]] && '"$_row"
}
sed -e 's|^<TEST_HOME>/workspace/.git/hooks:|<TEST_HOME>/.zz-hooks:|' "$T/dump/full.argv" > "$T/moved.argv"
run_py "$HOMECHECK" "${_src_args[@]}" --sources "$T/moved.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"FLOOR-SOURCE -v /workspace/.git/hooks:ro"*"<TEST_HOME>/.zz-hooks"* ]]; then pass "A6h a floor row fed from another host path is named"; else fail "A6h (ex=${EX})" "$OUT"; fi

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
exit "$FAILURES"

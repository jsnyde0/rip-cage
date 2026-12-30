#!/usr/bin/env bash
# Verification tests for git worktree support in rc (bead rip-cage-tvx)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
# rc is now a thin shim (rip-cage-gto1 decomposition) -- the worktree-detection
# source text this test greps/awks over lives in cli/up.sh (cmd_up), with one
# check (gitfile cleanup) against cli/down_destroy.sh (cmd_destroy), in that
# relative order (matches the pre-split monolith's cmd_up-before-cmd_destroy
# ordering, which a couple of these checks assert on).
_RC_ALL_SOURCE="$(mktemp)"
trap 'rm -f "$_RC_ALL_SOURCE"' EXIT
cat "${REPO_ROOT}/cli/up.sh" "${REPO_ROOT}/cli/down_destroy.sh" > "$_RC_ALL_SOURCE" 2>/dev/null
RC_FILE="$_RC_ALL_SOURCE"

pass_count=0
fail_count=0

check() {
  local desc="$1"
  local result="$2"
  local num=$(( pass_count + fail_count + 1 ))
  if [[ "$result" == "true" ]]; then
    echo "PASS [$num] $desc"
    pass_count=$(( pass_count + 1 ))
  else
    echo "FAIL [$num] $desc"
    fail_count=$(( fail_count + 1 ))
  fi
}

grep_check() {
  grep -q "$1" "$RC_FILE" 2>/dev/null && echo true || echo false
}

# Test 1: Worktree detection block exists
check "Worktree detection block present (wt_detected variable)" \
  "$(grep_check 'wt_detected=false')"

# Test 2: Reads .git file and extracts gitdir: line
check "Reads .git file for gitdir line" \
  "$(grep_check 'gitdir_line.*cat.*\.git')"

# Test 3: Control character rejection for gitdir content
check "Rejects control characters in .git file content" \
  "$(grep_check 'host_gitdir.*cntrl')"

# Test 4: Distinguishes worktrees from submodules (checks for /worktrees/ path)
check "Distinguishes worktrees from submodules via /worktrees/ path" \
  "$(grep_check '"/worktrees/"')"

# Test 5 (RETIRED, rip-cage-ely4.9 / ADR-003-agent-friendly-cli.md D3): used to
# assert cmd_up validated the main .git dir against the allowed roots via
# _path_under_allowed_roots. That guard is deleted whole (mounts are explicit
# lines now) -- cli/up.sh's resolved_git_dir is realpath'd and used directly,
# with no allowed-roots check left to assert on.

# Test 6: Sets wt_name from basename of gitdir
check "Sets wt_name from basename of host_gitdir" \
  "$(grep_check 'wt_name.*basename.*host_gitdir')"

# Behavioural fixture (shape: test-worktree-gitdir-validity.sh): real rc, fake
# docker + msb, genuine worktrees.
# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
T=$(_host_scratch_mktemp_d rc-wt-support) && T=$(cd "$T" && pwd -P) || exit 1
FAKE_BIN=$(fake_runtime_bin)
trap 'rm -rf "$_RC_ALL_SOURCE" "$T" "$FAKE_BIN"' EXIT
_git() { git -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
MAIN="${T}/main"; WS="${T}/wt"; WS_R="${T}/wt-redir"
_git init "$MAIN"; _git -C "$MAIN" commit --allow-empty -m init
_git -C "$MAIN" worktree add "$WS" -b wt
_git -C "$MAIN" worktree add "$WS_R" -b wt-redir
mkdir -p "${T}/home" "$MAIN/.git/hooks" "$MAIN/.beads" "$WS_R/.beads" "${T}/shared/.beads"
echo '{}' > "${T}/shared/.beads/metadata.json"
echo '../shared/.beads' > "$WS_R/.beads/redirect"
echo '[{"reference":"wt:test"}]' > "${T}/images.json"

# _rc_up WS [rc up flags] -> OUT (stdout), ARGV (the dry run's msb create line)
_rc_up() {
  local _ws="$1"; shift
  printf 'image: wt:test\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\nnetwork:\n  policy: none\n' "$_ws" > "${T}/cage.yaml"
  OUT=$(HOME="${T}/home" XDG_CONFIG_HOME="${T}/home/.config" XDG_STATE_HOME="${T}/home/.state" \
    FAKE_MSB_IMAGE_LIST_FILE="${T}/images.json" RC_CAGE_CONF="${T}/cage.yaml" PATH="${FAKE_BIN}:${PATH}" \
    bash "${REPO_ROOT}/rc" up "$@" "$_ws" 2>/dev/null </dev/null)
  ARGV=$(grep '^Would run: msb create' <<<"$OUT")
}
# _wt_json ACTION -- OUT is that action's JSON object, naming the worktree
_wt_json() {
  jq -e --arg a "$1" --arg g "$MAIN/.git" \
    '.action == $a and .worktree == {name: "wt", main_git_dir: $g}' <<<"$OUT" >/dev/null 2>&1 && echo true || echo false
}

# Test 7: Dry-run JSON includes worktree metadata
_rc_up "$WS" --dry-run --output json
check "Dry-run JSON includes worktree metadata when wt_detected" "$(_wt_json would_create)"

# Test 8: Dry-run text output mentions worktree mount
check "Dry-run text output mentions worktree when wt_detected" \
  "$(grep_check 'Would mount worktree')"

# Test 9 (RETIRED): the gitfile write is driven by test-hidden-repo-converge.sh
# "R3 control: a create writes the gitfile".

# Test 10: Uses umask 077 for gitfile creation
check "Uses umask 077 for gitfile creation" \
  "$(grep_check 'umask 077')"

# Test 11: Mounts main .git/ at /workspace/.git-main
check "Mounts main .git/ at /workspace/.git-main" \
  "$(grep_check 'wt_main_git}:/workspace/\.git-main")')"

# Test 12 (RETIRED): test-git-config-cover.sh G17 requires exactly one
# /workspace/.git:ro mount, rc's own.

# Test 13 (RETIRED): test-git-config-cover.sh G17 requires main .git/hooks ro at
# /workspace/.git-main/hooks.

# Test 14: the hooks cover nests inside .git-main, so it must follow it in argv
# or the outer mount lands on top of it.
_rc_up "$WS" --dry-run
check "Nested hooks mount added after the .git-main mount it nests inside" \
  "$([[ "$ARGV" == *"${MAIN}/.git:/workspace/.git-main "*"/workspace/.git-main/hooks:ro"* ]] && echo true || echo false)"

# Test 15: _up_prepare_create_mounts adds the worktree mounts and NO
# .rc-context projection row. It used to be an ordering check (worktree mounts
# before the generic skills/commands/agents block); that block moved into the
# cage config's rows (rip-cage-1spv), so the invariant is now its absence.
mounts_fn=$(awk '/^_up_prepare_create_mounts\(\)/,/^}/ { print NR": "$0 }' "$RC_FILE")
wt_line=$(echo "$mounts_fn" | grep 'wt_main_git}:/workspace/\.git-main")' | head -1 | cut -d: -f1)
projection_line=$(echo "$mounts_fn" | grep -v '^[0-9]*: *#' | grep '\.rc-context' | head -1 | cut -d: -f1)
if [[ -n "$wt_line" && -z "$projection_line" ]]; then
  check "Worktree mounts present; _up_prepare_create_mounts adds no .rc-context projection row" "true"
else
  check "Worktree mounts present; _up_prepare_create_mounts adds no .rc-context projection row" "false"
fi

# Test 16: Creation JSON includes worktree metadata (the real create path)
_rc_up "$WS" --output json
check "Creation JSON includes worktree metadata" "$(_wt_json created)"

# Test 17: cmd_destroy cleans up gitfile
check "cmd_destroy removes ~/.cache/rc/<name>.gitfile" \
  "$(grep_check 'rm -f.*\.cache/rc.*\.gitfile')"

# Test 18 (RETIRED): test-worktree-gitdir-validity.sh "G argv mounts the real
# main .git" shows detection runs before the dry-run exit.

# Test 19: Relative gitdir resolved with realpath
check "Relative gitdir paths resolved with realpath" \
  "$(grep_check 'realpath.*path.*host_gitdir\|realpath.*host_gitdir')"

# Test 20: Syntax check passes
# shellcheck disable=SC2015  # check never fails
bash -n "$RC_FILE" 2>/dev/null && check "rc script passes bash syntax check" "true" || check "rc script passes bash syntax check" "false"

# --- Tests for bead rip-cage-yha: git_hooks_ro in worktree JSON output ---

# Test 21: git_hooks_ro is true when wt_detected == true (worktrees always mount hooks ro)
# The logic should be: true when wt_detected==true OR (.git/hooks dir exists in bind-mount mode)
check "git_hooks_ro set to true when wt_detected is true" \
  "$(grep -q 'wt_detected.*==.*true.*git_hooks_ro.*true\|git_hooks_ro=true' "$RC_FILE" && \
     grep -q 'git_hooks_ro=true' <<<"$(grep -A5 'wt_detected.*==.*true' "$RC_FILE")" && echo true || echo false)"

# Test 22: _up_json_output helper includes git_hooks_ro for worktree case
check "Worktree JSON helper includes git_hooks_ro arg" \
  "$(grep_check 'git_hooks_ro.*wt_name.*wt_main_git')"

# Test 23: every dry_run JSON emitter in cli/up.sh goes through _up_json_output,
# EXCEPT the two named legacy emitters (would_pull / would_build). Those are kept
# on purpose: cli/up.sh emits them in the old format so tests/test-pull-first.sh
# stays green, and _up_json_output cannot carry would_pull/would_build/image/message.
# A literal `dry_run: true` in a non-comment line is a direct emitter (the helper
# builds its dry_run field from $dry_run, so it never matches); the exception list is
# pinned at exactly those two, so a third bypass goes red.
wt_json_calls=$(grep -c '_up_json_output' "$RC_FILE" 2>/dev/null) || wt_json_calls=0
wt_direct_src=$(grep -E 'dry_run:[[:space:]]*true' "$RC_FILE" 2>/dev/null | grep -vE '^[[:space:]]*#')
wt_direct_dry=$(printf '%s\n' "$wt_direct_src" | grep -c .) || wt_direct_dry=0
wt_legacy_dry=$(printf '%s\n' "$wt_direct_src" | grep -cE 'would_pull|would_build') || wt_legacy_dry=0
if [[ "$wt_json_calls" -ge 6 && "$wt_direct_dry" -eq 2 && "$wt_legacy_dry" -eq 2 ]]; then
  check "Every dry_run JSON emitter goes through _up_json_output except the 2 named legacy would_pull/would_build emitters (${wt_json_calls} helper calls)" "true"
else
  check "Every dry_run JSON emitter goes through _up_json_output except the 2 named legacy emitters (helper calls ${wt_json_calls}/6+, direct dry_run emitters ${wt_direct_dry}/2, legacy-named ${wt_legacy_dry}/2)" "false"
fi

# Test 24 (RETIRED): golden-master/capture.sh case up_dry_run_json_absent_create
# pins git_hooks_ro in the non-worktree JSON.

# Test 25: git_hooks_ro computation: worktree branch sets it to true
# Check that the git_hooks_ro=true assignment is reachable when wt_detected==true
# by verifying the logic block sets true for worktrees
check "git_hooks_ro logic includes worktree case setting true" \
  "$(grep -q 'wt_detected.*==.*true' <<<"$(awk '/compute git_hooks_ro/,/Check container state/' "$RC_FILE")" && echo true || echo false)"

# ADR-007 D6: auto-redirect worktree beads to main repo when no runtime data
# Test 26: rc has an auto-redirect branch for worktrees without runtime data
check "Auto-redirects worktree .beads/ when no port file + no dolt dirs" \
  "$(grep -q 'wt_detected.*true' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

# Test 27: Auto-redirect only triggers when worktree has NO runtime dolt data
check "Auto-redirect checks for absence of dolt-server.port" \
  "$(grep -q 'dolt-server.port' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

check "Auto-redirect checks for absence of dolt/ dir" \
  "$(grep -Eq '! -d .*beads_dir.*/dolt"' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

check "Auto-redirect checks for absence of embeddeddolt/ dir" \
  "$(grep -q 'embeddeddolt' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

# Test 28 (RETIRED, rip-cage-ely4.9 / ADR-003-agent-friendly-cli.md D3): used
# to assert the auto-redirect path validated resolved_main_beads against
# the allowed roots via _path_under_allowed_roots. Both the guard and the
# function are deleted whole -- nothing left to assert on.

# Test 29: Auto-redirect uses the same mount mechanism as explicit redirect
check "Auto-redirect mounts main repo .beads/ over /workspace/.beads" \
  "$(grep -qE 'resolved_main_beads.*:/workspace/.beads' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

# Test 29b: Auto-redirect applies realpath normalization (symlink safety per ADR-003 D3)
check "Auto-redirect applies realpath to main_beads_dir" \
  "$(grep -qE 'realpath.*main_beads_dir' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

# Test 29c: Auto-redirect logs warning when main repo .beads/ is absent
check "Auto-redirect warns when main .beads/ not found" \
  "$(grep -qE 'Warning.*main repo .beads.*not found' <<<"$(awk '/Resolve beads redirect/,/Determine beads storage mode/' "$RC_FILE")" && echo true || echo false)"

# Test 29d (RETIRED, rip-cage-ely4.9 / ADR-003-agent-friendly-cli.md D3): used
# to assert a "Warning...outside the allowed roots" log line existed for the
# auto-redirect path. The allowed-roots guard (and its warning text) is
# deleted whole -- only the "main repo .beads/ not found" warning (Test 29c,
# above) remains.

# Test 30: Explicit .beads/redirect still takes precedence over the auto-redirect
_rc_up "$WS_R" --dry-run
check "Explicit .beads/redirect has precedence over the main repo .beads/" \
  "$([[ "$ARGV" == *"-v ${T}/shared/.beads:/workspace/.beads"* && "$ARGV" != *"${MAIN}/.beads:"* ]] && echo true || echo false)"

echo ""
echo "Results: ${pass_count} passed, ${fail_count} failed"
if [[ "$fail_count" -gt 0 ]]; then
  exit 1
fi

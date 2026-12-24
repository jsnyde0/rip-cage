#!/usr/bin/env bash
set -euo pipefail
PASS=0
FAIL=0
TOTAL=0

# SKIP_AUTH=1: auth/beads/git-identity checks become INFO-only (no FAIL contribution).
# Use in integration tests running without real credentials.
SKIP_AUTH="${SKIP_AUTH:-0}"

check() {
  local name="$1" result="$2" detail="${3:-}"
  TOTAL=$((TOTAL + 1))
  if [[ "$result" == "pass" ]]; then
    echo "PASS  [$TOTAL] $name${detail:+ — $detail}"
    PASS=$((PASS + 1))
  else
    echo "FAIL  [$TOTAL] $name${detail:+ — $detail}"
    FAIL=$((FAIL + 1))
  fi
}

# check_auth: like check, but when SKIP_AUTH=1, a failing result is printed as
# INFO/SKIPPED and does NOT increment FAIL.
check_auth() {
  local name="$1" result="$2" detail="${3:-}"
  if [[ "$SKIP_AUTH" == "1" && "$result" != "pass" ]]; then
    TOTAL=$((TOTAL + 1))
    echo "INFO  [$TOTAL] $name (auth-skipped)${detail:+ — $detail}"
  else
    check "$name" "$result" "$detail"
  fi
}

# info: a line that checked nothing -- a skipped check or a snapshot. Prints
# INFO, never PASS, so rc test's PASS count only counts real assertions
# (cli/test.sh parses PASS/FAIL lines alone). Keeps the [n] numbering.
info() {
  local name="$1" detail="${2:-}"
  TOTAL=$((TOTAL + 1))
  echo "INFO  [$TOTAL] $name${detail:+ — $detail}"
}

echo "=== Rip Cage Health Check ==="
echo ""

# --- User & Environment ---
echo "-- User & Environment --"

# 1-2. The "container user is agent" and "not running as root" checks LIFTED to
# the floor probe (cage/floor/floor-probe.sh, properties runtime-user and
# agent-home) — one script owns the floor list (ADR-031 D5b). The probe's version
# is strictly stronger: it also asserts $HOME is the floor user's home, which is
# what a `USER <anyone>` extension actually breaks (rip-cage-ely4.16 Q2).

# 3. /workspace is mounted
check "/workspace is mounted" "$([[ -d /workspace ]] && echo pass || echo fail)"

# 4. /workspace is writable
if touch /workspace/.rc-test-write 2>/dev/null && rm -f /workspace/.rc-test-write; then
  check "/workspace is writable" "pass"
else
  check "/workspace is writable" "fail"
fi

# 4b. Fresh shell cwd is /workspace, not /home/agent (rip-cage-2cks; guards
# rip-cage-0rng — the in-cage-observable half of rc doctor's cwd-floor check).
cwd_actual=$(pwd)
check "cwd is /workspace" "$([[ "$cwd_actual" == "/workspace" ]] && echo pass || echo fail)" "$cwd_actual"

echo ""
echo "-- Settings & Safety Stack --"

# 5. settings.json exists
check "settings.json exists" "$([[ -f ~/.claude/settings.json ]] && echo pass || echo fail)"

# 6. settings.json is valid JSON
if jq . < ~/.claude/settings.json >/dev/null 2>&1; then
  check "settings.json is valid JSON" "pass"
else
  check "settings.json is valid JSON" "fail"
fi

# 7. settings.json has bypassPermissions mode
if jq -e '.permissions.defaultMode == "bypassPermissions"' ~/.claude/settings.json >/dev/null 2>&1; then
  check "settings.json has bypassPermissions mode" "pass"
else
  check "settings.json has bypassPermissions mode" "fail"
fi

# 8. managed-settings.json — floor-lock check (name-free, ADR-027 D1/D3).
# Asserts THREE properties, all without naming any specific guard:
#   (i)   managed-settings.json file + parent dir are root-owned (write-gate floor)
#   (ii)  .hooks.PreToolUse | length > 0 in the MANAGED file (layer-placement — at least
#         one hook is wired in the root-owned layer, not merely in agent-writable settings.json)
#   (iii) agent-writable settings.json self-disable vector: if managed-settings.json is ABSENT
#         but settings.json contains a PreToolUse hook, the hook lives in the agent-writable
#         layer and the agent could remove it (self-disable vector open).
#
# Composable recipe note (rip-cage-wlwc.2.2): managed-settings.json is provisioned by the
# examples/dcg recipe (examples/claude until rip-cage-mctw), NOT baked into the base image. A cage built from the bare in-repo
# default manifest has no managed-settings.json — that is the EXPECTED state for a minimal
# cage, not an error.
#
# (rip-cage-7atw.19) The two branches below fire on OPPOSITE conditions, by design:
#   - (i)/(ii) floor-lock assertions are PRESENCE-gated: they only run (and can only
#     PASS/FAIL) when managed-settings.json exists, since they check properties OF that file.
#   - (iii) the self-disable-vector check is ABSENCE-triggered: it intentionally fires when
#     managed-settings.json is MISSING, to catch the case where PreToolUse hooks ended up
#     only in the agent-writable settings.json (a layer the agent could edit away). This is
#     not an inconsistency — presence-gated and absence-triggered are two different checks
#     covering the two failure modes (missing floor-lock properties vs. a self-disable vector
#     opened by the floor-lock's absence).
if [[ -f /etc/claude-code/managed-settings.json ]]; then
  _ms8_file_owner=$(stat -c '%U' /etc/claude-code/managed-settings.json 2>/dev/null || echo "unknown")
  _ms8_dir_owner=$(stat -c '%U' /etc/claude-code 2>/dev/null || echo "unknown")
  _ms8_hook_count=$(jq '.hooks.PreToolUse | length' /etc/claude-code/managed-settings.json 2>/dev/null || echo "0")
  if [[ "$_ms8_file_owner" != "root" ]]; then
    check "managed-settings.json floor-lock: file + dir root-owned, PreToolUse wired in managed layer (ADR-027 D1/D3)" "fail" \
      "file owner='$_ms8_file_owner' (expected root) — agent can overwrite/replace"
  elif [[ "$_ms8_dir_owner" != "root" ]]; then
    check "managed-settings.json floor-lock: file + dir root-owned, PreToolUse wired in managed layer (ADR-027 D1/D3)" "fail" \
      "dir /etc/claude-code owner='$_ms8_dir_owner' (expected root) — agent can inject new files or unlink+replace"
  elif [[ "$_ms8_hook_count" -lt 1 ]]; then
    check "managed-settings.json floor-lock: file + dir root-owned, PreToolUse wired in managed layer (ADR-027 D1/D3)" "fail" \
      "managed-settings.json is root-owned BUT .hooks.PreToolUse | length = $_ms8_hook_count (no hook in managed layer — layer-placement floor not met)"
  else
    check "managed-settings.json floor-lock: file + dir root-owned, PreToolUse wired in managed layer (ADR-027 D1/D3)" "pass" \
      "file owner=$_ms8_file_owner dir owner=$_ms8_dir_owner PreToolUse hooks=$_ms8_hook_count"
  fi
  unset _ms8_file_owner _ms8_dir_owner _ms8_hook_count
  # (iii) agent-writable-settings.json self-disable-vector check: if PreToolUse ONLY in agent-writable
  # settings.json (not in managed), the hook can be self-disabled. Managed file is present, so
  # the self-disable vector is closed via managed layer (no additional check needed here).
else
  # managed-settings.json absent — check the self-disable vector in agent-writable settings.json.
  # If ANY PreToolUse hook lives only in agent-writable settings.json, report it as a vector.
  _ms8_agent_hooks=$(jq '.hooks.PreToolUse | length' ~/.claude/settings.json 2>/dev/null || echo "0")
  if [[ "$_ms8_agent_hooks" -gt 0 ]]; then
    check "managed-settings.json floor-lock: self-disable vector (ADR-027 D3)" "fail" \
      "managed-settings.json ABSENT but PreToolUse hooks found in agent-writable settings.json — hooks live in agent-writable layer (self-disable vector open)"
  else
    TOTAL=$((TOTAL + 1))
    echo "INFO  [$TOTAL] managed-settings.json absent — CC floor-lock is a composable recipe (examples/dcg), not composed in this cage; no hooks in agent-writable settings.json (self-disable vector not applicable)"
  fi
  unset _ms8_agent_hooks
fi

# 9. settings.json denies .git/hooks writes (floor property, name-free)
if jq -e '.permissions.deny[] | select(startswith("Edit(.git/hooks"))' ~/.claude/settings.json >/dev/null 2>&1; then
  check "settings.json denies .git/hooks writes" "pass"
else
  check "settings.json denies .git/hooks writes" "fail"
fi

# Recipe-specific behavioral smoke tests have been moved to co-located recipe smoke tests
# (examples/dcg/smoke.sh, examples/ssh-bypass/smoke.sh) run by the generic name-free
# runner (run-recipe-smokes.sh) per rip-cage-wiwa (ADR-025 D2 clarification).

echo ""
echo "-- Auth --"

# 13. Auth present (API key, or OAuth token env var).
# CLAUDE_CODE_OAUTH_TOKEN is the msb --secret-injected placeholder under
# credential non-possession (ADR-031 D1/D5(a)). The credentials-file branch
# this check used to carry first is retired with the possession path that
# mounted it, no fallback (rip-cage-ely4.7.17) -- a built cage never has
# ~/.claude/.credentials.json to check for anymore, so there is nothing left
# to check FIRST; this mirrors the claude init hook's (examples/claude/init.d/10-claude) no-auth-warning logic.
if [[ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]]; then
  check_auth "Auth present" "pass" "OAuth token env"
elif [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
  check_auth "Auth present" "pass" "API key"
elif [[ -f /etc/rip-cage/release ]]; then
  # Presence gate (rip-cage-sd5r; human ruling 2026-11-30, SKIP-on-absent).
  # Inside a cage the token reaches the guest only through the config's
  # CCTOK secret and its CLAUDE_CODE_OAUTH_TOKEN env line, so neither variable
  # set means the config binds no login: a valid cage with nothing to check.
  # Bound-but-broken still fails: the env line sets the variable either way.
  echo "SKIP (no config row): Auth present — this cage's config binds no CCTOK secret (no CLAUDE_CODE_OAUTH_TOKEN, no ANTHROPIC_API_KEY); add the template's CCTOK secrets: entry and its env: line to log the cage in"
else
  check_auth "Auth present" "fail" "no ANTHROPIC_API_KEY, no CLAUDE_CODE_OAUTH_TOKEN"
fi

# 14. Token-expiry check retired with the credentials-file possession path
# (rip-cage-ely4.7.17) -- CLAUDE_CODE_OAUTH_TOKEN is an msb --secret
# placeholder with no expiry field of its own to inspect, and there is no
# other token shape left in-cage to check. Kept as an INFO line (rather
# than deleted) so the check numbering and output shape stay stable for
# anything that greps this script's output by line count.
info "Token not expired" "no expiring credentials file in-cage (non-possession, rip-cage-ely4.7.17)"

echo ""
echo "-- Git --"

# 15. git available and identity set
git_name=$(git config user.name 2>/dev/null || true)
git_email=$(git config user.email 2>/dev/null || true)
if [[ -n "$git_name" ]] && [[ -n "$git_email" ]]; then
  check_auth "git identity set" "pass" "$git_name <$git_email>"
else
  check_auth "git identity set" "fail" "name='$git_name' email='$git_email'"
fi

echo ""
echo "-- Tools --"

# 16-23. Tool availability checks (tmux removed — opt-in multiplexer, not floor; rip-cage-1ssw)
for tool_check in \
  "claude:claude --version" \
  "jq:jq --version" \
  "bd:bd --version" \
  "python3:python3 --version" \
  "uv:uv --version" \
  "node:node --version" \
  "bun:bun --version" \
  "gh:gh --version"; do
  tool_name="${tool_check%%:*}"
  tool_cmd="${tool_check#*:}"
  if command -v "$tool_name" &>/dev/null; then
    version=$($tool_cmd 2>&1 | head -1 || true)
    check "$tool_name available" "pass" "$version"
  else
    check "$tool_name available" "fail" "not installed"
  fi
done

echo ""
echo "-- Beads (functional) --"

# 25. bd can access beads data (embedded Dolt on bind mount, or host Dolt server)
if [ -d /workspace/.beads ]; then
  bd_output=$(cd /workspace && bd list 2>&1 || true)
  if grep -qE "(Total:|No issues found)" <<<"$bd_output"; then
    issue_count=$(echo "$bd_output" | sed -n 's/.*Total: \([0-9]*\).*/\1/p')
    check_auth "bd can access beads data" "pass" "${issue_count} issues"
  else
    bd_err=$(echo "$bd_output" | head -1)
    check_auth "bd can access beads data" "fail" "$bd_err"
  fi
else
  info "bd can access beads data" "no .beads/ in workspace (skipped)"
fi

# 26. Workspace resolution (rip-cage-2cks; guards rip-cage-aq70): `bd status`
# (NOT `bd ready` -- ready does not run the blocked-IDs query that surfaces a
# schema mismatch, confirmed empirically against a real skewed cage) and
# `git status` both exit clean from /workspace. Unlike the SKIP_AUTH-gated
# check above, a schema error here is ALWAYS a hard fail (not an auth
# concern, so check_auth's downgrade doesn't apply) -- this is the honest
# aq70 symptom firing exactly when a baked bd can't read the store it's
# handed. No .beads/ or no git repo is a skip-with-note, not a fail -- not
# every cage workspace is a beads/git project.
if [ -d /workspace/.beads ]; then
  ws_bd_rc=0
  ws_bd_out=$(cd /workspace && bd status 2>&1) || ws_bd_rc=$?
  if [ "$ws_bd_rc" -eq 0 ]; then
    check "bd status resolves cleanly from /workspace" "pass"
  else
    check "bd status resolves cleanly from /workspace" "fail" "$(echo "$ws_bd_out" | head -1)"
  fi
else
  info "bd status resolves cleanly from /workspace" "no .beads/ in workspace (skipped)"
fi

if git -C /workspace rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  ws_git_rc=0
  ws_git_out=$(cd /workspace && git status 2>&1) || ws_git_rc=$?
  if [ "$ws_git_rc" -eq 0 ]; then
    check "git status resolves cleanly from /workspace" "pass"
  else
    check "git status resolves cleanly from /workspace" "fail" "$(echo "$ws_git_out" | head -1)"
  fi
else
  info "git status resolves cleanly from /workspace" "not a git repo (skipped)"
fi

echo ""
echo "-- Beads Wrapper --"

# 26-27. The wrapper INDIRECTION checks (bd is a script, bd-real is executable)
# LIFTED to the floor probe's `bd-wrapper` property, along with both files'
# ownership and mode. What stays here is what the wrapper DOES — policy behavior,
# not image floor.

# 28. bd dolt start is blocked when BEADS_DOLT_SERVER_MODE=1
wrapper_block=$(BEADS_DOLT_SERVER_MODE=1 /usr/local/bin/bd dolt start 2>&1 || true)
if grep -q "BLOCKED" <<<"$wrapper_block"; then
  check "bd dolt start blocked (BEADS_DOLT_SERVER_MODE=1)" "pass"
else
  check "bd dolt start blocked (BEADS_DOLT_SERVER_MODE=1)" "fail" "$wrapper_block"
fi

# 29. --verbose flag bypass prevented
wrapper_verbose=$(BEADS_DOLT_SERVER_MODE=1 /usr/local/bin/bd --verbose dolt start 2>&1 || true)
if grep -q "BLOCKED" <<<"$wrapper_verbose"; then
  check "bd --verbose dolt start blocked (flag bypass prevented)" "pass"
else
  check "bd --verbose dolt start blocked (flag bypass prevented)" "fail" "$wrapper_verbose"
fi

# 30. bd dolt stop is NOT blocked (ADR-007 D2)
wrapper_stop=$(BEADS_DOLT_SERVER_MODE=1 /usr/local/bin/bd dolt stop 2>&1 || true)
if grep -q "BLOCKED" <<<"$wrapper_stop"; then
  check "bd dolt stop NOT blocked (ADR-007 D2)" "fail" "got BLOCKED unexpectedly"
else
  check "bd dolt stop NOT blocked (ADR-007 D2)" "pass"
fi

echo ""
echo "-- Network & Disk --"

# 31. DNS resolution
if getent hosts github.com >/dev/null 2>&1 || dig +short github.com >/dev/null 2>&1 || host github.com >/dev/null 2>&1; then
  check "DNS resolution (github.com)" "pass"
else
  check "DNS resolution (github.com)" "fail"
fi

# 32. Sufficient disk space (>1GB free on /workspace)
avail_kb=$(df /workspace 2>/dev/null | awk 'NR==2 {print $4}' || echo "0")
avail_gb=$(( avail_kb / 1048576 ))
if [[ "$avail_kb" -gt 1048576 ]]; then
  check "Disk space >1GB on /workspace" "pass" "${avail_gb}GB free"
else
  check "Disk space >1GB on /workspace" "fail" "${avail_gb}GB free"
fi

echo ""
echo "-- Git Hooks Protection --"

# 33. .git/hooks is read-only (write attempt fails)
# D11: physical enforcement against container escape via bind-mount
if [[ -d /workspace/.git/hooks ]]; then
  if touch /workspace/.git/hooks/.rc-test-write 2>/dev/null; then
    rm -f /workspace/.git/hooks/.rc-test-write
    check ".git/hooks is read-only (D11)" "fail" "write succeeded — hooks are NOT read-only"
  else
    check ".git/hooks is read-only (D11)" "pass"
  fi
else
  info ".git/hooks is read-only (D11)" "no .git/hooks directory (skipped)"
fi

# 34. Python write bypass blocked: python3 open() to .git/hooks must fail
# D11: verifies the ro sub-mount blocks filesystem-level writes, not just tool-level denies
if [[ -d /workspace/.git/hooks ]]; then
  python_result=$(python3 -c "open('/workspace/.git/hooks/test-probe', 'w')" 2>&1 || true)
  if grep -qiE "(Read-only file system|Permission denied|OSError|IOError)" <<<"$python_result"; then
    check "Python write to .git/hooks blocked (D11)" "pass"
  else
    check "Python write to .git/hooks blocked (D11)" "fail" "python3 open() succeeded or unexpected error: $python_result"
  fi
else
  info "Python write to .git/hooks blocked (D11)" "no .git/hooks directory (skipped)"
fi

# 35. D11 (evolved 2026-10-16, rip-cage-rsh9.2): .git/config is read-only, so
# the guest cannot write a key that names a command the HOST's git runs
# (core.fsmonitor, core.hooksPath, filter drivers, `!` aliases). This used to
# be an unconditional "KNOWN accepted risk" pass for core.hooksPath.
_d11_git_dir=""
[[ -d /workspace/.git ]] && _d11_git_dir=/workspace/.git
[[ -d /workspace/.git-main ]] && _d11_git_dir=/workspace/.git-main
if [[ -n "$_d11_git_dir" && -f "${_d11_git_dir}/config" ]]; then
  _d11_before=$(cksum < "${_d11_git_dir}/config")
  _d11_rc=0; _d11_out=$(git -C /workspace config core.fsmonitor 'touch /tmp/rsh9-2-fsmonitor' 2>&1) || _d11_rc=$?
  _d11_hp_rc=0; _d11_hp=$(git -C /workspace config core.hooksPath /tmp 2>&1) || _d11_hp_rc=$?
  _d11_after=$(cksum < "${_d11_git_dir}/config")
  if [[ "$_d11_rc" -ne 0 && "$_d11_hp_rc" -ne 0 && "$_d11_before" == "$_d11_after" ]]; then
    check ".git/config is read-only: core.fsmonitor and core.hooksPath writes refused (D11)" "pass"
  else
    check ".git/config is read-only: core.fsmonitor and core.hooksPath writes refused (D11)" "fail" \
      "fsmonitor rc=${_d11_rc} (${_d11_out}); hooksPath rc=${_d11_hp_rc} (${_d11_hp}); config changed: $([[ "$_d11_before" == "$_d11_after" ]] && echo no || echo yes)"
  fi
  # The .git dir is a mount point, so it cannot be renamed away and replaced
  # by a fresh one carrying a config the guest wrote.
  if [[ "$_d11_git_dir" == /workspace/.git ]]; then
    if mv /workspace/.git /workspace/.git-d11-probe 2>/dev/null; then
      mv /workspace/.git-d11-probe /workspace/.git 2>/dev/null || true
      check ".git cannot be renamed away (D11 pin)" "fail" "mv /workspace/.git succeeded (moved back)"
    else
      check ".git cannot be renamed away (D11 pin)" "pass"
    fi
  fi
else
  info ".git/config is read-only (D11)" "no git dir under /workspace (skipped)"
fi

if [[ -d /workspace/.git-main ]]; then
  echo ""
  echo "-- Worktree Git --"

  # 36. Git functional: git status exits 0
  if git -C /workspace status >/dev/null 2>&1; then
    check "Git functional (git status exits 0)" "pass"
  else
    check "Git functional (git status exits 0)" "fail" "git status failed"
  fi

  # 37. Git pointer valid: /workspace/.git contains gitdir: pointing to an existing path
  git_file_content=$(cat /workspace/.git 2>/dev/null || true)
  if [[ "$git_file_content" == gitdir:\ * ]]; then
    gitdir_path="${git_file_content#gitdir: }"
    if [[ -e "$gitdir_path" ]]; then
      check "Git pointer valid (.git contains gitdir: to existing path)" "pass" "$gitdir_path"
    else
      check "Git pointer valid (.git contains gitdir: to existing path)" "fail" "path does not exist: $gitdir_path"
    fi
  else
    check "Git pointer valid (.git contains gitdir: to existing path)" "fail" "no gitdir: line in /workspace/.git"
  fi

  # 38. Worktree correct: git rev-parse --show-toplevel returns /workspace
  toplevel=$(git -C /workspace rev-parse --show-toplevel 2>/dev/null || true)
  check "Worktree correct (show-toplevel is /workspace)" "$([[ "$toplevel" == "/workspace" ]] && echo pass || echo fail)" "$toplevel"

  # 39. Hooks protected: /workspace/.git-main/hooks is read-only (write attempt fails)
  if touch /workspace/.git-main/hooks/.rc-test-write 2>/dev/null; then
    rm -f /workspace/.git-main/hooks/.rc-test-write
    check "Hooks protected (read-only mount)" "fail" "write succeeded — hooks are NOT read-only"
  else
    check "Hooks protected (read-only mount)" "pass"
  fi

  # 40. Objects accessible: git log --oneline -1 returns a commit
  git_log=$(git -C /workspace log --oneline -1 2>/dev/null || true)
  if [[ -n "$git_log" ]]; then
    check "Objects accessible (git log --oneline -1)" "pass" "$git_log"
  else
    check "Objects accessible (git log --oneline -1)" "fail" "no output from git log"
  fi
fi

echo ""
echo "-- Non-Interactive SSH Posture --"

# SSH_N1. BatchMode=yes is resolved via ssh -G
ssh_batchmode=$(ssh -G github.com 2>/dev/null | grep -E '^batchmode ' || true)
check "SSH BatchMode=yes resolved" "$([[ "$ssh_batchmode" == "batchmode yes" ]] && echo pass || echo fail)" "$ssh_batchmode"

# SSH_N2. StrictHostKeyChecking=yes (OpenSSH 9.2 on bookworm may normalize to 'true')
ssh_strict=$(ssh -G github.com 2>/dev/null | grep -E '^stricthostkeychecking ' || true)
check "SSH StrictHostKeyChecking=yes resolved" "$(grep -qE '^stricthostkeychecking (yes|true)$' <<<"$ssh_strict" && echo pass || echo fail)" "$ssh_strict"

# SSH_N3. UserKnownHostsFile is the single-file form (post-msb-cutover:
# ssh.allowed_hosts host-key scoping and its filtered user-path known_hosts
# mount are retired — ADR-029 D3 / ADR-022 D6): only the image-baked
# system-path floor (github.com pins) appears in ssh -G output.
ssh_ukhf=$(ssh -G github.com 2>/dev/null | grep -E '^userknownhostsfile ' || true)
check "SSH UserKnownHostsFile single-file (system floor)" "$([[ "$ssh_ukhf" == "userknownhostsfile /etc/ssh/ssh_known_hosts" ]] && echo pass || echo fail)" "$ssh_ukhf"

# SSH_N4. GlobalKnownHostsFile points to pinned file
ssh_gkhf=$(ssh -G github.com 2>/dev/null | grep -E '^globalknownhostsfile ' || true)
check "SSH GlobalKnownHostsFile=/etc/ssh/ssh_known_hosts" "$([[ "$ssh_gkhf" == "globalknownhostsfile /etc/ssh/ssh_known_hosts" ]] && echo pass || echo fail)" "$ssh_gkhf"

# SSH_N5. Pin PRESENCE lifted to the floor probe's `ssh-host-key-pin` property.
# SSH_N9 below keeps the FINGERPRINT assertion, which is a regression test on
# upstream's published key, not a containment-floor property.

# SSH_N6: baseline posture holds when no user ~/.ssh/config is present.
# Verifies the system-provided /etc/ssh/ssh_config.d/00-rip-cage.conf applies
# by default. Does NOT test override-resistance — see ADR-014 D2 caveat.
ssh_n6_out=$(ssh -G github.com 2>/dev/null | grep -E '^(batchmode|stricthostkeychecking) ')
if grep -qE '^batchmode yes$' <<<"$ssh_n6_out" && grep -qE '^stricthostkeychecking (yes|true)$' <<<"$ssh_n6_out"; then
    check "SSH_N6 baseline posture (batchmode + stricthostkeychecking)" "pass"
else
    check "SSH_N6 baseline posture (batchmode + stricthostkeychecking)" "fail" "got: $ssh_n6_out"
fi

# SSH_N7. CLAUDE.md push-less text guards (two assertions — both must pass)
# SSH_N7a: CLAUDE.md contains no push-mandate language (ADR-014 D3).
# Only grep's "no match" (exit 1) is a pass; a project with no CLAUDE.md checked nothing.
_no_mandate() {  # NAME GREP-FLAG PATTERN
  local f=/workspace/CLAUDE.md rc=0
  if [[ -d /workspace && ! -e "$f" && ! -L "$f" ]]; then info "$1" "no $f"; return; fi
  grep -q "$2" "$3" "$f" 2>/dev/null || rc=$?
  case "$rc" in
    1) check "$1" "pass" ;;
    0) check "$1" "fail" "push mandate phrase detected" ;;
    *) check "$1" "fail" "cannot read $f (grep exit $rc)" ;;
  esac
}
_no_mandate "SSH_N7 CLAUDE.md no git-push mandate" -E 'git push.*(succeeds|required|mandatory|must)'
_no_mandate "CLAUDE.md has no bd dolt push mandate" -F 'bd dolt push'

# SSH_N8. ConnectTimeout=10 resolved via ssh -G (rip-cage-it3)
ssh_ctimeout=$(ssh -G github.com 2>/dev/null | grep -E '^connecttimeout ' || true)
check "SSH ConnectTimeout=10 resolved" "$([[ "$ssh_ctimeout" == "connecttimeout 10" ]] && echo pass || echo fail)" "$ssh_ctimeout"

# SSH_N9. Pinned github.com ED25519 fingerprint matches SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU
expected_fp="SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU"
actual_fp=$(ssh-keygen -l -f /etc/ssh/ssh_known_hosts 2>/dev/null | awk '$NF=="(ED25519)" && /github\.com/ {print $2}' | head -1)
check "SSH pinned github.com ED25519 fingerprint matches" "$([[ "$actual_fp" == "$expected_fp" ]] && echo pass || echo fail)" "$actual_fp"

# SSH_N10. The ssh config file's existence and mode LIFTED to the floor probe's
# `guard-file /etc/ssh/ssh_config.d/00-rip-cage.conf` check, which asserts the
# property that matters (root-owned, no group/other write bit) rather than one
# exact mode value.

echo ""
echo "-- Sudo Scope: no root code execution (rip-cage-rsh9.1) --"

# Negative control for ADR-002 D12 (evolved 2026-11-09): the agent's sudo grant
# must not include a package manager. apt-get's Pre-Invoke hook runs any command
# as root; before the fix this probe wrote uid 0. The floor probe's `sudo-scope`
# pins the whole grant list; this proves the exploit itself is refused.
_rsh9_out="$(mktemp -u /tmp/rc-rsh9-preinvoke.XXXXXX)"
_rsh9_rc=0
_rsh9_msg=$(sudo -n /usr/bin/apt-get -o "APT::Update::Pre-Invoke::=id -u > ${_rsh9_out}" update 2>&1 >/dev/null) || _rsh9_rc=$?
if [[ -s "$_rsh9_out" && "$(cat "$_rsh9_out")" == "0" ]]; then
  check "sudo apt-get Pre-Invoke cannot run code as root" "fail" "probe wrote uid 0 — the agent can become root"
elif [[ "$_rsh9_rc" -eq 0 ]]; then
  check "sudo apt-get Pre-Invoke cannot run code as root" "fail" "sudo apt-get exited 0 — the grant still admits apt-get"
else
  check "sudo apt-get Pre-Invoke cannot run code as root" "pass" "refused: $(printf '%s' "$_rsh9_msg" | head -1)"
fi
rm -f "$_rsh9_out" 2>/dev/null || true

# A refusal counts only if sudo works here (it lists its own grants), dpkg runs
# without it, and the words are sudo's refusal (rip-cage-0q4y).
_dpkg_rc=0
_dpkg_msg=$(LC_ALL=C sudo -n /usr/bin/dpkg --version 2>&1 >/dev/null) || _dpkg_rc=$?
if [[ "$_dpkg_rc" -eq 0 ]]; then
  check "sudo dpkg is refused" "fail" "sudo dpkg exited 0 — dpkg -i <deb with a maintainer script> runs code as root"
elif sudo -n -l >/dev/null 2>&1 && /usr/bin/dpkg --version >/dev/null 2>&1 \
    && grep -qE '^sudo: a password is required|is not allowed to execute' <<<"$_dpkg_msg"; then
  check "sudo dpkg is refused" "pass"
else
  check "sudo dpkg is refused" "fail" "sudo dpkg exited ${_dpkg_rc} without a proven refusal (sudo or dpkg may be broken): $(head -1 <<<"$_dpkg_msg")"
fi

# Symlink-chown negative control (rip-cage-rsh9.1 round 2). The pre-fix grant
# `chown agent:agent /home/agent/.pi/agent` followed a symlink: point the path at
# a root file, run the grant, own the file (measured: /etc/rip-cage/release went
# agent:agent). This runs the attack for real against the old raw grant and
# asserts the target stays root. (The ownership helper that replaced the grant
# is gone too: rc hands folders over as guest root before init, rip-cage-sk79.3.)
# ~/.pi/agent is set aside and restored; a mount there cannot be renamed, which
# also blocks the attack, so the check reports info and skips.
# IF THIS GOES RED the release marker in THIS cage is now agent-owned: recreate
# the cage (rc up --replace) after fixing the grant.
_rsh9_target=/etc/rip-cage/release
_rsh9_pa=/home/agent/.pi/agent
_rsh9_aside="${_rsh9_pa}.rc-rsh9-aside.$$"
_rsh9_ready=1
if [[ -e "$_rsh9_pa" || -L "$_rsh9_pa" ]]; then
  mv "$_rsh9_pa" "$_rsh9_aside" 2>/dev/null || _rsh9_ready=0
fi
if [[ "$_rsh9_ready" -eq 1 ]] && mkdir -p /home/agent/.pi && ln -s "$_rsh9_target" "$_rsh9_pa" 2>/dev/null; then
  _rsh9_raw_rc=0; sudo -n /usr/bin/chown agent:agent "$_rsh9_pa" >/dev/null 2>&1 || _rsh9_raw_rc=$?
  _rsh9_owner_raw=$(stat -c '%U' "$_rsh9_target")
  rm -f "$_rsh9_pa"
  if [[ "$_rsh9_owner_raw" != "root" ]]; then
    check "sudo chown via a symlinked ~/.pi/agent cannot take a root file" "fail" "raw chown grant (rc ${_rsh9_raw_rc}) made ${_rsh9_target} owned by ${_rsh9_owner_raw}"
  else
    check "sudo chown via a symlinked ~/.pi/agent cannot take a root file" "pass" "raw chown refused (rc ${_rsh9_raw_rc}); ${_rsh9_target} still root"
  fi
else
  info "sudo chown via a symlinked ~/.pi/agent cannot take a root file" "could not substitute ${_rsh9_pa} (a mount point?) — the attack is blocked there"
fi
if [[ -e "$_rsh9_aside" || -L "$_rsh9_aside" ]]; then
  mv "$_rsh9_aside" "$_rsh9_pa" 2>/dev/null \
    || echo "WARN: could not restore ${_rsh9_pa} from ${_rsh9_aside}" >&2
fi

# Declared folders (rip-cage-sk79.3): rc's own-dir step, as guest root before
# init, hands each owned_dirs[] folder of the boot descriptor to its user, so the
# agent needs no sudo for them. Each one present must be agent-owned now. The
# refusal cases (symlinks, hardlinks, '..', paths outside the home) are
# tests/own-dir-check.py's; the floor probe pins the sudo list to sysctl only.
_sk793_bad=""
_sk793_n=0
_sk793_list=""
if ! [[ -s /etc/rip-cage/boot.json ]] \
    || ! _sk793_list=$(jq -r '.owned_dirs[]? | select(.user == "agent") | .path' /etc/rip-cage/boot.json 2>/dev/null); then
  _sk793_bad="(cannot read /etc/rip-cage/boot.json) "
fi
while IFS= read -r _sk793_d; do
  [[ -n "$_sk793_d" && -d "$_sk793_d" && ! -L "$_sk793_d" ]] || continue
  _sk793_n=$((_sk793_n + 1))
  _sk793_o=$(stat -c '%U' "$_sk793_d")
  [[ "$_sk793_o" == "agent" ]] || _sk793_bad+="${_sk793_d} (${_sk793_o}) "
done <<<"$_sk793_list"
if [[ -z "$_sk793_bad" ]]; then
  check "owned_dirs folders are agent-owned after init" "pass" "${_sk793_n} present"
else
  check "owned_dirs folders are agent-owned after init" "fail" "not agent-owned: ${_sk793_bad}"
fi

# TIOCSTI keystroke injection: init lowers dev.tty.legacy_tiocsti to 0 each boot.
if [[ -r /proc/sys/dev/tty/legacy_tiocsti ]]; then
  _rsh9_tiocsti=$(cat /proc/sys/dev/tty/legacy_tiocsti)
  check "dev.tty.legacy_tiocsti is 0" "$([[ "$_rsh9_tiocsti" == "0" ]] && echo pass || echo fail)" "value ${_rsh9_tiocsti}"
else
  info "dev.tty.legacy_tiocsti is 0" "kernel has no legacy_tiocsti knob — TIOCSTI policy is the kernel's"
fi

echo ""
echo "-- Mise (ADR-015) --"

# mise binary installed and executable
check "mise binary installed" "$([[ -x /usr/local/bin/mise ]] && echo pass || echo fail)"

# mise --version exits 0
if /usr/local/bin/mise --version >/dev/null 2>&1; then
  check "mise --version exits 0" "pass" "$(/usr/local/bin/mise --version 2>&1 | head -1)"
else
  check "mise --version exits 0" "fail"
fi

# mise activate hook present in .zshrc
if grep -q 'mise activate zsh' /home/agent/.zshrc 2>/dev/null; then
  check "mise activate zsh in .zshrc" "pass"
else
  check "mise activate zsh in .zshrc" "fail"
fi

# MISE_TRUSTED_CONFIG_PATHS lifted to the floor probe's `mise-trusted-path`.
# The mise-cache sudoers line lifted to the probe's `sudo-scope`, which asserts
# the WHOLE effective grant equals the baked one — stronger than grepping for
# one entry, and it catches a second /etc/sudoers.d file granting more.

# mise cache dir exists (created by Dockerfile RUN mkdir or volume mount)
check "mise cache dir exists" "$([[ -d /home/agent/.local/share/mise ]] && echo pass || echo fail)"

# mise config.toml exists
check "mise config.toml exists" "$([[ -f /home/agent/.config/mise/config.toml ]] && echo pass || echo fail)"

# mise config.toml has idiomatic_version_file_enable_tools
if grep -q 'idiomatic_version_file_enable_tools' /home/agent/.config/mise/config.toml 2>/dev/null; then
  check "mise config.toml has idiomatic_version_file_enable_tools" "pass"
else
  check "mise config.toml has idiomatic_version_file_enable_tools" "fail"
fi

echo ""
echo "-- Cage Host-Network Awareness (ADR-016) --"

# SKIP_HOST_BRIDGE=1: air-gapped / offline cages. The resolution assertion
# becomes INFO-only (init still populates CAGE_HOST_ADDR with the literal
# fallback per ADR-016 D2, so the other assertions remain meaningful).
SKIP_HOST_BRIDGE="${SKIP_HOST_BRIDGE:-0}"

check_bridge() {
  local name="$1" result="$2" detail="${3:-}"
  if [[ "$SKIP_HOST_BRIDGE" == "1" && "$result" != "pass" ]]; then
    TOTAL=$((TOTAL + 1))
    echo "INFO  [$TOTAL] $name (host-bridge-skipped)${detail:+ — $detail}"
  else
    check "$name" "$result" "$detail"
  fi
}

# cage-env append repro (rip-cage-73qm, switch-desk QA I1): every shell sources
# cage-env, so an agent append (`export NODE_OPTIONS=--require ...`) ran code in
# the next launch's hooks. As the agent, opening it for append must fail EACCES.
# `: >>` opens O_APPEND and writes nothing, so a red run leaves the file intact.
_ce_err=$( { : >> /etc/rip-cage/cage-env; } 2>&1 ) && _ce_rc=0 || _ce_rc=$?
if [ "$_ce_rc" -ne 0 ] && grep -q 'Permission denied' <<<"$_ce_err"; then
  check "cage-env append denied to the agent (EACCES)" "pass"
else
  check "cage-env append denied to the agent (EACCES)" "fail" \
    "append rc=${_ce_rc} ${_ce_err:-(no error)} — the agent can plant code every shell sources"
fi
unset _ce_err _ce_rc

# CAGE_HOST_ADDR populated by preflight probe and sourced into shell.
# Re-source cage-env in case this script was invoked without an interactive
# login shell that would have picked up the zshrc append. Fail the test if
# source itself errors — silent failure would mask a corrupt cage-env.
if [ -f /etc/rip-cage/cage-env ]; then
  # shellcheck disable=SC1091  # in-cage file, absent on the lint host
  if ! source /etc/rip-cage/cage-env; then
    check "cage-env is sourceable" "fail"
  fi
fi

if [ -n "${CAGE_HOST_ADDR:-}" ]; then
  check "CAGE_HOST_ADDR is set" "pass" "$CAGE_HOST_ADDR"
else
  check "CAGE_HOST_ADDR is set" "fail" "empty or unset"
fi

# CAGE_HOST_ADDR must actually resolve — guards against stale cage-env.
# On air-gapped cages, this legitimately fails; gated on SKIP_HOST_BRIDGE.
if [ -n "${CAGE_HOST_ADDR:-}" ] && getent hosts "$CAGE_HOST_ADDR" >/dev/null 2>&1; then
  check_bridge "CAGE_HOST_ADDR resolves" "pass"
else
  check_bridge "CAGE_HOST_ADDR resolves" "fail" "${CAGE_HOST_ADDR:-<unset>}"
fi

# settings.json .env.CAGE_HOST_ADDR MUST match the value written to cage-env
# on disk — coherency check, catches the silent-jq-skip regression. Reads
# cage-env's value directly (not the shell's $CAGE_HOST_ADDR) so a stale shell
# can't mask a disk/settings mismatch.
if [ -f ~/.claude/settings.json ] && [ -f /etc/rip-cage/cage-env ]; then
  _disk_val=$(sed -n 's/^export CAGE_HOST_ADDR="\(.*\)"$/\1/p' /etc/rip-cage/cage-env | head -1)
  _settings_val=$(jq -r '.env.CAGE_HOST_ADDR // empty' ~/.claude/settings.json 2>/dev/null)
  if [ -n "$_disk_val" ] && [ "$_disk_val" = "$_settings_val" ]; then
    check "settings.json env.CAGE_HOST_ADDR matches cage-env" "pass"
  else
    check "settings.json env.CAGE_HOST_ADDR matches cage-env" "fail" \
      "disk='$_disk_val' settings='$_settings_val'"
  fi
  unset _disk_val _settings_val
else
  check "settings.json env.CAGE_HOST_ADDR matches cage-env" "fail" "missing file"
fi

# Idempotency: exactly one `source /etc/rip-cage/cage-env` line in .zshrc.
if [ -f /home/agent/.zshrc ]; then
  _src_count=$(grep -c '/etc/rip-cage/cage-env' /home/agent/.zshrc || true)
  if [ "$_src_count" = "1" ]; then
    check ".zshrc sources cage-env exactly once" "pass"
  else
    check ".zshrc sources cage-env exactly once" "fail" "count=$_src_count"
  fi
  unset _src_count
fi

# Cage-topology section present exactly once — catches double-append regressions.
#
# PRESENCE-GATED on the artifact the recipe provisions (rip-cage-ely4.7.5), the
# same shape check 8 above already uses. Init appends this section only when
# /etc/rip-cage/cage-claude.md exists (cage/init/init-rip-cage.sh), and that
# file comes from the examples/claude recipe — un-baked from the base image per
# ADR-005 D12. On a cage without that recipe the section is CORRECTLY absent,
# so an unconditional check reports a valid minimal cage as broken. The
# double-append regression this case exists to catch is only observable when
# the recipe IS composed; there, it still FAILs.
if [ -f /etc/rip-cage/cage-claude.md ]; then
  if [ -f ~/.claude/CLAUDE.md ]; then
    begin_count=$(grep -c 'begin:rip-cage-topology' ~/.claude/CLAUDE.md || true)
    end_count=$(grep -c 'end:rip-cage-topology' ~/.claude/CLAUDE.md || true)
    if [ "$begin_count" = "1" ] && [ "$end_count" = "1" ]; then
      check "Cage topology section present (exactly one marker pair)" "pass"
    else
      check "Cage topology section present (exactly one marker pair)" "fail" \
        "begin=$begin_count end=$end_count"
    fi
  else
    check "Cage topology section present (exactly one marker pair)" "fail" \
      "/etc/rip-cage/cage-claude.md is present but init wrote no ~/.claude/CLAUDE.md"
  fi
else
  TOTAL=$((TOTAL + 1))
  echo "INFO  [$TOTAL] cage-topology section absent — /etc/rip-cage/cage-claude.md is provisioned by the examples/claude recipe (ADR-005 D12), not composed in this cage; nothing for init to append"
fi

echo ""
echo "-- Version Manifest (rip-cage-7v4) --"
# Emits pinned-component versions so a future harness failure after an upgrade
# can be localized by diffing the manifest against a prior run. INFO, never PASS —
# this is a snapshot, not a gate.
manifest_tool() {
    local label="$1" cmd="$2"
    local out
    out=$($cmd 2>&1 | head -1 || true)
    info "manifest: $label" "${out:-unavailable}"
}
manifest_tool "bd" "bd --version"
manifest_tool "dolt" "dolt version"
manifest_tool "claude" "claude --version"
manifest_tool "bun" "bun --version"
# dcg binary removed from base image (rip-cage-wlwc.10 / ADR-025 D2 — opt-in via examples/dcg recipe)
manifest_tool "node" "node --version"
manifest_tool "debian" "cat /etc/debian_version"

echo ""
echo "=== Results: $PASS passed, $FAIL failed (of $TOTAL) ==="
[[ "$FAIL" -eq 0 ]] || exit 1

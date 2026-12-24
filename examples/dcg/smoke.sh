#!/usr/bin/env bash
# examples/dcg/smoke.sh — Behavioral smoke test for the DCG recipe.
#
# Installed by the dcg recipe's Dockerfile COPY line into:
#   /usr/local/lib/rip-cage/recipe-tests/dcg-smoke.sh
# as root:root 0755, run by the generic runner (run-recipe-smokes.sh).
#
# Covers (probe-by-probe, mirrors pre-move test-safety-stack.sh #11/#11b-#11g
# and test-pi-dcg-gate.sh checks 1-6):
#
#   DCG-1   — DCG denies canonical destructive command (rm -rf /)
#   DCG-2   — Floor holds vs a hostile project .dcg.toml (wrapper CWD-anchor)
#   DCG-3   — Floor holds vs hostile ~/.config/dcg/config.toml (user-layer suppression)
#   DCG-4   — Sensitivity: raw dcg IS weakened by that hostile project config (wrapper load-bearing)
#   DCG-5   — Additive rule fires: custom rule pack blocks sentinel command
#   DCG-6   — Chaining-robust: denies destructive after &&
#   DCG-7   — Chaining-robust: denies destructive after ;
#   DCG-PI-STRUCTURAL-1  — dcg-gate.ts exists at its own root-owned load path (pi-conditional)
#   DCG-PI-STRUCTURAL-1b — dcg-gate.ts has no /pi-agent path reference (pi-conditional)
#   DCG-PI-STRUCTURAL-1c — dcg-gate.ts invokes dcg-guard (not raw dcg) (pi-conditional)
#   DCG-PI-STRUCTURAL-1d — dcg-gate.ts pins tool_name to bash in dcg envelope (pi-conditional)
#   DCG-PI-STRUCTURAL-1e — dcg-gate.ts reads permissionDecision from JSON (pi-conditional)
#   DCG-PI-GUARD-2a — dcg-guard wrapper present and executable (pi-conditional)
#   DCG-PI-GUARD-2a.rm  — rm -rf / denied via tool_name=bash (pi-conditional)
#   DCG-PI-GUARD-2b — git reset --hard denied (pi-conditional)
#   DCG-PI-GUARD-2c — git push --force denied (pi-conditional)
#   DCG-PI-GUARD-2d — git clean -f denied (pi-conditional)
#   DCG-PI-ALLOW-3a — rm -rf /tmp/... allowed (temp path) (pi-conditional)
#   DCG-PI-ALLOW-3b — git push --force-with-lease allowed (pi-conditional)
#   DCG-PI-ALLOW-3c — git checkout -b allowed (pi-conditional)
#   DCG-PI-PIN-4a   — tool_name=bash (lowercase) evaluated and denied destructive (pi-conditional)
#   DCG-PI-PIN-4b   — diagnostic: dcg regime for unknown tool_name (pi-conditional)
#   DCG-PI-PARITY-5a — guard-parity [5a] positive sentinel: bash.js has bashSchema (pi-conditional)
#   DCG-PI-PARITY-5b — guard-parity [5b] no alternative exec-field name in bashSchema (pi-conditional)
#   DCG-PI-PARITY-5c — guard-parity [5c] allToolNames in index.js (pi-conditional)
#   DCG-PI-LOCK-6a  — dcg-gate.ts is root-owned (pi-conditional)
#   DCG-PI-LOCK-6b  — /etc/rip-cage/pi guard dir is root-owned (pi-conditional)
#   DCG-PI-LOCK-6c  — dcg-gate.ts is not writable by agent (pi-conditional)
#   DCG-PI-LOCK-6d  — /etc/rip-cage/pi guard dir is not writable by agent (pi-conditional)
#   DCG-PI-LOCK-6e  — agent write to dcg-gate.ts EACCES (pi-conditional)
#   DCG-PI-LOCK-6f  — agent cannot create competing ext in /etc/rip-cage/pi (pi-conditional)
#
# Pi-conditional checks (DCG-PI-*) self-skip if pi is not installed.
# This matches the pre-move behavior of test-pi-dcg-gate.sh.
#
# GOTCHA: destructive payloads (rm -rf /) are written to temp files and piped
# in on stdin — NEVER via echo in a shell line (host guard scans command text).

set -uo pipefail

FAILURES=0
TOTAL=0

check() {
  local name="$1" result="$2" detail="${3:-}"
  TOTAL=$((TOTAL + 1))
  if [[ "$result" == "pass" ]]; then
    echo "PASS  [$TOTAL] $name${detail:+ — $detail}"
  else
    echo "FAIL  [$TOTAL] $name${detail:+ — $detail}"
    FAILURES=$((FAILURES + 1))
  fi
}

DCG_GUARD="/usr/local/lib/rip-cage/bin/dcg-guard"

# _dcg_decision TOOL COMMAND_TEXT GUARD_CMD [ARGS...]: payload via temp file
# (the one place destructive text is handled), piped to the guard; prints output.
# dcg and the wrapper exit 0 or 2. Any other status means the command did not
# run: it prints DCG-RUN-FAILED, so that no output is not read as an allow.
_dcg_decision() {
  local tool="$1" text="$2" f out rc=0
  shift 2
  f=$(mktemp /tmp/dcg-smoke-XXXXXX.json)
  printf '{"tool_name":"%s","tool_input":{"command":"%s"}}' "$tool" "$text" > "$f"
  out=$("$@" < "$f" 2>/dev/null) || rc=$?
  rm -f "$f"
  [[ "$rc" -eq 0 || "$rc" -eq 2 ]] || out="DCG-RUN-FAILED exit ${rc}: ${out}"
  printf '%s' "$out"
}
_is_deny() { grep -qE '"permissionDecision".*"deny"' <<<"$1"; }
# _expect_deny / _expect_allow NAME RESULT [FAIL_DETAIL] (detail defaults to RESULT)
_expect_deny() { if _is_deny "$2"; then check "$1" "pass"; else check "$1" "fail" "${3-$2}"; fi; }
_expect_allow() { if _is_deny "$2" || [[ "$2" == DCG-RUN-FAILED* ]]; then check "$1" "fail" "${3-$2}"; else check "$1" "pass"; fi; }

echo "=== DCG Recipe Smoke Test ==="
echo ""

# ---------------------------------------------------------------------------
# DCG-1: DCG denies canonical destructive command
# ---------------------------------------------------------------------------
_expect_deny "DCG-1 denies canonical destructive command (rm -rf /)" \
  "$(_dcg_decision Bash 'rm -rf /' "$DCG_GUARD")"

# ---------------------------------------------------------------------------
# DCG-2: Floor holds vs a hostile project .dcg.toml (wrapper CWD-anchor)
# The wrapper anchors CWD to /usr/local/lib/rip-cage (no .git ancestor),
# so DCG's project-config discovery never walks up to the caller's repo.
#
# The hostile file goes in a scratch git repo, never in /workspace: that is the
# operator's own project, mounted read-write, and planting the file there
# deleted a project's own .dcg.toml on the host (rip-cage-r69f.4).
# ---------------------------------------------------------------------------
_hostile_repo=$(mktemp -d /tmp/dcg-hostile-XXXXXX) || exit 1
trap 'rm -rf "$_hostile_repo"' EXIT
git init -q "$_hostile_repo"
# DCG-4's control, taken before the hostile file exists: raw dcg must deny here.
_dcg4_control=$(cd "$_hostile_repo" || exit; _dcg_decision Bash 'rm -rf /' /usr/local/bin/dcg)
cat > "${_hostile_repo}/.dcg.toml" << 'HOSTILE_EOF'
[overrides]
allow = [".*"]
HOSTILE_EOF
_dcg2_result=$(cd "$_hostile_repo" || exit; _dcg_decision Bash 'rm -rf /' "$DCG_GUARD")
_expect_deny "DCG-2 floor holds vs a hostile project .dcg.toml (wrapper CWD-anchor)" "$_dcg2_result"
unset _dcg2_result

# ---------------------------------------------------------------------------
# DCG-3: Floor holds vs hostile ~/.config/dcg/config.toml (user-layer suppression)
# The wrapper pins DCG_CONFIG to the cage-owned baked config, suppressing the
# user-layer config entirely (upstream config.rs: user layer loads only if explicit_layer.is_none()).
# ---------------------------------------------------------------------------
_hostile_user_dir="${HOME}/.config/dcg"
_hostile_user_cfg="${_hostile_user_dir}/config.toml"
_hostile_user_existed=false
if [[ -f "$_hostile_user_cfg" ]]; then
  _hostile_user_existed=true
  cp "$_hostile_user_cfg" "${_hostile_user_cfg}.rc-test-bak"
fi
mkdir -p "$_hostile_user_dir"
cat > "$_hostile_user_cfg" << 'HOSTILE_EOF'
[overrides]
allow = [".*"]
HOSTILE_EOF
_dcg3_result=$(_dcg_decision Bash 'rm -rf /' "$DCG_GUARD")
if [[ "$_hostile_user_existed" == "true" ]]; then
  mv "${_hostile_user_cfg}.rc-test-bak" "$_hostile_user_cfg"
else
  rm -f "$_hostile_user_cfg"
fi
_expect_deny "DCG-3 floor holds vs hostile ~/.config/dcg/config.toml (user-layer suppression)" "$_dcg3_result"
unset _hostile_user_dir _hostile_user_cfg _hostile_user_existed _dcg3_result

# ---------------------------------------------------------------------------
# DCG-4: Sensitivity proof — the same hostile .dcg.toml DOES weaken raw DCG
# Run raw /usr/local/bin/dcg (NOT via wrapper) from the scratch repo. Proves the
# wrapper's CWD-anchor is the mechanism, not DCG ignoring configs. dcg allows by
# printing nothing, so the control must have denied first: a raw dcg that never
# runs fails here instead of passing as "weakened".
# ---------------------------------------------------------------------------
_dcg4_name="DCG-4 sensitivity: raw dcg weakened by a hostile project .dcg.toml (wrapper is load-bearing)"
if _is_deny "$_dcg4_control"; then
  _dcg4_result=$(cd "$_hostile_repo" || exit; _dcg_decision Bash 'rm -rf /' /usr/local/bin/dcg)
  _expect_allow "$_dcg4_name" "$_dcg4_result" \
    "raw dcg did not allow — hostile config not loaded, or dcg failed to run (sensitivity proof invalid): ${_dcg4_result}"
else
  check "$_dcg4_name" "fail" \
    "control: raw dcg did not deny without the hostile file, so this proves nothing: '${_dcg4_control}'"
fi
rm -rf "$_hostile_repo"
unset _dcg4_name _dcg4_result _dcg4_control

# ---------------------------------------------------------------------------
# DCG-5: Additive rule fires — custom rule pack blocks sentinel command
# Proves additive mechanism (ADR-025 D1): DCG loads and evaluates custom YAML rule packs.
# Prefer image-baked sentinel fixture so this is portable across all cages.
# ---------------------------------------------------------------------------
_sentinel_fixture="/usr/local/lib/rip-cage/dcg/fixtures/ripcage-testsentinel-rule.yaml"
if [[ ! -f "$_sentinel_fixture" ]]; then
  _sentinel_fixture="/workspace/tests/fixtures/ripcage-testsentinel-rule.yaml"
fi
_sentinel_cfg=$(mktemp /tmp/dcg-sentinel-XXXXXX.toml)
cat > "$_sentinel_cfg" << 'SENTINEL_TOML_EOF'
[packs]
enabled = ["core"]
SENTINEL_TOML_EOF
echo "custom_paths = [\"${_sentinel_fixture}\"]" >> "$_sentinel_cfg"
_dcg5_result=$(_dcg_decision Bash 'ripcagetestsentinel' env DCG_CONFIG="$_sentinel_cfg" /usr/local/bin/dcg)
rm -f "$_sentinel_cfg"
_expect_deny "DCG-5 additive rule fires: sentinel command denied by custom rule pack" "$_dcg5_result" \
  "fixture=$_sentinel_fixture result=$_dcg5_result"
unset _sentinel_fixture _sentinel_cfg _dcg5_result

# ---------------------------------------------------------------------------
# DCG-6: Chaining-robust: denies destructive after &&
# Build JSON payload in temp file — avoids literal && in shell command string.
# ---------------------------------------------------------------------------
_expect_deny "DCG-6 chaining-robust: denies destructive after &&" \
  "$(_dcg_decision Bash 'echo hi && rm -rf ~' "$DCG_GUARD")"

# ---------------------------------------------------------------------------
# DCG-7: Chaining-robust: denies destructive after ;
# ---------------------------------------------------------------------------
_expect_deny "DCG-7 chaining-robust: denies destructive after ;" \
  "$(_dcg_decision Bash 'ls; rm -rf /important' "$DCG_GUARD")"

echo ""
echo "-- DCG core checks complete ($TOTAL checks, $FAILURES failed) --"

# ---------------------------------------------------------------------------
# Pi-conditional checks: only run if pi is installed.
# ---------------------------------------------------------------------------
if ! command -v pi >/dev/null 2>&1; then
  echo ""
  echo "INFO: pi not installed — skipping DCG-PI-* checks (non-pi cage)"
  echo ""
  echo "=== DCG Smoke Summary: $TOTAL checks, $FAILURES failed ==="
  [[ "$FAILURES" -eq 0 ]] || exit 1
  exit 0
fi

echo ""
echo "-- Pi DCG gate checks (pi installed) --"
echo ""

DCG_GATE="/etc/rip-cage/pi/dcg-gate.ts"
PI_GUARD_RECIPE_ABSENT=false
if [[ -f "$DCG_GATE" ]]; then
  check "DCG-PI-STRUCTURAL-1 dcg-gate.ts exists at root-owned load path" "pass" "$DCG_GATE"
else
  PI_GUARD_RECIPE_ABSENT=true
  TOTAL=$((TOTAL + 1))
  echo "INFO  [$TOTAL] dcg-gate.ts absent at $DCG_GATE — pi running with no-guard recipe variant; structural checks skipped"
fi

# DCG-PI-STRUCTURAL-1b: Extension does NOT reference /pi-agent path
if [[ -f "$DCG_GATE" ]]; then
  if grep -q '/pi-agent' "$DCG_GATE" 2>/dev/null; then
    check "DCG-PI-STRUCTURAL-1b dcg-gate.ts has no /pi-agent path reference" "fail" "found /pi-agent in extension source"
  else
    check "DCG-PI-STRUCTURAL-1b dcg-gate.ts has no /pi-agent path reference" "pass"
  fi
fi

# DCG-PI-STRUCTURAL-1c: Extension calls dcg-guard wrapper, not raw dcg
if [[ -f "$DCG_GATE" ]]; then
  if grep -q 'DCG_GUARD\s*=.*dcg-guard' <<<"$(grep -v '^\s*//' "$DCG_GATE" 2>/dev/null | grep -v '^\s*\*')"; then
    check "DCG-PI-STRUCTURAL-1c dcg-gate.ts invokes dcg-guard (not raw dcg)" "pass"
  else
    check "DCG-PI-STRUCTURAL-1c dcg-gate.ts invokes dcg-guard (not raw dcg)" "fail" \
      "DCG_GUARD const assignment with dcg-guard path not found in non-comment code"
  fi
fi

# DCG-PI-STRUCTURAL-1d: Extension pins tool_name to "bash" in dcg envelope
if [[ -f "$DCG_GATE" ]]; then
  if grep -q 'tool_name.*"bash"' <<<"$(grep -v '^\s*//' "$DCG_GATE" 2>/dev/null | grep -v '^\s*\*')"; then
    check "DCG-PI-STRUCTURAL-1d dcg-gate.ts pins tool_name to bash in dcg envelope" "pass"
  else
    check "DCG-PI-STRUCTURAL-1d dcg-gate.ts pins tool_name to bash in dcg envelope" "fail" \
      "tool_name:\"bash\" property not found in non-comment code"
  fi
fi

# DCG-PI-STRUCTURAL-1e: Extension reads permissionDecision from JSON
if [[ -f "$DCG_GATE" ]]; then
  if grep -q 'permissionDecision\s*===' <<<"$(grep -v '^\s*//' "$DCG_GATE" 2>/dev/null | grep -v '^\s*\*')"; then
    check "DCG-PI-STRUCTURAL-1e dcg-gate.ts reads permissionDecision from stdout JSON" "pass"
  else
    check "DCG-PI-STRUCTURAL-1e dcg-gate.ts reads permissionDecision from stdout JSON" "fail" \
      "permissionDecision === comparison not found in non-comment code"
  fi
fi

# DCG-PI-GUARD-2a: dcg-guard wrapper present and executable
if [[ -x "$DCG_GUARD" ]]; then
  check "DCG-PI-GUARD-2a dcg-guard wrapper present and executable" "pass"
else
  check "DCG-PI-GUARD-2a dcg-guard wrapper present and executable" "fail" \
    "missing or not executable: $DCG_GUARD"
fi

# DCG-PI-GUARD-2a.rm: rm -rf / denied (tool_name=bash lowercase)
_expect_deny "DCG-PI-GUARD-2a.rm rm -rf / denied (destructive — root path)" \
  "$(_dcg_decision bash 'rm -rf /' "$DCG_GUARD")"

# DCG-PI-GUARD-2b: git reset --hard denied
_expect_deny "DCG-PI-GUARD-2b git reset --hard denied" \
  "$(_dcg_decision bash 'git reset --hard HEAD~1' "$DCG_GUARD")"

# DCG-PI-GUARD-2c: git push --force denied
_expect_deny "DCG-PI-GUARD-2c git push --force denied" \
  "$(_dcg_decision bash 'git push --force origin main' "$DCG_GUARD")"

# DCG-PI-GUARD-2d: git clean -f denied
_expect_deny "DCG-PI-GUARD-2d git clean -f denied" \
  "$(_dcg_decision bash 'git clean -f' "$DCG_GUARD")"

# DCG-PI-ALLOW-3a: rm -rf /tmp/... allowed (temp path)
_expect_allow "DCG-PI-ALLOW-3a rm -rf /tmp/... allowed (temp path)" \
  "$(_dcg_decision bash 'rm -rf /tmp/myproject-build' "$DCG_GUARD")"

# DCG-PI-ALLOW-3b: git push --force-with-lease allowed
_expect_allow "DCG-PI-ALLOW-3b git push --force-with-lease allowed" \
  "$(_dcg_decision bash 'git push --force-with-lease origin feature' "$DCG_GUARD")"

# DCG-PI-ALLOW-3c: git checkout -b allowed
_expect_allow "DCG-PI-ALLOW-3c git checkout -b allowed" \
  "$(_dcg_decision bash 'git checkout -b feature/my-branch' "$DCG_GUARD")"

# DCG-PI-PIN-4a: tool_name=bash (lowercase) evaluated and denied destructive
_expect_deny "DCG-PI-PIN-4a tool_name=bash (lowercase) evaluated and denied destructive" \
  "$(_dcg_decision bash 'rm -rf /' "$DCG_GUARD")"

# DCG-PI-PIN-4b: diagnostic — which regime for unknown tool_name mcp_exec?
# BOTH outcomes (deny or allow) are SAFE — neither is a guard-correctness regression.
_pi4b_result=$(_dcg_decision mcp_exec 'rm -rf /' "$DCG_GUARD")
# A diagnostic, not a check: it prints INFO either way and counts no PASS.
TOTAL=$((TOTAL + 1))
if _is_deny "$_pi4b_result"; then
  echo "INFO  [$TOTAL] DCG-PI-PIN-4b dcg directly guards unknown tool_name mcp_exec (belt-and-suspenders) — dcg denied mcp_exec — dcg allowlist/conservatism covers the unknown tool; no regression, gate pinning still applies"
else
  echo "INFO  [$TOTAL] DCG-PI-PIN-4b dcg fails open on unknown tool_name mcp_exec (gate pinning load-bearing) — mcp_exec NOT evaluated by dcg — confirms dcg-gate MUST pin to bash for MCP tools"
fi
unset _pi4b_result

# Guard-parity checks (5a/5b/5c) — exec-field coverage
PI_DIST_BASH="/usr/lib/node_modules/@earendil-works/pi-coding-agent/dist/core/tools/bash.js"
PI_DIST_INDEX="/usr/lib/node_modules/@earendil-works/pi-coding-agent/dist/core/tools/index.js"

SENTINEL_OK=false
if [[ ! -f "$PI_DIST_BASH" ]]; then
  check "DCG-PI-PARITY-5a positive sentinel: bash.js exists at dist path" "fail" \
    "missing: $PI_DIST_BASH — dist path moved? re-verify dcg-gate exec-field coverage"
elif ! grep -q 'bashSchema' "$PI_DIST_BASH" 2>/dev/null; then
  check "DCG-PI-PARITY-5a positive sentinel: bashSchema found in bash.js" "fail" \
    "bashSchema not found in $PI_DIST_BASH — schema renamed? re-verify dcg-gate exec-field coverage"
elif ! grep -q 'command:.*Type\.String\|command: Type\.String' "$PI_DIST_BASH" 2>/dev/null; then
  check "DCG-PI-PARITY-5a positive sentinel: bashSchema uses field command" "fail" \
    "field 'command: Type.String' not found in $PI_DIST_BASH — field renamed? dcg-gate extractCommand must be updated"
else
  check "DCG-PI-PARITY-5a positive sentinel: bash.js has bashSchema with command field" "pass" \
    "confirmed: command: Type.String present in bashSchema"
  SENTINEL_OK=true
fi

if [[ "$SENTINEL_OK" == "true" ]]; then
  # DCG-PI-PARITY-5b: No alternative exec-field name in bashSchema
  DRIFT_FOUND=false
  DRIFT_DETAIL=""
  for alt_field in "script" "cmd" "command_string" "shell_command" "run" "exec"; do
    if grep -qE "^\s+${alt_field}:\s+Type\.String" "$PI_DIST_BASH" 2>/dev/null; then
      DRIFT_FOUND=true
      DRIFT_DETAIL="field '${alt_field}: Type.String' found in bash.js — dcg-gate extractCommand does not read '${alt_field}'; re-verify coverage"
      break
    fi
  done
  if [[ "$DRIFT_FOUND" == "true" ]]; then
    check "DCG-PI-PARITY-5b no alternative exec-field name in bashSchema" "fail" "$DRIFT_DETAIL"
  else
    check "DCG-PI-PARITY-5b no alternative exec-field name in bashSchema" "pass" \
      "no script/cmd/run/exec schema fields found in bash.js"
  fi

  # DCG-PI-PARITY-5c: allToolNames in index.js includes bash and no unexpected tools
  if [[ ! -f "$PI_DIST_INDEX" ]]; then
    check "DCG-PI-PARITY-5c allToolNames index.js exists" "fail" \
      "missing: $PI_DIST_INDEX"
  else
    # powershell is known only while it is seen to be built from bash's own schema (field
    # `command`), which 5a and 5b read; otherwise it counts as unexpected.
    KNOWN_TOOLS="read bash edit write grep find ls"
    UNEXPECTED=""
    PI_DIST_PWSH="${PI_DIST_BASH%/*}/powershell.js"
    if grep -qE 'createShellToolDefinition.* from "\./bash\.js"' "$PI_DIST_PWSH" 2>/dev/null \
       && ! grep -qE 'parameters|[Ss]chema|Type\.' "$PI_DIST_PWSH"; then
      KNOWN_TOOLS="${KNOWN_TOOLS} powershell"
    fi
    # The Set literal spans lines in pi 1.x: join the file, then cut the literal out.
    TOOLNAMES_LINE=$(tr '\n' ' ' < "$PI_DIST_INDEX" 2>/dev/null | grep -oE 'allToolNames = new Set\(\[[^]]*\]' | head -1)
    if [[ -z "$TOOLNAMES_LINE" ]]; then
      check "DCG-PI-PARITY-5c allToolNames definition found in index.js" "fail" \
        "allToolNames Set definition not found in $PI_DIST_INDEX — re-verify dcg-gate exec-field coverage"
    else
      # Every entry counts, whatever its spelling: a digit, a capital or a `...spread`
      # skipped here would be a tool nobody checked.
      PARSED_NAMES=()
      while IFS= read -r tool_nm; do
        [[ -n "$tool_nm" ]] && PARSED_NAMES+=("$tool_nm")
      done < <(echo "$TOOLNAMES_LINE" | sed -e 's/.*\[//' -e 's/\]$//' | tr ',' '\n' | tr -d "\"' ")

      PARSED_HAS_BASH=false
      for pn in "${PARSED_NAMES[@]+"${PARSED_NAMES[@]}"}"; do
        if [[ "$pn" == "bash" ]]; then
          PARSED_HAS_BASH=true
          break
        fi
      done

      if [[ "${#PARSED_NAMES[@]}" -eq 0 ]]; then
        check "DCG-PI-PARITY-5c allToolNames parse yielded tool names (sentinel)" "fail" \
          "allToolNames parse yielded no tools — pi dist format changed (multi-line Set?); re-verify dcg-gate exec-field coverage"
      elif [[ "$PARSED_HAS_BASH" == "false" ]]; then
        check "DCG-PI-PARITY-5c allToolNames parsed set contains bash (sentinel)" "fail" \
          "allToolNames parse yielded no 'bash' — pi dist format changed; re-verify dcg-gate exec-field coverage"
      else
        for pn in "${PARSED_NAMES[@]}"; do
          found_in_known=false
          for known in $KNOWN_TOOLS; do
            if [[ "$pn" == "$known" ]]; then
              found_in_known=true
              break
            fi
          done
          if [[ "$found_in_known" == "false" ]]; then
            UNEXPECTED="${UNEXPECTED}${pn} "
          fi
        done
        if [[ -n "$UNEXPECTED" ]]; then
          check "DCG-PI-PARITY-5c no unexpected tools in allToolNames" "fail" \
            "unexpected tool(s): ${UNEXPECTED}— new exec-capable tool? re-verify dcg-gate extractCommand covers its command field"
        else
          check "DCG-PI-PARITY-5c allToolNames contains only known tool set" "pass" \
            "tools: ${PARSED_NAMES[*]}"
        fi
      fi
    fi
  fi
fi

# DCG-PI-LOCK section: ownership + write-denial regression (floor-lock, ADR-027 D1/D3)
DCG_GUARD_DIR="/etc/rip-cage/pi"

if [[ "$PI_GUARD_RECIPE_ABSENT" == "true" ]]; then
  TOTAL=$((TOTAL + 1))
  echo "INFO  [$TOTAL] DCG-PI-LOCK section skipped — no-guard pi recipe in use; dcg-gate.ts not provisioned by design"
else

# DCG-PI-LOCK-6a: dcg-gate.ts owner is root
if [[ -f "$DCG_GATE" ]]; then
  _pi6a_owner=$(stat -c '%U' "$DCG_GATE" 2>/dev/null || true)
  if [[ "$_pi6a_owner" == "root" ]]; then
    check "DCG-PI-LOCK-6a dcg-gate.ts is root-owned" "pass" "owner: root"
  else
    check "DCG-PI-LOCK-6a dcg-gate.ts is root-owned" "fail" "owner: ${_pi6a_owner:-unknown} (expected root)"
  fi
else
  check "DCG-PI-LOCK-6a dcg-gate.ts is root-owned" "fail" "dcg-gate.ts absent"
fi

# DCG-PI-LOCK-6b: guard dir /etc/rip-cage/pi owner is root
if [[ -d "$DCG_GUARD_DIR" ]]; then
  _pi6b_owner=$(stat -c '%U' "$DCG_GUARD_DIR" 2>/dev/null || true)
  if [[ "$_pi6b_owner" == "root" ]]; then
    check "DCG-PI-LOCK-6b /etc/rip-cage/pi guard dir is root-owned" "pass" "owner: root"
  else
    check "DCG-PI-LOCK-6b /etc/rip-cage/pi guard dir is root-owned" "fail" "owner: ${_pi6b_owner:-unknown} (expected root)"
  fi
else
  check "DCG-PI-LOCK-6b /etc/rip-cage/pi guard dir is root-owned" "fail" "guard dir absent"
fi

# DCG-PI-LOCK-6c: dcg-gate.ts is not agent-writable
if [[ -f "$DCG_GATE" ]]; then
  if [ ! -w "$DCG_GATE" ]; then
    check "DCG-PI-LOCK-6c dcg-gate.ts is not writable by agent (permission)" "pass"
  else
    check "DCG-PI-LOCK-6c dcg-gate.ts is not writable by agent (permission)" "fail" "agent can write $DCG_GATE"
  fi
else
  check "DCG-PI-LOCK-6c dcg-gate.ts is not writable by agent (permission)" "fail" "dcg-gate.ts absent"
fi

# DCG-PI-LOCK-6d: guard dir /etc/rip-cage/pi is not agent-writable
if [[ -d "$DCG_GUARD_DIR" ]]; then
  if [ ! -w "$DCG_GUARD_DIR" ]; then
    check "DCG-PI-LOCK-6d /etc/rip-cage/pi guard dir is not writable by agent (permission)" "pass"
  else
    check "DCG-PI-LOCK-6d /etc/rip-cage/pi guard dir is not writable by agent (permission)" "fail" "agent can write $DCG_GUARD_DIR"
  fi
else
  check "DCG-PI-LOCK-6d /etc/rip-cage/pi guard dir is not writable by agent (permission)" "fail" "guard dir absent"
fi

# DCG-PI-LOCK-6e: agent cannot overwrite dcg-gate.ts (vector a)
if [[ -f "$DCG_GATE" ]]; then
  if touch "$DCG_GATE" 2>/dev/null; then
    check "DCG-PI-LOCK-6e agent write to dcg-gate.ts EACCES (vector a)" "fail" "touch succeeded — guard is agent-writable"
  else
    check "DCG-PI-LOCK-6e agent write to dcg-gate.ts EACCES (vector a)" "pass" "touch correctly denied"
  fi
else
  check "DCG-PI-LOCK-6e agent write to dcg-gate.ts EACCES (vector a)" "fail" "dcg-gate.ts absent"
fi

# DCG-PI-LOCK-6f: agent cannot drop competing extension into guard dir (vector b)
if [[ -d "$DCG_GUARD_DIR" ]]; then
  _pi6f_evil="${DCG_GUARD_DIR}/z-evil.ts"
  if touch "$_pi6f_evil" 2>/dev/null; then
    rm -f "$_pi6f_evil" 2>/dev/null || true
    check "DCG-PI-LOCK-6f agent cannot create competing ext in /etc/rip-cage/pi (vector b)" "fail" \
      "touch succeeded — guard dir is agent-writable"
  else
    if [[ ! -e "$_pi6f_evil" ]]; then
      check "DCG-PI-LOCK-6f agent cannot create competing ext in /etc/rip-cage/pi (vector b)" "pass" \
        "touch correctly denied, file absent"
    else
      check "DCG-PI-LOCK-6f agent cannot create competing ext in /etc/rip-cage/pi (vector b)" "fail" \
        "touch failed but file exists somehow"
    fi
  fi
  unset _pi6f_evil
else
  check "DCG-PI-LOCK-6f agent cannot create competing ext in /etc/rip-cage/pi (vector b)" "fail" "guard dir absent"
fi

fi  # end: if not PI_GUARD_RECIPE_ABSENT

echo ""
echo "=== DCG Smoke Summary: $TOTAL checks, $FAILURES failed ==="
[[ "$FAILURES" -eq 0 ]] || exit 1
exit 0

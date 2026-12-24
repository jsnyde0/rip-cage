#!/usr/bin/env bash
set -uo pipefail

# Tests for bead dg6.2: --dry-run, input hardening, agent context
# These tests validate behavior WITHOUT requiring Docker containers.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
# rip-cage-47gy: every `rc up` in this file runs behind fake docker + msb
# (tests/_fake-runtime-lib.sh), never the host's real binaries.
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
_FAKE_RT=$(fake_runtime_bin)
export PATH="${_FAKE_RT}:${PATH}"
trap 'rm -rf "$_FAKE_RT"' EXIT

FAILURES=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# --- Test 1: rc script is valid bash ---
echo "=== Test 1: rc script is valid bash ==="
if bash -n "$RC" 2>&1; then
  pass "rc is valid bash"
else
  fail "rc has syntax errors"
fi

# =============================================
# Part B: Input hardening (validate_path)
# =============================================

# --- Tests 2, 3, 4: RETIRED with the allowed-roots guard (rip-cage-ely4.9) ---
# They asserted that `rc up` warns when the allowed-roots variable is unset, rejects a
# path outside the roots, and rejects a /code-evil prefix attack against
# /code. ADR-031 D2 deletes the guard: every mount is an explicit line in the
# project's own config now, authored host-side, so there is no surrounding
# root for a path argument to be outside OF and no prefix to attack.
#
# What replaced it is not a narrower version of the same check — it is a
# different one on a better surface. The protected-paths rule reads the cage
# config's whole mount list and refuses a credential store outright, which is
# the accident these three were really aimed at. Its coverage lives in
# tests/test-rc-commands.sh Test 60 (60b in particular), where the assertion
# is "no msb subcommand ran", not merely a non-zero exit.
#
# Tests 5-7 below survive unchanged: validate_path still rejects a
# non-existent path, a non-directory, and control characters. Those are shape
# checks on the argument itself and never depended on the roots.

# --- Test 5: validate_path rejects non-existent path ---
echo ""
echo "=== Test 5: rc up rejects non-existent path ==="
nonexist_err=$("$RC" up /tmp/does-not-exist-xyz123 2>&1) || true
if grep -q "does not exist" <<<"$nonexist_err"; then
  pass "rc up rejects non-existent path"
else
  fail "rc up did not reject non-existent path. Got: $nonexist_err"
fi

# --- Test 5b/5c/5d: both PATH_NOT_FOUND branches say the argument is a
# project directory, not a cage name (rip-cage-i23v). An operator who ran
# `rc up --replace personal-switch-berlin` read a bare "does not exist" as
# "no such cage". The hint must survive on BOTH branches: the -e miss, and
# the realpath miss (forced here with a failing realpath shim on PATH).
_i23v_hint_ok() {
  grep -q "takes a project directory" <<<"$1" \
    && grep -q "no argument for the current directory" <<<"$1" \
    && grep -q "cage name is derived from the directory" <<<"$1"
}
echo ""
echo "=== Test 5b: -e miss names the project-directory form and the no-arg default ==="
_t5b_err=$("$RC" up personal-switch-berlin-does-not-exist-xyz 2>&1) || true
if _i23v_hint_ok "$_t5b_err"; then
  pass "-e miss hints rc up takes a project directory (rip-cage-i23v)"
else
  fail "-e miss lacks the project-directory hint. Got: $_t5b_err"
fi

echo ""
echo "=== Test 5c: realpath miss names the project-directory form and the no-arg default ==="
_t5c_shim=$(mktemp -d)
_t5c_dir=$(mktemp -d)
printf '#!/bin/sh\nexit 1\n' > "$_t5c_shim/realpath"
chmod +x "$_t5c_shim/realpath"
_t5c_err=$(PATH="$_t5c_shim:$PATH" "$RC" up "$_t5c_dir" 2>&1) || true
if grep -q "does not exist" <<<"$_t5c_err" && _i23v_hint_ok "$_t5c_err"; then
  pass "realpath miss hints rc up takes a project directory (rip-cage-i23v)"
else
  fail "realpath miss lacks the project-directory hint. Got: $_t5c_err"
fi

echo ""
echo "=== Test 5d: --output json keeps PATH_NOT_FOUND and its message prefix ==="
_t5d_json=$("$RC" --output json up /tmp/does-not-exist-xyz123 2>/dev/null) || true
if printf '%s' "$_t5d_json" | jq -e '.code == "PATH_NOT_FOUND" and (.error | startswith("Path does not exist: /tmp/does-not-exist-xyz123"))' >/dev/null 2>&1; then
  pass "json PATH_NOT_FOUND code and message prefix unchanged"
else
  fail "json PATH_NOT_FOUND shape changed. Got: $_t5d_json"
fi
_t5d_json2=$(PATH="$_t5c_shim:$PATH" "$RC" --output json up "$_t5c_dir" 2>/dev/null) || true
if printf '%s' "$_t5d_json2" | jq -e '.code == "PATH_NOT_FOUND" and (.error | startswith("Path does not exist: "))' >/dev/null 2>&1; then
  pass "json PATH_NOT_FOUND code and prefix unchanged on the realpath-miss branch"
else
  fail "json realpath-miss shape changed. Got: $_t5d_json2"
fi
rm -f "$_t5c_shim/realpath"
rmdir "$_t5c_shim" "$_t5c_dir"

# --- Test 6: validate_path rejects non-directory (file) ---
echo ""
echo "=== Test 6: rc up rejects non-directory path ==="
temp_file=$(mktemp)
file_err=$("$RC" up "$temp_file" 2>&1) || true
if grep -q "not a directory" <<<"$file_err"; then
  pass "rc up rejects non-directory path"
else
  fail "rc up did not reject non-directory path. Got: $file_err"
fi
rm -f "$temp_file"

# --- Test 7: validate_path rejects control characters ---
echo ""
echo "=== Test 7: rc up rejects control characters in path ==="
# Use printf to embed a control char in the argument
ctrl_err=$("$RC" up $'/tmp/bad\x01dir' 2>&1) || true
if grep -q "control characters" <<<"$ctrl_err"; then
  pass "rc up rejects control characters"
else
  fail "rc up did not reject control characters. Got: $ctrl_err"
fi

# --- Test 8: validate_path accepts a valid path ---
echo ""
echo "=== Test 8: rc up accepts a valid path (dry-run, no Docker side-effects) ==="
# $test_dir used to be created by Test 2, which retired with the allowed-roots
# guard (rip-cage-ely4.9). Created here instead, where it is actually used --
# a fixture that outlives the case that made it is how a retirement leaves an
# unbound variable behind.
test_dir=$(mktemp -d)
# --dry-run: validation passes, no docker pull/build/create; image-agnostic.
# Runs under a throwaway HOME (never the operator's real ~/.claude): rc reads
# $HOME/.claude/skills, and a broken symlink there makes rc print a
# "Warning: asset symlink ... does not exist" line that is not a path rejection
# (rip-cage-fjz6). T8_HOME_PLANT=dangling plants one to prove the grep ignores it.
t8_home=$(mktemp -d)
mkdir -p "$t8_home/.claude/skills"
[[ "${T8_HOME_PLANT:-}" == dangling ]] && ln -s /nonexistent-fjz6-target "$t8_home/.claude/skills/dangling"
valid_rc=0
valid_err=$(HOME="$t8_home" RC_CAGE_CONF="$(cage_conf_for "$test_dir")" "$RC" --dry-run up "${T8_PATH:-$test_dir}" 2>&1) || valid_rc=$?
rm -f "$t8_home/.claude/skills/dangling"
rm -rf "$t8_home"
# Anchored to validate_path's own refusal text (cli/lib/path.sh), not any line
# that merely mentions "does not exist".
if grep -Eq "^Error: (path contains control characters|.* does not exist\.|.* is not a directory)" <<<"$valid_err"; then
  fail "rc up rejected valid path. Got: $valid_err"
elif [[ "$valid_rc" -ne 0 ]] || ! grep -q '^Would mount .* -> /workspace$' <<<"$valid_err"; then
  fail "rc up did not reach the dry run on a valid path (exit=$valid_rc). Got: $valid_err"
else
  pass "rc up accepted valid path (dry-run previews action without Docker)"
fi

# --- Test 9: validate_path JSON error output ---
echo ""
echo "=== Test 9: rc up --output json produces JSON error for invalid path ==="
# json_error writes to stdout; human errors go to stderr. Capture both.
# The subject is validate_path's OWN rejection, so the path must be invalid on
# its own terms. /tmp used to qualify only because it sat outside the allowed
# roots, which is no longer a thing a path can be. A regular FILE is the
# shape-invalid case that still maps to PATH_INVALID (a non-existent path
# returns PATH_NOT_FOUND, a different code with its own case above).
_t9_file=$(mktemp)
json_err=$("$RC" --output json up "$_t9_file" 2>/dev/null) || true
rm -f "$_t9_file"
if echo "$json_err" | jq -e '.code == "PATH_INVALID"' >/dev/null 2>&1; then
  pass "--output json produces PATH_INVALID error code"
else
  fail "--output json did not produce PATH_INVALID. Got: $json_err"
fi

# =============================================
# Part A: --dry-run
# =============================================

# --- Test 10: rc up --dry-run does not create container ---
echo ""
echo "=== Test 10: rc up --dry-run prints what would happen ==="
dryrun_dir=$(mktemp -d)
dryrun_out=$(RC_CAGE_CONF="$(cage_conf_for "$dryrun_dir")" "$RC" --dry-run up "$dryrun_dir" 2>&1) || true
if grep -q "Would create\|would_create\|Would build" <<<"$dryrun_out"; then
  pass "--dry-run reports what would happen"
else
  fail "--dry-run did not report action. Got: $dryrun_out"
fi
rmdir "$dryrun_dir" 2>/dev/null || true

# --- Test 11: rc up --dry-run --output json produces dry_run JSON ---
echo ""
echo "=== Test 11: rc up --dry-run --output json produces JSON ==="
dryrun_dir2=$(mktemp -d)
dryrun_json=$(RC_CAGE_CONF="$(cage_conf_for "$dryrun_dir2")" "$RC" --dry-run --output json up "$dryrun_dir2" 2>/dev/null) || true
# Accept any would_*_create action: would_create (image present), would_build_and_create
# (no registry, builds locally), or would_pull_and_create (registry configured + image
# absent — the CI default). The original assertion omitted would_pull_and_create, which
# only surfaced once Test 2 stopped building an image as a side effect.
if echo "$dryrun_json" | jq -e '.dry_run == true and (.action | startswith("would_"))' >/dev/null 2>&1; then
  pass "--dry-run --output json produces correct JSON"
else
  fail "--dry-run --output json incorrect. Got: $dryrun_json"
fi
rmdir "$dryrun_dir2" 2>/dev/null || true

# --- Test 12: rc destroy --dry-run with non-existent container fails ---
echo ""
echo "=== Test 12: rc destroy --dry-run with non-existent container errors ==="
# The default fake answers every inspect with 0; these two make the cage and its volumes absent.
destroy_rc=0
destroy_err=$(FAKE_MSB_INSPECT_FILE="$_FAKE_RT/no-such-cage" FAKE_MSB_NO_VOLUMES=1 "$RC" --dry-run destroy nonexistent-container-xyz 2>&1) || destroy_rc=$?
if [[ "$destroy_rc" -eq 2 ]] && grep -qF "Error: container nonexistent-container-xyz not found." <<<"$destroy_err"; then
  pass "--dry-run destroy errors on non-existent container"
else
  fail "--dry-run destroy did not report not-found (exit=$destroy_rc). Got: $destroy_err"
fi

# =============================================
# Part C: Agent context by reader (rip-cage-ylwn, ADR-003 D4 / ADR-009 D5)
# =============================================

# --- Test 13: CLAUDE.md imports the contributor instructions only ---
echo ""
echo "=== Test 13: CLAUDE.md is exactly the AGENTS.md import ==="
if printf '@AGENTS.md\n' | cmp -s - "${REPO_ROOT}/CLAUDE.md"; then
  pass "CLAUDE.md is exactly @AGENTS.md with a final newline"
else
  fail "CLAUDE.md is not the single AGENTS.md import"
fi

# --- Test 14: CLI reference tells rc callers to parse JSON ---
echo ""
echo "=== Test 14: CLI reference carries the output-parsing rule ==="
if grep -qF "Pass \`--output json\` when parsing rc output." "${REPO_ROOT}/docs/reference/cli-reference.md"; then
  pass "CLI reference carries the --output json parsing rule"
else
  fail "CLI reference is missing the --output json parsing rule"
fi

# --- Test 15: RETIRED (rip-cage-ely4.14) ---
# Asserted that AGENTS.md told a calling agent to set the allowed-roots variable before
# rc up. The allowed-roots guard is deleted (ADR-031 D2: there is nothing left
# to guard once every mount is an explicit line in the cage config), so the
# variable is read by nothing. The assertion had inverted into a control that
# would only stay green while the agent docs kept teaching a dead variable.

# --- Test 16: rc init is removed — verify it returns unknown-command (rip-cage-kt25) ---
echo ""
echo "=== Test 16: rc init returns unknown-command (removed in rip-cage-kt25) ==="
init_rc=0
init_err=$("$RC" init /tmp 2>&1) || init_rc=$?
if [[ "$init_rc" -eq 1 ]] && grep -q '^Usage: rc ' <<<"$init_err"; then
  pass "rc init falls through to usage (unknown command)"
else
  fail "rc init did not produce usage output (exit=$init_rc): $init_err"
fi

# --- Test 17: RETIRED with the allowed-roots warning (rip-cage-ely4.9) ---
# It asserted that an unset allowed-roots variable produces a stderr warning naming
# the variable. The variable is inert and the warning is gone (ADR-031 D2):
# there is no implicit root grant left to warn about, because there are no
# implicit mounts left to grant.

# --- Test 18: --env-file outside the workspace passes env-file validation ---
# rc up refuses only a missing or non-regular env file ("Validate env-file
# early" in cli/up.sh); where the file sits relative to the workspace does not
# matter. A cage config is needed to reach that check at all -- without one,
# rc up refuses with CAGE_CONFIG_MISSING first. The missing-file case proves
# the check runs on this path, so the accepted case cannot pass by an earlier
# refusal.
echo ""
echo "=== Test 18: rc up --env-file outside workspace is accepted; a missing one is refused ==="
env_ws_dir=$(mktemp -d)
env_file_dir=$(mktemp -d)
env_file_path="${env_file_dir}/test.env"
printf "TEST_VAR=hello\n" > "$env_file_path"
env_conf=$(cage_conf_for "$env_ws_dir")
env_missing_rc=0
env_missing_out=$(RC_CAGE_CONF="$env_conf" "$RC" --dry-run --output json up "$env_ws_dir" --env-file "${env_file_dir}/missing.env" 2>&1) || env_missing_rc=$?
if [[ "$env_missing_rc" -ne 0 ]] && grep -q "env file not found" <<<"$env_missing_out"; then
  pass "rc up refuses a missing --env-file with 'env file not found'"
else
  fail "rc up did not refuse a missing --env-file (exit=$env_missing_rc). Got: $env_missing_out"
fi
env_file_rc=0
# stdout only: the JSON document is the contract; rc's stderr warnings (this runs under the
# real HOME, so rip-cage-1spv's missing-projection-row warning can appear) are not part of it.
env_file_out=$(RC_CAGE_CONF="$env_conf" "$RC" --dry-run --output json up "$env_ws_dir" --env-file "$env_file_path" 2>/dev/null) || env_file_rc=$?
if [[ "$env_file_rc" -eq 0 ]] && ! grep -q "env file not found" <<<"$env_file_out" \
   && echo "$env_file_out" | jq -e '.dry_run == true' >/dev/null 2>&1; then
  pass "rc up --env-file outside workspace passes validation and reaches the dry run"
else
  fail "rc up --env-file outside workspace was refused (exit=$env_file_rc). Got: $env_file_out"
fi
rm -f "$env_file_path"
rmdir "$env_file_dir" 2>/dev/null || true
rmdir "$env_ws_dir" 2>/dev/null || true

# --- Cleanup ---
rmdir "$test_dir" 2>/dev/null || true

echo ""
echo "=== Results ==="
if [[ $FAILURES -eq 0 ]]; then
  echo "All tests passed!"
  exit 0
else
  echo "$FAILURES test(s) failed"
  exit 1
fi

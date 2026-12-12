#!/usr/bin/env bash
set -uo pipefail

# tests/test-auth-secret.sh -- host-tier tests for the msb --secret CCTOK
# non-possession bridge (rip-cage-ely4.7.17). The keychain -> mounted
# ~/.claude/.credentials.json possession path is retired, no fallback
# (ADR-031 D1/D5(a)); `rc auth` and the `rc up` pre-check are the only
# surfaces left, and this file is their host-tier proof.
#
# No container is booted here -- `rc auth` never touches msb/docker at all.
#
# EVERY `rc up` call in this file, --dry-run included, runs with FAKE docker
# + msb on PATH (see fake_runtime_bin in tests/_fake-runtime-lib.sh, same call-logged-shim idiom as
# tests/test-build-msb-load.sh). This file never reaches the real docker or
# msb binary for anything beyond the read-only image-identity captures the
# fix-round harness itself takes at start/end.
#
# WHY --dry-run ALSO needs fakes, not just the non-dry-run case: `rc up
# --dry-run` is NOT side-effect-free with real binaries. cli/up.sh's
# image-present branch runs the docker->msb layer-drift resync
# (_build_msb_load: docker save + msb load --tag of the image,
# rip-cage-7bs3/rip-cage-0v47) BEFORE the --dry-run exit -- it sits in the
# same before-any-`msb create` block as the CCTOK gate below, not behind the
# dry-run check. On 2026-09-28 this file's --dry-run cases (e)/(f2), run
# against the real binaries, rewrote the operator's msb `rip-cage:latest`
# cache this way (fix round 2 INCIDENT, brain:rip-cage). check_docker/
# check_msb (`docker info` / `msb --version`) also ran for real up to that
# point; the fakes satisfy those too, so no verb this file exercises ever
# reaches a real binary.
#
# Test (f) is the one NON-dry-run `rc up` in this file, and it is the one an
# earlier round ran from a git worktree of HEAD, where the CCTOK gate did not
# yet exist -- the real `rc up` fell through to the image-provisioning path
# and pulled+tagged+msb-loaded a real image (INCIDENT 2026-09-28, brain:
# rip-cage). Fix: (f), and now (e)/(f2) too, put FAKE docker + msb on PATH
# so check_docker/check_msb still pass (they only need `docker info` / `msb
# --version` to exit 0), the fake's empty-stdout answers make the
# image/container-presence probes read "absent" (so the dry-run's
# image-present-only resync branch is never entered), and each case's call
# log is asserted to hold NO pull/tag/save/load/create call from either
# binary -- side-effect-free no matter which gate runs first or is later
# removed.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# A dummy setup-token-shaped value: "sk-ant-oat" + 100 chars from
# [A-Za-z0-9_-] = 110 total, comfortably above _AUTH_SHAPE_MIN_LEN (80,
# cli/auth.sh) and below a real token's observed ~118. Never a real token --
# this repo never reads a real one but for a human-seeded file outside every
# test tree (RULING 2026-09-28 point 4 on the parent bead).
DUMMY_TOKEN="sk-ant-oatodJFCrnl2edlBDdz1C5Jau2RJtBRnlWmTSHf6pWkLUyifDLkDmWJ6UuVTAIjvFu7WICPhDeOZIiBOB-Y6sHrFH2ZUCr-lgotu2iX"

# _link_real_docker <scratch-home> -- give a scratch HOME the real docker
# CLI context (so `docker info` still resolves OrbStack/Desktop) without
# giving it anything else real (same idiom as tests/test-e2e-lifecycle.sh).
REAL_DOCKER_CFG="${HOME}/.docker"
_link_real_docker() {
  [[ -e "$REAL_DOCKER_CFG" ]] || return 0
  ln -sfn "$REAL_DOCKER_CFG" "${1}/.docker" 2>/dev/null || true
}

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

# _fresh_home -- a scratch HOME + XDG_CONFIG_HOME pair, isolated from the
# real ~/.claude, ~/.config/rip-cage and the real keychain (never read; this
# suite has no code path left that would even try).
_fresh_home() {
  local _h
  # Resolved with pwd -P: msb does not follow a host-side symlink in a bind
  # source, and on macOS /tmp IS a symlink to /private/tmp (measured, msb
  # 0.6.18, spike rip-cage-ely4.16). /tmp, not a /private/tmp template:
  # Linux has no /private (rip-cage-0sit).
  _h=$(mktemp -d /tmp/rc-auth-secret-XXXXXX) && _h=$(cd "$_h" && pwd -P) || return 1
  _link_real_docker "$_h"
  printf '%s\n' "$_h"
}

_cctok_file() {
  echo "${1}/.config/rip-cage/secrets/CCTOK"
}

# _write_cctok <home> <mode> <value> -- seed the secrets/CCTOK file.
_write_cctok() {
  local _home="$1" _mode="$2" _value="$3" _file
  _file=$(_cctok_file "$_home")
  mkdir -p "$(dirname "$_file")"
  printf '%s' "$_value" > "$_file"
  chmod "$_mode" "$_file"
}

# _cctok_conf <home> <proj> -- a minimal-but-real cage config declaring the
# CCTOK secret exactly as the shipped template does (share/rip-cage/cage.yaml.template).
_cctok_conf() {
  local _home="$1" _proj="$2" _conf="${1}/cage.yaml"
  cat > "$_conf" <<CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${_proj}:/workspace"
secrets:
  CCTOK:
    allow:
      - "api.anthropic.com"
env:
  CLAUDE_CODE_OAUTH_TOKEN: "\$MSB_CCTOK"
network:
  policy: none
  strict: false
  allow:
    - "api.anthropic.com:tcp:443"
CONF
  printf '%s\n' "$_conf"
}

# _plain_conf <home> <proj> -- a minimal-but-real cage config with NO secrets
# block at all (the common case: rc up must never look for CCTOK here).
_plain_conf() {
  local _proj="$2" _conf="${1}/cage.yaml"
  cat > "$_conf" <<CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${_proj}:/workspace"
network:
  policy: none
  strict: false
  allow:
    - "api.anthropic.com:tcp:443"
CONF
  printf '%s\n' "$_conf"
}

# =============================================================================
# (a) rc auth, no file at all -> non-zero, stderr names the path + setup-token
# =============================================================================
echo "=== Test (a): rc auth with no CCTOK file ==="
HOME_A=$(_fresh_home)
out_a=$(HOME="$HOME_A" XDG_CONFIG_HOME="${HOME_A}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_A" "$HOME_A/proj")" bash "$RC" auth 2>&1)
rc_a=$?
if [[ $rc_a -ne 0 ]]; then
  pass "(a) rc auth exits non-zero with no CCTOK file"
else
  fail "(a) rc auth exited 0 with no CCTOK file"
fi
if echo "$out_a" | grep -qF "$(_cctok_file "$HOME_A")"; then
  pass "(a) stderr names the exact CCTOK file path"
else
  fail "(a) stderr did not name the CCTOK file path: $out_a"
fi
if echo "$out_a" | grep -q "Save the value to" && ! echo "$out_a" | grep -q "claude setup-token"; then
  pass "(a) stderr says where to save the value, with no claude-specific hint"
else
  fail "(a) stderr did not carry the generic save hint (or carried the claude hint): $out_a"
fi
rm -rf "$HOME_A"

# =============================================================================
# (b) rc auth, 0644 file -> fails naming chmod 600
# =============================================================================
echo ""
echo "=== Test (b): rc auth with a 0644 CCTOK file ==="
HOME_B=$(_fresh_home)
_write_cctok "$HOME_B" 644 "$DUMMY_TOKEN"
out_b=$(HOME="$HOME_B" XDG_CONFIG_HOME="${HOME_B}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_B" "$HOME_B/proj")" bash "$RC" auth 2>&1)
rc_b=$?
if [[ $rc_b -ne 0 ]]; then
  pass "(b) rc auth exits non-zero on a 0644 file"
else
  fail "(b) rc auth exited 0 on a 0644 file"
fi
if echo "$out_b" | grep -q "chmod 600"; then
  pass "(b) stderr names the 'chmod 600' fix"
else
  fail "(b) stderr did not mention 'chmod 600': $out_b"
fi
if echo "$out_b" | grep -q "$DUMMY_TOKEN"; then
  fail "(b) the token value leaked into output"
else
  pass "(b) the token value never appears in output"
fi
rm -rf "$HOME_B"

# =============================================================================
# (c) rc auth, 0600 but malformed value -> fails
# =============================================================================
echo ""
echo "=== Test (c): rc auth with a malformed 0600 CCTOK value ==="
HOME_C=$(_fresh_home)
_write_cctok "$HOME_C" 600 "not-a-real-token"
out_c=$(HOME="$HOME_C" XDG_CONFIG_HOME="${HOME_C}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_C" "$HOME_C/proj")" bash "$RC" auth 2>&1)
rc_c=$?
if [[ $rc_c -ne 0 ]]; then
  pass "(c) rc auth exits non-zero on a malformed value"
else
  fail "(c) rc auth exited 0 on a malformed value"
fi
if echo "$out_c" | grep -qi "setup-token-shaped\|malformed\|does not hold"; then
  pass "(c) stderr names the shape problem"
else
  fail "(c) stderr did not describe the shape problem: $out_c"
fi
rm -rf "$HOME_C"

# Also cover: multi-line value is malformed (embedded newline, not just a
# trailing one -- $(...) already strips a single trailing newline).
echo ""
echo "=== Test (c2): rc auth with a multi-line CCTOK value ==="
HOME_C2=$(_fresh_home)
_write_cctok "$HOME_C2" 600 "${DUMMY_TOKEN}
second-line"
HOME="$HOME_C2" XDG_CONFIG_HOME="${HOME_C2}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_C2" "$HOME_C2/proj")" bash "$RC" auth >/dev/null 2>&1
rc_c2=$?
if [[ $rc_c2 -ne 0 ]]; then
  pass "(c2) rc auth exits non-zero on a multi-line value"
else
  fail "(c2) rc auth exited 0 on a multi-line value"
fi
rm -rf "$HOME_C2"

# =============================================================================
# (c3)-(c6) shape-check mutation coverage (rip-cage-ely4.7.17 fix round 1,
# finding 2): each of (c3)-(c5) breaks exactly ONE of the three shape rules
# in cli/auth.sh:_auth_secret_check (prefix / charset / length floor) while
# holding the other two valid, so each test is falsified by exactly one
# rule. (c6) is the positive control for the fourth clause -- a trailing
# newline is TOLERATED, not a shape violation.
# =============================================================================

# (c3) wrong prefix, otherwise a long, all-valid-charset value -- breaks
# ONLY the "sk-ant-oat" prefix rule.
echo ""
echo "=== Test (c3): right charset and length, WRONG prefix -> malformed ==="
HOME_C3=$(_fresh_home)
_write_cctok "$HOME_C3" 600 "sk-ant-xatPtYgjmUhBel31iEl2hpChYgCfrL1spNxnyVmihA-2O76UMFxFkM-R5Kjp1vRt_1fjORS-6ilI8ihN5KXSc7Tvo-hBKqFYY-kv5ZJ"
out_c3=$(HOME="$HOME_C3" XDG_CONFIG_HOME="${HOME_C3}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_C3" "$HOME_C3/proj")" bash "$RC" auth 2>&1)
rc_c3=$?
if [[ $rc_c3 -ne 0 ]]; then
  pass "(c3) rc auth exits non-zero on a wrong-prefix value"
else
  fail "(c3) rc auth exited 0 on a wrong-prefix value"
fi
if echo "$out_c3" | grep -qi "malformed\|does not hold"; then
  pass "(c3) stderr names the shape problem"
else
  fail "(c3) stderr did not describe the shape problem: $out_c3"
fi
rm -rf "$HOME_C3"

# (c4) right prefix, valid charset, but only 40 characters total -- breaks
# ONLY the length-floor rule (_AUTH_SHAPE_MIN_LEN=80, cli/auth.sh).
echo ""
echo "=== Test (c4): right prefix and charset, TOO SHORT -> malformed ==="
HOME_C4=$(_fresh_home)
_write_cctok "$HOME_C4" 600 "sk-ant-oatPtYgjmUhBel31iEl2hpChYgCfrL1sp"
out_c4=$(HOME="$HOME_C4" XDG_CONFIG_HOME="${HOME_C4}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_C4" "$HOME_C4/proj")" bash "$RC" auth 2>&1)
rc_c4=$?
if [[ $rc_c4 -ne 0 ]]; then
  pass "(c4) rc auth exits non-zero on a too-short value"
else
  fail "(c4) rc auth exited 0 on a too-short value"
fi
if echo "$out_c4" | grep -qi "malformed\|does not hold"; then
  pass "(c4) stderr names the shape problem"
else
  fail "(c4) stderr did not describe the shape problem: $out_c4"
fi
rm -rf "$HOME_C4"

# (c5) right prefix, long enough, but the body contains '/' and ':' (a
# pasted URL) -- breaks ONLY the [A-Za-z0-9_-] charset rule.
echo ""
echo "=== Test (c5): right prefix and length, contains '/' and ':' -> malformed ==="
HOME_C5=$(_fresh_home)
_write_cctok "$HOME_C5" 600 "sk-ant-oathttps://example.com/path:1234/PtYgjmUhBel31iEl2hpChYgCfrL1spNxnyVmihA-2O76UMFxFkM-R5Kjp1vR"
out_c5=$(HOME="$HOME_C5" XDG_CONFIG_HOME="${HOME_C5}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_C5" "$HOME_C5/proj")" bash "$RC" auth 2>&1)
rc_c5=$?
if [[ $rc_c5 -ne 0 ]]; then
  pass "(c5) rc auth exits non-zero on a value containing '/' and ':'"
else
  fail "(c5) rc auth exited 0 on a value containing '/' and ':'"
fi
if echo "$out_c5" | grep -qi "malformed\|does not hold"; then
  pass "(c5) stderr names the shape problem"
else
  fail "(c5) stderr did not describe the shape problem: $out_c5"
fi
rm -rf "$HOME_C5"

# (c6) positive control: a WELL-SHAPED value with one trailing newline byte
# in the file (e.g. `echo "$TOKEN" > file` instead of `printf '%s'`) is
# TOLERATED, not malformed -- $(cat) already strips exactly one trailing
# newline before _auth_secret_check ever sees the value.
echo ""
echo "=== Test (c6): well-shaped value with a trailing newline -> still valid ==="
HOME_C6=$(_fresh_home)
CCTOK_C6=$(_cctok_file "$HOME_C6")
mkdir -p "$(dirname "$CCTOK_C6")"
printf '%s\n' "$DUMMY_TOKEN" > "$CCTOK_C6"
chmod 600 "$CCTOK_C6"
out_c6=$(HOME="$HOME_C6" XDG_CONFIG_HOME="${HOME_C6}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_C6" "$HOME_C6/proj")" bash "$RC" auth 2>&1)
rc_c6=$?
if [[ $rc_c6 -eq 0 ]]; then
  pass "(c6) rc auth exits 0 on a well-shaped value with a trailing newline"
else
  fail "(c6) rc auth exited $rc_c6 on a well-shaped value with a trailing newline: $out_c6"
fi
rm -rf "$HOME_C6"

# =============================================================================
# (d) rc auth, 0600 well-shaped -> exits 0; token value never on stdout/stderr
# =============================================================================
echo ""
echo "=== Test (d): rc auth with a well-shaped 0600 CCTOK file ==="
HOME_D=$(_fresh_home)
_write_cctok "$HOME_D" 600 "$DUMMY_TOKEN"
out_d=$(HOME="$HOME_D" XDG_CONFIG_HOME="${HOME_D}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_D" "$HOME_D/proj")" bash "$RC" auth 2>&1)
rc_d=$?
if [[ $rc_d -eq 0 ]]; then
  pass "(d) rc auth exits 0 on a well-shaped 0600 file"
else
  fail "(d) rc auth exited $rc_d on a well-shaped 0600 file: $out_d"
fi
if echo "$out_d" | grep -qF "$DUMMY_TOKEN"; then
  fail "(d) the token value leaked into stdout/stderr"
else
  pass "(d) the token value never appears in stdout/stderr"
fi
# --output json: same verdict, still never the token value.
out_d_json=$(HOME="$HOME_D" XDG_CONFIG_HOME="${HOME_D}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_D" "$HOME_D/proj")" bash "$RC" --output json auth 2>&1)
rc_d_json=$?
if [[ $rc_d_json -eq 0 ]] && echo "$out_d_json" | jq -e '.status == "ok"' >/dev/null 2>&1; then
  pass "(d) --output json reports status ok"
else
  fail "(d) --output json did not report status ok: $out_d_json"
fi
if echo "$out_d_json" | grep -qF "$DUMMY_TOKEN"; then
  fail "(d) the token value leaked into --output json"
else
  pass "(d) --output json never carries the token value"
fi
rm -rf "$HOME_D"

# 'rc auth refresh' (or any other subcommand/arg) is a usage error pointing
# at bare 'rc auth' -- the possession-era refresh verb is retired.
echo ""
echo "=== Test (d2): rc auth refresh is just a missing PATH argument ==="
HOME_D2=$(_fresh_home)
out_d2=$(HOME="$HOME_D2" XDG_CONFIG_HOME="${HOME_D2}/.config" bash "$RC" auth refresh 2>&1)
rc_d2=$?
if [[ $rc_d2 -ne 0 ]]; then
  pass "(d2) rc auth refresh exits non-zero"
else
  fail "(d2) rc auth refresh exited 0 (should be a usage error)"
fi
if echo "$out_d2" | grep -qi "refresh does not exist"; then
  pass "(d2) 'refresh' is read as a PATH argument (rc up's grammar) and refused as absent"
else
  fail "(d2) 'refresh' was not refused as a missing path: $out_d2"
fi
rm -rf "$HOME_D2"

# =============================================================================
# (e) rc up --dry-run argv carries NO .credentials.json mount, even when
#     $HOME/.claude/.credentials.json exists in the temp HOME.
# =============================================================================
echo ""
echo "=== Test (e): rc up --dry-run never mounts .credentials.json ==="
HOME_E=$(_fresh_home)
PROJ_E="${HOME_E}/proj"
mkdir -p "$PROJ_E" "${HOME_E}/.claude"
git -C "$PROJ_E" init -q >/dev/null 2>&1
echo '{"fake":"creds"}' > "${HOME_E}/.claude/.credentials.json"
CONF_E=$(_plain_conf "$HOME_E" "$PROJ_E")
CALL_LOG_E=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_E=$(fake_runtime_bin "$CALL_LOG_E")
out_e=$(HOME="$HOME_E" XDG_CONFIG_HOME="${HOME_E}/.config" RC_CAGE_CONF="$CONF_E" PATH="${FAKE_BIN_E}:${PATH}" bash "$RC" up --dry-run "$PROJ_E" 2>&1)
rc_e=$?
argv_line_e=$(printf '%s\n' "$out_e" | grep '^Would run: msb create' || true)
if [[ $rc_e -eq 0 && -n "$argv_line_e" ]]; then
  pass "(e) rc up --dry-run produced the msb create argv"
else
  fail "(e) rc up --dry-run did not produce the msb create argv (exit=$rc_e): $out_e"
fi
if printf '%s\n' "$out_e" | grep -q "credentials.json"; then
  fail "(e) the dry-run output (Would-mount lines or argv) mentions credentials.json: $out_e"
else
  pass "(e) no credentials.json mount anywhere in the dry-run output, despite the file existing in HOME"
fi
# The REAL assertion this fix round exists for (same idiom as (f) below): the
# --dry-run preflight never reaches a provisioning-shaped docker/msb call,
# regardless of what "Would run:" prints.
if [[ -s "$CALL_LOG_E" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_E"; then
  fail "(e) the call log shows a provisioning call from --dry-run: $(cat "$CALL_LOG_E")"
else
  pass "(e) the call log holds no docker pull/tag/save or msb load/create call"
fi
rm -rf "$HOME_E" "$FAKE_BIN_E" "$CALL_LOG_E"

# =============================================================================
# (f) rc up with the template-declared CCTOK secret and no file/env -> fails
#     before msb, with the same message rc auth gives.
# =============================================================================
echo ""
echo "=== Test (f): rc up fails before msb when CCTOK is declared and absent ==="
HOME_F=$(_fresh_home)
PROJ_F="${HOME_F}/proj"
mkdir -p "$PROJ_F"
git -C "$PROJ_F" init -q >/dev/null 2>&1
CONF_F=$(_cctok_conf "$HOME_F" "$PROJ_F")
CALL_LOG_F=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_F=$(fake_runtime_bin "$CALL_LOG_F")
out_f=$(HOME="$HOME_F" XDG_CONFIG_HOME="${HOME_F}/.config" RC_CAGE_CONF="$CONF_F" PATH="${FAKE_BIN_F}:${PATH}" bash "$RC" up "$PROJ_F" 2>&1 </dev/null)
rc_f=$?
if [[ $rc_f -ne 0 ]]; then
  pass "(f) rc up exits non-zero when CCTOK is declared and no token is available"
else
  fail "(f) rc up exited 0 despite the declared CCTOK secret having no valid token"
fi
if echo "$out_f" | grep -qF "$(_cctok_file "$HOME_F")" && echo "$out_f" | grep -q "Save the value to"; then
  pass "(f) rc up's failure names the same file + save step as rc auth"
else
  fail "(f) rc up's failure message did not match rc auth's: $out_f"
fi
# The REAL assertion this finding exists for: the refusal happens before ANY
# provisioning-shaped call reaches docker or msb. A dead `grep -q '^Would
# run:'` check (a --dry-run-only string) would pass trivially on a real
# invocation regardless of whether provisioning ran -- this greps the actual
# call log instead.
if [[ -s "$CALL_LOG_F" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_F"; then
  fail "(f) the call log shows a provisioning call despite the CCTOK refusal: $(cat "$CALL_LOG_F")"
else
  pass "(f) the call log holds no docker pull/tag or msb load/create call"
fi
rm -rf "$HOME_F" "$FAKE_BIN_F" "$CALL_LOG_F"

# Negative control: the same CCTOK-declaring config, WITH a valid token,
# reaches argv assembly (proves (f) is a real refusal, not rc up always
# failing on a secrets: block).
echo ""
echo "=== Test (f2): rc up --dry-run with a VALID CCTOK reaches argv assembly ==="
HOME_F2=$(_fresh_home)
PROJ_F2="${HOME_F2}/proj"
mkdir -p "$PROJ_F2"
git -C "$PROJ_F2" init -q >/dev/null 2>&1
_write_cctok "$HOME_F2" 600 "$DUMMY_TOKEN"
CONF_F2=$(_cctok_conf "$HOME_F2" "$PROJ_F2")
CALL_LOG_F2=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_F2=$(fake_runtime_bin "$CALL_LOG_F2")
out_f2=$(HOME="$HOME_F2" XDG_CONFIG_HOME="${HOME_F2}/.config" RC_CAGE_CONF="$CONF_F2" PATH="${FAKE_BIN_F2}:${PATH}" bash "$RC" up --dry-run "$PROJ_F2" 2>&1)
if printf '%s\n' "$out_f2" | grep -q '^Would run: msb create'; then
  pass "(f2) a valid CCTOK reaches argv assembly (negative control for (f))"
else
  fail "(f2) a valid CCTOK still refused rc up --dry-run: $out_f2"
fi
if echo "$out_f2" | grep -qF "$DUMMY_TOKEN"; then
  fail "(f2) the token value leaked into rc up --dry-run output"
else
  pass "(f2) the token value never appears in rc up --dry-run output"
fi
# Same real assertion as (e)/(f): a VALID CCTOK reaching argv assembly must
# still never touch a provisioning-shaped docker/msb call under --dry-run.
if [[ -s "$CALL_LOG_F2" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_F2"; then
  fail "(f2) the call log shows a provisioning call from --dry-run: $(cat "$CALL_LOG_F2")"
else
  pass "(f2) the call log holds no docker pull/tag/save or msb load/create call"
fi
rm -rf "$HOME_F2" "$FAKE_BIN_F2" "$CALL_LOG_F2"

# =============================================================================
# (x1) rip-cage-n7kw.12.2: the gate is generic. It checks EVERY secret the
# config declares and names none. Two secrets, one good and one at 0644: the
# bad one is named with its mode, the good one is not blamed. Driven through
# ./rc auth and ./rc up --dry-run (gate order: before any msb call).
# =============================================================================
_two_secret_conf() {
  local _home="$1" _proj="$2" _conf="${1}/cage.yaml"
  cat > "$_conf" <<CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${_proj}:/workspace"
secrets:
  ALPHA_KEY:
    allow:
      - "api.example.com"
  BETA_KEY:
    allow:
      - "api.example.org"
network:
  policy: none
  strict: false
  allow:
    - "api.example.com:tcp:443"
CONF
  printf '%s\n' "$_conf"
}
_write_secret() {
  local _home="$1" _name="$2" _mode="$3" _value="$4" _f="${1}/.config/rip-cage/secrets/${2}"
  mkdir -p "$(dirname "$_f")"
  printf '%s' "$_value" > "$_f"
  chmod "$_mode" "$_f"
}

echo ""
echo "=== Test (x1): two secrets, one at 0644 -- rc auth and rc up --dry-run name it, not the good one ==="
HOME_M=$(_fresh_home)
PROJ_M="${HOME_M}/proj"
mkdir -p "$PROJ_M"
git -C "$PROJ_M" init -q >/dev/null 2>&1
CONF_M=$(_two_secret_conf "$HOME_M" "$PROJ_M")
_write_secret "$HOME_M" ALPHA_KEY 600 "alpha-value"
_write_secret "$HOME_M" BETA_KEY 644 "beta-value"
out_m=$(HOME="$HOME_M" XDG_CONFIG_HOME="${HOME_M}/.config" RC_CAGE_CONF="$CONF_M" bash "$RC" auth 2>&1)
rc_m=$?
if [[ $rc_m -ne 0 ]] && echo "$out_m" | grep -q "BETA_KEY" && echo "$out_m" | grep -q "0644" && ! echo "$out_m" | grep -q "ALPHA_KEY"; then
  pass "(x1) rc auth refuses, naming BETA_KEY and mode 0644, not blaming ALPHA_KEY"
else
  fail "(x1) rc auth (exit=$rc_m) did not name only BETA_KEY at 0644: $out_m"
fi
CALL_LOG_M=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_M=$(fake_runtime_bin "$CALL_LOG_M")
out_m2=$(HOME="$HOME_M" XDG_CONFIG_HOME="${HOME_M}/.config" RC_CAGE_CONF="$CONF_M" PATH="${FAKE_BIN_M}:${PATH}" bash "$RC" up --dry-run "$PROJ_M" 2>&1)
rc_m2=$?
if [[ $rc_m2 -ne 0 ]] && echo "$out_m2" | grep -q "BETA_KEY" && echo "$out_m2" | grep -q "0644" && ! echo "$out_m2" | grep -q "ALPHA_KEY" && ! echo "$out_m2" | grep -q '^Would run: msb create'; then
  pass "(x1) rc up --dry-run refuses, naming BETA_KEY and mode 0644, not blaming ALPHA_KEY"
else
  fail "(x1) rc up --dry-run (exit=$rc_m2) did not name only BETA_KEY at 0644: $out_m2"
fi
if [[ -s "$CALL_LOG_M" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_M"; then
  fail "(x1) the call log shows a provisioning call despite the refusal: $(cat "$CALL_LOG_M")"
else
  pass "(x1) the call log holds no provisioning call"
fi
# JSON: the renamed error code.
out_m3=$(HOME="$HOME_M" XDG_CONFIG_HOME="${HOME_M}/.config" RC_CAGE_CONF="$CONF_M" bash "$RC" --output json auth 2>&1)
if echo "$out_m3" | jq -e '.code == "AUTH_SECRET_INVALID"' >/dev/null 2>&1; then
  pass "(x1) rc auth --output json carries AUTH_SECRET_INVALID"
else
  fail "(x1) rc auth --output json lacks AUTH_SECRET_INVALID: $out_m3"
fi
# Fixing the mode turns both green (negative control).
chmod 600 "${HOME_M}/.config/rip-cage/secrets/BETA_KEY"
if HOME="$HOME_M" XDG_CONFIG_HOME="${HOME_M}/.config" RC_CAGE_CONF="$CONF_M" bash "$RC" auth >/dev/null 2>&1; then
  pass "(x1) both secrets 0600 -> rc auth exits 0"
else
  fail "(x1) both secrets 0600 but rc auth still refused"
fi
rm -rf "$HOME_M" "$FAKE_BIN_M" "$CALL_LOG_M"

echo ""
echo "=== Test (x2): an exported secret passes with no file; a symlinked secret file is refused ==="
HOME_N=$(_fresh_home)
PROJ_N="${HOME_N}/proj"
mkdir -p "$PROJ_N"
CONF_N=$(_two_secret_conf "$HOME_N" "$PROJ_N")
_write_secret "$HOME_N" ALPHA_KEY 600 "alpha-value"
if HOME="$HOME_N" XDG_CONFIG_HOME="${HOME_N}/.config" RC_CAGE_CONF="$CONF_N" BETA_KEY="from-the-shell" bash "$RC" auth >/dev/null 2>&1; then
  pass "(x2) a secret exported in the host shell passes with no file"
else
  fail "(x2) an exported secret was refused"
fi
printf '%s' "real-value" > "${HOME_N}/real-beta"
chmod 600 "${HOME_N}/real-beta"
ln -s "${HOME_N}/real-beta" "${HOME_N}/.config/rip-cage/secrets/BETA_KEY"
out_n=$(HOME="$HOME_N" XDG_CONFIG_HOME="${HOME_N}/.config" RC_CAGE_CONF="$CONF_N" bash "$RC" auth 2>&1)
rc_n=$?
if [[ $rc_n -ne 0 ]] && echo "$out_n" | grep -q "BETA_KEY" && echo "$out_n" | grep -q "symlink"; then
  pass "(x2) a symlinked secret file is refused, naming the secret"
else
  fail "(x2) symlinked secret file (exit=$rc_n): $out_n"
fi
rm -rf "$HOME_N"

echo ""
echo "=== Test (x3): a config with no secrets passes rc auth ==="
HOME_O=$(_fresh_home)
PROJ_O="${HOME_O}/proj"
mkdir -p "$PROJ_O"
CONF_O=$(_plain_conf "$HOME_O" "$PROJ_O")
if HOME="$HOME_O" XDG_CONFIG_HOME="${HOME_O}/.config" RC_CAGE_CONF="$CONF_O" bash "$RC" auth >/dev/null 2>&1; then
  pass "(x3) no declared secrets -> rc auth exits 0"
else
  fail "(x3) no declared secrets but rc auth refused"
fi
rm -rf "$HOME_O"

# =============================================================================
# (h)/(i) rip-cage-ely4.7.17 fix round 3, finding 1: _auth_file_mode
# (cli/auth.sh) must not concatenate a GNU `stat -f` failure's stdout with the
# GNU `stat -c` fallback's stdout. A fake `stat` on PATH stands in for each
# platform's real binary -- `rc auth` must accept a 0600 file under BOTH.
# =============================================================================

# _fake_stat_gnu <bindir> -- GNU coreutils shape: `-f FORMAT FILE` is "report
# the FILESYSTEM", not the file, so a file-mode format string like '%Lp'
# prints filesystem-status junk to stdout and still exits 1. `-c '%a' FILE`
# is the real GNU file-mode query and succeeds.
_fake_stat_gnu() {
  cat > "${1}/stat" <<'STUBEOF'
#!/usr/bin/env bash
case "$1" in
  -f)
    echo "1234567890 512 4096 65535 0 0 0 some junk filesystem status"
    exit 1
    ;;
  -c)
    if [[ "$2" == "%a" ]]; then
      # Real mode is always 0600 in this test's fixtures.
      echo "600"
      exit 0
    fi
    exit 1
    ;;
  *) exit 1 ;;
esac
STUBEOF
  chmod +x "${1}/stat"
}

# _fake_stat_bsd <bindir> -- BSD/macOS shape: `-f '%Lp' FILE` succeeds; `-c`
# is not a BSD stat flag at all and errors with empty stdout.
_fake_stat_bsd() {
  cat > "${1}/stat" <<'STUBEOF'
#!/usr/bin/env bash
case "$1" in
  -f)
    if [[ "$2" == "%Lp" ]]; then
      echo "600"
      exit 0
    fi
    exit 1
    ;;
  -c)
    exit 1
    ;;
  *) exit 1 ;;
esac
STUBEOF
  chmod +x "${1}/stat"
}

# =============================================================================
# (y) rip-cage-n7kw.12.2 revision: gate hardening.
# =============================================================================
_one_secret_conf() { # <home> <proj> <secret-name>
  local _conf="${1}/cage.yaml"
  cat > "$_conf" <<CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${2}:/workspace"
secrets:
  ${3}:
    allow:
      - "api.example.com"
network:
  policy: none
  strict: false
  allow:
    - "api.example.com:tcp:443"
CONF
  printf '%s\n' "$_conf"
}

echo ""
echo "=== Test (y1): a secret named like an rc internal variable is NOT bypassed by it ==="
HOME_Y1=$(_fresh_home)
PROJ_Y1="${HOME_Y1}/proj"
mkdir -p "$PROJ_Y1"
git -C "$PROJ_Y1" init -q >/dev/null 2>&1
for _n in SCRIPT_DIR OUTPUT_FORMAT path; do
  CONF_Y1=$(_one_secret_conf "$HOME_Y1" "$PROJ_Y1" "$_n")
  out_y1=$(HOME="$HOME_Y1" XDG_CONFIG_HOME="${HOME_Y1}/.config" RC_CAGE_CONF="$CONF_Y1" bash "$RC" auth 2>&1)
  rc_y1=$?
  if [[ $rc_y1 -ne 0 ]] && echo "$out_y1" | grep -q "Secret ${_n}: no file"; then
    pass "(y1) rc auth refuses secret ${_n} with no file and no exported variable"
  else
    fail "(y1) rc auth bypassed or mis-reported secret ${_n} (exit=$rc_y1): $out_y1"
  fi
  CALL_LOG_Y1=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
  FAKE_BIN_Y1=$(fake_runtime_bin "$CALL_LOG_Y1")
  out_y1u=$(HOME="$HOME_Y1" XDG_CONFIG_HOME="${HOME_Y1}/.config" RC_CAGE_CONF="$CONF_Y1" PATH="${FAKE_BIN_Y1}:${PATH}" bash "$RC" up --dry-run "$PROJ_Y1" 2>&1)
  rc_y1u=$?
  if [[ $rc_y1u -ne 0 ]] && echo "$out_y1u" | grep -q "Secret ${_n}: no file"; then
    pass "(y1) rc up --dry-run refuses secret ${_n} too (cmd_up locals do not leak in)"
  else
    fail "(y1) rc up --dry-run bypassed secret ${_n} (exit=$rc_y1u): $out_y1u"
  fi
  rm -rf "$FAKE_BIN_Y1" "$CALL_LOG_Y1"
done
# Control: genuinely exported in the environment still passes.
if HOME="$HOME_Y1" XDG_CONFIG_HOME="${HOME_Y1}/.config" RC_CAGE_CONF="$CONF_Y1" path="/x" bash "$RC" auth >/dev/null 2>&1; then
  pass "(y1) a secret exported in the environment still passes"
else
  fail "(y1) an exported secret was refused"
fi
rm -rf "$HOME_Y1"

echo ""
echo "=== Test (y2): the secrets DIRECTORY posture is part of the gate ==="
HOME_Y2=$(_fresh_home)
PROJ_Y2="${HOME_Y2}/proj"
mkdir -p "$PROJ_Y2"
git -C "$PROJ_Y2" init -q >/dev/null 2>&1
CONF_Y2=$(_one_secret_conf "$HOME_Y2" "$PROJ_Y2" ALPHA_KEY)
_write_secret "$HOME_Y2" ALPHA_KEY 600 "alpha-value"
chmod 777 "${HOME_Y2}/.config/rip-cage/secrets"
out_y2=$(HOME="$HOME_Y2" XDG_CONFIG_HOME="${HOME_Y2}/.config" RC_CAGE_CONF="$CONF_Y2" bash "$RC" auth 2>&1)
rc_y2=$?
if [[ $rc_y2 -ne 0 ]] && echo "$out_y2" | grep -q "writable by group or others" && echo "$out_y2" | grep -q "ALPHA_KEY"; then
  pass "(y2) rc auth refuses a 0777 secrets dir, naming the dir problem and the secret"
else
  fail "(y2) rc auth (exit=$rc_y2) did not refuse a 0777 secrets dir: $out_y2"
fi
CALL_LOG_Y2=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_Y2=$(fake_runtime_bin "$CALL_LOG_Y2")
out_y2u=$(HOME="$HOME_Y2" XDG_CONFIG_HOME="${HOME_Y2}/.config" RC_CAGE_CONF="$CONF_Y2" PATH="${FAKE_BIN_Y2}:${PATH}" bash "$RC" up --dry-run "$PROJ_Y2" 2>&1)
rc_y2u=$?
if [[ $rc_y2u -ne 0 ]] && echo "$out_y2u" | grep -q "writable by group or others"; then
  pass "(y2) rc up --dry-run refuses it too"
else
  fail "(y2) rc up --dry-run (exit=$rc_y2u) did not refuse a 0777 secrets dir: $out_y2u"
fi
chmod 700 "${HOME_Y2}/.config/rip-cage/secrets"
if HOME="$HOME_Y2" XDG_CONFIG_HOME="${HOME_Y2}/.config" RC_CAGE_CONF="$CONF_Y2" bash "$RC" auth >/dev/null 2>&1; then
  pass "(y2) the same secret passes once the directory is 0700"
else
  fail "(y2) still refused after chmod 700"
fi
rm -rf "$HOME_Y2" "$FAKE_BIN_Y2" "$CALL_LOG_Y2"

echo ""
echo "=== Test (y3): a secrets block that does not parse fails closed; mode 000 prints as 0000 ==="
HOME_Y3=$(_fresh_home)
PROJ_Y3="${HOME_Y3}/proj"
mkdir -p "$PROJ_Y3"
git -C "$PROJ_Y3" init -q >/dev/null 2>&1
CONF_Y3=$(_one_secret_conf "$HOME_Y3" "$PROJ_Y3" ALPHA_KEY)
sed -i.bak 's/^secrets:$/secrets: 5/; /^  ALPHA_KEY:$/,/^      - "api.example.com"$/d' "$CONF_Y3"
rm -f "${CONF_Y3}.bak"
out_y3=$(HOME="$HOME_Y3" XDG_CONFIG_HOME="${HOME_Y3}/.config" RC_CAGE_CONF="$CONF_Y3" bash "$RC" auth 2>&1)
rc_y3=$?
if [[ $rc_y3 -ne 0 ]] && echo "$out_y3" | grep -q "Cannot read secrets"; then
  pass "(y3) rc auth fails closed on an unusable secrets block"
else
  fail "(y3) rc auth (exit=$rc_y3) did not fail closed: $out_y3"
fi
CALL_LOG_Y3=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_Y3=$(fake_runtime_bin "$CALL_LOG_Y3")
out_y3u=$(HOME="$HOME_Y3" XDG_CONFIG_HOME="${HOME_Y3}/.config" RC_CAGE_CONF="$CONF_Y3" PATH="${FAKE_BIN_Y3}:${PATH}" bash "$RC" up --dry-run "$PROJ_Y3" 2>&1)
rc_y3u=$?
if [[ $rc_y3u -ne 0 ]] && echo "$out_y3u" | grep -q "Cannot read secrets" && ! echo "$out_y3u" | grep -q '^Would run: msb create'; then
  pass "(y3) rc up --dry-run fails closed on it too"
else
  fail "(y3) rc up --dry-run (exit=$rc_y3u) did not fail closed: $out_y3u"
fi
CONF_Y3B=$(_one_secret_conf "$HOME_Y3" "$PROJ_Y3" ALPHA_KEY)
_write_secret "$HOME_Y3" ALPHA_KEY 000 "alpha-value"
out_y3b=$(HOME="$HOME_Y3" XDG_CONFIG_HOME="${HOME_Y3}/.config" RC_CAGE_CONF="$CONF_Y3B" bash "$RC" auth 2>&1)
if echo "$out_y3b" | grep -q "is mode 0000, not 0600"; then
  pass "(y3) mode 000 is printed as 0000"
else
  fail "(y3) mode 000 not formatted as 0000: $out_y3b"
fi
rm -rf "$HOME_Y3" "$FAKE_BIN_Y3" "$CALL_LOG_Y3"

echo ""
echo "=== Test (y4): rc auth resolves its config like rc up (PATH, --conf, symlinked cwd) and falls back to the template ==="
HOME_Y4=$(_fresh_home)
PROJ_Y4="${HOME_Y4}/proj"
mkdir -p "$PROJ_Y4" "${HOME_Y4}/.config/rip-cage/projects"
git -C "$PROJ_Y4" init -q >/dev/null 2>&1
ln -s "$PROJ_Y4" "${HOME_Y4}/link"
NAME_Y4=$(bash -c "source '${RC}' 2>/dev/null; container_name '$PROJ_Y4'")
_one_secret_conf "$HOME_Y4" "$PROJ_Y4" ALPHA_KEY >/dev/null
mv "${HOME_Y4}/cage.yaml" "${HOME_Y4}/.config/rip-cage/projects/${NAME_Y4}.yaml"
# No ALPHA_KEY file: a hit on the project config is a refusal naming ALPHA_KEY.
out_y4=$(cd "$HOME_Y4" && HOME="$HOME_Y4" XDG_CONFIG_HOME="${HOME_Y4}/.config" bash "$RC" auth link 2>&1)
if echo "$out_y4" | grep -q "Secret ALPHA_KEY" && ! echo "$out_y4" | grep -q "no project config yet"; then
  pass "(y4) rc auth <symlink-to-project> resolves the project's config by its real path"
else
  fail "(y4) rc auth <symlink> did not resolve the project config: $out_y4"
fi
mkdir -p "${PROJ_Y4}/sub"
out_y4s=$(cd "${PROJ_Y4}/sub" && HOME="$HOME_Y4" XDG_CONFIG_HOME="${HOME_Y4}/.config" bash "$RC" auth 2>&1)
if echo "$out_y4s" | grep -q "no project config yet"; then
  pass "(y4) from a subdirectory the cage name differs, exactly as rc up derives it (no project config -> template)"
else
  fail "(y4) subdirectory did not behave like rc up: $out_y4s"
fi
out_y4c=$(cd "$HOME_Y4" && HOME="$HOME_Y4" XDG_CONFIG_HOME="${HOME_Y4}/.config" bash "$RC" auth --conf "${HOME_Y4}/.config/rip-cage/projects/${NAME_Y4}.yaml" 2>&1)
if echo "$out_y4c" | grep -q "Secret ALPHA_KEY"; then
  pass "(y4) rc auth --conf FILE reads that file"
else
  fail "(y4) --conf not honoured: $out_y4c"
fi
out_y4m=$(HOME="$HOME_Y4" XDG_CONFIG_HOME="${HOME_Y4}/.config" bash "$RC" auth --conf "${HOME_Y4}/nope.yaml" 2>&1)
rc_y4m=$?
if [[ $rc_y4m -ne 0 ]] && echo "$out_y4m" | grep -q "no cage config at" && ! echo "$out_y4m" | grep -q "no project config yet"; then
  pass "(y4) an explicit --conf that is missing is an error, never the template fallback"
else
  fail "(y4) missing --conf (exit=$rc_y4m): $out_y4m"
fi
# Onboarding: no project config at all -> the shipped template's secrets, one line saying so.
HOME_Y5=$(_fresh_home)
out_y5=$(HOME="$HOME_Y5" XDG_CONFIG_HOME="${HOME_Y5}/.config" bash "$RC" auth 2>&1)
rc_y5=$?
if [[ $rc_y5 -ne 0 ]] && [[ "$(echo "$out_y5" | grep -c "no project config yet; checking the shipped template's secrets")" == "1" ]] && echo "$out_y5" | grep -q "Secret CCTOK: no file"; then
  pass "(y4) no project config: checks the shipped template's secrets and says so once"
else
  fail "(y4) template fallback (exit=$rc_y5): $out_y5"
fi
_write_cctok "$HOME_Y5" 600 "$DUMMY_TOKEN"
if HOME="$HOME_Y5" XDG_CONFIG_HOME="${HOME_Y5}/.config" bash "$RC" auth >/dev/null 2>&1; then
  pass "(y4) template fallback passes once the token is saved (onboarding step 1)"
else
  fail "(y4) template fallback still refused with a valid token"
fi
rm -rf "$HOME_Y4" "$HOME_Y5"

echo ""
echo "=== Test (h): rc auth passes on a 0600 file under a GNU-shaped fake stat ==="
HOME_H=$(_fresh_home)
_write_cctok "$HOME_H" 600 "$DUMMY_TOKEN"
STAT_BIN_H=$(mktemp -d /tmp/rc-auth-secret-fakestat-XXXXXX)
_fake_stat_gnu "$STAT_BIN_H"
out_h=$(HOME="$HOME_H" XDG_CONFIG_HOME="${HOME_H}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_H" "$HOME_H/proj")" PATH="${STAT_BIN_H}:${PATH}" bash "$RC" auth 2>&1)
rc_h=$?
if [[ $rc_h -eq 0 ]]; then
  pass "(h) rc auth exits 0 on a 0600 file under a GNU-shaped fake stat"
else
  fail "(h) rc auth exited $rc_h on a 0600 file under a GNU-shaped fake stat: $out_h"
fi
rm -rf "$HOME_H" "$STAT_BIN_H"

echo ""
echo "=== Test (i): rc auth passes on a 0600 file under a BSD-shaped fake stat ==="
HOME_I=$(_fresh_home)
_write_cctok "$HOME_I" 600 "$DUMMY_TOKEN"
STAT_BIN_I=$(mktemp -d /tmp/rc-auth-secret-fakestat-XXXXXX)
_fake_stat_bsd "$STAT_BIN_I"
out_i=$(HOME="$HOME_I" XDG_CONFIG_HOME="${HOME_I}/.config" RC_CAGE_CONF="$(_cctok_conf "$HOME_I" "$HOME_I/proj")" PATH="${STAT_BIN_I}:${PATH}" bash "$RC" auth 2>&1)
rc_i=$?
if [[ $rc_i -eq 0 ]]; then
  pass "(i) rc auth exits 0 on a 0600 file under a BSD-shaped fake stat"
else
  fail "(i) rc auth exited $rc_i on a 0600 file under a BSD-shaped fake stat: $out_i"
fi
rm -rf "$HOME_I" "$STAT_BIN_I"

# =============================================================================
# (j)/(j2)/(k) rip-cage-ely4.7.17 fix round 4: ONE predicate,
# _mount_src_exposes_secrets_dir (cli/lib/protected_paths.sh), for "does this
# mount source equal or contain $XDG_CONFIG_HOME/rip-cage/secrets" -- true
# only when that directory EXISTS (the existence rule). (j) creates the dir and
# mounts ~/.config above it (refused, the secrets check runs before the
# authority check); (j2) is the negative control for the existence rule: a
# mount EQUAL to the secrets dir is not refused while the dir is absent. A
# plain ~/.config mount can no longer be used for the "contains, absent"
# direction: ~/.config contains the rc projects directory and is refused as an
# authority directory (ADR-032 D2, rip-cage-jdl2.3.1). The "contains, absent"
# direction is therefore asserted directly on the predicate in (j3) below --
# no rc up mount can reach it any more.
# The refusal carries its own JSON error code
# (SECRETS_DIR_INSIDE_MOUNT, distinct from CAGE_CONFIG_INSIDE_MOUNT).
# =============================================================================

# _conf_with_extra_mount <home> <proj> <extra-host> <extra-guest> -- a plain
# (no CCTOK) cage config with one extra mount line beyond the workspace, for
# probing an arbitrary host path directly. Same no-secret shape as
# _plain_conf.
_conf_with_extra_mount() {
  local _home="$1" _proj="$2" _extra_host="$3" _extra_guest="$4" _conf="${1}/cage.yaml"
  cat > "$_conf" <<CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${_proj}:/workspace"
  - "${_extra_host}:${_extra_guest}:ro"
network:
  policy: none
  strict: false
  allow:
    - "api.anthropic.com:tcp:443"
CONF
  printf '%s\n' "$_conf"
}

echo ""
echo "=== Test (j): rc up refuses a config mounting XDG_CONFIG_HOME when the secrets dir EXISTS ==="
HOME_J=$(_fresh_home)
PROJ_J="${HOME_J}/proj"
mkdir -p "$PROJ_J" "${HOME_J}/.config/rip-cage/secrets"
git -C "$PROJ_J" init -q >/dev/null 2>&1
CONF_J=$(_conf_with_extra_mount "$HOME_J" "$PROJ_J" "${HOME_J}/.config" "/home/agent/.config-leak")
CALL_LOG_J=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_J=$(fake_runtime_bin "$CALL_LOG_J")
out_j=$(HOME="$HOME_J" XDG_CONFIG_HOME="${HOME_J}/.config" RC_CAGE_CONF="$CONF_J" PATH="${FAKE_BIN_J}:${PATH}" bash "$RC" --output json up --dry-run "$PROJ_J" 2>&1)
rc_j=$?
if [[ $rc_j -ne 0 ]]; then
  pass "(j) rc up refuses a config mounting the secrets dir's parent when the dir exists"
else
  fail "(j) rc up exited 0 despite mounting the secrets dir's parent (dir exists): $out_j"
fi
if echo "$out_j" | grep -qF "${HOME_J}/.config/rip-cage/secrets"; then
  pass "(j) the refusal names the secrets dir"
else
  fail "(j) the refusal did not name the secrets dir: $out_j"
fi
if echo "$out_j" | grep -q '"code":"SECRETS_DIR_INSIDE_MOUNT"' || echo "$out_j" | grep -q 'SECRETS_DIR_INSIDE_MOUNT'; then
  pass "(j) the JSON error carries its own SECRETS_DIR_INSIDE_MOUNT code"
else
  fail "(j) the JSON error did not carry SECRETS_DIR_INSIDE_MOUNT: $out_j"
fi
if [[ -s "$CALL_LOG_J" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_J"; then
  fail "(j) the call log shows a provisioning call despite the refusal: $(cat "$CALL_LOG_J")"
else
  pass "(j) the call log holds no docker pull/tag/save or msb load/create call (refused before any msb call)"
fi
rm -rf "$HOME_J" "$FAKE_BIN_J" "$CALL_LOG_J"

echo ""
echo "=== Test (j2): a mount EQUAL to the secrets dir is not refused AS the secrets dir when the dir is ABSENT (existence rule); the absent source is refused as an absent source (rip-cage-1spv) ==="
HOME_J2=$(_fresh_home)
PROJ_J2="${HOME_J2}/proj"
mkdir -p "$PROJ_J2" "${HOME_J2}/.config"
git -C "$PROJ_J2" init -q >/dev/null 2>&1
# No secrets/ subdir created, and no CCTOK block in the config.
# The source is the (absent) secrets directory itself. It is not an authority
# directory, so only the existence rule decides.
CONF_J2=$(_conf_with_extra_mount "$HOME_J2" "$PROJ_J2" "${HOME_J2}/.config/rip-cage/secrets" "/home/agent/.config-leak")
CALL_LOG_J2=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_J2=$(fake_runtime_bin "$CALL_LOG_J2")
out_j2=$(HOME="$HOME_J2" XDG_CONFIG_HOME="${HOME_J2}/.config" RC_CAGE_CONF="$CONF_J2" PATH="${FAKE_BIN_J2}:${PATH}" bash "$RC" up --dry-run "$PROJ_J2" 2>&1)
rc_j2=$?
argv_line_j2=$(printf '%s\n' "$out_j2" | grep '^Would run: msb create' || true)
# rip-cage-1spv: a row whose host source is absent is refused before any msb
# call (msb would fail the boot naming only a hash), so rc up no longer reaches
# argv assembly here; what the existence rule still guarantees is that the
# refusal is NOT the secrets-dir one.
if [[ $rc_j2 -ne 0 && -z "$argv_line_j2" ]] && echo "$out_j2" | grep -q "host source does not exist"; then
  pass "(j2) rc up refuses the absent source as an absent source"
else
  fail "(j2) expected the absent-source refusal (exit=$rc_j2): $out_j2"
fi
if echo "$out_j2" | grep -q "SECRETS_DIR_INSIDE_MOUNT"; then
  fail "(j2) the secrets-dir refusal fired despite the directory not existing: $out_j2"
else
  pass "(j2) no secrets-dir refusal when the directory does not exist"
fi
if [[ -s "$CALL_LOG_J2" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_J2"; then
  fail "(j2) the call log shows a provisioning call from --dry-run: $(cat "$CALL_LOG_J2")"
else
  pass "(j2) the call log holds no docker pull/tag/save or msb load/create call"
fi
rm -rf "$HOME_J2" "$FAKE_BIN_J2" "$CALL_LOG_J2"

echo ""
echo "=== Test (j3): the secrets predicate itself — a mount CONTAINING the secrets dir is false while the dir is ABSENT, true once it exists ==="
HOME_J3=$(_fresh_home)
mkdir -p "${HOME_J3}/.config"
# Called directly: rc up cannot exercise this direction since ~/.config is an
# authority-directory refusal first (ADR-032 D2); the existence rule is the
# predicate's own and is proven here on the predicate.
j3_absent=$(HOME="$HOME_J3" XDG_CONFIG_HOME="${HOME_J3}/.config" bash -c 'source "$1/cli/lib/protected_paths.sh"; if _mount_src_exposes_secrets_dir "$HOME/.config"; then echo true; else echo false; fi' _ "$REPO_ROOT" 2>/dev/null)
mkdir -p "${HOME_J3}/.config/rip-cage/secrets"
j3_present=$(HOME="$HOME_J3" XDG_CONFIG_HOME="${HOME_J3}/.config" bash -c 'source "$1/cli/lib/protected_paths.sh"; if _mount_src_exposes_secrets_dir "$HOME/.config"; then echo true; else echo false; fi' _ "$REPO_ROOT" 2>/dev/null)
if [[ "$j3_absent" == "false" ]]; then
  pass "(j3) ~/.config does NOT expose the secrets dir while it is absent (existence rule)"
else
  fail "(j3) predicate returned '$j3_absent' for ~/.config with the secrets dir absent (expected false)"
fi
if [[ "$j3_present" == "true" ]]; then
  pass "(j3) ~/.config DOES expose the secrets dir once it exists (contains direction)"
else
  fail "(j3) predicate returned '$j3_present' for ~/.config with the secrets dir present (expected true)"
fi
rm -rf "$HOME_J3"

echo ""
echo "=== Test (k): rc up with an unrelated mount is NOT refused by the secrets-dir check ==="
HOME_K=$(_fresh_home)
PROJ_K="${HOME_K}/proj"
mkdir -p "$PROJ_K"
git -C "$PROJ_K" init -q >/dev/null 2>&1
CONF_K=$(_plain_conf "$HOME_K" "$PROJ_K")
CALL_LOG_K=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_K=$(fake_runtime_bin "$CALL_LOG_K")
out_k=$(HOME="$HOME_K" XDG_CONFIG_HOME="${HOME_K}/.config" RC_CAGE_CONF="$CONF_K" PATH="${FAKE_BIN_K}:${PATH}" bash "$RC" up --dry-run "$PROJ_K" 2>&1)
rc_k=$?
if [[ $rc_k -eq 0 ]]; then
  pass "(k) rc up with an unrelated mount is not refused"
else
  fail "(k) rc up with an unrelated mount was refused: $out_k"
fi
if echo "$out_k" | grep -qi "secrets"; then
  fail "(k) an unrelated mount unexpectedly triggered the secrets-dir refusal wording: $out_k"
else
  pass "(k) no secrets-dir refusal wording on an unrelated mount"
fi
rm -rf "$HOME_K" "$FAKE_BIN_K" "$CALL_LOG_K"

# =============================================================================
# (l)/(l2) rip-cage-ely4.7.17 fix round 4, re-aimed by rip-cage-1spv: rc used
# to MOUNT a skill symlink target's parent itself and checked it against the
# secrets dir. It mounts none now; the config's rows do (refused by the config
# checks), and `rc up` only SUGGESTS the row for a link no row reaches. The
# suggestion must be a line rc up would accept, so a parent that holds the
# secrets dir is never suggested -- the target alone is.
# =============================================================================
echo ""
echo "=== Test (l): a skill symlink whose target's parent is XDG_CONFIG_HOME is not suggested wholesale when secrets EXISTS ==="
HOME_L=$(_fresh_home)
PROJ_L="${HOME_L}/proj"
mkdir -p "$PROJ_L" "${HOME_L}/.claude/skills" "${HOME_L}/.config/skill-target" "${HOME_L}/.config/rip-cage/secrets"
git -C "$PROJ_L" init -q >/dev/null 2>&1
ln -s "${HOME_L}/.config/skill-target" "${HOME_L}/.claude/skills/my-skill"
CONF_L=$(_plain_conf "$HOME_L" "$PROJ_L")
sed -i.bak "s#^mounts:#mounts:\n  - \"${HOME_L}/.claude/skills:/home/agent/.rc-context/skills:ro\"#" "$CONF_L"
CALL_LOG_L=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_L=$(fake_runtime_bin "$CALL_LOG_L")
out_l=$(HOME="$HOME_L" XDG_CONFIG_HOME="${HOME_L}/.config" RC_CAGE_CONF="$CONF_L" PATH="${FAKE_BIN_L}:${PATH}" bash "$RC" up --dry-run "$PROJ_L" 2>&1)
rc_l=$?
argv_line_l=$(printf '%s\n' "$out_l" | grep '^Would run: msb create' || true)
if [[ $rc_l -eq 0 && -n "$argv_line_l" ]]; then
  pass "(l) rc up --dry-run still reaches argv assembly (a warning, not a refusal)"
else
  fail "(l) rc up --dry-run did not reach argv assembly (exit=$rc_l): $out_l"
fi
if printf '%s\n' "$argv_line_l" | grep -qF "${HOME_L}/.config"; then
  fail "(l) the msb create argv carries a ~/.config path: $argv_line_l"
else
  pass "(l) the msb create argv carries no ~/.config mount (rc adds no symlink parent)"
fi
if printf '%s\n' "$out_l" | grep -qE "^  - \"${HOME_L}/\.config:"; then
  fail "(l) the suggested row mounts the parent that holds the secrets dir: $out_l"
elif printf '%s\n' "$out_l" | grep -qxF "  - \"${HOME_L}/.config/skill-target:${HOME_L}/.config/skill-target:ro\"  # symlink skills/my-skill -> ${HOME_L}/.config/skill-target"; then
  pass "(l) the suggested row narrows to the target alone, never the parent holding the secrets dir"
else
  fail "(l) no narrowed suggestion in the output: $out_l"
fi
if [[ -s "$CALL_LOG_L" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_L"; then
  fail "(l) the call log shows a provisioning call from --dry-run: $(cat "$CALL_LOG_L")"
else
  pass "(l) the call log holds no docker pull/tag/save or msb load/create call"
fi
rm -rf "$HOME_L" "$FAKE_BIN_L" "$CALL_LOG_L"

echo ""
echo "=== Test (l2): a skill symlink parent (skill-src, outside every authority dir) IS the suggested row when secrets is ABSENT ==="
HOME_L2=$(_fresh_home)
PROJ_L2="${HOME_L2}/proj"
# The target's parent is ${HOME_L2}/code/skill-src (two below HOME: a direct child
# of HOME would narrow to the target), not ~/.config: ~/.config contains
# the rc projects directory, so that parent is an authority directory whether or
# not the secrets dir exists (ADR-032 D2, rip-cage-jdl2.3.1).
mkdir -p "$PROJ_L2" "${HOME_L2}/.claude/skills" "${HOME_L2}/code/skill-src/skill-target"
git -C "$PROJ_L2" init -q >/dev/null 2>&1
ln -s "${HOME_L2}/code/skill-src/skill-target" "${HOME_L2}/.claude/skills/my-skill"
CONF_L2=$(_plain_conf "$HOME_L2" "$PROJ_L2")
sed -i.bak "s#^mounts:#mounts:\n  - \"${HOME_L2}/.claude/skills:/home/agent/.rc-context/skills:ro\"#" "$CONF_L2"
CALL_LOG_L2=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_L2=$(fake_runtime_bin "$CALL_LOG_L2")
out_l2=$(HOME="$HOME_L2" XDG_CONFIG_HOME="${HOME_L2}/.config" RC_CAGE_CONF="$CONF_L2" PATH="${FAKE_BIN_L2}:${PATH}" bash "$RC" up --dry-run "$PROJ_L2" 2>&1)
rc_l2=$?
argv_line_l2=$(printf '%s\n' "$out_l2" | grep '^Would run: msb create' || true)
if [[ $rc_l2 -eq 0 && -n "$argv_line_l2" ]]; then
  pass "(l2) rc up --dry-run reaches argv assembly"
else
  fail "(l2) rc up --dry-run did not reach argv assembly (exit=$rc_l2): $out_l2"
fi
if printf '%s\n' "$out_l2" | grep -qxF "  - \"${HOME_L2}/code/skill-src:${HOME_L2}/code/skill-src:ro\"  # symlink skills/my-skill -> ${HOME_L2}/code/skill-src/skill-target"; then
  pass "(l2) the suggested row is the target's parent, same path"
else
  fail "(l2) the parent row was not suggested: $out_l2"
fi
if printf '%s\n' "$argv_line_l2" | grep -qF "${HOME_L2}/code/skill-src"; then
  fail "(l2) rc itself added the symlink parent to the msb create argv: $argv_line_l2"
else
  pass "(l2) rc adds no symlink-parent mount to the msb create argv"
fi
rm -rf "$HOME_L2" "$FAKE_BIN_L2" "$CALL_LOG_L2"


echo ""
# (m) rip-cage-ely4.7.17: the worktree mount's source is dirname(dirname(gitdir))
# from the workspace .git FILE (workspace content), mounted read-write. It must
# never be a dir containing the secrets dir. General hostile-gitdir hole:
# rip-cage-qyer.
echo "=== Test (m): a worktree gitdir whose main .git would be XDG_CONFIG_HOME is skipped when secrets EXISTS ==="
HOME_M=$(_fresh_home)
PROJ_M="${HOME_M}/proj"
mkdir -p "$PROJ_M" "${HOME_M}/.config/worktrees/wt1" "${HOME_M}/.config/rip-cage/secrets"
echo "gitdir: ${HOME_M}/.config/worktrees/wt1" > "${PROJ_M}/.git"
CONF_M=$(_plain_conf "$HOME_M" "$PROJ_M")
CALL_LOG_M=$(mktemp /tmp/rc-auth-secret-calllog-XXXXXX)
FAKE_BIN_M=$(fake_runtime_bin "$CALL_LOG_M")
out_m=$(HOME="$HOME_M" XDG_CONFIG_HOME="${HOME_M}/.config" RC_CAGE_CONF="$CONF_M" PATH="${FAKE_BIN_M}:${PATH}" bash "$RC" up --dry-run "$PROJ_M" 2>&1)
argv_line_m=$(printf '%s\n' "$out_m" | grep '^Would run: msb create' || true)
if [[ -z "$argv_line_m" ]]; then
  fail "(m) rc up --dry-run did not reach argv assembly: $out_m"
elif printf '%s\n' "$argv_line_m" | grep -q '/workspace/.git-main'; then
  fail "(m) the msb create argv carries the worktree mount over the secrets dir: $argv_line_m"
else
  pass "(m) the msb create argv carries NO /workspace/.git-main mount"
fi
if echo "$out_m" | grep -q "skipping worktree mount"; then
  pass "(m) stderr names the skipped worktree mount"
else
  fail "(m) stderr did not carry the worktree skip warning: $out_m"
fi
if [[ -s "$CALL_LOG_M" ]] && grep -Eq '^(docker (pull|tag|save)|msb (load|create))\b' "$CALL_LOG_M"; then
  fail "(m) the call log shows a provisioning call from --dry-run: $(cat "$CALL_LOG_M")"
else
  pass "(m) the call log holds no docker pull/tag/save or msb load/create call"
fi
rm -rf "$HOME_M" "$FAKE_BIN_M" "$CALL_LOG_M"

echo ""
echo "======================================"
if [[ $FAILURES -eq 0 ]]; then
  echo "ALL TESTS PASSED"
  exit 0
else
  echo "$FAILURES TEST(S) FAILED"
  exit 1
fi

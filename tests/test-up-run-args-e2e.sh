#!/usr/bin/env bash
# tests/test-up-run-args-e2e.sh — rip-cage-9oyh §3(i) end-to-end test (the
# CRITICAL, sole gate over cmd_up's create-path argv assembly).
#
# rip-cage-5iti (S10, msb migration test-suite port): the former
# helper-level companion, test-up-run-args-full-chain.sh, is RETIRED. Its
# hand-replica of cmd_up's create-path had drifted onto asserting RETIRED
# machinery (rc.mediator-ca-env / rc.egress.mode / an egress-rules.yaml
# bind mount into the deleted in-cage engine) as its own "chain completion"
# proof -- a rule-presence assertion on dead code (adversarial review
# finding, 2026-07-13). THIS test drives the REAL `cmd_up` (never a
# hand-copy) and captures the REAL `msb create` argv, so it already covers
# the full post-translation msb-flag surface with strictly higher fidelity
# than the retired replica ever had.
#
# Drives a REAL `rc --output json up <fixture>` through the content-keyed
# fake docker + fake msb (tests/golden-master/lib/fake-bin/{docker,msb} —
# see those files for the full CONTENT-KEYED contract). Per harness spec
# §3(i) rev.2: the shims respond by WHAT is inspected/created, never by
# call-order position -- so this test is robust to the decomposition
# reordering or adding/removing docker/msb calls, as long as their CONTENT
# is unchanged. `--output json` pins the JSON branch's `json_error` ->
# `exit 1` (cli/up.sh:_up_start_container + cli/lib/output.sh:json_error) so `msb create` failing (the shim's `create`
# handler always exits 1 after capturing argv, mirroring the pre-migration
# `docker run` shim's same deterministic-failure design) terminates
# deterministically.
#
# rip-cage-5iti (S10, msb migration test-suite port): retargeted from
# capturing `docker run`'s argv onto capturing `msb create`'s argv --
# rip-cage-rj68 (S6) rewrote _up_start_container onto
# `msb create --name NAME --log-level trace <flags...> IMAGE` (cli/up.sh)
# -- `docker run` is no longer on cmd_up's create-path call graph at all.
# `msb create` has no trailing command argument the way `docker run ...
# IMAGE sleep infinity` did (an msb sandbox's persistent-background boot is
# msb's own responsibility, not a caller-supplied keep-alive command), so
# the old "argv ends in sleep infinity" completion proof is retargeted to
# "argv ends in the image name" (the actual last positional arg
# _up_start_container appends) -- still proves the chain wasn't truncated
# mid-build, just against the real post-migration call shape.
#
# Wired into tests/run-host.sh (host-only tier — no live docker/msb daemon
# needed; the fake binaries on PATH replace the real ones entirely).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

GM_FAKEBIN="${SCRIPT_DIR}/golden-master/lib/fake-bin"
# rip-cage-n7kw.16.3: the stock image's descriptor, so rc knows the state dirs
# whose config rows it creates before msb create (tools[].state).
# shellcheck source=tests/golden-master/lib/scrub.sh
source "${SCRIPT_DIR}/golden-master/lib/scrub.sh"
FAILURES=0
TEST_HOME=""
TEST_WS=""
EXT_DIR=""       # populated fixture only: a directory OUTSIDE the sandbox HOME
P_PI_SKIP=""     # populated fixture only: PI_* passthrough values (empty = rc forwards nothing)
P_PI_CACHE=""

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 -- $2"; FAILURES=$((FAILURES + 1)); }

CAP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-up-args-e2e-cap-XXXXXX")   # rip-cage-1as6.17: every RUN_CAPTURE lives here; cleanup removes the dir
cleanup() {
  [[ -n "${TEST_HOME:-}" && -d "${TEST_HOME:-}" ]] && rm -rf "$TEST_HOME"
  [[ -n "${EXT_DIR:-}" && -d "${EXT_DIR:-}" ]] && rm -rf "$EXT_DIR"
  [[ -n "${CAP_DIR:-}" && -d "${CAP_DIR:-}" ]] && rm -rf "$CAP_DIR"
  return 0
}
trap cleanup EXIT

setup_sandbox() {
  TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/rc-up-args-e2e-XXXXXX")
  mkdir -p "${TEST_HOME}/.config/rip-cage"
  TEST_WS="${TEST_HOME}/workspace"
  mkdir -p "$TEST_WS"
}

teardown_sandbox() {
  [[ -n "${TEST_HOME:-}" ]] && rm -rf "$TEST_HOME"
  [[ -n "${EXT_DIR:-}" ]] && rm -rf "$EXT_DIR"
  TEST_HOME="" TEST_WS="" EXT_DIR="" P_PI_SKIP="" P_PI_CACHE=""
}

# run_real_up — drives the REAL `rc --output json up $TEST_WS` through the
# content-keyed docker+msb shims, configured so cmd_up takes the CREATE
# (new-sandbox) path: msb inspect -> absent (GM_DOCKER_STATE unset = shim
# default "absent"), bare `docker image inspect` -> success, version
# inspect -> matches RC_VERSION (image current, no provisioning branch).
# Sets RC_OUT/RC_ERR/RC_EXIT/RUN_CAPTURE (path to the captured `msb create`
# argv, one arg per line — empty/absent if `msb create` was never reached).
RC_OUT="" RC_ERR="" RC_EXIT=0 RUN_CAPTURE=""
UP_EXTRA=()   # extra `rc up` flags for a scenario (the full scenario below); empty elsewhere
run_real_up() {
  RUN_CAPTURE=$(mktemp "$CAP_DIR/rc-up-args-e2e-capture-XXXXXX")
  rm -f "$RUN_CAPTURE"  # shim appends; start absent so "never reached" is detectable
  local _outfile _errfile
  _outfile=$(mktemp) _errfile=$(mktemp)
  set +e
  PATH="${GM_FAKEBIN}:${PATH}" \
    HOME="$TEST_HOME" XDG_CONFIG_HOME="${TEST_HOME}/.config" XDG_STATE_HOME="${TEST_HOME}/.local/state" \
    RC_CAGE_CONF="$(cage_conf_for "$TEST_WS")" \
    GM_DOCKER_IMAGE_VERSION="$(cat "${REPO_ROOT}/VERSION" 2>/dev/null || echo unknown)" \
    GM_MSB_CREATE_CAPTURE="$RUN_CAPTURE" \
    PI_SKIP_VERSION_CHECK="$P_PI_SKIP" PI_CACHE_RETENTION="$P_PI_CACHE" \
    "$RC" --output json up ${UP_EXTRA[@]+"${UP_EXTRA[@]}"} "$TEST_WS" >"$_outfile" 2>"$_errfile" < /dev/null
  RC_EXIT=$?
  set -e 2>/dev/null || true
  set +e
  RC_OUT=$(cat "$_outfile")
  RC_ERR=$(cat "$_errfile")
  rm -f "$_outfile" "$_errfile"
}

# ---------------------------------------------------------------------------
# E1: the create path reaches `msb create` (proves the full argv-assembly
# chain cli/up.sh:'Creating container' -> cli/up.sh:_up_start_container actually executes end to
# end through the REAL cmd_up, not a hand-replica).
# ---------------------------------------------------------------------------
setup_sandbox
run_real_up

if [[ -f "$RUN_CAPTURE" ]]; then
  pass "E1: real cmd_up reaches 'msb create' (content-keyed shim captured the argv)"
else
  fail "E1: msb create reached" "no capture file written -- cmd_up never called 'msb create'. stdout=$RC_OUT stderr=$RC_ERR"
fi

# ---------------------------------------------------------------------------
# E2: `--output json`'s json_error -> exit 1 fires deterministically (the
# shim's `msb create` always exits 1 after capturing argv -- §3(i) F2).
# ---------------------------------------------------------------------------
if [[ "$RC_EXIT" -eq 1 ]]; then
  pass "E2: rc exits 1 (json_error -> exit 1 termination, per §3(i) F2)"
else
  fail "E2: deterministic exit 1" "expected exit 1, got $RC_EXIT. stdout=$RC_OUT stderr=$RC_ERR"
fi

if grep -q '"code"' <<<"$RC_OUT"; then
  pass "E2b: stdout carries a structured JSON error (\"code\" field)"
else
  fail "E2b: structured JSON error" "stdout did not contain a \"code\" field: $RC_OUT"
fi

# ---------------------------------------------------------------------------
# E3: the captured argv ends in the image name (proves the FULL chain ran
# -- an early abort would leave the capture file absent, already caught by
# E1; this additionally proves the array wasn't truncated mid-build).
# rip-cage-5iti (S10): `msb create` has no trailing command argument the way
# `docker run ... IMAGE sleep infinity` did -- an msb sandbox's
# persistent-background boot is msb's own responsibility, not a
# caller-supplied keep-alive command.
#
# REVISED by rip-cage-ely4.9: there is no trailing IMAGE either. The cage
# config's `image:` key selects the image and rc appends no positional at all
# (ADR-031 D2), so the argv now ENDS in a flag. Asserting the absence of an
# image positional is the stronger form of the same completeness check -- a
# regression that re-added one would be caught here rather than silently
# overriding every project's declared image.
# ---------------------------------------------------------------------------
_e3_last=$(tail -1 "$RUN_CAPTURE" 2>/dev/null)
if [[ -f "$RUN_CAPTURE" ]] && grep -qx -- "--conf" "$RUN_CAPTURE" && [[ "$_e3_last" != *"rip-cage:latest"* ]]; then
  pass "E3: captured msb-create argv carries --conf and no trailing image positional"
else
  fail "E3: argv completeness" "expected --conf present and no trailing image positional; last token was '${_e3_last}'. full argv: $(cat "$RUN_CAPTURE" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# E4: determinism -- two independent runs (fresh mktemp sandbox each) yield
# the same captured argv after scrubbing the per-run TEST_HOME path. Reuses
# lib/scrub.sh's `gm_scrub_root_script` (realpath-before-nominal, raw AND
# `tr -c 'A-Za-z0-9' '-'`-slugified forms -- the RC_HOST_PROJECT_KEY seam) rather than
# a bespoke regex: a private regex here previously only stripped the
# mktemp-random SUFFIX, leaving the ABSOLUTE TMPDIR PREFIX (machine/CI-
# specific, e.g. macOS /var/folders/... vs Linux /tmp) baked into the
# recorded snapshot -- false-RED on any host whose TMPDIR differs from the
# one that recorded it (2026-07-08 adversarial-review Finding 1). Must be
# called while $TEST_HOME still exists (realpath resolution needs the dir),
# i.e. BEFORE teardown_sandbox.
# ---------------------------------------------------------------------------
RUN1_ARGV=$(cat "$RUN_CAPTURE" 2>/dev/null | sed -E -e "$(gm_scrub_root_script "$TEST_HOME" "TEST_HOME" true)")
# rip-cage-vgtv.7: the ratchet (tests/test-argv-ratchet.sh) reads the LIVE argv,
# not the recorded snapshot, so a launch argument added to cli/ is named even
# before anyone re-records. It sets RC_ARGV_DUMP_DIR; nothing else does.
[[ -n "${RC_ARGV_DUMP_DIR:-}" ]] && printf '%s\n' "$RUN1_ARGV" > "${RC_ARGV_DUMP_DIR}/empty-home.argv"
teardown_sandbox

setup_sandbox
run_real_up
RUN2_ARGV=$(cat "$RUN_CAPTURE" 2>/dev/null | sed -E -e "$(gm_scrub_root_script "$TEST_HOME" "TEST_HOME" true)")
teardown_sandbox

if [[ -n "$RUN1_ARGV" && "$RUN1_ARGV" == "$RUN2_ARGV" ]]; then
  pass "E4: captured msb-create argv is deterministic across independent runs"
else
  fail "E4: argv determinism" "argv differs between two independent runs:
$(diff <(printf '%s\n' "$RUN1_ARGV") <(printf '%s\n' "$RUN2_ARGV"))"
fi

# ---------------------------------------------------------------------------
# E5: byte-identity net against a recorded golden snapshot (what the
# decomposition bead diffs against). `--record` writes it.
# ---------------------------------------------------------------------------
SNAPSHOT="${SCRIPT_DIR}/golden-master/snapshots/up-run-args-e2e.argv"
if [[ "${1:-}" == "--record" ]]; then
  mkdir -p "$(dirname "$SNAPSHOT")"
  printf '%s' "$RUN1_ARGV" > "$SNAPSHOT"
  echo "RECORDED: $SNAPSHOT"
elif [[ ! -f "$SNAPSHOT" ]]; then
  fail "E5: golden snapshot" "no recorded snapshot at $SNAPSHOT -- run: bash $0 --record"
else
  EXPECTED=$(cat "$SNAPSHOT")
  if [[ "$RUN1_ARGV" == "$EXPECTED" ]]; then
    pass "E5: captured docker-run argv matches the recorded golden snapshot"
  else
    fail "E5: golden snapshot match" "argv differs from the recorded baseline:
$(diff <(printf '%s\n' "$EXPECTED") <(printf '%s\n' "$RUN1_ARGV"))"
  fi
fi

# ===========================================================================
# POPULATED HOME (rip-cage-vgtv.3). The empty-HOME snapshot above holds none of
# the host-path-conditional arguments `rc up` adds: no git identity, no covers.
# This second snapshot plants one file or directory for every host condition
# `rc up` tests, so docs/reference/config.md's list of what rc adds can be
# checked against an argv that really contains them
# (tests/test-config-list-matcher.sh reads both snapshots). Nothing here reads
# a real HOME: every path is under a fresh mktemp dir, and the fixture files
# hold fixed text.
#
# Since rip-cage-1spv the HOME-keyed projections (skills, commands, agents,
# both CLAUDE.md, the pi text pieces) and the skill/agent symlink parents are
# rows in the cage config, never in this argv. The fixture still plants a
# source for every one of them, so P2 can assert their ABSENCE from the argv
# (test-up-projection-rows.sh asserts the rows' presence in a filled config).
# ===========================================================================
populate_sandbox() {
  local h="$TEST_HOME"
  EXT_DIR="${EXT_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/rc-up-args-ext-XXXXXX")}"
  mkdir -p "$h/.claude/skills/real-skill" "$h/.claude/commands" "$h/.claude/agents" \
    "$h/code/skill-src/linked-skill" "$h/code/agent-src" \
    "$h/.pi/agent/skills" "$h/.pi/agent/prompts" "$h/.pi/agent/roles" \
    "$EXT_DIR/outside-skill" "$EXT_DIR/pi-notes"
  echo "skill" > "$h/.claude/skills/real-skill/SKILL.md"
  echo "linked" > "$h/code/skill-src/linked-skill/SKILL.md"
  ln -s "$h/code/skill-src/linked-skill" "$h/.claude/skills/linked-skill"
  ln -s "$EXT_DIR/outside-skill" "$h/.claude/skills/outside-skill"
  echo "cmd" > "$h/.claude/commands/cmd.md"
  echo "agent" > "$h/.claude/agents/plain.md"
  echo "agent" > "$h/code/agent-src/linked.md"
  ln -s "$h/code/agent-src/linked.md" "$h/.claude/agents/linked.md"
  echo "global" > "$h/.claude/CLAUDE.md"
  echo "home" > "$h/CLAUDE.md"
  echo "p" > "$h/.pi/agent/skills/s.md"
  echo "p" > "$h/.pi/agent/prompts/p.md"
  echo "p" > "$h/.pi/agent/roles/r.md"
  echo "p" > "$h/.pi/agent/AGENTS.md"
  echo "p" > "$h/.pi/agent/SYSTEM.md"
  echo "p" > "$h/.pi/agent/APPEND_SYSTEM.md"
  echo "{}" > "$EXT_DIR/pi-settings.json"
  ln -s "$EXT_DIR/pi-settings.json" "$h/.pi/agent/settings.json"   # filtered leaf: never mounted
  printf '[user]\n\tname = Fixture User\n\temail = fixture@example.invalid\n' > "$h/.gitconfig"
  mkdir -p "$TEST_WS/.beads"
  echo '{"dolt_mode":"server"}' > "$TEST_WS/.beads/metadata.json"
  echo "3307" > "$TEST_WS/.beads/dolt-server.port"
  HOME="$h" XDG_CONFIG_HOME="$h/.config" git -C "$TEST_WS" init -q 2>/dev/null
  P_PI_SKIP="1" P_PI_CACHE="short"
}

# scrub_populated -- the TEST_HOME and EXT_DIR roots.
scrub_populated() {
  sed -E -e "$(gm_scrub_root_script "$TEST_HOME" "TEST_HOME" true)" \
         -e "$(gm_scrub_root_script "$EXT_DIR" "EXT_DIR" true)"
}

setup_sandbox
populate_sandbox
run_real_up
POP_ARGV=$(scrub_populated < "$RUN_CAPTURE" 2>/dev/null)
[[ -n "${RC_ARGV_DUMP_DIR:-}" ]] && printf '%s\n' "$POP_ARGV" > "${RC_ARGV_DUMP_DIR}/populated-home.argv"
teardown_sandbox

setup_sandbox
populate_sandbox
run_real_up
POP_ARGV2=$(scrub_populated < "$RUN_CAPTURE" 2>/dev/null)
teardown_sandbox

if [[ -n "$POP_ARGV" && "$POP_ARGV" == "$POP_ARGV2" ]]; then
  pass "P1: populated-HOME argv is deterministic across independent runs"
else
  fail "P1: populated argv determinism" "differs between two runs:
$(diff <(printf '%s\n' "$POP_ARGV") <(printf '%s\n' "$POP_ARGV2"))"
fi

# P2: the snapshot holds every variable the fixture planted a source for, and
# none of the projection mounts rc used to add (rip-cage-1spv): a source for
# each one exists under TEST_HOME, so an argv that still carried a row could not
# pass by the fixture simply lacking the source.
_p_missing=""
_p_expect() { grep -qxF -- "$1" <<<"$POP_ARGV" || _p_missing+=" [$1]"; }
_p_absent() { ! grep -qF -- "$1" <<<"$POP_ARGV" || _p_missing+=" [unexpected: $1]"; }
_p_expect "GIT_AUTHOR_NAME=Fixture User"
_p_expect "GIT_AUTHOR_EMAIL=fixture@example.invalid"
_p_absent "PI_SKIP_VERSION_CHECK="   # rc forwards no agent knob (rip-cage-n7kw.16.1 (c)); the fixture exports it
_p_absent "PI_CACHE_RETENTION="
_p_absent "rc.auth.credential-mounts.claude"  # no per-agent posture label (rip-cage-n7kw.16.1 (d))
_p_absent "rc.auth.credential-mounts.pi"
_p_expect "BEADS_DOLT_SERVER_MODE=1"
_p_expect "BEADS_DOLT_SERVER_HOST=host.microsandbox.internal"
_p_expect "BEADS_DOLT_SERVER_PORT=3307"
_p_absent ".rc-context"             # no skills/commands/agents/CLAUDE.md/pi projection row
_p_absent "<TEST_HOME>/.claude"     # nor any path under the host's ~/.claude
_p_absent "<TEST_HOME>/.pi"         # nor under ~/.pi
_p_absent "<TEST_HOME>/CLAUDE.md"
_p_absent "<TEST_HOME>/code/"       # nor a skill or agent symlink parent
_p_absent "outside-skill"           # nor a symlink target outside HOME
_p_absent "pi-settings.json"        # pi's cage-config leaves are never mounted from the host
if grep -q -- ".git/config:.*:ro" <<<"$POP_ARGV"; then :; else _p_missing+=" [a git cover for the repo in the workspace]"; fi
if [[ -z "$_p_missing" ]]; then
  pass "P2: the populated snapshot holds every variable the fixture planted a source for and no projection or symlink-parent mount"
else
  fail "P2: populated snapshot wrong" "$_p_missing
argv:
$POP_ARGV"
fi

POP_SNAPSHOT="${SCRIPT_DIR}/golden-master/snapshots/up-run-args-populated.argv"
if [[ "${1:-}" == "--record" ]]; then
  printf '%s' "$POP_ARGV" > "$POP_SNAPSHOT"
  echo "RECORDED: $POP_SNAPSHOT"
elif [[ ! -f "$POP_SNAPSHOT" ]]; then
  fail "P3: populated golden snapshot" "no recorded snapshot at $POP_SNAPSHOT -- run: bash $0 --record"
elif [[ "$POP_ARGV" == "$(cat "$POP_SNAPSHOT")" ]]; then
  pass "P3: populated-HOME argv matches the recorded golden snapshot"
else
  fail "P3: populated golden snapshot match" "argv differs from the recorded baseline:
$(diff <(cat "$POP_SNAPSHOT"; echo) <(printf '%s\n' "$POP_ARGV"))"
fi

# ===========================================================================
# FULL SCENARIO (rip-cage-vgtv.7 QA fold-in). The two snapshots above never pass
# --port/--cpus/--memory/--replace, plant no host-tool declaration, no nested
# repo and no protected name inside the workspace, so the argv branches behind
# them (-p, --cpus, --memory, --replace, --vsock, --tmpfs, --mount-file, hidden
# repo mount, rc.state-dir) were never in a snapshot the ratchet reads. This
# third scenario lights every optional branch, and dumps the real create argv
# plus the --dry-run argv. Only the ratchet (RC_ARGV_DUMP_DIR set) asks for it;
# it asserts nothing itself (tests/test-argv-ratchet.sh A2c checks the argv
# is not vacuous), and records no golden snapshot.
# ===========================================================================
populate_full_sandbox() {
  populate_sandbox
  local h="$TEST_HOME"
  # a git identity without a space: the --dry-run line is one space-joined string
  printf '[user]\n\tname = FixtureUser\n\temail = fixture@example.invalid\n' > "$h/.gitconfig"
  # a host-tool declaration beside the cage config (ADR-032 D2); argv[0] outside every mount
  mkdir -p "$h/bin"
  printf '#!/bin/sh\nexit 0\n' > "$h/bin/tool"; chmod 0755 "$h/bin/tool"
  printf 'tools:\n  demo:\n    verbs:\n      go:\n        argv: ["%s/bin/tool"]\n        timeout: 30s\n' "$h" \
    > "$h/.rc-test-cage-workspace.tools.yaml"
  # a nested repo (hidden-repo mount) and protected names inside the workspace (--tmpfs, --mount-file)
  mkdir -p "$TEST_WS/nested-repo" "$TEST_WS/.ssh"
  HOME="$h" XDG_CONFIG_HOME="$h/.config" git -C "$TEST_WS/nested-repo" init -q 2>/dev/null
  echo "x" > "$TEST_WS/.ssh/known"
  echo "SECRET=1" > "$TEST_WS/.env"
  # project config a host program runs commands from: the config locks (rip-cage-p4ss.3)
  mkdir -p "$TEST_WS/.claude" "$TEST_WS/.pi" "$TEST_WS/.vscode"
  echo '{}' > "$TEST_WS/.claude/settings.json"; echo '{}' > "$TEST_WS/.claude/settings.local.json"
  echo '{}' > "$TEST_WS/.mcp.json"; echo '[tools]' > "$TEST_WS/.mise.toml"
}

if [[ -n "${RC_ARGV_DUMP_DIR:-}" ]]; then
  setup_sandbox
  populate_full_sandbox
  UP_EXTRA=(--port 18080 --cpus 2 --memory 2G --replace)
  # the host-tool socket path is capped near 107 bytes; a long TMPDIR (the host gate's scratch root) overruns it
  RC_STATE_DIR=$(mktemp -d /tmp/rcs-XXXXXX); export RC_STATE_DIR
  run_real_up
  scrub_populated < "$RUN_CAPTURE" > "${RC_ARGV_DUMP_DIR}/full.argv" 2>/dev/null
  # the --dry-run argv: one "Would run:" line, split back into one argument per line
  _dry_out=$(mktemp)
  set +e
  PATH="${GM_FAKEBIN}:${PATH}" HOME="$TEST_HOME" XDG_CONFIG_HOME="${TEST_HOME}/.config" XDG_STATE_HOME="${TEST_HOME}/.local/state" \
    RC_CAGE_CONF="$(cage_conf_for "$TEST_WS")" \
    GM_DOCKER_IMAGE_VERSION="$(cat "${REPO_ROOT}/VERSION" 2>/dev/null || echo unknown)" \
    PI_SKIP_VERSION_CHECK="$P_PI_SKIP" PI_CACHE_RETENTION="$P_PI_CACHE" \
    "$RC" up --dry-run "${UP_EXTRA[@]}" "$TEST_WS" >"$_dry_out" 2>/dev/null < /dev/null
  set +e
  grep '^Would run: ' "$_dry_out" | head -1 | sed -e 's/^Would run: //' | tr ' ' '\n' \
    | scrub_populated > "${RC_ARGV_DUMP_DIR}/dry-run.argv"
  rm -f "$_dry_out"
  rm -rf "$RC_STATE_DIR"; unset RC_STATE_DIR
  UP_EXTRA=()
  teardown_sandbox
fi

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
exit "$FAILURES"

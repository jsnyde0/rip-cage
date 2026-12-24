#!/usr/bin/env bash
# E2E lifecycle test — exercises rc up/down/destroy + regression guards.
# ADR-013 D1/D3 (FIRM). Supersedes test-integration.sh.
#
# PORTED ONTO msb (rip-cage-neu7.8, ADR-029): the prior version was
# Docker-era-dead post-cutover (74 docker (ps|exec|inspect|rm|stop|start|
# volume) calls vs 4 msb refs) — `rc test --e2e` could not run green.
# Cage boot/resume/stop/destroy now go through the REAL `rc up`/`rc down`/
# `rc destroy --force` verbs (msb-backed, cli/lib/msb_runtime.sh); per-case
# in-cage probes go through `msb exec` directly (no docker exec anywhere);
# cage-state/label reads go through `_msb_sandbox_state`/`_msb_label`
# (sourced from `rc` itself, mirroring tests/test-security-model-injection.sh's
# `source "$RC"` pattern) instead of `docker inspect`. Teardown is
# `rc destroy <cage>`, which reaps BOTH rc-state-* and
# rc-history-* named volumes (cli/down_destroy.sh) — replaces the old
# `docker rm -f` + `docker volume rm` pair.
#
# FOLDED a5dk global-config isolation (per bead design): the setup block
# below exports a FRESH, empty temp XDG_CONFIG_HOME and unsets any
# pre-existing one, so neither the real host ~/.config/rip-cage (projects
# configs, secrets) NOR a host-set
# XDG_CONFIG_HOME env var can leak into the auth-warn matrix cases (which
# invoke `rc up` many times over the course of this file and would
# otherwise silently pick up ambient host config).
#
# DROPPED mechanisms (retired pre- or at the msb cutover — not ported):
#   - rc.egress label / RIP_CAGE_EGRESS toggle checks: the label and the
#     env var it read are gone (ADR-029 D2 engine-deletion sweep). `rc ls`
#     still emits an "egress"/"mode" JSON key for CLI-shape stability but it
#     is the inert "legacy" sentinel post-cutover (cli/ls.sh) — checks that
#     asserted rc.egress=on/off are replaced with cage-running-state +
#     source-path-label assertions (the actual lifecycle fact being
#     guarded), not dropped outright.
#   - The ssh cluster (checks 18a-18h in a still-earlier version) — already
#     removed pre-this-port per ADR-029 D3 (rip-cage-f1qo S5); nothing left
#     to re-express.
#   - The raw "docker start, snapshot multiplexer clients, docker stop" probe that
#     used to precede the real resume check: msb re-resolves EVERY --secret
#     binding from the host env at `msb start` time (confirmed live —
#     `msb start <cage>` on a cage with no `--secret` env pre-set errors
#     `invalid config: secret ... host environment variable ... is not
#     set`), so a bare `msb start` bypassing rc's own
#     `_up_prepare_resume_secrets` preflight is not a viable msb-native
#     substitute for "docker start". The regression this guarded (rc up
#     must not launch a new multiplexer client on an ALREADY-RUNNING cage
#     under non-TTY stdin) is asserted on rc's own output instead: the
#     SECOND (idempotent, already-running) "$RC" up call at the end of the
#     resume section must exit 0 and print the "is running" attach hint
#     (Check 16; the image ships no multiplexer, rip-cage-b8kd.24.7).
#
# NEEDS_CONTAINER (docker -- rc up's image-provisioning preflight) +
# NEEDS_MSB + a pre-loaded rip-cage:latest msb image. Self-skips (exit 0,
# SKIP: ...) when any prerequisite is missing -- never fakes a PASS.
#
# Runtime: ~90-180s warm cache. Set RC_E2E_REBUILD=1 to force rc build first.
# Run from host only; rc hard-exits when /etc/rip-cage/release is present.
#
# NAMING: rc container_name() derives from parent+basename of the workspace
# path, so each workspace is a direct subdir of a _host_scratch_mktemp_d dir
# and its cage is named "<hint>.XXXXXX-<subdir>": unique per run, and a harness
# scratch name the registry in tests/_scratch-cage-lib.sh accepts, so a later
# run can sweep what a SIGKILLed one stranded.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# PINNED SEPARATELY, and that is load-bearing (rip-cage-ely4.7.3): this suite
# `source`s rc further down, and rc sets SCRIPT_DIR to its OWN directory. Any
# later "${SCRIPT_DIR}/<test lib>" therefore resolves to the repo root and the
# source silently no-ops, leaving the helper undefined at call time. E2E_TESTS
# is set before that happens and never reassigned.
E2E_TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
IMAGE="rip-cage:latest"
MISE_IMAGE="rip-cage-x-e2e-mise:1"

# Short, symlink-free TMPDIR before the first mktemp below (rip-cage-6v34.6).
# This file deliberately builds its OWN config sandbox (the a5dk block further
# down), so it sources the lib for the scratch-root export ONLY and never calls
# _host_sandbox_setup. See tests/_host-sandbox-lib.sh for why macOS's default
# /var/folders root breaks cage creation on msb >= 0.6.9.
# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
# The cage registry: sourced here, before `source "$RC"` reassigns SCRIPT_DIR
# and before any per-case HOME override.
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"

PASS=0; FAIL=0; TOTAL=0
check() {
  local name="$1" result="$2" detail="${3:-}"
  TOTAL=$((TOTAL + 1))
  if [[ "$result" == "pass" ]]; then
    echo "PASS  [$TOTAL] $name${detail:+ -- $detail}"
    PASS=$((PASS + 1))
  else
    echo "FAIL  [$TOTAL] $name${detail:+ -- $detail}"
    FAIL=$((FAIL + 1))
  fi
}

# info: a line that checked nothing (a skipped step). Prints INFO, never
# PASS, so the PASS count only counts real assertions (rip-cage-b8kd.28).
info() {
  local name="$1" detail="${2:-}"
  TOTAL=$((TOTAL + 1))
  echo "INFO  [$TOTAL] $name${detail:+ -- $detail}"
}

# ---------------------------------------------------------------------------
# Guards: docker + msb + image. Self-skip (exit 0) when any is missing --
# never fake a PASS. (rc up needs BOTH runtimes: docker for image
# provisioning, msb for the sandbox lifecycle -- check_docker, then the msb calls in cli/up.sh.)
# ---------------------------------------------------------------------------
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "SKIP: docker not available/responsive -- skipping $(basename "$0")"
  exit 0
fi
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not available -- skipping $(basename "$0")"
  exit 0
fi
if ! msb image list --format json >/dev/null 2>&1; then
  echo "SKIP: msb not responsive -- skipping $(basename "$0")"
  exit 0
fi
if ! grep -qF "\"reference\": \"${IMAGE}\"" <<<"$(msb image list --format json 2>/dev/null)"; then
  echo "SKIP: ${IMAGE} not loaded into msb -- skipping $(basename "$0") (run: rc build)"
  exit 0
fi

# ---------------------------------------------------------------------------
# a5dk global-config isolation (folded into this bead per driver ruling).
#
# A fresh, empty temp XDG_CONFIG_HOME (rc reads no global config.yaml or
# tools.yaml since ADR-031 D2; the per-cage config is written into it below),
# plus an explicit unset of any
# ALREADY-EXPORTED XDG_CONFIG_HOME so the auth-warn matrix (cases 1-6 below,
# each of which invokes rc up) cannot pick up either the real host
# ~/.config/rip-cage OR a hostile/pre-set
# XDG_CONFIG_HOME from the calling environment. Removed in CLEANUP.
# ---------------------------------------------------------------------------
# REAL_MSB_HOME: captured HERE, before any HOME override below, so a later
# per-case HOME override (auth-warn cases 5/6, which need a FRESH $HOME to
# hide real host credential files) can still point msb's OWN state
# (sandboxes registry + local image cache) back at the real, ALREADY-
# msb-load'ed microsandbox home via MSB_HOME. Two independent findings
# forced this: (1) msb derives its per-sandbox agent-relay Unix socket path
# from $HOME by default, and macOS's mktemp default TMPDIR is long enough
# that a temp-HOME override alone overflows the 104-byte AF_UNIX path limit
# ("agent relay socket path is too long"); (2) msb's local image cache is
# ALSO keyed off $HOME, so a temp HOME sees a genuinely empty cache and
# `rip-cage:latest` (loaded once into the real home by `rc build`) is
# invisible there, forcing a doomed registry pull. Pointing MSB_HOME at the
# real, unmodified microsandbox home sidesteps both -- it is the exact same
# path msb already defaults to when $HOME is untouched, so this is not a
# second/divergent msb state, just an explicit pin decoupled from the
# credential-hiding $HOME override.
REAL_MSB_HOME="${MSB_HOME:-${HOME}/.microsandbox}"

# Same problem, same shape, for DOCKER (rip-cage-ely4.7.11, measured 2026-09-17).
# `rc up` preflights the docker daemon, and docker resolves its context -- on
# macOS the Docker Desktop / OrbStack socket -- through $HOME/.docker. Under the
# credential-hiding scratch HOME below, that directory does not exist, the
# preflight fails with "Docker daemon is not reachable", and auth-warn cases 5
# and 6 never start a cage at all: they failed on the fixture, not on the
# auth-warn behaviour they exist to check. Symptom was identical to a stopped
# daemon, and their log lived in a dir CLEANUP wiped, so the evidence vanished
# every run (see _keep_log above).
#
# _link_real_docker <scratch-home> gives that HOME the real docker context and
# NOTHING else. The point of the scratch HOME is that ~/.claude, ~/.claude.json
# and ~/.pi are absent; a symlink to ~/.docker leaves all three absent.
REAL_DOCKER_CFG="${HOME}/.docker"
_link_real_docker() {
  [[ -e "$REAL_DOCKER_CFG" ]] || return 0
  ln -sfn "$REAL_DOCKER_CFG" "${1}/.docker" 2>/dev/null || true
}

unset XDG_CONFIG_HOME
GLOBAL_CFG_TMP=$(_host_scratch_mktemp_d cfg)
mkdir -p "${GLOBAL_CFG_TMP}/rip-cage"
export XDG_CONFIG_HOME="$GLOBAL_CFG_TMP"

CONTAINER_NAME=""           # read back after the first rc up
E2E_TMP=""
E2E_TMP2=""
AUTH_TMP=""
DCG_TMP=""
MISE_TMP=""

# shellcheck source=/dev/null
source "$RC" 2>/dev/null

# _find_cage_by_source_path REALPATH -- msb-native counterpart to the old
# `docker ps -a --filter "label=rc.source.path=<realpath>"` lookup. Iterates
# every real msb sandbox and returns the first whose rc.source.path label
# matches. Needed because a name-collision case (check below) makes the
# resulting cage name NOT simply container_name(path).
_find_cage_by_source_path() {
  local target="$1" n src
  # SAFETY: never match on an empty target -- a cage genuinely lacking a
  # rc.source.path label reads back as "" from _msb_label, which would
  # otherwise false-positive-match an accidentally-empty caller argument.
  [[ -z "$target" ]] && return 1
  while IFS= read -r n; do
    [[ -z "$n" ]] && continue
    src=$(_msb_label "$n" "rc.source.path" 2>/dev/null || true)
    if [[ -n "$src" && "$src" == "$target" ]]; then
      echo "$n"
      return 0
    fi
  done < <(msb list --format json 2>/dev/null | jq -r '.[].name' 2>/dev/null)
  return 1
}

# _rc_test_only_known_exceptions_failed OUTPUT_FILE -- true (0) iff `rc test`
# produced at least one real PASS line AND every FAIL line in its output
# belongs to a DOCUMENTED, already-accepted msb-network-model gap:
#   - "CAGE_HOST_ADDR resolves" -- init-rip-cage.sh's host-bridge detection
#     assumes Docker's bridge network (`host.docker.internal` is a real,
#     resolvable DNS entry there); msb has no equivalent bridge, so this
#     legitimately fails on every msb cage today (test-safety-stack.sh's
#     own SKIP_HOST_BRIDGE seam already anticipates "air-gapped cages...
#     legitimately fail" -- msb's default posture IS that case).
#   - "DNS resolution (github.com)" -- depends on github.com being egress-
#     allowed for THIS workspace; can legitimately fail on a workspace
#     whose .rip-cage.yaml doesn't carry it.
#   - "At least one skill present" -- zero skills is CORRECT under this
#     script's own isolated-config fixture (the cage config written into
#     the XDG_CONFIG_HOME set up above, with no row for a skill link's
#     target). Attributed by
#     direct measurement on a fixture cage (rip-cage-6v34.10): the floor
#     mount is healthy and delivers all 36 entries, but ~/.claude/skills
#     entries are RELATIVE symlinks (`../../code/personal/dotpi/agent/
#     skills/<name>`) that resolve cage-side to /home/agent/code/..., a
#     path that only exists when the operator's config mounts it there.
#     Without that row the path does not
#     exist, and all 36 resolve to nothing -- `rc doctor` reports it
#     exactly: "skills-mount : WARN -- 36 entries, 36 broken symlink(s)"
#     (the same cage under the real config reports 1 broken of 36). This is
#     the documented projection contract (CLAUDE.md, "Skill-source
#     symlinks", rip-cage-1pgp.1) behaving as designed, not a regression.
#     Note the arm is HOST-COMPOSITION-DEPENDENT either way: on a host
#     whose ~/.claude/skills held real directories it would pass under the
#     same fixture. That dependence is why a lifecycle-focused check must
#     not assert on it -- covering skills delivery is test-skills.sh's job,
#     against a fixture that actually composes a skills mount.
# This exact pair is the documented finding from the msb migration itself
# (tests/test-msb-test-live-probe.sh's header comment, bead rip-cage-
# tsf2.1): "a real, expected consequence of the stricter msb network
# model, not a regression in cli/test.sh's CLI wiring". Filtering them out
# here means THIS lifecycle-focused check only fails on an ACTUAL
# lifecycle/build regression, never on this separately-scoped, already-
# accepted gap.
#
# This fixture's config has no projection row and no CCTOK secret; those
# checks print SKIP for the absent row, not FAIL (rip-cage-sd5r), so they
# need no entry here.
_RC_TEST_KNOWN_EXCEPTIONS='CAGE_HOST_ADDR resolves|DNS resolution \(github\.com\)|At least one skill present'
_rc_test_unexpected_fails() {
  grep '^FAIL' "$1" | grep -vE "$_RC_TEST_KNOWN_EXCEPTIONS" || true
}
# _rc_test_unfinished_suites OUTPUT_FILE -- name each suite whose closing line is
# absent. A suite that dies half-way makes `rc test` exit 1 with no FAIL line of
# its own, and a known-exception FAIL from another suite would then explain the
# exit away (rip-cage-0q4y). Three suites share the "=== Results:" ending.
_rc_test_unfinished_suites() {
  local _n
  grep -q '^=== Floor: [0-9]' "$1" || echo "floor-probe.sh"
  _n=$(grep -c '^=== Results: [0-9]' "$1" || true)
  [[ "$_n" -eq 3 ]] || echo "one of test-safety-stack.sh, test-skills.sh, test-bd-roundtrip.sh (${_n} of 3 Results lines)"
  grep -qE '^=== Recipe Smoke Summary: |^INFO: .*recipe smoke tests' "$1" || echo "run-recipe-smokes.sh"
  grep -qE '^host-tool checks: [0-9]' "$1" || echo "test-host-tool.sh"
}
_rc_test_only_known_exceptions_failed() {
  local outfile="$1" status="$2" real_fails
  # A PASS numbered past [0] is in-guest; a non-zero exit needs a FAIL line that explains it.
  grep -qE '^PASS +\[[1-9]' "$outfile" || return 1
  [[ "$status" -eq 0 ]] || grep -q '^FAIL' "$outfile" || return 1
  [[ -z "$(_rc_test_unfinished_suites "$outfile")" ]] || return 1
  real_fails=$(_rc_test_unexpected_fails "$outfile")
  [[ -z "$real_fails" ]]
}

CLEANUP() {
  local cleanup_status=$?
  # Cages are destroyed by _scratch-cage-lib.sh's trap, which runs before this
  # one and reaches ONLY names this run registered -- never a name obtained by
  # enumerating `msb list` and matching a source-path glob. That shape once
  # destroyed an operator's live cage when a staging root was still empty
  # (rip-cage-neu7.8 incident, rip-cage-neu7.9 hardening).
  # The config generator makes this empty folder in the real home, one per run.
  # rmdir, not rm: a folder with anything in it stays.
  [[ -n "$E2E_TMP"  ]] && rmdir "${HOME}/.claude/sessions/$(basename "$E2E_TMP")-e2e-test" 2>/dev/null
  [[ -n "$E2E_TMP"  ]] && rm -rf "$E2E_TMP"
  [[ -n "$E2E_TMP2" ]] && rm -rf "$E2E_TMP2"
  [[ -n "$AUTH_TMP" ]] && rm -rf "$AUTH_TMP"
  [[ -n "$DCG_TMP"  ]] && rm -rf "$DCG_TMP"
  [[ -n "$MISE_TMP" ]] && { mise_recipe_image_rm "$MISE_IMAGE"; rm -rf "$MISE_TMP"; }
  [[ -n "$GLOBAL_CFG_TMP" ]] && rm -rf "$GLOBAL_CFG_TMP"
  [[ -n "${TTY_GUARD_TMP:-}" ]] && rm -rf "$TTY_GUARD_TMP"
  # Keep diagnostic logs only when a check failed; a passing run has nothing
  # to diagnose and must not accumulate one directory per invocation.
  if [[ "$cleanup_status" -eq 0 && "$FAIL" -eq 0 && -n "${KEPT_LOGS:-}" ]]; then
    rm -rf "$KEPT_LOGS"
  fi
  # Per-cage rc-mise-cache-<cage> volumes go with `rc destroy` (ADR-015 D2).
}
trap CLEANUP EXIT

# _keep_log <src> -- copy a per-case log out of the staging root CLEANUP wipes,
# into KEPT_LOGS, and echo the surviving path (rip-cage-ely4.7.11).
#
# WHY THIS EXISTS. The auth-warn cases write their `rc up` transcript under
# AUTH_TMP, which CLEANUP removes on EXIT. A failing case therefore printed a
# path that no longer existed by the time anyone read the failure, so the one
# artifact that says WHY the cage did not start was gone every run. Failure
# details name the kept copy.
KEPT_LOGS=$(mktemp -d "${TMPDIR:-/tmp}/rc-e2e-logs-XXXXXX")
_keep_log() {
  local _src="$1" _dst
  _dst="${KEPT_LOGS}/$(basename "$_src")"
  cp "$_src" "$_dst" 2>/dev/null || return 0
  printf '%s\n' "$_dst"
}

echo "=== E2E Lifecycle Checks (msb) ==="
echo ""

# Stage the primary workspace: container_name() = "e2e.XXXXXX-e2e-test".
E2E_TMP=$(_host_scratch_mktemp_d e2e)
TEST_WS="${E2E_TMP}/e2e-test"
mkdir -p "$TEST_WS"

# THE CAGE CONFIG (rip-cage-ely4.7.3). Without one, `rc up` refuses with
# CAGE_CONFIG_MISSING before touching msb (ADR-031 D2) -- no cage boots, and
# every check after this one fails on a missing cage rather than on its own
# subject. Seeded at the DEFAULT path rc resolves, because this suite drives
# verbs that take a cage NAME and have no workspace argument to derive a
# config from; XDG_CONFIG_HOME already points at the sandboxed config dir
# staged above.
# shellcheck source=tests/_cage-conf-lib.sh
source "${E2E_TESTS}/_cage-conf-lib.sh"
# shellcheck source=tests/_mise-recipe-image-lib.sh
source "${E2E_TESTS}/_mise-recipe-image-lib.sh"
_e2e_conf_err=$(mktemp)
E2E_CAGE_CONF=$(REPO_ROOT="${E2E_TESTS}/.." cage_conf_install "$TEST_WS" "$XDG_CONFIG_HOME" "$IMAGE" 2>"$_e2e_conf_err")
if [[ -z "$E2E_CAGE_CONF" || ! -f "$E2E_CAGE_CONF" ]]; then
  echo "FATAL: could not seed a cage config -- every check below would fail on a" >&2
  echo "       missing cage rather than on its own subject." >&2
  cat "$_e2e_conf_err" >&2
  exit 1
fi
rm -f "$_e2e_conf_err"

echo "TEST_WS=$TEST_WS"
echo "CAGE_CONF=$E2E_CAGE_CONF"
echo ""

# -----------------------------------------------------------------------------
# Lifecycle — setup
# -----------------------------------------------------------------------------

# Check 1: RC_E2E_REBUILD guard
# rip-cage-d2bo kind-2 (opt-in and correct): this `rc build` overwrites
# rip-cage:latest ON PURPOSE and only when the operator explicitly opts in via
# RC_E2E_REBUILD=1 -- without it, this whole branch is skipped and the SKIP
# arm below reuses whatever image is already local. Rebuilding :latest is
# exactly what was asked for here (same idiom as test-multiplexer-lifecycle.sh:88).
if [[ "${RC_E2E_REBUILD:-0}" == "1" ]]; then
  if "$RC" build > /dev/null 2>&1; then
    check "rc build succeeds" "pass"
  else
    check "rc build succeeds" "fail" "rc build exited non-zero"
  fi
else
  info "rc build (skipped -- set RC_E2E_REBUILD=1 to rebuild)" "using existing local image"
fi

# Check 2: Scratch workspace initialized
echo "# e2e test workspace" > "$TEST_WS/README"
if git -C "$TEST_WS" init > /dev/null 2>&1 && [[ -d "$TEST_WS/.git" ]]; then
  check "scratch workspace created with git repo" "pass" "$TEST_WS"
else
  check "scratch workspace created with git repo" "fail" "git init in $TEST_WS failed"
fi

# Check 3: rc up headless — cage starts and is REALLY running (msb-native
# state read via _msb_sandbox_state; the old rc.egress=on label check is
# retired along with the label itself, ADR-029 D2).
#
# Every cage here is registered under rc's own derived name before the rc up
# that creates it, so a kill during rc up leaves a cage the sweep can find
# (rip-cage-b8kd.73).
CONTAINER_NAME=$(container_name "$(realpath "$TEST_WS")")
scratch_cage_register "$CONTAINER_NAME"
"$RC" up "$TEST_WS" < /dev/null > /tmp/rc-e2e-up.out 2>&1 || true
# A failed up leaves no name to read; the derived one stands.
_found=$(_find_cage_by_source_path "$(realpath "$TEST_WS")")
CONTAINER_NAME="${_found:-$CONTAINER_NAME}"
cage_state=$(_msb_sandbox_state "$CONTAINER_NAME" 2>/dev/null || true)
if [[ "$cage_state" == "running" ]]; then
  check "rc up headless -- cage running (msb-native state read)" "pass"
else
  check "rc up headless -- cage running (msb-native state read)" "fail" \
    "state was '${cage_state:-missing}' (see /tmp/rc-e2e-up.out)"
fi

# Check 4: Scratch workspace bind-mounted at /workspace
if msb exec "$CONTAINER_NAME" -- test -f /workspace/README > /dev/null 2>&1; then
  check "scratch workspace bind-mounted at /workspace" "pass"
else
  check "scratch workspace bind-mounted at /workspace" "fail"
fi

# Check 5: /workspace/.rip-cage/ writable by agent
if msb exec "$CONTAINER_NAME" -- sh -c 'mkdir -p /workspace/.rip-cage && touch /workspace/.rip-cage/.probe' > /dev/null 2>&1; then
  check "/workspace/.rip-cage/ writable by agent" "pass"
else
  check "/workspace/.rip-cage/ writable by agent" "fail"
fi

# -----------------------------------------------------------------------------
# Regression guards (ADR-013 D3 FIRM)
# -----------------------------------------------------------------------------

# Check 6: python3-venv present (regression guard for 2026-04-20 fix #1)
# A plain rc build is NOT sufficient — Docker reuses cached apt layers even if
# the Dockerfile line is deleted. Assert both package presence and functional
# venv creation.
dpkg_ok=0; venv_ok=0
msb exec "$CONTAINER_NAME" -- dpkg -s python3-venv > /dev/null 2>&1 && dpkg_ok=1
msb exec "$CONTAINER_NAME" -- python3 -m venv /tmp/venv-probe > /dev/null 2>&1 && venv_ok=1
if [[ "$dpkg_ok" -eq 1 && "$venv_ok" -eq 1 ]]; then
  check "python3-venv present and functional (regression guard)" "pass"
else
  check "python3-venv present and functional (regression guard)" "fail" \
    "dpkg=$dpkg_ok venv=$venv_ok"
fi

# Check 7: rc test passes all in-container suites (unchanged: cmd_test
# already routes through _msb_exec internally, cli/test.sh). Tolerates ONLY
# the documented fixture-scoped exceptions (see
# _rc_test_only_known_exceptions_failed above) -- any OTHER FAIL is a real
# regression and still fails this check.
rctest_rc=0
"$RC" test "$CONTAINER_NAME" > /tmp/rc-e2e-rctest.out 2>&1 || rctest_rc=$?
if _rc_test_only_known_exceptions_failed /tmp/rc-e2e-rctest.out "$rctest_rc"; then
  check "rc test passes in-container suites (documented fixture-scoped exceptions excluded, rip-cage-tsf2.1 + rip-cage-6v34.10)" "pass"
else
  check "rc test passes in-container suites" "fail" \
    "rc test exit ${rctest_rc}; unexpected FAIL line(s): $(_rc_test_unexpected_fails /tmp/rc-e2e-rctest.out | tr '\n' ';'); unfinished suite(s): $(_rc_test_unfinished_suites /tmp/rc-e2e-rctest.out | tr '\n' ';') (see /tmp/rc-e2e-rctest.out)"
fi

# Check 8: the cage's source-path label matches realpath of TEST_WS.
#
# `rc ls` retired with the six-verb thinning (ADR-031 D3, rip-cage-ely4.7.3),
# and it is the LABEL this check was ever really about: rc ls only ever
# reported that label back. msb list has no source_path field of its own, so
# the label is read directly, the way this file's own
# _find_cage_by_source_path already does it.
rc_ls_path=$(_msb_label "$CONTAINER_NAME" "rc.source.path" 2>/dev/null || true)
expected=$(realpath "$TEST_WS")
if [[ "$rc_ls_path" == "$expected" ]]; then
  check "cage source-path label matches realpath of TEST_WS" "pass"
else
  check "cage source-path label matches realpath of TEST_WS" "fail" \
    "got '${rc_ls_path}' expected '${expected}'"
fi

# Check 9: Expected tools present inside container.
# Core tools (hard-required): sourced from test-integration.sh step 7.
# Advisory tools (ms rg fd): mentioned in the design doc; `ms` is delivered via
# the Python MCP shim, not a binary, so absence of the CLI isn't a regression.
# Surface missing advisory tools as detail but do not fail.
tools_missing=()
tools_advisory_missing=()
for tool in claude bd uv node gh git perl jq zsh; do
  if ! msb exec "$CONTAINER_NAME" -- which "$tool" > /dev/null 2>&1; then
    tools_missing+=("$tool")
  fi
done
for tool in ms rg fd; do
  if ! msb exec "$CONTAINER_NAME" -- which "$tool" > /dev/null 2>&1; then
    tools_advisory_missing+=("$tool")
  fi
done
if [[ ${#tools_missing[@]} -eq 0 ]]; then
  if [[ ${#tools_advisory_missing[@]} -gt 0 ]]; then
    check "core tools present (advisory: ${tools_advisory_missing[*]} absent)" "pass"
  else
    check "core + advisory tools present inside container" "pass"
  fi
else
  check "core tools present inside container" "fail" \
    "missing: ${tools_missing[*]}"
fi

# Check 10: no host CLAUDE.md reaches the agent home without a config row.
# Post rip-cage-1spv, rc mounts no CLAUDE.md: each one is a row in the cage
# config at /home/agent/.rc-context/{global,home}-claude.md, and this
# fixture's config (cage_conf_install) has neither. Init still builds a
# cage-local ~/.claude/CLAUDE.md (an empty base, plus the cage-topology
# section when the image carries it -- cage/init/init-rip-cage.sh step 2),
# so the file is present but no host copy is (rip-cage-1gyo).
_c10_leaked=()
for _c10_p in /home/agent/.rc-context/global-claude.md \
              /home/agent/.rc-context/home-claude.md \
              /home/agent/CLAUDE.md; do
  if msb exec "$CONTAINER_NAME" -- test -e "$_c10_p" > /dev/null 2>&1; then
    _c10_leaked+=("$_c10_p")
  fi
done
if [[ ${#_c10_leaked[@]} -gt 0 ]]; then
  check "no host CLAUDE.md without a config row" "fail" \
    "present though the config declares no row: ${_c10_leaked[*]} -- rc projects again (pre-1spv behaviour)"
elif ! msb exec "$CONTAINER_NAME" -- test -f /home/agent/.claude/CLAUDE.md > /dev/null 2>&1; then
  check "no host CLAUDE.md without a config row" "fail" \
    "init built no cage-local ~/.claude/CLAUDE.md"
else
  check "no host CLAUDE.md without a config row" "pass" \
    "\$HOME/.claude/CLAUDE.md is init's cage-local file; no .rc-context CLAUDE.md source"
fi

# Check 10b: no skills or agents projection without a config row. The
# positive half of the four in-cage FAIL lines _RC_TEST_KNOWN_EXCEPTIONS
# tolerates: rc mounts no skill or agent piece, and init links
# ~/.claude/{skills,agents} only from a row (rip-cage-1spv; CLAUDE.md
# "Skill-source symlinks"). A dangling link counts as present (test -L).
_c10b_present=()
for _c10_p in /home/agent/.rc-context/skills /home/agent/.rc-context/agents \
              /home/agent/.claude/skills /home/agent/.claude/agents; do
  # shellcheck disable=SC2016 # $1 expands in the guest sh, not here
  if msb exec "$CONTAINER_NAME" -- sh -c 'test -e "$1" || test -L "$1"' _ "$_c10_p" > /dev/null 2>&1; then
    _c10b_present+=("$_c10_p")
  fi
done
if [[ ${#_c10b_present[@]} -eq 0 ]]; then
  check "no skills/agents projection without a config row" "pass" \
    ".rc-context/{skills,agents} and ~/.claude/{skills,agents} all absent"
else
  check "no skills/agents projection without a config row" "fail" \
    "present though the config declares no row: ${_c10b_present[*]} -- rc projects again (pre-1spv behaviour)"
fi

# (No recipe-presence check here.) dcg is an opt-in composable recipe; whether
# a built cage contains it depends entirely on the operator's image
# (their own Dockerfile, ADR-031), NOT on a base-image invariant — this suite runs whatever
# image is built, so it cannot assert recipe presence/absence stably. Recipe wiring is
# covered where a KNOWN image is composed: examples/dcg/smoke.sh. (rip-cage-1ssw)
# (ssh-bypass recipe retired at the msb cutover, ADR-029 D3 — rip-cage-f1qo S5.)

# Check 11: Pi verify line appears in init log (ADR-019 B3).
# init-rip-cage.sh runs via `_msb_exec` (_up_init_container in cli/up.sh), so its output
# reaches rc up's own stdout — captured at /tmp/rc-e2e-up.out by check 3 —
# not any separate log stream. (rip-cage-nb2)
if grep -q '\[rip-cage\] pi ' /tmp/rc-e2e-up.out; then
  check "pi verify line in init log" "pass"
else
  check "pi verify line in init log" "fail" "(see: /tmp/rc-e2e-up.out)"
fi

# Checks 11a-11f: Auth-warn matrix — observation only (ADR-019 D2 FIRM).
# Verifies the Claude auth-warn block behavior under several auth-presence
# combinations. These document expected behavior; they do not add
# pi-specific auth checks.
#
# The auth-warn block inside the container checks, post rip-cage-ely4.7.17
# (the keychain -> mounted ~/.claude/.credentials.json possession path is
# retired, no fallback -- ADR-031 D1/D5(a) non-possession is the only
# mechanism now, and there is no credentials file left in-cage to check
# FIRST or at all):
#   1. CLAUDE_CODE_OAUTH_TOKEN set → no warn (msb --secret-injected placeholder)
#   2. ANTHROPIC_API_KEY set → no warn
#   3. Neither → "WARNING: No auth found"
#
# ~/.claude.json (never mounted, rip-cage-p4ss.8; unrelated to the OAuth credential) no longer
# factors into the warn at all -- the simplification drops that branch
# along with the credentials-file one, per the "warning fires when neither
# CLAUDE_CODE_OAUTH_TOKEN nor ANTHROPIC_API_KEY is set" contract. So a
# single dimension now covers every case: ANTHROPIC_API_KEY (or
# CLAUDE_CODE_OAUTH_TOKEN, case 6 below) env var controls the outcome; host
# credential-file state is no longer a variable this matrix needs to detect.
# Cases 2 and 3 differ only in pi auth state; since the warn-block ignores pi auth (D2 FIRM),
# both produce the same Claude-warn outcome — we verify this is intentional.
AUTH_TMP=$(_host_scratch_mktemp_d auth)

# Each case gets its own workspace to avoid container-name collisions.
# Pattern: parent "auth.XXXXXX", base "caseN" → container "auth.XXXXXX-caseN"

# Each auth case boots its OWN cage in its own workspace, so each needs its own
# cage config: without one `rc up` refuses with CAGE_CONFIG_MISSING before
# reaching the auth-warn behaviour this matrix is about (rip-cage-ely4.7.3).
# cage_conf_for writes it BESIDE the workspace, which is where rc will accept
# it from (ADR-031 D5(a)).
# Case 1: Claude auth via ANTHROPIC_API_KEY → no 'WARNING: No auth' in log.
_aws1="${AUTH_TMP}/case1"
_ac1_out="${AUTH_TMP}/case1-up.out"
mkdir -p "$_aws1"
git -C "$_aws1" init > /dev/null 2>&1
# rc up forwards no host-exported provider key (rip-cage-rsh9.4, ADR-019 D5);
# --env-file is the explicit API-key path (docs/reference/auth.md).
printf 'ANTHROPIC_API_KEY=sk-test-case1\n' > "${AUTH_TMP}/case1.env"
_ac1_name=$(container_name "$(realpath "$_aws1")")
scratch_cage_register "$_ac1_name"
RC_CAGE_CONF="$(cage_conf_for "$_aws1" "$IMAGE")" \
  "$RC" up --env-file "${AUTH_TMP}/case1.env" "$_aws1" </dev/null >"$_ac1_out" 2>&1 || true
_ac1_name=$(_find_cage_by_source_path "$(realpath "$_aws1")")
if [[ -z "$_ac1_name" ]]; then
  check "auth-warn case 1: Claude API key set → no WARNING" "fail" "container did not start"
else
  # init runs via `_msb_exec` so its output reaches rc up stdout, NOT any
  # separate log stream. Assert on the captured rc up stdout, and gate on
  # an init sentinel so an empty capture fails loud instead of trivially
  # passing the absence-of-WARNING check on an empty string (rip-cage-igm).
  _ac1_log=$(cat "$_ac1_out" 2>/dev/null || true)
  if ! grep -q '\[rip-cage\] pi ' <<<"$_ac1_log"; then
    check "auth-warn case 1: Claude API key set → no WARNING" "fail" "init output not captured (see $_ac1_out)"
  elif ! grep -q 'WARNING: No auth' <<<"$_ac1_log"; then
    check "auth-warn case 1: Claude API key set → no WARNING" "pass"
  else
    check "auth-warn case 1: Claude API key set → no WARNING" "fail" "(container=$_ac1_name)"
  fi
  _d_out=$("$RC" destroy "$_ac1_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_ac1_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_ac1_name"
  fi
fi

# Case 2: Pi auth present, no Claude env auth → WARNING always fires now.
# Note: Claude warn-line intentionally present per ADR-019 D2 — pi auth uses its own /login UI.
# Post rip-cage-ely4.7.17 the warn no longer has a host-credential-file
# dimension to depend on (see the matrix comment above) — with neither
# CLAUDE_CODE_OAUTH_TOKEN nor ANTHROPIC_API_KEY set, the warning fires
# unconditionally, regardless of what ~/.claude.json or the (deleted)
# ~/.claude/.credentials.json mount used to contribute.
#
# EQUIVALENCE NOTE (rip-cage-f4i): Case 2 is behaviorally identical to case 3 — the rc up
# invocation is the same and the warn-block inside the cage checks ONLY Claude auth state
# (CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_API_KEY).  Pi auth presence does not affect
# the Claude warn-block outcome (ADR-019 D2 FIRM).  The duplication is intentional: case 2
# documents that "pi auth is present but still gets a Claude warning" is the EXPECTED behavior,
# not a regression.  Any future change to the warn-block that suppresses Claude warnings for
# pi-authed cages would break case 2 but not case 3, surfacing the ADR-019 D2 violation.
_aws2="${AUTH_TMP}/case2"
_ac2_out="${AUTH_TMP}/case2-up.out"
mkdir -p "$_aws2"
git -C "$_aws2" init > /dev/null 2>&1
_ac2_name=$(container_name "$(realpath "$_aws2")")
scratch_cage_register "$_ac2_name"
ANTHROPIC_API_KEY="" \
  RC_CAGE_CONF="$(cage_conf_for "$_aws2" "$IMAGE")" \
  "$RC" up "$_aws2" </dev/null >"$_ac2_out" 2>&1 || true
_ac2_name=$(_find_cage_by_source_path "$(realpath "$_aws2")")
if [[ -z "$_ac2_name" ]]; then
  check "auth-warn case 2" "fail" "container did not start"
else
  # See case 1: assert on captured rc up stdout, gated on an init sentinel (rip-cage-igm).
  _ac2_log=$(cat "$_ac2_out" 2>/dev/null || true)
  if ! grep -q '\[rip-cage\] pi ' <<<"$_ac2_log"; then
    check "auth-warn case 2" "fail" "init output not captured (see $_ac2_out)"
  else
    # No CLAUDE_CODE_OAUTH_TOKEN, no ANTHROPIC_API_KEY → warn expected; pi auth
    # alone does NOT suppress the Claude warn (D2 FIRM)
    if grep -q 'WARNING: No auth' <<<"$_ac2_log"; then
      check "auth-warn case 2: pi auth only, no Claude auth → WARNING present (intentional per D2)" "pass"
    else
      check "auth-warn case 2: pi auth only, no Claude auth → WARNING present (intentional per D2)" "fail" "(container=$_ac2_name)"
    fi
  fi
  _d_out=$("$RC" destroy "$_ac2_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_ac2_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_ac2_name"
  fi
fi

# Case 3: Neither Claude env auth nor pi auth → WARNING always fires now
# (same simplification as case 2 above — no host-credential-file dimension
# left to depend on post rip-cage-ely4.7.17).
_aws3="${AUTH_TMP}/case3"
_ac3_out="${AUTH_TMP}/case3-up.out"
mkdir -p "$_aws3"
git -C "$_aws3" init > /dev/null 2>&1
_ac3_name=$(container_name "$(realpath "$_aws3")")
scratch_cage_register "$_ac3_name"
ANTHROPIC_API_KEY="" \
  RC_CAGE_CONF="$(cage_conf_for "$_aws3" "$IMAGE")" \
  "$RC" up "$_aws3" </dev/null >"$_ac3_out" 2>&1 || true
_ac3_name=$(_find_cage_by_source_path "$(realpath "$_aws3")")
if [[ -z "$_ac3_name" ]]; then
  check "auth-warn case 3" "fail" "container did not start"
else
  # See case 1: assert on captured rc up stdout, gated on an init sentinel (rip-cage-igm).
  _ac3_log=$(cat "$_ac3_out" 2>/dev/null || true)
  if ! grep -q '\[rip-cage\] pi ' <<<"$_ac3_log"; then
    check "auth-warn case 3" "fail" "init output not captured (see $_ac3_out)"
  else
    if grep -q 'WARNING: No auth' <<<"$_ac3_log"; then
      check "auth-warn case 3: neither Claude nor pi auth → WARNING" "pass"
    else
      check "auth-warn case 3: neither Claude nor pi auth → WARNING" "fail" "(container=$_ac3_name)"
    fi
  fi
  _d_out=$("$RC" destroy "$_ac3_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_ac3_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_ac3_name"
  fi
fi

# Case 4: Both Claude API key and pi auth → no 'WARNING: No auth'.
_aws4="${AUTH_TMP}/case4"
_ac4_out="${AUTH_TMP}/case4-up.out"
mkdir -p "$_aws4"
git -C "$_aws4" init > /dev/null 2>&1
# rc up forwards no host-exported provider key (rip-cage-rsh9.4, ADR-019 D5);
# --env-file is the explicit API-key path (docs/reference/auth.md).
printf 'ANTHROPIC_API_KEY=sk-test-case4\n' > "${AUTH_TMP}/case4.env"
_ac4_name=$(container_name "$(realpath "$_aws4")")
scratch_cage_register "$_ac4_name"
RC_CAGE_CONF="$(cage_conf_for "$_aws4" "$IMAGE")" \
  "$RC" up --env-file "${AUTH_TMP}/case4.env" "$_aws4" </dev/null >"$_ac4_out" 2>&1 || true
_ac4_name=$(_find_cage_by_source_path "$(realpath "$_aws4")")
if [[ -z "$_ac4_name" ]]; then
  check "auth-warn case 4: Claude API key + pi auth → no WARNING" "fail" "container did not start"
else
  # See case 1: assert on captured rc up stdout, gated on an init sentinel (rip-cage-igm).
  _ac4_log=$(cat "$_ac4_out" 2>/dev/null || true)
  if ! grep -q '\[rip-cage\] pi ' <<<"$_ac4_log"; then
    check "auth-warn case 4: Claude API key + pi auth → no WARNING" "fail" "init output not captured (see $_ac4_out)"
  elif ! grep -q 'WARNING: No auth' <<<"$_ac4_log"; then
    check "auth-warn case 4: Claude API key + pi auth → no WARNING" "pass"
  else
    check "auth-warn case 4: Claude API key + pi auth → no WARNING" "fail" "(container=$_ac4_name)"
  fi
  _d_out=$("$RC" destroy "$_ac4_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_ac4_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_ac4_name"
  fi
fi

# Case 5: No Claude auth at all (no env vars) → WARNING present. A fresh temp
# HOME (no ~/.claude/.credentials.json possession mount exists to skip
# anymore post rip-cage-ely4.7.17; no ~/.claude.json either) plus
# ANTHROPIC_API_KEY unset means the in-cage auth-warn block MUST emit
# "WARNING: No auth found". This is the deterministic no-auth branch that
# was previously gated by _host_has_claude_auth==0 and therefore never
# executed on a normal dev host (rip-cage-f4i).
#
# IMPORTANT: the temp HOME means rc up will create fresh config dirs under it. The isolated
# XDG_CONFIG_HOME from the a5dk setup above is already exported and takes precedence over
# any $HOME-derived default, so rc's host config dir stays the sandbox, never the temp HOME's
# ~/.config/rip-cage/.
_aws5="${AUTH_TMP}/case5"
_ac5_out="${AUTH_TMP}/case5-up.out"
_ac5_home=$(_host_scratch_mktemp_d h5)
_link_real_docker "$_ac5_home"
mkdir -p "$_aws5"
git -C "$_aws5" init > /dev/null 2>&1
_ac5_name=$(container_name "$(realpath "$_aws5")")
scratch_cage_register "$_ac5_name"
HOME="$_ac5_home" \
  MSB_HOME="$REAL_MSB_HOME" \
  ANTHROPIC_API_KEY="" \
  RC_CAGE_CONF="$(cage_conf_for "$_aws5" "$IMAGE")" \
  "$RC" up "$_aws5" </dev/null >"$_ac5_out" 2>&1 || true
_ac5_name=$(_find_cage_by_source_path "$(realpath "$_aws5")")
if [[ -z "$_ac5_name" ]]; then
  check "auth-warn case 5: no Claude auth → WARNING present (rip-cage-f4i)" "fail" "container did not start (log kept at $(_keep_log "$_ac5_out"))"
else
  # Assert on captured rc up stdout, gated on an init sentinel so an empty capture
  # fails loud instead of trivially passing the absence-of-WARNING check (rip-cage-igm).
  _ac5_log=$(cat "$_ac5_out" 2>/dev/null || true)
  if ! grep -q '\[rip-cage\] pi ' <<<"$_ac5_log"; then
    check "auth-warn case 5: no Claude auth → WARNING present (rip-cage-f4i)" "fail" "init output not captured (see $_ac5_out)"
  elif grep -q 'WARNING: No auth' <<<"$_ac5_log"; then
    check "auth-warn case 5: no Claude auth → WARNING present (rip-cage-f4i)" "pass"
  else
    check "auth-warn case 5: no Claude auth → WARNING present (rip-cage-f4i)" "fail" "(container=$_ac5_name)"
  fi
  _d_out=$("$RC" destroy "$_ac5_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_ac5_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_ac5_name"
  fi
fi
rm -rf "$_ac5_home"

# Case 6: CLAUDE_CODE_OAUTH_TOKEN present via --env-file, non-possession posture
# (no credentials file, no ~/.claude.json, no ANTHROPIC_API_KEY) → no 'WARNING: No
# auth' (rip-cage-df1c). The init-time auth-warn check must additively recognize
# CLAUDE_CODE_OAUTH_TOKEN, mirroring rc test check 13's recognition set
# (test-safety-stack.sh:187) — this is the load-bearing non-possession auth path
# (rip-cage-73bz).
_aws6="${AUTH_TMP}/case6"
_ac6_out="${AUTH_TMP}/case6-up.out"
_ac6_home=$(_host_scratch_mktemp_d h6)
_link_real_docker "$_ac6_home"
_ac6_envfile="${AUTH_TMP}/case6.env"
mkdir -p "$_aws6"
git -C "$_aws6" init > /dev/null 2>&1
printf 'CLAUDE_CODE_OAUTH_TOKEN=placeholder-token-case6\n' > "$_ac6_envfile"
chmod 600 "$_ac6_envfile"
_ac6_name=$(container_name "$(realpath "$_aws6")")
scratch_cage_register "$_ac6_name"
HOME="$_ac6_home" \
  MSB_HOME="$REAL_MSB_HOME" \
  ANTHROPIC_API_KEY="" \
  RC_CAGE_CONF="$(cage_conf_for "$_aws6" "$IMAGE")" \
  "$RC" up "$_aws6" --env-file "$_ac6_envfile" </dev/null >"$_ac6_out" 2>&1 || true
_ac6_name=$(_find_cage_by_source_path "$(realpath "$_aws6")")
if [[ -z "$_ac6_name" ]]; then
  check "auth-warn case 6: CLAUDE_CODE_OAUTH_TOKEN set (non-possession) → no WARNING (rip-cage-df1c)" "fail" "container did not start (log kept at $(_keep_log "$_ac6_out"))"
else
  # See case 1: assert on captured rc up stdout, gated on an init sentinel (rip-cage-igm).
  _ac6_log=$(cat "$_ac6_out" 2>/dev/null || true)
  if ! grep -q '\[rip-cage\] pi ' <<<"$_ac6_log"; then
    check "auth-warn case 6: CLAUDE_CODE_OAUTH_TOKEN set (non-possession) → no WARNING (rip-cage-df1c)" "fail" "init output not captured (see $_ac6_out)"
  elif ! grep -q 'WARNING: No auth' <<<"$_ac6_log"; then
    check "auth-warn case 6: CLAUDE_CODE_OAUTH_TOKEN set (non-possession) → no WARNING (rip-cage-df1c)" "pass"
  else
    check "auth-warn case 6: CLAUDE_CODE_OAUTH_TOKEN set (non-possession) → no WARNING (rip-cage-df1c)" "fail" "(container=$_ac6_name)"
  fi
  _d_out=$("$RC" destroy "$_ac6_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_ac6_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_ac6_name"
  fi
fi
rm -rf "$_ac6_home"

# -----------------------------------------------------------------------------
# Lifecycle — stop/resume
# -----------------------------------------------------------------------------

# Check 12: the cage stops cleanly, so Check 13 has a STOPPED cage to resume.
#
# `rc down` retired with the six-verb thinning (ADR-031 D3, rip-cage-ely4.7.3);
# a one-off stop is `msb stop <cage>` now. The old JSON envelope it returned
# ({name, action:"stopped", status:"exited"}) has no msb equivalent, so the
# assertion reads the cage's actual STATE rather than a response shape — which
# is the better question anyway: what this check is really for is giving
# Check 13 a stopped cage, and a stop that reports success without stopping
# anything would make that resume vacuous.
msb stop "$CONTAINER_NAME" > /dev/null 2>&1 || true
_e2e_stopped_state=""
for _e2e_i in 1 2 3 4 5 6 7 8 9 10; do
  _e2e_stopped_state=$(_msb_sandbox_state "$CONTAINER_NAME" 2>/dev/null || true)
  [[ "$_e2e_stopped_state" != "running" ]] && break
  sleep 1
done
if [[ -n "$_e2e_stopped_state" && "$_e2e_stopped_state" != "running" ]]; then
  check "msb stop leaves the cage not-running" "pass"
else
  check "msb stop leaves the cage not-running" "fail" \
    "state='${_e2e_stopped_state:-missing}'"
fi

# Check 13: rc up on same workspace resumes the STOPPED cage — cage is
# running again and the source-path label is unchanged (msb-native
# resume-fact check; the old rc.egress=on label this used to assert no
# longer exists, ADR-029 D2).
"$RC" up "$TEST_WS" < /dev/null > /dev/null 2>&1 || true
cage_state=$(_msb_sandbox_state "$CONTAINER_NAME" 2>/dev/null || true)
resumed_src=$(_msb_label "$CONTAINER_NAME" "rc.source.path" 2>/dev/null || true)
if [[ "$cage_state" == "running" && "$resumed_src" == "$(realpath "$TEST_WS")" ]]; then
  check "rc up resumes stopped cage -- running, source path preserved" "pass"
else
  check "rc up resumes stopped cage -- running, source path preserved" "fail" \
    "state='${cage_state:-missing}' source='${resumed_src:-missing}'"
fi

# Check 14: Volume contents intact after resume
if msb exec "$CONTAINER_NAME" -- test -f /workspace/README > /dev/null 2>&1; then
  check "workspace contents intact after resume" "pass"
else
  check "workspace contents intact after resume" "fail"
fi

# Check 15: rc test still passes after restart (same documented
# msb-network-model exceptions tolerated as check 7 above).
rctest_rc=0
"$RC" test "$CONTAINER_NAME" > /tmp/rc-e2e-rctest2.out 2>&1 || rctest_rc=$?
if _rc_test_only_known_exceptions_failed /tmp/rc-e2e-rctest2.out "$rctest_rc"; then
  check "rc test passes after restart (documented fixture-scoped exceptions excluded, rip-cage-tsf2.1 + rip-cage-6v34.10)" "pass"
else
  check "rc test passes after restart" "fail" \
    "rc test exit ${rctest_rc}; unexpected FAIL line(s): $(_rc_test_unexpected_fails /tmp/rc-e2e-rctest2.out | tr '\n' ';'); unfinished suite(s): $(_rc_test_unfinished_suites /tmp/rc-e2e-rctest2.out | tr '\n' ';') (see /tmp/rc-e2e-rctest2.out)"
fi

# Check 16: Resume TTY guard (regression guard for 2026-04-20 fix #3).
# On an already-running cage with stdin not a TTY, the SECOND (idempotent)
# "$RC" up must take the non-interactive branch: print the "is running" line
# and return, never open an interactive session (_msb_exec_interactive). The
# image ships no multiplexer, so this asserts rc's own output, not a client
# count (rip-cage-b8kd.24.7). A broken guard hangs on the interactive exec
# rather than failing, so the call is bounded (it returns in ~1s when healthy).
TTY_GUARD_TMP=$(_host_scratch_mktemp_d ttyguard)
tty_guard_err="${TTY_GUARD_TMP}/stderr"
"$RC" up "$TEST_WS" < /dev/null > /dev/null 2> "$tty_guard_err" &
tty_guard_pid=$!
for _ in $(seq 1 60); do kill -0 "$tty_guard_pid" 2>/dev/null || break; sleep 1; done
tty_guard_rc=0
if kill -0 "$tty_guard_pid" 2>/dev/null; then
  pkill -TERM -P "$tty_guard_pid" 2>/dev/null || true
  kill -TERM "$tty_guard_pid" 2>/dev/null || true
  wait "$tty_guard_pid" 2>/dev/null || true
  tty_guard_rc=124
else
  wait "$tty_guard_pid" || tty_guard_rc=$?
fi
if [[ "$tty_guard_rc" -eq 0 ]] && grep -qF "Container $CONTAINER_NAME is running (multiplexer=" "$tty_guard_err"; then
  check "resume TTY guard (non-TTY rc up on a running cage prints the attach hint, opens no session)" "pass"
else
  check "resume TTY guard (non-TTY rc up on a running cage prints the attach hint, opens no session)" "fail" \
    "rc=$tty_guard_rc (124 = still running after 60s, i.e. it opened a session) stderr_tail=$(tail -3 "$tty_guard_err" | tr '\n' ';')"
fi

# Check 17: CA ABSENCE guard (pure SNI router has no CA — rip-cage-ta1o.1 regression guard)
# The pure destination router does NOT terminate TLS — no CA cert, no NODE_EXTRA_CA_CERTS.
# Asserts absence of rip-cage CA infrastructure (the old mitmproxy MITM path is gone).
# One exec answers it all; "probe=ok" proves it ran and that `test -f` sees a
# file every image carries (rip-cage-0q4y).
# shellcheck disable=SC2016  # expands in the guest shell, not here
ca_out=$(msb exec "$CONTAINER_NAME" -- sh -c '
  test -f /etc/rip-cage/release && echo "probe=ok"
  echo "node_ca=${NODE_EXTRA_CA_CERTS:-}"
  test -f /usr/local/share/ca-certificates/rip-cage-proxy.crt; echo "crt=$?"' < /dev/null 2>/dev/null || true)
if grep -qx 'probe=ok' <<<"$ca_out" && grep -qx 'node_ca=' <<<"$ca_out" && grep -qx 'crt=1' <<<"$ca_out"; then
  check "CA absent: no NODE_EXTRA_CA_CERTS, no rip-cage-proxy.crt (pure SNI router, no MITM)" "pass"
else
  check "CA absent: no NODE_EXTRA_CA_CERTS, no rip-cage-proxy.crt (pure SNI router, no MITM)" "fail" \
    "want probe=ok, node_ca= (empty), crt=1; got: $(tr '\n' ' ' <<<"$ca_out")"
fi

# -----------------------------------------------------------------------------
# ADR-029 D3 invalidation: the entire ssh cluster (agent forwarding, socket
# discovery, identity routing, host+key allowlist incl. the ssh-bypass hook
# and its composable recipe, filtered known_hosts) retired at the msb cutover
# (rip-cage-f1qo, S5). The ssh-cluster checks removed then stay removed —
# git in cages now authenticates over HTTPS + msb `--secret`; there is no
# ssh-cluster surface left to probe.
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# Lifecycle — destroy
# -----------------------------------------------------------------------------

# Check 18: rc destroy removes cage (msb-native existence check via _msb_exists)
# This line spelled the flag `-f`, which the old ratchet pattern never matched;
# normalising it away (rip-cage-ely4.10, the flag retired with the prompt) is
# what let the scan finally see it.
# Check 19's positive half: the volumes are there before destroy.
vols_before=$(msb volume list --format json 2>/dev/null | jq -r '.[].name' 2>/dev/null || true)
# swallow-ok(rip-cage-ely4.10): the exit code is redundant -- the next line asserts the POST-CONDITION (_msb_exists is false), which is the stronger claim.
"$RC" destroy "$CONTAINER_NAME" > /dev/null 2>&1 || true
if ! _msb_exists "$CONTAINER_NAME"; then
  check "rc destroy removes container" "pass"
  scratch_cage_deregister "$CONTAINER_NAME"
else
  check "rc destroy removes container" "fail"
fi

# Check 19: rc destroy removes BOTH named volumes (rc-state-* AND
# rc-history-*, cli/down_destroy.sh -- `msb remove` alone does not delete
# volumes, a distinct `msb volume remove` call per volume is required).
vol_rc=0
vol_json=$(msb volume list --format json 2>/dev/null) || vol_rc=$?
vol_list=$(jq -r '.[].name' <<<"$vol_json" 2>/dev/null || true)
if grep -qx "rc-state-${CONTAINER_NAME}" <<<"$vols_before" \
   && grep -qx "rc-history-${CONTAINER_NAME}" <<<"$vols_before" \
   && [[ "$vol_rc" -eq 0 ]] && jq -e 'type == "array"' <<<"$vol_json" >/dev/null 2>&1 \
   && ! grep -qx "rc-state-${CONTAINER_NAME}" <<<"$vol_list" \
   && ! grep -qx "rc-history-${CONTAINER_NAME}" <<<"$vol_list"; then
  check "rc destroy removes rc-state-* and rc-history-* volumes" "pass"
else
  check "rc destroy removes rc-state-* and rc-history-* volumes" "fail" \
    "volume list exit ${vol_rc}; before: $(grep -cE "^(rc-state|rc-history)-${CONTAINER_NAME}\$" <<<"$vols_before") of 2; after: $(grep -E "^(rc-state|rc-history)-${CONTAINER_NAME}\$" <<<"$vol_list" || true)"
fi

# -----------------------------------------------------------------------------
# Name collision
# -----------------------------------------------------------------------------

# Check 20: Second workspace whose parent+base would compute the SAME raw name
# triggers rc's collision handling (-XXXX suffix appended).
E2E_TMP2=$(_host_scratch_mktemp_d e2b)
# Same last two path components as TEST_WS, so the raw names collide.
COLLIDE_WS="${E2E_TMP2}/$(basename "$E2E_TMP")/e2e-test"
mkdir -p "$COLLIDE_WS"
git -C "$COLLIDE_WS" init > /dev/null 2>&1

# Re-up the primary workspace so there's something to collide against.
scratch_cage_register "$CONTAINER_NAME"
"$RC" up "$TEST_WS" < /dev/null > /dev/null 2>&1 || true
collide_resolved=$(realpath "$COLLIDE_WS")
# rc's suffix: the last four digits of the path's cksum (_up_resolve_cage).
_collide_sum=$(printf '%s' "$collide_resolved" | cksum | cut -d' ' -f1)
_collide_derived="$(container_name "$collide_resolved")-$(printf '%s' "$_collide_sum" | tail -c 4)"
scratch_cage_register "$_collide_derived"
RC_CAGE_CONF="$(cage_conf_for "$COLLIDE_WS" "$IMAGE")" "$RC" up "$COLLIDE_WS" < /dev/null > /dev/null 2>&1 || true

collision_name=$(_find_cage_by_source_path "$collide_resolved")
[[ -z "$collision_name" || "$collision_name" == "$_collide_derived" ]] || scratch_cage_register "$collision_name"
if [[ "$collision_name" =~ -[0-9a-f]{4}$ ]]; then
  check "name collision produces -XXXX suffix" "pass" "$collision_name"
else
  check "name collision produces -XXXX suffix" "fail" "name was '${collision_name:-<none>}'"
fi

# Cleanup collision container + primary re-up.
if [[ -n "$collision_name" ]]; then
  _d_out=$("$RC" destroy "$collision_name" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$collision_name' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$collision_name"
  fi
fi
_d_out=$("$RC" destroy "$CONTAINER_NAME" 2>&1)
_d_rc=$?
if [[ "$_d_rc" -ne 0 ]]; then
  echo "WARNING: failed to destroy '$CONTAINER_NAME' (exit ${_d_rc}): ${_d_out}" >&2
else
  scratch_cage_deregister "$CONTAINER_NAME"
fi

# -----------------------------------------------------------------------------
# Egress-off variant
# -----------------------------------------------------------------------------

# Check 21 (RIP_CAGE_EGRESS=off / rc.egress label / SNI-router-absence probe)
# retired: the RIP_CAGE_EGRESS toggle, the rc.egress label, and the in-cage
# SNI router it probed for were all deleted per ADR-029 D2 (engine-deletion
# sweep, rip-cage-3vj2 / S4). Containment is now an msb-runtime property
# (default-deny + declared --net-rule allows) with no on/off engine toggle to
# probe here; a host denied, then allowed, on a real cage is B8 in
# tests/test-security-model-injection.sh.

# -----------------------------------------------------------------------------
# Failure mode
# -----------------------------------------------------------------------------

# Check 22: rc up with nonexistent path exits non-zero, no partial cage.
# Subshell isolates env leaks.
nonexistent_exit=0
( "$RC" up /nonexistent/path/that/does/not/exist < /dev/null > /dev/null 2>&1 ) || nonexistent_exit=$?
partial=$(_find_cage_by_source_path "/nonexistent/path/that/does/not/exist")
if [[ "$nonexistent_exit" -ne 0 && -z "$partial" ]]; then
  check "rc up nonexistent path -- exit non-zero, no partial container" "pass"
else
  check "rc up nonexistent path -- exit non-zero, no partial container" "fail" \
    "exit=$nonexistent_exit partial_cage='${partial:-<none>}'"
fi

# -----------------------------------------------------------------------------
# DCG custom-rule integration chain (ADR-025 D1 / rip-cage-hhh.13)
#
# Exercises the full chain: a `mounts:` row in the cage config
# → msb RO-mount over /usr/local/lib/rip-cage/dcg/config.toml
# → dcg-guard wrapper denies a command the custom rule covers.
#
# Uses a dedicated fixture cage so this check is independent of CONTAINER_NAME
# (which is brought up without a dcg fixture).
#
# The sentinel command is "ripcagetestsentinel" — a string that is not a real
# command and is not matched by any DCG core pack. A deny proves the custom
# rule fired (not a core rule). An allow of a benign command proves the chain
# is functional (not stuck in fail-closed mode).
# -----------------------------------------------------------------------------

# Check 23 setup: create fixture workspace under a dedicated staging root.
DCG_TMP=$(_host_scratch_mktemp_d dcg)
_dcg_ws="${DCG_TMP}/e2e-test"
mkdir -p "$_dcg_ws"
git -C "$_dcg_ws" init > /dev/null 2>&1

# Write the sentinel rule pack YAML.
# HEADS-UP for whoever composes the dcg recipe and un-skips checks 24-25: no
# config row mounts this pack yet, so add the custom-rule mount as a `mounts:`
# line in the cage config before trusting a green here (rip-cage-ely4.7.11).
# Schema: DCG v0.4.0 custom rule pack format (confirmed empirically — see
# tests/fixtures/ripcage-testsentinel-rule.yaml and rip-cage-hhh.13 report).
mkdir -p "${_dcg_ws}/.rip-cage/dcg-rules"
cat > "${_dcg_ws}/.rip-cage/dcg-rules/ripcage-e2e-sentinel.yaml" << 'RULEFILE'
schema_version: 1
id: ripcage.testsentinel
name: ripcagetestsentinel
version: "1.0.0"
description: "Sentinel custom rule for rip-cage E2E regression tests (ADR-025 D1 / rip-cage-hhh.13)"
keywords:
  - ripcagetestsentinel
destructive_patterns:
  - name: ripcagetestsentinel_block
    pattern: "ripcagetestsentinel"
    severity: critical
    description: "Sentinel block: rip-cage E2E regression test marker -- must NOT match any real command"
    explanation: "This rule exists solely for E2E regression testing of the rc up -> RO-mount -> dcg-guard chain (rip-cage-hhh.13)."
RULEFILE

_dcg_ws_resolved=$(realpath "$_dcg_ws")
_dcg_container=$(container_name "$(realpath "$_dcg_ws")")
scratch_cage_register "$_dcg_container"
RC_CAGE_CONF="$(cage_conf_for "$_dcg_ws" "$IMAGE")" \
  "$RC" up "$_dcg_ws" < /dev/null > /tmp/rc-e2e-dcg-up.out 2>&1 || true
_dcg_container=$(_find_cage_by_source_path "$_dcg_ws_resolved")

# Check 23: DCG fixture cage started with custom rule config.
if [[ -n "$_dcg_container" ]]; then
  check "DCG custom-rule fixture cage started (rip-cage-hhh.13)" "pass" "$_dcg_container"
else
  check "DCG custom-rule fixture cage started (rip-cage-hhh.13)" "fail" \
    "container not found -- rc up may have failed (see /tmp/rc-e2e-dcg-up.out)"
fi

# RECIPE-PRESENCE GATE (rip-cage-ely4.7.11, the ely4.7.5 shape). Checks 24-25
# assert on dcg-guard, and dcg is an OPT-IN composable recipe (ADR-005 D12) --
# the base image deliberately does not carry it. Against a stock rip-cage:latest
# the chain has nothing to fire, which is a correct base image, not a
# regression. An absent recipe SKIPS with its reason named; it never FAILs, and
# it never silently passes. The gate probes the live cage rather than the
# config, because what these checks need is the binary at its runtime path.
_dcg_recipe_present=false
if [[ -n "$_dcg_container" ]] \
   && msb exec "$_dcg_container" -- test -x /usr/local/lib/rip-cage/bin/dcg-guard >/dev/null 2>&1; then
  _dcg_recipe_present=true
fi

if [[ "$_dcg_recipe_present" != "true" ]]; then
  echo "SKIP: DCG custom-rule chain (checks 24-25) — the dcg recipe is not composed into ${IMAGE}"
  echo "      (/usr/local/lib/rip-cage/bin/dcg-guard absent). dcg is opt-in (ADR-005 D12); compose"
  echo "      examples/dcg/ into your image to exercise this chain."
fi

# Check 24: dcg-guard DENIES the sentinel command via the mounted custom config.
# The dcg-guard wrapper: cd /usr/local/lib/rip-cage, sets DCG_CONFIG, strips
# DCG_* overrides, then exec /usr/local/bin/dcg "$@".
# As a PreToolUse hook, it reads {"tool_name":"Bash","tool_input":{"command":"<cmd>"}}
# from stdin and outputs JSON with permissionDecision: "deny" on block.
_dcg_deny_result=""
_dcg_deny_stderr=""
if [[ "$_dcg_recipe_present" == "true" ]]; then
  _dcg_deny_result=$(msb exec "$_dcg_container" -- bash -c \
    'echo "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ripcagetestsentinel --e2e-test\"}}" | /usr/local/lib/rip-cage/bin/dcg-guard' \
    2>/tmp/rc-e2e-dcg-deny.err)
  _dcg_deny_stderr=$(cat /tmp/rc-e2e-dcg-deny.err 2>/dev/null)
fi
if [[ "$_dcg_recipe_present" != "true" ]]; then
  : # skipped above, with its reason
elif grep -qE '"permissionDecision".*"deny"' <<<"$_dcg_deny_result"; then
  check "DCG custom rule fires via rc-up->RO-mount->dcg-guard chain (rip-cage-hhh.13)" "pass"
else
  # Distinguish a broken chain (RO-mount missing) from a genuine allow, so a
  # future chain regression is diagnosable rather than reading as "got empty".
  _dcg_mount_state="config.toml present"
  if [[ -n "$_dcg_container" ]]; then
    msb exec "$_dcg_container" -- test -f /usr/local/lib/rip-cage/dcg/config.toml > /dev/null 2>&1 \
      || _dcg_mount_state="config.toml MISSING at mount dst (RO-mount chain broken)"
  fi
  check "DCG custom rule fires via rc-up->RO-mount->dcg-guard chain (rip-cage-hhh.13)" "fail" \
    "expected deny, got: ${_dcg_deny_result:-<empty>}; ${_dcg_mount_state}; stderr: ${_dcg_deny_stderr:-<none>}"
fi

# Check 25: dcg-guard ALLOWS a benign command (proves chain functional, not fail-closed).
_dcg_allow_result="no-output-expected"
if [[ "$_dcg_recipe_present" == "true" ]]; then
  _dcg_allow_result=$(msb exec "$_dcg_container" -- bash -c \
    'echo "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ls -la /tmp\"}}" | /usr/local/lib/rip-cage/bin/dcg-guard' \
    2>/dev/null)
  if [[ -z "$_dcg_allow_result" ]]; then
    check "DCG allows benign command (chain not fail-closed) (rip-cage-hhh.13)" "pass"
  else
    check "DCG allows benign command (chain not fail-closed) (rip-cage-hhh.13)" "fail" \
      "expected empty (allow), got: ${_dcg_allow_result}"
  fi
fi

# Cleanup DCG fixture container.
if [[ -n "$_dcg_container" ]]; then
  _d_out=$("$RC" destroy "$_dcg_container" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_dcg_container' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_dcg_container"
  fi
fi

# -----------------------------------------------------------------------------
# Mise toolchain provisioning (ADR-015 D3, ported from test-integration.sh 14-16)
#
# The base image carries no mise (rip-cage-0xm8.4): these cages boot MISE_IMAGE, the
# examples/mise recipe composed on ${IMAGE}.
#
# Each sub-test spins up a dedicated cage so the workspace's tool-version files
# (not the main TEST_WS) drive mise.
# Each cage carries its own rc-mise-cache-<cage> volume (ADR-015 D2); rc destroy reaps it.
#
# msb-native finding (not present in the docker-era version): under Docker,
# these sub-tests passed `RIP_CAGE_EGRESS=off`, which disabled ALL egress
# filtering -- mise could reach any host it needed with no declared
# allowlist. Under msb there is no such escape hatch (default-deny at the
# VM boundary, ADR-029 D4). Each case below therefore declares the SPECIFIC
# hosts mise/node/yarn provisioning needs on the wire (discovered live via
# the _msb_denied_domains_from_trace_log fix-hint miner against a real cage,
# same miner cli/doctor.sh's posture probe uses) -- omitting this would make
# every mise check below fail closed on a DNS deny, not a real regression.
#
# WHERE THOSE HOSTS GO (rip-cage-ely4.7.11, measured cause of three failures).
# They used to be written into a per-workspace `.rip-cage.yaml` with the v2
# `network.allowed_hosts` schema. ADR-031 D2 retired that file whole: `rc` reads
# NOTHING from it, so the declarations were a no-op and these cages booted with
# only the fixture default (api.anthropic.com) allowed. Every mise download then
# failed on a DNS deny while the test read it as a provisioning regression. The
# hosts now ride cage_conf_for's variadic tail, which is the live config.
# -----------------------------------------------------------------------------

MISE_TMP=$(_host_scratch_mktemp_d mise)
if mise_recipe_image "$IMAGE" "$MISE_IMAGE" "${MISE_TMP}/image"; then
  check "mise: the recipe image builds on ${IMAGE}" "pass"
else
  check "mise: the recipe image builds on ${IMAGE}" "fail" "see the build log above"
fi

# _mise_conf_for <workspace> <host...> -- cage_conf_for plus the per-cage mise
# cache volume the shipped template offers (share/rip-cage/cage.yaml.template:
# named rc-mise-cache-<cage> at /home/agent/.local/share/mise, ADR-015 D2 as
# evolved by rip-cage-p4ss.2). The bare fixture declares no named volumes, so
# check 27's whole subject -- a second cage NOT seeing the first's cache -- had
# nothing to hit. The cage name comes from rc's own container_name(), as
# tests/_cage-conf-lib.sh does, so `rc destroy` reaps exactly this volume.
# Inserted after the workspace mount line rather than duplicating the template
# here, so the fixture keeps tracking cage_conf_for.
_mise_conf_for() {
  local _mw="$1"; shift
  local _mc _mname
  _mname=$(bash -c "source '${RC}' 2>/dev/null; container_name \"\$(cd '$_mw' && pwd -P)\"") || return 1
  [[ -n "$_mname" ]] || return 1
  _mc=$(cage_conf_for "$_mw" "$MISE_IMAGE" "$@") || return 1
  awk -v vol="rc-mise-cache-${_mname}" '
    { print }
    /:\/workspace"$/ && !done {
      print "  - named: \"" vol "\""
      print "    target: /home/agent/.local/share/mise"
      print "    create: ensure-exists"
      done = 1
    }
  ' "$_mc" > "${_mc}.mise" && mv "${_mc}.mise" "$_mc"
  printf '%s\n' "$_mc"
}

# Check 26: mise provisions node version declared in .nvmrc (ADR-015 D3)
_nvmrc_ws="${MISE_TMP}/nvmrc-test"
mkdir -p "$_nvmrc_ws"
printf '20.18.0\n' > "${_nvmrc_ws}/.nvmrc"
git -C "$_nvmrc_ws" init > /dev/null 2>&1
_nvmrc_container=$(container_name "$(realpath "$_nvmrc_ws")")
scratch_cage_register "$_nvmrc_container"
RC_CAGE_CONF="$(_mise_conf_for "$_nvmrc_ws" nodejs.org mise-versions.jdx.dev)" \
  "$RC" up "$_nvmrc_ws" < /dev/null > /tmp/rc-e2e-mise-nvmrc-up.out 2>&1 || true
_nvmrc_resolved=$(realpath "$_nvmrc_ws")
_nvmrc_container=$(_find_cage_by_source_path "$_nvmrc_resolved")

if [[ -z "$_nvmrc_container" ]]; then
  check "mise: .nvmrc=20.18.0 → node v20.18.0 provisioned (ADR-015 D3)" "fail" \
    "container did not start (see /tmp/rc-e2e-mise-nvmrc-up.out)"
  check "mise: node binary path under mise installs dir" "fail" "no container"
else
  node_ver=$(msb exec "$_nvmrc_container" -- zsh -lic 'cd /workspace && node --version' 2>/dev/null | tail -1)
  if [[ "$node_ver" == "v20.18.0" ]]; then
    check "mise: .nvmrc=20.18.0 → node v20.18.0 provisioned (ADR-015 D3)" "pass" \
      "node --version=$node_ver"
  else
    check "mise: .nvmrc=20.18.0 → node v20.18.0 provisioned (ADR-015 D3)" "fail" \
      "expected v20.18.0, got '${node_ver:-<empty>}'"
  fi

  # shellcheck disable=SC2016  # $(which node) expands in the guest zsh
  node_path=$(msb exec "$_nvmrc_container" -- zsh -lic 'cd /workspace && readlink -f $(which node)' 2>/dev/null | tail -1)
  if grep -q '/mise/installs/node/20.18.0/' <<<"$node_path"; then
    check "mise: node binary path under mise installs dir" "pass" "$node_path"
  else
    check "mise: node binary path under mise installs dir" "fail" \
      "path='${node_path:-<empty>}'"
  fi
fi

# Check 27: mise cache isolation (rip-cage-p4ss.2, ADR-015 D2 evolved) -- cage A
# plants a file in its mise data dir; a second cage B, up while A still
# stands, must not see it. A shared writable cache is the cross-cage channel
# this closes: whatever A drops there, B would put on its PATH.
_plant_ok=0
if [[ -n "$_nvmrc_container" ]] \
    && msb exec "$_nvmrc_container" -- bash -c 'touch ~/.local/share/mise/PLANT-p4ss2' >/dev/null 2>&1; then
  _plant_ok=1
fi

_cache_ws="${MISE_TMP}/cache-test"
mkdir -p "$_cache_ws"
printf '20.18.0\n' > "${_cache_ws}/.nvmrc"
git -C "$_cache_ws" init > /dev/null 2>&1
_cache_container=$(container_name "$(realpath "$_cache_ws")")
scratch_cage_register "$_cache_container"
RC_CAGE_CONF="$(_mise_conf_for "$_cache_ws" nodejs.org mise-versions.jdx.dev)" \
  "$RC" up "$_cache_ws" < /dev/null > /tmp/rc-e2e-mise-cache-up.out 2>&1 || true
_cache_resolved=$(realpath "$_cache_ws")
_cache_container=$(_find_cage_by_source_path "$_cache_resolved")

if [[ "$_plant_ok" -ne 1 ]]; then
  check "mise: a second cage does not see the first cage's mise cache (ADR-015 D2)" "fail" \
    "could not plant in cage A '${_nvmrc_container:-<none>}'"
elif [[ -z "$_cache_container" ]]; then
  check "mise: a second cage does not see the first cage's mise cache (ADR-015 D2)" "fail" \
    "container did not start (see /tmp/rc-e2e-mise-cache-up.out)"
else
  _plant_seen=$(msb exec "$_cache_container" -- bash -c \
    'test -e ~/.local/share/mise/PLANT-p4ss2 && echo seen || echo absent' 2>/dev/null | tail -1)
  if [[ "$_plant_seen" == "absent" ]]; then
    check "mise: a second cage does not see the first cage's mise cache (ADR-015 D2)" "pass" \
      "PLANT in ${_nvmrc_container} absent in ${_cache_container}"
  else
    check "mise: a second cage does not see the first cage's mise cache (ADR-015 D2)" "fail" \
      "cage B ${_cache_container} reported '${_plant_seen:-<empty>}' for cage A's PLANT"
  fi
fi
for _mc_cage in "$_nvmrc_container" "$_cache_container"; do
  [[ -n "$_mc_cage" ]] || continue
  _d_out=$("$RC" destroy "$_mc_cage" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_mc_cage' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_mc_cage"
  fi
done

# Check 28: mise provisions yarn via packageManager field in package.json (ADR-015 D3)
_yarn_ws="${MISE_TMP}/yarn-test"
mkdir -p "$_yarn_ws"
cat > "${_yarn_ws}/package.json" << 'PKGJSON'
{
  "name": "test-yarn-project",
  "version": "1.0.0",
  "packageManager": "yarn@1.22.22"
}
PKGJSON
git -C "$_yarn_ws" init > /dev/null 2>&1
# yarn classic ships via mise's vfox-yarn plugin: the plugin itself is
# fetched from GitHub releases, then the yarn tarball from
# classic.yarnpkg.com, with mise-versions.jdx.dev consulted for version
# resolution (all four discovered live via the trace-log deny-miner
# against a real cage -- see the section header above).
_yarn_container=$(container_name "$(realpath "$_yarn_ws")")
scratch_cage_register "$_yarn_container"
RC_CAGE_CONF="$(_mise_conf_for "$_yarn_ws" \
      nodejs.org classic.yarnpkg.com mise-versions.jdx.dev \
      release-assets.githubusercontent.com github.com api.github.com \
      codeload.github.com objects.githubusercontent.com)" \
  "$RC" up "$_yarn_ws" < /dev/null > /tmp/rc-e2e-mise-yarn-up.out 2>&1 || true
_yarn_resolved=$(realpath "$_yarn_ws")
_yarn_container=$(_find_cage_by_source_path "$_yarn_resolved")

if [[ -z "$_yarn_container" ]]; then
  check "mise: packageManager=yarn@1.22.22 → yarn 1.22.22 provisioned (ADR-015 D3)" "fail" \
    "container did not start (see /tmp/rc-e2e-mise-yarn-up.out)"
else
  yarn_ver=$(msb exec "$_yarn_container" -- zsh -lic 'cd /workspace && yarn --version' 2>/dev/null | tail -1)
  if [[ "$yarn_ver" == "1.22.22" ]]; then
    check "mise: packageManager=yarn@1.22.22 → yarn 1.22.22 provisioned (ADR-015 D3)" "pass" \
      "yarn --version=$yarn_ver"
  else
    check "mise: packageManager=yarn@1.22.22 → yarn 1.22.22 provisioned (ADR-015 D3)" "fail" \
      "expected 1.22.22, got '${yarn_ver:-<empty>}'"
  fi
  _d_out=$("$RC" destroy "$_yarn_container" 2>&1)
  _d_rc=$?
  if [[ "$_d_rc" -ne 0 ]]; then
    echo "WARNING: failed to destroy '$_yarn_container' (exit ${_d_rc}): ${_d_out}" >&2
  else
    scratch_cage_deregister "$_yarn_container"
  fi
fi

# -----------------------------------------------------------------------------
# Summary
# -----------------------------------------------------------------------------

echo ""
echo "=== E2E Summary: $PASS/$TOTAL passed, $FAIL failed ==="
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
exit 0

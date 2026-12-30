#!/usr/bin/env bash
# Runs every host-side test. Exits non-zero on any failure.
# Called by `rc test --host` and CI.
#
# Usage:
#   bash tests/run-host.sh                     # run all tests (default)
#   bash tests/run-host.sh --host-only          # skip NEEDS_CONTAINER tests (CI mode)
#   bash tests/run-host.sh --list               # print the selected ordered basenames (respects --batch/--only), exit
#   bash tests/run-host.sh --batch K/N          # run only slice K of N (1-based, deterministic)
#   bash tests/run-host.sh --only 'glob,glob'   # run only basenames matching a comma-separated glob list
#   bash tests/run-host.sh --ledger PATH        # append PASS/FAIL/SKIP+duration rows to PATH (or set RC_TEST_LEDGER)
#   bash tests/run-host.sh --dry-run            # with --batch/--only/--ledger: record selection without executing tests
#   bash tests/run-host.sh --ledger-summary PATH...  # union ledger files against the full enumeration; report never-run files + totals
#   bash tests/run-host.sh --expect-no-skip 'glob,glob'  # or RC_TEST_EXPECT_NO_SKIP: a body-decided SKIP on a
#                                                # matching basename ledgers FAIL instead -- declares "this probe
#                                                # MUST run (not self-skip) under today's configuration"
#
# Every --only / --expect-no-skip pattern must match at least one listed test,
# or the run exits 2 naming it, before any test runs. An empty --batch slice of
# patterns that do match is not an error.
#
# rip-cage-7atw.13: --batch/--only/--ledger/--ledger-summary let a full-suite
# run be split into resumable, unioned slices (mac-mini background-task
# lifetime kills runs at ~1hr) while --ledger-summary's zero-row detection
# proves the union is complete. Default invocation (no flags) is unchanged.
#
# rip-cage-pow0: a test file can exit 0 for two different reasons -- "I ran
# and proved my guarantee" (PASS) or "my precondition is absent, I checked
# nothing" (SKIP). The suite ledger used to fold both into PASS. A test whose
# stdout has a line starting "SKIP" followed by a space, colon, or open paren
# (matches "SKIP:", "SKIP (NEEDS_CONTAINER / RC_E2E):", "SKIP C6:", etc --
# every self-skip spelling actually in use in tests/ as of rip-cage-pow0
# round 2; deliberately does NOT match "SKIPPED"/"SKIPS"/"SKIP_"-prefixed
# identifiers) AND never prints a single "PASS"-prefixed line is treated as a
# body-decided SKIP, not a PASS -- see run_test's classification block.
# --expect-no-skip closes the "a SKIP column alone is cosmetic" gap: without
# it, a probe silently switching from PASS to SKIP (e.g. an asset relocation)
# is still a green suite. Name it there and the same event becomes a FAIL.
#
# HOST-ONLY INVARIANT: rc exits immediately when /etc/rip-cage/release is present.
# This script will never succeed from inside a rip-cage container.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# rip-cage-p0hd: the pre-test daemon calls (msb, docker) are bounded by
# _run_with_timeout, RH_DAEMON_TIMEOUT seconds each, so a wedged daemon fails
# fast with a WARNING instead of hanging the suite before any test runs.
# shellcheck source=cli/lib/docker.sh
source "${SCRIPT_DIR}/../cli/lib/docker.sh"
RH_DAEMON_TIMEOUT="${RH_DAEMON_TIMEOUT:-10}"

# ---------------------------------------------------------------------------
# Flag parsing. --host-only is the original flag (kept positionally
# compatible: `bash tests/run-host.sh --host-only` behaves exactly as
# before). The rip-cage-7atw.13 flags below it are additive; a bare
# invocation with no arguments takes the same path it always has.
# Classification is a DENYLIST: NEEDS_CONTAINER lists tests that require a
# live cage or ANTHROPIC_API_KEY; everything else runs by default (HOST_ONLY).
# Safe-failure direction: a newly-added test runs in CI by default and fails
# loudly if it actually needs a container — rather than being silently dropped.
# ---------------------------------------------------------------------------
HOST_ONLY_MODE=false
RH_BATCH_K=""
RH_BATCH_N=""
RH_ONLY_FILTER=""
RH_LEDGER_PATH="${RC_TEST_LEDGER:-}"
RH_EXPECT_NO_SKIP_FILTER="${RC_TEST_EXPECT_NO_SKIP:-}"
RH_DRY_RUN=false
RH_LIST_MODE=false
RH_LEDGER_SUMMARY_MODE=false
RH_LEDGER_SUMMARY_FILES=()
# rip-cage-or84: image_digest captured at run START (by _rh_ledger_write_
# header, regardless of whether a ledger is configured) so the run-end
# CAVEAT check below has something to compare against.
RH_START_IMAGE_DIGEST=""
# rip-cage-ely4.7.9: the same, for msb's own copy of the image -- the store a
# cage actually boots from.
RH_START_MSB_IMAGE_DIGEST=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host-only)
      HOST_ONLY_MODE=true
      export RC_HOST_ONLY=1
      shift
      ;;
    --batch)
      if [[ -z "${2:-}" ]]; then
        echo "ERROR: --batch requires K/N (e.g. --batch 1/4)" >&2
        exit 2
      fi
      RH_BATCH_K="${2%%/*}"
      RH_BATCH_N="${2##*/}"
      if ! [[ "$RH_BATCH_K" =~ ^[0-9]+$ && "$RH_BATCH_N" =~ ^[0-9]+$ \
            && "$RH_BATCH_N" -ge 1 && "$RH_BATCH_K" -ge 1 && "$RH_BATCH_K" -le "$RH_BATCH_N" ]]; then
        echo "ERROR: --batch expects K/N with 1<=K<=N (got: $2)" >&2
        exit 2
      fi
      shift 2
      ;;
    --only)
      if [[ -z "${2:-}" ]]; then
        echo "ERROR: --only requires a comma-separated basename/glob list" >&2
        exit 2
      fi
      RH_ONLY_FILTER="$2"
      shift 2
      ;;
    --ledger)
      if [[ -z "${2:-}" ]]; then
        echo "ERROR: --ledger requires a PATH" >&2
        exit 2
      fi
      RH_LEDGER_PATH="$2"
      shift 2
      ;;
    --expect-no-skip)
      if [[ -z "${2:-}" ]]; then
        echo "ERROR: --expect-no-skip requires a comma-separated basename/glob list" >&2
        exit 2
      fi
      RH_EXPECT_NO_SKIP_FILTER="$2"
      shift 2
      ;;
    --dry-run)
      RH_DRY_RUN=true
      shift
      ;;
    --list)
      RH_LIST_MODE=true
      shift
      ;;
    --ledger-summary)
      RH_LEDGER_SUMMARY_MODE=true
      shift
      # Remaining args are ledger file paths (variadic, terminal).
      while [[ $# -gt 0 ]]; do
        RH_LEDGER_SUMMARY_FILES+=("$1")
        shift
      done
      ;;
    *)
      echo "ERROR: unrecognized argument: $1" >&2
      exit 2
      ;;
  esac
done

# rip-cage-1as6.16 (human ruling 2026-11-30, Q4 option A): one host-level suite lock.
# A full run holds it exclusive; --host-only holds it shared, so host-only runs may
# overlap each other but never a full run. --list/--dry-run/--ledger-summary run no
# test body and take no lock. A refused run names the live holder(s) and exits 3.
if [[ "$RH_LIST_MODE" != true && "$RH_DRY_RUN" != true && "$RH_LEDGER_SUMMARY_MODE" != true ]]; then
  RH_LOCK="${RC_RUN_HOST_LOCK:-/tmp/rip-cage-run-host.$(id -u).lock}"
  if ! command -v flock >/dev/null 2>&1; then
    echo "NOTE: flock not found; running without the host-level suite lock (rip-cage-1as6.16)" >&2
  else
    _rh_lock_flag=-x; _rh_lock_kind=full
    if [[ "$HOST_ONLY_MODE" == true ]]; then _rh_lock_flag=-s; _rh_lock_kind=host-only; fi
    exec 9>>"$RH_LOCK"
    if ! flock -n "$_rh_lock_flag" 9; then
      echo "ERROR: another tests/run-host.sh run holds the host suite lock ${RH_LOCK}; refusing to overlap it (rip-cage-1as6.16)." >&2
      while read -r _rh_pid _rh_rest; do
        kill -0 "$_rh_pid" 2>/dev/null && echo "  holder: pid ${_rh_pid} ${_rh_rest}" >&2
      done < "$RH_LOCK"
      echo "  (if no holder is listed above, a leftover child of a finished run holds it: fuser ${RH_LOCK})" >&2
      exit 3
    fi
    if [[ "$_rh_lock_kind" == full ]]; then : > "$RH_LOCK"; fi
    echo "$$ ${_rh_lock_kind} started=$(date -u +%Y-%m-%dT%H:%M:%SZ) cwd=${PWD}" >> "$RH_LOCK"
  fi
fi

# Accumulate failures across ALL test files rather than aborting at the first
# one (set -e would otherwise stop the suite at the first failing test, hiding
# the rest — a thrashing trap for CI where each red cycle costs ~12min). The
# driver runs every test, collects the failures, and exits non-zero at the end.
FAILED_TESTS=()
# rip-cage-56gf: FAILED_TAILS[i] holds the last lines of FAILED_TESTS[i]'s output, printed in the
# final summary so a failure is diagnosable without re-running the file. Reporting only.
FAILED_TAILS=()

# rip-cage-pow0: PASS_COUNT/SKIP_COUNT/SKIPPED_TESTS give a normal (non
# --ledger-summary) run its own TOTALS line -- FAIL's count is
# ${#FAILED_TESTS[@]}, already tracked above. SKIPPED_TESTS names every
# skipped basename (dry-run, needs-container, AND body-decided self-skip) so
# a permanently-skipping probe is visible at a glance, not just counted.
PASS_COUNT=0
SKIP_COUNT=0
SKIPPED_TESTS=()
# rip-cage-1as6.14: PASS files that also printed SKIP lines ("basename (N SKIP line(s))").
# The classification in run_test sees only a file with SKIP and no PASS; a
# partial self-skip inside a PASS file is otherwise invisible in the summary.
PARTIAL_SKIP_TESTS=()

# Tests that REQUIRE a running rip-cage container or live API key.
# Each entry carries a one-line comment explaining why.
# RC_IMAGE forwarding (rip-cage-1r5u): run_test and run_pytest pass an exported
# RC_IMAGE unchanged only to files listed here and unset it for every other file,
# so a host-tier test behaves the same whatever the operator exported.
NEEDS_CONTAINER=(
  # the agent-CLI test: RETIRED with the verbs it tested (rip-cage-ely4.7.3 /
  # ADR-031 D3). Its subject was the agent-facing CLI contract, and six of its
  # fifteen cases drove `rc ls` or `rc down`, plus one asserting an
  # allowed-roots warning whose guard ADR-031 D2 deleted. Every SURVIVING
  # subject is already covered in the HOST tier, which is strictly better --
  # this file was container-gated and therefore invisible to --host-only:
  # path hardening, the destroy dry-run and the AGENTS.md rules section in
  # test-dg6.2.sh; `rc build --output json` in
  # test-build-msb-load.sh; `rc test --output json` in test-rc-commands.sh
  # (Test 15); `rc up --dry-run` JSON in test-json-output.sh. Nothing was
  # dropped without a home.
  "test-pi-sessions-survive-replace-live.sh"  # rip-cage-78m3: boots one scratch cage from the template, starts a pi conversation, rc up --replace, resumes it; needs msb + a scratch RC_IMAGE + the host OPENROUTER secret; SKIPs without it
  "test-pi-e2e.sh"           # calls rc up; pi creds ride msb secrets copied from the host (secrets/OPENROUTER, host pi's openai-codex login); SKIPs per provider without one
  "test-pi-install.sh"       # runs docker run --rm rip-cage:latest; requires a pre-built rip-cage image
  "test-image-waste.sh"      # rip-cage-pawn: docker run + history on a built image (RC_WASTE_IMAGE, default rip-cage:latest); SKIPs without it
  "test-pi-auth-mount.sh"    # calls rc up to create a live container; inspects container env + mounts
  "test-pi-cage-context.sh"  # calls rc up to create a live container; inspects CLAUDE.md inside cage
  "test-claude-concurrency.sh" # requires a live rip-cage container with Claude auth (ANTHROPIC_API_KEY or OAuth)
  "test-auth-secret-live.sh"  # rip-cage-ely4.7.17: boots one scratch cage from the shipped template; needs msb + the host CCTOK secrets file
  "test-claude-headless-live.sh"  # rip-cage-2dyy: execs claude -p into an existing running cage named by RC_HEADLESS_CAGE (read + exec only); needs msb + an authed cage; SKIPs without RC_HEADLESS_CAGE
  "test-claude-unattended-start-live.sh"  # rip-cage-jimf: boots one scratch cage from the template (create + resume) and drives interactive claude in a pty; needs msb + a scratch RC_IMAGE
  "test-claude-recipe-dialogs-live.sh"  # rip-cage-n7kw.5: probes a pinned running cage (RC_TEST_CONTAINER) composed with examples/claude; SKIPs unset
  "test-init-mount-guard-live.sh"  # rip-cage-f08b: boots one scratch cage twice (template, then whole ~/.claude mounted rw); needs msb + a scratch RC_IMAGE
  "test-claude-preferences-live.sh"  # rip-cage-vgtv.5: boots one scratch cage with the preferences + output-styles lines (skill step on a fixture HOME), then resumes with a hostile file; needs msb + a scratch RC_IMAGE
  "test-mise-cache-isolation-live.sh"  # rip-cage-p4ss.2: boots two scratch cages from the template; needs msb + a scratch RC_IMAGE
  "test-git-parent-pins-live.sh"  # rip-cage-p4ss.17: boots one scratch cage from the template with an inner repo, a submodule, a .beads and a hidden repo; needs msb + a scratch RC_IMAGE
  "test-config-locks-live.sh"  # rip-cage-p4ss.3: boots one scratch cage from the template and recreates it twice; needs msb + a scratch RC_IMAGE
  "test-git-config-cover-live.sh"  # rip-cage-rsh9.2: boots one scratch cage from the template with two repos and a bare remote mounted; needs msb + a scratch RC_IMAGE
  "test-beads-exec-cover-live.sh"  # rip-cage-p4ss.14: boots one scratch cage from the template on a repo with a real beads database; needs msb, a host bd + a scratch RC_IMAGE
  "test-mount-quota-live.sh"  # rip-cage-p4ss.6: boots one scratch cage from the template and fills it to a 64M quota; needs msb + a scratch RC_IMAGE
  "test-provider-env-guest-absent.sh"  # rip-cage-565x: boots one scratch cage with fake provider keys exported and asserts none reach the guest env; needs msb + a scratch RC_IMAGE
  "test-claude-json-seed-synthesis.sh" # rip-cage-vwka: spins its own real cages via rc up (non-possession + possession) to verify R4 seed synthesis; requires docker + msb + a pre-built rip-cage image
  # test-multiplexer-lifecycle.sh, test-agent-mail-concurrent.sh and
  # test-multiplexer-agent-e2e.sh: GONE with the manifest corpus they built
  # their fixture images from (rip-cage-ely4.7.4 / ADR-031 D4). Two are
  # retired outright, one is deferred to rip-cage-ely4.7.8. What each covered,
  # and the one capability that goes with them, is recorded on ely4.7.4 --
  # `bd show rip-cage-ely4.7.4`, not restated here.
  "test-session-persistence.sh" # Phase 3 calls rc up + docker exec for dn2 projects/sessions persist-to-host (rip-cage-b6ia)
  "test-pi-no-extensions.sh"  # rip-cage-sn1h: LOCKED-VARIANT-ONLY probe; requires running cage; self-skips under shipped OPEN default (rip-cage-p35a.1 / ADR-027 D1)
  "test-skills.sh"            # live meta-skill MCP handshake + cage-path/settings assertions inside a container (rip-cage-b6ia)
  "test-cc-managed-settings-probe.sh" # rip-cage-wlwc.1: D8 CC managed-settings anchor probe — requires live authed cage + API call; self-skips if no cage or unauthed (NEEDS_CONTAINER+AUTH)
  "test-cc-dcg-managed-settings.sh"  # rip-cage-r9n4: DCG managed-settings regression — proves managed deny survives stripping ALL agent-writable layers; requires live authed cage (NEEDS_CONTAINER+AUTH)
  "test-mount-mode-e2e.sh"           # rip-cage-wlwc.3: real-cage ro/rw behavioral probes (RE1-RE3); self-skips without RC_E2E=1
  "test-doctor-runnability.sh"       # rip-cage-2cks: spins live cages (rc up + msb create) to exercise rc doctor's cwd/workspace-resolution probes; self-skips when RC_IMAGE is unset/empty or without docker, msb, or host bd; refuses RC_IMAGE=rip-cage:latest (FAIL) — rip-cage-b8kd.8.3
  "test-msb-boot-smoke.sh"           # rip-cage-7dkq (S1, msb migration): needs live docker + live msb + a pre-built rip-cage:latest image to actually boot a cage; self-skips (SKIP:, exit 0) without any of the three
  "test-msb-lifecycle-create-resume.sh" # rip-cage-b8kd.14: real rc up, stop and resume; self-skips without docker, msb or the image
  "test-msb-lifecycle-doctor.sh"     # rip-cage-b8kd.14: rc doctor on a real cage; self-skips without docker, msb or the image
  "test-msb-lifecycle-graceful-stop.sh" # rip-cage-i5pp: PERSIST boots a real msb sandbox (create/exec/stop/start); the hermetic STRUCT/R12 greps moved to test-msb-graceful-stop-struct.sh (rip-cage-qgkc); self-skips without msb or a pre-built image
  "test-msb-lifecycle-cockpit-reregistration.sh" # rip-cage-k7ms: boots a real msb sandbox from an image carrying the examples/herdr recipe (RC_TEST_IMAGE) to prove the herdr start hook, attach and re-registration on resume; self-skips without msb, python3 or herdr in the image
  "test-e2e-lifecycle.sh"           # rip-cage-1gyo: the rc test --e2e lifecycle (ADR-013 D1): rc up/resume/destroy on ~10 real cages from rip-cage:latest; needs live docker + msb + that image loaded; self-skips without any of the three
  "test-declared-user-live.sh"       # rip-cage-sk79.5: builds a scratch image declaring a test user (daemon, trivial multiplexer, owned_dirs on a named volume, a /.msb/scripts plant hook) FROM the base and drives rc up, attach, rc test, a kill and a stop/start; self-skips without docker+msb or a base without run-declared
  "test-pi-guard-herdr-live.sh"      # rip-cage-r2rq: builds base + examples/dcg + herdr + herdr-pi and drives the installed pi in a cage with a scripted model (guard, trust question, herdr session restore); self-skips without docker+msb or a base
  "test-herdr-owner-live.sh"         # rip-cage-sk79.6: builds base + examples/herdr-owner and boots a cage to prove who runs what; self-skips without docker+msb or a base with the pane helper
  "test-as-agent-live.sh"            # rip-cage-sk79.4: builds a fixture image on the base and boots a cage to prove the setuid pane helper's contract under msb; self-skips without docker+msb or a base without the helper
  "test-floor-probe.sh"              # rip-cage-ely4.12: builds two DELIBERATELY BROKEN extension images and boots a cage on each to prove the floor probe refuses them; needs live docker + msb + a base image carrying the probe; self-skips without any of the three
  "test-init-hooks.sh"               # rip-cage-n7kw.3: builds three extension images planting hooks in /etc/rip-cage/init.d and boots a cage on each (order, variables, privilege, fail-warn, exit-100 refusal, resume, floor refusal of a writable hook); needs live docker + msb + a base image; self-skips without them
  "test-dcg-hook-live.sh"            # rip-cage-n7kw.12.6: builds dcg compositions (healthy, no wrapper, pi launch without -e, malformed config) FROM the base and boots a cage on each: the 80-dcg-guard hook refuses each fault with exit 100; needs live docker + msb + a base image; self-skips without them
  "test-codex-hook-live.sh"          # rip-cage-n7kw.12.7: builds the codex recipe (its snippet verbatim) FROM the base, boots a cage with the placeholder mounted, and checks ~/.codex/auth.json is mode 0600; needs docker + msb + network for the npm install; self-skips without docker+msb
  "test-boot-descriptor.sh"          # rip-cage-ely4.7.12: its own banner always said NEEDS_CONTAINER but it was never listed here, so --host-only ran it and it did a docker build + msb load + rc up on this host; needs live docker + msb + a base image carrying rc-boot-merge; self-skips without any of the three
  "test-protected-paths-ro-mount-live.sh" # rip-cage-849o: a real rc up on a config that ro-mounts a dir holding a dummy protected file; the cage boots, the file reads empty in-guest, the sibling reads, writes fail, resume re-covers; a failing-mount scratch image stops the cage before init; needs live docker + msb + rip-cage:latest; self-skips without them
  "test-security-model-injection.sh" # rip-cage-ely4.7.12: prompt-injection probes (ADR-024) that boot a real cage on the native config and try to widen egress from inside; needs live docker + msb + a pre-built rip-cage image; self-skips without them
  "test-secret-not-in-msb-logs-live.sh"  # rip-cage-rsh9.13: boots one scratch cage with fake secrets and greps msb system logs + inspect for the values; needs msb + a scratch RC_IMAGE
)

# Helper: check if a given test basename is in NEEDS_CONTAINER.
_is_needs_container() {
  local name
  name="$(basename "$1")"
  for entry in "${NEEDS_CONTAINER[@]}"; do
    local entry_name
    entry_name="$(echo "$entry" | awk '{print $1}')"
    if [[ "$name" == "$entry_name" ]]; then
      return 0
    fi
  done
  return 1
}

# ---------------------------------------------------------------------------
# rip-cage-7atw.13 selection/ledger plumbing.
#
# _RH_MODE drives what run_test/run_pytest actually do:
#   "enumerate" — used only by --ledger-summary, to learn the driver's own
#                 TRUE full enumeration (ignores --batch/--only on purpose —
#                 the aggregator's zero-row detector needs the universal set,
#                 not whatever selection happened to be passed alongside it).
#                 Records the basename and returns immediately; never
#                 executes a test body.
#   "list"      — used by --list. Applies the normal --batch/--only
#                 selection, then echoes the basename instead of executing —
#                 i.e. "what would this invocation run". Near-instant.
#   "run"       — the normal path (default invocation, --host-only,
#                 --batch, --only, --dry-run all flow through here).
#
# Selection is by call-ordinal position (1-based, the same order the calls
# appear below), NOT by re-deriving the full list first — --batch K/N only
# needs the caller-supplied N, so no enumeration pass is required on the hot
# path. This keeps the default (no-flags) invocation's cost identical to
# before: one counter increment per call.
# ---------------------------------------------------------------------------
_RH_MODE="run"
_RH_CALL_INDEX=0
_RH_FULL_ENUM=()

# Deterministic selection for call ordinal `idx` (1-based) with basename
# `base`. No --batch/--only given => everything is selected (parity with the
# pre-7atw.13 default). Round-robin batch assignment (idx % N) means the
# same K/N over the same ordered call sequence always yields the same slice,
# so a union over K=1..N is provably the full set regardless of whether N
# evenly divides the total.
_rh_is_selected() {
  local base="$1" idx="$2"
  if [[ -n "$RH_BATCH_N" ]]; then
    local slot=$(( (idx - 1) % RH_BATCH_N + 1 ))
    [[ "$slot" -eq "$RH_BATCH_K" ]] || return 1
  fi
  if [[ -n "$RH_ONLY_FILTER" ]]; then
    _rh_matches_only "$base" || return 1
  fi
  return 0
}

# --only accepts a comma-separated list of basenames or globs.
_rh_matches_only() {
  local base="$1"
  local -a patterns
  IFS=',' read -ra patterns <<< "$RH_ONLY_FILTER"
  local p
  for p in "${patterns[@]}"; do
    # shellcheck disable=SC2254 # intentional glob match: $p is a user-supplied pattern, not a literal
    case "$base" in
      $p) return 0 ;;
    esac
  done
  return 1
}

# Appends one ledger row for a file this invocation actually attempted.
# Files outside this invocation's selection get zero rows here — that's what
# makes the aggregator's "union of batch ledgers" story work.
_rh_ledger_row() {
  local base="$1" status="$2" reason="$3" dur="$4"
  [[ -z "$RH_LEDGER_PATH" ]] && return 0
  local ts
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s|%s|%s|%s|%s\n' "$base" "$status" "$dur" "$reason" "$ts" >> "$RH_LEDGER_PATH"
}

# rip-cage-or84: shared rip-cage:latest image-digest resolver, used for both
# the ledger header's START value (_rh_ledger_write_header below) and the
# run-end CAVEAT comparison (_rh_check_image_tag_moved). Docker-unreachable
# falls back to "unavailable" rather than aborting (set -e safe: the
# fallback assignment always leaves the function's own exit status 0).
# Honors RC_TEST_STAMP_IMAGE_DIGEST (rip-cage-7atw.15) so a pinned
# batch-capture run compares its fixed pin against itself (never a spurious
# CAVEAT) instead of against live docker state the pin exists to decouple
# from.
_rh_resolve_image_digest() {
  if [[ -n "${RC_TEST_STAMP_IMAGE_DIGEST:-}" ]]; then
    echo "$RC_TEST_STAMP_IMAGE_DIGEST"
    return 0
  fi
  local digest="unavailable" _rc=0
  if command -v docker >/dev/null 2>&1; then
    digest="$(_run_with_timeout "$RH_DAEMON_TIMEOUT" docker image inspect --format '{{.Id}}' rip-cage:latest 2>/dev/null 9>&-)" || _rc=$?
    [[ "$_rc" -eq 124 ]] && echo "WARNING: docker did not answer within ${RH_DAEMON_TIMEOUT}s (docker image inspect); image digest recorded as 'unavailable' -- the docker daemon may be wedged." >&2
    [[ "$_rc" -ne 0 || -z "$digest" ]] && digest="unavailable"
  fi
  echo "$digest"
}

# rip-cage-ely4.7.9: msb keeps its OWN copy of the production image, and that
# copy is what a cage actually boots from. Watching only docker's tag missed
# an overwrite of msb's cache entirely -- the 2026-09-17 incident left docker
# correct and msb stale, which is the worse of the two failures: every probe
# afterwards runs the wrong image while the obvious check says the image is
# fine. This is the msb half of the same identity.
_rh_resolve_msb_image_digest() {
  if [[ -n "${RC_TEST_STAMP_MSB_IMAGE_DIGEST:-}" ]]; then
    echo "$RC_TEST_STAMP_MSB_IMAGE_DIGEST"
    return 0
  fi
  local digest="unavailable"
  if command -v msb >/dev/null 2>&1; then
    digest="$(_run_with_timeout "$RH_DAEMON_TIMEOUT" msb image inspect rip-cage:latest --format json 2>/dev/null 9>&- \
      | jq -r '.config.digest // empty' 2>/dev/null || true)"
    [[ -z "$digest" ]] && digest="unavailable"
  fi
  echo "$digest"
}

# _rh_image_identity_verdict <what> <start> <end>
#
# The comparison itself, split out from the reporting so it can be exercised
# with synthetic values. Prints nothing and returns 0 when the identity held
# or could not be read at either end; prints the report lines and returns 1
# when it genuinely moved. An unreadable end is NOT a move -- docker or msb
# being down mid-run is a different problem and must not be reported as a
# clobber.
_rh_image_identity_verdict() {
  local _what="$1" _start="$2" _end="$3"
  if [[ -z "$_start" || "$_start" == "unavailable" \
     || -z "$_end"   || "$_end"   == "unavailable" \
     || "$_start" == "$_end" ]]; then
    return 0
  fi
  echo "MOVED: rip-cage:latest (${_what}) changed during this run: ${_start} -> ${_end}."
  return 1
}

# One header line per invocation, stamping commit + rip-cage:latest image
# digest + RC_E2E on/off + timestamp. Docker-unreachable must not crash the
# driver — falls back to "unavailable".
#
# rip-cage-7atw.15: RC_TEST_STAMP_COMMIT / RC_TEST_STAMP_IMAGE_DIGEST, when
# set, are used VERBATIM instead of re-deriving per invocation. A multi-hour
# batched capture (rip-cage-7atw.14) re-derives commit/image_digest fresh on
# every batch by default -- but a concurrent session can commit to main (or
# rip-cage:latest can get rebuilt) mid-capture, which legitimately moves
# those derived values batch-to-batch and would fail 7atw.13's header-
# coherence check even though every file ran against the SAME intended
# baseline. Pinning lets the capturer fix one identity for the whole run.
# Unset (the default) = today's per-invocation auto-derivation, unchanged.
#
# rip-cage-or84: RH_START_IMAGE_DIGEST is captured HERE unconditionally
# (even with no --ledger configured) so _rh_check_image_tag_moved at run end
# always has a START value to compare against — the ledger-file write itself
# still only happens when RH_LEDGER_PATH is set.
_rh_ledger_write_header() {
  local commit img_digest e2e_flag ts
  if [[ -n "${RC_TEST_STAMP_COMMIT:-}" ]]; then
    commit="$RC_TEST_STAMP_COMMIT"
  else
    commit="$(git -C "$SCRIPT_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
  fi
  img_digest="$(_rh_resolve_image_digest)"
  RH_START_IMAGE_DIGEST="$img_digest"
  RH_START_MSB_IMAGE_DIGEST="$(_rh_resolve_msb_image_digest)"
  [[ -z "$RH_LEDGER_PATH" ]] && return 0
  e2e_flag="${RC_E2E:-0}"
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '#RUN commit=%s image_digest=%s rc_e2e=%s timestamp=%s\n' "$commit" "$img_digest" "$e2e_flag" "$ts" >> "$RH_LEDGER_PATH"
}

# rip-cage-or84: run-end counterpart to the ledger header's START
# image_digest. Re-resolves the digest AFTER _run_all_tests has finished and,
# if it differs from the START value captured in _rh_ledger_write_header,
# prints an advisory CAVEAT naming the mid-run tag move as a named condition
# -- so any image-dependent probe failure in this run is not read as a bare,
# uninformative red (rip-cage-or84 / rip-cage-sw6s).
#
# NO LONGER ADVISORY (rip-cage-ely4.7.9). This was a CAVEAT that changed
# nothing: it printed, the run still exited 0, and the operator was left to
# notice a line in a thousand-line log. On 2026-09-17 it fired for real on a
# --host-only run, and the caveat was read as noise until someone checked the
# image by hand and found rip-cage:latest pointing at a months-old build with
# no floor probe in it. A suite that silently rewrites the host-global image
# every other run is not a suite anyone can cite as evidence.
#
# So a move now FAILS the run, over both stores: docker's tag and msb's cache
# entry. Sets RH_IMAGE_MOVED, which the exit-status path reads.
RH_IMAGE_MOVED=0
_rh_check_image_tag_moved() {
  local end_digest end_msb_digest _out _moved=0
  end_digest="$(_rh_resolve_image_digest)"
  end_msb_digest="$(_rh_resolve_msb_image_digest)"

  if ! _out=$(_rh_image_identity_verdict "docker image id" \
        "$RH_START_IMAGE_DIGEST" "$end_digest"); then
    _moved=1
    echo ""
    echo "$_out"
  fi
  if ! _out=$(_rh_image_identity_verdict "msb cache config digest" \
        "$RH_START_MSB_IMAGE_DIGEST" "$end_msb_digest"); then
    _moved=1
    echo ""
    echo "$_out"
  fi

  if [[ "$_moved" -eq 1 ]]; then
    RH_IMAGE_MOVED=1
    echo "        This run REWROTE the operator's production image. Every image-dependent"
    echo "        result above is suspect, and the host is left in a state no one chose."
    echo "        Restore before trusting anything: re-tag docker by digest, then"
    echo "        'docker save rip-cage:latest | msb load --tag rip-cage:latest'."
    echo "        A test needing its own image points rc at one with RC_IMAGE."
    echo "        See rip-cage-ely4.7.9 (this gate), rip-cage-or84 and rip-cage-sw6s."
  fi
}

# A batched real-world run (e.g. a multi-hour, kill-resumable baseline
# capture) can land its slices at DIFFERENT commits/images/RC_E2E postures.
# A union that is file-complete (every basename has a row) but stamped from
# incoherent #RUN headers is NOT a valid single-revision baseline -- it
# would certify a state that existed at no single point in time. Collects
# the distinct value-set seen for each of commit/image_digest/rc_e2e across
# ALL #RUN header lines in ALL given files; prints which field(s) diverge and
# their values. Prints nothing and returns 0 when every header agrees.
_rh_ledger_check_headers() {
  local -a files=("$@")
  local commits image_digests e2e_flags
  commits="$(grep -h '^#RUN' "${files[@]}" 2>/dev/null | grep -oE 'commit=[^ ]*' | sort -u)"
  image_digests="$(grep -h '^#RUN' "${files[@]}" 2>/dev/null | grep -oE 'image_digest=[^ ]*' | sort -u)"
  e2e_flags="$(grep -h '^#RUN' "${files[@]}" 2>/dev/null | grep -oE 'rc_e2e=[^ ]*' | sort -u)"

  local incoherent=false
  local -a msgs=()
  if [[ "$(printf '%s\n' "$commits" | grep -c .)" -gt 1 ]]; then
    incoherent=true
    msgs+=("  commit diverges: $(printf '%s' "$commits" | tr '\n' ' ')")
  fi
  if [[ "$(printf '%s\n' "$image_digests" | grep -c .)" -gt 1 ]]; then
    incoherent=true
    msgs+=("  image_digest diverges: $(printf '%s' "$image_digests" | tr '\n' ' ')")
  fi
  if [[ "$(printf '%s\n' "$e2e_flags" | grep -c .)" -gt 1 ]]; then
    incoherent=true
    msgs+=("  rc_e2e diverges: $(printf '%s' "$e2e_flags" | tr '\n' ' ')")
  fi

  if $incoherent; then
    echo "=== INCOHERENT RUN HEADERS across unioned ledgers ==="
    local m
    for m in "${msgs[@]}"; do
      echo "$m"
    done
    echo "A complete-but-incoherent union is not a valid single-revision baseline."
    echo ""
    return 1
  fi
  return 0
}

# Unions the given ledger files against the driver's own full enumeration
# (_RH_FULL_ENUM, populated by an "enumerate" pass before this is called).
# Last row seen per basename wins ("latest status"). Reports per-file status,
# the files with zero rows across ALL given ledgers (never ran — the
# silent-gap detector), and PASS/FAIL/SKIP totals. Exits non-zero when there
# is any never-run file, any FAIL, or the run headers are incoherent (see
# _rh_ledger_check_headers) -- so it doubles as a CI completeness+coherence gate.
_rh_ledger_summary() {
  local -a files=("$@")
  if [[ ${#files[@]} -eq 0 ]]; then
    echo "ERROR: --ledger-summary requires at least one ledger file" >&2
    return 2
  fi
  local f
  for f in "${files[@]}"; do
    if [[ ! -f "$f" ]]; then
      echo "ERROR: ledger file not found: $f" >&2
      return 2
    fi
  done

  # `if !` guards this the same way run_test/run_pytest guard `bash
  # "$test_file"` -- _rh_ledger_check_headers legitimately returns 1 on
  # divergence, and under set -e an unguarded failing statement would abort
  # the whole function here, silently skipping the completeness table below.
  local header_rc=0
  if ! _rh_ledger_check_headers "${files[@]}"; then
    header_rc=1
  fi

  local order_file
  order_file="$(mktemp)"
  printf '%s\n' "${_RH_FULL_ENUM[@]}" > "$order_file"

  # `|| summary_rc=$?` for the same set -e reason as the header check above:
  # the awk exits 1 on a red ledger, and a bare failing statement would abort
  # here, leaking $order_file and skipping the return below (rip-cage-b8kd.29).
  local summary_rc=0
  awk -F'|' -v order_file="$order_file" '
    BEGIN {
      while ((getline b < order_file) > 0) {
        order[++n] = b
      }
      close(order_file)
    }
    /^#/ { next }
    {
      # A torn write (mid-write SIGTERM during --ledger append) can glue the
      # next "#RUN ..." header directly onto this line with no separating
      # newline (the row content lands, its trailing newline does not).
      # That garbage can land in ANY field depending on exactly
      # where the tear fell -- most dangerously the timestamp field, which
      # a merely NF>=4 check never inspects, so the row would otherwise
      # look completely legitimate. Validate the full row shape: exactly 5
      # fields, status/duration/reason/timestamp each well-formed. Anything
      # else is malformed -- surfaced explicitly, never silently accepted
      # as a status and never silently vanished either.
      ok = (NF == 5) \
        && ($2 == "PASS" || $2 == "FAIL" || $2 == "SKIP") \
        && ($3 ~ /^[0-9]+$/) \
        && ($4 ~ /^[A-Za-z0-9_-]*$/) \
        && ($5 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$/)
      if (!ok) {
        malformed++
        malformed_list[malformed] = $0
        next
      }
      status[$1] = $2; dur[$1] = $3; reason[$1] = $4; seen[$1] = 1
    }
    END {
      pass = 0; fail = 0; skip = 0; zero = 0; malformed += 0
      print "=== ledger summary (enumerated: " n ") ==="
      for (i = 1; i <= n; i++) {
        b = order[i]
        if (seen[b]) {
          reason_suffix = (reason[b] != "" ? " [" reason[b] "]" : "")
          printf "%s: %s (%ss)%s\n", b, status[b], dur[b], reason_suffix
          if (status[b] == "PASS") pass++
          else if (status[b] == "FAIL") fail++
          else if (status[b] == "SKIP") skip++
        } else {
          print b ": NEVER-RUN"
          zero++
          zero_list[++zn] = b
        }
      }
      print ""
      if (zero > 0) {
        print "=== " zero " FILE(S) NEVER RAN (zero ledger rows) ==="
        for (i = 1; i <= zn; i++) print "  ZERO-ROW: " zero_list[i]
        print ""
      }
      if (malformed > 0) {
        print "=== " malformed " MALFORMED LEDGER ROW(S) (torn/short write -- not counted as PASS/FAIL/SKIP) ==="
        for (i = 1; i <= malformed; i++) print "  MALFORMED: " malformed_list[i]
        print ""
      }
      print "TOTALS: PASS=" pass " FAIL=" fail " SKIP=" skip " ZERO=" zero " MALFORMED=" malformed " ENUMERATED=" n
      if (zero > 0 || fail > 0 || malformed > 0) exit 1
      exit 0
    }
  ' "${files[@]}" || summary_rc=$?
  rm -f "$order_file"
  if [[ "$header_rc" -ne 0 ]]; then
    return "$header_rc"
  fi
  return "$summary_rc"
}

# rip-cage-1as6.21: per-file bound. One hung test file must not hang the gate.
# RC_TEST_FILE_TIMEOUT (seconds) bounds each file run_test/run_pytest executes.
# DEFAULT 1800s. Warrant: CI's host-only ledger (run 46140263162, main 298dce3,
# 2026-11-28) has its slowest file at test-device-ceiling.sh = 878s; 1800s is
# 2.05x that (>= 2x margin; a local run measured 681s). Cutting that file
# (rip-cage-1as6.33) widens the margin. A timeout kills the file's whole process group, prints a
# FAIL line, and ledgers FAIL with reason "timeout" -- never SKIP.
RH_FILE_TIMEOUT="${RC_TEST_FILE_TIMEOUT:-1800}"

# _rh_run_bounded OUT_FILE CMD...  -- runs CMD with stdout teed to OUT_FILE
# (the pre-existing `CMD | tee OUT_FILE`), under RH_FILE_TIMEOUT. The pipeline
# runs in a background job with job control on, so it is its own process group
# (pgid == $!); on timeout (or INT/TERM to the driver) that group gets TERM,
# then KILL, so no child survives. Returns CMD's status, or 124 on timeout.
# stdin is /dev/null: a background group that read the tty would stop (SIGTTIN).
_rh_run_bounded() {
  local out_file="$1"; shift
  local pid deadline status=0
  set -m
  # 9>&-: the test body never inherits the suite-lock fd (rip-cage-uljh). A VM
  # or daemon it leaks would otherwise hold the lock forever and deadlock
  # every later gate; bash cannot open an fd close-on-exec, so close it here.
  { "$@" | tee "$out_file"; } </dev/null 9>&- &
  pid=$!
  set +m
  # shellcheck disable=SC2064 # pid is expanded now, on purpose
  trap "_rh_kill_group $pid; _run_host_cleanup; exit 130" INT TERM
  deadline=$((SECONDS + RH_FILE_TIMEOUT))
  while kill -0 "$pid" 2>/dev/null; do
    if [[ "$SECONDS" -ge "$deadline" ]]; then
      _rh_kill_group "$pid"
      wait "$pid" 2>/dev/null || true
      trap '_run_host_cleanup; exit 130' INT TERM
      echo "FAIL (timeout after ${RH_FILE_TIMEOUT}s, process group killed)" >&2
      return 124
    fi
    sleep 1
  done
  wait "$pid" || status=$?
  trap '_run_host_cleanup; exit 130' INT TERM
  return "$status"
}

_rh_kill_group() {
  kill -TERM -- "-$1" 2>/dev/null || true
  sleep 1
  kill -KILL -- "-$1" 2>/dev/null || true
}

# rip-cage-1as6.17: per-file scratch-leak report. Every test file writes its scratch under
# ${TMPDIR:-/tmp}; snapshot that root's top-level entries before a file and diff after, so a file
# that leaves entries behind is named in the run that introduces the leak (reporting only; it never
# fails a file). Sequential driver, so the diff is attributable to the one file between the calls.
# A non-empty diff is re-taken once after 2s: tests/_cage-conf-lib.sh removes its registry file up to
# ~1s after the test shell exits, which is not a leak.
RH_LEAKERS=()
# Allowlist: msb 0.7.8 leaves one .tmpXXXXXX runtime root per VM start,
# including after a successful remove. These are upstream-owned mount roots,
# not test scratch; deleting them here could tear down another live VM.
# Require BOTH the six-character name and the runtime's directory layout.
# Everything else remains visible (including an empty .tmpXXXXXX test dir).
# rip-cage-n7kw.12.10: list with a glob, not find. The scratch root is shared with other seats'
# gates; find exits 1 when an entry vanishes mid-walk, and under pipefail that aborted the whole
# gate through _rh_leak_snapshot's $(...). A glob just omits a vanished entry; an entry that
# persists is still listed, so a real leak is still reported.
_rh_leak_ls() {
  local root="${TMPDIR:-/tmp}" p
  root="${root%/}"
  (
    shopt -s nullglob dotglob
    for p in "$root"/*; do printf '%s\n' "$p"; done
  ) | while IFS= read -r p; do
    case "${p##*/}" in
      . | ..) continue ;;
      .tmp??????)
        if [[ -d "$p/newroot" && -d "$p/.msb" && -d "$p/proc" && -d "$p/sys" && -d "$p/dev" ]]; then
          continue
        fi
        ;;
    esac
    printf '%s\n' "$p"
  done | LC_ALL=C sort
}
_rh_leak_snapshot() { _RH_LEAK_BEFORE="$(_rh_leak_ls)"; }
_rh_leak_diff() { LC_ALL=C comm -13 <(printf '%s\n' "$_RH_LEAK_BEFORE") <(_rh_leak_ls) || true; }
_rh_leak_report() {
  local base="$1" new n=0
  new="$(_rh_leak_diff)"
  if [[ -n "$new" ]]; then sleep 2; new="$(_rh_leak_diff)"; fi
  [[ -n "$new" ]] && n="$(printf '%s\n' "$new" | wc -l | tr -d ' ')"
  if [[ "$n" -gt 0 ]]; then
    echo "LEAKED: ${base} left ${n} new entries in ${TMPDIR:-/tmp}"
    printf '  %s\n' "$new"
    RH_LEAKERS+=("${base}: ${n}")
  fi
}
# rip-cage-mtlh: the per-test image guard. Every host-tier test runs with a docker and an msb first
# on PATH that refuse a write to rip-cage:latest (tests/_image-write-guard.sh holds the rules), and a
# test that tried is a FAIL (ledger reason "image-write") even if it swallowed the refusal. This
# prevents what _rh_check_image_tag_moved only detects at run end; that check stays as the second
# line. NEEDS_CONTAINER files are not wrapped: they are opt-in, and the rc up they drive may resync
# msb's cache for the image the operator chose. A binary this host lacks gets no stand-in, so
# `command -v` still answers no for it.
RH_IMAGE_GUARD_DIR=""
_rh_image_guard_install() {
  local tool real
  RH_IMAGE_GUARD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rh-image-guard.XXXXXX")"
  mkdir "$RH_IMAGE_GUARD_DIR/bin"
  for tool in docker msb; do
    real="$(type -P "$tool")" || continue
    printf '#!/bin/bash\nexec /bin/bash %q %q %q %q "$@"\n' \
      "${SCRIPT_DIR}/_image-write-guard.sh" "$tool" "$real" "$RH_IMAGE_GUARD_DIR/violations" \
      >> "$RH_IMAGE_GUARD_DIR/bin/$tool"
    chmod +x "$RH_IMAGE_GUARD_DIR/bin/$tool"
  done
}
# Returns 0, after naming the refused calls in the test's own output, when BASE tripped the guard.
_rh_image_guard_tripped() {
  local base="$1" out_file="$2" log="${RH_IMAGE_GUARD_DIR:-}/violations"
  [[ -n "${RH_IMAGE_GUARD_DIR:-}" && -s "$log" ]] || return 1
  { echo "FAIL (image guard): ${base} tried to write the production image rip-cage:latest:"
    sed 's/^/  /' "$log"; } | tee -a "$out_file"
  rm -f "$log"
}
# Run a test file, respecting --host-only mode, --batch/--only selection,
# --dry-run, and --ledger recording.
run_test() {
  local test_file="$1"
  local base
  base="$(basename "$test_file")"
  _RH_CALL_INDEX=$((_RH_CALL_INDEX + 1))

  if [[ "$_RH_MODE" == "enumerate" ]]; then
    _RH_FULL_ENUM+=("$base")
    return 0
  fi

  _rh_is_selected "$base" "$_RH_CALL_INDEX" || return 0

  if [[ "$_RH_MODE" == "list" ]]; then
    echo "$base"
    return 0
  fi

  if [[ "$RH_DRY_RUN" == "true" ]]; then
    echo "SKIP (dry-run): $base"
    SKIP_COUNT=$((SKIP_COUNT + 1))
    SKIPPED_TESTS+=("$base")
    _rh_ledger_row "$base" "SKIP" "dry-run" 0
    return 0
  fi

  if [[ "$HOST_ONLY_MODE" == "true" ]] && _is_needs_container "$test_file"; then
    echo "SKIP (needs container): $base"
    SKIP_COUNT=$((SKIP_COUNT + 1))
    SKIPPED_TESTS+=("$base")
    _rh_ledger_row "$base" "SKIP" "needs-container" 0
    return 0
  fi

  local t0 t1 rc out_file fail_reason=""
  t0=$(date +%s)
  out_file="$(mktemp "${TMPDIR:-/tmp}/rh-test-out.XXXXXX")"
  _rh_leak_snapshot
  rc=0
  # `|| rc=$?` (not `if !`) keeps set -e from aborting the suite while still
  # capturing the pipefail-adjusted exit status of the test body itself --
  # tee always succeeds, so pipefail (from `set -euo pipefail` at file top)
  # surfaces bash's exit code here, not tee's.
  # RC_IMAGE forwarding (rip-cage-1r5u): only a NEEDS_CONTAINER file inherits
  # the operator's RC_IMAGE. See the rule above NEEDS_CONTAINER.
  if _is_needs_container "$test_file"; then
    _rh_run_bounded "$out_file" bash "$test_file" || rc=$?
  else
    _rh_run_bounded "$out_file" env -u RC_IMAGE PATH="${RH_IMAGE_GUARD_DIR:+$RH_IMAGE_GUARD_DIR/bin:}$PATH" bash "$test_file" || rc=$?
  fi
  t1=$(date +%s)
  _rh_leak_report "$base"
  if [[ "$rc" -eq 124 ]]; then fail_reason=timeout; fi
  if _rh_image_guard_tripped "$base" "$out_file"; then
    fail_reason=image-write
    if [[ "$rc" -eq 0 ]]; then rc=1; fi
  fi

  if [[ "$rc" -ne 0 ]]; then
    [[ "$rc" -eq 124 ]] && echo "FAIL (timeout, bound ${RH_FILE_TIMEOUT}s): $base"
    FAILED_TESTS+=("$base"); FAILED_TAILS+=("$(tail -n 20 "$out_file" 2>/dev/null || true)")
    _rh_ledger_row "$base" "FAIL" "$fail_reason" "$((t1 - t0))"
  elif grep -q '^SKIP[[:space:]:(]' "$out_file" 2>/dev/null && ! grep -q '^PASS' "$out_file" 2>/dev/null; then
    # rip-cage-pow0: exit 0 + a "SKIP" stdout sentinel at column 0 -- either
    # the repo's original "SKIP:" convention (test-msb-boot-smoke.sh comment
    # above) or one of the other in-repo spellings ("SKIP (NEEDS_CONTAINER /
    # RC_E2E): ...", "SKIP (reserved-scratch): ...", "SKIP C6: ...", etc --
    # rip-cage-pow0 round 2's blast-radius measurement found 21 files using a
    # non-colon spelling that the original '^SKIP:' match missed) -- plus
    # zero "PASS"-prefixed lines means the test body declared "precondition
    # absent, nothing checked" -- not "I ran and proved my guarantee". Ledger
    # SKIP, never PASS. The character class after SKIP (space, colon, open
    # paren) is deliberately narrow: it must NOT match "SKIPPED", "SKIPS", or
    # "SKIP_"-prefixed identifiers, which are prose/var-name usages, not a
    # skip sentinel.
    local _expect_no_skip=false
    if [[ -n "${RH_EXPECT_NO_SKIP_FILTER:-}" ]]; then
      local -a _epat
      IFS=',' read -ra _epat <<< "${RH_EXPECT_NO_SKIP_FILTER:-}"
      local _ep
      for _ep in "${_epat[@]}"; do
        # shellcheck disable=SC2254 # intentional glob match, mirrors _rh_matches_only
        case "$base" in
          $_ep) _expect_no_skip=true; break ;;
        esac
      done
    fi
    if $_expect_no_skip; then
      # A probe declared EXPECTED-TO-RUN in this configuration self-skipped
      # instead -- that is itself a regression (rip-cage-pow0's "the part
      # that actually protects coverage"), not a legitimate SKIP.
      echo "FAIL (expected to run, but self-skipped): $base"
      FAILED_TESTS+=("$base"); FAILED_TAILS+=("$(tail -n 20 "$out_file" 2>/dev/null || true)")
      _rh_ledger_row "$base" "FAIL" "expected-no-skip" "$((t1 - t0))"
    else
      SKIP_COUNT=$((SKIP_COUNT + 1))
      SKIPPED_TESTS+=("$base")
      _rh_ledger_row "$base" "SKIP" "self-skip" "$((t1 - t0))"
    fi
  else
    PASS_COUNT=$((PASS_COUNT + 1))
    _rh_ledger_row "$base" "PASS" "" "$((t1 - t0))"
    local _psk
    _psk="$(grep -c '^SKIP[[:space:]:(]' "$out_file" 2>/dev/null || true)"
    if [[ "${_psk:-0}" -gt 0 ]]; then PARTIAL_SKIP_TESTS+=("${base} (${_psk} SKIP line(s))"); fi
  fi
  rm -f "$out_file"
}

run_pytest() {
  # Usage: run_pytest <test_file_for_skip_check> <uv run args...>
  # The test_file arg is used only for --host-only classification; the remaining
  # args are passed verbatim to uv run.
  local test_file="$1"
  shift
  local base
  base="$(basename "$test_file")"
  _RH_CALL_INDEX=$((_RH_CALL_INDEX + 1))

  if [[ "$_RH_MODE" == "enumerate" ]]; then
    _RH_FULL_ENUM+=("$base")
    return 0
  fi

  _rh_is_selected "$base" "$_RH_CALL_INDEX" || return 0

  if [[ "$_RH_MODE" == "list" ]]; then
    echo "$base"
    return 0
  fi

  if [[ "$RH_DRY_RUN" == "true" ]]; then
    echo "SKIP (dry-run): $base"
    SKIP_COUNT=$((SKIP_COUNT + 1))
    SKIPPED_TESTS+=("$base")
    _rh_ledger_row "$base" "SKIP" "dry-run" 0
    return 0
  fi

  if [[ "$HOST_ONLY_MODE" == "true" ]] && _is_needs_container "$test_file"; then
    echo "SKIP (needs container): $base"
    SKIP_COUNT=$((SKIP_COUNT + 1))
    SKIPPED_TESTS+=("$base")
    _rh_ledger_row "$base" "SKIP" "needs-container" 0
    return 0
  fi

  local t0 t1 rc out_file fail_reason=""
  t0=$(date +%s)
  out_file="$(mktemp "${TMPDIR:-/tmp}/rh-test-out.XXXXXX")"
  _rh_leak_snapshot
  rc=0
  # Same RC_IMAGE forwarding rule as run_test (rip-cage-1r5u).
  if _is_needs_container "$test_file"; then
    _rh_run_bounded "$out_file" uv run "$@" || rc=$?
  else
    _rh_run_bounded "$out_file" env -u RC_IMAGE PATH="${RH_IMAGE_GUARD_DIR:+$RH_IMAGE_GUARD_DIR/bin:}$PATH" uv run "$@" || rc=$?
  fi
  t1=$(date +%s)
  _rh_leak_report "$base"
  if [[ "$rc" -eq 124 ]]; then fail_reason=timeout; fi
  if _rh_image_guard_tripped "$base" "$out_file"; then
    fail_reason=image-write
    if [[ "$rc" -eq 0 ]]; then rc=1; fi
  fi

  if [[ "$rc" -ne 0 ]]; then
    [[ "$rc" -eq 124 ]] && echo "FAIL (timeout, bound ${RH_FILE_TIMEOUT}s): $base"
    FAILED_TESTS+=("$base"); FAILED_TAILS+=("$(tail -n 20 "$out_file" 2>/dev/null || true)")
    _rh_ledger_row "$base" "FAIL" "$fail_reason" "$((t1 - t0))"
  elif grep -q '^SKIP[[:space:]:(]' "$out_file" 2>/dev/null && ! grep -q '^PASS' "$out_file" 2>/dev/null; then
    # rip-cage-pow0: same body-decided-SKIP classification as run_test above
    # (see that block's comment for the widened-spelling rationale).
    local _expect_no_skip=false
    if [[ -n "${RH_EXPECT_NO_SKIP_FILTER:-}" ]]; then
      local -a _epat
      IFS=',' read -ra _epat <<< "${RH_EXPECT_NO_SKIP_FILTER:-}"
      local _ep
      for _ep in "${_epat[@]}"; do
        # shellcheck disable=SC2254 # intentional glob match, mirrors _rh_matches_only
        case "$base" in
          $_ep) _expect_no_skip=true; break ;;
        esac
      done
    fi
    if $_expect_no_skip; then
      echo "FAIL (expected to run, but self-skipped): $base"
      FAILED_TESTS+=("$base"); FAILED_TAILS+=("$(tail -n 20 "$out_file" 2>/dev/null || true)")
      _rh_ledger_row "$base" "FAIL" "expected-no-skip" "$((t1 - t0))"
    else
      SKIP_COUNT=$((SKIP_COUNT + 1))
      SKIPPED_TESTS+=("$base")
      _rh_ledger_row "$base" "SKIP" "self-skip" "$((t1 - t0))"
    fi
  else
    PASS_COUNT=$((PASS_COUNT + 1))
    _rh_ledger_row "$base" "PASS" "" "$((t1 - t0))"
  fi
  rm -f "$out_file"
}

# rip-cage-7atw.13: --list / --ledger-summary are enumerate-only modes --
# they never execute a test body, so they run before (and independent of)
# the config-sandbox/scratch-cage setup below. Both need the driver's own
# full ordered enumeration, which only exists once _run_all_tests has been
# defined -- hence _run_all_tests lives here, ahead of the sandbox setup.
_run_all_tests() {
  run_test "${SCRIPT_DIR}/test-rc-source-isolation.sh" # rip-cage-k2d5: rc source isolation — set -e must not leak when sourcing rc
  run_test "${SCRIPT_DIR}/test-rc-decomposition-structure.sh" # rip-cage-gto1: post-split structural invariants (strict-mode-per-module, fn-count, reachability, up<->reload coupling, top-level globals, lib/-boundary, cwd/libexec sourcing)
  run_test "${SCRIPT_DIR}/test-rc-commands.sh"
  run_test "${SCRIPT_DIR}/test-worktree-support.sh"
  run_test "${SCRIPT_DIR}/test-security-hardening.sh"
  run_test "${SCRIPT_DIR}/test-json-output.sh"
  run_test "${SCRIPT_DIR}/test-prerequisites.sh"
  run_test "${SCRIPT_DIR}/test-docker-daemon-hang.sh"
  run_test "${SCRIPT_DIR}/test-pull-first.sh"
  run_test "${SCRIPT_DIR}/test-dockerfile-sudoers.sh"
  run_test "${SCRIPT_DIR}/test-dockerfile-copy-modes.sh"   # rip-cage-z59s + zqjz.2.1: every context COPY in cage/Dockerfile carries --chmod (umask-independent modes, none group/world-writable); line 1 pins the BuildKit frontend by version+digest; static, host-only
  run_test "${SCRIPT_DIR}/test-bd-wrapper.sh"
  run_test "${SCRIPT_DIR}/test-code-review-fixes.sh"
  run_test "${SCRIPT_DIR}/test-dg6.2.sh"
  run_test "${SCRIPT_DIR}/test-protected-paths-ro-mount.sh"   # rip-cage-849o: a protected FILE inside a read-only mount becomes an in-guest cover target (msb cannot bind a file cover there), applied as root before init, fail closed; dir covers and rw covers unchanged; sources protected_paths.sh + rc with fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-guest-file-covers.sh"   # rip-cage-849o: the in-guest cover script, stub mount: covers + record, fails closed naming the file on a failed, ineffective or absent cover; G6 runs the floor probe on that record (rip-cage-mq11, needs unshare -rm); host-only
  run_test "${SCRIPT_DIR}/test-guest-cage-env.sh"   # rip-cage-73qm: cage-env written 0444 as guest root before init with the sandbox CAGE_HOST_ADDR, injection-shaped values refused, rc wiring order fail-closed; host-only
  run_test "${SCRIPT_DIR}/test-own-dir.sh"   # rip-cage-sk79.3: own-dir hands owned_dirs[] folders to their users as guest root before init — refusal and no-follow core, rc-boot-merge owned_dirs[], call order covers -> cage-env -> probe -> own-dir -> init, PATH-proof argv; host-only
  run_test "${SCRIPT_DIR}/test-declared-user-schema.sh"   # rip-cage-sk79.5.4: boot descriptor user key on daemons/multiplexers — rc-boot-merge refuses tools[].user, init skips user entries, shared daemon-lib.sh baked and guard-pinned; host-only
  run_test "${SCRIPT_DIR}/test-agent-env.sh"   # rip-cage-sk79.5.6: rc up writes the sandbox environment to /etc/rip-cage/agent-env as guest root before the probe — byte-identical round trip, nothing expands, order and PATH-proof argv, agent zshrc sources it; host-only
  run_test "${SCRIPT_DIR}/test-launch-declared.sh"   # rip-cage-sk79.5.7: rc up starts declared-user entries after init as guest root dropping via setpriv — refusals, start nothing on a bad declaration, exact drop argv, order after init, run-declared baked and guard-pinned; host-only
  run_test "${SCRIPT_DIR}/test-attach-declared.sh"   # rip-cage-sk79.5.8: rc up attaches to a declared-user multiplexer as that user — root PATH-proof descriptor read, exact env -i attach argv, D2 refusals host-side, plain multiplexers unchanged; host-only (needs util-linux script for a pty)
  run_test "${SCRIPT_DIR}/test-protected-paths-trailing-slash.sh"   # rip-cage-rsh9.3: proj, proj/ and proj// mount sources emit identical protected-path covers, and a cover-target strip failure refuses instead of skipping; sources protected_paths.sh, host-only
  run_test "${SCRIPT_DIR}/test-protected-paths-matcher-holes.sh"   # rip-cage-rsh9.7: glob and path-suffix list entries in both legs, narrowed .env variants (templates uncovered), depth-cap warning, lnk -> ~/.ssh refused, H4 pins case-insensitive matching; host-only
  run_test "${SCRIPT_DIR}/test-protected-paths-error-paths.sh"   # rip-cage-1as6.29/.30: each fail-closed refusal path of protected_paths.sh (deps, unresolvable list, dangling authority row, config in its own mount, symlink walk, copy/patch_files srcs, uncreatable cache dirs) refuses with its error text; mutate.py-pinned; host-only
  run_test "${SCRIPT_DIR}/test-protected-paths-predicates.sh"   # rip-cage-1as6.39: the protected_paths.sh helpers no other suite drives directly (resolve/load refusals, path-suffix file: match, reader parse/jq/mktemp failures, secrets-dir and authority-dir predicates, beads redirect, list inside a mount, enforce notice/skip/tmpfs-only/breadcrumb, conf_targets canon); mutate.py-pinned; host-only
  run_test "${SCRIPT_DIR}/test-floor-probe-source.sh"   # rip-cage-1as6.31: runs the REPO copy of cage/floor/floor-probe.sh under bwrap against a stubbed root (fake /etc, /usr/local, /run; id/getent/sudo/stat stubs), every check through pass and fail branches; mutate.py-pinned; self-skips without bwrap/userns
  run_test "${SCRIPT_DIR}/test-up-protected-hardlinks.sh"   # rip-cage-sk79.17: rc up's first guest exec sets fs.protected_hardlinks=1 as root, PATH-proof; its failure stops the boot before any other step; host-only, msb stubbed
  run_test "${SCRIPT_DIR}/test-floor-setuid-promise.sh"   # rip-cage-sk79.4: the probe's setuid-promise function (NoNewPrivs 0, / not nosuid, /proc no hidepid) driven on fixture status and mounts text, each refusal naming its property; host-only, no bwrap
  run_test "${SCRIPT_DIR}/test-claude-json-floor.sh"   # rip-cage-p4ss.8: the host ~/.claude.json floor row -- shipped protected-paths entry, direct mount refused, in-tree file covered, missing-entry notice for operator copies, template carries no mount
  run_test "${SCRIPT_DIR}/test-conf-host-src-floor.sh"  # rip-cage-gt9j: the protected-paths floor reaches every msb --conf key that reads a host path (patches copy srcs, patch_files, mounts[].disk, host-path image), refused before any msb call
  run_test "${SCRIPT_DIR}/test-protected-paths-colon-mount.sh"   # rip-cage-3nzx: a mount line with ':' inside a host or guest path (or a non-absolute guest, or an unknown option) is refused by name before any msb call, in every reader caller and as MOUNT_PATH_AMBIGUOUS from rc up --dry-run; ro,uid=,gid= options read as ro; sources protected_paths.sh plus fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-git-parent-pins.sh"   # rip-cage-p4ss.17: rc up --dry-run pins the folders above a repo with its own line, a submodule or a .beads, within the device ceiling, none above a hidden repo or at or under a read-only mount, a tmpfs or another line; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-config-locks.sh"   # rip-cage-p4ss.3: rc up --dry-run mounts the project config host programs run (.claude/settings.json, .mcp.json, .pi, ...) ro at the root of every rw mount, warns about absent and symlinked ones; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-git-config-cover.sh"   # rip-cage-rsh9.2: rc up --dry-run pins .git and covers .git/{config,info,hooks} ro for every repo in a rw config mount (second repo, nested, submodule), none under an ro mount; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-beads-exec-cover.sh"   # rip-cage-p4ss.14: rc up --dry-run pins every .beads in a rw mount and covers hooks, redirect, .env, config.yaml and config.local.yaml ro, present or absent; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-mount-quota.sh"   # rip-cage-p4ss.6: the template bounds the project mount, and rc passes that quota= and the line's nosuid, noexec and nodev on to its own rw mounts; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-hidden-repo-converge.sh"   # rip-cage-rsh9.17.3.3: a stopped cage is recreated when the hidden-repo set changed (label differs, or missing with a non-empty set; --no-reload refuses), a create stamps rc.hidden-repos-sha and prints one line per hidden repo, attach/resume reports the created-with guest paths, hidden_repos is in every dry-run JSON object; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-device-ceiling.sh"   # rip-cage-rsh9.17.3.2: rc up counts a cage's devices (config-file shares + the final msb create argv's -v/--mount-file/--vsock) on create and converge and refuses past the Linux x86_64 ceiling, in real, --dry-run and --output json; attach/resume never count; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-image-provenance.sh"   # rip-cage-i66t: msb >= 0.8.2 refuses a NEW cage from an image an older msb loaded ("Not authorized"); rc names the one-time reload (docker save | msb load, or rc build), code IMAGE_RELOAD_NEEDED; fake msb, host-only
  run_test "${SCRIPT_DIR}/test-worktree-gitdir-validity.sh"   # rip-cage-qyer: a workspace .git file's gitdir mounts its main .git rw only if it is a real git dir, not protected, and links back to this workspace; else warn-and-skip; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-beads-redirect-validity.sh"   # rip-cage-p4ss.1: a workspace .beads/redirect mounts rw only if it resolves to a .beads dir with metadata.json, outside every $HOME dotdir, with no control chars in its realpath; else rc up refuses; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-rc-generated-mount-covers.sh"   # rip-cage-3w07/csol: the rw mounts rc generates itself (.beads redirect target, worktree .git-main) get leg (b) auto-cover; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-composition-inputs-outside-mounts.sh"   # rip-cage-rsh9.8: ADR-031 D5(a) location rule by full realpath: a symlinked config, the resolved protected-paths list (dir or file) inside a mount is refused; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-dry-run-pure.sh"   # rip-cage-47gy: rc up --dry-run never saves/loads/creates even when docker and msb disagree; positive control + scratch-copy red check; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-dry-run-json-refusal.sh"   # rip-cage-34nz: a mount-preparation refusal under --output json up --dry-run prints one JSON error object (MOUNT_PREPARATION_REFUSED) and exits 1; a clean plan and human mode are unchanged; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-no-docker.sh"   # rip-cage-sygz.4: rc up boots an msb-cached image with docker absent from PATH or its daemon down; docker demanded only when msb lacks the image (negative controls); fake msb, host-only
  run_test "${SCRIPT_DIR}/test-up-resource-flags.sh"   # rip-cage-g3ey: config cpus:/memory: reach msb; rc passes --cpus/--memory only when given, create + converge paths; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-unknown-flag.sh"   # rip-cage-btgb: rc up refuses an unknown or retired flag by name (exit 2, JSON UNKNOWN_FLAG) instead of storing it as the path; every documented rc up flag still parses; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-provider-env-not-forwarded.sh"   # rip-cage-rsh9.4: a host-exported provider key never reaches the msb create argv; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-msb-crashed-state.sh"   # rip-cage-4ev0: msb Crashed reads as stopped (exited), so rc up resumes it and --replace --dry-run plans the recreate, no CONTAINER_STATE_UNSUPPORTED; an unseen status (Paused) is still refused; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-up-resume-conf-secrets.sh"   # rip-cage-l18a: plain-resume of a stopped cage exports the conf secrets: (CCTOK) from the host secrets file before msb start; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-claude-home-mounts.sh"   # rip-cage-mxr8: config owns ~/.claude/projects+sessions (and, since rip-cage-1spv, the skills row); template dry-run names each guest path once; fake docker+msb shims, host-only
  run_test "${SCRIPT_DIR}/test-init-mountpoint-escapes.sh"   # rip-cage-p4ss.7: init mountpoint test decodes /proc/mounts octal escapes
  run_test "${SCRIPT_DIR}/test-net-strict-default.sh"   # rip-cage-q146: template sets network.strict: false (msb 0.7.3 flipped the default); rc up warns naming the line when a config lacks it; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-template-secret-header-scope.sh"   # rip-cage-2a7t: every template secrets entry (live and commented) scopes substitution to its auth header via header_fields; unscoped, msb swaps the token into every header and an echoing host hands it back (sd-0h17); host-only
  run_test "${SCRIPT_DIR}/test-msb-exec-stdin.sh"   # rip-cage-q146: non-interactive msb exec closes stdin (msb 0.7.3 waits for stdin EOF on a pipe/socket, which hung rc doctor under an agent shell); fake msb, host-only
  run_test "${SCRIPT_DIR}/test-sha256-fallback.sh"   # rip-cage-vw7c: rc hashes through one helper that uses shasum, else sha256sum, else names both in an error (Arch keeps shasum off the default PATH); symlink-farm PATHs, host-only
  run_test "${SCRIPT_DIR}/test-msb-version-floor.sh"  # rip-cage-mssj: rc up refuses an msb below the 0.8.5 floor (raised by rip-cage-i66t, then rip-cage-t4d9 for #2121: non-HTTP bytes forwarded and secret-substituted inside intercepted TLS, upstream #2186, fixed in 0.8.4; before that 0.7.8 for header_fields, #1639) and rc doctor --host reports installed vs floor; fake msb, host-only
  run_test "${SCRIPT_DIR}/test-msb-backend-local.sh"  # rip-cage-iq8m: rc up refuses, fail closed, unless msb's active backend (msb context .kind) is local; rc doctor --host reports it; fake msb, host-only
  run_test "${SCRIPT_DIR}/test-no-verbatim-placeholder.sh"   # rip-cage-ureo: no msb secret placeholder spelled verbatim in docs/reference, README.md, share/, .claude/skills (msb drops a body carrying it, upstream #1354); host-only static grep
  run_test "${SCRIPT_DIR}/test-auth-secret.sh"   # rip-cage-ely4.7.17: msb --secret CCTOK non-possession bridge — rc auth's no-prompt check + rc up's pre-msb-call refusal, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-auth-secret-live.sh"   # rip-cage-ely4.7.17: container-tier half — template cage holds only the $MSB_CCTOK placeholder, no credentials file, claude -p green (NEEDS_CONTAINER; SKIPs without the host CCTOK file)
  run_test "${SCRIPT_DIR}/test-claude-headless-live.sh"   # rip-cage-2dyy, rip-cage-k56d: msb >= 0.7.8 runs an exec at once even with stdin open (H1 guards that); claude -p with stdin closed returns non-empty within RC_HEADLESS_BOUND (NEEDS_CONTAINER; SKIPs without RC_HEADLESS_CAGE)
  run_test "${SCRIPT_DIR}/test-claude-unattended-start-live.sh"   # rip-cage-jimf: base-image claude clears the bypass accept dialog on create and on resume of a template cage (probed in a config dir the test pre-answers for trust and nudge), host ~/.claude.json still ro; rip-cage-ps30: past the session wrapper (an image's own tools[claude].launch) claude reaches its prompt after a stop and start, and a trusted repo below /workspace stays trusted (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-claude-recipe-dialogs-live.sh"   # rip-cage-n7kw.5: the claude RECIPE alone answers the auto-mode nudge and the /workspace trust dialog, on a fresh session dir and on a pre-change one; needs RC_TEST_CONTAINER pinned to a running cage whose image composes examples/claude (SKIPs unset)
  run_test "${SCRIPT_DIR}/test-init-mount-guard-live.sh"   # rip-cage-f08b: init never deletes a host dir inside a cage-config mount — whole ~/.claude rw keeps its skills sentinel, template still gets the symlink (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-claude-preferences.sh"   # rip-cage-vgtv.5: the Claude preferences file — init filter vs golden fixtures (full, hostile, absent, allowlist absent/empty), floor-probe guard on the allowlist, the cage-config skill step on a fixture HOME; host-only
  run_test "${SCRIPT_DIR}/test-default-stage-recipe-drift.sh"   # rip-cage-n7kw.11.2: cage/Dockerfile's floor stage installs no agent or recipe-only tool and its default stage carries the dev-tools, claude and pi snippets byte for byte between BEGIN/END recipe markers; self-checks go red on a drifted copy; host-only, <1s
  run_test "${SCRIPT_DIR}/test-release-archive.sh"   # rip-cage-jnxo.7: the release tarball (git archive, .gitattributes) ships no test suite or history, still holds every file cage/Dockerfile copies, and rc runs from it; no formula copy in this repo; host-only
  run_test "${SCRIPT_DIR}/test-release-guard.sh"   # rip-cage-jnxo.6: release-guard.sh refuses a published version, a commit off main and an unclear registry answer, and :latest / :floor only move forward; release.yml runs it before building and before tagging; fake curl + docker, host-only
  run_test "${SCRIPT_DIR}/test-release-yml-floor-tags.sh"   # rip-cage-n7kw.11.3: release.yml builds, floor-probes and tags the default (:VERSION, :latest) and floor (:VERSION-floor, :floor) images, each digest probed before the merge tags it; R-cases go red on a broken copy; host-only, static, <1s
  run_test "${SCRIPT_DIR}/test-claude-hook-moved.sh"   # rip-cage-n7kw.12.3: the claude wiring lives in examples/claude/init.d/10-claude (exit-100 prologue, 0555 install by snippet and base Dockerfile), init no longer carries it, ADR-027 D3 lists CAGE_HOST_ADDR; host-only structure check (the live proof is the built-image boot)
  run_test "${SCRIPT_DIR}/test-pi-hook-moved.sh"   # rip-cage-n7kw.12.5: the pi wiring lives in examples/pi/init.d/20-pi (exit-100 prologue, 0555 install by snippet and base Dockerfile), init names no pi, the pi boot fragment carries no init, and the hook's substrate link loop, run on fixture dirs; host-only (the live proof is the built-image boot)
  run_test "${SCRIPT_DIR}/test-run-with-timeout-lib.sh"   # rip-cage-1u2c: 60 instant run_with_timeout calls leave no watchdog sleep behind; host-only
  run_test "${SCRIPT_DIR}/test-codex-hook-moved.sh"  # rip-cage-n7kw.12.7: the codex placeholder copy lives in examples/codex/init.d/50-codex (exit-100 prologue, installed by the codex snippet only), rc-boot-merge refuses tools[].init, init warns on a stray one; host-only (the live proof is the codex-composed boot)
  run_test "${SCRIPT_DIR}/test-agent-recipes-self-contained.sh"  # rip-cage-n7kw.11.1: the claude and pi snippets install, set env, wrap via the floor helper rc-wrap-tool and merge their fragment; host-only static S-cases, B-cases build floor-minus-agents + each snippet under scratch tags (self-skip under --host-only or without docker)
  run_test "${SCRIPT_DIR}/test-dcg-hook-moved.sh"  # rip-cage-n7kw.12.6: the dcg/pi guard verify lives in examples/dcg/init.d/80-dcg-guard (exit-100 prologue, installed by the dcg snippet only), init names no dcg or pi; host-only structure check (the live proof is the composed-image boot)
  run_test "${SCRIPT_DIR}/test-init-names-no-agent.sh"  # rip-cage-n7kw.12.8: ratchet -- init-rip-cage.sh names no agent (parent n7kw.12 acceptance 1 grep); host-only
  run_test "${SCRIPT_DIR}/test-floor-names-no-agent.sh"  # rip-cage-n7kw.16.5: rc, cli/, cage/floor, the floor substrate parts, boot.json and the floor stages name no agent outside the per-line tests/floor-agent-name-allowlist; S1 self-check plants a claude line in cli/up.sh; host-only, <1s
  run_test "${SCRIPT_DIR}/test-base-image-tool-allowlist.sh"  # rip-cage-0xm8.3: every tool cage/Dockerfile installs and the floor scripts run is on the reviewed tests/base-image-tool-allowlist; S-cases plant unlisted tools; host-only, <3s
  run_test "${SCRIPT_DIR}/test-no-pipe-into-quiet-grep.sh"  # rip-cage-b8kd.70: no test pipes echo/printf/cat of a variable into a quiet grep (false red under pipefail); S1/S2 self-checks plant bad and safe shapes; host-only
  run_test "${SCRIPT_DIR}/test-claude-preferences-live.sh"   # rip-cage-vgtv.5: container-tier half — four values read back, hooks/permissions equal the template, ro output-styles, root-owned allowlist, hostile file on resume (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-mise-cache-isolation-live.sh"   # rip-cage-p4ss.2: two template cages get two mise volumes; cage B never sees a file cage A planted in its mise dir; rc destroy reaps each (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-git-parent-pins-live.sh"   # rip-cage-p4ss.17: in a real cage, no folder above a repo with its own line, a submodule or a .beads can be moved away and built again, and uv installs from a cache in the project (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-config-locks-live.sh"   # rip-cage-p4ss.3: in a real cage, writes to the locked project config and renames of its folders fail, and a stopped cage whose locked file is gone is recreated (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-git-config-cover-live.sh"   # rip-cage-rsh9.2: in a real cage, core.fsmonitor writes fail in the workspace and a second mounted repo, .git cannot be renamed away, push -u and a bare push still land (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-beads-exec-cover-live.sh"   # rip-cage-p4ss.14: in a real cage no write under .beads makes the host bd run a script, and in-cage bd create/update/close work (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-mount-quota-live.sh"   # rip-cage-p4ss.6: in a real cage writes into the project, .git and .beads stop at quota= (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-provider-env-guest-absent.sh"   # rip-cage-565x: in a real cage, host-exported provider API keys never appear in the guest env or any process environ; the OPENROUTER secrets: placeholder does (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-pi-install.sh"
  run_test "${SCRIPT_DIR}/test-image-waste.sh"   # rip-cage-pawn: the built image carries no npm cache or second uv, each removed in its install layer, and claude/pi/uv/uvx answer (NEEDS_CONTAINER; RC_WASTE_IMAGE, default rip-cage:latest)
  run_test "${SCRIPT_DIR}/test-pi-auth-mount.sh"
  run_test "${SCRIPT_DIR}/test-pi-cage-context.sh"
  run_test "${SCRIPT_DIR}/test-pi-e2e.sh"
  run_test "${SCRIPT_DIR}/test-pi-sessions-survive-replace-live.sh"   # rip-cage-78m3 (NEEDS_CONTAINER)
  run_test "${SCRIPT_DIR}/test-workspace-trust.sh"       # rip-cage-hhh.5: workspace base-URL redirect validator
  # test-egress-rules-gen.sh / test_egress_proxy.py / test_dns_decide.py /
  # test-firewall-tcp22.sh retired: they tested the in-cage egress
  # router/DNS-resolver/firewall engine, deleted per ADR-029 D2
  # (engine-deletion sweep, rip-cage-3vj2 / S4).
  run_pytest "${SCRIPT_DIR}/test_skill_server.py" --with pytest python -m pytest "${SCRIPT_DIR}/test_skill_server.py" -v   # rip-cage-nu91: skill-server MCP shim unit tests
  run_test "${SCRIPT_DIR}/test-doctor-version-skew.sh"   # rip-cage-2cks: _doctor_bd_version_compare unit tests (host-only, no docker)
  run_test "${SCRIPT_DIR}/test-doctor-dead-mount.sh"     # rip-cage-uben: generic dead-handle detection over single-file bind mounts — stubbed docker, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-doctor-exec-source-deleted.sh"   # rip-cage-uod6 (charted from rip-cage-54q3; the rc exec half retired with the verb in rip-cage-ely4.10, so rc doctor carries the hint alone now): rc doctor names a deleted host workspace source with a Fix-hint instead of msb's misleading ENOENT-against-the-program-name text — fake msb PATH shim, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-daemon-restart-policy.sh"        # rip-cage-vpxk: boot-descriptor daemons[].restart — always respawns with a WARNING, never/default starts once, fake daemon via RC_INIT_LIB_ONLY-guarded sourcing, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-cage-host-bridge-probe.sh"       # rip-cage-woox: _rc_probe_host_bridge preset-honoring + msb-first probe order, stubbed getent via RC_INIT_LIB_ONLY-guarded sourcing, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-live-scratch-leak-report.sh"
  run_test "${SCRIPT_DIR}/test-run-host-leak-snapshot-churn.sh"  # rip-cage-n7kw.12.10: leak snapshot survives a concurrent gate deleting scratch entries
  run_test "${SCRIPT_DIR}/test-host-scratch-root.sh"            # rip-cage-6v34.6: the suite's own scratch root stays short enough for msb's 104-byte socket budget and symlink-free; host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-msb-home-not-pinned.sh"          # rip-cage-uljh: no test pins MSB_HOME to a .microsandbox home unconditionally -- each takes the caller's MSB_HOME first, so a side-by-side run never drives the host's real msb store; host-only static grep
  run_test "${SCRIPT_DIR}/test-rc-test-suite-continuation.sh" # rip-cage-83y6: rc test runs all five in-cage suites (floor-probe, test-safety-stack, test-skills, run-recipe-smokes, test-host-tool) even when an earlier one fails; rip-cage-1as6.13/.23: the JSON arm, a zero-check suite and a crashed host preflight each fail it — stubbed msb, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-rc-test-json-declared-crash.sh"   # rip-cage-r69f.6: a declared-user check that crashes without a FAIL line fails rc test in JSON mode too, and .checks names it; stubbed msb, host-only
  run_test "${SCRIPT_DIR}/test-rc-test-baked-staleness.sh" # rip-cage-1as6.11: rc test WARNs once per baked suite whose sha256 differs from the checkout's copy, exit status unchanged; an install without tests/ stays quiet — stubbed msb, host-only
  run_test "${SCRIPT_DIR}/test-dark-test-guard.sh" # rip-cage-1as6.10: every tests/test-*.sh is run by a runner, marked manual-only-probe with a reason, or pending on a bead; self-checks with a planted dark file — host-only, <2s
  run_test "${SCRIPT_DIR}/test-claude-home-dir-seed.sh" # rip-cage-xuy8 (wired by rip-cage-1as6.10; generic since rip-cage-n7kw.16.3): the state-source pre-create makes the claude rows' projects/ and sessions/ sources before the cage mounts them — pure function, host-only
  run_test "${SCRIPT_DIR}/test-cage-claude-projects-host-bound.sh" # rip-cage-aa4t / n7kw.16.3: _cage_state_host_bound against the claude declaration — stubbed msb + descriptor, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-state-seam.sh"   # rip-cage-n7kw.16.3: a made-up tool's state dir declared only in data (tools[].state) gets the pre-launch warning, the pre-create, the recreate-guard warning and the rc-boot-merge check; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-floor-descriptor-names-no-tool.sh"   # rip-cage-n7kw.11.6: the floor boot.json names no tool; the composed default descriptor (tests/_default-descriptor.sh) carries claude + pi; pi/codex fragments carry a state key; host-only
  run_test "${SCRIPT_DIR}/test-claude-hook-state-shapes.sh"   # rip-cage-n7kw.16.3: the claude hook derives the project key from RC_HOST_WORKSPACE and warns at boot on whole-~/.claude, whole-projects and wrong-key mounts; fixture mounts file, host-only
  run_test "${SCRIPT_DIR}/test-doctor-transcript-persistence.sh"   # rip-cage-aa4t / n7kw.16.3: rc doctor declared-state persistence probe — stubbed msb + descriptor, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-doctor-host-auth-scope.sh"          # rip-cage-ely4.7.17 fix round 3, finding 3: rc doctor's host_auth probe reads n/a for a cage whose config declares no CCTOK secret, never FAIL — stubbed msb, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-claude-recipe-bypass-preaccept.sh"  # rip-cage-k8vi / rip-cage-jimf: the examples/claude RECIPE's session wrapper (and its cage/substrate twin) seeds hasSeenAutoDefaultNudge into the writable per-session .claude.json, injects --dangerously-skip-permissions, and carries the floor's skipDangerousModePermissionPrompt via the settings.json symlink — real wrapper on host, REAL_CLAUDE sed-patched to a stub, no live cage
  run_test "${SCRIPT_DIR}/test-claude-dialog-answers-recipe-only.sh"  # rip-cage-n7kw.5: init and rc name neither startup-dialog key (grep cage/ cli/ empty), only examples/claude's wrapper and init hook name them, the wrapper answers both dialogs on fresh, no-multiplexer and pre-change session dirs, and the hook answers both in ~/.claude/.claude.json every boot (rip-cage-ps30) — real wrapper and hook block on host, stubbed REAL_CLAUDE, no live cage
  run_test "${SCRIPT_DIR}/test-claude-wrapper-seed-warning-once.sh"  # rip-cage-n7kw.11.2: the claude wrapper's no-seed warning fires once per cage boot (boot-id marker), not per launch, and never blocks claude -- real wrapper on host, REAL_CLAUDE stubbed, no live cage
  run_test "${SCRIPT_DIR}/test-claude-session-name.sh"  # rip-cage-n7kw.4: the claude wrapper picks its per-session dir from RC_SESSION_NAME alone — a stub third multiplexer's two sessions get two dirs, unset gives default, TMUX/HERDR_SESSION alone select nothing — real wrapper on host, REAL_CLAUDE stubbed, no live cage
  run_test "${SCRIPT_DIR}/test-multiplexer-session-name.sh"  # rip-cage-n7kw.4: each multiplexer recipe's own start path makes RC_SESSION_NAME visible — tmux hooks run against a private tmux server, herdr's installed zshenv snippet in zsh -c — host-only
  run_test "${SCRIPT_DIR}/test-cage-lookup-foreign.sh"  # rip-cage-n7kw.14: live suites never auto-pick a running sandbox (unset pin SKIPs naming the variable); a pin naming a non-rip-cage sandbox (rip-cage* image + rc.source.path) is refused exit 1 — stubbed msb, host-only, no exec
  run_test "${SCRIPT_DIR}/test-zshrc-history-volume.sh"  # rip-cage-r69f.16: the zshrc writes history to the rc-history volume when it is mounted and writable, else ~/.zsh_history — real zshrc in zsh -f on host, no live cage
  run_test "${SCRIPT_DIR}/test-zshrc-one-claude-config-dir.sh"  # rip-cage-r0jh: the base-image zshrc leaves CLAUDE_CONFIG_DIR at the image default under tmux, a named herdr session, or none (one seeded config dir); git author still derives from the handle — real zshrc sourced in zsh -f on host, no live cage
  run_test "${SCRIPT_DIR}/test-denial-visibility.sh"     # rip-cage-jlu4: denial-visibility disambiguation (DNS-denial vs secret-violation) — stubbed msb, host-only, no live cage needed
  run_test "${SCRIPT_DIR}/test-doctor-runnability.sh"    # rip-cage-2cks: rc doctor cwd-floor + workspace-resolution live-cage checks (NEEDS_CONTAINER; guards rip-cage-0rng + rip-cage-aq70; schema-error sub-case additionally gated behind RC_DOCTOR_STALE_BD_IMAGE, self-skips visibly otherwise)
  run_test "${SCRIPT_DIR}/test-floor-probe.sh"          # rip-cage-ely4.12 / rip-cage-ely4.15: the fail-closed floor probe's contract against real images — the stock base boots and rc test reports every floor line; a USER-root extension and a chmod-o+w-guard extension each refuse the boot naming the property (NEEDS_CONTAINER, self-skips without docker+msb or on a base image predating the probe)
  run_test "${SCRIPT_DIR}/test-as-agent-live.sh"        # rip-cage-sk79.4: the setuid pane helper under msb: root, a test user and agent each end as agent (ids, groups, the eight variables, the caller's cwd or home, no fd above 2, same pid) despite hostile argv, environment and fds; under NoNewPrivs it exits without a shell (NEEDS_CONTAINER, self-skips without docker+msb or a base without the helper)
  run_test "${SCRIPT_DIR}/test-declared-user-live.sh"   # rip-cage-sk79.5: declared-user entries live — run as the user with 0 capabilities, pidfile in its run dir, restart after kill, relaunch after stop/start, owned folder refused to agent, attach as the user, rc test declared-live green, no plant ran as root or the user (NEEDS_CONTAINER, self-skips without docker+msb or a base without run-declared)
  run_test "${SCRIPT_DIR}/test-init-hooks.sh"      # rip-cage-n7kw.3: the init hook folder's contract in LIVE cages (NEEDS_CONTAINER, self-skips without docker+msb)
  run_test "${SCRIPT_DIR}/test-dcg-hook-live.sh"   # rip-cage-n7kw.12.6: the dcg init hook in LIVE cages (NEEDS_CONTAINER, self-skips without docker+msb)
  run_test "${SCRIPT_DIR}/test-codex-hook-live.sh"  # rip-cage-n7kw.12.7: the codex init hook in a LIVE codex-composed cage (NEEDS_CONTAINER, self-skips without docker+msb)
  run_test "${SCRIPT_DIR}/test-boot-descriptor.sh"      # rip-cage-ely4.11: the boot descriptor's contract in a LIVE cage — a declared daemon starts + health-checks + is a true no-op on re-init; a missing required field fails the boot naming it (NEEDS_CONTAINER, self-skips without docker+msb)
  run_test "${SCRIPT_DIR}/test-tool-launch-wrapper-env.sh" # rip-cage-5ndd (hermetic: wrapper ignores RC_BOOT_DESCRIPTOR, PATH-proof)
  run_test "${SCRIPT_DIR}/test-up-create-flags.sh"   # rip-cage-x2p1.3: the msb create flags rc's own producers emit, incl. symlink-free mount sources, hermetic
  run_test "${SCRIPT_DIR}/test-herdr-scripted-attach.sh"   # rip-cage-b8kd.15.1: herdr scripted attach, hermetic
  run_test "${SCRIPT_DIR}/test-protected-paths-ro-mount-live.sh" # rip-cage-849o: container-tier half — real rc up boots an ro mount holding a protected file, which reads empty in-guest; a forced cover failure stops the cage before init (NEEDS_CONTAINER, self-skips without docker+msb+image)
  run_test "${SCRIPT_DIR}/test-security-model-injection.sh" # rip-cage-hhh.10 / rip-cage-ely4.7.12: the prompt-injection security model in a LIVE cage — a hostile workspace base-URL is refused host-side (B6), a not-yet-allowed host returns zero bytes and only a host-side config edit + rc up --replace opens it (B8), rc doctor reports the msb-native posture (B11) (NEEDS_CONTAINER, self-skips without docker+msb+image)
  run_test "${SCRIPT_DIR}/test-herdr-roster-resume-recipe.sh" # rip-cage-46s5 / rip-cage-8jg5.1: the herdr recipe's pin (derived from the snippet), durable-mount line, socket relocation, scripted-attach wiring, herdr-pi twin equality and the start hook's pi extension dir (stub-run), read from the snippet + boot fragments; claude wrapper CLAUDE_CODE_CHILD_SESSION scrub on both copies — host-only
  run_test "${SCRIPT_DIR}/test-herdr-owner-recipe.sh" # rip-cage-sk79.6: examples/herdr-owner -- the herdr pin equals examples/herdr's, entries name the created user, panes open through as-agent, the wrapper's fixed environment -- host-only
  run_test "${SCRIPT_DIR}/test-dotpi-factory-recipe.sh" # rip-cage-8jg5.2: the examples/dotpi-factory recipe -- five CLI symlinks into the ro checkout (no dotpi code copied), USER agent last, boot fragment merges with no clock loop, README config lines match the snippet state dirs, reach-in facts (socket path derived from the herdr recipe), no literal secret placeholder -- host-only
  run_test "${SCRIPT_DIR}/test-dotpi-factory-reach.sh" # rip-cage-8jg5.8: examples/dotpi-factory/cage-reach against a fake msb -- stdin closed, multiplexer env read from the boot descriptor (not hardcoded), argv verbatim, exit status propagated, usage refusal; README reach line + cage-ops cite -- host-only
  # Also retired with the manifest, for the same reason -- every case called a
  # deleted _manifest_* function; nine such tests were deleted from tests/ (rip-cage-b8kd.16, commit f2ee51c).
  # The whole manifest test corpus (19 files), the manifest-authoring skill
  # test, the multiplexer registry-bake test, the build-flag-override test and
  # the seed-drift stderr-scoping test all retired with the manifest itself
  # (ADR-031 D4, rip-cage-ely4.11): they tested a schema, a validator, a flag
  # allowlist, a seed-drift stamp and a baked registry that no longer exist.
  # What replaces their coverage: test-boot-descriptor.sh (the descriptor
  # contract, in a live cage) and ADR-031 D5(b)'s floor probe on the built
  # image (rip-cage-ely4.12).
  run_test "${SCRIPT_DIR}/test-mount-mode-e2e.sh"       # rip-cage-wlwc.3: real-cage ro/rw behavioral probes (RE1-RE3; NEEDS_CONTAINER/RC_E2E, self-skips without RC_E2E=1)
  run_test "${SCRIPT_DIR}/test-multiplexer-composable.sh"        # rip-cage-61al.8: composability integration harness — exhaustive grep-guard (G1, every tier) + live fakemux e2e (E1, skips without RC_E2E=1 or under --host-only)
  # test-mediator-manifest.sh / test-mediator-lifecycle.sh /
  # test-mediator-validator.sh retired: the MEDIATOR archetype + its launch
  # machinery were deleted per ADR-029 D2 (engine-deletion sweep,
  # rip-cage-3vj2 / S4).
  run_test "${SCRIPT_DIR}/test-claude-concurrency.sh"    # rip-cage-p1p: per-session Claude config isolation (NEEDS_CONTAINER; self-skips if no running cage)
  run_test "${SCRIPT_DIR}/test-claude-json-seed-synthesis.sh" # rip-cage-vwka: R4 seed synthesis (rip-cage-p4ss.8: every boot, host-derived seed replaced) — synthesized seed, no host data, no mount, wrapper WARNING no-longer-fires/genuinely-broken-still-fires (NEEDS_CONTAINER; spins own cages, self-skips without docker/image)
  run_test "${SCRIPT_DIR}/test-cc-managed-settings-probe.sh"  # rip-cage-wlwc.1: D8 CC managed-settings anchor probe — enforces un-suppressibly + deny-wins? (NEEDS_CONTAINER+AUTH; self-skips if no cage or unauthed)
  run_test "${SCRIPT_DIR}/test-cc-dcg-managed-settings.sh"   # rip-cage-r9n4: DCG managed-settings regression — managed deny survives stripping ALL agent-writable layers (NEEDS_CONTAINER+AUTH; self-skips if no cage or unauthed)
  run_test "${SCRIPT_DIR}/test-dcg-guard-oversize.sh"   # rip-cage-rsh9.5: examples/dcg/dcg-guard denies hook input over 64 KiB (dcg fails open past its limits); padded 300 KB and 70 KB destructive inputs denied, 1 KB benign allowed byte-exact; wrapper copy with rewritten paths + fake dcg, host-only
  run_test "${SCRIPT_DIR}/test-dcg-guard-failclosed.sh"   # rip-cage-2csy: examples/dcg/dcg-guard fails closed (deny JSON) when dcg is absent, not executable, exits unexpectedly or is killed; normal allow/deny pass through; host-only
  run_test "${SCRIPT_DIR}/test-dcg-gate-failclosed.sh"   # rip-cage-rsh9.12: examples/dcg/dcg-gate.ts fails closed (block) on dcg-guard spawn error, bad exit, signal, garbage or timeout; normal verdicts pass through; node + stub guard, host-only
  run_test "${SCRIPT_DIR}/test-dcg-recipe-packs.sh"   # rip-cage-rsh9.10: dcg recipe config enables rsync/disk/permissions packs, denies branch -D, recipe rule denies find -delete; routine git stays allowed; behaviour arm needs dcg at the recipe pin, else visible SKIP
  run_test "${SCRIPT_DIR}/test-dcg-smoke-workspace-config.sh"   # rip-cage-r69f.4: the dcg recipe smoke test leaves the project's own .dcg.toml byte-identical (also when killed mid-run), and DCG-4 fails when raw dcg never ran; stub dcg, host-only
  run_test "${SCRIPT_DIR}/test-docker-rootless-hint.sh"   # rip-cage-apgq: docker-unreachable hint names systemctl --user start docker on rootless hosts (rc up preflight + rc doctor --host)
  # test-selftest-classifier.sh / test-selftest-mode-gating.sh /
  # test_selftest_endpoint.py / test-selftest-integration.sh retired: they
  # tested the in-cage firewall startup self-test guard (init-firewall.sh /
  # rip_cage_egress.py's reserved endpoint), deleted per ADR-029 D2
  # (engine-deletion sweep, rip-cage-3vj2 / S4).
  run_test "${SCRIPT_DIR}/test-scratch-cage-cleanup.sh"  # rip-cage-aqww/neu7.9: scratch-cage cleanup — D1 register-array helper + D2 detect-and-warn (never destroys); cases 1-5 start real sandboxes: skipped under --host-only, or without msb and a cached alpine image; cases 6-7 always run
  run_test "${SCRIPT_DIR}/test-cleanup-failsafe.sh"      # rip-cage-neu7.9: committed repro — register-array CLEANUP fired on an EMPTY registry invokes the destroy command ZERO times (stubbed destroy, pure bash, no docker/msb dependency)
  run_test "${SCRIPT_DIR}/test-scratch-cage-registry.sh"        # rip-cage-sygz.2: the created-cage registry survives a SIGKILL that runs no trap, and test-pi-install.sh refuses a cage the suite did not create (stub rc + fake docker, host-only, no live cage)
  run_test "${SCRIPT_DIR}/test-scratch-cage-registry-guard.sh"  # rip-cage-znws: scratch_cage_register refuses (loud, naming the caller) to persist a non-conforming / empty / null cage name; registry pointed at a temp file (pure bash, no msb)
  run_test "${SCRIPT_DIR}/test-production-image-tag-write-guard.sh"  # rip-cage-lh62: static recurrence guard — no un-allowlisted test may `docker tag`/`docker build -t` onto the operator's rip-cage:latest; carries its own negative controls, host-only, no docker call at all
  run_test "${SCRIPT_DIR}/test-image-write-guard.sh"  # rip-cage-mtlh: the per-test guard refuses a docker/msb write to rip-cage:latest and fails the test that tried, even one that swallowed it; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-run-host-image-identity-gate.sh"  # rip-cage-ely4.7.9: a suite run must leave rip-cage:latest untouched in BOTH stores and FAIL when it does not; drives run-host's own comparison with synthetic values, so it needs no docker, no msb and no image
  run_test "${SCRIPT_DIR}/test-scratch-cage-teardown-guard.sh"  # rip-cage-4cuh/22hn/qg25: static recurrence guard — an unpaired msb-remove teardown on an rc-up cage leaks rc-state-*/rc-history-* forever; volume-attachment gated (a direct msb-create cage has no volumes to orphan), host-only
  run_test "${SCRIPT_DIR}/test-real-home-pi-write-guard.sh"     # rip-cage-bh0r: static recurrence guard — a write reaching a real, unsandboxed ${HOME}/.pi path clobbers a live symlink target (dotpi's tracked AGENTS.md, 2026-09-03); host-only
  run_test "${SCRIPT_DIR}/test-shared-scratch-path-guard.sh"    # rip-cage-k13u: static recurrence guard — a FIXED shared scratch path (the golden-master under-scrub diff, the repo-root VERSION backup) makes concurrent invocations delete each other's files, so S5 flakes on timing instead of on truth; carries its own negative controls, host-only
  run_test "${SCRIPT_DIR}/test-destroy-orphaned-volumes.sh" # rip-cage-o5ie: rc destroy reaps rc-state-/rc-history- volumes by exact derived name even when the sandbox is already absent; exact-name-only cleanup + negative-control decoy volume, no sandbox boot needed, self-skips without msb
  run_test "${SCRIPT_DIR}/test-destroy-arguments-and-errors.sh"   # rip-cage-r69f.7 / j5o9: rc destroy refuses a second name, repeats msb's own error, and names the volumes it removed, kept and could not remove; stubbed msb, host-only
  run_test "${SCRIPT_DIR}/test-codex-secret-args.sh"  # rip-cage-r69f.22: codex-secret.sh --help and unknown or extra arguments write nothing; no argument still writes; temp HOME, made-up token; host-only
  run_test "${SCRIPT_DIR}/test-live-suites-can-fail.sh"   # rip-cage-r69f.9 / .8: live-cage suites run whole against a stub msb; each must fail when its check could not be made, and must leave the cage's own files as found; host-only
  run_test "${SCRIPT_DIR}/test-agent-readability.sh"     # rip-cage-7wc: host-side fixture tests for agent *.md readability classification
  run_test "${SCRIPT_DIR}/test-golden-master-selfcheck-guard.sh"   # rip-cage-brws: golden-master self-check.sh refuses an empty, non-existent or rc-less REPO_ROOT before any rsync; host-only
  run_test "${SCRIPT_DIR}/test-output-json-rejects-unsupported.sh"   # rip-cage-ymf7: --output json on the retired reload verb and an unknown verb is rejected with the shared message, exit 1; host-only
  run_test "${SCRIPT_DIR}/test-help-parser-agree.sh"   # rip-cage-r69f.21: rc --help and the parser agree on eight points (create-only flags warn, --help exits 0, missing values and dropped arguments refuse in text and JSON); fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-build-file-nearmiss.sh"   # rip-cage-ib4y: rc build near-miss --file spellings (--file=x, -f x) get "use --file PATH" only; other disallowed args keep the Dockerfile advice; host-only
  run_test "${SCRIPT_DIR}/test-retired-mise-volume-warn.sh"   # rip-cage-p4ss.13: a config mounting the retired shared rc-mise-cache volume makes rc up --dry-run and rc doctor warn naming the rename; per-cage names and commented rows print none; fake docker+msb, host-only
  run_test "${SCRIPT_DIR}/test-mise-bun-recipes.sh"   # rip-cage-0xm8.4: no base file names mise or bun; the examples/mise and examples/bun snippets are complete; the 05-mise hook's triggers and its warn-only failures, against a stub mise; host-only
  run_test "${SCRIPT_DIR}/test-beads-dev-tools-recipes.sh"   # rip-cage-0xm8.2 / rip-cage-0xm8.1.2: no base file names bd or Dolt; the beads and dev-tools snippets are complete; the 40-beads hook against a stub bd; rc doctor on a cage with .beads/ and no bd; host-only
  run_test "${SCRIPT_DIR}/test-pin-bump.sh"   # rip-cage-u39o: .github/scripts/bump-pins.py against a copy of the pinned files with stubbed lookups: every copy bumped, herdr hashed per arch, no downgrade; an unknown pin or a failed lookup exits non-zero writing nothing; host-only
  run_test "${SCRIPT_DIR}/test-image-fetch-pins.sh"   # rip-cage-p4ss.5: every download in cage/Dockerfile, the recipe snippets and dcg's build script is pinned by digest, sha256 or commit, or is an exception ADR-005 D3 names; host-only
  run_test "${SCRIPT_DIR}/test-up-port-loopback.sh"   # rip-cage-p4ss.10: rc up --port N reaches msb as -p 127.0.0.1:N:N, none without --port; fake docker+msb, host-only

  # rip-cage-9oyh: rc behavior-preservation golden-master harness (baseline
  # captured at HEAD) + §3/§4 seam and gap-fill tests. All container-free
  # (content-keyed fake-docker PATH shim under tests/golden-master/lib/fake-bin;
  # see docs/2026-07-08-rc-decomposition-harness.md rev.2). The two-directional
  # scrub self-check (tests/golden-master/self-check.sh) is intentionally NOT
  # wired here — it's a meta-check of the harness's own scrub soundness, run
  # on-demand when cases.sh/scrub.sh change, not a per-commit regression gate.
  run_test "${SCRIPT_DIR}/golden-master/capture.sh"       # §1/§2: byte-identity check of the recorded baseline (--check, the default)
  run_test "${SCRIPT_DIR}/test-golden-master-sandbox-isolation.sh" # rip-cage-6qxs: GM_ROOT per-process-uniqueness (structural) + concurrent sandbox-sourcing processes don't cross-contaminate (stress)
  # rip-cage-5iti (S10, msb migration test-suite port): test-up-run-args-
  # full-chain.sh RETIRED. Its hand-replica of cmd_up's create-path (never
  # updated past the ssh-cluster retirement) had drifted onto asserting
  # RETIRED machinery (rc.mediator-ca-env / rc.egress.mode / an
  # egress-rules.yaml bind mount into the deleted in-cage engine) as its
  # own "chain completion" proof -- a rule-presence assertion on dead code
  # that could never catch a real regression (adversarial review finding,
  # 2026-07-13). test-up-run-args-e2e.sh below drives the REAL `cmd_up`
  # (not a hand-copy) and captures the REAL `msb create` argv, so it
  # already covers the full post-translation msb-flag surface with
  # strictly higher fidelity than the retired replica ever modeled -- no
  # separate helper-level companion needed.
  run_test "${SCRIPT_DIR}/test-up-run-args-e2e.sh"        # §3(i) CRITICAL gate, e2e: real cmd_up through the content-keyed docker+msb shims
  run_test "${SCRIPT_DIR}/test-config-list-matcher.sh"    # rip-cage-vgtv.3: docs/reference/config.md is the one full list of what rc up adds to the msb create argv; tests/lib/config-list-match.py names every token of the empty-HOME and populated-HOME argv snapshots no row matches (host-only; reused by the vgtv.7 ratchet)
  run_test "${SCRIPT_DIR}/test-argv-ratchet.sh"           # rip-cage-vgtv.7: ratchet -- every token of the LIVE rc up argv (empty and populated HOME) is a row of config.md's list; a default row names a bead; a D5 projection path is never mechanic; every ${HOME} path cli/ tests has a fixture line (host-only)
  run_test "${SCRIPT_DIR}/test-up-projection-rows.sh"    # rip-cage-1spv: rc adds no skills/commands/agents/CLAUDE.md/pi/symlink-parent mount; the template carries them as rows the cage-config skill fills; rc up refuses an absent mount source and warns, with the exact line, on a missing piece row or an uncovered symlink (real rc behind the fake runtime; host-only)
  run_test "${SCRIPT_DIR}/test-output-styles-links.sh"   # rip-cage-n0ey: rc up names the target row for each link inside the opt-in output-styles row (relative and absolute), stays silent without the row, and the cage-config preferences steps write it (real rc behind the fake runtime; host-only)
  run_test "${SCRIPT_DIR}/test-build-msb-load.sh"         # rip-cage-7dkq (S1, msb migration): _build_msb_load unit tests (fake docker+msb PATH shims, host-only, no live daemon)
  run_test "${SCRIPT_DIR}/test-up-msb-load-wiring.sh"     # rip-cage-0v47: rc up's new-container/image-absent provisioning block calls _build_msb_load then _msb_warn_image_layer_drift IN THE SAME SHELL right after a successful _pull_or_build (fake docker+msb PATH shims + extract-and-eval against scratch-mutated copies, host-only, no live daemon, never a real cage)
  run_test "${SCRIPT_DIR}/test-msb-boot-smoke.sh"         # rip-cage-7dkq (S1, msb migration): effect-based docker-save->msb-load->boot->in-guest-exec smoke root + negative control (NEEDS_CONTAINER+NEEDS_MSB; self-skips without docker/msb/pre-built image)
  run_test "${SCRIPT_DIR}/test-msb-lifecycle-create-resume.sh" # rip-cage-b8kd.14: a secret with no value refuses before create; the git identity survives stop and resume (NEEDS_CONTAINER)
  run_test "${SCRIPT_DIR}/test-msb-lifecycle-doctor.sh"   # rip-cage-b8kd.14: rc doctor's posture and host probes on a real cage (NEEDS_CONTAINER)
  run_test "${SCRIPT_DIR}/test-msb-lifecycle-graceful-stop.sh" # rip-cage-i5pp: a guest write survives graceful stop/start (PERSIST; NEEDS_CONTAINER, self-skips without msb/image); STRUCT/R12 run on the host tier in the next line
  run_test "${SCRIPT_DIR}/test-msb-graceful-stop-struct.sh" # rip-cage-qgkc: graceful-stop's hermetic half on the host tier -- rc never runs msb stop --force (STRUCT) and every _msb_remove in cli/up.sh follows an unconditional _msb_stop_graceful (R12); pure greps, host-only
  run_test "${SCRIPT_DIR}/test-msb-lifecycle-cockpit-reregistration.sh" # rip-cage-k7ms: the examples/herdr recipe's live proof -- start hook via rc's _up_init_container, attach under a PTY, a new server registered after graceful stop/start (NEEDS_CONTAINER; self-skips without an image carrying herdr, set RC_TEST_IMAGE)
  run_test "${SCRIPT_DIR}/test-pi-guard-herdr-live.sh" # rip-cage-r2rq: the installed pi against the dcg and herdr-pi recipes, no login needed (NEEDS_CONTAINER)
  run_test "${SCRIPT_DIR}/test-herdr-owner-live.sh" # rip-cage-sk79.6: the herdr-owner recipe's live proof (NEEDS_CONTAINER)
  run_test "${SCRIPT_DIR}/test-e2e-lifecycle.sh"         # rip-cage-1gyo: rc up -> rc test -> stop -> resume -> rc destroy plus the ADR-013 D3 regression guards and the post-1spv "no projection without a config row" checks; also reached by rc test --e2e (NEEDS_CONTAINER)

  # rip-cage-b6ia: previously-dark test files, audited 2026-06-09 and wired.
  # Host-tier (run on every invocation):
  run_test "${SCRIPT_DIR}/test-host-tools-decl.sh"           # rip-cage-jdl2.1 (ADR-032 D2/D3): <cage>.tools.yaml loader - schema, typed slots, argv[0] + /-anchored literal scan against the mount list; fixtures under tests/fixtures/host-tools; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-protected-paths-authority-dirs.sh" # rip-cage-jdl2.1 (ADR-032 D2): _mount_src_overlaps_authority_dir - projects dir, --conf dir, state root (no existence rule), RC_STATE_DIR; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-host-tool-client.sh"          # rip-cage-jdl2.4 (ADR-032 D6): the baked in-cage client driven against a fake gatekeeper over AF_UNIX - typed encoding from list, wire bytes, exit codes 0/2/3/4/5; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-host-tool-gatekeeper.sh"      # rip-cage-jdl2.2 (ADR-032 D3/D6): the REAL gatekeeper on a temp AF_UNIX socket through .1's loader - exact three-variable environ via /proc, one-element argv, caps, group kill, busy/idle slots, SIGTERM teardown; hermetic, host-only (~50 s)
  run_test "${SCRIPT_DIR}/test-up-host-tools-site1.sh"       # rip-cage-jdl2.3.1 (ADR-032 D2/D6): rc up check site 1 - authority-directory config rows, declaration defects, python3 prerequisite, real-path --conf, socket-path limit, dropped computed mounts, beads redirect; real rc behind the fake runtime, every refusal asserts no msb call, real and --dry-run; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-host-tool-recipe.sh"          # rip-cage-jdl2.5 (ADR-032 D1/D4): examples/host-tool recipe proven host-side - README step 1 replayed, real loader, real gatekeeper over AF_UNIX, SHIPPED client, every ask-then-run outcome, decoy configs; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-host-tool-generic.sh"         # rip-cage-jdl2.5 (ADR-005 D12 / ADR-032 D1): rc names no tool - recipe names absent from rc/cli/cage/share, four-word whole-word baseline over rc and cli/ pinned, skill sections structurally present; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-up-host-tools-sites.sh"       # rip-cage-jdl2.3.2 (ADR-032 D2/D6): rc up --vsock route flag, rc.host-tools/rc.state-dir labels, presence converge (missing label reads absent), check sites 2 (final create argv) and 3 (existing cage, recorded mounts), --no-reload refusal; real rc behind the fake runtime incl. its inspect override; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-host-tool-lifecycle.sh"       # rip-cage-jdl2.3.3 (ADR-032 D6): the gatekeeper lifecycle under rc - REAL gatekeeper behind the fake msb: /proc environ/cwd/session/fd/cmdline, 0700 state dir, tools.json = loader output, attach exit never stops it, second rc up not blocked by the lock, stopped-cage edit -> new pid, start/init/create failures, running-cage rules, --replace, destroy (label dir, gone cage); hermetic, host-only (~65 s; SKIPs without python3)
  run_test "${SCRIPT_DIR}/test-doctor-host-tools.sh"         # rip-cage-jdl2.6 (ADR-032 D7): rc doctor Host tools section (declared, none, dead, alive-on-stopped, presence drift incl. label-less cage, contents drift, orphan line before not-found) in both output arms, and rc test's host-side arm selection / list-vs-tools.json check / nothing stopped; real rc behind the fake runtime; hermetic, host-only
  run_test "${SCRIPT_DIR}/test-bd-host-preflight.sh"    # _bd_host_preflight dolt-server preflight helper (host-only)
  run_test "${SCRIPT_DIR}/test-container-name.sh"       # rip-cage-a0h item (c): container_name() collision-hash disambiguation regression — docker PATH-shim + real cmd_up --dry-run, host-only
  run_test "${SCRIPT_DIR}/test-lfs-warning.sh"          # rc --dry-run up LFS pointer-stub scan + silent-exit-1 regression
  run_test "${SCRIPT_DIR}/test-image-drift-resume.sh"    # rip-cage-jnvb: rc up image-ID drift guard on resume — full-rc-through-fake-docker-shim T1-T6, host-only, no live container needed
  run_test "${SCRIPT_DIR}/test-resume-version-skew.sh"    # rip-cage-h2hl: warn-only version-skew line on resume (existing cage image label vs RC_VERSION), shimmed msb/docker
  run_test "${SCRIPT_DIR}/test-update-formula-sha.sh"    # rip-cage-jnxo.4: update-formula-sha.sh refuses to pin unless GitHub tarball == local tag git archive (local fixtures, no network)
  run_test "${SCRIPT_DIR}/test-guest-memory-reclaim.sh"     # rip-cage-ky99: init's last step drops its page cache from a removable image file, via two exact-argv sysctl sudo lines; never fails init; rc has no guest-root step
  run_test "${SCRIPT_DIR}/test-guest-output-sanitize.sh"    # rip-cage-p4ss.4: guest-derived strings in human-mode output carry no control bytes; tmux recipe clipboard/passthrough/titles off
  run_test "${SCRIPT_DIR}/test-multiplexer-fixed-at-create.sh"    # rip-cage-1yqa: RC_MULTIPLEXER differing from an existing cage's stored multiplexer is refused with the --replace hint; --replace applies it
  run_test "${SCRIPT_DIR}/test-multiplexer-default-at-create.sh"  # rip-cage-sfo3: unset RC_MULTIPLEXER at create takes the image's sole declared multiplexer; zero/several -> none; converge keeps the stored value; a recreate that keeps a value other than the image's sole declared one logs a note (rip-cage-kaqe)
  run_test "${SCRIPT_DIR}/test-doctor-json-doc.sh"       # rip-cage-bbjn: rc doctor --output json top-level field set derived from cli/doctor.sh vs documented in docs/reference/cli-reference.md, both directions, host-only static check
  run_test "${SCRIPT_DIR}/test-adr-evolution-notes.sh"  # rip-cage-ely4.8: every decision ADR-031 evolves/honors/retires cites ADR-031 in place, and INDEX.md lists it; host-only static check over docs/decisions/
  # Container-tier (NEEDS_CONTAINER above; self-skip under --host-only, run on full invocation):
  run_test "${SCRIPT_DIR}/test-session-persistence.sh"  # dn2 projects/sessions persist-to-host (Phase 3 container)
  run_test "${SCRIPT_DIR}/test-pi-no-extensions.sh"     # rip-cage-sn1h: LOCKED-VARIANT-ONLY probe (evil.ts NOT loaded + DCG still denies); self-skips under the shipped OPEN default (rip-cage-p35a.1 / ADR-027 D1)
  run_test "${SCRIPT_DIR}/test-skills.sh"               # meta-skill MCP handshake + cage-path/settings inside cage
  run_test "${SCRIPT_DIR}/test-rh-expected-skip-fixture.sh" # rip-cage-pow0: deterministic always-self-skip fixture proving the SKIP-vs-PASS ledger classification + --expect-no-skip's SKIP-becomes-FAIL assertion; host-only, no container
  run_test "${SCRIPT_DIR}/test-rh-non-colon-skip-fixture.sh" # rip-cage-pow0 round 2: deterministic always-self-skip fixture using a non-colon "SKIP (...)" sentinel spelling, regression-protecting the widened '^SKIP[[:space:]:(]' match; host-only, no container
  run_test "${SCRIPT_DIR}/test-claude-session-source-guards.sh"   # rip-cage-glef / n7kw.16.3: the state-source pre-create warns on two configs sharing one sessions dir and does not create through a planted symlink; host-only
  run_test "${SCRIPT_DIR}/test-secret-file-checks.sh"   # rip-cage-rsh9.13: every secrets: name gets the 0600/owner/no-symlink/dir-writable checks; host-only
  run_test "${SCRIPT_DIR}/test-secret-not-in-msb-logs-live.sh"   # rip-cage-rsh9.13: no fake secret value in msb system logs or inspect (NEEDS_CONTAINER; SKIPs without a scratch RC_IMAGE)
  run_test "${SCRIPT_DIR}/test-doctor-strict-denial.sh"   # rip-cage-vuhm: rc doctor's posture probe mines the strict-hostname-policy denial into the strict: false hint; host-only, fake msb
  run_test "${SCRIPT_DIR}/test-doctor-exit-contract.sh"   # rip-cage-1as6.12: rc doctor <cage> exits non-zero on any FAIL probe row (WARN/n/a stay 0), beads probe failed exec is FAIL — host-only, fake msb
}

# The full list, whatever --batch/--only select: for the pattern check below
# and for --ledger-summary.
_RH_MODE="enumerate"
_run_all_tests
_RH_CALL_INDEX=0

# rip-cage-r69f.37: every --only / --expect-no-skip pattern must match a known
# test, or a renamed file silently drops out of CI. Known means listed, not
# selected: a --batch slice that holds no match is a legitimately empty run.
_rh_check_patterns() {
  local label="$1" list="$2" p base bad=0
  local -a patterns
  [[ -z "$list" ]] && return 0
  IFS=',' read -ra patterns <<< "$list"
  for p in "${patterns[@]}"; do
    for base in "${_RH_FULL_ENUM[@]}"; do
      # shellcheck disable=SC2254 # intentional glob match, mirrors _rh_matches_only
      case "$base" in
        $p) continue 2 ;;
      esac
    done
    echo "ERROR: ${label} pattern matches no known test: '${p}'" >&2
    bad=1
  done
  return "$bad"
}
_rh_pattern_rc=0
_rh_check_patterns "--only" "$RH_ONLY_FILTER" || _rh_pattern_rc=2
_rh_check_patterns "--expect-no-skip (RC_TEST_EXPECT_NO_SKIP)" "$RH_EXPECT_NO_SKIP_FILTER" || _rh_pattern_rc=2
[[ "$_rh_pattern_rc" -eq 0 ]] || exit "$_rh_pattern_rc"

if [[ "$RH_LIST_MODE" == "true" ]]; then
  # "list" mode: apply --batch/--only selection like a real run would, but
  # just echo the basename instead of executing (a selection preview).
  _RH_MODE="list"
  _run_all_tests
  exit 0
fi

if [[ "$RH_LEDGER_SUMMARY_MODE" == "true" ]]; then
  _rh_summary_rc=0
  _rh_ledger_summary "${RH_LEDGER_SUMMARY_FILES[@]}" || _rh_summary_rc=$?
  exit "$_rh_summary_rc"
fi

# rip-cage-w3lq: the config-sandbox setup (XDG_CONFIG_HOME pointed at a
# mktemp dir, unless the caller already set it) is extracted into a shared
# lib so tests/run-one.sh (single-file wrapper) can build the identical
# sandbox. See tests/_host-sandbox-lib.sh for the rationale.
# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"

# ---------------------------------------------------------------------------
# Self-healing DETECT-AND-WARN (rip-cage-neu7.9, post code-personal destroy
# incident; formerly rip-cage-aqww D2's enumerate-and-destroy sweep): flag
# leaked scratch-cage containers whose rc.source.path label is under the OS
# temp root — READ-ONLY, never destroys.
#
# INCIDENT CONTEXT: the prior D2 sweep enumerated every msb sandbox (`msb
# list`) and destroyed any whose rc.source.path label PREFIX-matched a temp
# root — a computed/glob match against every cage, not an explicit
# this-run-created-name allowlist. Adversarial review (rip-cage-neu7.9)
# judged that fragile SHAPE (not just the earlier /*-glob degeneration
# already patched in rip-cage-neu7.8) unsafe in principle: a cage the runner
# did not create must be structurally unreachable by any destroy call. The
# brain's ruling: rely on per-run self-reap (individual tests already destroy
# their own cages by explicit name / register-array — see
# tests/_scratch-cage-lib.sh, the exemplar this converts toward) and replace
# this cross-run reconciler with a read-only detect-and-warn: name the
# leftover cage + its source path + a suggested `rc destroy <name>`
# command a human can run, and stop there. It is _warn_leftover_scratch_cages
# in tests/_scratch-cage-lib.sh, so its test drives the code that runs here.
# ---------------------------------------------------------------------------
# Build the shared config sandbox (see tests/_host-sandbox-lib.sh) — sets
# _HOST_SANDBOX_CFG_DIR and exports XDG_CONFIG_HOME to point
# at it (same ${VAR:-default} precedence as before this extraction).
_host_sandbox_setup

# Both residue passes run at START of run, sweep before warn so the warning
# names only what is actually left (rip-cage-sygz.2):
#
#   1. scratch_cage_sweep_registry — DESTROYS the cages a killed run stranded
#      (a SIGKILL runs no EXIT trap, so they outlive the run that made them).
#      Names come only from the registry file this harness itself wrote, and
#      each one must still carry a harness scratch prefix to be touched at
#      all. A cage whose registering test is still running is left alone
#      (rip-cage-95hi). The guards, and why rip-cage-neu7.9 permits this at all, are in
#      tests/_scratch-cage-lib.sh's own header.
#   2. _warn_leftover_scratch_cages — READ-ONLY. It ENUMERATES, so it may
#      never destroy (neu7.9). It is the backstop for what the sweep refuses
#      or never knew about: a cage from before the registry existed, or one
#      whose registry file was wiped.
#   3. scratch_image_list_leftovers — READ-ONLY, same rule as 2: names the
#      rip-cage-x-* scratch images a killed run left in msb's cache.
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# A dry run records the selection and touches no cage, so all three become
# no-ops there. The calls stay at column 0 and adjacent:
# tests/test-scratch-cage-registry.sh (T14, T14b, T22b) reads them as text.
if [[ "$RH_DRY_RUN" == true ]]; then
  scratch_cage_sweep_registry() { :; }
  _warn_leftover_scratch_cages() { :; }
  scratch_image_list_leftovers() { :; }
fi
scratch_cage_sweep_registry
_warn_leftover_scratch_cages
scratch_image_list_leftovers

# EXIT/INT/TERM handler: removes the config fixture and the image guard dir,
# nothing else. rip-cage-neu7.9: the former scratch-cage sweep is NOT run
# here — it ran an enumerate-and-destroy
# pass on every EXIT/INT/TERM (the highest run-frequency call site of the
# dangerous shape). Individual tests self-reap their own cages by explicit
# name (tests/_scratch-cage-lib.sh's register-array trap); this cleanup path
# must never enumerate-and-destroy a cage the runner did not create.
_run_host_cleanup() {
  _host_sandbox_cleanup
  if [[ -n "$RH_IMAGE_GUARD_DIR" ]]; then rm -rf "$RH_IMAGE_GUARD_DIR"; fi
}
trap '_run_host_cleanup' EXIT
# The signal traps exit: cleanup removes the image guard, so no test may start after it.
trap '_run_host_cleanup; exit 130' INT TERM

# Real pass: write the run header (if a ledger is configured), reset the
# call-ordinal counter so it starts fresh at 1 (matches --list/--ledger-
# summary's enumerate pass, which uses the identical call sequence), and
# actually execute the selected tests.
_rh_ledger_write_header
_rh_image_guard_install
_RH_MODE="run"
_RH_CALL_INDEX=0
_run_all_tests

echo ""
echo "TOTALS: PASS=${PASS_COUNT} FAIL=${#FAILED_TESTS[@]} SKIP=${SKIP_COUNT}"
if [[ ${#RH_LEAKERS[@]} -gt 0 ]]; then
  echo "  LEAKED SCRATCH (new entries left in ${TMPDIR:-/tmp}, per file):"
  for _lk in "${RH_LEAKERS[@]}"; do
    echo "    - ${_lk}"
  done
fi
if [[ ${#SKIPPED_TESTS[@]} -gt 0 ]]; then
  echo "  SKIPPED:"
  for _st in "${SKIPPED_TESTS[@]}"; do
    echo "    - ${_st}"
  done
fi
if [[ ${#PARTIAL_SKIP_TESTS[@]} -gt 0 ]]; then
  echo "  PASSED WITH SKIPPED BLOCKS (${#PARTIAL_SKIP_TESTS[@]} file(s), rip-cage-1as6.14):"
  for _pt in "${PARTIAL_SKIP_TESTS[@]}"; do
    echo "    - ${_pt}"
  done
fi
# rip-cage-ely4.7.9: no longer advisory -- a move sets RH_IMAGE_MOVED and the
# exit below reads it (see the function's own header comment).
_rh_check_image_tag_moved
echo "=== run-host.sh complete ==="

if [[ ${#FAILED_TESTS[@]} -gt 0 ]]; then
  echo ""
  echo "=== ${#FAILED_TESTS[@]} TEST FILE(S) FAILED ==="
  for _fi in "${!FAILED_TESTS[@]}"; do
    echo "  FAILED: ${FAILED_TESTS[$_fi]}"
    if [[ -n "${FAILED_TAILS[$_fi]:-}" ]]; then
      echo "    --- tail of ${FAILED_TESTS[$_fi]} output ---"
      printf '%s\n' "${FAILED_TAILS[$_fi]}" | sed 's/^/    | /'
    fi
  done
  exit 1
fi

# A clean sweep that moved the image is NOT a clean sweep. Reported and
# exited separately from a test failure, because it is a different kind of
# problem: nothing under tests/ is wrong, the RUN did damage.
if [[ "$RH_IMAGE_MOVED" -eq 1 ]]; then
  echo ""
  echo "=== RUN FAILED: every test passed, but this run rewrote rip-cage:latest ==="
  exit 1
fi

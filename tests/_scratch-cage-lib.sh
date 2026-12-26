#!/usr/bin/env bash
# _scratch-cage-lib.sh — Shared sourced helper for scratch-cage cleanup (rip-cage-aqww)
#
# Usage: source this file from any scratch-cage test, then call:
#   scratch_cage_register <container-name>
#   scratch_cage_deregister <container-name>   (after your OWN successful destroy)
#
# On first call, installs an idempotent EXIT/INT/TERM trap that runs
# `rc destroy` on every registered container name when the test exits
# (normal or interrupted; an interrupt then exits 130/143 rather than resuming
# the test against destroyed cages). Composes with any pre-existing trap so
# tests that already arm their own EXIT trap keep working.
#
# Design decisions:
# - TRAP COMPOSITION: captures current EXIT/INT/TERM body via `trap -p` before
#   installing; installs a combined handler that runs the prior body (if any) AND
#   the scratch cleanup. `trap -p` is EMPTY when no trap exists — handled cleanly.
# - TRAP ORDER (rip-cage-54q3): the scratch cleanup (cage destroy) runs BEFORE
#   the prior trap body, not after. A prior body commonly deletes the test's own
#   mktemp workspace dir; running that first, while the cage is still up, leaves
#   a running cage whose /workspace virtiofs mount source no longer exists (a
#   dead mount — msb then reports every later exec as spawn-ENOENT against the
#   program name, not the missing cwd). Destroying the cage first closes that
#   window.
# - LOUDNESS (rip-cage-54q3): each `rc destroy` output and exit status
#   are captured; a failed destroy is named on stderr (cage name + destroy
#   output) and counted, with a summary line when any failed. This is a REPORT,
#   not a gate: the handler preserves $? (entry status captured on first line,
#   restored before return) so a failing destroy (e.g. daemon down) never
#   alters the test's real exit status (ADR-001 D1: fail-loud on the TEST's
#   real result; cleanup never masks it).
# - rc location: ${SCRIPT_DIR}/../rc (sibling-test idiom, not bare `rc` on PATH).
#   SCRIPT_DIR must be set in the sourcing test (standard pattern across tests/).
#   PINNED AT SOURCE TIME, and that is load-bearing (rip-cage-ely4.7.12): a
#   suite that later does `source "$RC"` — several do, to reach rc's internal
#   helpers — gets SCRIPT_DIR REASSIGNED to rc's own directory, the repo root.
#   `${SCRIPT_DIR}/../rc` then resolves one level above the repo, the cleanup
#   destroy fails with exit 127, and the cage leaks with only a warning
#   (observed on tests/test-security-model-injection.sh). Resolving once, here,
#   is immune: nothing reassigns _SCRATCH_CAGE_RC.

# Guard: SCRIPT_DIR must be set by the caller.
if [[ -z "${SCRIPT_DIR:-}" ]]; then
  echo "_scratch-cage-lib.sh: ERROR: SCRIPT_DIR is not set in the sourcing script." >&2
  return 1
fi
_SCRATCH_CAGE_RC="${SCRIPT_DIR}/../rc"
# rip-cage-p0hd: every msb call below is bounded, so a wedged msb daemon
# cannot hang the caller. RH_DAEMON_TIMEOUT (seconds) is the shared bound.
# shellcheck source=cli/lib/docker.sh
declare -F _run_with_timeout >/dev/null \
  || source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../cli/lib/docker.sh"

# Accumulate registered container names (space-separated, shell array).
_SCRATCH_CAGE_NAMES=()

# PERSISTED REGISTRY (rip-cage-sygz.2). The array above lives only in this
# process, so a SIGKILL (the OS low-memory reaper is the observed cause)
# strands every cage it holds. Each registered name is ALSO appended, one per
# line, to a file that outlives the process, so a later reader can tell apart
# "a cage this harness created" from "a cage that belongs to someone else".
#
# SCOPE OF THE FILE — read this before adding a consumer. It is an identity
# record, not a destroy list: names enter it from scratch_cage_register only,
# i.e. only ever a cage a test just created. Nothing enumerates cages into it,
# nothing pattern-matches a name into it. That is what keeps neu7.9's
# fail-safe property ("a cage the harness did not create is STRUCTURALLY
# unreachable") true for every consumer.
#
# Consumers today: tests/test-pi-install.sh, which uses it to refuse a foreign
# running cage, and scratch_cage_sweep_registry below, which destroys what a
# killed run stranded.
#
# OWNERS (rip-cage-95hi). A second file, <registry>-owners, says which process
# registered each name: "<name><TAB><pid><TAB><start time>". A name whose owner
# still runs belongs to a live test on this host, not to a killed run, so both
# consumers leave it alone. The registry itself stays one bare name per line,
# because readers and older checkouts match it by whole line. A name with no
# owner line (written by an older checkout) counts as unowned.
#
# _scratch_cage_root — the scratch root the registry and the name guard read:
# RC_TEST_TMPDIR, else the root _host-sandbox-lib.sh resolved when it was
# sourced (before a live test re-points HOME at a fake home), else
# ~/.cache/rc-t.
_scratch_cage_root() {
  echo "${RC_TEST_TMPDIR:-${_HOST_SCRATCH_ROOT:-${HOME}/.cache/rc-t}}"
}

_scratch_cage_registry_path() {
  echo "${RC_TEST_CAGE_REGISTRY:-$(_scratch_cage_root)/created-cages}"
}

# REGISTRY CLEANUP (rip-cage-znws, 2026-09-29): scratch_cage_register now
# refuses to persist a name that fails _scratch_cage_name_is_ours, and refuses
# an empty/"null" name outright, both loudly and naming the calling test. A
# one-shot cleanup the same day removed the stale non-conforming lines
# (tmp.*-proj, rc-reload-live-*, "null", ...) from ~/.cache/rc-t/created-cages
# (backup: created-cages.bak) so the sweep stops printing its refusal per run.
#
# _scratch_cage_proc_start <pid> — a string naming WHEN <pid> started, so a
# reused pid is told apart from the process that had it before. Fails when no
# such process runs. Linux reads field 22 of /proc/<pid>/stat, counted after the
# last ")" because the command name may hold spaces; `ps` there derives the time
# from the boot clock and can shift by a second. macOS has no /proc: use ps.
_scratch_cage_proc_start() {
  local _stat _f
  if [[ -r /proc/self/stat ]]; then
    _stat=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    read -r -a _f <<<"${_stat##*)}"
    _stat="${_f[19]:-}"
  else
    _stat=$(LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null) || return 1
  fi
  [[ -n "$_stat" ]] || return 1
  echo "$_stat"
}

# _scratch_cage_owner_alive <name> — true when a process recorded as <name>'s
# owner is still that same running process.
_scratch_cage_owner_alive() {
  local _of _n _pid _start _now
  _of="$(_scratch_cage_registry_path)-owners"
  [[ -f "$_of" ]] || return 1
  while IFS=$'\t' read -r _n _pid _start; do
    [[ "$_n" == "$1" && "$_pid" =~ ^[0-9]+$ ]] || continue
    _now=$(_scratch_cage_proc_start "$_pid") || continue
    [[ "$_now" == "$_start" ]] && return 0
  done < "$_of"
  return 1
}

# _scratch_cage_registry_add <name> — append one name, owned by this shell ($$
# is the test's own pid even inside a subshell). The owner goes in first, so no
# sweep sees the name without it. Best-effort: a registry that cannot be
# written must never fail a test (it only costs the foreign-cage
# discrimination, which every consumer treats as "skip", never as "proceed
# anyway").
_scratch_cage_registry_add() {
  local _rf _rd _start
  _rf=$(_scratch_cage_registry_path)
  _rd=$(dirname "$_rf")
  mkdir -p "$_rd" 2>/dev/null || return 0
  if _start=$(_scratch_cage_proc_start "$$"); then
    printf '%s\t%s\t%s\n' "$1" "$$" "$_start" >> "${_rf}-owners" 2>/dev/null || true
  fi
  echo "$1" >> "$_rf" 2>/dev/null || true
}

# _scratch_cage_registry_remove <name> — drop every line equal to <name>, then
# its owner lines (first field equal to <name>). Exact whole-line equality (grep -x -F), never a prefix or a glob.
# grep exits 1 when NO line survives, the normal case for the last name, so
# its status is read with `|| _grc=$?`: a bare grep under the caller's `set -e`
# aborted the exit trap and leaked ${_rf}.$$ (rip-cage-b8kd.64). Only exit 2,
# a read error, keeps the old file, because the temp copy may be short.
_scratch_cage_registry_remove() {
  local _rf _tmp _grc=0
  _rf=$(_scratch_cage_registry_path)
  [[ -f "$_rf" ]] || return 0
  _tmp="${_rf}.$$"
  grep -vxF "$1" "$_rf" > "$_tmp" 2>/dev/null || _grc=$?
  if [[ "$_grc" -le 1 ]] && mv "$_tmp" "$_rf" 2>/dev/null; then
    [[ -f "${_rf}-owners" ]] || return 0
    if _RC_NAME="$1" awk -F'\t' '($1 "") != (ENVIRON["_RC_NAME"] "")' "${_rf}-owners" > "$_tmp" 2>/dev/null \
       && mv "$_tmp" "${_rf}-owners" 2>/dev/null; then
      return 0
    fi
  fi
  rm -f "$_tmp" 2>/dev/null || true
  return 0
}

# ---------------------------------------------------------------------------
# CROSS-RUN SWEEP (rip-cage-sygz.2, granter ruling 2026-09-14)
#
# The trap below reaps the cages of a run that ENDS. A SIGKILL runs no trap
# (the OS low-memory reaper killed run-host.sh twice on 2026-09-14), so those
# cages outlive the run that made them. The sweep is the second chance: at the
# START of the next run, destroy what the last one stranded.
#
# TWO GUARDS, both applied; only guard 1 protects an operator cage.
# rip-cage-neu7.9 followed a real
# incident — a degenerate glob in a cleanup path ran `rc destroy
# code-personal` on the human's own cage and its volumes — and its ruling is
# that a cage this harness did not create must be STRUCTURALLY unreachable by
# any destroy call:
#   1. NAMES COME ONLY FROM THE REGISTRY FILE. No enumeration, no glob, no
#      computed name. A foreign cage cannot enter the file, because only
#      scratch_cage_register writes it.
#   2. A NAME MUST HAVE A HARNESS SCRATCH SHAPE. A shape sanity check
#      against a corrupted, hand-edited or older-checkout registry file, not
#      a second operator-cage guard: the predicate is loose enough to accept
#      real operator names — personal-switch-berlin passes, because its head
#      "personal-switch" ends in "-" plus six characters. Guard 1 (sole writer
#      scratch_cage_register) is what keeps such a name out of the file.
# Only neu7.9's TEMPORAL qualifier is relaxed, from "created this run" to
# "created by a run of this harness".
#
# _scratch_cage_name_is_ours <name> — true for the name shapes a harness cage
# workspace can produce. `rc` derives a cage name from the last two components
# of its workspace path (cli/lib/container.sh:container_name), and a test
# workspace is always under a mktemp dir in the short scratch root
# (~/.cache/rc-t/<hint>.XXXXXX, from _host_scratch_mktemp_d):
#   - the mktemp dir itself        -> "<root-basename>-<hint>.XXXXXX" (the
#     root basename is rc-t by default, whatever RC_TEST_TMPDIR names else).
#     The code accepts "<root-basename>-" plus ANY non-empty tail: every
#     name under the root starts that way, so the tail is not checked.
#   - a direct subdir of it        -> "<hint>.XXXXXX-<subdir>" (or a caller's
#     own "$TMPDIR/<hint>-XXXXXX" template: "<hint>-XXXXXX-<subdir>")
#   - the macOS per-user temp dir fallback (.../T/tmp.XXXXXX) -> "T-tmp.XXXXXX"
# A PURE STRING predicate: no filesystem read, so a name accepted once is
# never refused later because a workspace was deleted. One input is read at
# call time: the <root-basename>- branch recomputes the root from
# RC_TEST_TMPDIR. A different root answers differently, but it also reads a
# different registry file (the registry path derives from the same root), so
# registration and sweep still agree for any one registry. Refuses empty, "null", any "/", a leading
# ".", and every name that fits none of the shapes.
# DELIBERATE: a test that registers a name of its own invention fails this
# guard and is refused rather than swept. That is the fail-safe direction —
# the cost is one cage the operator destroys by hand, against a class of bug
# whose last instance cost the human their own cage. A test that names its
# own cages uses the "rc-t-" prefix to stay sweepable
# (tests/spike-uuh9-port443.sh does, rip-cage-neol).
_scratch_cage_name_is_ours() {
  local _n="$1" _rb _head _rest _acc=""
  [[ -z "$_n" || "$_n" == "null" || "$_n" == */* || "$_n" == .* ]] && return 1
  case "$_n" in
    rc-t-?*|T-tmp.?*) return 0 ;;
  esac
  _rb=$(basename "$(_scratch_cage_root)")
  [[ -n "$_rb" && "$_n" == "${_rb}-"?* ]] && return 0
  # "<mktemp dir>-<subdir>": try each "-" split; the head must end in mktemp's
  # six-char suffix after a "." or "-".
  _rest="$_n"
  while [[ "$_rest" == *-* ]]; do
    _head="${_acc}${_rest%%-*}"
    _rest="${_rest#*-}"
    if [[ -n "$_rest" && "$_head" =~ [.-][A-Za-z0-9]{6}$ ]]; then
      return 0
    fi
    _acc="${_head}-"
  done
  return 1
}

# _scratch_cage_exists <name> — does this EXACT sandbox exist? `msb inspect`
# takes the one name it is given; nothing is listed, matched or expanded.
# rip-cage-p0hd: a timed-out inspect answers "exists" — unknown is never
# "gone", so the sweep keeps the registry line (its destroy then fails,
# bounded, and says so) instead of silently dropping the record.
_scratch_cage_exists() {
  local _rc=0
  _run_with_timeout "${RH_DAEMON_TIMEOUT:-10}" msb inspect "$1" --format json >/dev/null 2>&1 || _rc=$?
  [[ "$_rc" -eq 0 || "$_rc" -eq 124 ]]
}

# scratch_cage_sweep_registry — destroy the cages a killed run stranded.
#
# Per registry line:
#   - fails the prefix guard  -> REFUSED, named loudly on stderr, line KEPT
#     (a tampered registry must stay visible, not be quietly tidied away)
#   - owner still running      -> left alone, line KEPT, named on stderr
#     (rip-cage-95hi: another test on this host is using the cage or is about
#     to create it, so this is checked before existence)
#   - cage no longer exists   -> line dropped SILENTLY (the common case after
#     a clean run; warning about it would cry wolf every single run)
#   - cage exists             -> `rc destroy <exact name>`, named on
#     stderr; line dropped on success, KEPT on failure (it is still out there)
#
# Works from a snapshot and removes names one at a time, so a name another test
# registers while a destroy runs keeps its line.
#
# Never a gate: a sweep that cannot do its job costs hygiene, never a test
# result. Returns 0 unconditionally.
scratch_cage_sweep_registry() {
  local _rf _names _name _out _rc
  _rf=$(_scratch_cage_registry_path)
  [[ -f "$_rf" ]] || return 0
  # No msb means no way to tell a live cage from a stale line, and dropping
  # lines on that guess would throw away the record. Leave the file alone.
  command -v msb >/dev/null 2>&1 || return 0

  _names=$(cat "$_rf" 2>/dev/null) || return 0
  while IFS= read -r _name; do
    [[ -z "$_name" ]] && continue
    if ! _scratch_cage_name_is_ours "$_name"; then
      echo "_scratch-cage-lib.sh: REFUSING to sweep '${_name}' -- not a name this harness creates; the registry has been corrupted, hand-edited, or written by an older checkout. Line kept for inspection; destroy it yourself if you mean to." >&2
      continue
    fi
    if _scratch_cage_owner_alive "$_name"; then
      echo "_scratch-cage-lib.sh: leaving scratch cage '${_name}' alone: the test that registered it is still running" >&2
      continue
    fi
    if ! _scratch_cage_exists "$_name"; then
      _scratch_cage_registry_remove "$_name"
      continue
    fi
    # `|| _rc=$?` rather than a bare `_rc=$?` on the next line: this function's
    # one caller, tests/run-host.sh, runs under `set -e`, where a plain failing
    # assignment would kill the whole suite over a cleanup miss.
    _rc=0
    _out=$("$_SCRATCH_CAGE_RC" destroy "$_name" 2>&1) || _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
      echo "_scratch-cage-lib.sh: WARNING: failed to sweep stranded scratch cage '${_name}' (exit ${_rc}): ${_out}" >&2
    else
      _scratch_cage_registry_remove "$_name"
      echo "_scratch-cage-lib.sh: swept stranded scratch cage from an earlier run: ${_name}" >&2
    fi
  done <<<"$_names"
  return 0
}

# Track whether the combined trap has already been installed (idempotent).
_SCRATCH_CAGE_TRAP_ARMED=0

# _scratch_cage_cleanup — iterates _SCRATCH_CAGE_NAMES and destroys each.
# Preserves $? across the handler so the test's real exit status is not
# altered. rip-cage-54q3 SEAM 2: a failed destroy is never swallowed silently
# (a leak must not look like a clean run) — capture its exit status and
# output, name the cage and quote the output in ONE line on stderr, and count
# failures for a trailing summary line. This is a REPORT, not a gate: even
# when every destroy fails, the function still returns the caller's real
# entry $? (ADR-001 D1 — cleanup never masks the test's result).
_scratch_cage_cleanup() {
  local _exit_status=$?
  local _name _out _rc
  local _failures=0
  for _name in "${_SCRATCH_CAGE_NAMES[@]+"${_SCRATCH_CAGE_NAMES[@]}"}"; do
    # `|| _rc=$?`, not `_rc=$?` on the next line: this trap can run under the
    # test's `set -e`, where a failing assignment ends it (rip-cage-b8kd.64).
    _rc=0
    _out=$("$_SCRATCH_CAGE_RC" destroy "$_name" 2>&1) || _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
      echo "_scratch-cage-lib.sh: WARNING: failed to destroy scratch cage '${_name}' (exit ${_rc}): ${_out}" >&2
      _failures=$((_failures + 1))
    else
      # Destroyed: it is no longer a live cage this harness owns, so drop it
      # from the persisted registry (rip-cage-sygz.2). A failed destroy keeps
      # its line — the cage is still out there.
      _scratch_cage_registry_remove "$_name"
    fi
  done
  if [[ "$_failures" -gt 0 ]]; then
    echo "_scratch-cage-lib.sh: WARNING: ${_failures} scratch cage(s) failed to destroy -- see warning(s) above (this cage will leak until destroyed manually)" >&2
  fi
  return "$_exit_status"
}

# scratch_cage_register <container-name>
# Append the container name to the list. On first call, compose and install the
# EXIT/INT/TERM trap.
scratch_cage_register() {
  local _cname="$1"
  local _caller="${BASH_SOURCE[1]:-$0}"
  if [[ -z "$_cname" || "$_cname" == "null" ]]; then
    echo "_scratch-cage-lib.sh: ERROR: ${_caller} called scratch_cage_register with an empty/null cage name ('${_cname}') -- a failed name read (jq null?); nothing registered, this cage will not be cleaned up" >&2
    return 1
  fi

  _SCRATCH_CAGE_NAMES+=("$_cname")
  # rip-cage-znws: fail at the source. A name the sweep would refuse is not
  # persisted (the in-process array above still tracks it, so the exit trap
  # still destroys it); the caller is named so the test can be fixed.
  if _scratch_cage_name_is_ours "$_cname"; then
    _scratch_cage_registry_add "$_cname"
  else
    # mktemp-ok(rip-cage-znws): the XXXXXX-<subdir> below is prose naming a cage-name shape, not a mktemp template.
    echo "_scratch-cage-lib.sh: ERROR: ${_caller} registered cage '${_cname}', which is not a harness scratch name (rc-t-* / <root-basename>-<anything> for a bare mktemp dir, <hint>.XXXXXX-<subdir>, <hint>-XXXXXX-<subdir>, or T-tmp.*); NOT persisted to the registry, so a SIGKILL cannot be recovered for it. Hand rc up a _host_scratch_mktemp_d dir (tests/_host-sandbox-lib.sh) or a direct subdir of one — not a deeper path, and not a name of your own." >&2
  fi

  if [[ "$_SCRATCH_CAGE_TRAP_ARMED" -eq 1 ]]; then
    return 0
  fi
  _SCRATCH_CAGE_TRAP_ARMED=1

  # Capture any pre-existing EXIT/INT/TERM trap body.
  # `trap -p SIG` emits: trap -- 'BODY' SIG
  # When no trap is set, it emits nothing. Extract only the body (the quoted string).
  # bash prints INT and TERM as SIGINT / SIGTERM, so those patterns take an
  # optional SIG prefix: anchored on ' INT$' alone they never matched, and a
  # prior INT/TERM body was silently replaced (rip-cage-b8kd.64).
  local _prior_exit _prior_int _prior_term
  _prior_exit=$(trap -p EXIT 2>/dev/null | sed -n "s/^trap -- '\\(.*\\)' EXIT$/\\1/p" || true)
  _prior_int=$(trap -p INT 2>/dev/null | sed -n "s/^trap -- '\\(.*\\)' \\(SIG\\)\\{0,1\\}INT$/\\1/p" || true)
  _prior_term=$(trap -p TERM 2>/dev/null | sed -n "s/^trap -- '\\(.*\\)' \\(SIG\\)\\{0,1\\}TERM$/\\1/p" || true)

  # Install combined EXIT handler. rip-cage-54q3 SEAM 1: the scratch cleanup
  # (cage destroy) must run BEFORE the prior trap body, not after — a prior
  # body that deletes the test's own mktemp workspace must never get a chance
  # to run while the cage it backs is still up (that race is exactly how
  # 54q3's dead-virtiofs-mount leak happened). $?-preservation is unaffected
  # by this reordering: bash restores the pre-trap exit status once the whole
  # composed trap command finishes, regardless of what runs inside it or in
  # which order (verified empirically under this fix — see ship-record).
  # `_scratch_cage_cleanup && :` (rip-cage-b8kd.64): the cleanup returns the
  # entry $?, and when the test runs under `set -e` a non-zero return there
  # aborted the trap before the prior body or the INT/TERM `exit`. A command
  # left of `&&` is exempt from errexit, so the call completes and $? still
  # reaches the prior body unchanged.
  if [[ -n "$_prior_exit" ]]; then
    # shellcheck disable=SC2064
    trap "_scratch_cage_cleanup && :; ${_prior_exit}" EXIT
  else
    trap '_scratch_cage_cleanup && :' EXIT
  fi

  # Install combined INT/TERM handlers (same ordering rationale as EXIT
  # above). An interrupt ENDS the test (rip-cage-b8kd.29): returning would
  # resume it against the cages just destroyed. The names are cleared first so
  # the EXIT trap that `exit` fires does not destroy them a second time and
  # warn about each doomed retry; it still runs any prior EXIT body.
  if [[ -n "$_prior_int" ]]; then
    # shellcheck disable=SC2064
    trap "_scratch_cage_cleanup && :; ${_prior_int}; _SCRATCH_CAGE_NAMES=(); exit 130" INT
  else
    trap '_scratch_cage_cleanup && :; _SCRATCH_CAGE_NAMES=(); exit 130' INT
  fi
  if [[ -n "$_prior_term" ]]; then
    # shellcheck disable=SC2064
    trap "_scratch_cage_cleanup && :; ${_prior_term}; _SCRATCH_CAGE_NAMES=(); exit 143" TERM
  else
    trap '_scratch_cage_cleanup && :; _SCRATCH_CAGE_NAMES=(); exit 143' TERM
  fi
}

# scratch_cage_deregister <container-name> — hand back a cage this test has
# ALREADY destroyed itself (rip-cage-sygz.7). Drops every array entry and the
# registry line equal to <name>, so the exit trap neither destroys it a second
# time nor reports that second, doomed destroy as a leak. Call it only after
# your own destroy SUCCEEDED: a cage nobody destroyed stays registered, and the
# trap's loud warning for it is the point (rip-cage-54q3 SEAM 2). There is no
# existence probe here or in the trap, deliberately — that naive fix silenced
# the loud-report contract test (bead notes, 2026-09-17).
scratch_cage_deregister() {
  local _cname="$1" _n
  local _keep=()
  for _n in "${_SCRATCH_CAGE_NAMES[@]+"${_SCRATCH_CAGE_NAMES[@]}"}"; do
    [[ "$_n" == "$_cname" ]] || _keep+=("$_n")
  done
  _SCRATCH_CAGE_NAMES=("${_keep[@]+"${_keep[@]}"}")
  _scratch_cage_registry_remove "$_cname"
  return 0
}

# scratch_image_is_production <image-ref> — true when <image-ref> names the
# operator's production image, rip-cage:latest, in ANY spelling
# (rip-cage-b8kd.44): the registry/namespace prefix is stripped and a missing
# tag defaults to :latest, so rip-cage, docker.io/library/rip-cage:latest and
# localhost/rip-cage:latest all match. Stripping every prefix also refuses
# <someone>/rip-cage:latest — the fail-safe direction for a refusal. A pure
# string test: no docker or msb read, so a guard can call it before any boot.
scratch_image_is_production() {
  local _n="${1##*/}"
  [[ "$_n" == *:* ]] || _n="${_n}:latest"
  [[ "$_n" == "rip-cage:latest" ]]
}

# scratch_image_list_leftovers — name every rip-cage-x-* image in msb's cache
# on ONE stderr line (rip-cage-sygz.7.7). Suites build their scratch images
# under that prefix and reap them in their own traps, so a killed run strands
# them as it strands cages. READ-ONLY, deliberately: it ENUMERATES, so by
# neu7.9's rule it may never feed a removal; an operator decides. Matches the
# reference with any registry prefix stripped. Silent when nothing matches or
# msb is absent; returns 0 always (a report, never a gate).
scratch_image_list_leftovers() {
  command -v msb >/dev/null 2>&1 || return 0
  local _ref _found=""
  while IFS= read -r _ref; do
    [[ "${_ref##*/}" == rip-cage-x-* ]] && _found="${_found} ${_ref}"
  done < <(_run_with_timeout "${RH_DAEMON_TIMEOUT:-10}" msb image ls -q 2>/dev/null || true)
  if [[ -n "$_found" ]]; then
    echo "WARNING: leftover scratch image(s) in msb's cache:${_found} -- this runner will NOT remove them; if stale: msb image remove <ref>" >&2
  fi
  return 0
}

# _warn_leftover_scratch_cages -- name every cage whose workspace sits under a
# temp root, with the rc destroy line a human can run. READ-ONLY
# (rip-cage-neu7.9): it ENUMERATES, so it may never destroy; a cage this
# harness did not create stays out of reach of any destroy call.
#
# The label rc.source.path was realpath-resolved when the cage was created, so
# the temp root is resolved before the compare and the label is NOT: the
# workspace may already be deleted, and BSD realpath returns nothing for a
# missing path. The literals cover macOS, where $TMPDIR has several spellings.
# `msb list --label` matches only KEY=VALUE, hence one inspect per sandbox.
_warn_leftover_scratch_cages() {
  if ! command -v msb >/dev/null 2>&1; then
    return 0
  fi
  local _cname _raw_sp _root _json _rc=0 _bound="${RH_DAEMON_TIMEOUT:-10}"
  local _roots=("/private/var/folders" "/tmp" "/private/tmp")
  _root=$(realpath "${TMPDIR:-/tmp}" 2>/dev/null || true)
  [[ -n "$_root" ]] && _roots+=("$_root")
  _json=$(_run_with_timeout "$_bound" msb list --format json 2>/dev/null) || _rc=$?
  if [[ "$_rc" -eq 124 ]]; then
    echo "WARNING: msb did not answer within ${_bound}s (msb list); leftover-scratch-cage check skipped -- the msb daemon may be wedged." >&2
    return 0
  fi
  for _cname in $(printf '%s' "$_json" | jq -r '.[].name' 2>/dev/null || true); do
    _rc=0
    _json=$(_run_with_timeout "$_bound" msb inspect "$_cname" --format json 2>/dev/null) || _rc=$?
    if [[ "$_rc" -eq 124 ]]; then
      echo "WARNING: msb did not answer within ${_bound}s (msb inspect ${_cname}); leftover-scratch-cage check stopped -- the msb daemon may be wedged." >&2
      return 0
    fi
    _raw_sp=$(printf '%s' "$_json" | jq -r '.config.labels["rc.source.path"] // empty' 2>/dev/null || true)
    [[ -z "$_raw_sp" ]] && continue
    for _root in "${_roots[@]}"; do
      if [[ "$_raw_sp" == "${_root}"/* || "$_raw_sp" == "${_root}" ]]; then
        echo "WARNING: leftover scratch cage detected: ${_cname} (source path: ${_raw_sp})" >&2
        echo "  This test runner did not create it this run and will NOT destroy it." >&2
        echo "  If it is stale debris, clean it up yourself: rc destroy ${_cname}" >&2
        break
      fi
    done
  done
}

#!/usr/bin/env bash
# tests/golden-master/lib/sandbox.sh — shared fixture-tree + sandbox-env
# machinery for the rc golden-master harness (rip-cage-9oyh §1).
#
# Mirrors tests/run-host.sh's driver-level sandbox idiom (XDG_CONFIG_HOME
# pointing at a fixture config dir) and the
# per-test HOME/XDG_CONFIG_HOME sandbox used throughout
# tests/test-credential-mounts.sh and tests/test-image-drift-resume.sh.
#
# Fixed scratch root (NOT mktemp): a golden master must be byte-identical
# across repeated runs; mktemp's randomized suffix (and macOS's randomized
# /var/folders/<rand> TMPDIR) would inject nondeterminism into every path
# reference before the scrub even runs. A FIXED, repo-external directory
# name is reset (rm -rf; mkdir -p) at the start of every capture.sh
# invocation instead.
#
# Sourced by capture.sh and by the harness's other host-side test scripts
# that want the same fixture idiom (§3(i)/§3(iii)/§3(vi) seam tests, §4
# gap-fill tests).
set -u

GM_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GM_DIR="$(cd "${GM_LIB_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${GM_DIR}/../.." && pwd)"
RC="${REPO_ROOT}/rc"
GM_FAKEBIN="${GM_LIB_DIR}/fake-bin"
# rip-cage-n7kw.16.3: the fake docker serves the stock image's boot descriptor, so
# rc reads the state dirs it declares (tools[].state) as it would on a real host.
# That is the COMPOSED default descriptor (floor + claude + pi fragments; the floor
# file names no tool, rip-cage-n7kw.11.6). gm_sandbox_reset writes it inside
# GM_ROOT after each wipe, so it lives and dies with the fixture tree (every
# cleanup path already removes GM_ROOT). A caller-set value wins and is left alone.
# shellcheck source=tests/_default-descriptor.sh
source "${REPO_ROOT}/tests/_default-descriptor.sh"
if [[ -z "${GM_DOCKER_BOOT_DESCRIPTOR_FILE:-}" ]]; then
  _GM_COMPOSE_DESCRIPTOR=1
fi

# Fixed (non-mktemp, non-random) scratch-root NAME, but per-PROCESS-unique
# scratch-root PATH: the default fallback nests the fixed leaf directory
# name "rc-golden-master-root" under a $$-tagged parent
# (rc-golden-master-root.$$/), computed ONCE here at source-time (module
# load), not inside gm_sandbox_reset -- every case within one invocation
# still shares the same root; only cross-process invocations differ
# (rip-cage-6qxs: a shared, unlocked GM_ROOT let any two overlapping
# sandbox-sourcing processes rm -rf/mkdir-race each other's fixtures).
#
# The leaf basename is kept EXACTLY "rc-golden-master-root" (not
# "rc-golden-master-root.$$") deliberately: `container_name()`
# (cli/lib/container.sh) derives container names from
# basename(dirname(path))-basename(path) alone, discarding the rest of the
# path -- so the workspace's container name embeds GM_ROOT's bare basename
# literally, UNSCRUBBED (scrub.sh's gm_scrub_root_script only scrubs
# full-path occurrences of GM_ROOT, not this standalone token; see
# up_dry_run_json_* snapshots, which hardcode
# "rc-golden-master-root-workspace"). Tagging the basename itself with $$
# would vary that literal every run and break golden-master byte-
# determinism; nesting under a $$-tagged PARENT keeps the full path
# per-process-unique (so gm_sandbox_reset's rm -rf never collides across
# processes) while the basename-derived container name stays byte-for-byte
# identical to the recorded baseline. mktemp's randomized suffix (and
# macOS's randomized /var/folders/<rand> TMPDIR) is intentionally NOT used
# for the same reason a fixed name was originally chosen: it would inject
# nondeterminism into every path reference before the scrub even runs
# (full-path occurrences ARE scrubbed, so this is about full-path
# CONTENT-derived tokens like the container name, not the scrub itself).
#
# Override via GM_ROOT_OVERRIDE for the two-directional self-check driver,
# which needs TWO independent scratch roots (one per run) so the second
# run's fixture writes cannot mask a scrub gap in the first run's captured
# paths.
GM_ROOT="${GM_ROOT_OVERRIDE:-${TMPDIR:-/tmp}/rc-golden-master-root.$$/rc-golden-master-root}"
GM_ROOT="${GM_ROOT%/}"

GM_HOME="${GM_ROOT}/home"
GM_XDG="${GM_HOME}/.config"
GM_WS="${GM_ROOT}/workspace"

# gm_sandbox_cleanup — remove this process's scratch tree at exit (rip-cage-b8kd.67).
# Removes the whole $$-tagged PARENT of GM_ROOT, but only when GM_ROOT is the
# default per-process path this file computed; a GM_ROOT_OVERRIDE root belongs
# to the caller, who removes it. Safe to call twice or with nothing created.
# Callers: `trap gm_sandbox_cleanup EXIT` (or call it from their own cleanup).
gm_sandbox_cleanup() {
  [[ -z "${GM_ROOT_OVERRIDE:-}" ]] || return 0
  rm -rf "${TMPDIR:-/tmp}/rc-golden-master-root.$$"
}

# gm_sandbox_reset — wipe and recreate the fixture tree: global config
# (denylist floor, matches tests/run-host.sh driver fixture), an empty
# host config dir, and a bare workspace directory with no
# .rip-cage.yaml (each case seeds project-level fixtures itself as needed).
gm_sandbox_reset() {
  rm -rf "$GM_ROOT"
  mkdir -p "${GM_XDG}/rip-cage"
  mkdir -p "$GM_WS"
  if [[ -n "${_GM_COMPOSE_DESCRIPTOR:-}" ]]; then
    GM_DOCKER_BOOT_DESCRIPTOR_FILE="${GM_ROOT}/.gm-default-boot.json"
    rc_default_descriptor "$GM_DOCKER_BOOT_DESCRIPTOR_FILE" || return 1
  fi

  # The cage config `rc up` launches from (ADR-031 D2, rip-cage-ely4.9).
  # Without it every up-* case records a CAGE_CONFIG_MISSING refusal instead of
  # the plan it exists to pin -- that would be a golden master of the fixture
  # being wrong, not of rc's behaviour, and re-recording it would bless a
  # broken baseline.
  #
  # It lands at the DEFAULT path rc resolves (projects/<cage-name>.yaml) rather
  # than via RC_CAGE_CONF, so these cases exercise the resolution order an
  # operator actually gets. The retired global config.yaml is gone from this
  # fixture with the schema that defined it.
  #
  # Outside the workspace it mounts: rc refuses a config that resolves inside a
  # tree that same config mounts (ADR-031 D5(a)). It carries the template's
  # Claude-session lines and its pi-sessions line (rip-cage-78m3), which the
  # config owns since rip-cage-mxr8.
  mkdir -p "${GM_XDG}/rip-cage/projects"
  cat > "${GM_XDG}/rip-cage/projects/$(basename "$GM_ROOT")-workspace.yaml" <<YAML
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${GM_WS}:/workspace"
  - "${GM_HOME}/.claude/projects/$(printf '%s' "$GM_WS" | tr -c 'A-Za-z0-9' '-'):/home/agent/.claude/projects/$(printf '%s' "$GM_WS" | tr -c 'A-Za-z0-9' '-')"
  - "${GM_HOME}/.claude/sessions/gm:/home/agent/.claude/sessions"
  - "${GM_HOME}/.pi/agent/sessions/--$(printf '%s' "${GM_WS#/}" | tr '/' '-')--:/home/agent/.pi/agent/sessions/--workspace--"
network:
  policy: none
  strict: false
  allow:
    - "api.anthropic.com:tcp:443"
YAML
}

# gm_capture VERB [ARGS...] — invoke the real `rc` under the sandbox env +
# content-keyed docker/uname shims, writing stdout/stderr/exit into
# GM_OUT/GM_ERR/GM_EXIT (globals, overwritten each call). stdin is /dev/null.
GM_OUT="" GM_ERR="" GM_EXIT=0
gm_capture() {
  local _outfile _errfile
  _outfile=$(mktemp) _errfile=$(mktemp)
  local -a _env=(
    "PATH=${GM_FAKEBIN}:${PATH}"
    "HOME=${GM_HOME}"
    "XDG_CONFIG_HOME=${GM_XDG}"
    "TERM=dumb"
    # rip-cage-qt4k: pin LC_ALL=C for cross-machine collation determinism.
    # gm_capture launches the child `rc` with plain `env` (NOT env -i), so it
    # inherits the invoking shell's locale (LANG/LC_ALL/LC_COLLATE). rc's
    # allowlist path (_allowlist_read_observed_hosts, cli/allowlist.sh) pipes
    # through `sort -u`, whose ordering is locale-collation-dependent, so a
    # non-C ambient locale (e.g. a CI runner vs a laptop) could yield a
    # different byte order and break golden-master byte-identity across
    # machines. LC_ALL=C dominates LANG and every other LC_* (incl.
    # LC_COLLATE), and comes AFTER any inherited value in env's left-to-right
    # arg processing, so it wins over whatever the caller's shell exported.
    # Latent today (no GM case exercises the sort -u path yet) but pinned
    # ahead of the msb migration running the net on a different-locale runner.
    "LC_ALL=C"
  )
  # rip-cage-9odv: namespace-scoped hermeticity. gm_capture launches the
  # child `rc` with plain `env` (whitelist-APPEND, not clean-slate `env -i`)
  # so it inherits the calling process's FULL environment. That's fine for
  # most vars (e.g. tests/run-host.sh's own driver fixture legitimately
  # wants ambient ordinary vars to pass through), but it means an ambient
  # RC_CAGE_CONF/etc silently overrides the config golden-master cases
  # resolve against -- capture.sh --check was 55/55 standalone but red
  # inside the full run-host.sh suite. Explicitly `-u` every
  # currently-exported RC_*/RIP_CAGE_* var before the _env assignments
  # below: `env` processes args left-to-right, so a later explicit VAR=...
  # in _env still wins over an earlier `-u VAR` here.
  # Deliberately NOT a full env -i clean-slate: that would also strip
  # LANG/LC_ALL and other base vars `rc` may read, risking collation drift
  # and colliding with the separate LC_ALL=C pin (rip-cage-qt4k). Scoped to
  # this one namespace so it closes the whole RC_*/RIP_CAGE_* leak class
  # without touching locale. GM_DOCKER_* (forwarded below) is a DIFFERENT,
  # deliberately-forwarded namespace (shim knobs) -- left untouched.
  # BD_NO_HOOKS too: rc up warns when it is off, so the snapshots would differ
  # on a host that sets it, as rc tells operators to (rip-cage-p4ss.14).
  local -a _env_unset=(-u BD_NO_HOOKS)
  local _leak_var
  for _leak_var in $(compgen -e 2>/dev/null | grep -E '^(RC_|RIP_CAGE_)' || true); do
    _env_unset+=(-u "$_leak_var")
  done
  # Forward every currently-set GM_DOCKER_*/GM_MSB_* configuration var to
  # the child (the fake docker/msb shims read these directly -- rip-cage-
  # 5iti, S10: fake-bin/msb reuses the GM_DOCKER_* vocabulary for inspect
  # state/labels, but its own create-capture knobs are GM_MSB_*). A single
  # generic loop per prefix (rather than one hardcoded line per var) so a
  # new shim knob never needs a matching edit here.
  local _gm_var
  for _gm_var in $(compgen -v GM_DOCKER_ 2>/dev/null || true) $(compgen -v GM_MSB_ 2>/dev/null || true); do
    _env+=("${_gm_var}=${!_gm_var}")
  done

  set +e
  # ${_env_unset[@]+...}: expand to nothing when _env_unset is empty (clean
  # env, no ambient RC_*/RIP_CAGE_*) WITHOUT tripping `set -u` on bash 3.2
  # (macOS /bin/bash), where a bare "${empty[@]}" is an unbound-variable error.
  env ${_env_unset[@]+"${_env_unset[@]}"} "${_env[@]}" "$RC" "$@" >"$_outfile" 2>"$_errfile" < /dev/null
  # shellcheck disable=SC2034  # result channel, read by the sourcing script
  GM_EXIT=$?
  set -e 2>/dev/null || true
  set +e
  # shellcheck disable=SC2034  # result channel, read by the sourcing script
  GM_OUT=$(cat "$_outfile")
  # shellcheck disable=SC2034  # result channel, read by the sourcing script
  GM_ERR=$(cat "$_errfile")
  rm -f "$_outfile" "$_errfile"
}

# gm_read_version — RC_VERSION exactly as `rc` itself resolves it (reads
# ${SCRIPT_DIR}/VERSION), for shim/env vars that must match the real value.
gm_read_version() {
  cat "${REPO_ROOT}/VERSION" 2>/dev/null || echo "unknown"
}

# gm_ws_realpath — the OS-resolved absolute path of the fixture workspace
# (macOS /tmp -> /private/tmp symlink means the raw $GM_WS string is not
# what `rc` itself reports/compares once it realpath()s the path arg).
gm_ws_realpath() {
  (cd "$GM_WS" && pwd -P)
}

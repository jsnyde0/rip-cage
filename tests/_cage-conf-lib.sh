#!/usr/bin/env bash
# tests/_cage-conf-lib.sh -- give a scratch project a native msb cage config.
#
# WHY EVERY `rc up` TEST NEEDS THIS NOW. Since ADR-031 D2 (rip-cage-ely4.9),
# `rc up` launches from one native microsandbox `--conf` file per project and
# refuses, before any msb call, when it cannot find one. There is deliberately
# no implicit default cage and rc never writes the file itself -- composing it
# is the operator's job (ADR-005 D12: rc owns the mechanical seams, not the
# composition). So a test pointing `rc up` at a fresh mktemp directory gets a
# CAGE_CONFIG_MISSING refusal rather than whatever it meant to assert.
#
# Usage, from any test:
#   source "${SCRIPT_DIR}/_cage-conf-lib.sh"
#   CONF=$(cage_conf_for "$TEST_DIR")            # default image
#   CONF=$(cage_conf_for "$TEST_DIR" "$MY_TAG")  # stub/fixture image
#   RC_CAGE_CONF="$CONF" "$RC" up --dry-run "$TEST_DIR"
#
# THE CONFIG IS WRITTEN OUTSIDE THE PROJECT, DELIBERATELY. rc refuses a config
# that resolves inside a tree that same config mounts (ADR-031 D5(a)) -- an
# agent inside the cage could otherwise edit the file deciding what the next
# cage mounts. A fixture written into the project would be refused before the
# test reached its own subject.

# CLEANUP (rip-cage-b8kd.59). cage_conf_for writes beside the project, and the
# project is usually a bare mktemp dir directly under TMPDIR, so the config
# lands directly in TMPDIR where no caller's workspace cleanup reaches it.
# An EXIT trap cannot own this: cage_conf_for runs inside $(...) in nearly
# every caller (a subshell's trap dies with the subshell), and nearly every
# caller installs its own `trap cleanup EXIT` AFTER sourcing this file, which
# would replace ours. So ownership is by PROCESS: each config path is appended
# to a registry file, and a detached watcher removes the registered files once
# the sourcing script's shell has exited, however it exited and whatever traps
# it set (removal lags the exit by up to ~1s). The watcher is disowned (a
# caller's bare `wait` does not block on it) and holds no inherited fds (a
# caller piping this script's output does not hang on it).
_CAGE_CONF_OWNER_PID=$$
_CAGE_CONF_REGISTRY="${TMPDIR:-/tmp}/.rc-cage-conf-reg.$$"
if [[ -z "${_CAGE_CONF_WATCHER_STARTED:-}" ]]; then
  _CAGE_CONF_WATCHER_STARTED=1
  : > "$_CAGE_CONF_REGISTRY"
  (
    while kill -0 "$_CAGE_CONF_OWNER_PID" 2>/dev/null; do sleep 1; done
    while IFS= read -r _f; do rm -f -- "$_f"; done < "$_CAGE_CONF_REGISTRY"
    rm -f -- "$_CAGE_CONF_REGISTRY"
  ) </dev/null >/dev/null 2>&1 &
  disown $! 2>/dev/null || true
fi

# _cage_conf_claude_session_lines PROJECT-DIR CAGE-NAME
#
# Echo the template's Claude-session mount lines and its pi-sessions line, filled the way the
# cage-config skill fills them (ADR-027 D5, rip-cage-p4ss.7): the cage's own
# ~/.claude/projects/<project key> (the key is PROJECT-DIR with / and . as -,
# as the claude recipe's hook computes it) and a per-cage ~/.claude/sessions/<name>.
# Since rip-cage-mxr8 the config owns them and rc appends neither, so a fixture
# without them boots a cage whose sessions do not persist, and every rc up on
# it warns. rc up creates both host directories before msb create when the
# image declares those dirs (tools[].state, rip-cage-n7kw.16.3); a fixture image
# may declare nothing, so this also creates them, as a host that has run Claude
# already has them (the pre-create itself: tests/test-state-seam.sh). Reads $HOME
# at call time: a suite that sandboxes HOME per cage calls the generator with
# that HOME set. No line mounts the host ~/.claude.json: rc up refuses it
# (rip-cage-p4ss.8).
_cage_conf_claude_session_lines() {
  local _home _key
  _home=$(cd "$HOME" 2>/dev/null && pwd -P) || _home="$HOME"
  _key=$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-')
  printf '  - "%s/.claude/projects/%s:/home/agent/.claude/projects/%s"\n' "$_home" "$_key" "$_key"
  printf '  - "%s/.claude/sessions/%s:/home/agent/.claude/sessions"\n' "$_home" "$2"
  mkdir -p "${_home}/.claude/projects/${_key}" "${_home}/.claude/sessions/$2" 2>/dev/null || true
  # The template's pi sessions line (rip-cage-78m3): the stock image declares
  # ~/.pi/agent/sessions as state. Its host side is a scratch dir beside the
  # project, never under the real ~/.pi (tests/test-real-home-pi-write-guard.sh):
  # no fixture here exercises pi, only the guest path matters.
  local _pisrc
  _pisrc="$(dirname "$1")/.rc-test-pi-sessions-$(basename "$1")"
  printf '  - "%s:/home/agent/.pi/agent/sessions/--workspace--"\n' "$_pisrc"
  mkdir -p "$_pisrc" 2>/dev/null || true
}

# cage_conf_for <project-dir> [image-ref] [host ...]
#
# Write a minimal-but-real cage config for PROJECT-DIR and echo its path.
# Minimal-but-real matters: it carries the four things every cage needs (an
# image, a workspace mount, a working directory, a default-deny egress policy
# with one allowed host) so a test asserting on the launch argv sees a
# representative one, not a degenerate one. It also carries the template's
# narrowed Claude session mounts (_cage_conf_claude_session_lines) and, like the shipped
# template, no host-Claude-config mount (rip-cage-p4ss.8).
#
# HOSTS are bare domains, one `<host>:tcp:443` network.allow line each, same as
# cage_conf_install's tail. A case whose cage must REACH something (a toolchain
# download, a package registry) passes them here (rip-cage-ely4.7.11). Egress is
# default-deny at the VM boundary and this config is the only thing that opens
# it (ADR-031 D2), so a case that skips this fails on a DNS deny rather than on
# its own subject. Default when none are passed: api.anthropic.com alone.
# Both helpers write `strict: false`: they bind no secret, and msb 0.7.3+
# defaults strict to true, which then fails every hostname-allowed HTTPS call
# (rip-cage-q146). The shipped template binds CCTOK and leaves strict at the
# default; tests/test-auth-secret-live.sh E1-E2 cover that shape.
# Pass "" for IMAGE-REF to take the default image and still supply hosts.
cage_conf_for() {
  local _proj
  # RESOLVE the project path before writing it into a mount line. msb does not
  # follow a host-side symlink in a bind source, and on macOS $TMPDIR lives
  # under /var, which IS a symlink to /private/var — an unresolved path boots
  # to "mount ...: Not a directory (os error 20)" (measured, msb 0.6.18, spike
  # rip-cage-ely4.16). The shipped template says the same thing to operators.
  _proj=$(cd "$1" 2>/dev/null && pwd -P) || _proj="$1"
  local _image="${2:-}"
  [[ -n "$_image" ]] || _image="rip-cage:latest"
  # bash 3.2: `shift 2` fails outright when fewer than 2 args were passed, so
  # only shift what is there before collecting the variadic host list.
  if [[ "$#" -ge 2 ]]; then shift 2; else shift "$#"; fi
  local -a _hosts=("${@:-}")
  [[ "$#" -gt 0 ]] || _hosts=("api.anthropic.com")

  # WHERE this lands is load-bearing for two separate reasons.
  #
  # Beside the project, never inside it: rc refuses a config that resolves
  # inside a tree that same config mounts (ADR-031 D5(a)), so a fixture written
  # into the workspace would be refused before the test reached its subject.
  #
  # Beside the project, never in a fresh mktemp dir: the config path appears IN
  # the launch argv, and suites that assert argv determinism scrub volatile
  # paths relative to their own sandbox root (test-up-run-args-e2e E4). A path
  # under TMPDIR sits outside that root, survives scrubbing, and makes every
  # run differ on a path the caller never chose. The project's parent is inside
  # the sandbox, so the existing scrubber handles it.
  local _conf
  _conf="$(dirname "$_proj")/.rc-test-cage-$(basename "$_proj").yaml"
  printf '%s\n' "$_conf" >> "$_CAGE_CONF_REGISTRY"

  cat > "$_conf" <<CAGE_CONF
image: ${_image}
workdir: /workspace
mounts:
  - "${_proj}:/workspace"
$(_cage_conf_claude_session_lines "$_proj" "$(basename "$_proj")")
network:
  policy: none
  strict: false
  allow:
CAGE_CONF
  local _h
  for _h in "${_hosts[@]}"; do
    printf '    - "%s:tcp:443"\n' "$_h" >> "$_conf"
  done

  printf '%s\n' "$_conf"
}

# cage_conf_install <project-dir> <xdg-config-home> [image-ref] [host ...]
#
# Write the cage config at the DEFAULT path rc resolves —
# <xdg>/rip-cage/projects/<cage-name>.yaml — and echo it.
#
# Use this instead of cage_conf_for when a test drives verbs OTHER than
# `rc up <path>`: `rc reload <cage>` takes a cage NAME, recreates through
# cmd_up, and has no workspace argument to derive a config from. Seeding the
# default path is what makes every verb in a suite find the same config
# without threading RC_CAGE_CONF through each call.
#
# HOSTS are the bare domains that become `network.allow` entries, one
# `<host>:tcp:443` line each. Default: the single host cage_conf_for writes.
# A suite that ASSERTS on the resulting rule count passes its own list here so
# the count under test is one the fixture chose, not a helper default it would
# still observe with the config ignored entirely (rip-cage-jgz2). Pass "" for
# IMAGE-REF to take the default image and still supply hosts.
#
# The cage name is derived by rc's own container_name(), not reimplemented
# here — a second copy of that rule would drift from the first.
cage_conf_install() {
  local _projarg="$1" _xdg="$2" _image="${3:-}"
  local _proj _name _dir _conf
  [[ -n "$_image" ]] || _image="rip-cage:latest"
  # bash 3.2: `shift 3` fails outright when fewer than 3 args were passed, so
  # only shift what is there before collecting the variadic host list.
  if [[ "$#" -ge 3 ]]; then shift 3; else shift "$#"; fi
  local -a _hosts=("${@:-}")
  [[ "$#" -gt 0 ]] || _hosts=("api.anthropic.com")
  # Same symlink resolution as cage_conf_for above, same reason.
  _proj=$(cd "$_projarg" 2>/dev/null && pwd -P) || _proj="$_projarg"

  _name=$(bash -c "source '${REPO_ROOT}/rc' 2>/dev/null; container_name '$_proj'") || return 1
  [[ -n "$_name" ]] || return 1

  _dir="${_xdg}/rip-cage/projects"
  mkdir -p "$_dir" || return 1
  _conf="${_dir}/${_name}.yaml"

  # The named volumes are declared here, not left out, because suites that use
  # this installer assert they SURVIVE a cold recreate (test-rc-reload L1).
  # They moved from generated rc flags into the config with rip-cage-ely4.9, so
  # a fixture config without them produces a cage with no persistent state and
  # the survival property becomes untestable — which is exactly how a real
  # operator config composed without these lines would behave.
  cat > "$_conf" <<CAGE_CONF
image: ${_image}
workdir: /workspace
mounts:
  - "${_proj}:/workspace"
  - named: "rc-state-${_name}"
    target: /home/agent/.claude-state
    create: ensure-exists
  - named: "rc-history-${_name}"
    target: /commandhistory
    create: ensure-exists
$(_cage_conf_claude_session_lines "$_proj" "$_name")
network:
  policy: none
  strict: false
  allow:
CAGE_CONF
  local _h
  for _h in "${_hosts[@]}"; do
    printf '    - "%s:tcp:443"\n' "$_h" >> "$_conf"
  done
  printf '%s\n' "$_conf"
}

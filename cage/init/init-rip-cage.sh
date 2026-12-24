#!/usr/bin/env bash
set -euo pipefail

# The in-cage egress-firewall CA-trust-env sourcing step (Phase 1 root init,
# init-firewall.sh's firewall-env file) retired with the deleted in-cage
# engine (ADR-029 D2) -- containment is msb's job now.

# --- Host-bridge probe (rip-cage-woox) --------------------------------------
# Extracted here, at the very top of the file before any side-effecting init
# work runs, so a host-side test can source ONLY the function definitions
# above the RC_INIT_LIB_ONLY guard (these two, plus the daemon block, which
# also precedes it) and unit-test the resolution order with a stubbed
# resolver -- without executing the rest
# of this script (floor probe, mise install, agent-tool bootstrap,
# etc.) on the bare host. Real invocation is unchanged in place further down
# (originally ADR-016 D2's "7a. Host-bridge preflight probe").
#
# _rc_host_bridge_resolves: thin wrapper around `getent hosts` so a test can
# redefine just this one function after sourcing to stub resolution, without
# touching _rc_probe_host_bridge's resolution-order logic.
_rc_host_bridge_resolves() {
  getent hosts "$1" >/dev/null 2>&1
}

# _rc_probe_host_bridge: resolves CAGE_HOST_ADDR. Prints the chosen address on
# stdout; sets _RC_HOST_BRIDGE_STATUS (preset / resolved / fallback-literal)
# as a side-channel global the caller reads to decide what to log. A pre-set
# $CAGE_HOST_ADDR (rc up already computed the right value -- _up_prepare_docker_mounts in cli/up.sh)
# is honored verbatim and never overwritten. Otherwise probes
# host.microsandbox.internal (the runtime is msb, not Docker -- ADR-029).
# NOTE (ADR-029 D6 + the 2026-07-09 spike): host.microsandbox.internal
# RESOLVES in the guest but is known to fake-accept TCP under msb on
# macOS/HVF -- resolvability is not reachability. Don't upgrade any message
# below (or elsewhere) to claim "reachable".
_rc_probe_host_bridge() {
  if [ -n "${CAGE_HOST_ADDR:-}" ]; then
    _RC_HOST_BRIDGE_STATUS="preset"
    printf '%s\n' "$CAGE_HOST_ADDR"
    return 0
  fi

  if _rc_host_bridge_resolves host.microsandbox.internal; then
    _RC_HOST_BRIDGE_STATUS="resolved"
    printf '%s\n' "host.microsandbox.internal"
    return 0
  fi

  _RC_HOST_BRIDGE_STATUS="fallback-literal"
  echo "[rip-cage] WARNING: no host bridge resolvable -- using literal 'host.microsandbox.internal' as fallback (host services will be unreachable)" >&2
  printf '%s\n' "host.microsandbox.internal"
}

# THE DAEMON BLOCK lives in daemon-lib.sh (rip-cage-sk79.5.4): init and the
# declared-user supervisor run-declared share one copy of it. Sourced above the
# RC_INIT_LIB_ONLY guard so a host test can drive it against a fake descriptor.
# The sibling copy is the repo checkout's (host tests); the baked image has
# none beside /usr/local/bin/init-rip-cage.sh, so a cage sources the root-owned,
# guard-pinned /usr/local/lib/rip-cage/daemon-lib.sh.
_rc_daemon_lib="${BASH_SOURCE[0]%/*}/daemon-lib.sh"
[ -f "$_rc_daemon_lib" ] || _rc_daemon_lib=/usr/local/lib/rip-cage/daemon-lib.sh
if [ ! -f "$_rc_daemon_lib" ]; then
  echo "[rip-cage] ERROR: ${_rc_daemon_lib} is missing; this image cannot start its boot descriptor's daemons. Rebuild it FROM the rip-cage base." >&2
  exit 1
fi
# shellcheck source=cage/init/daemon-lib.sh
. "$_rc_daemon_lib"
unset _rc_daemon_lib

# _rc_start_multiplexer <descriptor> <name>
# Section 11's body: start the RC_MULTIPLEXER-selected multiplexer's `start`
# hook. A multiplexer carrying `user` is rc up's launcher's to start after init
# (rip-cage-sk79 D1), so init only names it. An undeclared name, or a missing
# start or attach, fails the boot loud (ADR-001).
_rc_start_multiplexer() {
  local _desc="$1" _mux="$2" _entry="" _index _start _user
  if [ -f "$_desc" ]; then
    _entry=$(jq -c --arg n "$_mux" '((.multiplexers // []) | map(select(.name == $n)) | first) // empty' "$_desc" 2>/dev/null || echo "")
  fi
  if [ -z "$_entry" ]; then
    echo "[rip-cage] ERROR: multiplexer '${_mux}' is not declared in ${_desc} (ADR-001 fail-loud). Add a multiplexers[] entry for '${_mux}' to the descriptor fragment your Dockerfile merges (see examples/${_mux}/), rebuild the image, or launch with RC_MULTIPLEXER=none." >&2
    exit 1
  fi
  _index=$(jq -r --arg n "$_mux" '((.multiplexers // []) | map(.name) | index($n))' "$_desc" 2>/dev/null)
  # attach is required too: a multiplexer nobody can attach to is a dead end,
  # and the host side (rc up) resolves it from this same entry.
  _rc_boot_require "$_entry" "attach" "multiplexers" "$_index" >/dev/null || exit 1
  _start=$(_rc_boot_require "$_entry" "start" "multiplexers" "$_index") || exit 1
  _user=$(jq -r '.user // ""' <<<"$_entry" 2>/dev/null)
  if [ -n "$_user" ]; then
    echo "[rip-cage] multiplexer=${_mux} runs as user ${_user}: rc up starts it after init, not init"
    return 0
  fi
  echo "[rip-cage] multiplexer=${_mux}: running start command..."
  sh -c "$_start"
  echo "[rip-cage] multiplexer=${_mux}: start command completed"
}

# _rc_repair_history <file>...
# zsh swallows the first line typed into a new shell when its history file holds
# a NUL byte: a pane's launch command, or a multiplexer's restore
# (rip-cage-swl8). zsh never writes a raw NUL itself. Each regular file (not a
# symlink) that holds one gets a repaired copy renamed over it; failing that it
# is moved to <file>.corrupt. Never fails the boot.
_rc_repair_history() {
  local _file _nuls _tmp
  for _file in "$@"; do
    [ -f "$_file" ] && [ ! -L "$_file" ] || continue
    _nuls=$({ LC_ALL=C tr -cd '\000' <"$_file" | wc -c; } 2>/dev/null) || continue
    [ "$_nuls" -gt 0 ] || continue
    _tmp=""
    if _tmp=$(mktemp "${_file}.repair.XXXXXX" 2>/dev/null) \
      && LC_ALL=C tr -s '\000' '\n' <"$_file" >"$_tmp" \
      && chmod 600 "$_tmp" \
      && mv -f "$_tmp" "$_file"; then
      echo "[rip-cage] Shell history: repaired NUL bytes in ${_file}"
      continue
    fi
    [ -z "$_tmp" ] || rm -f "$_tmp" || true
    if mv -f "$_file" "${_file}.corrupt" 2>/dev/null; then
      echo "[rip-cage] WARNING: could not repair ${_file} (NUL bytes); moved it to ${_file}.corrupt" >&2
    else
      echo "[rip-cage] WARNING: could not repair or move ${_file} (NUL bytes); a new shell may swallow its first typed line" >&2
    fi
  done
}

# Sourcing guard: when a host test sources this file with RC_INIT_LIB_ONLY
# set, stop here -- before any of the imperative init work below runs -- so
# only the function definitions above get loaded. Real cage boot never sets RC_INIT_LIB_ONLY, so this is a no-op there.
if [ -n "${RC_INIT_LIB_ONLY:-}" ]; then
  return 0
fi

echo "[rip-cage] Initializing..."

# 0. THE FLOOR PROBE (ADR-031 D5b, FIRM) — runs FIRST, before any side-effecting
# init work, and refuses the boot on any failure. It reads the BUILT image, which
# is the one part of the cage an extension Dockerfile can change; everything else
# on the floor is msb config `rc up` emitted before this guest existed.
#
# FIRST on purpose, before any side-effecting step. The probe deliberately stats nothing under the mounted home — it reads the baked
# settings TEMPLATE at /etc/rip-cage/settings.json, never a settings file under the mounted home
# — so it depends on no earlier step and can be the first thing that happens.
#
# NO ESCAPE HATCH. No env var, no flag, no skip file: a probe an operator (or a
# prompt-injected agent editing a config) can turn off is not fail-closed. A
# missing probe is itself a failure — an image built without it is an image whose
# floor is unverified.
if [ ! -x /usr/local/lib/rip-cage/floor-probe.sh ]; then
  echo "FAIL: floor: probe-present — /usr/local/lib/rip-cage/floor-probe.sh is missing or not executable" >&2
  echo "[rip-cage] This image ships no floor probe, so its containment floor is unverified. Refusing to start the agent shell (ADR-031 D5b)." >&2
  exit 1
fi
if ! /usr/local/lib/rip-cage/floor-probe.sh; then
  exit 1
fi

# Close TIOCSTI keystroke injection (rip-cage-rsh9.1): the guest kernel boots
# with dev.tty.legacy_tiocsti=1, which lets a process push input into a tty it
# holds. The sudo grant is pinned to exactly this argv, so it can only lower the
# value. Every resume is a fresh kernel boot, so this runs on each init.
# Best-effort: a kernel without the knob leaves TIOCSTI policy to the kernel.
if [ -e /proc/sys/dev/tty/legacy_tiocsti ]; then
  sudo -n /usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0 >/dev/null 2>&1 \
    || echo "[rip-cage] WARN: could not set dev.tty.legacy_tiocsti=0 — TIOCSTI keystroke injection stays open" >&2
fi

# Repair damaged shell history before anything that opens a shell starts. Both
# places the baked zshrc writes it: the cage's disk, and the rc-history volume.
_rc_repair_history /home/agent/.zsh_history /commandhistory/.zsh_history

# Beads: determine storage mode from project's metadata.json
# Embedded mode (default): bd uses in-process Dolt on the bind mount — no server needed
# Server mode: connect to host's Dolt server via host.microsandbox.internal
if [[ -f /workspace/.beads/metadata.json ]]; then
  _beads_dolt_mode=$(jq -r '.dolt_mode // empty' /workspace/.beads/metadata.json 2>/dev/null || true)
  if [[ "$_beads_dolt_mode" != "embedded" ]] && [[ -n "$_beads_dolt_mode" ]]; then
    export BEADS_DOLT_SERVER_MODE=1
    export BEADS_DOLT_SERVER_HOST="${BEADS_DOLT_SERVER_HOST:-host.microsandbox.internal}"
    echo "[rip-cage] Beads: server mode (dolt_mode=$_beads_dolt_mode)"
  else
    echo "[rip-cage] Beads: embedded mode — no Dolt server connection"
  fi
else
  echo "[rip-cage] Beads: no metadata.json — defaulting to embedded mode"
fi

# =============================================================================
# THE BOOT DESCRIPTOR (ADR-031 D4) — sections 1b, 11 and 12 below all read it.
#
# /etc/rip-cage/boot.json is the one declarative file that says what starts
# inside this cage: daemons[], multiplexers[], tools[]. Its schema lives in the
# file's own _readme key and in one line of docs/reference/in-cage-daemon.md.
# It replaces the retired tools manifest's three baked artifacts (the
# multiplexer registry under /etc/rip-cage/multiplexers/,
# /etc/rip-cage/daemon-config.json, and /etc/rip-cage/tool-init-config.json).
#
# The loops below name NO tool (ADR-005 D12 FIRM) — every command they run comes
# out of the descriptor. A declaration missing a required field fails the boot
# loud, naming the field; that is a composition error the operator must fix, and
# is distinct from a daemon that starts and then fails its health check (still
# fail-WARN per ADR-005 D10).
# =============================================================================
_rc_boot_descriptor="${RC_BOOT_DESCRIPTOR:-/etc/rip-cage/boot.json}"


if [ -f "$_rc_boot_descriptor" ] && ! jq -e . "$_rc_boot_descriptor" >/dev/null 2>&1; then
  echo "[rip-cage] ERROR: boot descriptor ${_rc_boot_descriptor} is not valid JSON (ADR-001 fail-loud). A Dockerfile that edits it by hand should use rc-boot-merge instead." >&2
  exit 1
fi

# 1b. A tools[].init field is retired (rip-cage-n7kw.12.7; ADR-027 D3): one-shot boot steps are
# hook files in /etc/rip-cage/init.d (run by _rc_run_init_hooks below). rc-boot-merge refuses a fragment that carries
# the field at image build time; an image built before that still may, so warn and ignore it.
if [[ -f "$_rc_boot_descriptor" ]] && command -v jq >/dev/null 2>&1; then
  # Every tools[] entry needs a name (ADR-001 fail-loud; boot.json _readme): a nameless or
  # non-object entry fails the boot, as it did when this loop ran init commands.
  _rc_tool_count=$(jq '(.tools // []) | length' "$_rc_boot_descriptor" 2>/dev/null || echo "0")
  for (( _rc_tii=0; _rc_tii<_rc_tool_count; _rc_tii++ )); do
    _rc_tool_entry=$(jq -c ".tools[${_rc_tii}]" "$_rc_boot_descriptor" 2>/dev/null)
    _rc_tool_name=$(_rc_boot_require "$_rc_tool_entry" "name" "tools" "$_rc_tii") || exit 1
    if jq -e 'type == "object" and has("init")' <<<"$_rc_tool_entry" >/dev/null 2>&1; then
      echo "[rip-cage] WARNING: the boot descriptor's tools[].init for '${_rc_tool_name}' is ignored; a one-shot boot step is a hook file in /etc/rip-cage/init.d (rebuild the image with the step as a hook)." >&2
    fi
    unset _rc_tool_entry _rc_tool_name
  done
  unset _rc_tii _rc_tool_count
fi

# ssh-agent forwarding + key-filter socket wiring (ADR-017/018/022) retired
# at the msb cutover — git in cages authenticates over HTTPS + msb `--secret`
# instead (ADR-029 D3, rip-cage-f1qo S5). No agent socket is mounted or
# chowned here anymore.

# 6. Set git identity
git config --global user.name "${GIT_AUTHOR_NAME:-Rip Cage Agent}"
git config --global user.email "${GIT_AUTHOR_EMAIL:-agent@rip-cage.local}"
echo "[rip-cage] Git identity: $(git config user.name) <$(git config user.email)>"

# 7. Project toolchain provisioning (mise)
#    No-op unless /workspace declares tools via .tool-versions / .mise.toml / .nvmrc / etc.
if [ -r /workspace ]; then
  _toolfiles=(.mise.toml mise.toml .tool-versions .nvmrc .node-version .python-version .ruby-version rust-toolchain.toml go.mod)
  _found_tool=""
  for f in "${_toolfiles[@]}"; do
    if [ -f "/workspace/$f" ]; then _found_tool="$f"; break; fi
  done
  # package.json triggers mise only when it declares packageManager or engines.node —
  # most Node projects without these fields should not incur a mise install.
  # jq is always present (installed in Dockerfile) — no grep fallback needed.
  if [ -z "$_found_tool" ] && [ -f /workspace/package.json ]; then
    if jq -e '.packageManager or .engines.node' /workspace/package.json >/dev/null 2>&1; then
      _found_tool="package.json (packageManager/engines.node)"
    fi
  fi
  if [ -n "$_found_tool" ]; then
    echo "[rip-cage] Toolchain: detected /workspace/$_found_tool — running mise install"
    # The mise cache volume was handed to agent before init by rc's own-dir step
    # (owned_dirs[] in /etc/rip-cage/boot.json, rip-cage-sk79.3).
    # Fail-loud on install errors so the agent sees them; but don't block container start —
    # a broken lockfile shouldn't render the whole cage unusable.
    if (cd /workspace && mise install 2>&1 | tee /tmp/mise-install.log); then
      echo "[rip-cage] Toolchain: mise install complete"
    else
      echo "[rip-cage] WARNING: mise install failed (see /tmp/mise-install.log). Toolchain may be unavailable." >&2
    fi
  else
    echo "[rip-cage] Toolchain: no tool-version files detected — skipping"
  fi
  unset _toolfiles _found_tool
fi

# 7a. Host-bridge preflight probe (ADR-016 D2; rip-cage-woox).
# Resolution order + preset-honoring logic lives in _rc_probe_host_bridge, at
# the top of this file (extracted so a host-side test can unit-test it with
# a stubbed resolver — see tests/test-cage-host-bridge-probe.sh). A pre-set
# $CAGE_HOST_ADDR (rc up already computed the right value — _up_prepare_docker_mounts in cli/up.sh)
# is honored verbatim, never overwritten. Otherwise probes
# host.microsandbox.internal; if it does not resolve, falls back to that literal
# and logs a WARNING — agents will discover it doesn't reach anything when
# they try to use it. This matches the fallback contract in
# the baked cage-context file under /etc/rip-cage ("set by init; falls back to literal ...").
# /etc/rip-cage/cage-env, which every interactive shell and multiplexer pane
# sources, is written BEFORE init by rc as guest root (root:root 0444,
# share/rip-cage/guest-cage-env.sh, rip-cage-73qm) with the same value; init
# only checks it agrees; hooks read the exported value (ADR-027 D3 shared variables).

# NOTE: deliberately not `_cage_host_addr="$(_rc_probe_host_bridge)"` --
# command substitution forks a subshell, and _rc_probe_host_bridge's
# _RC_HOST_BRIDGE_STATUS side-channel write would be lost when that subshell
# exits (verified: the same trap the unit test's _run_probe helper avoids).
# Route stdout through a temp file instead so the plain (non-subshelled)
# function call runs in this shell and the status write survives.
_cage_host_bridge_tmp="$(mktemp /tmp/host-bridge-addr.XXXXXX)"
_rc_probe_host_bridge > "$_cage_host_bridge_tmp"
_cage_host_addr="$(cat "$_cage_host_bridge_tmp")"
rm -f "$_cage_host_bridge_tmp"
unset _cage_host_bridge_tmp
_cage_probe_status="$_RC_HOST_BRIDGE_STATUS"
case "$_cage_probe_status" in
  preset)
    echo "[rip-cage] Host bridge: $_cage_host_addr (preset by rc up)"
    ;;
  resolved)
    echo "[rip-cage] Host bridge: $_cage_host_addr"
    ;;
  fallback-literal)
    : # _rc_probe_host_bridge already emitted the WARNING on stderr
    ;;
esac
if ! grep -qxF "export CAGE_HOST_ADDR=\"$_cage_host_addr\"" /etc/rip-cage/cage-env 2>/dev/null; then
  echo "[rip-cage] WARNING: /etc/rip-cage/cage-env does not set CAGE_HOST_ADDR=$_cage_host_addr (rc writes it as root before init; a cage started outside rc up has none), so interactive shells will not see it" >&2
fi
export CAGE_HOST_ADDR="$_cage_host_addr"
unset _cage_host_addr _cage_probe_status _RC_HOST_BRIDGE_STATUS

# 10. Initialize beads
# Storage mode was determined at top of script from metadata.json.
# For server mode: BEADS_DOLT_SERVER_MODE and HOST are exported; port is re-read by bd wrapper.
# For embedded mode: no server env vars; bd uses in-process Dolt on the bind mount.
if [ -d /workspace/.beads ]; then
  # Fix bind-mount permissions — host may have 0750, bd expects 0700
  chmod 700 /workspace/.beads 2>/dev/null || true
  if [ -n "${BEADS_DOLT_SERVER_MODE:-}" ]; then
    echo "[rip-cage] Beads: connecting to host Dolt server at ${BEADS_DOLT_SERVER_HOST} (port via wrapper)"
  else
    echo "[rip-cage] Beads: using embedded Dolt on bind mount"
  fi
  if bd prime 2>/tmp/bd-prime.log; then
    echo "[rip-cage] Beads initialized"
  else
    echo "[rip-cage] WARNING: bd prime failed (non-fatal). See /tmp/bd-prime.log" >&2
  fi
fi

# NOTE: the firewall-env / mediator-CA-trust-env machinery this comment used
# to describe (init-firewall.sh, init-mediator.sh, NODE_EXTRA_CA_CERTS
# threading) retired with the deleted in-cage engine (ADR-029 D2). A composed
# (opt-in) mediator recipe or msb's own primitives own CA trust threading now.

# Same pattern for cage-env (CAGE_HOST_ADDR) so interactive shells and multiplexer
# panes inherit the host-bridge hostname (ADR-016 D2). Guard greps for the
# path of the appended line, not $CAGE_HOST_ADDR — the appended line sources
# the file and does not contain the variable name, so a variable-name grep
# would fail on every resume and duplicate the source line indefinitely.
if [[ -f /etc/rip-cage/cage-env ]]; then
  if ! grep -q '/etc/rip-cage/cage-env' /home/agent/.zshrc 2>/dev/null; then
    # Source via file to pick up future re-probes without needing another append.
    echo '[ -f /etc/rip-cage/cage-env ] && source /etc/rip-cage/cage-env' \
      >> /home/agent/.zshrc
  fi
fi

# 10b. THE INIT HOOK FOLDER (rip-cage-n7kw.3; contract: ADR-027 D3, "Evolved in
# place 2026-12-09", and the cage-image skill). A recipe adds a boot step by
# COPYing one executable into /etc/rip-cage/init.d; init names none of them.
#   order      file name, byte order (LC_ALL=C); dotfiles, directories and
#              non-executable files are skipped
#   privilege  the agent, no sudo of its own; root only via the floor's
#              exact-argv sudo grants (ADR-002 D12)
#   failure    exit 0 ok; exit 100 refuses the boot (init exits 1 naming the
#              hook, no later hook runs); any other exit is one WARNING and the
#              loop goes on (ADR-005 D10)
#   variables  RC_WORKSPACE, RC_BOOT_DESCRIPTOR, RC_MULTIPLEXER, CAGE_HOST_ADDR, exported to
#              every hook; each hook is its own process, so one hook's exports
#              never reach the next
#   resume     runs on every init, i.e. every resume: a hook must be idempotent
# Placed after the generic steps and before the multiplexer and daemons start,
# so a hook can prepare what they launch. The floor probe has already checked
# the folder and every hook in it are not agent-writable.
_rc_run_init_hooks() {
  local _dir="$1" _hook _name _code
  local LC_ALL=C
  [ -d "$_dir" ] || return 0
  for _hook in "$_dir"/*; do
    _name="${_hook##*/}"
    [ -f "$_hook" ] || continue
    if [ ! -x "$_hook" ]; then
      echo "[rip-cage] init hook ${_name}: not executable, skipped"
      continue
    fi
    echo "[rip-cage] init hook ${_name}: running..."
    _code=0
    RC_WORKSPACE=/workspace \
      RC_BOOT_DESCRIPTOR="$_rc_boot_descriptor" \
      RC_MULTIPLEXER="${RC_MULTIPLEXER:-none}" \
      CAGE_HOST_ADDR="${CAGE_HOST_ADDR:-}" \
      "$_hook" </dev/null || _code=$?
    case "$_code" in
      0) echo "[rip-cage] init hook ${_name}: completed" ;;
      100)
        echo "[rip-cage] ERROR: init hook ${_name} refused the boot (exit 100). Fix what it names, or remove the hook from the image, and rebuild." >&2
        return 1
        ;;
      *) echo "[rip-cage] WARNING: init hook ${_name} failed (exit ${_code}) — cage continues without it." >&2 ;;
    esac
  done
}
_rc_run_init_hooks /etc/rip-cage/init.d || exit 1

# 11. Multiplexer-server lifecycle (rip-cage-1f59.1 / rip-cage-61al.3; re-homed
# onto the boot descriptor by rip-cage-ely4.11)
# RC_MULTIPLEXER is threaded in by cmd_up via -e RC_MULTIPLEXER=<value>.
# Valid values: none, or any name declared in the descriptor's multiplexers[].
_rc_mux="${RC_MULTIPLEXER:-none}"
case "$_rc_mux" in
  none)
    # No multiplexer server — plain terminal semantics.
    echo "[rip-cage] multiplexer=none: no multiplexer server started"
    ;;
  *)
    _rc_start_multiplexer "$_rc_boot_descriptor" "$_rc_mux"
    ;;
esac
unset _rc_mux

# 12. IN-CAGE DAEMON lifecycle block (rip-cage-4c5.5; re-homed onto the boot
# descriptor by rip-cage-ely4.11)
#
# Read daemons[] from the boot descriptor (see the block above section 11).
# The per-entry steps live on _rc_start_daemons, near the top of this file.
#
# Supervisor model: init-script-start (NOT host-exec), fork+PID-parse+fail-warn;
# an entry with restart: always gets a supervising subshell (rip-cage-vpxk).
# PID file: /tmp/rip-cage-daemon-<name>.pid (transient, cage-lifetime).
if [[ -f "$_rc_boot_descriptor" ]] && command -v jq >/dev/null 2>&1; then
  _rc_start_daemons "$_rc_boot_descriptor"
fi
unset _rc_boot_descriptor

# 13. Hand init's leftover page cache back to the host (rip-cage-ky99). A
# default, not floor: the step is its own image file, so an operator's
# `RUN rm /usr/local/lib/rip-cage/drop-init-cache` (as USER root) turns it off.
if [ -x /usr/local/lib/rip-cage/drop-init-cache ]; then
  /usr/local/lib/rip-cage/drop-init-cache
fi

echo "[rip-cage] Initialization complete"

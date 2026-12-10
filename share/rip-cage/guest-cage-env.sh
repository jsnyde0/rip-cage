#!/usr/bin/env bash
# share/rip-cage/guest-cage-env.sh -- writes /etc/rip-cage/cage-env as guest
# root (rip-cage-73qm). HOST-SIDE FILE: rc reads it and runs its text inside the
# cage, `msb exec -u root <cage> -- bash -c "<this file>" rc-cage-env`, after
# boot and BEFORE init-rip-cage.sh, on every create and every resume. Never
# baked into the image, so an extension Dockerfile cannot replace it.
#
# WHY ROOT. Every interactive shell sources cage-env (init appends the source
# line to ~/.zshrc). When it was agent-owned, a prompt-injected agent could
# append `export NODE_OPTIONS=--require ...` and run code inside the next
# launch's helper hooks (switch-desk QA finding I1, ADR-024). Now it is
# root:root 0444 like the release marker beside it, and the floor probe's
# guard-file check fails the boot if it is ever agent-writable again. Root
# comes from rc's own exec, so the agent's sudo grant stays as ADR-002 D12
# lists it: no write grant was added.
#
# THE VALUE. $CAGE_HOST_ADDR from the sandbox env (rc up sets it at create,
# cli/up.sh), else the literal host.microsandbox.internal -- the same value
# init's _rc_probe_host_bridge picks (ADR-016 D2), so cage-env and the settings
# injection agree. The file is sourced by shells, so a value outside a hostname
# or IP charset is refused, not written.
#
# ATOMIC. Written to a temp file in /etc/rip-cage (root-owned dir: the agent
# cannot pre-plant or swap anything there), then renamed over the target.
#
# RC_GUEST_CAGE_ENV_FILE relocates the target for the host test only; rc never
# sets it.
set -euo pipefail

_target="${RC_GUEST_CAGE_ENV_FILE:-/etc/rip-cage/cage-env}"
_addr="${CAGE_HOST_ADDR:-host.microsandbox.internal}"

if [[ ! "$_addr" =~ ^[A-Za-z0-9._:-]+$ ]]; then
  echo "[rip-cage] ERROR: CAGE_HOST_ADDR '${_addr}' is not a hostname or IP; refusing to write it into ${_target}, which every shell sources." >&2
  exit 1
fi

_tmp=$(mktemp "$(dirname "$_target")/.cage-env.XXXXXX")
trap 'rm -f "$_tmp"' EXIT
printf 'export CAGE_HOST_ADDR="%s"\n' "$_addr" > "$_tmp"
chmod 0444 "$_tmp"
if [[ -z "${RC_GUEST_CAGE_ENV_FILE:-}" ]]; then
  chown root:root "$_tmp"
fi
mv -f "$_tmp" "$_target"
trap - EXIT

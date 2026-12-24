#!/usr/bin/env bash
# claude-session-wrapper.sh — Per-session Claude config isolation (rip-cage-p1p)
#
# Baked at /usr/local/lib/rip-cage/claude-session-wrapper.sh and wired as the
# "claude" tool's tools[].launch command in the boot descriptor (ADR-031 D4) —
# the base image's generic per-tool launch wrapper (cage/boot/tool-launch-wrapper)
# execs this script in place of the real binary. Resolves CLAUDE_CONFIG_DIR and
# seeds the session dir before exec-ing the real Claude binary.
#
# Resolution precedence (D4, rip-cage-n7kw.4 — names no multiplexer):
#   1. Explicit CLAUDE_CONFIG_DIR env var — use as-is (the image default, /home/agent/.claude
#      or $HOME/.claude, is not explicit: it falls through to 2-3).
#   2. RC_SESSION_NAME set — the session handle. Whatever multiplexer the operator
#      composed exports it in the sessions it starts (ADR-027 D3, evolved 2026-12-09);
#      this file reads that one variable and nothing else.
#   3. Else — use ~/.claude-sessions/default (headless / no-multiplexer fallback).
#
# Seeding (D3):
#   Class 1 — symlink shared read-mostly inputs from ~/.claude.
#   Class 2 — copy the cage's ~/.claude/.claude.json.seed (init's synthesised onboarding skip).
#   Class 3 — own/fresh per-session dirs Claude writes (backups/, etc.).
#
# Idempotent: if the session dir already has .claude.json, skip seeding.

set -euo pipefail

REAL_CLAUDE=/usr/local/lib/rip-cage/bin/claude-real
SESSIONS_BASE="${HOME}/.claude-sessions"
CLAUDE_BASE="${HOME}/.claude"
# Seed source resolution (R4 — rip-cage-p1p):
#   1. RC_P1P_JSON_BASE       — test-hook override (test fixtures only)
#   2. ~/.claude/.claude.json.seed — init's synthesised seed (the host ~/.claude.json is
#                               never mounted, rip-cage-p4ss.8)
#   3. none — Claude creates a fresh .claude.json on first run
if [[ -n "${RC_P1P_JSON_BASE:-}" ]]; then
  CLAUDE_JSON_BASE="$RC_P1P_JSON_BASE"
elif [[ -f "${CLAUDE_BASE}/.claude.json.seed" ]]; then
  CLAUDE_JSON_BASE="${CLAUDE_BASE}/.claude.json.seed"
else
  # No seed present (init never wrote one, or it was removed). Claude then creates
  # a fresh .claude.json and shows onboarding; make that observable rather than silent.
  # Once per cage boot, not per launch (rip-cage-n7kw.11.2): a whole-~/.claude mount
  # with no seed is a legitimate shape. The marker holds the boot id it warned for;
  # RC_P1P_BOOT_ID is a test hook. A marker that cannot be written only means the
  # warning repeats.
  _rc_boot_id="${RC_P1P_BOOT_ID:-$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)}"
  _rc_warned="${SESSIONS_BASE}/.no-seed-warned"
  if [[ -z "$_rc_boot_id" || "$(cat "$_rc_warned" 2>/dev/null || true)" != "$_rc_boot_id" ]]; then
    echo "[claude-wrapper] WARNING: no ~/.claude/.claude.json.seed found; the session starts with no config and Claude shows onboarding (R4, rip-cage-p1p). Shown once per cage boot." >&2
    { mkdir -p "$SESSIONS_BASE" && printf '%s\n' "$_rc_boot_id" > "$_rc_warned"; } 2>/dev/null || true
  fi
  unset _rc_boot_id _rc_warned
  CLAUDE_JSON_BASE=""
fi

# ---------------------------------------------------------------------------
# Resolve the config dir handle (names no multiplexer, rip-cage-n7kw.4)
# ---------------------------------------------------------------------------
# The base image sets CLAUDE_CONFIG_DIR=/home/agent/.claude as a default (Dockerfile
# ENV, rip-cage-jimf.9) so claude reads its writable .claude.json there. That default
# is not a caller's explicit choice: a value equal to the literal image value or to
# $HOME/.claude (slashes normalized on both sides) falls through to Cases 2-3, so the
# per-session dirs keep winning under this recipe. Any other value is Case 1.
_rc_norm() {
  local _p="$1"
  while [[ "$_p" == *//* ]]; do _p="${_p//\/\//\/}"; done
  while [[ "$_p" == */ && "$_p" != "/" ]]; do _p="${_p%/}"; done
  printf '%s' "$_p"
}
_rc_cfg="$(_rc_norm "${CLAUDE_CONFIG_DIR:-}")"
if [[ -n "$_rc_cfg" && "$_rc_cfg" != "$(_rc_norm "$CLAUDE_BASE")" && "$_rc_cfg" != "/home/agent/.claude" ]]; then
  # Case 1: caller set it explicitly — use it directly
  SESSION_DIR="$CLAUDE_CONFIG_DIR"
elif [[ -n "${RC_SESSION_NAME:-}" && "$RC_SESSION_NAME" != */* && "$RC_SESSION_NAME" != "." && "$RC_SESSION_NAME" != ".." ]]; then
  # Case 2: a multiplexer recipe exported the session handle. A name that would
  # leave ~/.claude-sessions (a slash, `.`, `..`) is refused into Case 3.
  SESSION_DIR="${SESSIONS_BASE}/${RC_SESSION_NAME}"
else
  # Case 3: no session identity — headless/no-context fallback
  SESSION_DIR="${SESSIONS_BASE}/default"
fi

export CLAUDE_CONFIG_DIR="$SESSION_DIR"

# ---------------------------------------------------------------------------
# Seed the session dir if .claude.json is absent
# Idempotent: presence of .claude.json means seeding already happened.
# ---------------------------------------------------------------------------
if [[ ! -f "${SESSION_DIR}/.claude.json" ]]; then
  mkdir -p "$SESSION_DIR"

  # Class 1 — symlink shared read-mostly inputs from ~/.claude
  # Each symlink is created with -sfn so re-runs are idempotent.
  # Only create if the source exists (skip gracefully if not present yet).
  # NOTE: mcp-needs-auth-cache.json is intentionally EXCLUDED — Claude writes it
  # per-config-dir, so it is a single-writer surface, not a shared input (R2, rip-cage-p1p).
  # Each session gets its own (Claude creates it on demand).
  for _asset in \
    settings.json \
    CLAUDE.md \
    skills \
    commands \
    agents \
    output-styles \
    cache
  do
    if [[ -e "${CLAUDE_BASE}/${_asset}" || -L "${CLAUDE_BASE}/${_asset}" ]]; then
      ln -sfn "${CLAUDE_BASE}/${_asset}" "${SESSION_DIR}/${_asset}"
    fi
  done

  # projects and sessions: symlink TO the shared bind-mountpoints (not per-session dirs).
  # Per D3: these are host-persisted per-id dirs, must NOT be isolated.
  # Collision-safe: Claude writes per-session-id files inside them (not a shared single file).
  for _dir in projects sessions; do
    if [[ -d "${CLAUDE_BASE}/${_dir}" || -L "${CLAUDE_BASE}/${_dir}" ]]; then
      ln -sfn "${CLAUDE_BASE}/${_dir}" "${SESSION_DIR}/${_dir}"
    fi
  done

  # Class 2 — copy the seed (a per-session writable copy; a symlink here would
  # make every session share one mutable file).
  if [[ -n "$CLAUDE_JSON_BASE" && -f "$CLAUDE_JSON_BASE" ]]; then
    cp "$CLAUDE_JSON_BASE" "${SESSION_DIR}/.claude.json"
  else
    # Base not present — let Claude create fresh
    : # nothing — Claude will create .claude.json on first run
  fi

  # Class 3 — own/fresh per-session writable dirs.
  # Pre-create backups/ so Claude doesn't find backups + missing .claude.json
  # (the exact trigger for the "configuration file not found" loop).
  mkdir -p "${SESSION_DIR}/backups"
fi

# ---------------------------------------------------------------------------
# Pre-answer the auto-mode nudge (rip-cage-jimf; replaces rip-cage-k8vi's
# bypassPermissionsModeAccepted seed, which Claude Code 2.1.284 ignores).
#
# Under this recipe claude reads CLAUDE_CONFIG_DIR=${SESSION_DIR}. Two startup
# dialogs stop an unattended spawn there:
#   1. the bypass-permissions accept dialog -- cleared by
#      skipDangerousModePermissionPrompt in cage/agent/settings.json, which
#      reaches this dir through the settings.json symlink above;
#   2. "Make auto mode your default permission mode?" -- answered HERE, not by
#      the floor (the base image leaves it open). Answering it writes
#      hasSeenAutoDefaultNudge:true to $CLAUDE_CONFIG_DIR/.claude.json. The
#      per-session .claude.json is a WRITABLE copy, so the answer is
#      seeded here (zkwx spike, brain:rip-cage mail 2026-09-29: with both,
#      an agent-start in a multiplexer pane reached the prompt unattended);
#   3. the workspace-trust dialog for /workspace -- answered HERE too, by
#      projects["/workspace"].hasTrustDialogAccepted:true (rip-cage-7812,
#      rip-cage-ik49). This covers session dirs only: ~/.claude/.claude.json,
#      which claude reads when an image declares its own tools[claude].launch,
#      gets both answers from the recipe's init hook 10-claude (rip-cage-ps30).
# Runs every invocation (OUTSIDE the seed-once block above) so an already-seeded
# session dir that survives a resume is retrofitted too. Fully guarded: a
# jq/write failure must never block the claude launch -- worst case degrades to
# the dialog, never a broken exec.
{
  _rc_nudge_json="${SESSION_DIR}/.claude.json"
  if command -v jq >/dev/null 2>&1 && [[ -f "$_rc_nudge_json" ]] \
     && [[ "$(jq -r '(.hasSeenAutoDefaultNudge == true) and (.projects["/workspace"].hasTrustDialogAccepted == true)' "$_rc_nudge_json" 2>/dev/null)" != "true" ]]; then
    _rc_nudge_tmp="${_rc_nudge_json}.jimf.tmp"
    if jq '.hasSeenAutoDefaultNudge = true | .projects["/workspace"].hasTrustDialogAccepted = true' "$_rc_nudge_json" > "$_rc_nudge_tmp" 2>/dev/null \
       && [[ -s "$_rc_nudge_tmp" ]]; then
      mv -f "$_rc_nudge_tmp" "$_rc_nudge_json"
    else
      rm -f "$_rc_nudge_tmp"
    fi
  fi
} || true
unset _rc_nudge_json _rc_nudge_tmp 2>/dev/null || true

# ---------------------------------------------------------------------------
# Env hygiene (rip-cage-46s5, S4 spike trap): an inherited
# CLAUDE_CODE_CHILD_SESSION marker silently disables transcript saving in
# interactive panes (docs/2026-07-27-msb-spike-roster-resume.md, S4 footgun
# #2 -- two interactive sessions incl. a clean /exit wrote NO transcript
# jsonl while inheriting this marker from the launching process's own env).
# This wrapper is the single PATH-shadowing chokepoint for every claude
# invocation (scripted-attach resume, -p one-shots, direct calls) --
# scrubbing it here covers every spawn/resume path uniformly, without
# special-casing any multiplexer's own start/resume hooks.
unset CLAUDE_CODE_CHILD_SESSION

# ---------------------------------------------------------------------------
# Kill the bypass-permissions accept dialog at argv level (rip-cage-k8vi).
#
# bypassPermissions is already the cage's DECLARED policy (cage/agent/
# settings.json permissions.defaultMode=bypassPermissions). Claude still gates a
# one-time "Bypass Permissions mode" accept dialog; the global field
# bypassPermissionsModeAccepted that once answered it is not honored by Claude Code 2.1.284
# (rip-cage-jimf). The floor's skipDangerousModePermissionPrompt is the
# measured answer; this flag is a second layer, not separately measured. Passing
# --dangerously-skip-permissions states at argv what the cage already declares,
# suppressing the dialog HYPOTHESIS-INDEPENDENTLY: it works whether the field is
# read from the per-session config or not, and whether a launcher goes through
# CLAUDE_CONFIG_DIR or not. This wrapper is the single PATH chokepoint every
# launch resolves through (a multiplexer's agent start/restore drives the pane shell so
# `claude` -> this wrapper; human `claude`; scripted-attach `claude --resume`).
# Idempotent: only prepend when absent, so an explicit caller flag is
# never doubled. (bypassPermissions being declared policy, this is alignment,
# not a new grant.)
_rc_skip_flag="--dangerously-skip-permissions"
_rc_have_skip=0
for _rc_a in "$@"; do
  if [[ "$_rc_a" == "$_rc_skip_flag" ]]; then _rc_have_skip=1; break; fi
done
if [[ "$_rc_have_skip" -eq 0 ]]; then
  set -- "$_rc_skip_flag" "$@"
fi
unset _rc_skip_flag _rc_have_skip _rc_a

# ---------------------------------------------------------------------------
# Exec the real Claude binary. The base image moves the npm-installed binary to
# REAL_CLAUDE and puts its own generic tool-launch-wrapper at the original PATH
# name; that wrapper invokes THIS script as tools[].launch for "claude"
# (ADR-031 D4) — so there is no recursion risk regardless of where this file lives.
# ---------------------------------------------------------------------------
exec "$REAL_CLAUDE" "$@"

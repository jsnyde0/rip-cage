# claude recipe — Claude Code, installed, configured and session-isolated

Installs Claude Code on a rip-cage floor image and wires it into the cage: node
(when the image lacks it), the `claude` binary, `CLAUDE_CONFIG_DIR`, the floor's
launch wrapper in front of the binary, the cage settings template, the
preference-key allowlist, the skill-discovery shim, and the init hook. On top of
that it gives every `claude` invocation its own config directory (so parallel sessions
under different multiplexer panes never clobber each other's `.claude.json`),
and pre-accepts the bypass-permissions dialog the cage already declares as
policy.

This recipe is also the only thing that answers Claude's auto-mode nudge and
its `/workspace` workspace-trust dialog: rip-cage's floor answers neither
(rip-cage-n7kw.5). Drop the recipe and both dialogs come back on the first
launch. Replacing only its `tools[claude].launch` with your own launcher keeps
both answers. Claude still asks once about a separate git repo below
`/workspace`.

Not floor (ADR-005 D12 FIRM). rip-cage's own code names no agent recipe; this
directory is a recipe you compose, and nothing in `rc` knows it exists. The
default rip-cage image is the floor plus this recipe and `examples/pi/`, so it
already carries every line here. Until the image split (`rip-cage-n7kw.11.2`)
`cage/Dockerfile` still holds its own copy of the claude lines; the snippet is
the version that stage will paste.

## What is in here

| file | what it is |
|---|---|
| `Dockerfile.snippet` | the lines to paste into your own Dockerfile: node, the npm install, `CLAUDE_CONFIG_DIR`, `rc-wrap-tool claude`, the config files, the files below, the `~/.claude` mount targets |
| `boot-fragment.json` | the `tools[].launch` and `tools[].state` declarations (state: `~/.claude/projects` and `~/.claude/sessions`, the dirs rc creates and guards across a recreate), merged into the image's boot descriptor at build time |
| `claude-session-wrapper.sh` | the launch command: resolves `CLAUDE_CONFIG_DIR`, seeds the session dir, exec's the real binary |
| `init.d/10-claude` | the init hook: installs `~/.claude/settings.json` (merged with the workspace's, plus `CAGE_HOST_ADDR`), the CLAUDE.md files, the asset links and session persistence, writes the `.claude.json` seed and `~/.claude/.claude.json` with the startup-dialog answers, refuses the boot (exit 100) when `claude --version` fails, and warns when no auth is set, at every boot; also baked into the base image until `rip-cage-n7kw.11` |
| `cage-claude.md` | the cage-topology doc, which the init hook appends to `~/.claude/CLAUDE.md` at every boot, unless a cage-config mount already covers that file (then the hook leaves it alone) |

## Use it

1. Write your own Dockerfile outside every directory your cage config mounts —
   `rc build` refuses one inside a cage mount, fail-closed, no opt-out
   (ADR-031 D5(a)). `~/.config/rip-cage/images/` is a good home.

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:floor
   # ...paste Dockerfile.snippet here...
   ```

   The default image (`ghcr.io/jsnyde0/rip-cage:latest`) already has these lines;
   paste them only onto the floor image. Until the first release publishes
   `:floor`, build it locally under that name from a rip-cage checkout:
   `docker build --target floor -f cage/Dockerfile -t ghcr.io/jsnyde0/rip-cage:floor .` The `COPY` lines name paths from the rip-cage repo root
   (`examples/claude/...`, `cage/agent/settings.json`,
   `cage/agent/preference-keys`, `cage/substrate/skill-server.py`). `rc build`
   uses the Dockerfile's own directory as the build context, so copy those files
   next to it at the same relative paths.

2. Build and point your cage config's `image:` key at the result:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

3. `rc up`. Every `claude` invocation now resolves through the session wrapper.

## How the launch wrapping works

The snippet's `RUN rc-wrap-tool claude` moves the npm-installed `claude` binary
to `/usr/local/lib/rip-cage/bin/claude-real` and puts the floor's generic per-tool
launch wrapper at the original PATH name (ADR-031 D4). `rc-wrap-tool` is a floor
helper that names no tool; any agent recipe calls it the same way. That wrapper reads the
boot descriptor's `tools[]` entry named `claude`: if it declares a `launch`
command, the wrapper execs that instead of the real binary directly.
`boot-fragment.json` in this recipe is exactly that declaration — it points
`launch` at `claude-session-wrapper.sh`, which does its own resolution and
seeding work and then execs `claude-real` itself.

Resolution is by **absolute path**, never PATH order — an extension that
prepends to PATH must not be able to shadow the real binary out from under the
wrapper (measured hazard, `rip-cage-ely4.16`). Do not add your own `claude`
entry to PATH ahead of this one.

## Session-dir resolution and seeding (carried over verbatim — hard-won)

- **Resolution precedence:** an explicit `CLAUDE_CONFIG_DIR` wins (this recipe's own `ENV` default, `/home/agent/.claude` or `$HOME/.claude`, does not count as explicit); else
  `$RC_SESSION_NAME` is the session handle (a value with a slash, or exactly `.` or `..`,
  is refused); else it falls back to `~/.claude-sessions/default` (headless / no
  multiplexer). The wrapper reads that one variable and names no multiplexer:
  each multiplexer recipe exports it in the sessions it starts (`examples/tmux`,
  `examples/herdr`, whose unnamed session exports `default`; ADR-027 D3, evolved 2026-12-09), and a multiplexer you add
  yourself only has to export it. A multiplexer that does not leaves its
  sessions sharing the `default` dir.
- **Seeding is idempotent:** a session dir with `.claude.json` already present
  is left alone. A fresh one gets three classes of seed: symlinked read-mostly
  inputs from `~/.claude` (settings, skills, commands, CLAUDE.md), a *copy* of
  init's synthesised seed (onboarding skip only — the host `~/.claude.json` never
  reaches the cage; a symlink here would make every session share one mutable file), and its own fresh writable dirs
  (`backups/`, etc).
- **The seed source is init's synthesised seed** (`~/.claude/.claude.json.seed`,
  written by init before the wrapper's first invocation). It carries no MCP
  servers or account data: the host `~/.claude.json` holds tokens and is never
  mounted into a cage (ADR-027 D5). A user-scope MCP server a session needs is
  added inside the session, or reaches the cage by a route you compose
  explicitly.
- **The bypass-permissions dialog is pre-accepted** in the per-session (writable)
  copy of `.claude.json`, and `--dangerously-skip-permissions` is prepended at
  argv level if absent. Both are *restating* the cage's already-declared policy
  (`permissions.defaultMode=bypassPermissions` in `cage/agent/settings.json`),
  not a new grant — the dialog would otherwise block every restored/spawned
  pane on every cold boot.
- **The auto-mode nudge and the `/workspace` trust dialog are answered in both
  files Claude may read.** The wrapper sets `hasSeenAutoDefaultNudge` and
  `projects["/workspace"].hasTrustDialogAccepted` in the session's `.claude.json`
  on every launch, including a session dir that predates this. The init hook
  `10-claude` sets the same two in `~/.claude/.claude.json` on every boot, for an
  image whose own launcher replaces the wrapper (`rip-cage-ps30`). It keeps the
  folders already trusted there and drops the rest of the old file.

## Destructive-command guard

This recipe wires no guard hook. A guard recipe ships its own Claude Code hook
beside the binary that hook calls — [`examples/dcg/`](../dcg/) does, through
Claude Code's root-owned `managed-settings.json`. Compose it too if you want
destructive Bash commands blocked. Without it, Bash calls run unguarded and
print no hook error.

## Headless `claude -p` from the host

Run it with stdin closed and a bound of minutes, not seconds:

```bash
msb exec <cage> -- bash -lc 'claude -p "<prompt>" --output-format text' < /dev/null
```

- **Close stdin.** With stdin an open pipe (an agent's shell, a harness),
  `claude -p` waits 3 s for input, prints "no stdin data received", then
  runs. `< /dev/null` skips that wait and the warning (cage-ops step 1).
- **Give it ten minutes.** In one cage (2 vCPUs, host at 6% free memory),
  the same one-word `claude -p` took 6 s to 8.3 min over two hours, and every
  run returned `ok` when given the time (rip-cage-2dyy). That cage also held
  two resident interactive claude sessions; while "idle", they sampled at up to
  97% and 64% of the two vCPUs. A plain CPU loop in the cage varied 4x within
  one minute. Load inside the cage and on the host is most of the spread. A
  30–60 s timeout will kill runs that were about to succeed — and that also
  shows as exit 124 with empty output. So with stdin already closed, a 124
  means the bound was too short.
- **The workspace's SessionStart hooks run first.** Claude runs them before
  the first API call, even under `-p`. A hook running `bd prime` took about
  20 s per call in that cage, and there were two. A run that needs no hook
  context can skip them: add `--settings '{"disableAllHooks":true}'`.

`tests/test-claude-headless-live.sh` checks both halves against a running
cage: `RC_HEADLESS_CAGE=<cage> bash tests/test-claude-headless-live.sh`.

## Swapping in a different launch behavior

Nothing here is claude-specific except the wrapper's own logic. A different
agent recipe declares its own `tools[].launch` for its own tool name — `rc`
dispatches on whatever the descriptor declares, and needs no edit either way.
That is the seam ADR-005 D12 protects.

# Reference: the mount set, and what a recreate costs

Which mount lines keep a session alive across a cold recreate, which state
lives in named volumes, and what is genuinely lost.

The shipped lines are in
[`share/rip-cage/cage.yaml.template`](../../../../share/rip-cage/cage.yaml.template)
under `mounts:`. This page says what each one buys.

---

## Why "recreate" comes up at all

Adding an egress host — the most common config change there is — cannot be
applied to a running cage. msb's network rules have no live-mutation path, so
`rc up --replace` does a graceful stop, remove, and recreate against the
now-current config. Every cage recreates sooner or later, so the question
"what survives one?" is not an edge case.

Separately: under msb every resume is a **fresh kernel boot**. A stopped cage
that comes back is not a paused container with its processes intact —
processes die on stop. `rc` re-runs init on every resume for exactly this
reason.

---

## What survives, and why

| Mount | Carries | Lose it and |
|---|---|---|
| `<project>:/workspace:quota=20G` | your code; the cage may add 20 GB per start, and msb allows 4 GB when `quota=` is missing (limits per mount: `docs/reference/config.md`, "How much disk a cage can use") | the cage has nothing to work on |
| `~/.claude/projects/<project-key>` (guest: the same path under `/home/agent`) | this project's Claude Code transcripts and memory; the key is the resolved project path with every non-alphanumeric character as `-` | the session cannot resume — the conversation is gone |
| `~/.claude/sessions/<cage-name>` (guest: `/home/agent/.claude/sessions`) | this cage's session index and state | same |
| `~/.pi/agent/sessions/<pi-project-key>` (guest: `/home/agent/.pi/agent/sessions/--workspace--`) | this project's pi conversations; the key is `--`, the resolved project path without its leading `/` and with each `/` as `-`, then `--` | `pi --resume` finds nothing — the pi conversation is gone |
| `rc-state-<cage>` → `/home/agent/.claude-state` | cage-local agent state | state resets each recreate |
| `rc-history-<cage>` → `/commandhistory` | shell history | history resets each recreate |
| `rc-mise-cache-<cage>` → `/home/agent/.local/share/mise` | toolchain cache, per cage; only with `examples/mise/` | runtimes re-download each recreate |

**The two Claude session mounts are the ones people drop and regret.** They are
what makes "add a host, recreate, keep working" a two-minute interruption
instead of a lost session. The template flags them for that reason. rc does
not add them for you; `rc up` warns, naming the line, when a config lacks one.
Both are narrow on purpose (ADR-027 D5): the project's own key and a per-cage
sessions dir, so a cage cannot read or edit another project's transcripts or
memory. `rc up` creates the two host directories.

**Your agent setup is in the file too, not in this list.** Skills, commands,
agents, both `CLAUDE.md` files and the pi text pieces are read-only rows at
`/home/agent/.rc-context/<name>` that `rc` no longer adds (rip-cage-1spv); the
[cage-config skill](../SKILL.md#your-agent-setup-skills-commands-agents-claudemd-pi)
fills them, and a skill or agent that is a symlink needs its target's parent
mounted too. They are not session-survival mounts: a cold recreate re-reads the
host dirs, so nothing is lost with the cage.

---

## Read-only where read-only is enough

The skills, commands, agents and `CLAUDE.md` rows are read-only, and so is any host path whose content
the cage needs only to read. A read-write mount of a host file the HOST later
executes (agent config, hooks) would hand an agent that followed injected
instructions (ADR-024, in scope) a write into it.

**The host Claude config (`~/.claude.json`) is never mounted, at any mode.** It
holds user-scope `mcpServers` tokens, account metadata and per-project
history. `rc up` refuses a config that mounts it and covers it inside a mounted
tree (the `.claude.json` line in the protected-paths list). In-cage Claude
works from init's synthesised seed under `~/.claude`.

---

## What a recreate actually costs

**Lost:** only the guest's own ephemeral rootfs scratch. In practice that means
anything you installed at runtime inside the cage — an ad-hoc tool download
— that was neither baked into the image nor captured by a mount or a named
volume.

**Not lost:** the workspace, the Claude session, the named volumes, the
toolchain cache.

That is a narrow, documented trade. If you find yourself re-installing the same
package after every recreate, that package belongs in the **image** — see the
`cage-image` skill — not in a running cage.

---

## Mount rules that fail at boot, not at validation

- **Absolute paths, no symlinked component.** msb does not follow a host-side
  symlink in a bind source. On macOS `/tmp` → `/private/tmp` and `/var` →
  `/private/var`, so a `$TMPDIR` path must be resolved with
  `cd <path> && pwd -P` before it goes in the file. The failure reads
  `mount ...: Not a directory (os error 20)` and points at the mount, not at
  the symlink.
- **The source must exist.** A declared mount whose host path is absent fails
  the boot. Delete the line rather than pre-creating an empty directory to
  satisfy it — an empty directory mounted over a path the cage expects to find
  populated is a subtler failure than a missing line.

---

## Mounts rc adds that this file does not show

The one full list, with each entry marked floor, mechanic or default, is the
section "What `rc up` adds to the `msb create` argv" in
[`docs/reference/config.md`](../../../../docs/reference/config.md#what-rc-up-adds-to-the-msb-create-argv).
Read it before you write a mount line that might duplicate one. One action
stays yours: a skill symlink that is RELATIVE resolves against the cage home,
not the host, so it needs its own mount line from you.

Your own mounts go in the config, never in what rc adds.

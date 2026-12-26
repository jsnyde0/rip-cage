---
name: cage-image
description: "Extend the rip-cage base image: Dockerfile plus boot-descriptor fragment for a tool, runtime, database, multiplexer or guard. Use when the cage needs <X> or `rc build` refuses. Not the config (cage-config) or running it (cage-ops)."
---

# cage-image

Invoke this when what a cage needs is *inside the image*: a binary on PATH, a
server that starts at boot, a multiplexer that survives a detach, a command
guard. The artifact you produce is **one Dockerfile** (plus the files it copies)
that a human can read before `rc build` runs. You do not run `rc build` on a
shared host without saying so first — it moves the image tag every cage boots
from.

## Start here: the walk-away composition

**A cage that runs agents gets the walk-away composition by default** — and
running agents unattended is what a cage is for. That is base + herdr (the
supervisor multiplexer) + herdr-pi (pi's status extension) + a pinned pi
provider/model, walked through in
[`examples/compose-walk-away-cage.md`](../../../examples/compose-walk-away-cage.md).
Follow that recipe: it names the fragments and their order, and you read each
fragment fresh from its own directory rather than from a copy.

**Base-only is the exception:** one interactive shell with a human at the
keyboard, nothing to supervise. Choose it on purpose, not because it is the
first file you found.

*Done when:* plain `rc up <project>` attaches you to a herdr pane. herdr is the
only multiplexer the image declares, so a new cage picks it with no
`RC_MULTIPLEXER` set ([cli-reference](../../../docs/reference/cli-reference.md)).

## The whole model in four lines

1. Your Dockerfile starts `FROM ghcr.io/jsnyde0/rip-cage:latest` (the default
   image, with claude and pi), or `FROM ghcr.io/jsnyde0/rip-cage:floor` to
   compose your own agent set from the recipes.
2. Anything that must be installed as root goes between `USER root` and
   `USER agent`.
3. Anything that must **start** at boot also ships a small JSON fragment,
   merged into the cage's boot descriptor at build time with `rc-boot-merge`.
   A one-shot boot **step** is a file in the init hook folder instead.
4. `rc build --file <your Dockerfile>` builds it. One input, fixed argv.

There is no manifest, no tool registry, and no schema to satisfy. The
Dockerfile IS the composition ([ADR-031](../../../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D4).

**Every Dockerfile, walk-away included, is built on
[`examples/base/Dockerfile.snippet`](../../../examples/base/Dockerfile.snippet)** —
it is a complete working Dockerfile that adds nothing, with the two rules that
bite spelled out in its own comments. Read it before writing anything.

## Two rules that fail silently if you break them

Both are stated in `examples/base/`, and both were measured, not guessed:

- **End on `USER agent`.** An extension whose last `USER` is root boots a root
  shell with every mount stranded under `/home/agent` — silently, no error.
- **Never prepend to `PATH` to shadow a base-image tool.** The prepend survives
  into the interactive shell, but the base image's own wrappers resolve by
  absolute path and will not see it. You get half of each.

## Assert the tool is there, in the Dockerfile

```dockerfile
RUN which ripgrep
```

A `RUN` that fails the build is a stronger claim than a line saying a tool
should be present, because it is checked against the artifact. The retired
manifest had a "declared capability" field for this; a build-time assertion
replaces it and cannot drift from what actually shipped.

*Done when:* every tool your Dockerfile claims to add has a line that fails the
build if it is absent.

## When you also need a boot fragment

A tool you just want on PATH needs nothing but a `RUN`. A tool that **starts
something** needs to declare it:

```dockerfile
COPY boot-fragment.json /tmp/f.json
RUN rc-boot-merge /tmp/f.json && rm -f /tmp/f.json
```

Five kinds of declaration, and the schema for each:

| Array | For | Required fields |
|---|---|---|
| `daemons[]` | a server that runs for the cage's life (`user` optional: see below) | `name`, `start`, `health` |
| `multiplexers[]` | a session surface `rc up` attaches to (`user` optional) | `name`, `start`, `attach` |
| `tools[]` | how an agent binary launches, and (`state`) which guest dirs must outlive a recreate (no `init` field: `rc-boot-merge` refuses one; a boot step is a hook file, below) | `name` |
| `owned_dirs[]` | a folder under a user's home that msb may create root-owned (a mount's parent, a fresh named volume) and that user must write; `rc up` hands it over as guest root before init, since the agent has no ownership sudo | `user`, `path` (`recursive` optional) |
| `users[]` | a non-root user that no entry runs as (a setuid helper's target), so the floor checks it like an entry's `user`, and walks each of its `paths` as a tree that must hold nothing agent owns or can write | `name` (`paths` optional) |

A `daemons[]` or `multiplexers[]` entry may carry **`user`**: a non-root user your Dockerfile creates (`useradd -m -U <name>`, home `chmod 0700`, password left locked). Init then skips it, and `rc up` starts it after init as that user with no capabilities, in its home, with a fresh environment; `rc up` attaches to such a multiplexer as that user. Its hooks must not name `/tmp` (use `${TMPDIR:-/tmp}`, the user's own run dir), a daemon's `state_dir` must not name `/tmp` at all (put it under the user's home), and no name on `/usr/local/bin` and the other system bin dirs may link into agent's files: the floor probe refuses both. `tools[]` takes no `user`.

The authoritative schema is the `_readme` key inside the descriptor itself:
[`cage/boot/boot.json`](../../../cage/boot/boot.json). Read it there — it is
the file, so it cannot be out of date. It also carries the **daemon gotcha**
(prefix the real server with `exec`, and `health` is the liveness authority,
never the pid), which is the single most common way a fragment looks right and
is wrong.

`rc-boot-merge`'s own header states the merge rule and why merging is
mechanical rather than auto-wiring: [`cage/boot/rc-boot-merge`](../../../cage/boot/rc-boot-merge).

## When you need a step to run at every boot

A one-shot step (make a dir, copy a placeholder, check something) is a **hook
file**, not a fragment. Write an executable script and COPY it in:

```dockerfile
USER root
COPY --chmod=0555 my-step.sh /etc/rip-cage/init.d/50-my-step
USER agent
```

What init does with it — the contract lives in
[ADR-027](../../../docs/decisions/ADR-027-agent-substrate-projection.md) D3,
"The hook-folder contract":

- **Order:** by file name, byte order. Pick a two-digit prefix (`10-`, `50-`,
  `90-`); the floor probe always runs first.
- **When:** after init's generic steps, before the multiplexer and the daemons
  start, on **every** boot and resume. Make the hook idempotent.
- **As whom:** the agent, no sudo of its own. Root is only the floor's
  exact-argv sudo grants; a recipe cannot add a sudo line (the floor probe
  fails the boot on any extra grant).
- **Exit code:** 0 ok; **100 refuses the boot** (use it only for a fail-closed
  check); anything else is one WARNING and the boot goes on.
- **Variables:** `RC_WORKSPACE`, `RC_BOOT_DESCRIPTOR`, `RC_MULTIPLEXER`, `CAGE_HOST_ADDR`. Each
  hook is its own process; nothing it exports reaches the next hook.
- **Ownership:** the folder and every hook must be root-owned and not
  group/other-writable, and a hook must be a file, not a symlink — the floor
  probe refuses the boot otherwise. `COPY` gives root ownership already; never
  `--chown=agent`.

*Done when:* `rc up` on the built image prints `init hook 50-my-step: completed`.

## Where the Dockerfile must live

**Outside every path your cage config mounts.** `rc build` refuses a Dockerfile
inside a cage mount, fail-closed, with no opt-out — a cage that can edit its own
next image is not contained ([ADR-031](../../../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5).

`~/.config/rip-cage/images/` is a good home.

## What `rc build` will and will not take

```bash
rc build --file <path-to-Dockerfile>
```

That is the whole surface. `rc` hands docker a fixed argv — the file, a version
build-arg, a tag, and the file's own directory as context. **Anything else is
rejected before any docker call.** Express the rest in the Dockerfile, which is
yours to write. Set `RC_IMAGE` to build under a different tag.

Bare `rc build` builds rip-cage's own base image.

*Done when:* `docker image inspect <tag>` succeeds and reports the version
label you expect.

## Recipes

Each of these is a real, maintained directory under `examples/`. **Read the
recipe and paste its snippet; do not copy the snippet into this skill** — a
copy diverges from the thing it copied, which is exactly how the skill this one
replaced went stale.

| Want | Recipe |
|---|---|
| **agents running unattended — the default** | [`examples/compose-walk-away-cage.md`](../../../examples/compose-walk-away-cage.md) |
| the smallest complete Dockerfile | [`examples/base/`](../../../examples/base/) |
| a tmux session that survives detach | [`examples/tmux/`](../../../examples/tmux/) |
| a headless agent supervisor | [`examples/herdr/`](../../../examples/herdr/) |
| the same, run as a user its agents cannot reach | [`examples/herdr-owner/`](../../../examples/herdr-owner/) |
| a destructive-command guard (a speed bump over Bash text, not a barrier) | [`examples/dcg/`](../../../examples/dcg/) |
| Postgres + pgvector inside the cage | [`examples/postgres-pgvector/`](../../../examples/postgres-pgvector/) |
| the Claude Code session wrapper | [`examples/claude/`](../../../examples/claude/) |
| the pi coding agent | [`examples/pi/`](../../../examples/pi/) |
| herdr's pi extension alongside DCG | [`examples/herdr-pi/`](../../../examples/herdr-pi/) |

[`examples/README.md`](../../../examples/README.md) is the index, and the
`examples/compose-*.md` files are longer walk-throughs that wire several
recipes together; the walk-away one is where to start.

Guided paths through them:

- [`recipes/add-a-tool.md`](recipes/add-a-tool.md) — a binary on PATH, nothing
  starts. The common case.
- [`recipes/add-a-daemon.md`](recipes/add-a-daemon.md) — something has to run:
  a server, a multiplexer, a guard.

## References

- [`references/boot-descriptor.md`](references/boot-descriptor.md) — how the
  three arrays behave at boot, and the failures each one produces.
- [`references/build-inputs.md`](references/build-inputs.md) — why `rc build`
  takes one file and a fixed argv, and what that rules out.

## rip-cage blesses no tool

`rc`'s code names no optional tool — not a multiplexer, not a guard, not a
database. Adding one is a Dockerfile you write, with zero `rc` edits
([ADR-005](../../../docs/decisions/ADR-005-ecosystem-tools.md) D12). If a change
you are considering would put a tool's NAME inside `rc`, that is the signal it
belongs in a recipe instead.

Likewise: do not build a script that reads recipes and assembles a Dockerfile.
Composition is the judgment; automating it is the drift this design is holding
against.

## microsandbox itself

Your image is `docker build`-produced and msb-run, so building needs Docker;
running the stock image does not (`rc up` pulls it through msb). For anything about msb's own
image handling — loading, caching, inspecting — read the maintained skill at
`~/code/personal/superradcompany-skills/microsandbox/SKILL.md` rather than a
copy.

## Done condition — report this

1. **The Dockerfile path**, and that it resolves outside every mount in the
   cage config that will use the image.
2. **`rc build --file <path>` exited 0**, and `docker image inspect <tag>`
   succeeds.
3. **Every added tool has a build-time assertion** that would have failed the
   build if the tool were missing.
4. **If you shipped a fragment:** the cage boots and the thing it declared is
   live. Init runs each declared daemon's `health` at boot and warns on failure,
   so the evidence is in the `rc up` output — grep it for `[rip-cage] daemon`.
   Confirm independently by running the `health` command yourself:
   `msb exec <cage> -- sh -c '<the health command>'`. A fragment that merged
   cleanly but declares a daemon that never becomes healthy is a green build and
   a broken cage.

Name any of the four that is not green, and stop.

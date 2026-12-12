# pi recipe — cage-topology doc + init hook

Gives the pi coding agent a topology doc (network/filesystem orientation
inside the cage) and makes sure `~/.pi/agent/extensions/` exists before
anything tries to write into it. The pi binary itself ships in the base image
(`npm install`) — this recipe adds a small amount of glue on top of it.

Not floor, never on by default (ADR-005 D12 FIRM). This directory is a recipe
you compose; nothing in `rc` knows it exists.

## What is in here

| file | what it is |
|---|---|
| `Dockerfile.snippet` | the lines to paste into your own Dockerfile |
| `init.d/20-pi` | the init hook: creates `~/.pi/agent` and `extensions/`, links the staged pi substrate, logs pi's version, refuses the boot when pi is missing |
| `cage-pi.md` | the cage-topology doc, read directly by pi at its known path |

## Use it

1. Write your own Dockerfile outside every directory your cage config mounts —
   `rc build` refuses one inside a cage mount, fail-closed, no opt-out
   (ADR-031 D5(a)). `~/.config/rip-cage/images/` is a good home.

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:latest
   # ...paste Dockerfile.snippet here...
   ```

   Copy `cage-pi.md` and the `init.d/` folder next to it.

2. Build and point your cage config's `image:` key at the result:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

3. `rc up`. pi runs with no launch wrapping at all by default — see below.

## Running pi with no guard needs nothing composed

The base image's generic per-tool launch wrapper execs the real `pi` binary
directly whenever the boot descriptor's `tools[]` entry for `pi` declares no
`launch` command — which is exactly what this recipe alone ships (an init hook,
no `launch`). pi auto-discovers its own extensions from `/workspace/.pi/extensions/`
and `~/.pi/agent/extensions/` normally. There is no separate "no-guard" fragment
to compose — it is the out-of-the-box shape once you compose nothing more.

## The init hook

`init.d/20-pi` is an executable in the image's init hook folder
(`/etc/rip-cage/init.d`, [ADR-027](../../docs/decisions/ADR-027-agent-substrate-projection.md)
D3). It runs as the agent on every boot, after init's generic steps and before the
multiplexer starts. It does what base init and this recipe's old `tools[].init`
field used to do for pi:

- creates the container-local `~/.pi/agent` and hands it to the agent
  (`own-agent-dir pi-agent`, the floor's one ownership grant);
- creates `~/.pi/agent/extensions/` (fail-warn). herdr's
  `herdr integration install pi`, run by the herdr multiplexer's `start` hook
  ([`examples/herdr/`](../herdr/)), writes into that directory but does not
  create it; without the dir a fresh cage fails with "extension directory not
  found" (`rip-cage-fwp3`);
- logs where the cage-topology doc is, and links the host's staged pi substrate
  (`.rc-context/pi-skills`, `pi-prompts`, `pi-roles`, `pi-AGENTS.md`,
  `pi-SYSTEM.md`, `pi-APPEND_SYSTEM.md` rows of your cage config) into
  `~/.pi/agent`, leaving a destination that sits inside a mount alone;
- logs `pi --version`, and refuses the boot (exit 100) when `pi` is not in the
  image.

The hook's prologue maps every non-zero exit to 100, which refuses the boot. Fail-warn
steps, which never refuse: `own-agent-dir pi-agent` (`|| true`), the `extensions/`
mkdir (WARNING), and a substrate link whose destination sits inside a mount (WARNING,
link skipped). Every other failure refuses: `mkdir -p ~/.pi/agent`, a link or its
pre-removal failing, and pi missing from the image. The same file is baked into the
base `cage/Dockerfile` until the image split (`rip-cage-n7kw.11`), so stock images
behave the same with or without this snippet.

## Adding the DCG guard

Compose [`examples/dcg/`](../dcg/) alongside this recipe. Its own
`boot-fragment.json` declares `tools[].launch` for `pi` (pointing at the real
binary plus `-e <dcg-gate.ts>`) (`rc-boot-merge` replaces a `tools[]` entry by
name; the last fragment merged for a given tool name wins wholesale, it does
not combine fields). DCG's fragment declares only `launch`
([`examples/dcg/boot-fragment.json`](../dcg/boot-fragment.json)); this recipe ships
no fragment, so nothing of it is replaced. See
[`examples/dcg/README.md`](../dcg/README.md) for the OPEN/LOCKED posture choice.

## Adding herdr's semantic-status extension

Compose [`examples/herdr-pi/`](../herdr-pi/) — it is the worked example of
combining **two** recipes that both want to extend pi's launch line (DCG's
guard `-e` and herdr's status `-e`) into one `tools[].launch` value, since
`rc-boot-merge` cannot combine two fragments' contributions to the same field
automatically. Read it once; the same hand-composition move applies to any
third `-e` extension you add later (including a pi extension your own project
keeps on the host and mounts in via the cage config's own `mounts:` list,
analogous to the old subagent-extension pattern this recipe used to ship as a
separate fragment).

## Pinning pi's provider/model (headless throttle)

A fresh headless pi invocation defaults to resolving the Claude subscription
entitlement, which Anthropic throttles for third-party apps (400 "Third-party
apps now draw from your extra usage"). This only bites once pi runs unattended
long enough to hit it — interactively-driven pi with working subscription auth
never does. If you hit it, pin a static-key provider by adding `--model
<provider/model>` to whichever `tools[].launch` value you author for `pi` (a
plain `sh -c` command string — append the flag before `"$@"`'s implicit pass-
through). There is no shipped default value here: pick the provider/model that
matches your own auth.

## Two things worth knowing before you change this

**Resolution is by absolute path.** The base image moves the real `pi` binary
to `/usr/local/lib/rip-cage/bin/pi-real` and puts its own generic launch
wrapper at the original PATH name (ADR-031 D4). Any `launch` command you
declare should invoke `pi-real` at that absolute path, not `pi` — invoking `pi`
would recurse back into the wrapper.

**`tools[]` merges replace-by-name, they do not combine fields.** This is the
single most common mistake composing multiple pi recipes: two Dockerfile
snippets that each merge their own `{"name": "pi", "launch": "..."}` fragment
leave only the SECOND one's `launch` value in the descriptor — the first is
silently dropped, not appended to. `examples/herdr-pi/` is the worked example
of composing around this deliberately (ADR-005 D12: composition is the
composing agent's judgment, not something `rc` automates for you).

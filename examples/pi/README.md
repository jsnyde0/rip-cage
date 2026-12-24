# pi recipe — the pi coding agent, installed and wired into the cage

Installs pi on a rip-cage floor image: node (when the image lacks it), the `pi`
binary, `PI_CODING_AGENT_DIR`, the floor's launch wrapper in
front of the binary, a topology doc (network/filesystem orientation inside the
cage), the init hook that makes sure `~/.pi/agent/extensions/` exists before
anything writes into it, and pi's boot-descriptor entry.

Not floor (ADR-005 D12 FIRM). This directory is a recipe you compose; nothing in
`rc` knows it exists. The default rip-cage image is the floor plus this recipe and
`examples/claude/`. Until the image split (`rip-cage-n7kw.11.2`) `cage/Dockerfile`
still holds its own copy of the pi lines; the snippet is the version that stage
will paste.

## What is in here

| file | what it is |
|---|---|
| `Dockerfile.snippet` | the lines to paste into your own Dockerfile: node, the npm install, `PI_CODING_AGENT_DIR`, `rc-wrap-tool pi`, the files below |
| `boot-fragment.json` | pi's entry with no `launch`, so the floor probe's path-resolution check covers pi, and `state` naming `~/.pi/agent/sessions`, so `rc up` warns when a config persists no pi sessions; merged only when the descriptor names no pi yet |
| `init.d/20-pi` | the init hook: creates `~/.pi/agent` and `extensions/`, links the staged pi substrate, logs pi's version, refuses the boot when pi is missing |
| `cage-pi.md` | the cage-topology doc, read directly by pi at its known path |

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
   (`examples/pi/...`); `rc build` uses the Dockerfile's own directory as the
   build context, so copy this directory next to it as `examples/pi/`.

2. Build and point your cage config's `image:` key at the result:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

3. `rc up`. pi runs with no launch wrapping at all by default — see below.

## Running pi with no guard needs nothing composed

The floor's generic per-tool launch wrapper execs the real `pi` binary
directly whenever the boot descriptor's `tools[]` entry for `pi` declares no
`launch` command — which is exactly what this recipe alone ships (a bare
`{"name": "pi"}` entry). pi auto-discovers its own extensions from `/workspace/.pi/extensions/`
and `~/.pi/agent/extensions/` normally. There is no separate "no-guard" fragment
to compose — it is the out-of-the-box shape once you compose nothing more.

## The init hook

`init.d/20-pi` is an executable in the image's init hook folder
(`/etc/rip-cage/init.d`, [ADR-027](../../docs/decisions/ADR-027-agent-substrate-projection.md)
D3). It runs as the agent on every boot, after init's generic steps and before the
multiplexer starts. It does what base init and this recipe's old `tools[].init`
field used to do for pi:

- creates the container-local `~/.pi/agent`. When a config mounts a file under
  it, msb creates it root-owned; rc's own-dir step hands it to the agent before
  init, from the `owned_dirs` entry in this recipe's `boot-fragment.json`;
- creates `~/.pi/agent/extensions/` (fail-warn). herdr's
  `herdr integration install pi`, run by the herdr multiplexer's `start` hook
  ([`examples/herdr/`](../herdr/)), writes into that directory but does not
  create it; without the dir a fresh cage fails with "extension directory not
  found" (`rip-cage-fwp3`);
- answers pi's "Trust project folder?" question for `/workspace` (fail-warn; see
  "Project trust" below);
- logs where the cage-topology doc is, and links the host's staged pi substrate
  (`.rc-context/pi-skills`, `pi-prompts`, `pi-roles`, `pi-AGENTS.md`,
  `pi-SYSTEM.md`, `pi-APPEND_SYSTEM.md` rows of your cage config) into
  `~/.pi/agent`, leaving a destination that sits inside a mount alone;
- logs `pi --version`, and refuses the boot (exit 100) when `pi` is not in the
  image.

The hook's prologue maps every non-zero exit to 100, which refuses the boot. Fail-warn
steps, which never refuse: the `extensions/`
mkdir (WARNING), the project-trust entry (WARNING), and a substrate link whose destination sits inside a mount (WARNING,
link skipped). Every other failure refuses: `mkdir -p ~/.pi/agent`, a link or its
pre-removal failing, and pi missing from the image.

## Project trust

pi asks "Trust project folder?" before it loads a project's `.pi` files, and `pi -p`
skips them without asking. So that an unattended pi never stops there, the hook saves a
yes for `/workspace` in the cage's own `~/.pi/agent/trust.json` at each boot, unless
that file already answers for `/workspace` or `/`, `settings.json` sets
`defaultProjectTrust` or is not valid JSON, or the file is a symlink or inside a mount.
A "no" you pick in pi's own menu lasts until `rc up --replace`, which starts from a fresh
`~/.pi/agent`; to keep it, use one of the two ways below.

The cost: a hostile repo's `.pi/extensions` and `.pi/mcp.json` servers run as soon as
pi starts, unasked. The cage's mounts and egress rules still bound them. The claude
recipe answers Claude's own `/workspace` trust dialog the same way.

To turn it off, delete the block between the `project trust` markers in your copy of
`init.d/20-pi`, or mount your own `trust.json` holding `{"/workspace": false}` read-only
at `/home/agent/.pi/agent/trust.json`.

## pi conversations survive a recreate

pi writes each conversation under `~/.pi/agent/sessions/<project-dir-name>/`,
and in the cage the project is `/workspace`, so the dir is `--workspace--`.
The fragment declares `~/.pi/agent/sessions` as state, and the shipped config
template mounts this project's host dir there, so `pi --resume` finds the
conversation after `rc up --replace`. Delete the template line and `rc up`
warns that a recreate loses it. The cage-config skill fills the line's
placeholder.

## Adding the DCG guard

Compose [`examples/dcg/`](../dcg/) alongside this recipe. Its own
`boot-fragment.json` declares `tools[].launch` for `pi` (pointing at the real
binary plus `-e <dcg-gate.ts>`) (`rc-boot-merge` replaces a `tools[]` entry by
name; the last fragment merged for a given tool name wins wholesale, it does
not combine fields). DCG's fragment therefore repeats this recipe's `state`
line beside its `launch`
([`examples/dcg/boot-fragment.json`](../dcg/boot-fragment.json)). This recipe's own
fragment carries no `launch`, and the snippet merges it only when the
descriptor names no pi yet, so pasting this recipe after dcg cannot wipe the guard's
launch line. Paste dcg after this recipe anyway; that is the order that reads right. See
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

**Resolution is by absolute path.** The snippet's `RUN rc-wrap-tool pi` moves the
real `pi` binary to `/usr/local/lib/rip-cage/bin/pi-real` and puts the floor's
generic launch wrapper at the original PATH name (ADR-031 D4). Any `launch` command you
declare should invoke `pi-real` at that absolute path, not `pi` — invoking `pi`
would recurse back into the wrapper.

**`tools[]` merges replace-by-name, they do not combine fields.** This is the
single most common mistake composing multiple pi recipes: two Dockerfile
snippets that each merge their own `{"name": "pi", "launch": "..."}` fragment
leave only the SECOND one's `launch` value in the descriptor — the first is
silently dropped, not appended to. `examples/herdr-pi/` is the worked example
of composing around this deliberately (ADR-005 D12: composition is the
composing agent's judgment, not something `rc` automates for you).

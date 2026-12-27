# What's in the Box

The base image is `debian:trixie`, pinned by digest, built by one Dockerfile ([`cage/Dockerfile`](../../cage/Dockerfile)). It is the floor image plus three recipes, each pasted as a marked block: dev-tools, claude and pi.

This is what a cage gets by default. To leave a recipe out, build `FROM` the floor image (`rip-cage:floor`) and paste only the recipes you want. Everything else is yours to add with `FROM ghcr.io/jsnyde0/rip-cage:latest` and a `RUN` line; see the [`cage-image`](../../.claude/skills/cage-image/SKILL.md) skill.

## What the base image carries

| Tool | What it is for | Comes from |
|---|---|---|
| Claude Code | The agent | [`examples/claude/`](../../examples/claude/README.md) |
| pi-coding-agent | Multi-provider agent (Anthropic, OpenAI/Codex, Gemini, …); `pi --version` in the cage for the installed version | [`examples/pi/`](../../examples/pi/README.md) |
| Node 22 | JS/TS runtime | the claude and pi recipes |
| uv, `python3-venv` | Python projects and packages | [`examples/dev-tools/`](../../examples/dev-tools/README.md) |
| gh CLI | GitHub over HTTPS | dev-tools |
| `build-essential`, `pkg-config` | Compile C and C++, for packages that build on install | dev-tools |
| `wget`, `gnupg`, `xxd` | Small utilities | dev-tools |
| git, Python 3, `jq`, `curl` | What init, the floor probe and the boot scripts run | floor |
| zsh | The interactive shell | floor |
| floor probe | The fail-closed containment check; see [safety-stack.md](safety-stack.md) | floor |

**beads (`bd`) and Dolt are a recipe.** If a project tracks its work in a `.beads/` directory, add [`examples/beads/`](../../examples/beads/README.md).

**mise and bun are recipes too.** If a project declares tool versions (`.tool-versions`, `.mise.toml`, `.nvmrc`, yarn in `packageManager`), add [`examples/mise/`](../../examples/mise/README.md) and the cage installs them at boot. If it uses bun, add [`examples/bun/`](../../examples/bun/README.md).

**No multiplexer, and no command guard, are baked in.** `tmux`, `herdr` and a destructive-command guard are recipes in [`examples/`](../../examples/README.md); an image that declares one in its boot descriptor can be selected with `RC_MULTIPLEXER`. rip-cage blesses none of them ([ADR-005 D12](../decisions/ADR-005-ecosystem-tools.md)).

## The cage user model

The cage runs as `agent` (uid 1000), never root. Sudo is restricted to exact command paths in `/etc/sudoers.d/agent`, with no wildcards:

- `/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0` — init closes TIOCSTI keystroke injection each boot (the exact argv, so it can only lower the value)
- `/usr/sbin/sysctl -w vm.drop_caches=3` and `/usr/sbin/sysctl -w vm.compact_memory=1` — init's last step, `/usr/local/lib/rip-cage/drop-init-cache`, hands the page cache init itself filled back to the host (an idle cage ~540 → ~250 MB host memory). A default, not floor: turn it off with `RUN rm /usr/local/lib/rip-cage/drop-init-cache` (between `USER root` and `USER agent`) in your own Dockerfile

The agent holds no ownership grant. A folder msb creates root-owned (a mount's parent, a fresh named volume) is handed to its user by rc itself: before init, on every create and resume, rc runs own-dir (`share/rip-cage/guest-own-dir.py`) as guest root over the `owned_dirs` list in `/etc/rip-cage/boot.json` (the base declares none; the claude, pi and mise recipes declare theirs). own-dir refuses a symlink anywhere in the path, a path outside the user's home, and skips hardlinked files; a raw `chown` grant would follow a symlink to any root file.

There is no sudo for a package manager — no `apt-get`, `dpkg` or `npm -g`. Each runs arbitrary code as root, which would let a steered agent rewrite every root-owned guard ([ADR-002 D12](../decisions/ADR-002-rip-cage-containers.md)). System packages go in your `FROM ghcr.io/jsnyde0/rip-cage:latest` Dockerfile at build time; user-level installs (`uv`, `npm` without `-g`, `cargo`) need no root. A caged agent that needs a missing package asks the host to add it, the same loop as a denied egress host.

A hook in the init hook folder, `/etc/rip-cage/init.d`, runs as the agent under this same scope: it gets no sudo of its own, so root reaches a hook only through the exact lines above, and the floor probe refuses an image that adds any. The folder's contract (order, exit codes, variables) is in [ADR-027](../decisions/ADR-027-agent-substrate-projection.md) D3; the how-to is the [`cage-image`](../../.claude/skills/cage-image/SKILL.md) skill. Init itself names no agent: the claude, pi, codex and dcg boot wiring are hooks (`10-claude`, `20-pi`, `50-codex`, `80-dcg-guard`) under `examples/<recipe>/init.d/`. Until rip-cage-n7kw.11 the base image also carries `10-claude` and `20-pi`; the codex and dcg hooks arrive with their recipe snippets.

Anything installed at runtime outside a mount lives in the guest's ephemeral rootfs overlay, which does **not** survive a recreate. Anything you want to keep belongs in the image or behind a mount.

# Examples — Recipe Index

Every directory and standalone file here is a **recipe**: a concrete, legible
`Dockerfile.snippet` (plus a `boot-fragment.json` when it starts something)
that you paste into your own Dockerfile. Recipes are **inspiration**, not
validated machinery — rip-cage does not auto-scan or auto-install them. You
(or the agent acting for you) read a recipe, paste its `Dockerfile.snippet`
into a Dockerfile that extends the published base image, copy the other files
it asks for next to it, and run `rc build --file <path>`.

See [docs/reference/README.md](../docs/reference/README.md) for the composable-seam
catalog and [examples/base/](base/) for the smallest complete starting point.

---

## Whole-cage composition recipes — start here

Recipes that compose a full cage shape spanning multiple recipes at once —
read fresh each time rather than copied from a pre-built manifest, since there
is no manifest file for a delta to drift out of sync with.

**A cage that runs agents starts from the walk-away composition** — the
default for any unattended run. Base-only ([examples/base/](base/)) is the
exception: one interactive shell, nobody to supervise.

| Recipe | What it provides |
|---|---|
| [compose-walk-away-cage.md](compose-walk-away-cage.md) | Walk-away/headless multi-agent delta: herdr (supervisor multiplexer) + herdr-pi (status extension) recipes, and the pi provider/model pin (closes the headless-throttle footgun). Credential non-possession is a cage-config `secrets:` declaration, not a composed mediator. |
| [examples/dotpi-3bi/](dotpi-3bi/) | Factory socket-API drive delta on top of `examples/herdr/`: how a host-side orchestrator drives a cage's herdr pane via `pane run`/`pane read` (not interactive attach) — session-scoped socket path + explicit pane sizing, the two headless-herdr gotchas. See [dotpi-3bi/README.md](dotpi-3bi/README.md). |
| [examples/dotpi-factory/](dotpi-factory/) | A cage that hosts a whole dotpi factory, on top of `examples/herdr/` + `examples/claude/`: the dotpi CLIs as symlinks into a read-only mount of the host checkout, factory state (registry, mail, pacemaker and timer state, briefs) cage-local on named volumes that survive `rc up --replace`, the host reach-in facts, and the factory clock: one boot daemon running `pacemaker serve`, restarted by init whenever it exits (`restart: always`). See [dotpi-factory/README.md](dotpi-factory/README.md). |

---

## Guard recipes

These recipes compose on top of the containment floor to block classes of
dangerous commands. Omitting a guard means no command-guard for that class;
containment still holds. ([ADR-025](../docs/decisions/ADR-025-host-adoptable-dcg-policy.md),
[ADR-026 D2](../docs/decisions/ADR-026-containment-mediation-identity.md))

| Recipe | What it provides |
|---|---|
| [examples/dcg/](dcg/) | DCG (Destructive Command Guard) — builds the `dcg` binary from source (Rust builder stage) and bakes the guard wrapper engine + cage config + pi guard extension (`dcg-gate.ts`) + the Claude Code `managed-settings.json` hook. See [dcg/README.md](dcg/README.md). |

`examples/ssh-bypass/` (the ssh host-key-override guard) is **deleted, not
just undocumented** — it retired wholesale with the ssh cluster
([ADR-029](../docs/decisions/ADR-029-msb-migration.md) D3). Git now
authenticates over HTTPS + msb `--secret`; there is no ssh host-key-override
surface left to guard.

---

## Multiplexer recipes

Multiplexers provide the terminal session layer (persistence, attach/detach)
above the containment floor. A new cage takes the one multiplexer its image
declares; `RC_MULTIPLEXER=<name>` at launch picks among several (not a config
file field). Each provider needs a `multiplexers[]` boot-descriptor
entry (`start`/`attach`, plus an optional `new_session`).

| Recipe | What it provides |
|---|---|
| [examples/herdr/](herdr/) | herdr agent-supervisor: unix-socket headless supervisor with a TUI client. Installs herdr integrations for pi and claude at boot. See [herdr/README.md](herdr/README.md). |
| [examples/herdr-owner/](herdr-owner/) | herdr as its own user: the server runs as `owner`, every pane as `agent`, and agents cannot open its socket. For a cage holding something its agents must not reach. No agent-driven herdr and no integrations. See [herdr-owner/README.md](herdr-owner/README.md). |
| [examples/tmux/](tmux/) | tmux session persistence: creates a background `rip-cage` session, attaches on `rc up`. See [tmux/README.md](tmux/README.md). |

---

## Daemon recipes

Long-running localhost services in-cage agents talk to. Each is a `daemons[]`
boot-descriptor entry: `start`, `health`, optional `state_dir`.

| Recipe | What it provides |
|---|---|
| [examples/postgres-pgvector/](postgres-pgvector/) | Postgres 17 + pgvector as a plain unprivileged process, so a caged agent can run a DB-backed test suite with no docker in the cage and no containment-floor change. See [postgres-pgvector/README.md](postgres-pgvector/README.md). |

---

## Toolchain recipes

Language runtimes, package managers and command-line tools. The default image already
includes dev-tools; the others are yours to add.

| Recipe | What it provides |
|---|---|
| [examples/dev-tools/](dev-tools/) | gh, uv, the C toolchain and a few small utilities. In the default image; paste it yourself only when you build `FROM` the floor. See [dev-tools/README.md](dev-tools/README.md). |
| [examples/mise/](mise/) | The tool versions a project declares (`.tool-versions`, `.mise.toml`, `.nvmrc`, yarn in `packageManager`), installed at boot. See [mise/README.md](mise/README.md). |
| [examples/bun/](bun/) | bun, for projects that use it. See [bun/README.md](bun/README.md). |

---

## Issue-tracker recipes

| Recipe | What it provides |
|---|---|
| [examples/beads/](beads/) | beads (`bd`) and Dolt, for a project with a `.beads/` directory: the wrapper, a boot check, Claude's `bd prime` hooks and a roundtrip test. See [beads/README.md](beads/README.md). |

---

## Workflow recipes

Config-only recipes: no Dockerfile, no image change.

| Recipe | What it provides |
|---|---|
| [examples/workbench/](workbench/) | Repos cloned onto an agent-owned named volume instead of mounted, with a scoped GitHub token and a git credential helper, so commits and pushes are the bridge. Also the rule for repos inside a mounted folder (hidden by rc) and mixed folders. See [workbench/README.md](workbench/README.md). |
| [examples/memory/](memory/) | A memory tool's store as one host folder mounted read-write, plus the store variable under `env:`. Names the host-read risk (a prompt-injected cage writes a note a host agent later trusts) and compares host folder, named volume and forge clone. Off by default. See [memory/README.md](memory/README.md). |

---

## Mediator recipes — DROPPED

> **There is no manifest-declared MEDIATOR archetype, and no `rc`-side mediator
> launch, selection, or HTTP-CONNECT handoff surface left to recipe against**
> ([ADR-029](../docs/decisions/ADR-029-msb-migration.md) D2/D5,
> [ADR-031](../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2/D4).
> `examples/iron-proxy/`, `examples/mitmproxy/`, `compose-rc-with-iron-proxy.md`,
> and `compose-rc-with-mitmproxy.md` — which documented a co-located proxy
> `rc` launched and wired — are removed from this tree.
>
> Credential non-possession for the dominant secret (Claude's own auth, and any
> git host token) is a **default platform property** via msb `--secret`: a
> `secrets:` entry in the project's own cage config, `value:` deliberately
> omitted (msb resolves the real value from a same-named host variable at boot;
> the guest only ever sees a placeholder) — see the 2026-09-15 amendment in
> [ADR-031](../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md)
> D2 and [ADR-029](../docs/decisions/ADR-029-msb-migration.md) D5. If you need
> L7 content policy (method/path rules, request rewriting) beyond a per-host
> secret binding, that is fully **operator-composed and unwired** today — run
> a proxy yourself, outside `rc`'s declared composition surface.

**Alternative appliance (not a mediator):**

| File | What it covers |
|---|---|
| [compose-rc-with-clawpatrol.md](compose-rc-with-clawpatrol.md) | clawpatrol (Deno WireGuard appliance) — note on when this architecture applies; clawpatrol cannot plug into any `rc`-side mediator seam (none exists) and is an alternative appliance you run *instead of* rip-cage's own egress control, not a downstream mediator. |

---

## Agent recipes

Recipes that harden how an agent binary itself launches — session isolation,
a floor-lock hook registration, a cage-topology doc. Each declares a
`tools[].launch` boot-descriptor entry and/or an init hook file for an agent the
base image already installs (`claude`, `pi`) or one the recipe installs (`codex`).

| Recipe | What it provides |
|---|---|
| [examples/claude/](claude/) | Claude Code session-isolation wrapper. See [claude/README.md](claude/README.md). |
| [examples/pi/](pi/) | pi cage-topology doc + the extensions-dir init hook herdr's integration install needs. Running pi with no guard and no launch wrapping needs nothing composed at all — see [pi/README.md](pi/README.md). |
| [examples/pi-providers/](pi-providers/) | Host helper for in-cage pi on the OpenAI (ChatGPT) subscription: copies the host pi's openai-codex token into an msb secret and writes the guest's placeholder auth.json. Steps live in the cage-config skill's pi-providers recipe. See [pi-providers/README.md](pi-providers/README.md). |
| [examples/codex/](codex/) | The Codex CLI on the ChatGPT subscription, placeholder-only: installs `codex`, wraps it, and copies the helper's placeholder auth.json into `CODEX_HOME` at boot. Reuses the pi-providers helper and its `CODEX` secret. Names the exact flags a non-interactive launcher passes. See [codex/README.md](codex/README.md). |

---

## Launch-composition recipes

A recipe that shows **combining** multiple fragments — guard + multiplexer +
agent — into one `tools[].launch` value, since `rc-boot-merge` replaces a
`tools[]` entry by name and cannot combine two fragments' `launch` strings for
the same tool automatically.

| Recipe | What it provides |
|---|---|
| [examples/herdr-pi/](herdr-pi/) | The canonical composition worked example: herdr's pi semantic-status extension loaded alongside the DCG guard in one combined `launch` string, plus the herdr multiplexer. See [herdr-pi/README.md](herdr-pi/README.md). |

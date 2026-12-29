# The cage config

A project launches from **one file**. It is a native microsandbox `--conf` file — msb's own schema, not a rip-cage one — and it carries its lists in full. `rc` merges nothing into it ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2).

This page is the field reference. To **write** one, use the [`cage-config`](../../.claude/skills/cage-config/SKILL.md) skill; `share/rip-cage/cage.yaml.template` is the annotated template it copies from.

## Where the file lives

`rc up` takes the first of:

1. `rc up --conf <path>`
2. `$RC_CAGE_CONF`
3. `~/.config/rip-cage/projects/<cage-name>.yaml`

Always a host-side path **outside every mount the config declares** — a config that resolves inside a tree it mounts is refused before any msb call. A caged agent that could edit its own config could widen its own egress or mount your keys, which would make every mount-side rule advisory ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5a).

The cage name is derived, not chosen: the last two path components of the project directory, with a 4-character hash suffix on collision.

### Why one file and not two

msb overlays two `--conf` files **per field**, but **replaces lists**. So a defaults file plus a project overlay would silently drop the session mounts and the whole allowlist the moment the project file declared any of its own. Native layering is lossy on exactly the fields that matter here, and anything rip-cage built on top would be its own merge engine wearing msb's schema.

## Two rules that fail at boot, not at validation

- **Every host path must be absolute**, and must not traverse a symlink. msb does not follow a host-side symlink in a mount source; the mount fails when the VM boots. On macOS that means `/private/tmp/...`, never `/tmp/...`.
- **A mount source that does not exist fails the boot.** Drop the line rather than pointing it at a path you hope appears.

---

## Image and resources

```yaml
image: rip-cage:latest
cpus: 2
memory: 4G
workdir: /workspace

labels:
  rc.managed: "true"
```

`image:` selects the image — `rc` passes no image argument. Point it at your own `FROM ghcr.io/jsnyde0/rip-cage:latest` extension when you have one; `RC_IMAGE` overrides it — mostly for tests, and it is also the top rung of the expected tag the resume image check compares against (see [The image check on resume](cli-reference.md#the-image-check-on-resume)).

`cpus:` and `memory:` are what the cage gets. `rc up` passes `--cpus`/`--memory` to msb only when you give them on its command line, and then they override the config for that launch (msb's flag beats `--conf`); without them rc passes neither.

---

## Mounts

Two forms, in one list.

### Host paths

```yaml
mounts:
  - "HOST_PATH:GUEST_PATH"        # read-write
  - "HOST_PATH:GUEST_PATH:ro"     # read-only
```

`GUEST_PATH` is absolute. The options field after it is comma-separated: `ro`, `rw`, or `key=value` (`ro,uid=1000,gid=1000`). Neither path may contain `:` — msb rejects it in both forms and has no escape, so `rc up` refuses such a line before any msb call (`MOUNT_PATH_AMBIGUOUS`). Rename the directory, or mount a `:`-free parent or subdirectory.

The set that earns its place in almost every cage:

```yaml
mounts:
  # The project. Changes sync both ways, live. The cage may add 20 GB per start.
  - "/Users/you/code/my-app:/workspace:quota=20G"

  # THE TWO LINES THAT MAKE A CLAUDE SESSION SURVIVE A RECREATE.
  # Narrow on purpose: this project's own transcripts and a sessions dir of
  # this cage's own (ADR-027 D5).
  - "/Users/you/.claude/projects/-Users-you-code-my-app:/home/agent/.claude/projects/-Users-you-code-my-app"
  - "/Users/you/.claude/sessions/my-app:/home/agent/.claude/sessions"
```

**How much disk a cage can use** (measured on msb 0.8.5). Every limit counts what the cage *adds* and starts again at each cage start; files already there do not count. At the limit the cage gets "No space left on device" and the host keeps its space.

| Where the cage writes | Limit per start | To change it |
|---|---|---|
| The project (`/workspace`) | 20 GB in the shipped template | `quota=` on that line |
| Each `.git`, submodule git folder and `.beads` in the project, and each folder `rc` pins above one | the project's number again, for each one (`rc` mounts them separately and passes `quota=` on) | same line |
| Any other host path, session folders included | 4 GB (msb's default) | add `quota=` to its line |
| The cage's own disk | 4 GB (msb's default) | no config key; msb has only the `--root-disk` flag, which `rc` does not pass |
| **A named volume** (`rc-state-…`, `rc-history-…`) | **none** | msb refuses `quota` on a config's volume line |

So on the shipped template, a project with one repository, no submodules and one `.beads` can grow by at most 60 GB per start, and **a named volume can still fill the host disk**. A config written before the `quota=` line existed keeps msb's 4 GB on the project. A quota adds about a second to the start of a repo with 11,000 files, because msb counts them first.

**A file the host replaces can look missing in the cage for up to 5 seconds.** Many host programs save by writing a new file and renaming it over the old one: `git checkout`, most formatters, editors with safe-save. In a **directory** mount, `/workspace` included, a cage that looked that file up less than 5 seconds earlier gets "No such file or directory" until 5 seconds after its lookup, then sees the new content. Deleting and recreating a file does the same. Writing the file in place does not, nor does a file the cage had not looked up, nor a single-file mount. Measured on Linux with msb 0.8.5; macOS and other msb versions were not measured. The cause appears to be msb's cache of file names, and msb has no option to shorten it yet ([microsandbox#1551](https://github.com/superradcompany/microsandbox/issues/1551) asks for one). If a watcher or test run in the cage trips on it, retry for 5 seconds before treating the file as gone, or edit from inside the cage.

**The session mounts are not optional if you care about continuity.** Adding a host to the allowlist recreates the cage; without this project's transcripts and the cage's sessions on the host, the running conversation goes with it. The config owns these two lines; `rc` adds neither, and `rc up` warns when one is missing.

**The lines are narrow, not whole-directory (ADR-027 D5).** The first mounts only `~/.claude/projects/<project key>`, where the key is the project's resolved absolute path with every character outside `A-Za-z0-9` turned into `-` (the name Claude Code gives the project's directory; the claude recipe's init hook computes the same key from `RC_HOST_WORKSPACE`, the host project path `rc` exports). The second mounts a per-cage directory, `~/.claude/sessions/<cage name>`, at the guest's `~/.claude/sessions`. A cage therefore reads and writes its own project's transcripts and memory and nothing of any other project's. `rc up` creates both host directories when the config names them, so the bind sources exist before `msb create`. The shipped template carries them as placeholders (`<HOST_PROJECT_KEY>`, `<CAGE-NAME>`) and the `cage-config` skill fills them.

**Your agent setup is lines too**, covered next.

**The host `~/.claude.json` is never mounted** (ADR-027 D5). It holds user-scope `mcpServers` tokens, account metadata and per-project history, and anything the guest can read can leave over an allowed channel. `rc up` refuses a config that mounts it, and a `.claude.json` inside a mounted tree is covered (the `.claude.json` line in the [protected-paths list](../../share/rip-cage/protected-paths)). An operator who keeps their own copy of that list does not get the line (rc never merges the two); `rc up` prints a notice naming the shipped entries the copy lacks. What claude does instead depends on the shape:

- **Your own launcher in place of the claude recipe's session wrapper** (your image declares its own `tools[claude].launch`). The image sets `CLAUDE_CONFIG_DIR=/home/agent/.claude`. The recipe's init hook writes a minimal seed (`~/.claude/.claude.json.seed`, `hasCompletedOnboarding: true`) on every boot and builds `~/.claude/.claude.json` from it plus `hasSeenAutoDefaultNudge: true` and `projects["/workspace"].hasTrustDialogAccepted: true` (rip-cage-jimf.9, rip-cage-ps30), so neither onboarding, the auto-mode nudge nor the `/workspace` trust dialog stops an unattended start or a pane restored after a restart. A folder already trusted in that file stays trusted across boots; the rest of the old file is dropped. Claude asks once about a separate git repo below `/workspace`: trusting `/workspace` does not cover it. The seed carries no MCP servers or account data. That copy is **one shared writable file**: two claude instances in one cage without the session wrapper both rewrite it, which re-exposes the non-atomic-rewrite hazard of [ADR-006](../decisions/ADR-006-multi-agent-architecture.md) — run a second claude under the recipe's session wrapper instead.
- **With the `examples/claude` recipe as shipped** (the stock image). Its session wrapper treats the image default as unset and uses `~/.claude-sessions/<handle>`, seeded once from init's seed and then owned by that session dir. On every launch the wrapper sets `hasSeenAutoDefaultNudge: true` and `projects["/workspace"].hasTrustDialogAccepted: true` in that session's `.claude.json` (rip-cage-ik49), so the recipe path starts unattended past both. The hook's `~/.claude/.claude.json` is unused there.

A cage created before this rule held a seed copied from the host file; its first boot without the mount replaces that seed and `~/.claude/.claude.json` with the synthesised ones. A session dir the recipe wrapper seeded earlier is not rewritten.

### Agent setup: skills, commands, agents, CLAUDE.md, pi

`rc` adds none of these to the create argv. Each is a read-only line at a `/home/agent/.rc-context/<name>` path, the staging path the init hooks read: the claude recipe's hook (`examples/claude/init.d/10-claude`, also baked into the base image) **links** the directories into `~/.claude` and **copies** both `CLAUDE.md` files, and init links the pi pieces. The shipped template carries every line commented, with `<ABSOLUTE_PATH_TO_YOUR_HOME>` placeholders; the [`cage-config`](../../.claude/skills/cage-config/SKILL.md) skill uncomments the ones your HOME has a source for.

| Line's guest path (under `/home/agent/.rc-context/`) | Host source | Init does |
|---|---|---|
| `skills`, `commands`, `agents` | `~/.claude/skills`, `~/.claude/commands`, `~/.claude/agents` | links `~/.claude/<name>` to it |
| `global-claude.md` | `~/.claude/CLAUDE.md` | copies it to `~/.claude/CLAUDE.md`, then appends the cage section |
| `home-claude.md` | `~/CLAUDE.md` | copies it to `~/CLAUDE.md` |
| `pi-skills`, `pi-prompts`, `pi-roles`, `pi-AGENTS.md`, `pi-SYSTEM.md`, `pi-APPEND_SYSTEM.md` | the same name under `~/.pi/agent/` | links it into pi's agent dir |

- **Off switch: delete the line.** That piece is absent in the cage and nothing errors. Leave it as a comment and `rc up` stays quiet about that piece; with no mention at all, `rc up` warns that the config declares no row for a piece the host has (the old-config case), naming the exact line. When every row is still commented (the pristine template, the skill not run) `rc up` prints one stderr note, in text and `--output json` alike, saying the cage will have no skills, commands, agents, `CLAUDE.md` or pi text, and to run the cage-config skill's steps.
- **The source must exist.** A row whose host source is absent fails the msb boot, naming only a mount hash, so `rc up` refuses it when it would create or start the VM and names the row (`MOUNT_SOURCE_ABSENT` under `--output json`). Attaching to a cage that is already running only warns (msb validates sources at boot, and the running cage has booted); the next stop and start, or `--replace`, then refuses. Delete the row or restore the source.
- **The source must not be, lie inside, or contain the CCTOK secrets dir.** `rc up` refuses such a row (`SECRETS_DIR_INSIDE_MOUNT`), as it refuses a `patches` copy source there. The shipped skill step skips a piece whose resolved source lands inside it.
- **No write access to the folder `rc` runs from.** `rc up` refuses a read-write row whose source is, contains, or lies inside that folder (`RC_DIR_INSIDE_MOUNT`): an agent in the cage could edit the code and the lists your host runs next. To work on rip-cage in a cage, mount a second clone. A `:ro` row is fine. A project that is a git worktree of that folder is refused under the same code, because `rc` mounts a worktree's main `.git` read-write itself.
- **A symlinked source is written at its resolved path** (msb does not follow a host symlink in a mount source); dotpi's `~/.pi/agent/skills` is the usual case.
- **Never lines:** pi's `settings.json` and `models.json` (they stay the cage's own) and `auth.json` (pi's credential rides `secrets:`).
- **Mount the staging path, not the destination.** A row at `/home/agent/CLAUDE.md` makes init fail (the destination is read-only); a row at `/home/agent/.claude/skills` leaves init's link out and relative links unresolved.

**Symlinks inside skills, commands, agents and the pi skills, prompts and roles dirs.** In the guest the links are read where init placed them, so an **absolute** link needs its target mounted at the same absolute path, and a **relative** link needs its target at the path the guest resolves it to: the link's value applied to `/home/agent/.rc-context/<dir>` (`../ext/x` from `skills` is `/home/agent/.rc-context/ext/x`). `rc` computes no such mount. `rc up` names every link no row reaches, with the line to add:

```
  - "/Users/you/code/skill-src:/Users/you/code/skill-src:ro"  # symlink skills/abs-link -> /Users/you/code/skill-src/abs-skill
  - "/Users/you/.claude/ext:/home/agent/.rc-context/ext:ro"  # symlink skills/rel-link -> ../ext/rel-skill
```

It warns and does not refuse (the cage boots; only that link is broken), and the cage-config skill appends the lines. A running cage keeps the mounts it was created with, so an added row takes effect after `rc up --replace`. A row mounts the target's **parent**, siblings included, so one row covers every link into a monorepo; the printed line mounts the **target alone** when that parent would expose more than the piece: `$HOME` or an ancestor, a direct child of `$HOME` (`~/code`), or inside or equal `~/.claude`, `~/.pi`, `~/.config` or `$XDG_CONFIG_HOME`. No row is printed, and the link is named with the reason, for: a broken link; a link to a link (a chain: the guest cannot follow its second hop, so point the link at the final target); a target whose path holds `:`, a backslash, a tab or a newline (unmountable); a target that is or lies inside the CCTOK secrets dir, pi's `auth.json`, `settings.json` or `models.json`, `~/.claude/projects` or `~/.claude/sessions`; a target inside a hidden repo (mount that repo by its own `ro` line). `rc up` scans the directories your rows stage, so a link added after the config was written is named at the next `rc up`.

**Configs written before rip-cage-1spv have none of these lines** and lose the pieces on their next cage, because `rc` no longer adds them. `rc up` names each missing line (exact text, resolved paths) before the boot; adding them restores the cage. A running cage keeps what it was created with until `rc up --replace`.

### Named volumes

State msb owns, rather than the host filesystem. Map form, in the same list:

```yaml
mounts:
  - named: "rc-state-<cage-name>"
    target: /home/agent/.claude-state
    create: ensure-exists
  - named: "rc-history-<cage-name>"
    target: /commandhistory
    create: ensure-exists
  # only with the mise recipe (examples/mise/)
  - named: "rc-mise-cache-<cage-name>"
    target: /home/agent/.local/share/mise
    create: ensure-exists
```

`create: ensure-exists` makes the volume during `msb create`, so a fresh machine needs no setup step. The map form also takes `uid:` and `gid:` (integers), the owner of the volume's root directory; `uid: 1000` / `gid: 1000` makes it writable by the agent user. All three volumes carry the cage name; no writable cache is shared between cages ([ADR-015](../decisions/ADR-015-mise-toolchain-provisioning.md) D2). They survive a recreate. zsh in the cage writes its history to `/commandhistory/.zsh_history` when that row is there and the agent can write to it, else to `~/.zsh_history`, which a recreate wipes. Each boot repairs either file if it holds NUL bytes (zsh would drop the first typed line); one it cannot repair is moved aside to `.zsh_history.corrupt`. `rc destroy` removes exactly these three, `rc-state-<cage-name>`, `rc-history-<cage-name>` and `rc-mise-cache-<cage-name>` (`msb remove` alone would orphan them); every other named volume your config adds outlives it: list with `msb volume list`, remove with `msb volume remove <name>`. An older config naming one shared `rc-mise-cache`: rename the line, then `msb volume remove rc-mise-cache`.

### Repos inside a mounted folder are hidden

A git repo that sits inside a folder you mount read-write is hidden: at its guest path the cage sees one read-only directory holding a `README.md`, not the repo ([ADR-002](../decisions/ADR-002-rip-cage-containers.md) D11). `rc up` prints one line per hidden repo and guest path (`Hiding git repo /Users/you/code/tree/pkg at /tree/pkg: clone it onto your volume (cage-config skill)`); on `would_create` and `would_converge`, `rc up --dry-run` prints the same as `Would hide ...`, and `--dry-run --output json` carries them (on `would_attach` and `would_resume` too, as the current scan) under `hidden_repos` as `{host, guest}` entries. To work on a repo in place, mount the repo itself read-write on its own line. To work on a copy, clone it onto an agent-owned named volume ([`examples/workbench`](../../examples/workbench/README.md)).

The hidden set is fixed when the cage is created, as a label (`rc.hidden-repos-sha`). When it changes (a repo added to or removed from the folder), the next `rc up` recreates a stopped cage and says why; `--no-reload` refuses. A running cage keeps its mounts: `rc up` attaches, reports the guest paths the cage was created with, and says `rc up --replace` applies the change. A cage created before the label existed is recreated only if the config now hides something.

### Secret covers

An empty read-only file mounted over a secret the cage has no business reading. The cage sees the name and zero bytes.

```yaml
mounts:
  - "/Users/you/.config/rip-cage/empty:/workspace/config/local-secrets.toml:ro"
```

The covered file must sit inside a **read-write** mount. msb cannot create a file cover inside a read-only mount, and the cage dies at boot. For a secret inside a read-only mount, add its name to your protected-paths copy instead: `rc` covers listed files there from inside the cage (below).

These are **belt and braces**: the protected-paths rule already covers the well-known names automatically (see below). Write a line here for a secret whose name is *not* on that list and is specific to this project. This is Tier 1 of the [secret posture gradient](secret-posture.md).

---

## Secrets — credentials the cage never holds

```yaml
secrets:
  CCTOK:
    allow:
      - "api.anthropic.com"
    substitution:
      headers: true
      header_fields: ["authorization"]

env:
  CLAUDE_CODE_OAUTH_TOKEN: "\x24MSB_CCTOK"
```

`"\x24"` is YAML for `$`, inside double quotes only; the value is the CCTOK placeholder, escaped so it never appears verbatim ([auth.md](auth.md#the-one-mechanism) says why). Writing `$` there works too.

A `secrets:` entry binds a credential **name** to the hosts it may be injected toward. msb substitutes the real value on the wire toward those hosts only; the guest holds the placeholder, `$` followed by `MSB_<NAME>` — on disk, in its environment, in `/proc`, and in the config at rest.

**Name the header.** `substitution.header_fields` lists the one header the tool sends the credential in (`authorization` for CCTOK). Left out or empty, msb substitutes into every header toward the host, and a host that echoes a header hands the real value back ([secret-posture.md](secret-posture.md#the-header-echo-leak)).

**Leave `value:` out.** msb's schema has the field, and filling it would put the secret in a file you edit — the one thing this shape exists to avoid. Omitted, msb resolves the value from the **host environment variable of the same name** at boot.

**The `env:` line is what makes the binding reach the tool.** Claude Code reads a fixed variable name, so it gets the placeholder under that name.

> **This is the same `CCTOK` binding Claude Code's own login uses.** Put the `claude setup-token` value at `~/.config/rip-cage/secrets/CCTOK` — see [auth.md](auth.md) for the token and the `rc auth` check.

**Where the host variable comes from.** `rc up` reads the value from `$XDG_CONFIG_HOME/rip-cage/secrets/<NAME>` when that file exists and exports it for the launch — so an unattended run needs no pre-export. Otherwise export it yourself, or msb fails loud naming it. That directory is host-side, outside every cage mount, the same location class as the protected-paths list.

A credential sent toward a host it is not bound to is blocked and logged, not substituted. Full model, including the shapes this does **not** protect: [secret-posture.md](secret-posture.md).

---

## Network — the egress allowlist

```yaml
network:
  policy: none
  allow:
    - "api.anthropic.com:tcp:443"
    - "github.com:tcp:443"
```

`policy: none` is msb's default-**deny**: nothing leaves the cage except the hosts listed. Each entry uses the `<target>:tcp:443` form — name the port; a bare target opens every port.

The target takes any kind msb's rule grammar names (`msb create --help`, under `--net-rule`, "Target kinds"): a domain (`"github.com:tcp:443"`), a domain suffix (`"*.githubusercontent.com:tcp:443"`), an IP or CIDR (`"149.154.160.0/20:tcp:443"`) for a service with no name to allow, or a group (`"private:tcp:5432"`). An IP-allowed target on port 443 meets msb's TLS proxy while a secret is bound; see [egress.md](egress.md#strict-hostname-checking-msb-073). On msb 0.7.3+ a config that binds no secret also needs `strict: false`, or every name-allowed HTTPS host fails at the handshake ([egress.md](egress.md#strict-hostname-checking-msb-073)).

The full repair loop when something is denied, and what the denial does and does not log, is [egress.md](egress.md).

---

## What `rc up` adds to the `msb create` argv

This section is the one full list of what `rc up` puts on the `msb create` command line beyond the `--conf` file. Scope is the argv, not a set of functions: any code path in `cli/` that adds an argument is a row here, or `bash tests/test-config-list-matcher.sh` fails. `rc up --dry-run` prints the mounts, variables and flags it would run (`Would run: msb create ...`) but not the `--label` rows marked "always" below (the create path adds those inline), nor `-e RC_MULTIPLEXER`; only a real `rc up`, or the argv test fixture, shows every row.

**The one word.** Each row carries exactly one of:

- `floor` — safety: what `rc` never does, or refuses, against the caged agent. A config cannot remove it; you can only knowingly edit your own copy of a shipped list or image file ([ADR-005](../decisions/ADR-005-ecosystem-tools.md) D12).
- `mechanic` — computed per launch from the host or the cage name; a config line cannot hold it.
- `default <bead>` — an opinion `rc` hard-wires today. The named bead moves it into a visible config line you can delete ([ADR-027](../decisions/ADR-027-agent-substrate-projection.md) D5 direction). No row carries it today: the last ones (skills, commands, agents, both `CLAUDE.md` files, the pi text pieces, and the symlink-parent mounts) became config rows in rip-cage-1spv, below.

**Token notation.** The first column is what the test extracts from an argv: `FLAG KEY`. KEY is, for `-v` and `--mount-file`, the guest path plus `:ro` when read-only (prefixed `=` when the host path is the same string, a mirror mount, and `hidden:` when the host side is `rc`'s hidden-repo placeholder); for `--tmpfs`, the guest path; for `-e` and `--label`, `NAME=VALUE`, so a fixed value is part of the row (`-e CAGE_HOST_ADDR=host.microsandbox.internal`) and a computed one is `*`; for `-p`, `PORT:PORT`; for `--vsock`, `PATH:PORT`; for `--workdir` and `--log-level`, the value. A flag whose value `rc` computes per launch (`--conf`, `--name`, `--replace`, `--cpus`, `--memory`) stands alone, its value elided. `*`, `?` and `[...]` are glob characters; a row with one is a pattern for a class `rc` computes from your host, and the "When it appears" cell says what computes it. `[=/]*` opens a guest path: the class matches the leading `=` of a mirror mount or the leading `/` of any other. `{protected}` stands for a name on the protected-paths list. `-v /workspace/.git:ro` and `-v [=/]*/.git:ro` look alike but are different rows: the first is the one worktree pointer file `rc` rewrites (`mechanic`, one fixed path), the second is the read-only cover on any `.git` pointer file `rc` finds in a mounted tree (`floor`, a computed path). The "D5 row" column names the [ADR-027 D5](../decisions/ADR-027-agent-substrate-projection.md) table row a row implements, `-` where none; a D5 projection row would be `default`, never `mechanic`, and none is on the argv.

When the config line a mount sits in carries `quota=`, `nosuid`, `noexec` or `nodev`, `rc` adds the same options to its own `-v` mounts there (`-v /workspace/.git:quota=20G`), except that a read-only one gets no `quota=`; the rows leave them out. `nosuid`, `noexec` and `nodev` work in both forms: `"HOST:GUEST:noexec"` and `{bind: ..., target: ..., noexec: true}`.

**What the matcher refuses.** A row with no literal character in its key (`*`, `*?`, `/*`, `[!x]*`), a flag-less row (`*`, `--*`), and a bare `-v`, `-e` or `--label` are too broad and fail the list. A row whose name has no glob matches one argument per launch (start its last cell with `x2:` to declare two); an identical argument appears once, so a second `--conf`, or a second `-e` for one name, is a duplicate and fails. An argument that mounts a D5 projection guest path must match a `default <bead>` row.

**Out of scope: ambient state.** The list covers the argv. Ambient process state changes msb's behaviour with no argv token: exported `MSB_*` variables, the CCTOK secret export, `$HOME` and `$PATH`. They are outside this list and its ratchet.

| Token | Kind | D5 row | When it appears |
|---|---|---|---|
| `--conf` | mechanic | - | always: the cage's config file |
| `--name` | mechanic | - | always: derived from the project path |
| `--log-level trace` | mechanic | - | always: `trace`, which the denied-host fix-hint mines |
| `--replace` | mechanic | - | `rc up --replace` and a converge: a per-launch decision |
| `--workdir /workspace` | mechanic | - | always: `/workspace`; the flag beats the config's `workdir:` for that launch |
| `--cpus` | mechanic | - | only when you pass `rc up --cpus`; it beats the config's `cpus:` |
| `--memory` | mechanic | - | only when you pass `rc up --memory`; it beats the config's `memory:` |
| `-p [0-9]*:[0-9]*` | mechanic | - | only when you pass `rc up --port`: `PORT:PORT`, the port number is the computed part |
| `-v /workspace/.git-main` | mechanic | - | the project is a git worktree: the main `.git` mounted read-write |
| `-v /workspace/.git:ro` | mechanic | - | the project is a git worktree: the corrected `.git` pointer file |
| `-v /workspace/.beads` | mechanic | - | the project has a `.beads/`: mounted read-write over itself, so it cannot be renamed; or it is a redirect, or a worktree with no runtime data: the real `.beads/` mounted over it |
| `-v [=/]*/.git` | floor | - | a repo in a read-write mount (the guest path is the mount's guest root plus the repo's relative path, which `rc` computes): its `.git` directory pinned over itself, so the covers below have a fixed target (ADR-002 D11). Each folder between the mount's root and a repo with a config line of its own, a submodule of such a repo or a `.beads` is pinned the same way, so a cage cannot move the folder away and build the same path again. Such a pin has the folder's own path, so no row can name it, and it is one device per folder. Pins that do not fit under the device ceiling are left out, submodules first and `.beads` next, and `rc up` names each place left open |
| `-v [=/]*/.git/config:ro` | floor | - | a repo in a read-write mount: its git config read-only (ADR-002 D11) |
| `-v [=/]*/.git/config.worktree:ro` | floor | - | same: `config.worktree`, read when `extensions.worktreeConfig` is on |
| `-v [=/]*/.git/commondir:ro` | floor | - | same: the `commondir` pointer |
| `-v [=/]*/.git/info:ro` | floor | - | same: `info/` |
| `-v [=/]*/.git/hooks:ro` | floor | - | same: `hooks/` |
| `-v [=/]*/.git/worktrees/*/commondir:ro` | floor | - | same, per linked worktree (the worktree's name is computed) |
| `-v [=/]*/.git/worktrees/*/config.worktree:ro` | floor | - | same, per linked worktree |
| `-v [=/]*/.git/modules/*` | floor | - | a submodule's gitdir under `.git/modules/<name>`: pinned like the repo's `.git`, and its config, info, hooks read-only (the submodule's name and path are computed, so this one row names the pin and the covers) |
| `-v [=/]*/.git:ro` | floor | - | a submodule or linked worktree's `.git` pointer file, read-only |
| `-v /workspace/.git-main/*:ro` | floor | - | worktree mode: the main repo's config, info and hooks read-only |
| `-v /*/*/.beads` | floor | - | a `.beads/` with a database deeper in a read-write mount: the same pin, on it and on each folder above it |
| `-v /*/.beads:ro` | floor | - | a `.beads/` with no database (below a mount's root, or in a linked worktree): read-only as a whole |
| `-v /*/.beads/hooks:ro` | floor | - | the scripts the host's `bd` runs on create, update and close (ADR-002 D11); created empty when missing |
| `-v /*/.beads/redirect:ro` | floor | - | same: names another `.beads/`, whose hooks run; created empty when missing |
| `-v /*/.beads/.env:ro` | floor | - | same: may set `BEADS_DIR`; created empty when missing |
| `-v /*/.beads/config.yaml:ro` | floor | - | same: a `db:` key redirects; created empty when missing |
| `-v /*/.beads/config.local.yaml:ro` | floor | - | same: overrides `config.yaml`; created empty when missing |
| `-v [=/]*/.claude` | floor | - | a `lock` line of the [agent-config-paths list](cli-reference.md#the-agent-config-paths-list) names a file in this folder, and it exists at the root of a read-write mount: the folder pinned over itself, so it cannot be renamed away (ADR-002 D11). When that mount root also lies inside another read-write mount, each folder from the outer mount down to it is pinned the same way |
| `-v [=/]*/.claude/settings.json:ro` | floor | - | a `lock` line: project config a host program runs commands from, read-only where it exists at the root of a read-write mount |
| `-v [=/]*/.claude/settings.local.json:ro` | floor | - | same |
| `-v [=/]*/.mcp.json:ro` | floor | - | same |
| `-v [=/]*/.pi:ro` | floor | - | same: the whole folder |
| `-v [=/]*/.vscode:ro` | floor | - | same: the whole folder |
| `-v [=/]*/.envrc:ro` | floor | - | same; only when your protected-paths list does not already cover it |
| `-v [=/]*/.mise.toml:ro` | floor | - | same |
| `-v hidden:*:ro` | floor | - | a git repo nested in a read-write mount: hidden behind one read-only placeholder (ADR-002 D11) |
| `--tmpfs /*/{protected}` | floor | - | a directory whose name is a line of the protected-paths list, found inside a mounted tree: covered by an empty tmpfs (the path is computed from the tree; the matcher checks the last name is on that list) |
| `--mount-file /*/{protected}:ro` | floor | - | a file whose name is a line of the protected-paths list, found inside a read-write mounted tree: covered by an empty read-only file (the matcher checks the guest path's last name is on that list) |
| `--vsock */host-tool.sock:7700` | mechanic | - | a host-tool declaration exists beside the config ([ADR-032](../decisions/ADR-032-host-tool-line.md) D6) |
| `-e RC_MULTIPLEXER=*` | mechanic | - | always: the multiplexer name, `none` by default |
| `-e RC_HOST_WORKSPACE=*` | mechanic | - | always: the host project path; an init hook may derive what it needs from it (the claude hook derives Claude's project key, to unify the session key) |
| `-e CAGE_HOST_ADDR=host.microsandbox.internal` | mechanic | - | always: the host-gateway hostname |
| `-e PI_CODING_AGENT_DIR=/home/agent/.pi/agent` | mechanic | - | always: pi's own default made visible; goes once the stock image carries the pi recipe's ENV line (rip-cage-n7kw.11.2) |
| `-e GIT_AUTHOR_NAME=*` | mechanic | - | only when `git config user.name` is set on the host |
| `-e GIT_AUTHOR_EMAIL=*` | mechanic | - | only when `git config user.email` is set on the host |
| `-e BEADS_DOLT_SERVER_MODE=1` | mechanic | - | the project's `.beads/metadata.json` names a Dolt server mode |
| `-e BEADS_DOLT_SERVER_HOST=host.microsandbox.internal` | mechanic | - | same: the host-gateway hostname |
| `-e BEADS_DOLT_SERVER_PORT=[0-9]*` | mechanic | - | same, and `.beads/dolt-server.port` holds a valid port |
| `--label rc.source.path=*` | mechanic | - | always: the project path |
| `--label rc.cage-conf=*` | mechanic | - | always: which config file launched the cage |
| `--label rc.cage-conf-sha=*` | mechanic | - | always: the config's content hash, which makes converge-on-resume terminate |
| `--label rc.hidden-repos-sha=*` | mechanic | - | always: the hash of the repos `rc` hides |
| `--label rc.host-tools=[ap]*` | mechanic | - | always: `present` or `absent` |
| `--label rc.state-dir=*` | mechanic | - | only with a host-tool declaration |
| `--label rc.session.multiplexer=*` | mechanic | - | always |
| `--label rc.egress.config-override=*` | mechanic | - | always |
| `--label rc.auth.credential-mounts=real` | mechanic | - | always: a constant posture label |

**Not on the argv, so not rows.** Your agent setup: `~/.claude/skills`, `commands`, `agents`, both `CLAUDE.md` files, the pi instruction text (`skills`, `prompts`, `roles`, `AGENTS.md`, `SYSTEM.md`, `APPEND_SYSTEM.md`) and the targets of symlinks inside them are lines in **your config** ([Agent setup](#agent-setup-skills-commands-agents-claudemd-pi)), never `rc` additions. Reading and exporting the CCTOK setup-token for msb `--secret` happens in `rc`'s own process, not on the command line. A protected file inside a read-only mount is covered in-guest after boot and never reaches msb (`Would cover <path> in-guest`). The Claude preferences file, `~/.claude/output-styles` and the `~/.claude/projects` and `~/.claude/sessions` mounts are lines in your config, never `rc` additions ([ADR-027](../decisions/ADR-027-agent-substrate-projection.md) D5). `--env-file` lines you pass to `rc up` become `-e` arguments of your own naming, which the matcher does not know.

**The match is scripted.** `uv run tests/lib/config-list-match.py --list docs/reference/config.md --argv <snapshot>` reads this table and an argv snapshot and names every token no row matches. `bash tests/test-config-list-matcher.sh` runs it over the argv of `rc up` under an empty and a populated `$HOME`; `bash tests/test-argv-ratchet.sh` runs it over the live argv of those two and of a third scenario that lights every optional branch (`--port`, `--cpus`, `--memory`, `--replace`, a host-tool declaration, a nested repo, a protected name) and its `--dry-run` argv. A row no scenario exercises (a worktree) is still a row: add a fixture line when you add the argument.

## The floor you do not write: protected paths

`share/rip-cage/protected-paths` is a shipped list of known credential locations — ssh, cloud, gpg, kube, env files. Before any msb call, `rc up`:

- **refuses to launch** a config that mounts a listed path directly;
- **covers** any listed path found inside a mounted tree, at any depth (an empty read-only file over a file, an empty tmpfs over a directory). Two line prefixes, defined in the list's header: `file:` covers files only (the shipped `file:credentials` leaves an SDK's `lib/credentials/` directory visible), and `prune:` keeps the scan out of dependency trees (`node_modules`, `.venv`, `venv`, `site-packages`);
- **covers a listed *file* inside a *read-only* mount from inside the cage.** msb cannot create a file cover there (the cage would die at boot; upstream [microsandbox#2000](https://github.com/superradcompany/microsandbox/issues/2000)), so `rc` mounts the tree without one and, after boot and before init, runs `mount --bind -o ro <empty> <file>` as guest root for each such file. Every resume re-applies them. If any cover fails, `rc up` stops the cage before init and names the file; the floor probe then asserts each covered file reads empty (`file-covers`). `rc up --dry-run` lists them as `Would cover <path> in-guest`. A listed directory inside a read-only mount is covered by msb, as before;
- **refuses to launch** a mount line it cannot read unambiguously — a `:` inside a host or guest path — rather than scan the wrong tree;
- **aborts** if the list is unreadable.

**Strength.** A cover is a visibility default, not a boundary — in-guest or msb-native alike. It stops the accident and the injected instruction; in-guest root can `umount` any cover and read what is underneath. The agent's own sudo grant does not reach root ([ADR-002 D12](../decisions/ADR-002-rip-cage-containers.md)), but anything else that does undoes the cover. A cover nothing in the cage can undo is an open question, not a shipped property.

You do not declare this, and a cage config cannot point at the list. It is operator-editable *configuration* — `$RC_PROTECTED_PATHS`, then `$XDG_CONFIG_HOME/rip-cage/protected-paths`, then the copy shipped beside `rc` — but it is not part of a cage's composition ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2/D5d, [ADR-023](../decisions/ADR-023-secret-path-mount-denylist.md)).

## Choosing a multiplexer

`RC_MULTIPLEXER` selects one, and the image's boot descriptor must declare it — otherwise `rc up` refuses before any msb call and names what the image does declare. Unset, a new cage takes the one multiplexer the image declares, or `none` when it declares zero or several. Which multiplexer, and whether one at all, is composition, not config ([ADR-005 D12](../decisions/ADR-005-ecosystem-tools.md)); see [`cage-image`](../../.claude/skills/cage-image/SKILL.md).

---

## Two things never to do

- **Never edit this file from inside a cage.** It is host-side by design and not reachable from the guest. An in-cage agent that needs a host added [surfaces the request in prose](../../.claude/skills/cage-ops/SKILL.md) and waits.
- **Never write a real secret into it.** Not in `secrets.<NAME>.value`, not in `env:`, not in a mount source's name. The file is meant to be readable, reviewable and diffable.

## See also

- [`cage-config`](../../.claude/skills/cage-config/SKILL.md) — the skill that writes this file
- [egress.md](egress.md) — the denied-host repair loop
- [secret-posture.md](secret-posture.md) — which credentials are worth the non-possession rework
- [cli-reference.md](cli-reference.md) — `rc up`'s flags, and what a recreate keeps
- [ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2 — why one native file replaced the layered rip-cage schema

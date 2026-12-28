# Safety Stack

The layers that contain a caged agent, and what each one actually covers. They target the threat model in [ADR-024](../decisions/ADR-024-prompt-injection-threat-model.md): honest-mistake accidents, plus a non-adversarial agent following hostile instructions injected via fetched content or workspace files.

**Layers, not walls.** No single layer stops a motivated attacker, and none is claimed to.

## The floor — always on

These hold no matter what you compose into the image:

- **The microVM boundary.** msb runs the cage as a separate kernel on virtualized hardware.
- **Default-deny egress and DNS** at that boundary. Nothing leaves except the hosts the config names. See [egress.md](egress.md).
- **Credentials the guest never holds.** msb `--secret` binds a credential to named hosts and injects it on the wire; the guest sees a placeholder. See [secret-posture.md](secret-posture.md).
- **A non-root agent user** with narrowly scoped sudo (see [whats-in-the-box.md](whats-in-the-box.md)).
- **The protected-paths mount rule** — host-side, before the cage exists. See below.
- **The floor probe on the built image** — it inspects the artifact, not a declaration describing it. See below.

## The floor probe

`/usr/local/lib/rip-cage/floor-probe.sh` is baked `root:root 0555` into the image. Init runs it **before any other work** at every boot, and `rc test` runs it before any other suite. There is no opt-out; a failing check stops the boot.

It checks the artifact: that the agent user is non-root and its home is where the mounts land, that sudo's scope is what the Dockerfile set, that release-marker mode and owner are right, that the git-hooks deny entry is present, that each floor wrapper on `PATH` resolves to the floor's own file **as an interactive login shell resolves it**, that guard files are root-owned and not world-writable, and that `python3` is where init expects it. The probe's own file header carries the list with the `cage/Dockerfile` line each one guards.

Two of those checks exist because the obvious version was too weak to catch the real damage:

- **Home, not just non-root.** A `USER <anyone>` line in an extension image boots silently with `$HOME` somewhere else, while every host mount stays stranded at `/home/agent`. Asserting non-root would pass that image.
- **PATH resolution, not PATH order.** Presence on `PATH` proves nothing when an extension's `ENV PATH` prepend shadows `/usr/local/bin` in the login shell, so the check resolves each wrapper through `zsh -i`.

Nothing here asserts read-only-ness from a mount table: `mount -o remount,rw` returns 0 and flips the guest's table while the write still fails `EROFS`, so only an attempted write proves it. Mount modes are the protected-paths rule's half anyway.

Rationale: a check that reads a declaration can be lied to by the declaration ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5b).

## The protected-paths mount rule

A shipped list of known credential locations — ssh, cloud, gpg, kube, env files — as plain data an operator may edit. Before any msb call, `rc up` refuses to launch a config that mounts a listed path (or reads one through a `patches` copy src, `patch_files`, `mounts[].disk` or a host-path `image`), covers any listed path found **inside** a mounted tree, and aborts if the list is unreadable. If msb cannot express a cover, `rc up` refuses rather than proceeding.

This is what stops a config from showing your ssh keys into a cage. The floor probe guards what is *in* the image; this guards what is *mounted into* the cage ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2/D5d, [ADR-023](../decisions/ADR-023-secret-path-mount-denylist.md)). Resolution order and the one-shot override are in [cli-reference.md](cli-reference.md#the-protected-paths-refusal).

The list lives host-side only — `$RC_PROTECTED_PATHS`, `$XDG_CONFIG_HOME/rip-cage/protected-paths`, or the copy beside `rc` — never a path a cage config can point at. A caged agent that could edit the list could delete the line protecting the thing it wants, which would make every other mount-side rule advisory.

## bypassPermissions, and the deny rules that survive it

Claude Code runs with `bypassPermissions` in `settings.json`, so the permission allowlist does not gate commands. The `permissions.deny` entries **do** still fire — `Edit(.git/hooks/*)` blocks matching Write and Edit tool calls even in bypass mode (Claude Code matches file writes against `Edit(path)` rules only; a `Write(path)` rule is inert and warns at start), because deny is enforced by the permissions system independently of the mode.

The `permissions.allow` array is therefore documentation of intent rather than a control under this mode. Read it in `cage/agent/settings.json`; this page deliberately does not copy the list, because a copy drifts.

The host's own tools read files inside the project too, and some of those files name commands. So `rc up` mounts a repo's git config, hooks and pointer files read-only in every read-write mount ([ADR-002](../decisions/ADR-002-rip-cage-containers.md) D11).

Agents, editors and shell tools do the same with files of their own. So `rc up` also makes these read-only where they exist at the root of a read-write mount: `.claude/settings.json`, `.claude/settings.local.json`, `.mcp.json`, `.pi/`, `.vscode/`, `.envrc` and `.mise.toml`. The rest of `.claude`, skills included, stays writable. To change a locked file, or to switch to a branch that changes one, do it on the host. Inside the cage, `git switch` to such a branch goes through but keeps the old file (`unable to unlink old '.mcp.json'`) and shows it as modified, so do not commit it there.

`rc up` locks only a plain file or folder that is there at launch, and creates none. It prints a warning naming the ones that are absent or symlinks, because a cage could create or replace those. It does not look in subfolders. Before you open a project on the host in an agent or editor, look at any such file a cage added or changed. When a file appears later, read it first, since the cage may have written it; then `rc up --replace` locks it. A config line that mounts one of these a second time, such as `<project>/.pi:/pi2`, leaves it writable there; `rc up` names such lines. If a program in the cage must write in a folder inside `.pi/`, give that folder a read-write line of its own, such as `<project>/.pi/factory:/workspace/.pi/factory`. On macOS the locks may miss another spelling, such as `.MCP.json`: that is untested. The list is the `lock` lines of [the agent-config-paths list](cli-reference.md#the-agent-config-paths-list).

**Folders above a repo stay where they are.** A cage could rename a folder above a repo and build the same path again with its own git config, which your git would then run. So `rc up` mounts each folder on the way over itself when it leads to a repo that has a config line of its own, a submodule of a mounted repo, or a `.beads` that holds a database or a `redirect`. The cage can still work inside these folders. It cannot rename or delete them, and a hard link or a program's rename into or out of one fails (`Invalid cross-device link`); the `mv` command copies instead. Each pinned folder may also grow by the project's `quota=` again. When the cage has no devices left for a pin, it starts without it and `rc up` names the place and, where there is one, the config line that closes it. Not pinned: folders above any other repo in a subfolder, above a `.beads` with neither, and above linked worktrees' folders in `.git/worktrees`. A cage can build a repo of its own at such a path, so look before you run git in a subfolder a cage could write. A cage you already have gets the pins at `rc up --replace`.

**If you use `bd` on the host, set `BD_NO_HOOKS=1` there.** `bd create`, `update` and `close` run scripts from a `.beads/hooks` folder, and a cage can write in `.beads`, so one of those commands could run a cage's script as you. Add `export BD_NO_HOOKS=1` to your shell's startup file and restart running programs that use bd. With it on, those three commands run no hook, your own included, whatever a cage wrote. `rc up` warns when a cage can write a `.beads`, or make one in a project that has none yet, and the switch is off where you ran `rc`; it cannot see a program that was started without it.

As a second layer, `rc up` makes five paths in each `.beads` read-only. This stops the direct ways, not all of them. When one is missing, `rc up` creates it empty in your project right before the cage is created, and names it: `.beads/hooks/` (a folder), `.beads/redirect`, `.beads/.env`, `.beads/config.yaml` and `.beads/config.local.yaml`. bd reads an empty one as absent. In a git repo only `config.local.yaml` shows up as untracked. A project without a `.beads` gets none.

`rc up` refuses when `.beads` is a symlink to something that exists on the host, or when one of the five is a symlink, has the wrong type or cannot be created. With `--output json` the code is then `BEADS_COVER_REFUSED`, and `error` carries the reason and the fix. A `.beads` symlink that leads to nothing on the host is treated as no `.beads` yet: the cage starts, nothing is mounted or created for it, and the warning above is printed.

**Syncing beads from the host:** after a cage has worked in a repo, a plain host `bd dolt push` or `bd dolt pull` can run a command the cage chose, through the git cache and the remote URL in Dolt's own state. `BD_NO_HOOKS` does not cover this. Stop the cage, then from the project root:

1. Look at the remote. The `url` of `origin` must be exactly your own: the host is what follows the last `@`, and it must not be this machine. If anything differs, do not sync.

   ```bash
   bd dolt remote list --json | LC_ALL=C cat -v
   ```

2. Sync (`pull` works the same way):

   ```bash
   find -L .beads/embeddeddolt -maxdepth 3 -name git-remote-cache -exec rm -rf {} + && DOLT_SSH_COMMAND=false GIT_ALLOW_PROTOCOL=https:ssh bd dolt push
   ```

Step 2 deletes Dolt's git cache, which is downloaded again, lets git use only https and ssh, and turns off Dolt's own ssh transport (a `git+ssh://` remote still works). Git settings alone are not enough: at least one command setting in that cache cannot be overridden.

**One user per host.** msb writes each cage's runtime logs readable and writable by every user of the machine (mode 0666, msb 0.8.5); its database is private (0600). `rc doctor` reads those logs. What keeps other users out is your home folder's own mode, so keep it closed to them (`chmod 750 ~` or tighter). rip-cage assumes nobody else on the machine is hostile.

## Command guards — composable, not floor

The base image bakes **no** PreToolUse command-guard hook. A guard is something you compose ([ADR-025](../decisions/ADR-025-host-adoptable-dcg-policy.md) D2, [ADR-026](../decisions/ADR-026-containment-mediation-identity.md) D2: command-string policy is composable, not floor). Omitting one means no command-guard for that class of commands; everything under "The floor" above still holds.

`examples/dcg/` is one such recipe — a destructive-command guard whose rules match the whole command string unanchored, so chaining with `&&`, `;` or `||` does not slip past them. It is an example, not a blessed default: rip-cage names no tool ([ADR-005 D12](../decisions/ADR-005-ecosystem-tools.md)).

> **Why no compound-command blocker?** One existed until 0.6.0. Its only real purpose was defeating permission-allowlist prefix-matching — Claude Code matches the *first* command, so an allowlisted `git add` followed by `&& rm -rf` could slip through. Under `bypassPermissions` the allowlist gates nothing, so that protection is moot, and a whole-command-matching guard covers the destructive class regardless of chaining. See [ADR-002](../decisions/ADR-002-rip-cage-containers.md) D5.

## Verifying it

```bash
rc test <cage-name>      # floor probe first, then the rest of the suite
```

The suite runs against your composed image. A check that depends on a recipe you did not compose reports `SKIP` with a reason.

# dcg recipe — destructive-command guard

Builds the DCG (Destructive Command Guard) binary from source and wires it in
front of every Bash tool call, so a destructive command (a recursive delete
targeting root or home, a raw-disk `dd`, a format op, and more) gets refused
instead of executed.

DCG is **NOT floor** (ADR-025 D2, ADR-026 D2). It is a composable recipe.

**DCG is a speed bump, not a barrier.** It matches the text of a Bash command.
A command built from variables (`g=git; $g ...`), computed by an interpreter
(`node -e`, `python -c` with a concatenated verb), or written to a file with
the Write tool and then run with `sh file` reaches the same destruction
without matching. Write and Edit are not guarded at all. It catches the
obvious accident; the mount layer and the msb microVM boundary are what hold
(rip-cage-rsh9.10).
Without it, containment still holds via the other layers (the msb microVM
boundary, default-deny egress) — there is simply no command-level guard.
Nothing in `rc` names it; this directory is a recipe you compose.

## What is in here

| file | what it is |
|---|---|
| `Dockerfile.snippet` | the lines to paste into your own Dockerfile — a builder stage plus a wiring block |
| `boot-fragment.json` | the `tools[].launch` declaration that loads the guard into pi's launch, merged at build time |
| `managed-settings.json` | the Claude Code floor-lock — a `PreToolUse` hook calling `dcg-guard`, which Claude Code merges un-suppressibly |
| `build-dcg-from-source.sh` | the from-source build script, run inside the isolated builder stage |
| `dcg-guard` | the wrapper engine — pins config, strips override variables, execs the binary |
| `config.toml` | the cage-owned DCG config |
| `rip-cage-extra-rules.yaml` | recipe rules for destructive shapes no pinned pack covers (`find -delete`) |
| `ripcage-testsentinel-rule.yaml` | a sentinel fixture used by the recipe's own smoke test |
| `dcg-gate.ts` | the pi-agent guard extension — a TypeScript pi extension that shells out to `dcg-guard` |
| `smoke.sh` | the recipe's behavioral test, run by `rc test` |
| `init.d/80-dcg-guard` | the init hook that verifies the wrapper, config and pi guard at every boot and refuses the boot (exit 100) when one is wrong; copy the `init.d/` directory next to your Dockerfile |

## Use it

1. Write your own Dockerfile outside every directory your cage config mounts —
   `rc build` refuses one inside a cage mount, fail-closed, no opt-out
   (ADR-031 D5(a)). `~/.config/rip-cage/images/` is a good home.

   Paste the builder stage from `Dockerfile.snippet` **before** your own
   `FROM ghcr.io/jsnyde0/rip-cage:latest` line, and the wiring block **between**
   that line and `USER agent`:

   ```dockerfile
   # ...paste the builder-stage lines here, their FROM line included...

   FROM ghcr.io/jsnyde0/rip-cage:latest
   USER root
   # ...paste the wiring-block lines here...
   USER agent
   ```

   Copy every other file in this directory (the `init.d/` folder too) next to your Dockerfile — the
   `COPY` lines read from the build context, which is that Dockerfile's own
   directory.

2. Build and point your cage config's `image:` key at the result:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

3. `rc up`. Every pi invocation now routes through the guard.

## Adding a rule

Edit `config.toml` (the cage-owned DCG config) or add a custom rule file
alongside `ripcage-testsentinel-rule.yaml`, then re-`rc build`. The `core` pack
is force-enabled by DCG regardless of this file — its sole job is to parse
successfully, which suppresses the agent-writable user-layer
`~/.config/dcg/config.toml` DCG would otherwise also read (upstream config.rs —
the user layer loads only when the cage's own config path is unset). **Do not
delete `config.toml`** — a missing or malformed cage config silently re-opens
that hole.

## How DCG works

`dcg-guard` (the wrapper, root-owned so the agent cannot replace or weaken it):

1. `cd`s to a root-owned, `.git`-free directory so DCG's own project-config
   discovery never walks up to `/workspace` and finds an agent-written
   `/workspace/.dcg.toml`.
2. Pins the config path to `config.toml` above.
3. Strips `DCG_*` overrides that could weaken policy.
4. Denies any hook input over 64 KiB itself. dcg v0.4.0 allows, unchecked,
   input over its own limits (256 KiB hook input, 64 KiB command), so a
   padded destructive command would otherwise pass. Long content belongs in a
   file written with the Write tool, run by a short command.
5. Runs the pinned `dcg` binary with the buffered stdin, and passes on its
   allow (exit 0) or deny (exit 2). If `dcg` is missing, not executable,
   killed by a signal or exits with any other code, the wrapper denies
   (fail-closed). It also denies when `dcg` takes over 4 s, and when `dcg`
   exits 0 printing something that is not a hook decision (a JSON object
   with `hookSpecificOutput.permissionDecision`), matching `dcg-gate.ts`.

**dcg aborts when its reader quits early.** If you run dcg by hand with its
output piped into something that exits before reading it all
(`dcg --version 2>&1 | true`, `| head -1`), dcg panics on the failed write
(`failed printing to stderr: Broken pipe`), then aborts with a core dump
(`fatal runtime error: Failed to grow TLS destructor list`, exit 134). This
is dcg v0.4.0's own behavior, the same on the host, under `docker run` and
in a cage. Read its whole output instead (`dcg --version 2>&1 | grep ...`,
or capture it with `$(...)`). `dcg-guard` already does, and it denies on any
abnormal exit, so the guard is not affected (rip-cage-i8ft).

**Never invoke `/usr/local/bin/dcg` directly from a hook** — always go through
`dcg-guard`. Without this recipe composed, a hook that calls `dcg-guard`
directly finds no binary and fails open (non-blocking), printing a hook error
on every call. That is why this recipe, not an agent recipe, ships each
agent's hook wiring.

## pi wiring: OPEN by default, LOCKED opt-in (ADR-027 D1/D4)

`boot-fragment.json` declares:

```json
{ "tools": [{ "name": "pi", "launch": "/usr/local/lib/rip-cage/bin/pi-real -e /etc/rip-cage/pi/dcg-gate.ts" }] }
```

This is the **OPEN default** (ADR-027 D1, FIRM 2026-07-02): the guard extension
always loads, but pi's own extension auto-discovery paths
(`/workspace/.pi/extensions/`, `~/.pi/agent/extensions/`) stay live.
**Accepted residual ("vector-b")**: a prompt-injected pi agent could write its
own extension into an auto-discovery path and have it auto-load — there is no
guard against that in the open default. This trade favors agent autonomy (the
point of the cage) over closing that residual.

To close vector-b at the cost of pi extension autonomy, edit your own copy of
`boot-fragment.json` to add `--no-extensions` ahead of the `-e` flag:

```json
{ "tools": [{ "name": "pi", "launch": "/usr/local/lib/rip-cage/bin/pi-real --no-extensions -e /etc/rip-cage/pi/dcg-gate.ts" }] }
```

`--no-extensions` disables pi's auto-discovery paths entirely — only
extensions explicitly listed via `-e` load. This is a real autonomy cost: the
agent can no longer drop its own pi extensions into
`~/.pi/agent/extensions/` and have them pick up automatically. Most cages
should stay on the open default; reach for the locked variant only when that
tradeoff is acceptable for your threat model.

**Accepted residual (`pi-real`)**: the guard loads only when pi starts through its launch line.
The agent can run `/usr/local/lib/rip-cage/bin/pi-real` directly, or pi's `dist/cli.js` under
`node`, and get a nested pi with no guard. `pi-real` stays executable by the agent on purpose: the
launch wrapper runs as the agent, so any privileged step it could use to reach `pi-real` is one the
agent can call too, and the `node` route would stay open anyway. The guard is a speed bump; the
mount layer and the microVM boundary are what hold (rip-cage-rsh9.12).

## Claude Code wiring

Claude Code reaches the guard through a different mechanism — a `PreToolUse`
hook in `/etc/claude-code/managed-settings.json`, not `tools[].launch`. That is
Claude Code's managed-settings path: user, project and local settings cannot
switch its hooks off, and `PreToolUse` is deny-wins. The file and its parent dir
are root-owned, so the in-cage agent cannot edit or unregister the hook.
**One thing outranks the file:** settings an organization's admin delivers from
Anthropic's server. By default Claude Code then skips this file, guard included,
and the boot check cannot see it. If you log in with such an account, have the
admin set `managedSourcesBehavior` to `merge` there.

This recipe installs the file, so composing DCG alone guards the base image's `claude`. Composing
[`examples/claude/`](../claude/) as well changes nothing here: its session
wrapper runs the same binary, which reads the same managed settings. If another
recipe also ships a `managed-settings.json`, the later `COPY` wins — merge both
hook lists into one file in your own Dockerfile directory. A file that no
longer runs `dcg-guard` refuses the boot (init hook, below).

## Composing with another pi launch extension (e.g. herdr)

`rc-boot-merge` replaces a `tools[]` entry **by name**, wholesale — it does not
combine two fragments' `launch` values for the same tool. If you also want
herdr's semantic-status pi extension loaded, read
[`examples/herdr-pi/README.md`](../herdr-pi/README.md): it is the worked
example of hand-combining two `-e` contributions into one `launch` string.

## Boot-time verification (init hook `80-dcg-guard`)

The snippet installs `/etc/rip-cage/init.d/80-dcg-guard`, root-owned 0555. At every boot it
checks the `dcg` binary, the `dcg-guard` wrapper, the pinned `config.toml` (must parse), that
`/etc/claude-code/managed-settings.json` exists, is root-owned and runs `dcg-guard` on Bash as a
hook that can block (no `async`, `asyncRewake` or `if`, and no `shell` but `bash`), that no
`managed-settings.d/*.json` beside it sets `disableAllHooks` or is not one JSON object (an empty file is
fine: Claude Code reads it as `{}`), and, for pi with `dcg-gate.ts` present, that the gate file and
`/etc/rip-cage/pi` are root-owned, `pi` is the root-owned launch wrapper, and `tools[pi].launch` carries
`-e /etc/rip-cage/pi/dcg-gate.ts`. Any failed check, unexpected error, or TERM/INT/HUP/PIPE signal exits 100
(only SIGKILL escapes), which refuses the boot and names the hook. A healthy composition prints
`dcg-guard wrapper verified ...` and `Claude Code guard verified ...` (and
`pi-cage guard verified ...` with pi).

The settings file is required in every image that has this hook, a pi-only one included. The guard
must be wired in `managed-settings.json` itself: one wired only in a `managed-settings.d/` file is
refused, though Claude Code would run it.

Its `matcher` can be a name, a list of names (`Bash|Write`), or a simple regular expression
(`^(?:Bash|mcp__.*)$`). The hook refuses flags such as `(?i)`, `{}` counts and rarer syntax, even
some that Claude Code accepts: `jq` checks the matcher, and the two do not read those the same way.

Behaviour change from the checks living in init: a stock image (no dcg recipe) has no hook, so
two log lines are gone: `INFO: DCG binary not found at /usr/local/bin/dcg ...` and
`Hooks verified`. A composed image whose `dcg` binary is missing now refuses the boot; init
used to log the INFO line and go on. Remove the `COPY ... 80-dcg-guard` line from your
Dockerfile to drop this boot-time check; the guard itself (dcg, wrapper, config) stays installed.

**Upgrade note: already composed this recipe before the hook existed?** An image built
from the old snippet keeps its working guard, but init no longer verifies it, and nothing
refuses a broken guard at boot, until you re-paste the snippet with the hook line. Fix: copy
the `init.d/` folder next to your Dockerfile and add the snippet's line
`COPY --chmod=0555 init.d/80-dcg-guard /etc/rip-cage/init.d/80-dcg-guard` (in the root block,
before `USER agent`), then `rc build`.

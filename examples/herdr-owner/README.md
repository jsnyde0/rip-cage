# herdr as its own user

herdr runs as a separate user, `owner`; every pane shell it opens is `agent`.
The agents cannot read herdr's saved state, stop its server, or drive it.

Pick this over [`examples/herdr/`](../herdr/) when something in the cage must be
out of the agents' reach. Pick `examples/herdr/` when agents should drive herdr
themselves (open panes, start other agents) or when you want herdr's
integrations to report agent status: neither works here. Use one or the other:
both declare a multiplexer named `herdr`.

Not floor, never on by default (ADR-005 D12). rip-cage names neither herdr nor
`owner`; both come from this directory.

## What is in here

| file | what it is |
|---|---|
| `Dockerfile.snippet` | the lines to paste into your own Dockerfile; creates `owner` |
| `boot-fragment.json` | the multiplexer entry (`"user": "owner"`) and the folder `rc` hands to `owner` |
| `herdr-owner.sh` | `/usr/local/bin/herdr-owner`: herdr with a fixed environment, for `owner` only |
| `start.sh` | the start hook: server up, then the attach that brings saved panes back |
| `config.toml` | herdr's config, root-owned in the image |
| `pane-login.zsh` | gives each pane its session name, and `/workspace` when it starts in agent's home |

`scripted-attach.py` comes from [`examples/herdr/`](../herdr/), which also
explains why a restore needs it.

## Use it

1. In a directory no cage mounts (`~/.config/rip-cage/images/` is a good home),
   put this directory's files and `../herdr/scripted-attach.py`, and a Dockerfile:

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:latest
   # ...paste Dockerfile.snippet here...
   ```

2. Build it: `RC_IMAGE=my-cage:latest rc build --file <that Dockerfile>`.

3. In the project's cage config, set `image:` and add a mount so the panes
   survive `rc up --replace`:

   ```yaml
   mounts:
     - "<ABSOLUTE_HOST_DIR>/herdr-owner-<cage-name>:/home/owner/.config/herdr"
   ```

   Use a new, empty host directory per cage, outside every directory the cage
   mounts for the agent. One used by the `examples/herdr/` recipe holds files the
   agent could write.

4. `RC_MULTIPLEXER=herdr rc up <project>`. You are attached as `owner`; the
   panes are `agent`.

The project directory must be enterable by `owner` (host mode `0755`, or at
least `o+x`). When it is not, the start hook warns, and herdr drops the saved
panes that were in it. Fix the mode, then `msb stop <cage>` and `rc up`: a
running cage does not see a changed mode.

To drive herdr from the host:

```bash
msb exec <cage> -u owner -w / -- /usr/local/bin/herdr-owner pane list </dev/null
```

`herdr-owner` takes any `herdr` arguments. Logs are in
`/home/owner/.rip-cage-run/`: `herdr.log` and `herdr-scripted-attach.log`.

## The socket: owner only

herdr's socket stays at the mode herdr gives it (0600), in `owner`'s 0700 run
directory. The alternative, a socket shared with `agent` through a group, was
measured on herdr v0.9.0 (2026-12-24) and rejected:

| | owner-only (chosen) | group socket including `agent` |
|---|---|---|
| fresh pane, split, typed command, restored pane | `agent` | `agent` |
| `layout.apply` with a `command` | runs as `owner`; only `owner` can ask | **runs as `owner`, asked by `agent`** |
| `agent start` reaches `interactive_ready` | yes, pi and claude (in a cage) | not measured |
| the integrations report agent status | no | no: the pane helper clears the `HERDR_*` variables they read |

The bold cell is the reason. herdr runs that command directly, not through the
pane helper, so an agent holding the socket can run anything as `owner`. As a
test, `agent` read herdr's session file that way.

What that costs: `agent start`, `agent list` and pane status work from herdr's
own screen detection, not from the integrations. This recipe therefore does not
install them. (`herdr integration install` needs no running server, so an
`init.d` hook could, if a later herdr gives agents a safe way to report.) herdr
also does not learn agents' conversation ids, so after a restart a pane comes
back as a shell in its place, not as a resumed agent.

## What runs as the owner

Everything herdr starts that is not a pane shell. Two rules keep that small:

- **herdr finds no programs.** `herdr-owner` gives it a PATH with nothing on it,
  so it cannot start `git` as `owner` in the agent's repo. You lose herdr's
  worktree commands and the branch name in the sidebar.
- **`config.toml` turns off the keys that would.** `edit_scrollback` opens an
  editor on pane output, as `owner`; `new_worktree` runs `git`. Adding a
  `[[keys.command]]` or a plugin adds a program that runs as `owner`.

The config is root-owned, so herdr's settings screen cannot save. Edit
`config.toml` and rebuild. Keep `default_shell`: another value opens panes as
`owner`.

Whoever sends `layout.apply` a `command` as `owner` gets a pane running as
`owner`. To run something in a pane as `agent`, open the pane and use
`herdr-owner pane run`.

## Limits

- **`--cwd` on a new pane works only for a directory agent can enter.**
  Otherwise the pane starts in agent's home and `pane-login.zsh` moves it to
  `/workspace`, while herdr still reports the directory you asked for. Asking
  for agent's home also ends in `/workspace`. An image built before
  rip-cage-sk79.20 ignores `--cwd`: run `rc build`, then rebuild the recipe.
- **One session.** `herdr-owner --session <name>` is not covered: every pane
  gets `RC_SESSION_NAME=default`.
- **Other agent processes** can still reach each other: every pane is the same
  `agent` user.

## Check it

- `tests/test-herdr-owner-recipe.sh`: host-only, checks these files.
- `tests/test-herdr-owner-live.sh`: builds the recipe, boots a cage, and checks
  users, capabilities, the socket, both agents, a real API call, attach, and a
  stop and start. Run it on every herdr version change; the pin must match
  `examples/herdr/`'s.

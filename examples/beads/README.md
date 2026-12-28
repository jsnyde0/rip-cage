# beads recipe

Puts [beads](https://github.com/gastownhall/beads) (`bd`, an issue tracker that lives
in the repo) and [Dolt](https://github.com/dolthub/dolt), its storage engine, in your
image. Add it when the project has a `.beads/` directory.

It is not in the base image (ADR-005 D2, D12): an issue tracker is the project's
choice, and nothing in rip-cage needs one. Release 0.16.0 was the last whose image
carried it; a cage that tracks work in beads adds this recipe when it moves past that.

## Use it

1. Write your own Dockerfile outside every directory a cage config mounts
   (`rc build` refuses one inside, ADR-031 D5(a)), copy `bd-wrapper.sh`,
   `claude-hooks.json`, `beads-smoke.sh` and `init.d/` next to it, and paste the snippet:

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:latest
   # ...paste Dockerfile.snippet here...
   ```

2. Set `BEADS_VERSION` to your host's version, with a `v` in front: when `bd --version`
   says `1.3.4`, write `v1.3.4`. A different release can fail to read the store the host
   wrote. For a version other than the shipped one,
   replace both sha256 sums with the `linux_amd64` and `linux_arm64` lines of that
   release's `checksums.txt`.
   Move `DOLT_VERSION` and its two sums too; the comment above it says which release.

3. Build it:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

4. Set `image: my-cage:latest` in `~/.config/rip-cage/projects/<cage>.yaml`, then
   run `rc up`, or `rc up --replace` for a cage that already exists.

5. Only if the project syncs its beads to DoltHub (`bd dolt push`), add this line under
   `network.allow` in the same file. Tracking issues needs no network. bd also tries to
   send anonymous usage metrics; a cage blocks every host its config does not list, and
   `bd metrics off` stops bd trying.

   ```yaml
   - "doltremoteapi.dolthub.com:tcp:443"
   ```

## What it adds

| Line in the snippet | What it does | Without it |
|---|---|---|
| `bd-real`, `bd-wrapper.sh` | bd, behind a wrapper that re-reads the host Dolt server's port on every call and blocks `bd dolt start` when the host runs the server (ADR-007) | no `bd` |
| Dolt | the `dolt` command, for opening the store by hand and for `bd admin compact --dolt` in server mode | everyday bd commands still work; delete the `dolt version` line in `beads-smoke.sh` too, or `rc test` fails |
| `init.d/40-beads` | at boot, sets the mode bd expects on `.beads/` and runs `bd prime` once, so a store this bd cannot open is a warning in the boot log | bd still works; the problem shows on first use |
| `claude-hooks.json` | Claude Code runs `bd prime` at session start and before compaction | the agent learns the beads workflow only if it asks; delete its path in `beads-smoke.sh` too |
| `beads-smoke.sh` | `rc test` checks the install and runs a create, list, update, close roundtrip on a copy of the store | `rc test` says nothing about beads |

If the project later switches to a Dolt server (`dolt_mode` in `.beads/metadata.json`), run
`rc up --replace`: `rc up` passes the server's address only when it creates the cage.

`rc up` still mounts the right `.beads/` for a worktree or a redirect, with or without
this recipe.

While a cage is up, write to the store from one side at a time: the host or the cage
(ADR-029 D7).

## Check

`rc test <cage>` prints `SMOKE-PASS` for `beads-smoke.sh`. Inside the cage, `bd ready`
lists the project's open work.

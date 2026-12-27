# mise recipe — the tool versions your project declares

[mise](https://mise.jdx.dev) reads the version files a project already has and
installs those versions at boot, before the agent's first prompt.

**You want this when** the project pins versions in one of these:

| file | what mise installs from it here |
|---|---|
| `.tool-versions`, `.mise.toml`, `mise.toml` | every tool listed, any language |
| `.nvmrc`, `.node-version` | node |
| `package.json` with `packageManager: yarn@…` | yarn |

**Go, Ruby, Rust, pnpm:** mise does not read `go.mod`, `.ruby-version`,
`rust-toolchain.toml`, `engines.node` or `packageManager: pnpm@…` with this recipe's
settings. Put the version in `.tool-versions` (for example `go 1.22.1`). A project with
only such a file gets a warning at boot and no install.

Without the recipe a cage has the image's own node and no yarn, go, ruby or rust.

**A Python project does not need it.** `uv` is in the default image and reads
`.python-version` itself.

It is not in the base image (ADR-005 D12, ADR-015).

## What is in here

| file | what it is |
|---|---|
| `Dockerfile.snippet` | the lines to paste into your own Dockerfile |
| `init.d/05-mise` | the boot step: runs `mise install` when the project declares a toolchain; a failure, or a file mise does not read, is a warning, never a refused boot |
| `boot-fragment.json` | hands the cache volume to the agent before the boot step |
| `smoke.sh` | the checks `rc test` runs in the cage |

## Use it

1. Write your own Dockerfile outside every directory a cage config mounts
   (`rc build` refuses one inside, ADR-031 D5(a)), and paste the snippet:

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:latest
   # ...paste Dockerfile.snippet here...
   ```

   Copy `boot-fragment.json`, `smoke.sh` and `init.d/` next to it.

2. Build it:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

3. In `~/.config/rip-cage/projects/<cage>.yaml`, set the image and keep the downloads
   on a volume, so they survive a recreate. The shipped template carries the volume
   row commented out.

   ```yaml
   image: my-cage:latest
   mounts:
     - named: "rc-mise-cache-<CAGE-NAME>"
       target: /home/agent/.local/share/mise
       create: ensure-exists
   ```

   Keep the cage name in the volume name. A cache shared between cages would let one
   cage replace a tool binary that every other cage then runs (ADR-015 D2). `rc
   destroy` removes the volume with the cage.

4. Allow the hosts mise downloads from, in the same file under `network.allow`:

   | toolchain | hosts |
   |---|---|
   | node | `nodejs.org`, `mise-versions.jdx.dev` |
   | yarn 1.x | the node hosts, `classic.yarnpkg.com`, `github.com`, `api.github.com`, `codeload.github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com` |

   For anything else, boot once and run `rc doctor <cage>`: it prints the exact line
   for each denied host.

5. Run `rc up`, or `rc up --replace` for a cage that already exists.

## Trust

The snippet sets `MISE_TRUSTED_CONFIG_PATHS=/workspace`, so mise runs the project's
own config, hooks included, without a prompt the agent could not answer. You already
trusted that project when you mounted it (ADR-015 D4). Do not widen the path.

## Version look-up

The snippet sets `MISE_DISABLE_UPDATE_WARNING=1`. Without it `mise --version` asks
`mise.jdx.dev` for a newer mise, and `rc doctor` reports the denied host. The recipe pins
mise, so there is nothing to allow.

## Check

`rc test <cage>` runs `smoke.sh`. In a project whose `.nvmrc` says `20.18.0`, a new
shell in the cage prints `v20.18.0` for `node --version`. If it does not, read
`/tmp/mise-install.log` in the cage.

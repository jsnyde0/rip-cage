# dev-tools recipe

The command-line tools a coding agent reaches for, in one recipe:

| Tool | For |
|---|---|
| `build-essential`, `pkg-config` | the C and C++ compilers, `make` and headers lookup, for npm and pip packages that compile on install |
| `uv`, `uvx` | Python projects and tools |
| `gh` | GitHub from the command line, such as `gh pr create` |
| `python3-venv` | `python3 -m venv` |
| `wget`, `gnupg`, `xxd` | small utilities |

**The default image (`rip-cage:latest`) already has all of this**: `cage/Dockerfile`
pastes this snippet. The floor image (`rip-cage:floor`) has none of it, because nothing
in rip-cage runs these tools (ADR-005 D12).

## Use it

You need this recipe only when you build `FROM` the floor.

1. Write your own Dockerfile outside every directory a cage config mounts
   (`rc build` refuses one inside, ADR-031 D5(a)), and paste the snippet before any
   recipe that compiles something:

   ```dockerfile
   FROM ghcr.io/jsnyde0/rip-cage:floor
   # ...paste Dockerfile.snippet here...
   # ...then examples/claude or examples/pi...
   ```

   Copy `smoke.sh` to `examples/dev-tools/smoke.sh` next to your Dockerfile: the
   snippet's one `COPY` line reads that path, and `rc build` uses your Dockerfile's own
   directory as the build context.

2. Delete the parts you do not want, and their lines in `smoke.sh`.

3. Build it, set `image:` in the cage's config, and run `rc up --replace`:

   ```bash
   RC_IMAGE=my-cage:latest rc build --file ~/.config/rip-cage/images/Dockerfile
   ```

To get a stock image without these tools, build `FROM` the floor and paste only the
recipes you want.

`gh` needs a token and two allowed hosts before it can reach GitHub:
[egress.md, Worked example](../../docs/reference/egress.md#worked-example-pushing-to-github-over-https).

## Check

`rc test <cage>` prints `SMOKE-PASS` for `dev-tools-smoke.sh`.

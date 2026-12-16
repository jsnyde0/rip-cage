# Contributing to Rip Cage

Thank you for your interest in contributing! This document covers how to build, test, and submit changes.

## Prerequisites

Before you start, make sure you have the following installed:

| Tool | Version | Notes |
|------|---------|-------|
| Docker | 20.10+ | Or OrbStack on macOS |
| bash | 3.2+ | macOS default bash works |
| jq | 1.6+ | For JSON output parsing |
| tmux | 2.x+ | For CLI mode containers |
| shellcheck | 0.8+ | Required for linting contributions |

Install on macOS with Homebrew:

```bash
brew install jq tmux shellcheck
```

Install on Debian/Ubuntu:

```bash
apt-get install jq tmux shellcheck
```

## Getting the code

End users trust the tap once (`brew trust --formula jsnyde0/rip-cage/rip-cage`), then install with `brew install jsnyde0/rip-cage/rip-cage` (see README). For development, clone the repo:

```bash
git clone https://github.com/jsnyde0/rip-cage.git
cd rip-cage
```

## Building the image

End users get the pre-built image from GHCR on first `rc up` (~30s). Contributors who modify the `Dockerfile`, `init-rip-cage.sh`, or anything that bakes into the image must rebuild locally — `rc up` only pulls; `rc build` always builds from source.

The Docker image is multi-stage (Go → Rust → Debian runtime) and takes 5-10 minutes on a clean machine:

```bash
./rc build
```

`rc build`'s docker-flag surface is a fail-closed **allowlist**, not a pass-through (rip-cage-zqjz.2 — see [`rc build` flag allowlist](docs/reference/cli-reference.md#rc-build-flag-allowlist) for the full admit/reject table). A few flags verified benign are admitted:

```bash
./rc build --no-cache
./rc build --progress=plain
```

Anything not on the allowlist fails loud before any docker call, naming the escape hatch: `rc generate-dockerfile > Dockerfile.composed` + your own `docker build`, explicitly outside rc's safety floor.

The built image is tagged `rip-cage:latest` locally. To bypass the GHCR pull and always build locally during development:

```bash
export RIP_CAGE_IMAGE_REGISTRY=""    # empty = opt out of pull-first
./rc up /path/to/test/project
```

## Running the safety stack tests

After building, spin up a container against any project directory and run the test suite:

```bash
./rc up /path/to/any/project
./rc ls                          # note the container name
./rc test <container-name>
```

### What the tests check

The test suite (`tests/test-safety-stack.sh`) runs 30+ checks organized into sections:

**Floor probe** — runs first, before any other suite. This is the fail-closed containment floor on the BUILT image ([ADR-031](docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5b): the runtime user and `$HOME`, the scoped sudo grant, every root-owned guard file's owner *and* mode bits, the `bd` wrapper, where the floor's wrappers resolve to in the interactive shell's `PATH`, the `.git/hooks` deny rule in the baked settings template, the ssh host-key pin, `python3`, and the mise trust path. The same script runs at every cage boot, where any failure refuses the boot. Its file header (`cage/floor/floor-probe.sh`) lists every check with the `cage/Dockerfile` line it guards — read that before adding a floor property.

**User & Environment** — verifies `/workspace` is mounted and writable, and that a fresh shell starts there. (The "runs as the `agent` user, not root" check moved into the floor probe above.)

**Settings & Safety Stack** — verifies `settings.json` is present, valid JSON, has `bypassPermissions` mode, and has the `.git/hooks` write deny rule. When the DCG and ssh-bypass recipes are composed, also verifies those hooks are wired.

**DCG functional** — when the DCG recipe is composed: sends a destructive command (plain and chained via `&&`/`;`) through DCG and confirms it returns a `deny` decision. DCG is chaining-robust (unanchored whole-command regexes); the compound-command blocker was removed in rip-cage 0.6.0 as its only real purpose was permission-allowlist bypass, which is moot under `bypassPermissions`.

**Auth** — verifies OAuth credentials or API key is present and (if OAuth) the token is not expired.

**Git** — verifies the `agent` user has a git identity configured.

**Tools** — verifies all pre-installed tools are present and executable: `claude`, `jq`, `tmux`, `bd`, `python3`, `uv`, `node`, `bun`, `gh`.

**Beads functional** — if the workspace has a `.beads/` directory, verifies `bd list` returns a valid response.

**Beads wrapper** — verifies the `bd` wrapper script blocks `dolt start` in server mode and that `--verbose` flag bypass is prevented. (That the wrapper *exists* and is the real indirection is the floor probe's `bd-wrapper` check; what it *does* is here.)

**Network & Disk** — verifies DNS resolution for github.com and at least 1GB free disk space on `/workspace`.

**Git hooks protection** — verifies `/workspace/.git/hooks` is read-only (both shell `touch` and Python `open()` must fail).

**Worktree git** (conditional) — if the workspace is a git worktree, verifies git operations work: `git status`, `.git` pointer validity, `--show-toplevel`, and that the worktree hooks directory is read-only.

Expected output when everything passes:

```
=== Rip Cage floor probe (ADR-031 D5b) ===
PASS  [1] floor: runtime-user — agent (uid 1000)
PASS  [2] floor: agent-home — /home/agent
...
=== Floor: N passed, 0 failed (of N) ===

=== Rip Cage Health Check ===

-- User & Environment --
PASS  [1] /workspace is mounted
...
=== Results: N passed, 0 failed (of N) ===
```

## Making changes

### `rc` (the CLI)

`rc` is a single bash script. A few things to keep in mind:

- **Bash 3.2 compatibility is required.** macOS ships bash 3.2 (GPLv3 licensing prevents Apple from shipping 4+). Do not use bash 4+ features: no `${var,,}`, no `${var^^}`, no associative arrays (`declare -A`), no `mapfile`/`readarray`. Use `tr '[:upper:]' '[:lower:]'` for case conversion.
- Run `shellcheck rc` before submitting. All shellcheck warnings must be resolved (not suppressed unless there is a specific, documented reason).
- Keep functions focused. `cmd_up()` is already large; avoid making it larger.

### `Dockerfile`

The image is multi-stage. Changes to earlier stages invalidate the build cache for later stages. Test your Dockerfile change with:

```bash
./rc build --no-cache    # full clean build
```

### Hooks and settings

DCG (Dangerous Command Guard) is the composable command-guard recipe (`examples/dcg/`) — not baked into the base image (ADR-025 D2, ADR-026 D2). `cage/agent/settings.json` controls base-image permissions and deny rules. Changes to either require careful review. Any change that weakens the safety stack must include an explicit rationale. A recipe's `manifest-fragment.yaml` carries base64-encoded config payloads generated from source assets via that recipe's own `build-fragment.sh` — never hand-edit the base64; edit the source and re-run the generator, then check `manifest/default-tools.yaml`'s matching entry for drift (rip-cage-bqm8: a stale copy-pasted blob shipped a dangling hook reference undetected for weeks because a plain `grep` of base64 finds nothing). (The former ssh-bypass command-guard sibling — `hooks/block-ssh-bypass.sh`, `examples/ssh-bypass/` — is retired per [ADR-029](docs/decisions/ADR-029-msb-migration.md) D3; git's canonical in-cage transport is now HTTPS + `--secret`.)

### Test script

`tests/test-safety-stack.sh` runs inside the container. If you add a new safety feature, add a corresponding check to this file.

## Code style

- Follow existing bash conventions in `rc` — local variables, `set -euo pipefail`, quoting.
- Use `shellcheck` to catch common bash issues.
- Error messages go to stderr (`>&2`). Normal output goes to stdout.
- When adding a new `rc` subcommand, add it to the help text and the CLI reference in `docs/reference/cli-reference.md`.
- Keep the `--output json` contract stable — callers depend on the JSON field names.

## Submitting a pull request

1. **Fork** the repository and create a branch from `main`:

   ```bash
   git checkout -b my-feature
   ```

2. **Make your changes** following the guidelines above.

3. **Lint** your bash changes:

   ```bash
   shellcheck rc init-rip-cage.sh hooks/*.sh tests/test-safety-stack.sh
   ```

4. **Test** by building the image and running the safety stack checks:

   ```bash
   ./rc build
   ./rc up /path/to/test-project
   ./rc test <container-name>
   ```

5. **Push** and open a pull request against `main`. Fill in the PR template.

## Cutting a release

Maintainers tagging a version follow the full step-by-step in [docs/reference/release-ceremony.md](docs/reference/release-ceremony.md) — it covers the pre-tag full host-suite gate, the multi-arch GHCR publish, the GHCR public-visibility flip, the Homebrew formula sha pin and `brew fetch` verification, and the multi-arch smoke check.

## Reporting issues

Use GitHub Issues. Bug reports should include:

- OS and Docker version
- The `rc` command that failed
- The full error output
- Output of `./rc test <name>` if the container is running

## License

By contributing, you agree that your contributions will be licensed under the MIT License.

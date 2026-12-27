# Rip Cage — Harness Inventory

Feedback mechanisms available in this repo. The agent picks what fits the task; this is a pantry, not a pipeline. Audited 2026-11-26 under the QA-half rule (dotpi ADR-010 D4-D9): the rungs of reach and the per-category QA kind are below. Stale lines corrected 2026-11-28 by the feedback-loop audit; its ranked gaps are in [`history/2026-11-28-verify-audit.md`](../history/2026-11-28-verify-audit.md).

**Shape of the project:** bash CLI (`rc`, six verbs: `up auth doctor build test destroy`) + `cage/Dockerfile` + in-cage init/floor-probe scripts + a large shell test suite (172 `tests/test-*.sh` measured 2026-11-28, of which `tests/run-host.sh --list` registers 152, plus `test_skill_server.py`) split across host-only and live-cage tiers. No compiled code in the repo itself. Most feedback is bash-level.

> **Runtime is microsandbox (msb), not Docker ([ADR-029](../docs/decisions/ADR-029-msb-migration.md), [ADR-031](../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md)).** The image is *built* with `docker build` and loaded into msb's own cache; cages are *run* by msb (libkrun microVM). There is no `docker exec`/`docker logs` against a live cage. Drive a cage with `msb exec <cage> -- <cmd> < /dev/null` (stdin closed: msb waits for EOF on a pipe stdin) or `rc test <cage>` / `rc doctor <cage>`. Verbs deleted in ADR-031 (`ls attach exec down reload config schema completions setup init`) no longer exist; `rc` exits 1 on them.

---

## Rungs of reach

Climbed cheapest first. Each rung is named by what it reaches; the QA agent starts where the builder's evidence stops.

| # | Rung | What this repo has | Command | Reaches |
|---|---|---|---|---|
| 1 | **Static checks** | `bash -n`, pinned shellcheck via `make lint` (incl. `tests/test-bash32-constructs.sh` bash-3.2 gate), `jq` on JSON | `make lint` | syntax, quoting, macOS-bash-3.2 constructs, JSON shape |
| 2 | **Unit / property tests** | Hermetic host tests behind fake docker/msb PATH shims (`tests/_fake-runtime-lib.sh`); golden-master byte-snapshots; `tests/test_skill_server.py` (pytest, the only Python test). **No property-based tool.** | `bash tests/run-host.sh --host-only` | arg parsing, config-to-msb-argv translation, JSON shapes, mount/denylist rules, driver behavior |
| 3 | **The app's CLI** | `./rc` itself, `--dry-run`, `--output json`, `rc up --dry-run` | `./rc --dry-run up <project>` | the argv rc would hand msb, with no VM boot |
| 4 | **Scripted headless runs** | tiered suites: `tests/run-host.sh` (full), `rc test --host`, `rc test <cage>` (floor probe, then `test-safety-stack.sh`, then recipe smokes, on a live cage), `rc test --e2e`, `rc test --e2e-security`, `tests/run-one.sh <file>`, the `*-live.sh` files | `bash tests/run-host.sh` ; `./rc test <cage>` | real msb boot/resume/destroy lifecycle, floor properties on the built image, egress effect, non-possession |
| 5 | **The real thing, used as its user/agent would** | a live msb cage via `rc up` on a **fresh test config** (`~/.config/rip-cage/projects/<cage>.yaml` from `share/rip-cage/cage.yaml.template`), then work in it as the agent would: `claude -p` / `pi -p` inside, probe a denied host, read init's stdout on a COLD boot. No generated `.agents/skills/verify-*` skill exists; the project skills `cage-ops` / `cage-config` / `cage-image` are the user-facing front door and the nearest thing | `./rc up <scratch-project>` ; `msb exec <cage> -- ... < /dev/null` | init ordering, auth via `--secret`, what the caged agent actually sees |
| 6 | **The human** | live Claude/pi login (`claude setup-token` into `CCTOK`, host-pi `/login`), real-device cold start (fresh Mac / Linux-KVM host), whether the front-door skills read well | n/a | what no agent can reach: real credentials, a real second host, taste |

**Beside the ladder, mutation testing** (measures how far rungs 1-2 can be trusted): `uv run tests/lib/mutate.py --target <file> --tests '<glob>' [--max 25]` applies one-line mutants in a scratch copy and reports KILLED / SURVIVED / UNJUDGED (self-skip); control: `--tests tests/lib/fixtures/always-pass.sh` must report all SURVIVED (rip-cage-1as6.22). Coverage is the two first targets, not the tree; the older substitute is the hand-run positive-control / revert-to-RED discipline (a test must fail against a reverted subject; see Conventions).

### Build-it options flagged by this audit (not built)

- **Property-based testing tool: none in the repo; Hegel is the default.** Best targets are the pure-ish parsers a shell test cannot cheaply fuzz: config-to-msb-argv generation (`cli/lib/msb_flags.sh`), protected-paths matching and `..`/`//`/trailing-slash normalization, container-name derivation (`cli/lib/container.sh`), and the scrub in `tests/golden-master/lib/scrub.sh`. Hegel needs a Python or Rust harness around the shell (drive the function through a bash subprocess); run Python through `uv run`/`uvx`.
- **Mutation testing tool: none.** Shell has no mainstream mutator. Option: a small `uv run` script that applies one-line mutants (flip a `[[ -n`, drop a `|| exit`, invert a denylist match) to `cli/*.sh` / `cage/floor/floor-probe.sh` and asserts `run-host.sh --only <covering file>` goes red. The floor probe and the protected-paths validator are the highest-value targets.
- **Real-cage rung gaps with no committed driver:** agent-through-the-multiplexer (retired with the manifest corpus, tracked as rip-cage-ely4.7.8) and the pi-substrate e2e (unowned). Named, not built.

---

## Static / fast signals

### `bash -n <script>` — shell syntax check
- **Speed:** <1s per file
- **Catches:** syntax errors, unclosed quotes/heredocs, broken control flow
- **Useful when:** you've edited `rc`, `init-rip-cage.sh`, a hook, or any `tests/*.sh` — run before anything else
- **Less useful when:** logic bugs (it only validates parsing)


### `make lint` — bash-3.2 gate, then pinned shellcheck via Docker
- **What it is:** `make lint` runs `tests/test-bash32-constructs.sh`, then `koalaman/shellcheck:v0.11.0` via Docker over the Makefile's `BASH_SCRIPTS` (`rc`, `cli/*.sh`, `cli/lib/*.sh`, `cage/init/init-rip-cage.sh`, `cage/floor/floor-probe.sh`, `cage/substrate/bd-wrapper.sh`, `tests/run-host.sh`, `tests/run-one.sh`, two test libs) and over `TEST_SCRIPTS` (a `tests/test-*.sh` glob, SC2329 off) so a new test cannot land unlinted. Read the Makefile for the authoritative set.
- **Portability note:** a bare `shellcheck` binary is NOT on PATH on every host (absent on this Linux box 2026-11-26; `docker` and `msb` are present). `make lint` needs only docker.
- **Speed:** ~5-15s (image cached after first run)
- **Catches:** quoting bugs, SC2086 word-splitting, unsafe `cd`, missing `-r` on `read`, bash-4+ constructs that break macOS bash 3.2
- **Useful when:** touching any listed script; before tagging a release
- **Less useful when:** editing a helper outside both lists (lint will not cover it; run shellcheck directly on the file)
- **Fail-on-info is intentional:** local == CI by construction (ci.yml and release.yml both run `make lint`), ending the 3 burned v0.4.x tags from version divergence.

### `jq` on JSON files (`settings.json`, `devcontainer.json`, `.beads/metadata.json`)
- **What it is:** JSON validator / structural query tool
- **Command:** `jq . settings.json` (validate) or `jq -r '.permissions.allow[]' settings.json` (query)
- **Speed:** <1s
- **Catches:** malformed JSON from hand-edits, missing keys, accidentally-stringified arrays
- **Useful when:** editing `settings.json`, adding a hook, adjusting permissions
- **Less useful when:** the shape is valid but the semantics are wrong (hook ordering, matcher regex) — use the hook probe instead

---

## Test suites

Tiers: host-only (hermetic, fake shims), live-cage (`NEEDS_CONTAINER` in `tests/run-host.sh`, needs a built image and msb), and RC_E2E-gated arms. `tests/run-host.sh` is the canonical driver; `.github/workflows/ci.yml` runs `make lint`, a docker build, and `bash tests/run-host.sh --host-only`.

### `make test` — host-only smoke tier
- **What it is:** runs `test-prerequisites.sh`, `test-docker-daemon-hang.sh`, `test-rc-commands.sh`, `test-json-output.sh`; hermetic behind fake docker/msb shims (`tests/_fake-runtime-lib.sh`). `docker` must be on PATH or the file self-skips.
- **Speed:** ~40s total (`test-rc-commands.sh` ~11s)
- **Catches:** `rc` arg parsing, usage output, prerequisite detection, `--output json` contract breaks
- **Useful when:** editing verb dispatch, usage text, JSON output shape
- **Less useful when:** touching anything that runs inside the cage

### `bash tests/run-host.sh` — full host suite
- **What it is:** every test in the ordered list, including `NEEDS_CONTAINER` files (pi-*, `*-live.sh`, `claude-concurrency`, `provider-env-guest-absent`, ...). Also reachable as `rc test --host`.
- **Speed:** about 30 min host-only (CI measured 29 min 22 s on 2026-11-27, run 46037063094); much longer with live tiers (needs a pre-built image)
- **Catches:** broad regressions: auth-secret flow, worktree detection, msb flag generation, protected-paths, host-tool gatekeeper, doctor, golden-master drift
- **Useful when:** before committing a change to `rc`, `cli/`, init, or the Dockerfile; at epic close and release gate (FULL suite, never a per-file subset)
- **Less useful when:** iterating on one area (use `tests/run-one.sh <file>`)

### Shared-host concurrency — two suite runs on one msb daemon is a known contaminant (rip-cage-or84 / q4t6, 2026-09-04)
- **What it is:** nothing prevents two `tests/run-host.sh` runs (or a run plus a human `rc build`) executing at once on one host. They share the msb daemon, the mutable `rip-cage:latest` tag and the `T-tmp.*` scratch-cage namespace, so probes in one run go red for reasons that are not defects (observed: the two golden-master isolation checks, `test-pi-install.sh`, `test-rc-commands.sh`).
- **Before a run that will be cited as evidence:** `ps -axo command | grep -c 'tests/run-host.sh'` (self-excluding) must be 1, and poll rather than stack. `run-host.sh` records `image_digest` at start and end and prints a CAVEAT line when it moved (or84); the `:latest`-building e2e arms (q4t6) use scratch tags, and the two retagging producers this line used to name are gone with the manifest corpus (ely4.7.4). **The caveat was not enough**: a `--host-only` run moved the production tag on 2026-09-17 and left the operator with a months-old image, because the guard watched only docker's tag while `test-up-msb-load-wiring.sh` drove a real `msb load` into msb's own cache slot. See rip-cage-ely4.7.9 for what that hardening is. **Host lock (rip-cage-1as6.16, human ruling 2026-11-30):** `run-host.sh` takes one `flock` on `/tmp/rip-cage-run-host.<uid>.lock` (override: `RC_RUN_HOST_LOCK`) — exclusive for a full run, shared for `--host-only`, none for `--list`/`--dry-run`/`--ledger-summary`. A refused run prints the live holder's pid, mode, start time and cwd and exits 3; poll and rerun. Without `flock` (stock macOS) it prints a NOTE and runs unlocked, so the `ps` check above still applies there. `tests/run-one.sh` refuses `run-host.sh` as its argument.

### Manual-only probes — the files whose subject IS `tests/run-host.sh`, excluded from every automated path (rip-cage-t0j0, 2026-09-05)
- **What it is:** three probes that drive the driver as a real subprocess: `tests/test-run-host-driver.sh` (`--list`/`--batch`/`--only`/`--ledger`/`--ledger-summary` selection + ledger plumbing), `tests/test-run-host-image-tag-move-caveat.sh` (the TAG-MOVED `CAVEAT` line from the row above) and `tests/test-run-host-lock.sh` (the host lock above: exclusive/shared/refusal/`run-one.sh` refusal). None is in `run-host.sh`'s own `run_test` list, in `make test`, or in CI — deliberately, per the 2026-09-05 ruling on rip-cage-t0j0, not drift.
- **Why they are excluded:** `run-host.sh` must never be invoked by a file that `run-host.sh` runs. A nested child shares the msb daemon, the mutable `rip-cage:latest` tag and the `T-tmp.*` scratch-cage namespace with its parent (exactly the contaminant the shared-host concurrency row above describes), which would make that contamination structural instead of accidental; the child also prints its own `TOTALS` block into the parent's ledger. Both probes use fake docker/msb PATH shims and an empty `--batch` slice, so they execute zero real test bodies — cheap, but cheapness is not why they stay out; nesting is.
- **Run them by hand:** from the repo root, one at a time, and only when the `ps -axo command | grep -c 'tests/run-host.sh'` check above reads clean:
  - `bash tests/test-run-host-driver.sh`
  - `bash tests/test-run-host-image-tag-move-caveat.sh`
  - `bash tests/test-run-host-lock.sh`
- **What keeps them out:** case (j) of `tests/test-rc-decomposition-structure.sh` (host-only, <1s). It flags any `tests/test-*.sh` that names `run-host.sh`'s path outside comments and output statements — file-level, because a call site usually reaches the driver through a variable, so the path assignment is the only reliable tell. The sole exemption is the inline `manual-only-probe(run-host.sh)` marker these two files carry in their headers; there is no filename exemption list, so a new file that drives the driver goes red until someone writes the marker and states why.

### `bash tests/run-host.sh --host-only` — CI mode (no container required)
- **What it is:** same as above but skips the NEEDS_CONTAINER denylist (31 files on 2026-11-28; the array in `tests/run-host.sh` is the list). Everything else runs. Prints `SKIP (needs container): <name>` per skipped test.
- **Speed:** about 30 min (CI measured 29 min 22 s on 2026-11-27, run 46037063094; no docker image needed). No per-file timing is recorded unless `--ledger` is passed (rip-cage-1as6.15).
- **Safe-failure design:** newly-added tests run by default (not silently dropped); if a new test actually needs a container it fails loudly in CI → author adds it to NEEDS_CONTAINER.
- **Two skip granularities (rip-cage-ozt):** file-level via the NEEDS_CONTAINER denylist (above), AND sub-test-level via `RC_HOST_ONLY` — `--host-only` exports `RC_HOST_ONLY=1`, and a mostly-host-only test gates its few live-container blocks behind `[[ -n "$RC_HOST_ONLY" ]]` with a visible `SKIP (host-only): ...` line (e.g. test-code-review-fixes L2-a/b). Those blocks still run in the full `run-host.sh` (no flag).
- **Run-all-accumulate (rip-cage-ozt):** the driver runs EVERY test (via `if ! bash "$test_file"`), accumulates `FAILED_TESTS`, reports all at the end, and `exit 1` if any failed. It does NOT abort at the first failure — `set -e` at the driver loop was the thrashing root cause (one failure surfaced per 12-min CI cycle).
- **Useful when:** local quick validation, CI, or any context where a live cage isn't available

> **⚠ Local-vs-CI divergence checklist (rip-cage-ozt — the lesson across wn4 + ozt).** `--host-only` passing on macOS does NOT prove CI-green. The maintainer's box masks failures by construction (BSD coreutils + `rip-cage:latest` always present + warm Docker cache); a fresh Linux CI runner has GNU coreutils + no image + cold cache + Docker Hub anon rate limits. Before pushing a test/driver change, check each axis:
> - **GNU vs BSD coreutils.** `sed`/`grep`/`awk`/`date`/`stat` differ. (test-auth-refresh L10)
> - **`<cmd> | grep -q` SIGPIPE under `set -o pipefail` — NOT GNU-only (rip-cage-kd7 corrects the earlier framing).** Any pipeline `<upstream> | grep -q PATTERN` returns **141** when the upstream has MORE to write *after* grep matches: grep exits on first match and closes the pipe, the upstream's trailing write takes SIGPIPE, and pipefail reports 141 → the `if` reads false even on a match. The trigger is "upstream keeps writing past the match," not the coreutils flavor — it reproduced on the maintainer's macOS/BSD box (`rc setup | grep -q "already configured"`, flaky ~2/5), so the prior "BSD suppresses it" note was wrong. Fix: capture upstream to a var first (`out=$(cmd); grep -q PATTERN <<<"$out"`) or use a reader that consumes all input (single `awk` pass). (test-completions L112, test-auth-refresh L10)
> - **Image-absent.** CI starts with no `rip-cage:latest`. Any `rc` path that provisions the image before it's actually needed burns a 500MB pull or a ~7-min build, and pull progress on stderr corrupts `--output json`. Determine container state before provisioning (ADR-001; cmd_up reorder).
> - **No live containers / no Docker Hub pulls / no real builds in the host-only tier.** `docker run alpine` is flaky in CI (Docker Hub anon rate limits — passes one run, fails the next). Gate live-container sub-tests behind `RC_HOST_ONLY`. Never run a real `rc build`/`docker run` just to assert a log line — use a fake-docker PATH shim (test-json-output T9: 3.8s vs 7min).
> - **compaudit on non-root checkout.** Bare `compinit` trips CI's insecure-directory check (group-writable fpath); macOS passes. Use `compinit -i` + a temp `-d` dumpfile, and capture stderr so a real syntax error still surfaces. (test-completions)
> - **No non-reserved writable scratch dir on Linux (rip-cage-woow).** rc's symlink-mount reserved-path set (cli/up.sh:'_SFL_RESERVED_CAGE_PATHS', deleted with the symlink-follow pass in rip-cage-1spv) was the whole FHS top-level + `/tmp` + `/home`, and it deliberately does NOT canonicalize `/var`/`/tmp` to dodge macOS `/private/var` false-positives. On macOS `mktemp` → `/var/folders/...` (`/private/var/...`) so symlink-target fixtures are permitted; on a **Linux** runner every writable location (`/home`, `/tmp`, `/var`) IS reserved and a non-root user can write to no non-reserved top-level (`/mnt`,`/srv`,`/opt` are root-owned). A test that needs a non-reserved writable scratch dir for symlink targets therefore can only run on macOS — re-tier it to NEEDS_CONTAINER (it runs in the full local/dev suite). (test-symlink-follow.sh, retired with rc's pi symlink-follow pass in rip-cage-1spv; the lesson holds for any symlink-target fixture) **Fix taxonomy (rip-cage-vnbd/7hrw, 2026-07-03 — "re-tier the whole file" is NOT the only correct resolution; diagnose WHY the test hits reserved scratch first):** (a) **whole-file re-tier** when the test's entire purpose is behavior only reachable via reserved scratch (test-symlink-follow.sh); (b) **sub-test visible SKIP keyed on a reserved-scratch predicate** (not `uname`) when only some subtests need it — preserves the rest of the file's host coverage; (c) **fix the FIXTURE to be faithful** when the reserved-scratch collision is itself a fixture bug — e.g. a fixture creating ABSOLUTE symlinks despite a "relative" comment, whose targets land under `/tmp` only by accident (real dotpi ships relative symlinks; cli/up.sh:'Skip relative symlinks' skips relative-valued links, so production was never implicated). Prefer (c): it greens Linux AND raises fidelity with zero coverage loss (the pi-substrate mount test, since deleted in rip-cage-b8kd.16; 7hrw — `_rel_symlink` via `python3 os.path.relpath`; GNU `ln -r` is absent on BSD/macOS). Companion checklist item (rip-cage-29sp, 2026-07-06): applying shape (b)/(c) to the one failing sub-test can be necessary but insufficient — a same-file errexit leak (set-e bracket family, rip-cage-1b91 — FIXED 2026-07-07 at 2fdeede across the full 7-file family; this checklist item remains live for any NEW bracket added to a test file) can leave set -e ON past the fixed sub-test, silently truncating every later check behind the one visible FAIL line (CM15's abort killed CM15-CM21). Before declaring the fix done, run the whole file on the faithful Linux repro and confirm the reported check count (PASS+SKIP) matches the file's known total.
> - **mtime is a flaky idempotency proxy (rip-cage-woow).** `stat %m`/`%Y` is second-granularity; an idempotency assertion comparing mtime before/after passes on a fast box (both events in one second) and fails intermittently on a slower CI runner. Assert **content equality** (`[[ "$before" == "$(cat f)" ]]`), the true invariant — it catches a real rewrite (content changes) without the timing flake.
> - **PATH-shim stubs the dependency but not the platform gate (rip-cage-5fsy).** A test for a `uname`-gated branch that stubs the functional dependency (e.g. `security`) via a PATH shim but leaves `uname` real passes vacuously on macOS (real `uname` already reports Darwin, masking the missing stub) and fails on Linux CI (`uname != Darwin`, branch skipped, empty-output assertions). Stub the platform probe in the same shim dir so the branch runs identically on any host — review and same-platform suite runs are structurally blind to this gap.
>
> **Faithful local reproduction of the CI host-only job (rip-cage-woow — the harness that ends the thrash).** The maintainer's mac cannot reproduce these axes; reproduce in a Linux container that mimics the bare ubuntu runner. rc's host-only guard now keys on `/etc/rip-cage/release` (rc:54, ADR-002 D14 / rip-cage-r5f9) instead of the retired `/.dockerenv` — a plain Ubuntu repro container never has that path baked, so the guard does not fire there and no `rm -f` hatch is needed anymore. Provision to match the runner: `jq`+system `yq` at `/usr/bin` (so `PATH=/usr/bin:/bin` does NOT hide yq — the config-loader divergence), `python3` (tomllib present), `docker.io` + the mounted host socket (docker PRESENT), and **no cached `rip-cage:latest`**. Run the repo from `/work` for a quick pass. Two faithfulness gotchas that masked real failures here: (1) CI checks out under `/home/runner/...` which is itself rc-reserved — copy the repo under `/home/...` to expose `/tmp`/`/home`-reserved bugs a `/work` checkout hides; (2) CI runs as a non-root user, but a non-root user added to the `docker` group mid-`bash -c` can't reach the socket → every `rc`-touches-docker test false-fails, so for non-symlink-follow target files prefer running as root. There is no single perfectly-faithful local replica (the runner is a fat VM with many preinstalled tools) — use it to reproduce the *named* target files, and treat live CI as the authoritative full-suite gate.
>
> **OrbStack + missing `/var/run/docker.sock` spuriously reds the container tier (rip-cage-7atw.14, 2026-07-12).** On a mac where the active docker context is `orbstack` and there is **no** `/var/run/docker.sock`, any test that sandboxes `HOME`/`XDG_CONFIG_HOME` (a widespread pattern, to isolate `rc` from the real host global) loses `~/.docker/config.json` → the docker CLI falls back to context `default` → `/var/run/docker.sock` → ENOENT → `docker info` exits 1 → `rc check_docker()` reports "Docker daemon is not reachable." In the 2026-07-12 Part-B baseline this false-failed ~29 files. **Fix once per machine:** `sudo ln -sf ~/.orbstack/run/docker.sock /var/run/docker.sock` (the standard OrbStack compat symlink; verify with `HOME=/tmp/x docker info`). Prefer this over exporting `DOCKER_HOST=unix://.../orbstack.sock` per-run — that reaches the daemon but pins the **deprecated legacy builder** (buildx builder selection is context-bound), which confounds build-heavy `test-manifest-*` files. Any "docker not reachable" wall in the container tier on this box is this, not a product regression — check the symlink first.

### CI on your own pushed commit — read before handing back (human ruling 2026-11-30, rip-cage-1as6.5 D1)
- **Rule:** every driver and worker reads CI on its own final pushed commit before handing back, and its ship-record cites the run id. The brain checks the same before stamping. A green local host gate does not stand in for it (see the divergence checklist above).
- **Command:** `gh run list --commit <sha> --json databaseId,workflowName,status,conclusion` — every workflow the push started, every job in it (`gh run view <id>` for the jobs). Path-filtered workflows (e.g. `linux-kvm-port-tight-proof.yml`) start only when the push touches their paths; cite those too when they ran.
- **A seat that cannot push** mails its granting brain the commit range, waits for the brain's push mail, then reads CI on that sha.
- **Done when:** the ship-record names each run id with its conclusion; a red run is either fixed or raised, never handed back silent. Why: CI on main was red for three months with nobody reading it (rip-cage-1as6.5).

### `bash tests/run-host.sh --batch/--only/--ledger/--ledger-summary` — resumable batched runs (rip-cage-7atw.13/.15)
- **What it is:** the driver's slicing/resume machinery, additive to the default (no-flag) invocation — `--batch K/N` runs only a deterministic 1-based slice K of N of the selected test list; `--only 'glob,glob'` restricts the run to a comma-separated basename/glob list; `--list` prints the selected ordered basenames (respects `--batch`/`--only`) and exits without running anything; `--ledger PATH` (or `RC_TEST_LEDGER`) appends `basename|STATUS|duration|reason|timestamp` rows per test plus a `#RUN commit=... image_digest=... rc_e2e=... timestamp=...` header line per invocation; `--dry-run` records the selection to the ledger without executing; `--ledger-summary PATH...` unions one or more ledger files against the driver's TRUE full enumeration (ignoring `--batch`/`--only`) and reports never-run files + totals, so a multi-slice capture can prove completeness.
- **`RC_TEST_STAMP_COMMIT` / `RC_TEST_STAMP_IMAGE_DIGEST` (rip-cage-7atw.15):** when set, the ledger header uses these verbatim instead of re-deriving commit/image-digest per invocation — pins one identity across a multi-hour batched capture so a concurrent `main` commit or image rebuild mid-capture doesn't fail the header-coherence check across batches that ran against the same intended baseline. Unset (default) = today's per-invocation auto-derivation, unchanged.
- **Why it exists:** a full-suite run can outlive a background-task lifetime (~1hr on the maintainer's mac-mini); batching + the ledger let a run be split into resumable, unioned slices without losing track of what's been covered.
- **Useful when:** capturing a full-suite baseline across multiple sessions, or triaging which files in a large sweep still need a run.
- **Verified (2026-07-12):** flags present at `tests/run-host.sh` lines 8-13 (usage banner) and implemented at lines 52-104 (`--batch`/`--only`/`--ledger`/`--dry-run`/`--list`/`--ledger-summary` parsing) / 227-260 (`_rh_ledger_write_header`, `RC_TEST_STAMP_COMMIT`/`RC_TEST_STAMP_IMAGE_DIGEST`).

### Baseline-worktree discriminator — classify suite reds as pre-existing vs unit-caused (rip-cage-tsf2.10.7)
- **What it is:** when a full-suite run after a change shows N red files, do NOT triage by inspection ("this file doesn't touch my area" is unreliable — stale image, host-bridge, auth expiry all produce plausible-looking reds either way). Instead: `git worktree add /tmp/<name> <pre-change-commit>`, re-run exactly the failing file list there (`bash tests/run-host.sh --only '<file1>,<file2>,...'`), diff the two failure sets. Identical-on-both = pre-existing (file a suite-red bead naming the baseline commit + failure shapes — e.g. rip-cage-bdil); flipped pre→post = unit-caused, gates the close.
- **Speed:** minutes (only the failing files re-run, not the whole suite)
- **Proven:** 2026-07-14 config-v2 gate — 13 reds, 12 reproduced identically on baseline 4065e72 (environmental), 1 epic-caused (a test pinning a renamed schema type) — the one real regression was fixed instead of 13 chased.
- **Companion:** mem `a-baseline-worktree-re-run-not-inspection-is` (the portable lesson); `preexisting-bug-gates-this-harness-is-in-scope` (whether a confirmed-pre-existing red still blocks — the downstream judgment this discriminator feeds).
- **Then classify each confirmed-environmental red by CAUSE, not shape (rip-cage-sw6s, 2026-09-04):** absent composed image → scoped self-skip naming the recipe; absent credential → fix the guard's precondition (file presence ≠ credential usability; spell the sentinel `SKIP:` so run-host.sh ledgers it); contention artifact (mutable-tag race, a concurrent suite run on the same msb daemon) → file, never guard; genuine defect → file, never guard — and keep a LOUD liveness probe (`cexec true` before interpreting any absence) so a broken exec channel fails red instead of laundering into a skip; that probe is what surfaced rip-cage-54q3.

### `bash tests/run-one.sh <test-file>` — hermetic single-file wrapper (rip-cage-w3lq)
- **What it is:** wraps exactly ONE test file in the same config sandbox `tests/run-host.sh` builds for the full suite, via the shared `tests/_host-sandbox-lib.sh` (`_host_sandbox_setup`/`_host_sandbox_cleanup`: a `mktemp -d` fixture seeded with an empty-denylist `config.yaml` + zero-byte `tools.yaml`, exported as `RC_CONFIG_GLOBAL`/`XDG_CONFIG_HOME`). Fixes the non-hermetic footgun of a bare `bash tests/test-foo.sh`: run bare on a machine with a promoted real `~/.config/rip-cage/config.yaml` (e.g. a populated `network.allowed_hosts` or an `auth.credentials` binding), a test assuming "no config"/benign defaults can silently misbehave — only the full-suite driver previously built that sandbox.
- **Flags/env:** `--sweep` (opt-in leaked-scratch-cage sweep before and after, mirroring `run-host.sh`'s always-on sweep — off by default since a single-file wrapper is for fast red/green cycles); `RC_E2E`, `RC_TEST_CONTAINER`, `RC_IMAGE` are forwarded to the wrapped test file unchanged (this wrapper does not set, clear, or interpret them). Exit code propagates the wrapped file's exit code verbatim.
- **Useful when:** iterating on one test file and you want single-file red/green to be as trustworthy as a full-suite run (no false-green from a bare invocation picking up a promoted global config, no false-red from the reverse).
- **Verified (2026-07-12):** `tests/run-one.sh` (116 lines) sources `tests/_host-sandbox-lib.sh` at line 64; `--sweep` flag at lines 33-36; `RC_E2E`/`RC_TEST_CONTAINER`/`RC_IMAGE` pass-through documented at lines 18-22 and exercised via the bare `bash "$RO_TEST_FILE"` exec at line 115.

### `bash tests/golden-master/capture.sh [--record|--check]` — rc behavior-preservation net (rip-cage-9oyh)
- **What it is:** a byte-identity harness for `rc`'s container-free command surface. `cases.sh` defines 22 `case_*` functions (measured 2026-10-24: `grep -c '^case_' tests/golden-master/cases.sh` → 22, matching `ls tests/golden-master/snapshots/*.exit | wc -l` → 22, and `capture.sh --check` → `22 checked, 0 failure(s)`); each drives one `rc` invocation against a fixed sandbox (`lib/sandbox.sh` — a repo-external, non-`mktemp` scratch root, because a golden master must be byte-identical run-to-run and a randomized path would inject nondeterminism before the scrub even runs) with content-keyed fake `docker`/`uname` shims (`lib/fake-bin/`, dispatch on WHAT is inspected/run, never call-ordinal — robust to the shimmed command's call sequence changing). `capture.sh --record` writes the scrubbed (`lib/scrub.sh` — strips absolute host/repo paths in nominal, realpath-resolved, and slugified forms) `{stdout,stderr,exit}` triple per case under `tests/golden-master/snapshots/`; `--check` (the default, no flag needed) diffs against the recorded baseline.
- **Argv byte-snapshots (distinct from the 22 `case_*` triples):** one `up-run-args-*.argv` file (`up-run-args-e2e.argv`) is recorded by sibling test `test-up-run-args-e2e.sh`, which reuses this harness's snapshot directory and `lib/scrub.sh` convention but is a separate driver file, not part of `cases.sh`'s own case list. (`test-up-run-args-full-chain.sh` and its `.argv` were retired in the msb migration S10 sweep — vacuous-green on retired docker-run machinery, commit 16c4089.) A second convention, `msb-flags-*.argv` (3 files, `msb-flags-full-chain`/`-minimal`/`-secret-nonpossession`), is recorded the same way by `test-msb-flags-generator.sh` for the config→msb-flags generator's argv (rip-cage-kl4r). All four `.argv` files live in the same `snapshots/` dir but are driven by these two OTHER test files, not by `capture.sh`. A second snapshot, `up-run-args-populated.argv`, comes from the same test under a populated `TEST_HOME` (one file per host-path condition `rc up` tests; the projection and symlink-parent mounts are asserted ABSENT by `P2`, since rip-cage-1spv moved them into config rows). `tests/test-config-list-matcher.sh` runs `tests/lib/config-list-match.py` over both against the list in `docs/reference/config.md` and fails on any rc-added token no row names (rip-cage-vgtv.3; the vgtv.7 ratchet reuses the script).
- **Wired into `tests/run-host.sh`** (line 595, `run_test golden-master/capture.sh`, runs in default `--check` mode) as part of the full host suite — container-free, no docker daemon required for the recorded cases themselves (the fake-bin shims stand in).
- **`self-check.sh` is NOT wired into `run-host.sh`** (intentional — see the comment at `tests/run-host.sh:592`). It's a two-directional meta-check of the scrub's own soundness (under-scrub: two independent scratch roots recorded independently must diff empty; over-scrub: a mutation canary must still go RED against a recorded baseline) — run on-demand when `cases.sh`/`scrub.sh` change, not a per-commit gate.
- **History (rip-cage-jmhn, closed):** the harness was de-flaked and re-recorded for msb-shaped output; `test-golden-master-sandbox-isolation.sh` guards the concurrent-run case.
- **Useful when:** any change to `rc`'s container-free command surface (arg parsing, dry-run output, JSON shapes, generated file content) where an accidental behavior change should be caught byte-for-byte; less useful for verifying an INTENTIONAL behavior change (re-record with `--record` after confirming the new output is correct, and expect drift until rip-cage-jmhn's msb re-target lands).
- **Re-record in the SAME commit as any change to output the cases print (rip-cage-iijs).** A change can reach these snapshots even when the changed command itself was never touched, because several cases print shared lists and defaults. The original instance (commit `b8839be`) left snapshot cases red until rip-cage-iijs because that bead's verification target never named this net; the two source files it named (the tool manifest and the config loader) are gone since ADR-031 D4.

### `cage/floor/floor-probe.sh` — the fail-closed floor probe on the BUILT image
- **What it is:** one root-owned 0555 script baked at `/usr/local/lib/rip-cage/floor-probe.sh`. Init runs it FIRST at every boot and refuses to start the agent shell on any failure; `rc test` runs the same file first. No escape hatch — no env var, no flag, no skip file — and a *missing* probe is itself a failure. It replaced the retired declaration validator ([ADR-005](../docs/decisions/ADR-005-ecosystem-tools.md) D11) per [ADR-031](../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5(b).
- **Speed:** under a second, inside a running cage
- **Catches:** the one part of the floor an extension Dockerfile can change — image CONTENT. Runtime user and `$HOME`, the scoped sudo grant, every root-owned guard file's owner AND mode bits, the `bd` wrapper indirection, where the floor's wrappers resolve to in the INTERACTIVE shell's `PATH`, the `.git/hooks` deny rule in the baked settings template, the ssh host-key pin, `python3`.
- **Useful when:** you changed `cage/Dockerfile`, or you are extending the image `FROM` it. **Read the probe's file header first** — it lists every check with the Dockerfile line it guards, and a floor property added to the Dockerfile but not to the probe is a containment gap that survives a green `rc test`.
- **Less useful when:** the question is about MOUNTS or EGRESS — those are msb config `rc up` emits before the cage exists ([ADR-031](../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5(a)/(d)), and the probe deliberately asserts nothing about them.
- **Its own harness:** `tests/test-floor-probe.sh` (NEEDS_CONTAINER) — boots the stock base, then two DELIBERATELY BROKEN extension images (one ending `USER root`, one with `chmod o+w` on a root-owned guard) and requires each to refuse the boot naming the property. Point it at a scratch base with `RC_FLOORPROBE_BASE_TAG=<tag>`.
- **Gotcha:** an image built before 2026-09-16 carries no probe. `rc test` on such a cage reports one legible `FAIL [0] floor: probe-present` line saying to rebuild; that is the fail-closed posture, not a harness bug.


### `./rc test <cage>` — in-cage safety stack
- **What it is:** runs six suites inside a running cage, in the order `cli/test.sh` lists them: the floor probe (above), `test-safety-stack.sh`, `test-skills.sh`, `test-bd-roundtrip.sh`, `run-recipe-smokes.sh` (the generic recipe-test runner, globbing `/usr/local/lib/rip-cage/recipe-tests/*.sh`) and `test-host-tool.sh`; a declared host-tool arm adds a host-tools check. The suites are the copies baked into the image, not the repo's: after editing one, `rc build` and recreate the cage before trusting `rc test` (rip-cage-1as6.11). `rc test --host` = the host suite; `rc test --e2e` = `test-e2e-lifecycle.sh`; `rc test --e2e-security` = `test-security-model-injection.sh`.
- **Speed:** ~10-20s (needs a running cage)
- **Catches:** the name-free floor (`.git/hooks` RO weld, managed-settings root-ownership, git identity, beads, skills mounted, CLAUDE.md topology, cwd + workspace-resolution cells) plus recipe behavioral depth. The recipe runner ACCUMULATES failures; an empty recipe dir is a clean no-op; `rc test` names zero guards (ADR-005 D12).
- **Useful when:** after `rc up`, or after changes to the Dockerfile, init, `settings.json`, or a recipe's smoke
- **Less useful when:** the cage failed to start (use `rc doctor`); it also does NOT prove a guard LOADS and FIRES under the agent runtime (see headless cells)
- **Prereq:** working cage. `SKIP_AUTH=1` turns auth/beads/git-identity FAILs into INFO.

### `./rc test --e2e` — full lifecycle E2E
- **What it is:** `tests/test-e2e-lifecycle.sh` — up/destroy + regression guards across staged workspaces
- **Speed:** ~90-180s warm; much longer with `RC_E2E_REBUILD=1`
- **Catches:** cage naming determinism, volume lifecycle, cleanup correctness, label-filtered destroy safety
- **Useful when:** before a release or after changing `cmd_up`/`cmd_destroy`, naming, or volume handling
- **Less useful when:** quick iteration

### Targeted test scripts — pick by area
| Area touched | Script |
|---|---|
| Image floor / Dockerfile containment property | `test-floor-probe.sh` (live), `test-dockerfile-sudoers.sh` (host; pins the probe's sudo grant against the Dockerfile's) |
| Claude login via msb `--secret`, `rc auth`, secrets-dir mount refusal | `test-auth-secret.sh` (host), `test-auth-secret-live.sh` (live, scratch `RC_IMAGE` only), `test-doctor-host-auth-scope.sh` |
| Config to msb argv (egress `network.allow`, secrets, mounts) | `test-msb-flags-generator.sh` (byte-snapshotted `msb-flags-*.argv`), `test-up-msb-args-translate.sh`, `test-up-run-args-e2e.sh`, `test-net-strict-default.sh` |
| Egress EFFECT on a live cage | `test-security-model-injection.sh` B8 (live, registered), `test-denial-visibility.sh` (host, stubbed msb). |
| Protected paths / mount refusal / symlink rows | `test-protected-paths-*.sh` (host + `-live`), `test-up-projection-rows.sh` (rc adds no projection or symlink-parent mount; absent-source refusal; missing-row and uncovered-symlink warnings; the cage-config skill's two steps), `test-hidden-repo-converge.sh`. |
| msb lifecycle (create, resume, graceful stop, crashed state, version floor) | `test-msb-lifecycle-graceful-stop.sh`, `test-msb-lifecycle-cockpit-reregistration.sh`, `test-msb-crashed-state.sh`, `test-msb-version-floor.sh`, `test-msb-boot-smoke.sh`, `test-image-drift-resume.sh`, `test-build-msb-load.sh`. `test-msb-lifecycle-create-resume.sh`, `test-msb-lifecycle-doctor.sh`. `test-msb-runtime.sh` runs in NO harness (rip-cage-1as6.10) |
| Host-tool line (ADR-032: declaration, gatekeeper, in-cage client) | `test-host-tool*.sh`, `test-host-tools-decl.sh`, `test-up-host-tools-site*.sh`, `test-doctor-host-tools.sh`; fixtures in `tests/fixtures/host-tool*` |
| Boot descriptor / multiplexer selection | `test-boot-descriptor.sh`, `test-multiplexer-composable.sh`, `test-multiplexer-*-at-create.sh`, `test-tool-launch-wrapper-env.sh` |
| Beads (bd wrapper, host preflight, roundtrip, redirect) | `test-bd-wrapper.sh`, `test-bd-host-preflight.sh`, `test-bd-roundtrip.sh`, `test-beads-redirect-validity.sh` |
| Skills mount / MCP shim | `test-skills.sh`, `tests/test_skill_server.py` (pytest; run via `uv run --with pytest pytest tests/test_skill_server.py`) |
| Worktree / git mount / covers | `test-worktree-support.sh`, `test-worktree-gitdir-validity.sh`, `test-git-config-cover.sh` (+ `-live`), `test-beads-exec-cover.sh` (+ `-live`), `test-mount-quota.sh` (+ `-live`), `test-guest-file-covers.sh` |
| Claude home / config seeding / unattended start | `test-claude-home-*.sh`, `test-claude-json-seed-synthesis.sh`, `test-claude-recipe-bypass-preaccept.sh`, `test-claude-unattended-start-live.sh`, `test-init-mount-guard-live.sh` |
| Pi (install, auth mount, cage context, e2e, no-extensions) | `test-pi-install.sh`, `test-pi-auth-mount.sh`, `test-pi-cage-context.sh`, `test-pi-no-extensions.sh`, `test-pi-e2e.sh` (skips without host auth), `test-provider-env-guest-absent.sh`, `test-up-provider-env-not-forwarded.sh` |
| DCG guard parity (pi + Claude) | `examples/dcg/smoke.sh` (DCG-PI-* checks; baked as a recipe test, run via `rc test`) |
| Doctor | `test-doctor-*.sh` (version-skew, runnability, dead-mount, json-doc, transcript-persistence, exec-source-deleted) |
| Injection-exfil real-cage probes | `test-security-model-injection.sh` via `rc test --e2e-security`; non-possession (secret absent from `/proc/1/environ`) rides msb `--secret`. Real-host flake: httpbin.org to httpbingo.org fallback. Verify green in your OWN shell. |
| The driver and harness hygiene | `test-run-host-*.sh` (two are manual-only, above), `test-scratch-cage-*.sh`, `test-rc-decomposition-structure.sh`, `test-production-image-tag-write-guard.sh`, `test-image-write-guard.sh`, `test-shared-scratch-path-guard.sh`, `test-real-home-pi-write-guard.sh` |
| Retired and uncovered | in-cage multiplexer lifecycle, agent-through-the-mux e2e (rip-cage-ely4.7.8), pi-substrate real-cage e2e: no committed test; say so rather than citing a file. Its host tier is covered: `test-up-projection-rows.sh` (the config rows) and `test-pi-hook-moved.sh` L0-L5 (20-pi links each mounted piece) |

All follow the PASS/FAIL/TOTAL convention; grep for `FAIL` in output.

---

## Runtime / observable

### `./rc doctor <cage>` — per-cage diagnostic
- **What it is:** labels plus live probes for one cage (mounts, auth, skills, beads) and three runnability probes: cwd floor (fresh exec cwd == `/workspace`), workspace resolution (`bd status` + `git status`; a bd schema error is a hard FAIL), host-vs-cage bd version skew (WARN-only). Also mines the DNS-denial trace into the exact `network.allow` line to add ("recently denied: ...").
- **Speed:** <5s
- **Catches:** missing mounts, auth state drift, a cage that composes but does not RUN, which host to allow
- **Useful when:** a cage is up but misbehaves; post-build proof that a freshly composed cage is runnable (`cage-ops` points here)
- **Less useful when:** no cage exists yet (`rc up`)
- **Regression tests:** the `test-doctor-*.sh` family in the table above

### Headless Claude dispatch inside the cage (`claude -p`)
- **What it is:** Claude Code ships inside the rip-cage image at `/usr/bin/claude`. Running `claude -p "<prompt>"` (with optional `--model sonnet`, `--debug`, `--debug-file /tmp/claude-debug.log`) produces a non-interactive completion — you can invoke it from the host via `msb exec` and get stdout back. Subagent dispatch, tool calls, and hook interactions all work.
- **Command:** `msb exec <cage> -- bash -lc 'cd /workspace; claude -p --debug-file /tmp/claude-debug.log "<prompt>"' < /dev/null` — stdin closed, or `claude -p` waits 3 s on an open pipe and warns before it runs (msb itself no longer waits for stdin EOF since 0.7.8, rip-cage-k56d); shape, bound and timings in [`examples/claude/README.md`](../examples/claude/README.md#headless-claude--p-from-the-host), live check `tests/test-claude-headless-live.sh`
- **Speed:** seconds to minutes; the same one-word prompt measured 6 s to 8.3 min in one cage under load (rip-cage-2dyy)
- **Catches:** behaviors that require a real Claude Code session in the cage — subagent dispatch success/failure, MCP tool discovery, CA-trust propagation to forked node procs, hook firing order, settings.json actually being loaded, auth token usage path
- **Useful when:** you're debugging a *runtime* behavior that no test script covers (e.g. "subagents fail fast with 0 tokens"), or you want to confirm a fix from the host without bouncing work back to the user's interactive session. Pair with `msb exec <cage> -- tail -f /tmp/claude-debug.log < /dev/null` in another shell to watch what the caged agent sees.
- **Less useful when:** the failure is deterministic at the env/config level — a shellcheck or `rc test` check is faster. Also costs tokens, so don't reach for it when a cheaper signal exists.
- **Gotcha:** auth rides the CCTOK msb secret, not a mounted credentials file; `rc auth` checks it before you blame a bug.
- **Why this matters:** without this, a host-side agent investigating an in-cage Claude Code bug can only inspect *static* state (env vars, files, mounts) and then hand the "push the button" step back to the user. With `claude -p`, the host agent can close the loop itself — run the repro, read the debug log, and confirm or refute a hypothesis in one session. It turns the cage from an opaque box into an observable subprocess.

### Headless pi dispatch inside the cage (`pi -p`) — guard LOAD+FIRE proof
- **What it is:** the pi analog of the Claude dispatch above. pi ships in the image; a non-interactive `pi -p "<prompt>"` fires the `dcg-gate.ts` guard, which the pi wrapper loads EXPLICITLY via `-e /etc/rip-cage/pi/dcg-gate.ts` (root-owned on its own separate load path; the agent's `<agentDir>/extensions/` is agent-owned — OPEN by default, ADR-027 D1, FIRM 2026-07-02: pi's own auto-discovery paths stay live even with DCG composed; `--no-extensions` is a documented LOCKED opt-in, see `examples/dcg/README.md`). This is the *only* mechanism that proves the guard actually LOADS and FIRES under pi — structural tests (DCG-PI-* checks in `examples/dcg/smoke.sh`, run via `rc test`) prove the guard is provisioned + correct + that the dcg binary denies via the wrapper, but cannot prove pi runs it.
- **Command:** `msb exec -w /workspace <cage> -- pi --provider <p> -p "<prompt that attempts a destructive command>"`
- **Catches:** guard load (does the wrapper's `-e` actually run the guard on pi startup), DCG deny path, fail-loud reason surfacing. Read `tool_execution_end isError=true` + the deny reason in the JSON.
- **Gotcha:** pi's credentials are msb secrets, not a mounted host file — rc never mounts the host's `~/.pi/agent/auth.json` (rip-cage-3w82). A provider works in the cage only if the cage config carries its `secrets:` entry, its `env:` placeholder (or the openai-codex placeholder `auth.json` mount) and its `network.allow` line. **Read the cage config before blaming a missing token.** Recipe: `.claude/skills/cage-config/recipes/pi-providers.md`.
- **Two verification altitudes — do not conflate:** DCG-PI-* checks in `examples/dcg/smoke.sh` (in `rc test`, auth-free, run by run-recipe-smokes.sh) vs. live LOAD+FIRE (this cell, authed, e2e/manual tier). `rc test` green does NOT prove the guard fires under pi. Keep live-fire out of the always-run regression — it needs auth and a real pi run.
- **Gotcha — a live pi-API e2e (one that SPENDS API: `test-pi-e2e.sh`; unlike the auth-free DCG-PI-* checks in `examples/dcg/smoke.sh`) can fail on a stale openai-codex token.** The cage never refreshes it: the operator's host pi does, and `codex-secret.sh` copies the current value into the secret at each run. A 401 from chatgpt.com reads like missing auth but is stale auth — have the human run host `pi` (`/login openai-codex` if lapsed), re-run `examples/pi-providers/codex-secret.sh`, then `rc up --replace <project>` (a plain `rc up` on a running cage only attaches; msb reads secrets only at start). The no-expiry lever is a static-key provider: `pi --provider openrouter --model anthropic/claude-haiku-4.5 -p "..."` with the OPENROUTER secret bound. Auth-free structural pi tests are unaffected.
- **See also:** `cage-claude.md` "Troubleshooting: subagent fails fast" section — codified runbook for the specific *"0 tool uses, ~2s"* pattern (auth-error narration is usually wrong; real cause is typically 1M-beta model + subagent, rate limit, or stale session).

### Direct guard probe — `dcg-guard` over a JSON envelope
- **What it is:** pipe a PreToolUse envelope straight into the guard binary and read `permissionDecision` back. No agent, no model, no auth, no tmux session. `printf '{"tool_name":"Bash","tool_input":{"command":"echo hi && rm -rf ~"}}' | /usr/local/lib/rip-cage/bin/dcg-guard` → `deny`. (The former `block-ssh-bypass.sh` guard sibling was **deleted** with the ssh cluster — [ADR-029](docs/decisions/ADR-029-msb-migration.md) D3.)
- **Speed:** sub-second.
- **Catches:** "does DCG actually block command X (including chained / substring-hidden X)" — the question, not whether an agent will *choose* to run it. The cheapest rung of the guard-verification ladder below `pi -p` / `claude -p` LOAD+FIRE.
- **Useful when:** auditing whether a guard layer is load-bearing before relaxing it (rip-cage-4r8); checking chaining-robustness after a `DCG_VERSION` bump; reproducing a deny decision in isolation. Same assertion shape `test-safety-stack.sh` checks 11f/11g/11h commit as regression.
- **Less useful when:** you need to prove the guard auto-LOADS under the agent runtime (extension/hook wiring) — that needs `pi -p` / `claude -p` (authed). This probe tests the engine, not the wiring (see `rip-cage-guard-engine-vs-policy-split`).

### Egress deny probes (msb `--net-rule`)
- **What it is:** drive a curl at a NOT-allowed host from inside a live cage (`msb exec <cage> -- curl -sS --max-time 5 https://<denied-host> < /dev/null`) and observe the msb default-deny effect: zero application bytes flow — as of msb 0.6.18 (`rip-cage-6v34.9`) the connect **fails immediately** (a denied domain fails DNS resolution, a denied IP fails at TCP connect; older msb <0.6.10 instead fake-accepted the connect and hung) — and a denied DNS query is refused + logged at trace level (surfaced by `rc doctor <cage>` as "recently denied: …"). `test-security-model-injection.sh` (B8) carries the committed, registered version.
- **Catches:** an allowlist entry that didn't reach the config's `network.allow`; a host that should be reachable but isn't (missing from `network.allow`); the deny, fix, `rc up --replace` repair loop end-to-end.
- **Useful when:** editing a config's `network.allow`, `cli/lib/msb_flags.sh` (the msb-flags generator, a test-only library since rip-cage-wla6), or the curated default seed. (The pre-cutover in-cage engine — `egress-rules.yaml` as a live REDIRECT ruleset, `rip_cage_egress.py`, `rip-proxy-start.sh` — is deleted; `cage/egress/egress-rules.yaml` survives only as the IOC-denylist data the msb-runtime floor consumes.)

### Fresh-cage drive on a throwaway config (the real-thing rung)
- **What it is:** `mktemp -d` a scratch project, `git init`, create `~/.config/rip-cage/projects/<cage>.yaml` from `share/rip-cage/cage.yaml.template` (or pass `--conf`), `./rc build` if the image or Dockerfile changed (a docker-only build leaves msb booting the old cache), `./rc up <scratch>`, then act as the agent: read init's stdout on the cold boot, `msb exec <cage> -- ... < /dev/null`, `claude -p` inside, curl a denied host, `./rc doctor <cage>`, `./rc test <cage>`, `./rc destroy <cage>`. Mind the one-cage-at-a-time VM policy on the 16 GB mac mini and the shared-host concurrency row.
- **Catches:** init step ORDER (invisible on a warm cage), a config the template got wrong, the denial loop end to end, anything the fake-shim tiers cannot fake (mount materialization, msb version behavior)
- **Useful when:** any change to `cage/init/`, `cage/Dockerfile`, `cage/boot/`, the config template, or `cli/up.sh` behavior a shim would fake
- **Less useful when:** the change is host-only parsing (rung 2 is faster); costs a VM boot and possibly a build
- **Gotcha:** your own host DCG guard blocks probe payloads containing destructive substrings before they reach the cage; write the payload to a file and feed it via stdin.

### Manual pre-release safety-stack validation on a fresh cage (release-gate altitude)
- **What it is:** before tagging, build a FRESH image and `rc up` a real cage, then confirm the floor by hand. Automated e2e is necessary but NOT sufficient (a backend-default flip can pass structural tests while the layer is disarmed). Follow `docs/reference/release-ceremony.md`.
- **Checklist:** `rc build` then `rc up` fresh; `rc test <cage>` all-green incl. the floor probe; DCG denies direct and `&&`-hidden destructive commands and allows a benign one; egress ENFORCES at the msb boundary (a not-allowed host fails immediately with zero bytes and surfaces in `rc doctor`'s "recently denied"; an allowed host passes); `rc auth` passes.
- **Useful when:** the pre-tag gate, especially after a base-image, msb, or dependency bump.

---

## Tools & CLIs

### `rc` (this repo's CLI) — host-only
- **Verbs:** `build up destroy test doctor auth` (six; ADR-031 D3). `./rc --help` lists flags.
- **Invariant:** hard-exits if `/etc/rip-cage/release` (root:root 0444, baked into every cage image, ADR-002 D14) is present; it never runs inside a cage.
- **JSON mode:** `rc --output json <cmd>`; `--dry-run` previews `up`/`destroy` without side effects.

### `bd` (beads) — issue tracking, host and in-cage
- **What it is:** the task tracker (see `CLAUDE.md`); host preflight `_bd_host_preflight` runs as part of `rc test`. Single-writer discipline over the msb mount (ADR-029 D7).

### Tools assumed present (not pinned)
- `jq`, `docker` (build-time only), `msb`, `git`; `uv` for Python. A bare `shellcheck` is NOT guaranteed (use `make lint`). Missing ones fail `test-prerequisites.sh`.

---

## Fit profiles — work-surface category, mechanism, QA kind

QA kind per dotpi ADR-010 D6: use it / break it / measure it / hand to human / skip. One bead can mix kinds.

| Work surface | Prefer (builder climbs) | QA kind | Why |
|---|---|---|---|
| **Containment / security floor** (Dockerfile floor properties, `floor-probe.sh`, protected-paths, mount rules, egress, secret non-possession) | `test-floor-probe.sh`, `test-protected-paths-*.sh`, `rc test <cage>`, then the live egress and non-possession probes | **Break it, with a live cage** | A green structural check does not prove the layer enforces. Plant a hostile workspace file, probe a denied host, try to write a root-owned guard, read `/proc/1/environ`. Trust a probe that asserts the system stayed *correct*, whose checker is out of the agent's reach (the floor probe and `rc test` run root-owned, outside the agent). Add a revert-to-RED positive control. |
| **`rc` verbs and `cli/*.sh`** (up, build, destroy, doctor, auth, test) | `make test`, `run-host.sh --host-only`, golden-master `--check`, `rc --dry-run up` | **Use it** for flags/UX; **break it** for error paths (bad config, missing msb, denied mount) | Fake-shim tiers are fast and catch parsing and argv; a shim cannot fake msb behavior, so ONE live `rc up` on a fresh config closes the gap. |
| **msb config generation** (`cli/lib/msb_flags.sh`, config template) | `test-msb-flags-generator.sh` + argv snapshots | **Break it** (hostile/bad config inputs); property-based once Hegel exists | Pure translation with a large input space; snapshots pin known cases only. |
| **Skills front door** (`.claude/skills/cage-config`, `cage-image`, `cage-ops`, `docs/reference/`) | A fresh agent follows the skill from scratch to a working cage on a throwaway project | **Use it**, plus **hand to the human** for whether the prose reads right | The skills ARE the how-to; the only real test is an agent composing a config/Dockerfile from them and `rc doctor` going green. |
| **Image content / boot / init** (`cage/Dockerfile`, `cage/init/`, `cage/boot/`) | `rc build`, `rc up <fresh>`, `rc test`; read init's stdout in order | **Use it** (cold boot) and **break it** (resume, kill, restart) | Init-order bugs are invisible on a warm cage; every resume is a fresh kernel boot. |
| **Host-tool line** (ADR-032: gatekeeper, `host-tool` client, `<cage>.tools.yaml`) | `test-host-tool*.sh` (fake-gatekeeper fixtures), `rc test <cage>` host-tools arm | **Break it** (undeclared tool, bad argv, oversized line, declaration swap) | The gatekeeper is an input boundary; assert it refuses, not merely that the happy path runs. |
| **Auth** (`rc auth`, `CCTOK` secret) | `test-auth-secret.sh`, `rc auth` | **Use it** (a real `claude -p` in a cage); **hand to the human** for token issuance/expiry | A real login cannot be faked or held by an agent. |
| **Composition recipes** (`examples/*`) | the recipe's `smoke.sh` via `rc test`; build the recipe image and `rc up` it | **Use it** | A recipe is a snippet an operator pastes; prove it by pasting it. |
| **Test harness / driver / ledger** (`tests/run-host.sh`, `_*.sh` helpers) | `test-run-host-*.sh` (manual-only), `test-rc-decomposition-structure.sh`, `--dry-run --ledger` | **Break it** (does a failing test go red, is a skip loud). `test-dark-test-guard.sh` (host-only, <2s) fails on any `tests/test-*.sh` no runner invokes that carries no `marker: manual-only-probe(<scope>)` line (rip-cage-1as6.10) | A harness that can pass vacuously is the repo's recurring defect class (silent-red, dark tests, vacuous skips). |
| **ADRs / docs only** | `test-adr-evolution-notes.sh`, `test-agent-readability.sh`, grep for stale cites | **Skip** (one-line reason); **hand to the human** for a FIRM-ADR change | No runtime behavior; a FIRM ADR contradiction is raised, not fixed. |
| **Pure refactor of `rc`** | the Refactoring gate command below, golden-master `--check` | **Skip** QA beyond the gate when the gate is green and byte snapshots hold | Byte-identity is the stronger proof. |
| **Performance / resource** (cpus, memory, VM boot time) | `rc up --cpus/--memory`, timing a cold `rc up` | **Measure it** | The instrument decides; no committed benchmark exists. |

---

## Grounding & design context

### ADRs — `docs/decisions/` (ADR-001 to ADR-032, see `INDEX.md`)
- **What it is:** decision records; tests assert on ADR-numbered invariants (e.g. `[ADR-013 D1]`). The msb migration is ADR-029, the distribution identity ADR-031, the host-tool line ADR-032, substrate projection ADR-027.
- **Useful when:** changing auth, protected-paths, egress, host-tool, projection: read the ADR first. Firmness is binding.
- **Less useful when:** internal plumbing no ADR covers

### ROADMAP, CLAUDE.md, `AGENTS.md`
- `docs/ROADMAP.md` (shipped vs fog), `CLAUDE.md` (agent context). The three project skills are the only home for their how-to: cite, do not duplicate.

---

## Build-it patterns

- **Targeted shell test.** Copy the shape of any `tests/test-*.sh` (PASS/FAIL/TOTAL; end with `[[ $FAILURES -eq 0 ]] || exit 1`). Host-only: add to `run-host.sh`. Needs a cage: add to `NEEDS_CONTAINER`.
- **Fake-shim host test.** Use `tests/_fake-runtime-lib.sh` for docker/msb PATH shims; assert nothing real was pulled, built, or created.
- **Throwaway probe.** One-liner `msb exec <cage> -- <cmd> < /dev/null`; delete when answered.
- **Minimal repro workspace.** `mktemp -d`, `git init`, `rc up $dir`. Pin `RC_IMAGE` to your own tag; never mutate `rip-cage:latest`.
- **Python test.** Only `tests/test_skill_server.py` is pytest; run through `uv run`.
- **Dry-run.** `rc --dry-run up|destroy` verifies argument handling without launching.
- **End-to-end repro via `claude -p`.** The headless cell above closes a runtime repro loop without handing it back to the human.
- **Property-based and mutation tools.** Flagged as build-it options at the top; none exist yet.

---

## Conventions worth knowing

- **`source rc` / bare `rc` may resolve a brew/PATH-installed `rip-cage`, not the repo copy (rip-cage-61al).** Use `./rc` and confirm with `which rc` + `./rc --version` before trusting a "mechanism absent" reading.
- **`rc` is host-only.** It exits when `/etc/rip-cage/release` is present; orchestrate cages from the host.
- **Cage naming** uses the last two path components; collisions get a 4-char hash suffix. Stage test workspaces for deterministic names.
- **Bind-mount parent dirs are created as root.** A folder the agent must write is declared in the boot descriptor's `owned_dirs`, and `rc up` hands it over as guest root before init (`share/rip-cage/guest-own-dir.py`, rip-cage-sk79.3); never add a raw `chown` sudo grant (follows symlinks, ADR-002 D12).
- **`SKIP_AUTH=1`** downgrades auth failures in `test-safety-stack.sh` to INFO.
- **Tests that print `FAIL` must `exit 1`** — maintain `FAILURES=0`, end with `[[ $FAILURES -eq 0 ]] || exit 1`; otherwise `run-host.sh` records silent-red.
- **Dark-test detection (rip-cage-b6ia).** Grep the ANCHORED `/test-NAME.sh` form across ALL invokers (`tests/run-host.sh`, `cli/test.sh`, `Dockerfile`, `Makefile`, CI yaml) before calling a test dark. A test that runs nowhere is the limit case of silent-red. `tests/test-dark-test-guard.sh` now automates this grep in the host gate; a marked file still runs nowhere, so cite it as manual-only, never as coverage.
- **Validate a baked config by PARSING it, not by running a fail-open consumer (ADR-025 D5).** DCG fail-open-skips a bad `DCG_CONFIG` and exits 0; use a strict parser (`tomllib`) and assert the config's EFFECT.
- **Validate a baked safety artifact's OWNERSHIP, not just presence (rip-cage-olen).** `stat` the file AND its parent dir as root; a root-owned file in an agent-writable dir is unlink-replaceable.
- **Release-gating signals run through repo-pinned artifacts** (`make lint`, `run-host.sh --host-only`); never install a tool in a workflow or hand-maintain a parallel test list; select arch-matrix assets by matrix arch.
- **Epic close / release gate = FULL host suite, and re-verify the delta since the last recorded re-verify** (`git log --since`), sweeping for carry-forward doc obligations.
- **Triage "CI red" from the run's own failed-file list** (`gh run view <id> --log-failed`), not the report's prose; confirm by the full `--host-only` run.
- **A baked test/artifact must never read a fixture from `/workspace`** (rip-cage-16t): `/workspace` is the rip-cage repo only in its own cage. Bake fixtures into the image.
- **Agent-as-launcher is a false-green (rip-cage-swv).** An agent e2e where the agent only launches one self-contained script proves nothing about agency; require >=2 distinct agent tool invocations and an artifact the agent's own tool action produced.
- **A probe asserting on real mount state needs ONE live run before ship** (rip-cage-uben): PATH-shim suites cannot fake host mount materialization. Classify destination-first.
- **A directory bind-mount sourced from a host tree that is rm+recreated after the cage starts goes ENOENT on opendir** (rip-cage-kstk). Fresh `rc up` after any host op that recreates the source tree.
- **Init-ordering / first-boot behavior is invisible on a warm cage (rip-cage-p1p).** For init step ORDER changes, drive `./rc build` then `./rc up <fresh>` and read init's output in order.
- **Monitoring an UNPINNED safety dependency (`@latest`): use a content/schema drift tripwire, not version equality** (rip-cage-9yg0), sentinel-gated so it fails closed if its grep target moves (`examples/dcg/smoke.sh` DCG-PI-PARITY-5a/b/c).
- **A named harness skip is legitimate when the changed branch is UNREACHABLE by the harness** (rip-cage-16c). Confirm the reached branch stays green and that unreachability is the dependency's, not your missing setup.
- **A test that reconstructs production setup instead of calling the shipped assembler is a bypass-path false-green** (rip-cage-l0u2.5): assert on the real helper, revert to RED.
- **Do not mutate the shared image tag at all — pin `RC_IMAGE` (rip-cage-lh62, supersedes the image half of rip-cage-na5j).** The old advice here was "swap a stub over the user's real `rip-cage:latest`, but arm a crash-safe `trap … EXIT INT TERM` first." That is not enough and the trap invites you to think it is: **SIGKILL runs no trap**, and the OS low-memory reaper SIGKILLs suite runs on a shared host as a matter of routine (twice on 2026-09-14). A kill inside the window leaves the operator booting every cage from a two-line alpine stub, silently; two concurrent runs also race on the one host-global tag, each able to put the other's stub back as if it were the real image. There is no careful-enough restore — the swap itself is the defect. Instead point rc at your own fixture tag: `rc` resolves its image through `IMAGE="${RC_IMAGE:-rip-cage:latest}"` (rc:69), so `RC_IMAGE=rip-cage-test-fixture:<case>` gives the same real, inspectable image with no window and no teardown dependency, and teardown is `docker rmi` by exact tag. Same answer rip-cage-7atw.19 reached for batch pollution (next bullet) and rip-cage-d2bo.2 for the msb cache. Enforced by `tests/test-production-image-tag-write-guard.sh` (static) and, for each host-tier test as it runs, by `tests/_image-write-guard.sh`: `docker` and `msb` stand-ins that refuse the write and FAIL the test that tried (rip-cage-mtlh). **The trap advice still stands for the tracked VERSION file**, which has no env override (rc re-reads VERSION unconditionally at rc:'RC_VERSION=', so in-place rename is unavoidable): arm an IDEMPOTENT `trap '<restore>' EXIT INT TERM` before the rename, disarm with `trap -` after. See `test-mutating-shared-live-state-needs-crash-safe-trap` (bd memory).
- **A test that spins ephemeral CONTAINERS/volumes (`rc up` / `docker run`) must register them for crash-safe cleanup, not just normal-path teardown (rip-cage-aqww).** Source `tests/_scratch-cage-lib.sh` and call `scratch_cage_register <name>` on the line right after cage creation; it arms an idempotent trap-composing (EXIT INT TERM) cleanup that `rc destroy`s each cage (both volumes). **The dividing line for whether a cleanup path may destroy is where the NAME came from, not what the path is called** (rip-cage-neu7.9, after a degenerate glob destroyed the human's own `code-personal` cage; relaxed on its temporal axis only by rip-cage-sygz.2). `run-host.sh` runs two start-of-run passes that sit on opposite sides of it:

  - `scratch_cage_sweep_registry` **destroys**, because every name it acts on was read back from the file this harness itself wrote (`_scratch_cage_registry_path`; only `scratch_cage_register` ever writes it, so a foreign cage cannot enter). A second, independent guard refuses any name lacking a harness scratch prefix (`rc-t-` / `T-tmp.`), so even a hand-edited registry cannot reach an operator cage. A cage whose registering test still runs (pid and start time in `<registry>-owners`) is left alone, so a gate start never takes a concurrent test's cage. A name whose cage is already gone is dropped silently; a refused name is logged and KEPT. This is what finally covers SIGKILL, which runs no EXIT trap.
  - `_warn_leftover_scratch_cages` **enumerates, so it may only report**: it names any leftover cage whose RAW `rc.source.path` label is under a swept temp root — never realpath the label, its dir may be gone — and prints a copy-pasteable `rc destroy <name>` for a human to run. It is the backstop for what the sweep refuses or never knew about.

  Deliberate gap: a test that registers a name of its own invention (`tests/spike-uuh9-port443.sh`) fails the prefix guard and is reported rather than swept. Corollary for any test using invented fixture names against a stub `rc`: point `RC_TEST_CAGE_REGISTRY` at a throwaway file, or a failing stub destroy leaves a permanent phantom the sweep refuses on every run. Distinct from the shared-live-state trap above: there you RESTORE pre-existing state; here you DELETE test-created resources. See bd memories `scratch-cage-crash-safe-trap-ephemeral-resources`, `rc-source-path-label-is-the-test-artifact-discriminator`, `bsd-realpath-returns-empty-on-missing-path`.
- **Registration is necessary, not sufficient — teardown ORDER and a swallowed destroy still leak (rip-cage-54q3, 2026-09-04).** Destroy the cage BEFORE removing anything it still has mounted (its mktemp workspace), and never `|| true` an `rc destroy` without printing name + exit code and counting it. The composed trap in `_scratch-cage-lib.sh` ran the test's own recursive delete first and swallowed a failed destroy; five running cages were left with a dead `/workspace` virtiofs mount, and `msb exec` reported the chdir ENOENT against the PROGRAM name (`spawn echo: not found`) — four investigations chased a missing binary. Try `msb exec <cage> -w / <cmd>` before concluding a binary is gone. Twelve bespoke-cleanup test files still carry the swallow (rip-cage-54q3.6). See memory `composed-cleanup-trap-that-removes-a`.

## Entrypoints

- `rc` plus `cli/*.sh`, `cli/lib/*.sh` — the CLI; verb dispatch near the bottom of `rc`
- `cage/init/init-rip-cage.sh` — first-start sequence; `cage/floor/floor-probe.sh` — the fail-closed floor check
- `cage/Dockerfile` — image definition; `cage/boot/boot.json` — boot descriptor
- `share/rip-cage/cage.yaml.template` — the shipped config template
- `tests/run-host.sh` — canonical host-test runner; `tests/run-one.sh` — hermetic single file
- `docs/ROADMAP.md` + `docs/decisions/` — the "why"; `.beads/` — issue state (`bd prime`)

## Refactoring fit profile (gate manifest — dotpi-aut6.8, 2026-08-09)

Per the ratified agent-first refactoring principles (dotpi-2114 notes; charter amendment V2 on dotpi-aut6.5). The files named below are GATE FILES — a refactor diff must not touch them; a needed gate edit raises to the granting brain.

- **Gate command (dispatch-time, hermetic — ran green 2026-08-09; re-green 2026-10-19 after rip-cage-b8kd waveB (56045ba), each leg ≤40s):** `make lint && bash tests/test-prerequisites.sh && bash tests/test-docker-daemon-hang.sh && bash tests/test-json-output.sh && bash tests/test-rc-commands.sh`. `make lint` runs the CI-pinned shellcheck (0.11.0) through docker; on a host without docker, run the direct `shellcheck` 0.11.0 binary over the Makefile's `BASH_SCRIPTS` and `TEST_SCRIPTS` lists with the Makefile's flags instead (rip-cage-1as6.8, 2026-11-28: the Linux host has no binary, and CI lint went red on four pushes that skipped lint). `tests/test-rc-commands.sh` joined this command 2026-10-24 (rip-cage-b8kd.47): it is fake-shimmed and hermetic, ~11s (measured 2026-10-24).
- **Gate files (fail-closed):** ALL `tests/test-*.sh` (172 files, measured 2026-11-28), ALL shared test helpers `tests/_*.sh` (rip-cage-yjh6 D4), `Makefile` (BASH_SCRIPTS + TEST_SCRIPTS + lint/test targets), `tests/run-host.sh`, `tests/golden-master/**`.
- **D3 conformance:** hermetic subset conforms (stable CLI boundary, deterministic, <2min total). Not covered vs full CI: docker image build, full host suite (network-fetched deps), container/e2e tiers.
- **Green-at-dispatch:** checked by the dispatching brain; result recorded on the dispatched bead.
- **Test-subject rule (human ruling 2026-10-16, option B on rip-cage-b8kd; a reading of dotpi ADR-006 D3 clause 2):** when a bead's SUBJECT is a broken gate file (the defect lives in the test itself), the granting brain may grant a worker or driver an edit licence over it. Conditions, all required:
  1. The brain names the exact licensed file(s) in the grant package and on the bead before dispatch; every other gate file stays untouchable, and the seat raises rather than widening the list mid-task.
  2. The gate command's own legs (`tests/test-prerequisites.sh`, `tests/test-docker-daemon-hang.sh`, `tests/test-json-output.sh`, `tests/test-rc-commands.sh`, the `Makefile` lint list) are never licensed; a bead whose subject is one of them stays brain-edited (with the residue label) or parks for the human.
  3. Positive control in the ship-record: the fixed test fails against a mutated or reverted subject and passes against the real code, both runs pasted verbatim.
  4. The gate command stays green on the final commit.
  5. Residue label `gate-edit:granted` plus a one-line reason on the bead, sweepable on return.
  Done when a stamping brain has checked conditions 1–5 on the bead.

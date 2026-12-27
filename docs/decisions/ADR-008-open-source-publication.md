# ADR-008: Open-Source Publication

**Status:** Proposed
**Date:** 2026-04-13 (D6 evolved 2026-12-15 — two images per tag, default and floor, rip-cage-n7kw.11.3)
**Design:** [Open-Source Readiness](../2026-04-13-open-source-readiness-design.md)
**Related:** [ADR-002](ADR-002-rip-cage-containers.md) (container architecture), [ADR-003](ADR-003-agent-friendly-cli.md) (CLI design)

## Context

rip-cage is a functional Docker sandbox for Claude Code agents. The core CLI (`rc up .`) works, the safety stack (DCG + compound command blocker + allowlists) is tested with 40+ checks, and the architecture is documented in 6 ADRs and 13+ design docs.

However, the repo cannot be published as-is. There is no LICENSE file (legal blocker), personal data is embedded in docs, there's no versioning or CI, and contributors have no onboarding docs. A comprehensive scan identified 11 actionable items across 4 priority tiers.

## Decisions

### D1: MIT License

**Firmness: FIRM**

Use the MIT license. The repo already claims MIT in the README. Copyright holder: "rip-cage contributors" (not an individual name). Year: 2025-present.

**Rationale:** MIT is the most permissive widely-recognized license. It's compatible with the Apache-2.0 licensed DCG dependency built into the Docker image. The "contributors" copyright holder avoids tying the project to a single person.

**What would invalidate this:** Discovery of a dependency with an incompatible license (e.g., AGPL). Currently all dependencies are MIT or Apache-2.0 compatible.

### D2: Scrub personal data from tracked files only

**Firmness: FIRM**

Replace personal paths, usernames, and emails in all tracked files with generic placeholders. Do NOT attempt to rewrite git history — the cost (force-push, broken forks) outweighs the benefit (old commits contain paths that are already public via GitHub).

Specific replacements:
- `/Users/jonat/code/...` → `~/projects/...` or context-appropriate generic path
- `jsnyde0` in docs → `youruser`
- `jonatansnyders@gmail.com` in docs → `you@example.com`
- Error message examples with personal paths → generic `$HOME/projects`

**Rationale:** Current file state is what users see. Git history is rarely browsed and contains no secrets (paths and usernames are not credentials). History rewriting breaks all existing clones and forks.

### D3: Semantic versioning starting at v0.1.0

**Firmness: FIRM**

Use semantic versioning (major.minor.patch). Start at `0.1.0` to signal "usable but pre-1.0". Store the version in a `VERSION` file in repo root (single source of truth). The `rc --version` flag reads this file.

**Rationale:** `0.1.0` communicates that the tool works but the API may change. A `VERSION` file is simpler than parsing `git describe` and works in release tarballs without `.git/`. Docker images are tagged with the same version string.

**Alternatives considered:**

| Approach | Pros | Cons |
|----------|------|------|
| **VERSION file** | Simple, works without git | Extra file to maintain |
| `git describe --tags` | Automatic | Breaks in tarballs, CI needs git history |
| Hardcoded in `rc` | No extra file | Easy to forget updating |

### D4: CI pipeline — lint and build first, integration tests later (revised 2026-12-27)

**Firmness: FLEXIBLE**

Start with a GitHub Actions workflow that runs:
1. `shellcheck` on all bash scripts
2. `docker build` to verify the image compiles

Integration tests (`rc test`) require Docker-in-Docker or a self-hosted runner. Defer this to a follow-up rather than blocking the initial release.

**Local==CI by construction (added 2026-05-28, rip-cage-wn4).** Every CI validation surface must be invoked through a repo-pinned artifact that a developer runs identically locally — a pinned tool container image and/or the canonical test driver — never a CI-only re-implementation. Concretely: do not `apt-get install` a tool inside a workflow (the version drifts from local dev), and do not hand-maintain a parallel test list or fixture in workflow YAML (it drifts from the canonical driver). The lint gate runs `make lint` (which runs the pinned `koalaman/shellcheck:v0.11.0` image) in both `ci.yml` and `release.yml`; the host-test gate runs `tests/run-host.sh --host-only` (one driver, denylist-default classification). The pre-tag gate is **both** `make lint` **and** the full `tests/run-host.sh --host-only` run — not lint-only and not a per-changed-file subset (see D8's release-ceremony step 1). The strictness bar (fail-on-info, no `--severity`) is revisitable; the local==CI invariant is the durable part.

**Arch-matched CI tooling (added 2026-06-25, rip-cage-9t8k).** Any tool a workflow *fetches by architecture* (a downloaded binary such as `yq`) must select the binary per `matrix.arch` (`yq_linux_${matrix.arch}`), never hardcode one arch. This is the binary-arch form of the same drift the local==CI invariant guards against — a CI-only assumption that bites only on a real tag. The v0.9.0 tag's first CI run published **nothing**: the native arm64 build downloaded the amd64 `yq` → `Exec format error` (exit 126) → the manifest-merge job skipped → no image at `:VERSION`/`:latest` (`rip-cage-9t8k`, commit 224c150; v0.9.0 was the first release to exercise the native arm64 runner). 
**A pushed release tag is never reused (revised 2026-12-27, rip-cage-jnxo.6).** When a release run fails, even one that published nothing, land the fix on `main` and cut a new patch version. A `v*` tag cannot be moved or deleted once pushed: GitHub ruleset 24729982 refuses it. `release.yml` holds the image side through `.github/scripts/release-guard.sh`, before anything builds and again before anything is tagged: it refuses a commit that is not on `main`, refuses a version whose image or `-floor` image already exists (a registry answer other than 404 refuses too), and moves `:latest` and `:floor` only when the version is the highest `vX.Y.Z` tag. So one version name means one image. A merge that failed halfway cannot be re-run either; it costs a patch number.

**Rationale:** Shellcheck + build catches the majority of contribution errors (syntax, Dockerfile issues) without the complexity of DinD. Integration tests are valuable but shouldn't block the first public release. The local==CI invariant was added because CI-only validation surfaces silently diverge from local dev and the gap bites only after a tag is public: the v0.4.x release burned **three tags** when CI's apt-installed shellcheck 0.9.0 emitted info findings that local 0.11.0 did not, surfacing only on tag push when the formula sha was already pinned.

**Alternatives considered:**

| Option | Rejected because |
|---|---|
| Keep CI-only tool installs + parallel test lists | `reasoned:` two sources of truth guarantee eventual drift; the failure surfaces post-tag where it is most expensive to fix |
| Shared fixture file (CI + driver both source it), but keep CI's own test list | `direct:` rip-cage-wn4 — fixes fixture drift but leaves the test-list drift live; CI's inline list was already stale (missing pytest/firewall/config-init host tests) |
| Re-point a tag whose release run published nothing (this decision's clause until 2026-12-27) | `direct:` ruleset 24729982 refuses the delete; `reasoned:` a reusable name also defeats any later digest pin, and saves only a patch number |
| Loosen the lint bar to `--severity=warning` instead of pinning | `reasoned:` lowers signal without closing divergence; warnings would still differ across versions. The burned tags were a *version* problem, not a *strictness* problem |

**What would invalidate this:** (a) If shellcheck + build proves insufficient to catch real contribution breakage — invest in DinD or a self-hosted runner. (b) If a `make lint` / `apt-get install ... shellcheck` reappears in a workflow, or a second test-list/fixture is added outside `tests/run-host.sh`, the invariant has been violated — that is the regression cue. (c) A new CI tool fetched by architecture without a `matrix.arch` selector is the same drift in binary-arch form — the cue is a per-arch native job failing with `Exec format error`. (d) The tag ruleset is removed, or a release has to be withdrawn under its own version number: re-open the never-reused rule.

### D5: Bash 3.2 compatibility is a hard requirement

**Firmness: FIRM**

The `rc` script must work with bash 3.2 (macOS default). Any bash 4+ syntax is a bug. The one known offender (`${var,,}`) was removed by rip-cage-m7c; the rule is restated at `CONTRIBUTING.md:'Bash 3.2 compatibility is required'`.

**Rationale:** macOS ships bash 3.2 due to GPLv3 licensing of bash 4+. Requiring users to install bash 4+ just to run `rc` is unnecessary friction. The `rc` script uses only basic bash features; the one 4+ usage that existed when this was written was cheaply replaced with `tr` (rip-cage-m7c), and holding the line has cost nothing since. *(Tense corrected 2026-09-14, rip-cage-o5be: the clause read "the one 4+ usage is easily replaced with `tr`" in the present tense, implying an offender the decision body one line above already records as removed. `direct:` `grep -rn ',,}' rc cli/` returns nothing.)*

**What would invalidate this:** Watch for the constraint starting to cost something. This decision's rationale rests on "holding the line has cost nothing since" — so the first cue is a change where the bash 3.2 workaround is materially worse than the bash 4 construct it replaces, or where `tests/test-bash32-constructs.sh` (run by `make lint`) blocks a legitimate change rather than catching an accident. The second cue is the target losing its user: a supported macOS release whose `/bin/bash` is no longer 3.2, or `rc`'s documented entrypoint no longer resolving to macOS's system bash. Either cue surfacing is the signal to re-open D5 — not to quietly break compatibility. *(Predicate added 2026-09-15, rip-cage-nsnw: D5 predated the ADR-008 D1 requirement that every decision carry one. Landed through the FIRM alignment gate on the human's explicit yes to this wording; D5's firmness and decision text are untouched.)*

### D6: Pre-built Docker image on GHCR

**Firmness: FLEXIBLE**

**Implemented at v0.2.0.** Publish images to `ghcr.io/jsnyde0/rip-cage:<version>` on tagged releases (multi-arch: `linux/amd64,linux/arm64`). `rc up`'s auto-build branch tries `docker pull "${RIP_CAGE_IMAGE_REGISTRY}:${RC_VERSION}"` (default registry `ghcr.io/jsnyde0/rip-cage`) and retags the pulled image to `rip-cage:latest`. On pull failure (offline, unauthenticated, missing tag), falls back to local `docker build`. `RIP_CAGE_IMAGE_REGISTRY=""` (explicit empty) opts out of the pull entirely — useful for local dev. `rc build` (the explicit command) is unchanged and always builds locally.

**Staleness check (added post-v0.2.0):** The Dockerfile bakes `org.opencontainers.image.version=$RC_VERSION` (via `ARG RC_VERSION` + `LABEL`) at the very end of the file so version bumps don't invalidate upstream layer cache. `rc up` calls `_image_is_current` before the provisioning gate: if the label is missing, `<no value>`, or mismatches `RC_VERSION`, the local image is treated as stale and `_pull_or_build` is invoked — same code path as a missing image. Any local `rip-cage:latest` lacking the version label — including pre-GHCR local builds and the unlabeled v0.2.0 GHCR image alike — is treated as stale; users see a one-time re-provision after upgrading to the labeled-image release. If `RC_VERSION` is `"unknown"` (VERSION file absent, e.g. malformed checkout), the staleness check is skipped and the local image is treated as current. `--dry-run` on a stale image reports the would-pull-or-build message (same as missing-image).

**Evolved in place 2026-12-15 — two images per tag (`rip-cage-n7kw.11.3`; brain:rip-cage ruling Q1 (a) on `rip-cage-n7kw`).** `cage/Dockerfile` has two stages since `rip-cage-n7kw.11.2`: `floor` (the containment floor plus generic mechanics, no agent) and the default stage after it (the floor plus the claude and pi recipe lines; bun left it 2026-12-24, `rip-cage-0xm8.4`). Each tag publishes both, on the one `ghcr.io/jsnyde0/rip-cage` package:

| Image | Built from | Tags | Who uses it |
|---|---|---|---|
| default | the last stage, as `rc build` builds it | `:<version>`, `:latest` (unchanged) | `rc up`'s pull, and every Dockerfile that starts `FROM ghcr.io/jsnyde0/rip-cage:latest` |
| floor | `docker build --target floor` | `:<version>-floor`, `:floor` | a Dockerfile that composes its own agent set, starting `FROM ghcr.io/jsnyde0/rip-cage:floor` |

`release.yml` builds both per arch, runs the floor probe on each pushed digest, and only then merges and tags, so no tag points at an unprobed image. `rc up`'s pull is unchanged: it pulls the default `:<version>` only. Tags stay suffixes on one package rather than a second package, so the visibility flip and the registry name stay single. The first floor publish waits until the floor stage carries no agent wiring (`rip-cage-n7kw.11.6`); the ceremony doc says so.

**Evolved in place 2026-12-26 — no Docker needed to pull (`rip-cage-am8h`).** When Docker does not answer, `rc up` provisions the same `:<version>` image with `msb image pull`, then `msb image save | msb load --tag` to name it `rip-cage:latest` (msb has no tag verb). Downloads from GHCR through msb break in transit (about 40 attempts on msb 0.7.8, 2 on 0.8.5), so the pull retries up to `RC_MSB_PULL_ATTEMPTS`, default 60; a missing tag or refused auth stops at once. There is no build fallback on this path. With Docker running, nothing changes: Docker pulls, so its store keeps `rip-cage:latest` for operators who build on it.

**Rationale:** Building the multi-stage image (Go + Rust + Debian) takes 5-10 minutes on a clean machine. A pre-built image reduces first-use time to ~30 seconds. GHCR is free for public repos and integrates natively with GitHub Actions.

**Release-ceremony note:** GHCR packages default to private on first push. The release-ceremony checklist includes a one-time human action to set the `rip-cage` package's visibility to Public on github.com. The full step-by-step ceremony lives at [docs/reference/release-ceremony.md](../reference/release-ceremony.md) — the consolidated source of truth.

**What would invalidate this:** If the image size becomes unmanageable (>2GB) or if users need to customize the build (e.g., different base image). In that case, the existing `RIP_CAGE_IMAGE_REGISTRY=""` opt-out and explicit `rc build` already provide escape hatches; no further design change needed.

### D7: Install methods — Homebrew is primary, from-source is supported

**Firmness: FLEXIBLE**

**Updated at v0.2.0** (was: "Makefile is optional, not required"). The primary installation method is `brew install jsnyde0/rip-cage/rip-cage`. The Makefile + symlink path (`git clone … && make install`) is retained as the "From source" install for contributors and users without Homebrew.

**Rationale:** The single-file CLI design is still a feature — `rc` is one bash script. Homebrew packages it without changing that design (the formula installs the repo to `libexec/` and symlinks `bin/rc`, and `rc`'s `_resolve_script_dir` follows the symlink). Brew handles upgrades, completion install, and the `jq` + `yq` dependencies automatically — the friction wins from real-world install testing outweigh the "power users prefer symlinks" framing.

**Alternatives considered:** See D8 for the Homebrew packaging shape (single-repo tap vs separate tap vs homebrew-core).

### D8: Homebrew tap shape — separate tap repo (revised 2026-12-27)

**Firmness: FLEXIBLE**

**Added at v0.2.0. Revised to separate tap repo after smoke-test showed single-repo pattern doesn't work with Homebrew's naming convention.**

The Homebrew formula lives in [`jsnyde0/homebrew-rip-cage`](https://github.com/jsnyde0/homebrew-rip-cage) (the standard Homebrew tap pattern). Users install via `brew install jsnyde0/rip-cage/rip-cage`. **The tap is the formula's only home** (revised 2026-12-27, rip-cage-jnxo.7): this repo keeps no copy. `packaging/scripts/update-formula-sha.sh` patches the formula in the tap clone (`../homebrew-rip-cage`, or `$RC_TAP_DIR`) after the tag, and refuses when there is no clone. The formula installs the release tarball whole, so `.gitattributes` keeps the test suite, `history/`, `.beads/` and `.github/` out of it; `tests/test-release-archive.sh` holds that list against what `cage/Dockerfile` copies.

**Rationale:** Homebrew's `brew tap user/name` hardcodes a clone of `github.com/user/homebrew-name`. The `homebrew-` prefix is not optional. A "single-repo tap" only works if the project repo itself is named `homebrew-*`, which is awkward. The separate tap repo is the universal pattern (used by `gh`, GoReleaser, etc.) and the only one that makes `brew install user/tap/formula` work without a manual `brew tap ... URL` step.

**Release ceremony (tap sync).** The full step-by-step with commands lives at [docs/reference/release-ceremony.md](../reference/release-ceremony.md) — the load-bearing decisions this ADR pins:
1. **Pre-tag gate — run the FULL host suite, not lint-only.** Before tagging, run both `make lint` and `bash tests/run-host.sh --host-only` (the full ordered host suite, not a per-changed-file subset). A sibling-decayed positive control in an *untouched* test file escapes every per-bead / per-changed-file scope but not the full run — v0.9.0 shipped a stale floor-protection assertion (in `test-pi-substrate-mounts.sh`, asserting retired symlink wiring) to the release gate because the epic close ran only lint plus the beads it touched (`rip-cage-r92e`, commit f494a31; see D4's pre-tag gate).
2. Tag → GHCR publish (existing; multi-arch native builds — see D6).
3. `packaging/scripts/update-formula-sha.sh` patches `Formula/rip-cage.rb` in the tap clone. **The versioned tarball `url` tag and the `sha256` MUST be patched together** — a stale `url` against a fresh `sha256` ships a formula whose tarball fails checksum and breaks `brew install` for every user on that release. This shipped broken on **v0.5.0 and v0.5.1** before the script was fixed (`rip-cage-ndz`, commit 49992c1) to `sed` the `url` tag from `VERSION` alongside the `sha256`.
4. **Verify end-to-end before pushing** — `packaging/scripts/update-formula-sha.sh` patches the tap clone but does **not** run `brew fetch`, so this stays a manual gate. (a) Cross-check the live tarball sha against the pinned sha: `curl -sL <url> | shasum -a 256` == `Formula/rip-cage.rb`'s sha256. (b) Fast-forward the **local** tap clone first — `git -C "$(brew --repository)/Library/Taps/jsnyde0/homebrew-rip-cage" pull --ff-only` — so `brew` verifies the *pushed* formula, not a stale local copy. (c) `brew fetch jsnyde0/rip-cage/rip-cage` (exit 0) exercises brew's real download+checksum, the actual breakage point. Eyeballing the formula diff is insufficient (it cannot catch a url/sha mismatch against the published tarball).
5. Commit + push the tap

**Alternatives considered:**

| Approach | Pros | Cons | Rejected (warrant) |
|----------|------|------|--------------------|
| **Separate `homebrew-rip-cage` tap repo (chosen)** | Standard pattern; `brew install` works out of the box | A formula change is reviewed in the tap repo, not here | — |
| A formula copy in this repo, synced to the tap by the script (this decision until 2026-12-27) | Formula reviewed beside the code | Two homes | `direct:` rip-cage-jnxo.7 — the copies had drifted by hand edits, so a review of one did not cover the other |
| Single-repo tap | One repo | Doesn't work — Homebrew prepends `homebrew-` to repo name, so `brew tap jsnyde0/rip-cage` looks for `homebrew-rip-cage` | `tested:` smoke-test on Mac Mini confirmed this fails |
| homebrew-core submission | Brew users get it for free (`brew install rip-cage`) | Strict review; usage threshold (~75 GH stars); slow merge | `external:` HB-core docs require sustained usage; revisit at v1.0 if there's demand |
| npm wrapper | Familiar for JS devs; ClaudeBox precedent | Node dependency for a bash tool is jarring | `reasoned:` doesn't fit the audience (Claude Code users mostly have docker + brew already) |
| curl-pipe-bash installer | Zero deps; works on any *nix | Divisive ("don't pipe curl to bash"); no upgrade story | `reasoned:` brew + git-clone covers everyone willing |

**What would invalidate this:** Formula needs to grow to multiple variants (rc-stable, rc-edge, rc-experimental), or homebrew-core submission becomes viable (project has clear traction and a stable API). Revisit then — separate tap or homebrew-core become the right shapes at that scale.

## Deferred

- **GH Action for auto-sha256 bump** — `scripts/update-formula-sha.sh` is the load-bearing piece; wrapping it in CI that fires on tag push (and either auto-commits or opens a PR) is a small follow-up. Shrinks the post-tag broken-`brew install` window from "however long the human takes" to "CI runtime." Any such automation must also absorb the **`brew fetch` verification gate** (ceremony step 3) — currently verifier-only knowledge, not in the script — so it fails the bump rather than pushing a checksum-broken formula unattended.
- **DinD-based end-to-end `brew install` smoke test in CI** — would catch formula regressions automatically but requires Docker-in-Homebrew. Manual smoke check at release ceremony covers it for now.
- **Git history rewrite** — Personal data in old commits is not a security risk (paths, not credentials). The cost of force-pushing outweighs the benefit.
- **Windows support** — `rc` is bash; WSL2 works but is untested. Not a launch blocker.

## canonical_refs

- [ADR-002](ADR-002-rip-cage-containers.md) (container architecture), [ADR-003](ADR-003-agent-friendly-cli.md) (CLI design) — upstream constraints (see header `**Related:**`).
- [ADR-013](ADR-013-test-coverage.md) D5/D6 (CI tiers — full host-only suite; host-only determinism) — the pre-tag full-suite gate (D4/D8) builds on these.
- [ADR-001](ADR-001-fail-loud-pattern.md) (fail-loud) — a skipped/missing publish (manifest merge skipped, broken formula) must fail loud before shipping.
- [docs/reference/release-ceremony.md](../reference/release-ceremony.md) — the consolidated agent-facing ceremony checklist (D6/D8 point here; `rip-cage-ynv`).
- bd memories: `epic-close-reverify-delta-and-carry-forward-sweep` (full-suite-vs-subset gate, D8 step 1), `ci-new-tool-dependency-needs-arch-matrix-coverage` (arch-matched tooling, D4), `rip-cage-homebrew-formula-url-sha-coupling` (url/sha + brew-fetch gate, D8 steps 3–4), `ci-shellcheck-version-divergence` (the burned-tags lint precedent, D4).
- v0.9.0 worked example: commits `f494a31` (r92e full-suite test fix), `224c150` (9t8k arch-matched CI fix), `09f1394` (formula sha pin).

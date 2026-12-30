# Release ceremony

The single agent-facing checklist for cutting a rip-cage release. The global `/release` skill does **not** know the rip-cage-specific steps (GHCR visibility flip, `packaging/scripts/update-formula-sha.sh`, multi-arch manifest smoke, the Homebrew tap push) — this doc is the source of truth for them.

> **Why this exists:** the ceremony used to be scattered across `CHANGELOG.md`, ADR-008 (D6/D8), and a closed bead's design. A new agent tagging a release reconstructed the steps from those fragments. This is the consolidation.

The post-tag sequence is **time-sensitive**: the Homebrew formula's stable `url` is broken between the tag push and the sha256-update commit (`brew install --HEAD` covers that window). Move through steps 5–8 promptly.

There is also an earlier, expected transient: between the version's PRs **merging to `main`** and the **tag being pushed** (step 4), a `brew install --HEAD` user's first `rc up` will try `docker pull ...:$VERSION`, get a 404, and fall back to a local build (~5–10 min). This is acceptable — `--HEAD` users opt into bleeding-edge — and resolves automatically once the tag publishes the image. No action needed; just don't be alarmed by 404s in that window.

## Prerequisites

- `VERSION` already bumped to the target `X.Y.Z` on `main` (the `/release` skill or a prior bump did this — `release.yml` verifies the tag matches `VERSION`). **Verify it rather than assuming it** — `cat VERSION`. The v0.13.1 cut found `VERSION` still on the *previous* release's number; if it's stale, do the bump here (VERSION + a `CHANGELOG.md` section for the new version) before step 1.
- **If you bumped `VERSION`, regenerate the two golden-master snapshots that embed the version string** — `tests/golden-master/snapshots/version_flag.stdout` and `.../up_dry_run_json_absent_create_image_absent.stdout`. Nothing else in the tree hard-codes it. `bash tests/golden-master/capture.sh --check` names any mismatch; fix those two files by hand rather than `--record`-ing all 55 (a blanket re-record silently absorbs unrelated drift). *Skipping this is why CI was red on both of v0.13.0's own release commits* — the bump landed without the snapshots and every later run inherited the failure.
- All PRs targeting this version merged to `main`.
- You are on a clean `main` (`git status` clean, `git pull` current).

## Checklist

### 1. Pre-flight

```bash
bd preflight        # clean — no blocking issues
```

### 1b. Merge the open pin bump

The image pins what it installs ([ADR-005](../decisions/ADR-005-ecosystem-tools.md) D3). A weekly job (`.github/workflows/bump-pins.yml`) keeps one PR open that moves the pins. Before a release, merge it:

```bash
gh pr list --head bot/bump-pins --base main          # the open bump PR, if any
python3 .github/scripts/bump-pins.py --dry-run       # current and newest, per pin
```

The dry-run replaces looking each version up by hand. If it shows a bump and no PR is open, run `gh workflow run bump-pins.yml`. CI on the PR starts only after you press "Approve workflows to run". The script's header lists the pins it does not cover.

To hold a pin back, commit two edits on the PR's branch: its old version, and a line in the script's `HELD` table with the reason. Without the `HELD` line the next weekly run bumps it again.

Done when the dry-run on `main` shows no `yes`.

### 2. Pre-tag gate — run the FULL host suite (not lint-only)

Both gates must pass **before** tagging:

```bash
make lint                          # pinned koalaman/shellcheck:v0.11.0 (same image CI runs)
bash tests/run-host.sh --host-only # the FULL ordered host suite — NOT a per-changed-file subset
```

> **Why the full suite, not just lint or the changed tests** *(v0.9.0 lesson A)*: an epic close that runs only lint plus the beads it touched lets a **sibling-decayed** control in an untouched test file survive to the release gate. v0.9.0 shipped a stale floor-protection assertion (in `test-pi-substrate-mounts.sh`, asserting retired symlink wiring) precisely because the close ran a per-bead subset. A decayed positive control in an untouched file escapes every per-bead / per-changed-file scope but **not** the full ordered run. `make lint` is the local==CI lint gate; `tests/run-host.sh --host-only` is the local==CI host gate (one driver, denylist-default classification — ADR-008 D4). Local must equal CI by construction; don't tag on a subset.

> **Also confirm CI is actually green on `main` before tagging** *(v0.11.0 lesson)*: a green `--host-only` run on **macOS** does NOT prove CI (**Linux**) is green for the same commit — platform-path-dependent tests can diverge (the FHS reserved-path set differs; `config_mode=ro` shadow-mount interactions differ — see `.claude/verification.md`'s Local-vs-CI divergence checklist and `bd memories release-pretag-gate-blind-to-live-ci-status`). Run:
>
> ```bash
> gh run list --branch main --limit 5
> ```
>
> and confirm the latest CI run succeeded on the commit you're about to tag. **`release.yml` now enforces this** (rip-cage-1as6.20): its `ci-green` job fails the release, before anything builds or publishes, unless the tagged commit's `ci.yml` push run concluded `success` — it waits for a run still in progress, and fails naming the run when it is red or absent. A pre-existing red therefore blocks the tag: fix it (or file it and fix it) on `main` first. Each per-arch build also runs the baked floor probe on its pushed digest before the merge job tags anything (rip-cage-1as6.7). This manual check stays as the cheap early read; the workflow is the enforcement.

### 2b. Local live run — the live-cage files CI does not run, ledger committed

CI runs the credential-free live-cage files on every push (`.github/workflows/live-cage-kvm.yml`, [ADR-013](../decisions/ADR-013-test-coverage.md) D5). The rest of NEEDS_CONTAINER — the files needing a real login, plus the few needing something a hosted runner lacks (host `bd`, an image with the beads or herdr recipe, a running cage) — runs here, on the maintainer's host, before tagging. That workflow's header names each of them and why; the list below is read from it, never copied.

1. Confirm the live-cage job is green on the commit you are about to tag: `gh run list --workflow live-cage-kvm.yml --branch main --limit 3`.
2. Build a scratch image (the live files refuse `rip-cage:latest`): `RC_IMAGE=rip-cage-release:live ./rc build --file cage/Dockerfile`. `test-beads-exec-cover-live.sh` also needs `bd`, which that image does not carry, so build a second one on top of it with the beads recipe:

```bash
mkdir /tmp/rip-cage-release-beads   # fails if left over: look, then remove it
cp -r examples/beads/. /tmp/rip-cage-release-beads/
{ echo "FROM rip-cage-release:live"; cat examples/beads/Dockerfile.snippet; } > /tmp/rip-cage-release-beads/Dockerfile
RC_IMAGE=rip-cage-release:beads ./rc build --file /tmp/rip-cage-release-beads/Dockerfile
```

3. Give each file what its banner asks for: your real `secrets/CCTOK`, `RC_HEADLESS_CAGE` / `RC_TEST_CONTAINER` naming an authed cage (with the claude recipe composed for the `test-cc-*` probes), `RC_TEST_IMAGE` at an image carrying `examples/herdr`, host `bd` on PATH. Read the banner, not this list.
4. Run them into a ledger under `docs/release-ledgers/`:

```bash
LOCAL_LIVE="$(grep -oE '^#[[:space:]]+test-[A-Za-z0-9._-]+\.sh[[:space:]]' .github/workflows/live-cage-kvm.yml | awk '{print $2}' | paste -sd,)"
mkdir -p docs/release-ledgers
RC_IMAGE=rip-cage-release:live RC_BEADS_IMAGE=rip-cage-release:beads bash tests/run-host.sh --only "$LOCAL_LIVE" \
  --ledger "docs/release-ledgers/v$(cat VERSION)-local-live.txt"
```

5. **Run the login legs of two live suites by hand.** `.github/workflows/live-suites-weekly.yml` runs everything in them that needs no login, plus the docker-in-cage suite, every Tuesday; confirm its last run on `main` is green (`gh run list --workflow live-suites-weekly.yml --branch main --limit 3`). What is left needs your logins:

```bash
RC_IMAGE=rip-cage-release:live bash tests/spike-uuh9-port443.sh                        # one real claude -p turn, on secrets/CCTOK
RC_IMAGE=rip-cage-release:live bash tests/test-msb-ssh-retirement-effect-probes.sh     # pushes to, and opens a PR on, a throwaway private repo of your gh account
```

   Done when each ends with `all N probes passed` / `all N tests passed`; a `SKIP:` line means a login is missing, not a pass. Name both results in the ledger commit's message.
6. Commit the ledger as the last commit before the tag: `git add docs/release-ledgers/ && git commit -m "release: v$(cat VERSION) local live-cage ledger"`. Its `#RUN commit=` header names the tested commit, which is the ledger commit's parent. Step 4 tags the ledger commit.

Done when every row is PASS, or each SKIP/FAIL row is named in the ledger commit's message with its reason (for example `test-pi-no-extensions.sh` always self-skips under the shipped OPEN pi default), and `git rev-parse HEAD~1` equals the header's `commit=`.

### 3. Confirm the dogfood gate is open

[ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D7 puts publication behind three things in order: the subtracted codebase, the refactor pass (`rip-cage-sygz`), and **several days of the maintainer's own real use on the thinned product**. That third one is a human-owned bead with a human-owned done-condition.

```bash
bd show rip-cage-ely4.17
```

**Do not tag until that bead is closed** and its close carries the maintainer's own "ship it". No suite can stand in for it: the suite proves the floor, not the ergonomics, and "it's annoying" is the signal this project explicitly listens for. A tag on an undogfooded subtraction is the most expensive place to discover the subtraction went too far.

### 4. Tag and push

```bash
git tag "v$(cat VERSION)"
git push origin "v$(cat VERSION)"
```

A pushed tag is final: GitHub refuses to move or delete it. This triggers `release.yml`, which:
- verifies the tag matches `VERSION`,
- runs the release guard (`.github/scripts/release-guard.sh`), before the build and again before tagging: the commit must be on `main`, and neither `:$VERSION` nor `:$VERSION-floor` may exist yet,
- builds **native per-arch** images (amd64 on `ubuntu-latest`, arm64 on `ubuntu-24.04-arm`), two per arch: the default image and the floor image,
- runs the floor probe on each pushed digest, so a FAIL stops every tag,
- merges them into two multi-arch manifests and pushes the four tags below. `:latest` and `:floor` move only when this version is the highest `vX.Y.Z` tag.

Two images, one ghcr package ([ADR-008](../decisions/ADR-008-open-source-publication.md) D6):

| Image | What it is | Tags |
|---|---|---|
| **default** | `cage/Dockerfile`'s last stage, built the way `rc build` builds it (ADR-031 D5(c)): the floor plus the claude and pi recipe lines. `rc up` pulls this one. | `ghcr.io/jsnyde0/rip-cage:$VERSION`, `:latest` |
| **floor** | the `floor` stage (`docker build --target floor`): the containment floor and generic mechanics, no agent. For a Dockerfile that composes its own agent set. | `ghcr.io/jsnyde0/rip-cage:$VERSION-floor`, `:floor` |

Other tools are `FROM ghcr.io/jsnyde0/rip-cage:latest` (or `:floor`) recipes the operator composes, never baked in here.

> **First floor publish waits for `rip-cage-n7kw.11.6`.** Until it lands, the floor stage's boot descriptor still names claude and pi, so a published `:floor` would not be the agent-free floor its users expect. Do not tag a release that would publish `:floor` before `bd show rip-cage-n7kw.11.6` reads CLOSED. Publishing at all waits for the human's word.

**Watch the run.** If CI fails, see [Troubleshooting](#troubleshooting-if-ci-fails) below before doing anything else.

### 5. First-time-only — flip GHCR visibility to Public

GHCR packages default to **private** on first push of a *new* package. Until flipped, unauthenticated `docker pull` from end users fails silently and falls back to a 5–10 min local build — defeating ADR-008 D6's first-run-fast promise.

Set visibility to **Public**:

> https://github.com/users/jsnyde0/packages/container/rip-cage/settings

(Only needed once for the lifetime of the package, not per release. The floor tags live on the same package, so they need no flip of their own.)

### 6. Pin the Homebrew formula sha

```bash
./packaging/scripts/update-formula-sha.sh
```

This waits for the source tarball to be downloadable, **verifies it against the local tag** (the gunzipped tarball must equal `git archive --format=tar --prefix=rip-cage-<ver>/ v<ver>`, and `v<ver>` must point at the reviewed commit: `RC_RELEASE_COMMIT=<sha>`, default `origin/main`; otherwise it refuses and pins nothing, *rip-cage-jnxo.4*), then patches **both** the versioned tarball `url` tag **and** the `sha256` in the tap clone, `../homebrew-rip-cage/Formula/rip-cage.rb` (`RC_TAP_DIR` names a clone elsewhere). The tap is the formula's only home; the script refuses without a clone, and never commits or pushes. Bring the clone up to date first: `git -C ../homebrew-rip-cage pull --ff-only`.

> **The `url` and `sha256` MUST move together** *(v0.9.0 lesson C / `rip-cage-homebrew-formula-url-sha-coupling`)*: a stale `url` against a fresh `sha256` ships a formula whose tarball fails checksum and breaks `brew install` for **every** user on that release. This shipped broken on v0.5.0/v0.5.1 before the script was fixed to `sed` the `url` from `VERSION` alongside the `sha256`.

### 7. Verify the formula end-to-end (do NOT skip — eyeballing the diff is insufficient)

The actual breakage point is `brew`'s own download+checksum, not the formula text. Verify against the *pushed* formula:

```bash
# (a) the pin was already checked against the LOCAL TAG in step 6: update-formula-sha.sh
#     refuses unless the gunzipped GitHub tarball equals `git archive` of v$(cat VERSION) and the
#     tag is at the reviewed commit (RC_RELEASE_COMMIT, default origin/main). This re-check is the
#     pushed formula against the live tarball (the bytes brew will fetch):
curl -sL "https://github.com/jsnyde0/rip-cage/archive/refs/tags/v$(cat VERSION).tar.gz" | shasum -a 256
#     ^ must equal the sha256 in ../homebrew-rip-cage/Formula/rip-cage.rb

# (b) fast-forward the LOCAL tap clone so brew verifies the pushed formula, not a stale local copy
git -C "$(brew --repository)/Library/Taps/jsnyde0/homebrew-rip-cage" pull --ff-only

# (c) exercise brew's real download + checksum path. Homebrew refuses a formula from an
#     untrusted third-party tap ("Refusing to load formula ... from untrusted tap"), so a box
#     that has not trusted it yet runs the trust line first (once per machine):
brew trust --formula jsnyde0/rip-cage/rip-cage
brew fetch jsnyde0/rip-cage/rip-cage   # exit 0 == tarball downloads and checksum matches
```

> `update-formula-sha.sh` patches the tap clone but does **not** run `brew fetch` — that stays a manual gate (step 7c).
>
> **Step 7c runs AFTER step 8's push, not before it.** `brew fetch` resolves the formula through the local tap clone, which step 7b fast-forwards from the *remote* tap — so the formula has to be pushed first or 7b just re-pulls the old copy. Steps 7a (the sha cross-check, which is the substantive url/sha coupling gate) and 7b/7c straddle the push: do 7a here, push, then 7b/7c.

### 8. Commit and push the formula pin

```bash
git -C ../homebrew-rip-cage commit -m "rip-cage $(cat VERSION)" -- Formula/rip-cage.rb
git -C ../homebrew-rip-cage push
```

This push publishes to every user. Nothing changes in this repo.

### 9. Multi-arch smoke check

```bash
docker manifest inspect "ghcr.io/jsnyde0/rip-cage:$(cat VERSION)"
docker manifest inspect "ghcr.io/jsnyde0/rip-cage:$(cat VERSION)-floor"
#   ^ each must list BOTH linux/amd64 and linux/arm64

# :latest and :floor must be this version (no output from diff):
diff <(docker manifest inspect ghcr.io/jsnyde0/rip-cage:latest) <(docker manifest inspect "ghcr.io/jsnyde0/rip-cage:$(cat VERSION)")
diff <(docker manifest inspect ghcr.io/jsnyde0/rip-cage:floor) <(docker manifest inspect "ghcr.io/jsnyde0/rip-cage:$(cat VERSION)-floor")
#   A difference is right only when this version is not the highest (a patch to an older line), or a pre-release.
#   The release run's warning names the higher tag. If that tag was a typo, it holds both back on
#   every later release too: move them by hand, once per release, until a real version passes it.
#   These two write to the registry, so log in first (docker login ghcr.io) with a token that
#   has the write:packages scope:
#   docker buildx imagetools create -t ghcr.io/jsnyde0/rip-cage:latest "ghcr.io/jsnyde0/rip-cage:$(cat VERSION)"
#   docker buildx imagetools create -t ghcr.io/jsnyde0/rip-cage:floor "ghcr.io/jsnyde0/rip-cage:$(cat VERSION)-floor"

# On a clean macOS box (ideally a different arch than you built on), the README's install
# lines, trust step included (a clean box has not trusted the tap):
brew tap jsnyde0/rip-cage
brew trust --formula jsnyde0/rip-cage/rip-cage
brew install jsnyde0/rip-cage/rip-cage
```

### 10. Cut the GitHub release

```bash
gh release create "v$(cat VERSION)" --notes-from-tag
#   ^ or paste the CHANGELOG section for this version
```

## Troubleshooting (if CI fails)

### CI tooling must be arch-matched *(v0.9.0 lesson B)*

The v0.9.0 tag's first CI run **failed and published nothing**: the native arm64 build downloaded the **amd64** `yq` binary → `Exec format error` (exit 126) → the manifest-merge job skipped → no image. v0.9.0 was the first release to exercise the native arm64 runner. That particular `yq` step is gone — the build leg it served retired with the tool manifest — but the lesson is the invariant, not the step: **any CI tool fetched by architecture must select per `matrix.arch`** (see `ci-new-tool-dependency-needs-arch-matrix-coverage`). Surfaced here because it only bites on a real tag.

### A failed release: cut a new patch version

Never reuse the tag, even when the run published nothing. GitHub refuses to delete or move a `v*` tag (ruleset 24729982), and the release guard refuses a version whose image already exists. Land the fix on `main`, bump `VERSION` to the next patch, and start again at step 1.

A job that failed on a passing cause (a runner or network fault) can be re-run from the Actions page, as long as the merge job has not pushed `:$VERSION`. Once it has, the guard refuses the re-run: cut the patch version.

Never re-run a release run of v0.16.0 or earlier: it uses the workflow from before the guard, and would overwrite that version's images and move `:latest` back.

> Same-class trap on the lint gate: the v0.4.x line burned **three tags** when CI's apt-installed shellcheck 0.9.0 emitted info findings local 0.11.0 did not — fixed by the pinned-image local==CI invariant (ADR-008 D4). The pre-tag full-suite gate (step 2) is what keeps these from surfacing post-tag.

## Worked example — v0.9.0

The first cut after the `wlwc` + `ta1o` epics, which surfaced all three gates above:

- `f494a31` — removed a stale floor-protection control that the per-bead close scope missed (would have been caught by step 2's full suite).
- `224c150` — pinned `yq` per `matrix.arch` (the arm64 CI failure).
- `09f1394` — pinned the v0.9.0 formula sha.

## Disk hygiene — post-heavy-test/release prune habit

After a release or a heavy testing session, disk can grow significantly from accumulated Docker build caches, old release images, and test-harness artifacts. Docker remains the build-time OCI image tool under msb ([ADR-029](../decisions/ADR-029-msb-migration.md)), so steps 1-2 below still apply — but cages themselves are msb sandboxes, not Docker containers, so any leaked-cage cleanup must use `msb`/`rc` verbs, not `docker ps`/`docker volume` (those silently return zero rows against msb cages and no-op). Run these in order (each prunes a distinct layer):

```bash
# 1. Prune dangling and unused images (old release images, intermediate build layers).
docker image prune -f

# 2. Prune the Docker BuildKit build cache (the dominant source of churn after
#    repeated rc build / manifest e2e runs).
docker builder prune -f

# 3. Prune scratch-cage sandboxes that the test harness leaked (only those whose
#    rc.source.path label is under the temp root — the safe discriminator).
#    run-host.sh's `_sweep_scratch_cages()` (tests/run-host.sh) does this
#    automatically at run start/end, but after a daemon crash or a Ctrl-C
#    before the next run, this one-liner cleans them directly. Enumerates via
#    `msb list`/`msb inspect` (NOT `docker ps`/`docker inspect` — msb cages
#    aren't Docker containers, so the docker verbs would return zero rows and
#    silently miss every leaked cage).
for c in $(msb list --format json 2>/dev/null | jq -r '.[].name'); do
  sp=$(msb inspect "$c" --format json 2>/dev/null | jq -r '.config.labels["rc.source.path"] // empty')
  case "$sp" in
    /private/var/folders/*|/var/folders/*|/tmp/*|/private/tmp/*) ./rc destroy "$c" || true ;;
  esac
done
```

> **What about the volume-prune step?** `rc destroy` removes a cage's `rc-state-<name>`/`rc-history-<name>` named volumes together with the cage itself, so step 3 above leaves no orphaned-scratch-volume tail to sweep separately — unlike the old Docker path, there is no `docker volume prune -f` step here. msb also has no blanket volume-prune verb (only `msb volume list` / `msb volume remove`), which is a feature, not a gap: volumes carry no `rc.source.path` label, so a blanket sweep can't be temp-root-scoped and would risk silently removing a real cage's intentionally-kept volume (rip-cage-aqww D2/D3). The label-scoped, non-blanket sweep in step 3 is the safe path end to end — no separate manual volume step is needed.

## canonical_refs

- ADR-008 D4 (local==CI invariant; pinned-tool lint gate; a pushed release tag is never reused), D6 (GHCR multi-arch publish of the default and floor images + visibility flip), D7 (Homebrew primary), D8 (the tap is the formula's only home + url/sha coupling + brew-fetch gate)
- ADR-013 D5 (CI tiers — full host-only suite; credential-free live-cage tier in CI; the rest a recorded local run, step 2b), D6 (host-only determinism, run-all driver)
- ADR-001 (fail-loud — a skipped/missing publish must fail loud before shipping)
- ADR-029 (msb migration — D2/D4 msb boundary + build-time-only Docker; the reason `docker ps`/`docker volume` no-op against cages and `msb list`/`msb inspect`/`rc destroy` are the correct verbs here)
- bd memories: `epic-close-reverify-delta-and-carry-forward-sweep`, `ci-new-tool-dependency-needs-arch-matrix-coverage`, `rip-cage-homebrew-formula-url-sha-coupling`, `ci-shellcheck-version-divergence`

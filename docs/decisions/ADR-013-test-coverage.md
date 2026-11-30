# ADR-013: Test Coverage Tiers — In-Container vs E2E vs Host-Script

**Status:** Accepted (revised 2026-11-30 — D5: the credential-free live-cage tier runs in CI on hosted KVM; the credentialed live tier is a release-ceremony step)
**Date:** 2026-04-20
**Design:** [2026-04-20-test-coverage-design.md](../2026-04-20-test-coverage-design.md)
**Related:** [ADR-004](ADR-004-phase1-hardening.md) (rc test origin), [ADR-012](ADR-012-egress-firewall.md) (egress suite), [ADR-001](ADR-001-fail-loud-pattern.md) (fail-loud; D6 image-absence rule), [ADR-008](ADR-008-open-source-publication.md) (D4 local==CI; D5/D6 build on it)

## Context

Rip-cage has three *implicit* testing tiers today, only one of which is reliable:

1. **In-container suite** (`rc test`): 3 scripts, 59 checks, ~20s. Exercises the live container from the inside. Wired, fast, trusted.
2. **Host-side scripts** (12 files, ~2,900 lines): intended to test the `rc` CLI itself. 10 of 12 silently broken by a `tests/` directory move that left `SCRIPT_DIR="${SCRIPT_DIR}/rc"` pointing at non-existent paths. Not wired into any automation.
3. **Manual e2e**: destroy/rebuild/up/down exercises done by humans. This tier caught all four bugs fixed on 2026-04-20 (python3-venv missing, CA env propagation, resume TTY, proxy listener probe).

Tier 2's rot is invisible because nothing runs it. Tier 3 is the only real guard for lifecycle regressions, and it doesn't run automatically.

## Decisions

### D1: Keep `rc test` as the fast in-container tier; add `rc test --e2e` as the slow lifecycle tier

**Firmness: FIRM**

`rc test` (no flags) continues to run only the in-container suites (safety, skills, egress). Fast (~20s), per-session, cheap enough that contributors run it routinely.

`rc test --e2e` (new) runs `tests/test-e2e-lifecycle.sh` on the host, exercising the full CLI lifecycle against a disposable scratch workspace. Slow (90s–8min depending on image cache), run before commits that touch `rc`, `init-rip-cage.sh`, or the Dockerfile.

**Rationale:** separating tiers by speed preserves the ~20s loop that contributors actually use, while giving real coverage for the lifecycle bugs the in-container suite structurally cannot see (it runs *after* the container is already up).

### D2: Host-side tests live behind `rc test --host` and have one entrypoint

**Firmness: FIRM**

Consolidate the 12 host-side scripts behind `tests/run-host.sh` and expose it as `rc test --host`. Fix the directory-layout drift in one sweep. Any script that can't be resurrected gets deleted or documented as superseded — no silent rot.

**Rationale:** unwired tests are worse than no tests. They burn contributor time on stale failures and give false confidence that surface is covered. Either something is exercised by automation or it isn't in the suite.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| Fix drift, keep unwired | Minimal churn | Won't stay fixed — will rot again |
| Delete all broken tests | Simple | Loses real coverage (worktree, sudoers pinning, DCG6.2) |
| bats-core framework | TAP output, isolation, setup/teardown, timing, skip flags | Adds a tooling dependency; rip-cage otherwise leans on plain bash |
| **Fix + wire via `run-host.sh`** | Preserves coverage, guards against future rot, zero new deps | One-time cleanup cost; revisit bats if TAP/JSON integration becomes painful |

### D3: E2E test owns explicit regression guards for the three 2026-04-20 product fixes

**Firmness: FIRM**

Three product fixes from 2026-04-20 get explicit assertions in `test-e2e-lifecycle.sh`:

1. **python3-venv present**: `docker exec <name> dpkg -s python3-venv` + `docker exec <name> python3 -m venv /tmp/venv-probe` succeed. A plain `rc build` is not a guard here — Docker will reuse a cached apt layer even if the Dockerfile line is deleted, so the regression ships silently on warm cache.
2. **CA env absence** (updated per `rip-cage-ta1o.1`): the pure SNI router terminates no TLS and installs no rip-cage CA, so `docker exec <name> env | grep NODE_EXTRA_CA_CERTS` returns NOTHING when egress=on, and no `rip-cage-proxy.crt` exists in the trust store. (Pre-`rip-cage-ta1o.1` this asserted the opposite — that the var was *present* — under the TLS-MITM design; the assertion inverted when the CA was removed.)
3. **Resume TTY guard**: `rc up <path> </dev/null` against an already-running container returns exit 0 and does not launch `tmux attach` (verified via process tree or state sentinel, NOT by grepping stderr for a docker-CLI error string — that wording drifts across docker versions).

The fourth 2026-04-20 change — `test-egress-firewall.sh` check [2] switching from curl-probe to `/proc/net/tcp` LISTEN parse — is a **test-correctness fix, not a product regression guard**. It is exercised whenever the e2e test runs `rc test`, which in turn runs the in-container egress suite. No separate assertion is added or claimed here. D3 covers three product fixes; the test-correctness fix is self-covering.

**Rationale:** bugs without a failing test aren't fixed, they're forgotten. An explicit regression guard per product fix is cheap and makes the history self-documenting. Honest count matters — D3 previously claimed four explicit guards when fix #1 was implicit-only and fix #4 was a test fix.

### D4: Egress perimeter tests expand to assert the settled non-HTTP policy

**Firmness: FIRM** (promoted 2026-04-23; ADR-012 D8 settled the non-HTTP scope question as "stays allowed, accepted risk". P3 is unblocked.)

Current egress suite validates the L7 denylist but not the L3/L4 perimeter. P3 adds:

- **IPv6 perimeter (active probe)**: `curl -6 --max-time 5 https://ipv6.google.com` from inside the container must fail. A capability check like "ip6tables rules exist OR IPv6 unavailable" is a tautology today (container has only `::1`, `init-firewall.sh` has no `ip6tables` references) and gives no active guard.
- **WebSocket denylist** enforcement against a known-denied host.
- **DNS-over-TLS / DoH** positive denial (rule already exists).
- **Non-HTTP policy assertion**: positive iptables-rule check that no REDIRECT/DROP rule targets ports other than 80/443. This is the codified form of ADR-012 D8 — "non-HTTP stays allowed" as a test, not prose. Asserted at the iptables-rule level rather than via network probes (probes are flaky across developer environments because hosted Docker may block port 22 at the edge, which would produce a test failure that is not a product regression).

### D5: CI runs lint, build, the host-only tier and the credential-free live-cage tier; the credentialed live tier is a release-ceremony step

**Firmness: FIRM** (implemented + promoted 2026-05-29; evolved in place 2026-11-30 on the human's ruling of option C on rip-cage-1as6.6, carried by rip-cage-1gfe: the live-cage tier moved from "out of CI" to "in CI wherever it needs no credential")

`.github/workflows/ci.yml` runs three jobs on every push / PR to `main`:

1. **Lint** — `make lint` (pinned `koalaman/shellcheck:v0.11.0`; ADR-008 D4 local==CI by construction).
2. **Build** — `docker build` of the image, plus the baked floor probe on it.
3. **Test (host-only)** — `bash tests/run-host.sh --host-only` on `ubuntu-latest`.

`.github/workflows/live-cage-kvm.yml` runs the **credential-free live-cage tier** on every push / PR to `main` that touches `cage/`, `cli/`, `rc`, `share/` or `tests/`. On hosted `ubuntu-latest` x86_64 with `/dev/kvm` opened, it runs `rc build` to a scratch tag, then `bash tests/run-host.sh --only <subset>` with `RC_IMAGE` at that tag. The subset is the NEEDS_CONTAINER files that can PASS with no real login. The workflow's `--only` list is the subset's one home; each NEEDS_CONTAINER file left out is named there with its reason. A subset file that self-skips fails the job (`RC_TEST_EXPECT_NO_SKIP`). The run's ledger is uploaded as an artifact.

The **credentialed** remainder — the NEEDS_CONTAINER files that need a real Claude login or provider key — runs locally as a **release-ceremony step**, and its ledger is committed with the tagged commit (`docs/reference/release-ceremony.md`).

**Rationale:** the original D5 kept the live tier out of CI because `ubuntu-latest` "cannot provide a live container deterministically" (Docker-era: docker-in-docker or a self-hosted runner, backlog rip-cage-rat). Under msb that premise no longer holds. libkrun boots microVMs on hosted x86_64 runners once `/dev/kvm` is opened, and `linux-kvm-port-tight-proof.yml` has booted real cages there on every triggering push. Meanwhile the files that prove containment on a real microVM were the ones nothing ran: rip-cage-1as6.6 found 31 NEEDS_CONTAINER files at SKIP on every CI run, with no ledger anywhere. A per-push job turns the strongest proofs into a signal at no host cost. Credentials stay off CI: a stored login in GitHub secrets is one more place the credential lives, and a fork PR must be able to run the job safely. So the credentialed files get the other mechanism — a recorded local run, gated at release.

**Counter-argument to the original rationale:** "no deterministic live container on `ubuntu-latest`" assumed Docker as the runtime. msb needs no daemon-in-a-container and no self-hosted machine; the KVM udev prelude is copied from libkrun's own hosted CI. The non-determinism left is the network (the msb installer, base-image layers), which the build job already pays for.

**Alternatives considered:**

| Approach | Rejected because |
|---|---|
| Keep the live tier out of CI; record a full local run at release only (option B alone) | `direct:` rip-cage-1as6.6 — nothing ran the tier between releases and no ledger existed; a per-release run alone leaves months between a regression and its signal |
| CI job only; credentialed files never run (option A alone) | `reasoned:` the files that need a real login are the only end-to-end proof that the msb `--secret` login path works; dropping them leaves it unproven |
| Store a Claude token in GitHub secrets and run every live file in CI | `reasoned:` widens where the login lives and bars fork PRs; ADR-029 D5's non-possession posture argues for fewer credential copies, not more |
| Self-hosted runner or docker-in-docker (the old rip-cage-rat path) | `direct:` `.github/workflows/linux-kvm-port-tight-proof.yml` already boots msb cages on a hosted runner; a self-hosted runner adds a machine to maintain for no capability gain |
| Add an arm64 leg | `external:` GitHub-hosted ARM runners have no nested KVM (libkrun's own aarch64 leg is self-hosted); x86_64 only, arm64 stays a documented caveat |

**What would invalidate this:** hosted x86_64 runners stop exposing `/dev/kvm` (the job's KVM check goes red), or msb stops booting there — then the credential-free tier falls back to the release-ceremony run beside the credentialed one. A file gaining or losing a real-login need moves it across the `--only` list; that changes the list, not this decision.

### D6: The `--host-only` CI tier must be deterministic and self-contained

**Firmness: FLEXIBLE** (added 2026-05-29; warrant: three latent violations surfaced the moment D5's CI went live — rip-cage-ozt)

The `bash tests/run-host.sh --host-only` job is the "no container" tier. On a fresh CI runner it MUST be deterministic:

- **No live container creation, no Docker Hub pull, no real `docker build`.** A host-only test that needs to exercise a build/run code path uses a fake-`docker` PATH shim (returns instantly) rather than provisioning anything. A test with a few genuinely container-needing blocks gates those blocks behind `RC_HOST_ONLY` (exported by `--host-only`) and prints a visible `SKIP (host-only): …`; file-level container tests use the NEEDS_CONTAINER denylist (D2). Live `docker run <public-image>` (e.g. `alpine`) is forbidden in this tier — Docker Hub anonymous rate limits make it flaky (it passes one run and fails the next).
- **Image-absence-safe.** CI starts with no `rip-cage:latest`. `rc` paths reachable host-only must not provision the image before they actually need it (ADR-001 fail-loud; the `cmd_up` reorder determines container state *before* pull/build, so an unsupported-state container fails fast with no 500MB pull or ~7-min build, and no `{"status":"pulling"}` stderr preamble corrupting `--output json`).
- **Run-all-accumulate driver contract.** `run-host.sh` runs every test (`if ! bash "$test_file"`), accumulates failures, reports them all, and exits non-zero if any failed. It MUST NOT abort at the first failing test (`set -e` propagation at the driver loop) — abort-at-first hides the failure tail and forces one-failure-per-CI-cycle debugging (the rip-cage-ozt thrashing root cause).

Live-container assertions are not lost: the credential-free ones run in CI in their own job (`live-cage-kvm.yml`, D5), and the full `run-host.sh` (no flag) runs the rest locally with a cage present.

**Rationale:** the maintainer's environment — macOS + BSD coreutils + `rip-cage:latest` always present + warm Docker cache — masks these failures by construction; a fresh Linux CI runner (GNU coreutils + no image + cold cache + Docker Hub rate limits) does not. Determinism in the host-only tier is what makes CI a trustworthy gate rather than a flaky one. The cross-platform divergence checklist lives in `.claude/verification.md` ("Local-vs-CI divergence checklist").

**Alternatives considered:**

| Approach | Rejected because |
|---|---|
| Run live-container integration in the host-only CI job | `reasoned:` contradicts the "no container" tier definition; `direct:` `docker run alpine` flaked in rip-cage-ozt CI run 26628167292 (Docker Hub anon rate limit) |
| Authenticate / pre-pull from Docker Hub so live runs are reliable in CI | `reasoned:` adds CI secrets + maintenance, duplicates the build job's work, and still puts container work in the wrong tier |
| Keep `set -e` abort-at-first-failure (simpler driver) | `direct:` caused ~5 red cycles in rip-cage-ozt — each surfaced only one failure, hiding the rest of the tail behind it |
| Move mixed host/container test files wholesale into NEEDS_CONTAINER | `reasoned:` drops their static grep/source-introspection checks from CI; sub-test `RC_HOST_ONLY` gating preserves those while skipping only the live blocks |

**What would invalidate this:** the first half of this clause fired on 2026-11-30 — live-container assertions now run in a dedicated CI job on hosted KVM (D5), and the "no live container" rule relaxes *for that job only*, never for the host-only tier. Still open:  an authenticated pull-through Docker Hub cache removes the rate-limit flakiness (weakens the no-live-`docker run` rationale, though the tier-name and image-absence arguments stand independently).

### D7: CI-excluded tiers carry an explicit audit trigger, not just human recall

**Firmness: FLEXIBLE** (added 2026-07-12; warrant: rip-cage-7atw — four independent stale-test lag-axes accumulated silently in the NEEDS_CONTAINER/Part-B tier over one epic gap)

Any test tier structurally excluded from CI (per D5/D6: the NEEDS_CONTAINER/container-E2E tier today; any successor under msb) MUST have a named trigger that forces it green — "someone will remember to run it" is not a trigger:

- **Event triggers (named, not implied):** before any migration that re-platforms the tier's subject (the rip-cage-7atw pre-msb baseline is the canonical instance), and at the pre-tag full-host-suite release gate (release-ceremony doc).
- **Retirement-time coupling:** when a mechanism is retired/reversed and its regression coverage lives *only* in a CI-excluded tier, the retirement's own acceptance criteria must include either a run of that tier or the corpus grep-sweep over it (see bd memory `stale-test-survives-mechanism-retirement-grep-corpus`). This is the forcing function the grep-sweep discipline lacked — all four 7atw lag-axes (tmux un-bake, credential-posture flip, retired hardcoded model, rc→thin-shim) escaped precisely because no retirement carried it.
- **Staleness backstop:** if no event has forced the tier green within a long horizon (order months, judgment not threshold), running it becomes a schedulable work item (a bead), captured as a per-file ledger (the rip-cage-7atw.13 batch/ledger driver support makes this cheap to run in pieces and honest about what ran).

**Rationale:** a green CI is structurally silent about a tier it never runs. rip-cage-7atw found 99/113 recoverable but 14 red and *four distinct refactor-lag classes* on first forced run in months — zero real regressions, meaning every red was pure test rot that earlier triggers would have caught one-at-a-time cheaply. The cost asymmetry (one stale test fixed at retirement time vs a 15-child refresh epic later) is the whole argument.

**What would invalidate this:** the tier stops being CI-excluded — then D5's CI gate covers it and the audit triggers reduce to the release gate. Since 2026-11-30 this holds for the credential-free live files (D5's KVM job); the credentialed live files stay CI-excluded, so these triggers still bind them, and D5's release-ceremony run is their event trigger.

### D8: During an active platform migration, stale-test fixes on the dying platform defer to the target — fix once, re-homed, never twice

**Firmness: FLEXIBLE** (added 2026-07-13; warrant: the same judgment fired three independent times during the rip-cage-7atw pre-msb baseline with no written home — the 5 authed-cage reds re-homed to the msb suite (rip-cage-7atw.22), the deferred shell-integration probe, and the reload-IOC contract gap re-homed to the msb generator (rip-cage-7atw.20 ruling))

When a migration that re-platforms a test's subject is **active** (a FIRM cutover decision exists and the replacement is in flight — ADR-029 is the canonical instance), a stale or red test on the dying platform is NOT fixed in place. The requirement it encodes is **re-homed**: restated platform-neutrally and attached as a named work item (bead) on the target-platform suite, then fixed once there. Fixing on the dying path is double work whose first half is deleted at cutover.

Three conditions gate the deferral — absent any one, fix in place now:

1. **The cutover is decided, not speculative.** A FIRM ADR + a live cutover branch. "We might migrate someday" defers nothing (that's how rot accumulates; D7 exists because of it).
2. **The floor stays enforced in the interim.** The dying path must retain an independently verified control for whatever the stale test guarded (in the reload-IOC instance: the build/up gates stayed green, so the reload gap exposed no containment). If the stale test is the *only* thing standing between now and the cutover merge, the gap is a must-fix, not a deferral.
3. **The deferral is a named re-homed work item, not a skip.** A bead on the target suite naming the platform-neutral requirement, plus an honest ledger/annotation on the dying test (per D7's per-file ledger discipline). An undocumented "known red, migration will handle it" is indistinguishable from rot six weeks later.

**Rationale:** the cost asymmetry is the inverse of D7's. D7 argues stale tests are cheapest fixed early because rot compounds; D8 carves out the one regime where early fixing is *waste* — the fix's substrate is scheduled for deletion, and the durable deliverable is the requirement, not the assertion text. The two decisions compose: D7's retirement-time coupling forces the sweep that *finds* the stale tests; D8 routes what the sweep finds during a migration window to the target instead of the grave.

**What would invalidate this:** a migration window long enough that condition 2 erodes (interim floors decay while the cutover slips) — then the deferral list converts back to fix-in-place work items and the migration's own schedule becomes the bug.

## Trade-offs accepted

- **E2E runtime**: 90s–8min is slower than contributors want on every commit. Mitigated by making it opt-in (`--e2e` flag) and cache-friendly.
- **Duplicated coverage**: a few checks will appear in both the in-container suite and the e2e suite (e.g. "egress denylist works"). That's fine — the in-container suite asserts "it works *right now*"; the e2e suite asserts "it works *end-to-end from cold*".
- **Test maintenance**: more tests = more places to update when behaviour changes. Accepted as the cost of not shipping regressions.

## Implementation notes

Roll out in order:

1. Fix host-test path drift + add `rc test --host` wiring (P2 — mechanical, unblocks everything else). Includes the mandatory per-test audit step; do not wire a resurrected test until it passes or is explicitly quarantined.
2. Write `tests/test-e2e-lifecycle.sh` + `rc test --e2e` (P1 — biggest coverage gain). Supersedes `tests/test-integration.sh`; absorb its unique checks and delete it.
3. Expand egress suite (P3 — unblocked 2026-04-23; D4 is FIRM, ADR-012 D8 settled the policy).
4. CI integration — DONE (D5, 2026-05-29): lint + build + host-only test on `ubuntu-latest`, green on `main`. Host-only tier determinism codified in D6. Live-container CI — DONE (D5, 2026-11-30): the credential-free NEEDS_CONTAINER subset on hosted KVM; the credentialed rest is a recorded release-ceremony run.

## Consequences

**Positive:**
- Lifecycle regressions caught before shipping
- Unwired tests become wired or documented as dead
- The four 2026-04-20 bugs each get an explicit regression guard

**Negative:**
- Slower pre-PR cycle for contributors who opt into `--e2e`
- One-time churn to fix the 10 broken host tests

## canonical_refs

- [ADR-001](ADR-001-fail-loud-pattern.md) (fail-loud) — D6's image-absence-safe rule; `cmd_up` fails loud on unsupported container state *before* provisioning the image.
- [ADR-008](ADR-008-open-source-publication.md) D4 (local==CI by construction) — D5's pinned `make lint`; D6 extends the same local==CI principle from lint to the host-test tier.
- [ADR-012](ADR-012-egress-firewall.md) (egress firewall) — the egress suite runs inside the host-only tier.
- [ADR-023](ADR-023-secret-path-mount-denylist.md) (secret-path denylist / RC_CONFIG_GLOBAL) — `run-host.sh`'s driver-level config fixture the host-only tier depends on.
- bead rip-cage-ozt — the CI-green episode that surfaced D6's invariant (three latent violations: a real build to check a log line, a live `docker run alpine`, and `set -e` abort-at-first-failure).
- bead rip-cage-wn4 — established the single-driver + pinned-lint local==CI baseline D5/D6 build on.
- [ADR-029](ADR-029-msb-migration.md) D5 (credential non-possession) — why D5 keeps the credentialed live files off CI rather than storing a login in GitHub secrets.
- bead rip-cage-1as6.6 — the finding (live tier unrun, no ledger) and the human's option-C ruling D5's 2026-11-30 evolution carries; bead rip-cage-1gfe — the build.
- `.github/workflows/linux-kvm-port-tight-proof.yml` — the hosted-KVM msb boot D5's live-cage job is modelled on.

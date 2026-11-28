# Verify audit — rip-cage's feedback loops (2026-11-28)

Bead: `rip-cage-1as6`. Auditor: `worker:rip-cage-1as6`. Audited at `b7fdabc` (local `main`, 8 commits ahead of `origin/main` `d820088`).

**Scope.** Every loop that tells a builder "this works": `make lint`, `make test`, `tests/run-host.sh` (host-only and full), the golden master, `rc test` / `rc doctor`, the three GitHub workflows, the release ceremony, git hooks, and `.claude/verification.md` as the index over them.

**Method.** Read the drivers and workflows. Cross-checked the driver's list against the files on disk and every other runner. Pulled 40 CI runs with `gh`. Ran three read-only probes (pinned shellcheck over unlinted files; the floor probe under plain `docker run`; `ruff` over the Python files). Booted no cage and ran no suite: two suite runs from other seats were already live on the host for the whole audit.

**Reading the ranks.** Rank is by how likely the gap is to let a broken product ship unseen, times how cheap it is to close. "Design" means a human ruling is needed before anyone builds; those beads carry `needs-human`.

---

## Summary table

| # | Gap | Kind | Bead |
|---|---|---|---|
| 1 | CI on `main` was red for three months and nothing surfaced it | design | rip-cage-1as6.5 |
| 2 | The live-cage tier has no automation and no recorded last-green | design | rip-cage-1as6.6 |
| 3 | CI builds the image and never runs the floor probe on it | build | rip-cage-1as6.7 |
| 4 | Lint is not in the gate seats actually run, so CI lint goes red | build | rip-cage-1as6.8 |
| 5 | CI installs msb and yq unpinned; one 403 kills the whole test job | build | rip-cage-1as6.9 |
| 6 | 15 test files run nowhere, and no guard catches a new one | build | rip-cage-1as6.10 (7 files: dup of rip-cage-b8kd.14) |
| 7 | `rc test` runs image-baked suites with no staleness signal | build | rip-cage-1as6.11 |
| 8 | `rc doctor <cage>` exits 0 on a FAIL row | design | rip-cage-1as6.12 |
| 9 | `rc test` can read green when a suite checked nothing | build + dup | rip-cage-1as6.13 (SKIP status: dup of rip-cage-ig22) |
| 10 | Partial self-skips are invisible; the skip-regression flag has no caller | build | rip-cage-1as6.14 |
| 11 | The host gate takes ~30 min and records no per-file timing | build | rip-cage-1as6.15 |
| 12 | Two suite runs overlapped on this host during the audit; only convention prevents it | design | rip-cage-1as6.16 |
| 13 | Host-tier tests leak scratch directories: ~14,500 dirs, 368 MB | build | rip-cage-1as6.17 |
| 14 | Git hooks are dead on this host (`core.hooksPath` names a macOS path) | build | rip-cage-1as6.18 |
| 15 | 24 shell files and all Python sit outside every lint gate | build | rip-cage-1as6.19 |
| 16 | The release workflow publishes without checking tests or the image | build | rip-cage-1as6.20 |
| 17 | No per-file timeout in the driver: one hung test hangs the gate | build | rip-cage-1as6.21 |
| 18 | No mutation tool, while vacuous tests are the repo's recurring defect | build | rip-cage-1as6.22 |
| 19 | The host test of `rc test` misses the JSON arm and the sixth suite | build | rip-cage-1as6.23 |
| 20 | The KVM egress proof drives a test-only generator, not the shipped config | dup | rip-cage-eovq |
| 21 | `.claude/verification.md` had stale lines | fixed here | — |

Existing beads that already own a slice, not re-filed: `rip-cage-x2p1.19` (today's lint red), `rip-cage-b8kd.14` (seven of the dark live suites), `rip-cage-b8kd.17` / `.18` / `.19` (individual vacuous tests), `rip-cage-b8kd.26` (`RC_HOST_ONLY` read by almost nothing), `rip-cage-ig22` (SKIP status in `rc test`), `rip-cage-sd5r` (`rc test` red on template cages), `rip-cage-r16n` (Docker-stopped arm), `rip-cage-p0hd` (pre-test daemon timeouts), `rip-cage-mtlh` (per-test image-tag write guard), `rip-cage-eovq` (retire `msb_flags.sh`).

---

## Findings

### 1. CI on `main` was red for three months and nothing surfaced it — design

- **What.** 20 CI runs in a row failed, from 2026-07-31 (`30610078972`) to 2026-11-02 (`41465442597`). It is red again today (`46121368797`). Of the last 40 runs, 25 failed.
- **Why it stays unseen.** CI fires only on a push or PR to `main` (`.github/workflows/ci.yml:3-7`). Work lands locally and is pushed in batches: 40 runs in four months. Nothing reads the result. No seat's wake, close or beat checks it, and no branch rule blocks on it. The release ceremony does check it (`docs/reference/release-ceremony.md:37-43`), so the first reader is whoever cuts the next tag.
- **Cost.** A Linux-only break lands and is built on for weeks. The ceremony's own v0.11.0 lesson describes this.
- **Evidence.** `gh run list --workflow ci.yml --limit 40` (table in the ship-record).
- **Decision needed.** Who owns "CI is red" and when do they look. Options are in the bead.

### 2. The live-cage tier has no automation and no recorded last-green — design

- **What.** 31 files sit in `NEEDS_CONTAINER` (`tests/run-host.sh:161-210`). CI's last green run reported `PASS=99 FAIL=0 SKIP=31` (run `46037063094`). Those 31 are the ones that prove the cage holds on a real microVM: the floor probe refusing a broken image, a denied host returning zero bytes, a secret absent from the guest, read-only mounts, resume. `rc test`, `rc test --e2e` and `rc test --e2e-security` are in the same position.
- **No record.** The driver can write a ledger (`--ledger`), but nothing persists one. There is no answer to "at which commit did the live tier last pass".
- **The release gate does not require it.** Step 2 is `make lint` plus `--host-only` (`docs/reference/release-ceremony.md:31-32`). The fresh-cage checklist lives only in `.claude/verification.md` ("Manual pre-release safety-stack validation").
- **The stated blocker is out of date.** ADR-013 D5 (FIRM) keeps the live tier out of CI because a hosted runner "cannot provide" a live container. `.github/workflows/linux-kvm-port-tight-proof.yml` has booted real msb cages on hosted `ubuntu-latest` since October, and passed on the last five pushes that triggered it.
- **Decision needed.** Evolve ADR-013 D5, or keep it and add a recorded pre-release live run. A FIRM ADR, so the human rules.

### 3. CI builds the image and never runs the floor probe on it — build

- **What.** The CI build job runs `docker build -t rip-cage:ci-test -f cage/Dockerfile .` and stops (`.github/workflows/ci.yml:36`). The image is thrown away unexamined.
- **Probe.** `docker run --rm --entrypoint /usr/local/lib/rip-cage/floor-probe.sh rip-cage:latest` exits 0 with `=== Floor: 25 passed, 0 failed (of 25) ===`, in seconds, with no msb. So the fail-closed floor check runs under plain docker.
- **Why it matters.** The floor probe is the check on the one thing an image change can break (`.claude/verification.md` "floor-probe.sh"). Today a Dockerfile change that drops a guard file's mode or ends on `USER root` passes CI.
- **Fix.** One step after the build. The same step belongs in `release.yml` (finding 16).

### 4. Lint is not in the gate seats actually run — build

- **What.** CI lint failed on four of the last twelve pushes (`36859349535`, `41465442597`, `41620296772`, `46121368797`).
- **Cause.** The gate manifest tells a seat to use a bare `shellcheck` binary at 0.11.0 rather than `make lint` (`.claude/verification.md` "Refactoring fit profile", gate command). This host has no `shellcheck` binary (`command -v shellcheck` → nothing); docker is present, so `make lint` works. The driver's gate script today runs only `bash tests/run-host.sh --host-only` (`/tmp/rc-x2p1-logs/gate.sh`). So lint runs nowhere before CI.
- **Already known as an instance.** `rip-cage-x2p1.19` is today's red; mem `rip-cage-stamp-check-on-2026-11-03-three` recorded the same miss on 2026-11-03. Neither fixes the cause. (source: mem key=rip-cage-stamp-check-on-2026-11-03-three)
- **Fix.** Make `make lint` a leg of the gate command wherever docker exists.

### 5. CI installs msb and yq unpinned — build

- **What.** `curl -fsSL https://install.microsandbox.dev | sh` (`.github/workflows/ci.yml:79`) installs whatever msb is latest. Today it returned `curl: (22) ... 403` / `Could not determine latest release version`, and the whole host test job died before one test ran. `yq` comes from `releases/latest` (`ci.yml:70`). The KVM workflow has the same msb line (`linux-kvm-port-tight-proof.yml:74`).
- **Drift.** The host runs msb 0.7.8 and `rc` enforces a 0.7.4 floor; CI tests an unknown newer version. That breaks ADR-008 D4's "local equals CI by construction". (source: ADR-008 D4)
- **Dead step.** CI installs `zsh` for `test-completions.sh` (`ci.yml:63-68`). That file no longer exists.
- **Fix.** Pin both versions in one place, retry the download, drop zsh.

### 6. 15 test files run nowhere, and no guard catches a new one — build

- **What.** 172 `tests/test-*.sh` files exist; the driver lists 152. Of the 22 not listed, 7 are wired elsewhere on purpose (`make lint`, the image, the three manual-only driver probes). **15 are invoked by no runner at all.**
- **Seven are already filed** under `rip-cage-b8kd.14`: `test-msb-deny-visibility.sh`, `test-msb-engine-deletion-effect-probes.sh`, `test-msb-flags-effect-probes.sh`, `test-msb-lifecycle-create-resume.sh`, `test-msb-lifecycle-doctor.sh`, `test-msb-mount-denylist-live.sh`, `test-msb-mount-shape-resume-guard-live.sh`.
- **Eight are new.** Two are hermetic and could join the host tier today: `tests/test-claude-home-dir-seed.sh` and `tests/test-msb-flags-dind-volume.sh`. Six are live: `test-dind-compose-disk-kind-live.sh`, `test-msb-claude-home-resume.sh`, `test-msb-factory-socket-api-drive.sh`, `test-msb-runtime.sh`, `test-msb-ssh-retirement-effect-probes.sh`, `test-msb-test-live-probe.sh`.
- **No guard.** `tests/test-rc-decomposition-structure.sh` has cases (a) to (m); none checks that a test file is registered. Dark-test detection is a manual grep convention (`.claude/verification.md` Conventions, "Dark-test detection"). ADR-013 D2 (FIRM) calls unwired tests "worse than no tests". (source: ADR-013 D2; mem key=not-wired-into-the-host-test)
- **False credit.** The inventory cited five of these files as the committed live coverage for egress and mount refusal. Corrected in this audit (finding 21).

### 7. `rc test` runs image-baked suites with no staleness signal — build

- **What.** `rc test` executes `/usr/local/lib/rip-cage/<suite>` inside the cage (`cli/test.sh:41`). Those files are copied in at build time (`cage/Dockerfile:192-247`). Nothing compares the baked copy with the repo copy.
- **Failure it allows.** Edit `tests/test-safety-stack.sh`, run `rc test`, read green — from the old file. A cage created before the last `rc build` does the same.
- **Fix.** Print the baked suite's hash next to the repo copy's and WARN on a mismatch when `rc` runs from a checkout.

### 8. `rc doctor <cage>` exits 0 on a FAIL row — design

- **What.** `cmd_doctor`'s only non-zero exits are "name did not resolve" and "cage not found" (`cli/doctor.sh:642`, `:655`). A `FAIL — fresh exec cwd…` or workspace-resolution FAIL row still exits 0.
- **Why it matters.** The inventory and the `cage-ops` skill present `rc doctor` as the proof that a freshly composed cage is runnable. An agent that branches on the exit code reads a broken cage as healthy.
- **Related.** A failed exec in the beads probe reads as "no beads" (`cli/doctor.sh:728-740`).
- **Decision needed.** Changing an exit-code contract is a CLI design call.

### 9. `rc test` can read green when a suite checked nothing — build, part dup

- `tests/test-bd-roundtrip.sh:31-34` prints `SKIP`, `0 passed, 0 failed (of 0)` and exits 0 when the workspace has no `.beads`.
- `tests/test-skills.sh:119` prints a real PASS line reading "no skills to check (skipped)".
- `cli/test.sh:209` prints `PASS [0] beads-host-dolt — workspace mount not found (skipped)`.
- `cli/test.sh:207` swallows a crashed host preflight (`2>/dev/null) || true`); an empty line is dropped.
- In the JSON arm a suite that exits 0 with no PASS or FAIL lines yields `overall: pass` with nothing parsed from it (`cli/test.sh:284-287`).
- **Dup.** Whether `rc test` should carry a SKIP status is `rip-cage-ig22` (open, the human's call). The new bead covers only the two silent holes: the swallowed preflight and the zero-check suite.

### 10. Partial self-skips are invisible — build

- **What.** The driver calls a file SKIP only when it prints a SKIP line and no PASS line at all (`tests/run-host.sh:646`). A file that skips its key block and prints one PASS is a PASS.
- **Seen in CI's last green run.** `test-dcg-recipe-packs.sh` skips its behaviour arm (`SKIP (no dcg binary): B1-B3`); `test-guest-file-covers.sh` skips G6 (`needs unshare -rm`); the uid-0 case skips; `test-scratch-cage-cleanup.sh` skips whole (`no locally-cached 'alpine' image`). These skip on every CI run.
- **The remedy exists and is unused.** `--expect-no-skip` / `RC_TEST_EXPECT_NO_SKIP` (`tests/run-host.sh:14-16`) has no caller outside its own fixtures: not CI, not the ceremony, not the gate script.
- **Fix.** CI names the files that must run; the driver prints a count of in-file SKIP lines per PASS file.

### 11. The host gate takes ~30 min and records no timing — build

- **Measured.** CI's host test job: 29 min 22 s (run `46037063094`, 16:56:45 → 17:26:07). The dispatch brief says 25–30 min locally. The inventory said "~1-3min" (corrected, finding 21).
- **Blind.** The driver times each file but only writes it to a ledger when asked (`tests/run-host.sh:288-294`). CI and the gate script pass no `--ledger`. Nobody can name the ten slowest files, so nobody can cut them. The CI log shows no single stall above 97 s: the cost is spread.
- **Effect.** A refactor seat waits half an hour per gate. The only fast tier is `make test`: four files, ~40 s.
- **Fix.** Ledger on by default in CI (uploaded) and in the gate script; then a measured cut.

### 12. Two suite runs overlapped on this host during the audit — design

- **Observed 2026-11-28 ~09:10.** pid 253094 `bash tests/run-host.sh --host-only` in `~/.cache/rc-t/wt-gate-b50c65f` (the driver's gate) and pid 539613 `bash tests/run-host.sh` — the FULL suite, cage-booting — in the main checkout, started by another Claude session through `tests/run-one.sh tests/run-host.sh`. They overlapped for more than 25 minutes.
- **Known contaminant.** The inventory's "Shared-host concurrency" row says both results are suspect and ends "Residual: no host-level lock". `rip-cage-56gf` (closed) was one instance.
- **Second defect in the same command.** `tests/run-one.sh` is the single-file wrapper; handing it the driver nests the driver's sandbox inside the wrapper's.
- **Decision needed.** Whether a host-level lock is wanted, and whether host-only runs may overlap each other (parallel waves rely on that today). (source: mem key=rip-cage-parallel-waves-gate-runs-must)

### 13. Host-tier tests leak scratch directories — build

- **Measured.** `~/.cache/rc-t` holds about 14,500 leaked directories, 368 MB. Top sources: `rc-drift-log.*` 5,130 (`tests/test-image-drift-resume.sh`), `rc-muxdef-log.*` 3,676 (`tests/test-multiplexer-default-at-create.sh`), `rc-mux-log.*` 2,264 (`tests/test-multiplexer-fixed-at-create.sh`), `rc-test-cage.*` 978 (`tests/test-rc-commands.sh`), `rc-up-args-e2e-capture.*` 800 (`tests/test-up-run-args-e2e.sh`).
- **Why it matters.** This is why `/tmp` quota trips and seats are told to move `TMPDIR`. Nothing measures it, so it grows.
- **Fix.** The driver counts `TMPDIR` entries before and after each file and reports the delta; then a ratchet.

### 14. Git hooks are dead on this host — build

- **What.** `.git/config` sets `core.hooksPath` to `/Users/jonatanpi/code/personal/rip-cage/.git/hooks`. That path does not exist on this Linux host. `.git/hooks` here holds only an `archive` directory.
- **Effect.** No hook of any kind fires on commit or push: no syntax check, no lint, no beads hook.
- **Fix.** Repoint or unset the setting; decide what, if anything, a pre-push hook runs (finding 4 is the natural content).

### 15. 24 shell files and all Python sit outside every lint gate — build

- **Shell.** The Makefile lints a fixed list plus `tests/test-*.sh` (`Makefile:5-7`). Outside it: files shipped into the guest and run there (`cage/boot/rc-boot-merge`, `cage/boot/tool-launch-wrapper`, `share/rip-cage/guest-file-covers.sh`), the DCG guard (`examples/dcg/dcg-guard`), four test libraries (`tests/_fake-runtime-lib.sh`, `_cage-conf-lib.sh`, `_cage-lookup-lib.sh`, `_agent-readability.sh`), the whole golden-master harness, `tests/run-recipe-smokes.sh`, the CI spike, and `packaging/scripts/*`.
- **Probe.** Pinned shellcheck over all 24: 11 findings (5 warnings, 6 notes), none in a shipped file. Closing the gap costs about eleven small fixes.
- **Python.** `cli/lib/host-tool-gatekeeper.py` is the host-side boundary that validates every host-tool call. It, `cage/substrate/skill-server.py` and nine other `.py` files have no lint or type gate. `uvx ruff check --select F,E9` is clean today.
- **Fix.** Lint by glob with a short exclusion list; add a ruff leg.

### 16. The release workflow publishes without checking tests or the image — build

- **What.** `release.yml` runs lint → version check → build → push `:VERSION` and `:latest` (`.github/workflows/release.yml:24-191`). No job runs a test or looks inside the image.
- **What it relies on.** The ceremony's manual step 2 and its "confirm CI is green" note. Given finding 1, that note has been false for most of the last four months.
- **Fix.** Refuse to publish unless CI is green on the tagged commit, and run the floor probe on each built image (finding 3) before the merge job.

### 17. No per-file timeout in the driver — build

- **What.** `run_test` runs `bash "$test_file" | tee` with no time bound (`tests/run-host.sh:637-639`). One hung test hangs the gate until someone looks. `rip-cage-p0hd` covers only the two daemon calls before the first test.
- **Fix.** A generous per-file bound (default from the ledger's slowest file, times a margin) that records a FAIL with reason `timeout`.

### 18. No mutation tool — build

- **What.** The inventory names mutation testing as absent and scopes a small script (`.claude/verification.md` "Build-it options"). No bead owns it.
- **Why now.** Tests that cannot fail are this repo's recurring defect: `rip-cage-b8kd.17`, `.18`, `.19` are three open sweeps of them, found by hand. (source: mem key=assert-negative-test-vacuous-when-producing-path-unreached)
- **Fix.** The scoped script, aimed first at `cage/floor/floor-probe.sh` and the protected-paths matcher.

### 19. The host test of `rc test` misses the JSON arm and the sixth suite — build

- **What.** `tests/test-rc-test-suite-continuation.sh:3-5` says five suites; `cli/test.sh:217` runs six (`test-host-tool.sh` added). The stub answers the sixth with a constant exit 0, so a failing host-tool suite is never exercised. The test never passes `--output json`, so the JSON arm (`cli/test.sh:240-287`) has no host-tier cover. The driver's own comment repeats "five" (`tests/run-host.sh:847`).
- **Fix.** Add a failing-sixth-suite case and one JSON case. The file is a gate file; the bead says so.

### 20. The KVM egress proof drives a test-only generator — dup of rip-cage-eovq

- **What.** The one CI job that boots a cage builds its egress rules with `_msb_flags_generate` (`tests/spike-uuh9-port443.sh:217`). That library has been test-only since `rip-cage-wla6`; the shipped path is the `network:` block in `share/rip-cage/cage.yaml.template` through msb's `--conf`. The workflow's path filter (`linux-kvm-port-tight-proof.yml:33-45`) watches `cli/lib/msb_flags.sh` and not the template or `cli/up.sh`.
- **Owner.** `rip-cage-eovq` already moves CI onto native `--conf` files. One thing to carry onto it: add the template and `cli/up.sh` to the path filter.

### 21. `.claude/verification.md` stale lines — fixed in this audit

Prose only. Each change is a measured fact replacing a line that no longer held:

- Host-only speed "~1-3min" → about 30 minutes, with the CI measurement.
- `--host-only` skip list "four pi files" → the 31-entry `NEEDS_CONTAINER` list, by reference.
- `rc test` suite list → the six suites `cli/test.sh` runs.
- Test file count 141 → 172, driver-registered 152.
- Egress probe row: `rc exec` (a deleted verb) → `msb exec`; `network.allowed_hosts` → `network.allow`.
- Golden-master caveat: `rip-cage-jmhn` is closed; the re-record note named a manifest file that no longer exists.
- Two live-coverage rows now say which cited files run in no harness (`rip-cage-b8kd.14`, finding 6).
- Fit-profile row for the harness no longer claims a dark test is caught.
- `test-agent-mail-concurrent.sh` (deleted) removed from the pi gotcha.
- Gate manifest: a dated note that this host has no `shellcheck` binary and `make lint` works. The gate command itself is unchanged; changing it is finding 4.

---

## What is in good shape

- **The driver's core contract holds.** Run-all-accumulate, the exit status through `tee` under `pipefail`, the image-identity gate that fails a run that moved `rip-cage:latest`, and the registry-based scratch-cage sweep all read correctly. (source: ADR-013 D6)
- **Driver list and disk agree in the other direction.** No `run_test` line names a missing file; every `NEEDS_CONTAINER` entry exists and is run.
- **Local equals CI for the two main gates.** Both workflows call `make lint`; CI calls the one driver. No parallel test list exists in YAML. (source: ADR-008 D4)
- **`rc test`'s exit-code plumbing is sound** in both arms once a suite reports a failure.
- **The golden master** has 22 cases and 22 snapshots, and is wired.

## Limits of this audit

- No suite was run. Two other seats' runs were live throughout, and a third would have tainted all three.
- The in-cage suites and the 15 unwired files were read by helper agents; I re-checked every line cited above against the source. Claims the helpers could not confirm are left out.
- Per-file timing is unmeasured (finding 11 is that gap).
- Individual vacuous tests were not re-swept: `rip-cage-b8kd.17`/`.18`/`.19` own that class.

# ADR-002: Rip Cage — Containerized Agentic Development Flywheel

**Status:** Accepted

> **Migration status (ADR-029, 2026-07-10):** This ADR is evolved by [ADR-029](ADR-029-msb-migration.md) — the container runtime is reversed (D1) and several decisions' mechanics re-bind to msb (see per-decision dispositions below); D9 (devcontainer) is separately dead regardless of migration (rip-cage-kt25). **The msb cutover has landed (S1-S14, branch `wave/s13-docs` off `msb-cutover`) — this ADR is PARTIALLY SUPERSEDED, not wholly retired.** D1 (container runtime choice) is reversed; several decisions' mechanics re-bind to msb per the dispositions below. But D4 (`.git/hooks` RO weld), D5 (DCG hook hardening — see its own note below), D11/D12 (sudoers scope, non-root posture) and the other floor items **survive as current, shipped behavior** — they are carried forward verbatim into the ADR-029 D2 lockstep floor list. See [ADR-029](ADR-029-msb-migration.md) for the migration decisions.

**Date:** 2026-03-25
**Design:** [Rip Cage Design](../2026-03-25-rip-cage-design.md)
**Related:** [ACFS](https://github.com/Dicklesworthstone/agentic_coding_flywheel_setup)

## Context

The AA (Approval Agent) project addresses the "approval monkey" problem by semantically evaluating commands. But there's a complementary approach: run agents inside containers where the blast radius is inherently limited. The container is the flywheel housing — it holds safety tools together and lets you be bolder with the tool stack inside. ACFS (Jeffrey Emanuel) proves this model works on throwaway Ubuntu VPSes. We want it locally on Mac too.

The ecosystem already has several containerized Claude Code solutions (ClaudeCage, ClaudeBox, Docker Sandboxes, Trail of Bits devcontainer) but none combine hooks-inside-containers, fully autonomous execution, and VPS portability.

## Decisions

### D1: OrbStack as container runtime on Mac

> [ADR-029 D1: REVERSED — msb (libkrun microVMs riding Apple's Hypervisor framework) replaces OrbStack as the isolation primitive. This decision's own "What would invalidate this" clause ("Apple ships native container support") is adjacent-not-fired: msb rides Apple's HVF hypervisor API, which is not Apple-native *container* support — the invalidation as literally written did not occur, but the runtime is reversed anyway on the strength of the boundary upgrade (host/VM vs co-located-uid).]

**Firmness: FIRM**

Use OrbStack for running containers on Mac. Includes `docker buildx` out of the box (needed for multi-arch builds in Phase 2).

**Rationale:** OrbStack is significantly faster and lighter than Docker Desktop. Better filesystem performance for bind mounts (critical for hot reload). Native Mac integration. Includes buildx plugin (Colima does not). The agentic dev community (including ACFS docs) increasingly recommends it.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **OrbStack** | Fast, low memory, great bind mount perf, buildx included | Commercial ($8/mo after trial) |
| Docker Desktop | Free tier, most documented | Slow, heavy, worse bind mount perf |
| Colima | Free, open-source | No buildx, less polished, fewer features |
| Lima | Free, very lightweight | More manual setup |
| Podman | Rootless, daemonless | Less Mac-native, fewer integrations |

**What would invalidate this:** OrbStack pricing becomes unreasonable. Apple ships native container support.

### D2: One base image for all projects

> [ADR-029 D2: EVOLVED — the one-image concept survives; msb consumes OCI images directly, so "no per-project Dockerfiles" carries forward with the runtime swapped underneath.]

**Firmness: FLEXIBLE**

> **Superseded in part 2026-12-27 (human rulings, `rip-cage-0xm8.2`, `rip-cage-0xm8.1.2`):** the tool list below is history. What the image carries, and what is a recipe, is [ADR-005](ADR-005-ecosystem-tools.md) D2.

A single "rip-cage" Docker image with Python/uv, Bun/Node, git, tmux, Claude Code, beads (bd, built from Go source), DCG (pre-built binary), and hooks. No per-project Dockerfiles. 2-stage build: Go builder for bd → debian:trixie runtime (~1.1 GB). (Runtime base was debian:bookworm until the 2026-06-07 base bump — see "Base-image selection" below.)

**Rationale:** Projects are mostly Python and/or JS/TS. A universal image avoids maintaining N Dockerfiles and means `rc up <path>` works for any project without setup. The image is ~2-3GB but built once. Project-specific deps (node_modules, .venv) are installed inside the persistent container on first run. Bun is included as primary JS runtime (faster than Node for Claude Code, from ClaudeCage's approach). Beads (bd + Dolt) enables issue tracking inside containers.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **One base image** | Zero per-project setup, simple | Larger image, some unused tools |
| Per-project Dockerfile | Minimal image per project | Maintenance burden, slower onboarding |
| Layered images (base + project) | Best of both | Docker layer complexity, rebuild coordination |
| devcontainer.json per project | Industry standard | Overkill for current needs, unfamiliar |

**What would invalidate this:** Projects require wildly different system deps (e.g., CUDA, system libraries). Image size becomes a problem on VPS with limited disk.

#### D2a: Base-image selection — debian:trixie (revised 2026-06-08)

> [ADR-029 D2: RETIRED (pin designation only) — the "safety-critical" designation this decision assigns to the legacy-iptables pin is retired: msb guests have no in-guest iptables at all, legacy or nft (per [ADR-012](ADR-012-egress-firewall.md) D10's disposition, a third unanticipated invalidator). The base-image choice itself (debian:trixie, glibc 2.41) stands independent of this — it is not an iptables-motivated pick alone and nothing here forces a base change at cutover.]

**Firmness: FLEXIBLE** (was EXPLORATORY / PROVISIONAL until the 2026-06-08 forward evaluation below)

The runtime base is **debian:trixie** (glibc 2.41); the only builder stage is a small **debian:trixie** one for the `as-agent` helper (the rust builder left with DCG in rip-cage-wlwc.10, the Go one with bd in rip-cage-0xm8.2). The iptables backend is pinned to LEGACY via `update-alternatives --set iptables /usr/sbin/iptables-legacy` (Dockerfile ~line 40; this pin is safety-critical — see ADR-012 D10).

**Origin (2026-06-07):** trixie entered as a user-authorized spike (bead `rip-cage-4c5.10`) forced by agent_mail's glibc floor — "may revert or pick an alternative."

**Forward evaluation + confirmation (2026-06-08):** rather than treat trixie as an accidental landing spot, the base was deliberately re-evaluated against the field (debian:bookworm, ubuntu:24.04 LTS, ubuntu:26.04 LTS, Debian 14 forky, Wolfi) before committing. User (jsnyde0) confirmed **trixie as the forward base.** Decision basis: it is already migrated and the full safety stack is verified green on it (zero further cost); the marginal extra free-support runway of Ubuntu 24.04 (~1 yr) does not justify re-verifying the whole stack on a fresh base; and Ubuntu 26.04 — despite the newest glibc and longest support tail — defaults to Rust reimplementations of `sudo` (sudo-rs) and coreutils (uutils), a behavioral-compatibility risk for the sudo-dependent `init-rip-cage.sh` and exactly the silent-default-change class that caused the nft firewall regression. Firmness raised EXPLORATORY → FLEXIBLE on the strength of this deliberate field evaluation (not just the forced spike).

**Rationale:** A manifest-declared in-cage daemon (agent_mail, `rip-cage-4c5.6`) ships only prebuilt binaries requiring glibc ≥ 2.38; bookworm has 2.36, trixie has 2.41. The composable tool manifest (ADR-005 D7) is only useful if such tools can actually run inside the cage — a base too old to load their binaries makes the whole archetype dead on arrival.

**Alternatives considered:**

| Approach | Rejection |
|---|---|
| Keep bookworm + per-tool glibc compat shims | `reasoned:` per-tool C++ ABI hazard — ICU 72→76 spans 4 major releases; a shim is fragile and does not generalize to the next tool. Also disqualified outright: bookworm's glibc 2.36 < the 2.38 floor. |
| Pin an older agent_mail release built against glibc 2.36 | `reasoned:` recent agent_mail releases target newer CI glibc; pinning backward abandons the pinned 8897497 commit the manifest fixture references. |
| Build agent_mail from source in-cage | `direct:` non-viable — the workspace patches ~40 deps to unpublished sibling path-checkouts (`Cargo.toml:160-224`); a clean in-cage source build is not reproducible. |
| ubuntu:24.04 LTS (glibc 2.39) | `reasoned:` (2026-06-08) viable and ~1 yr longer free support, keeps GNU userland — but switching costs a full safety-stack re-verification for marginal runway when trixie is already proven. Solves none of the forward iptables risk (shared Debian-family firewall model). The pick only if starting fresh. |
| ubuntu:26.04 LTS (glibc 2.42) | `reasoned:` (2026-06-08) best raw runway (support ~2031, ESM ~2041) but defaults to sudo-rs + uutils rust-coreutils — a compatibility risk for the sudo-dependent init and the same silent-default-swap class as the nft regression. Would need classic sudo/coreutils explicitly installed before it is "least-surprise." |
| Wolfi (Chainguard, glibc, rolling) | `reasoned:` (2026-06-08) sudo/tmux/zsh confirmed present, but no apt, no Debian update-alternatives legacy/nft machinery (firewall pin unproven), and a rolling model with no multi-year support guarantee — a from-scratch Dockerfile + firewall re-validation for a security sandbox. Not worth it now. |
| Debian 14 "forky" | `direct:` not released — active testing branch, expected mid-2027, and testing gets no timely security updates. Revisit in 2027. |

**What would invalidate this:** a trixie package or default breaks a safety-stack component on a future base/package bump that the legacy-iptables pin or the ICU alignment does not cover; OR a smaller/cleaner Debian (or slim) base that also provides glibc ≥ 2.38 is found. **Forward risk (base-independent, tracked as `rip-cage-fft`):** on very new host kernels (6.18+) the legacy iptables `x_tables` interface may be absent, silently no-op'ing the legacy pin and re-opening the egress firewall fail-OPEN — this affects any Debian-family base and is the likely trigger for an eventual nft-backend firewall migration + effect-based startup self-test, independent of the base choice. **Spike evaluation (2026-06-07):** on trixie, `rc test` is 76/76, the egress firewall is 18/18, and the daemon e2e is green — no safety-stack regression observed.

### D3: Persistent containers with manual lifecycle

**Evolved in place 2026-09-15 — [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D3** (human-ratified in-pane, `rip-cage-ely4` sittings 1–2, 2026-09-14/15): the **FIRM core survives** — a cage persists across sessions and its lifecycle is the operator's to drive, never implicit. The verb set shrinks. **`rc down` is deleted** (stopping a cage is an msb one-liner the `cage-ops` skill teaches, and a wrapper around it earns nothing per [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D3's rule); **`rc destroy` is kept**, because `msb remove` alone orphans the named volumes `rc` created, which is work no one-liner does. `rc up` absorbs the recreate leg: a *stopped* cage converges against the current config on a plain `rc up`, and a *running* cage is recreated only on the explicit `rc up --replace` — never implicitly, because that kills the live session ([ADR-029](ADR-029-msb-migration.md) D4). `rc ls`, `rc attach` and `rc exec` are deleted alongside `rc down`, same rule.

> [ADR-029 D2/D4: EVOLVED — the persistent-cage concept survives; the "cheap-recreate" story (`rc destroy` + `rc up` is fast) re-mechanizes as ADR-029 D4's snapshot-amend (0.783s) / cold-recreate (0.303s) plus session resume, both markedly faster than the Docker-era destroy+up cycle this decision described.]

**Firmness: FIRM**

Containers are persistent (one per working directory). Started with `rc up`, stopped with `rc down`, destroyed with `rc destroy`. Deps survive across sessions.

**Rationale:** ACFS uses persistent tmux sessions on a persistent VPS — same principle. Cold-starting a container with `npm install` or `uv sync` every time is too slow. Persistent containers mean deps are installed once. If state gets messy, `rc destroy` + `rc up` is fast (seconds, not minutes).

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Persistent containers** | Fast reconnect, deps cached | State accumulates |
| Ephemeral per task | Clean slate every time | Cold start cost (deps) |
| Warm pool with volume caching | Clean + fast | More infrastructure to manage |

**What would invalidate this:** Containers frequently get into bad state requiring destruction. Volume caching turns out to be simple enough to implement.

### D4: Path-based launch with transparent worktree handling

> [ADR-029 D6: EVOLVED — the transparent-worktree-handling property survives; the mount mechanics (four-mount worktree scheme, `:ro` hooks sub-mount) need to re-prove on msb virtiofs. Scoped macOS/HVF per ADR-029 D6's platform gate — Linux/KVM virtiofs behavior is a separate reconfirmation.]

**Firmness: FIRM**

**Amended 2026-04-02:** Added transparent worktree git mount. No user-facing flags — `rc up` detects worktrees and fixes git paths automatically.

`rc up <path>` mounts whatever directory you point it at. No `--worktree`, `--repo`, or `--branch` flags. When the target is a git worktree (`.git` is a file, not a directory), `rc up` transparently mounts the main repo's `.git/` directory and overrides the `.git` file with container-correct paths. Git works inside the container without user intervention.

**Worktree mount strategy (four mounts):**
1. Detect: `.git` is a file containing `gitdir: <host-path>` with `/worktrees/` in the path (distinguishes from submodules which use `/modules/`)
2. Resolve: relative gitdir paths to absolute (Git 2.13+ allows relative); derive main `.git/` directory
3. Validate: main `.git/` path against `RC_ALLOWED_ROOTS` (ADR-003 D3)
4. Mount: main `.git/` at `/workspace/.git-main:delegated` (writable), corrected `.git` file at `/workspace/.git:ro`, hooks at `/workspace/.git-main/hooks:ro` (read-only sub-mount prevents container escape — see D11)
5. Report: `--output json` includes `worktree` metadata; `--dry-run` reports detection results
6. Cleanup: temp `.git` file removed on `rc destroy`

The corrected `.git` file contains `gitdir: /workspace/.git-main/worktrees/<name>`, which chains to `commondir: ../..` → `/workspace/.git-main/` for objects, refs, and config. The hooks `:ro` sub-mount is critical: under `bypassPermissions` (D5), deny rules are not enforced, so only a physical read-only mount prevents agents from writing host-executable hooks.

See: [Worktree Git Mount Design](../2026-04-02-worktree-git-mount-design.md)

**Rationale:** Emerged from brainstorming — worktrees, repo roots, and arbitrary directories are all just paths. The original design assumed git "just works" with a bind mount, but worktrees have host-absolute paths in their `.git` file that break inside containers. The fix is transparent: `rc up` detects and handles worktrees without any user-facing flags. The pattern mirrors the beads redirect fix (detect pointer file, resolve, validate, mount).

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Path-based, transparent worktree fix** | No flags, git just works, same UX for repos and worktrees | Slightly more complex mount setup |
| `--worktree` flag | Explicit intent | Unnecessary — detection is reliable |
| `GIT_DIR` / `GIT_WORK_TREE` env vars | No file manipulation | Global, breaks multi-repo work |
| Rewrite `.git` file in container | Simple | Modifies host file via bind mount |
| Mount at host-absolute path | Zero path rewriting | Leaks host structure, fragile |

**What would invalidate this:** Git changes worktree `.git` file format. Or submodules (which also use `.git` files) need different handling — test when submodule support is needed.

### D5: Bypass permissions with phased hooks

> [ADR-029 D1/D2: EVOLVED-STRENGTHENED — "the container is the safety boundary, not the classifier" survives and strengthens: the boundary upgrades from co-located-uid container to microVM (ADR-029 D1). Below, the hook inventory and scope-note references to `block-ssh-bypass.sh` and the ADR-012 egress firewall are annotated per their own retirement (ADR-029 D2/D3).]

**Firmness: FIRM**

**Amended 2026-04-02:** Changed from auto mode to `bypassPermissions` after e2e validation showed auto mode's classifier prompts defeat the purpose of containerized autonomous execution.

**Amended 2026-06-03 (rip-cage-4r8):** Removed the compound-command blocker from the in-container hook set. **Counter-argument to its original inclusion:** it was kept to teach the agent away from "compound command abuse," but its real protected surface was permission-allowlist bypass (Claude Code prefix-matches only the *first* command) — and under `bypassPermissions` the allowlist does not gate commands at all, so that surface is moot. The destructive-command class it was imagined to backstop is in fact fully covered by DCG *regardless of chaining*: DCG's rules are unanchored regexes matched over the whole command string (verified live in a cage 2026-06-03 — `echo hi && rm -rf ~`, `ls; rm -rf /important`, and `git status && git reset --hard HEAD~5` all DENY). The only other command-string guard, `block-ssh-bypass.sh`, is likewise chaining-robust (whole-command scan) and SSH is additionally network-backstopped (ADR-012 D8). So the compound blocker imposed real friction (it fired repeatedly on benign read-only commands) for no *unique* protection — a net loss under "it's annoying is a design signal" and "layers not walls / optimize for uninterrupted runs over theoretical blast-radius." DCG + `block-ssh-bypass.sh` remain the command-string guards.

Agents run with `--dangerously-skip-permissions` (`"defaultMode": "bypassPermissions"` in settings.json) inside containers. The permission system is entirely bypassed. Safety comes from the container boundary (hard limit on blast radius) and PreToolUse hooks (DCG + `block-ssh-bypass.sh`), which fire regardless of permission mode.

The key insight: **the container is the safety boundary, not the classifier.** If auto mode still requires human approval for edits, you might as well run auto mode on the host — the container adds no value. The whole point of rip-cage is fully autonomous background execution.

Hooks provide two types of in-container safety:
- **DCG** — blocks destructive commands, returns `"deny"` with explanation. Agent self-corrects. Matches over the whole command string, so chaining (`&&`/`;`/`||`) does not evade it.
- **ssh-bypass blocker** (`block-ssh-bypass.sh`) — denies ssh-family flags that defeat the cage host arrow (`-o UserKnownHostsFile`, `StrictHostKeyChecking=no/accept-new`), whole-command. (A compound-command blocker was part of this set until 2026-06-03 — see the amendment above for why it was removed.) [ADR-029 D3: this hook retires along with the rest of the ssh cluster — no ssh CLI-override class to close once ssh is not the git transport.]

Both are "block and redirect" hooks — they teach the agent to fix its approach without requiring human intervention. This is the correct pattern for autonomous containers.

Phase 1 hooks: DCG (pre-built release binary), `block-ssh-bypass.sh`, and `bd prime` (beads, on both SessionStart and PreCompact; part of the `examples/beads` recipe since 2026-12-27). Host-specific hooks (`restrict-sensitive-paths.sh`, `allow-directory-commands.sh`, `notify.sh`, `block-harvest.sh`) are excluded — they depend on macOS binaries, host paths, or are redundant with container isolation.

**Rationale:** E2e validation (2026-04-02) confirmed that auto mode's classifier prompts for file edits and other operations, requiring human presence at the terminal. This contradicts rip-cage's core value proposition: launch an agent, walk away, come back to results. `bypassPermissions` eliminates all permission prompts while hooks continue to provide guardrails against destructive commands and ssh host-arrow bypass.

Allow/deny lists in settings.json are bypassed in this mode but retained as documentation of intent. They would re-activate if the devcontainer path (VS Code) uses auto mode instead.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **`bypassPermissions` + hooks** | Zero prompts, hooks still enforce safety, fully autonomous | No classifier safety net (container is the net) |
| Auto mode + phased hooks | Classifier reviews actions | Still prompts humans — defeats containerized autonomy |
| Normal permissions + AA | Maximum human control | Still an approval monkey (AA is Phase 2+) |
| Normal permissions + expanded allow list | No new tools needed | Can't safely allow opaque commands |

**What would invalidate this:** Hooks stop firing under `bypassPermissions` (currently confirmed they do fire). Or container isolation proves insufficient and an additional in-container safety layer is needed beyond hooks.

**Amended 2026-06-04 (rip-cage-2uv) — hook-registration glue is agent-writable (was: documented limitation, accepted-not-hardened):** The PreToolUse hook *scripts* and the DCG binary are root-owned and read-only to the agent (`/usr/local/lib/rip-cage/…`), so they cannot be edited from inside the cage. Their *registration*, however, lives in the agent-owned `~/.claude/settings.json` — so an agent could disable DCG / `block-ssh-bypass.sh` by editing that file (whether confused — "to make X work" — or following injected instructions). The original amendment accepted this as a documented limitation on two grounds: primarily the equivalence axis ("don't over-invest in tamper-resistance beyond loaded-by-default", ADR-019 D4/D7), secondarily that Claude Code writes `settings.json` at runtime so a read-only mount would risk breaking it.

**Revised 2026-06-22 (rip-cage-r9n4 / wlwc — SHIPPED, limitation CLOSED):** The **DCG** command-guard hook now lives in the baked-root-owned **`/etc/claude-code/managed-settings.json`** — Claude Code's **highest-precedence settings layer**. (Only the DCG hook was moved to the managed layer; `block-ssh-bypass.sh` stays registered in the agent-writable `settings.json` — see the scope note below.) Verified against the shipped CC binary (rip-cage-wlwc.1 / rip-cage-r9n4, commit c9aec68): managed hooks **merge with** (do not replace) user/project hooks and are **un-suppressible** by any edit to `~/.claude/settings.json` or `/workspace/.claude/settings.json`, and PreToolUse is **deny-wins** (an agent-added hook cannot un-block a managed DCG deny). The in-cage agent cannot edit or override this root-owned layer. Regression-proven: 15/15 tests, deny provably DCG-sourced.

This **sidesteps the secondary rejection ground**: `~/.claude/settings.json` STAYS agent-writable — we do **NOT** chmod the writable file (so the "CC writes settings.json at runtime" objection no longer applies); a **separate root-owned layer** is added instead. It **consciously REVERSES the primary equivalence-axis rejection** *for the command-guard specifically*: we now DO invest in guard-tamper-resistance, because [ADR-024](ADR-024-prompt-injection-threat-model.md)'s prompt-injection threat (a non-adversarial agent following injected instructions to "make X work" by unregistering the hook) makes guard-tamper-resistance worth it — the "don't over-invest beyond loaded-by-default" calculus that held when only honest mistakes were in scope no longer holds for the guard once injected-instruction-following is a named threat.

**Scope of this hardening:** the **DCG** command-guard *registration* is now tamper-resistant — and this is **DCG-specific**. `block-ssh-bypass.sh` used to remain registered in the agent-writable `settings.json` (agent-removable; it was never moved to the managed layer). [ADR-029 D3, LANDED: `block-ssh-bypass.sh`, its registration, and `examples/ssh-bypass/` retired wholesale with the ssh cluster at the msb cutover — the file and the hook are deleted, not merely undocumented.] This is not a claim that the whole agent layer is tamper-proof. The welded floor remains **containment** (ADR-025 D2 revised; ADR-026 D1/D2); DCG is now the sole command-string guard above containment (its sibling ssh-bypass is retired) — DCG's registration is tamper-resistant via the managed-settings layer. The other containment layers remain independent of `settings.json`: post-cutover, that floor is [ADR-029](ADR-029-msb-migration.md) D2's floor (the microVM boundary + msb default-deny egress/DNS + the surviving host-mount floor items, replacing the pre-cutover egress firewall + Docker filesystem/container boundary) — so even a residual command-guard disable path removes **neither network nor filesystem containment**.

### D6: Bind mount default, clone mode as flag

> [ADR-029 D6: EVOLVED — the bind-mount-default posture restates as an msb virtiofs share at cutover. This decision's "What would invalidate this" text is OrbStack-literal ("bind mount performance on Mac is unacceptable even with OrbStack") — note it re-binds to virtiofs performance under msb rather than OrbStack.]

**Firmness: FLEXIBLE**

Default: bind mount host path into container (interactive, hot reload). Flag: `--clone` for git clone inside container (VPS, background tasks).

**Evolved 2026-11-11 (`rip-cage-rsh9.17`):** clone mode is a recipe, not a flag — [`examples/workbench/`](../../examples/workbench/README.md), shipped in `rip-cage-rsh9.17.2`: an agent-owned named volume the agent clones onto, with a scoped forge token. The bind-mount default is unchanged; D11 hides repos nested in a mounted folder.

**Rationale:** Local interactive work is the Phase 1 primary use case. Bind mount gives immediate hot reload and bidirectional file access. Clone mode is for Phase 2 VPS where the host has no repo — agent clones, works, pushes a branch.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Bind mount default, clone flag** | Matches use cases | Two modes to maintain |
| Always bind mount | Simpler | Doesn't work on VPS without the repo |
| Always clone | Maximum isolation | No hot reload, no bidirectional access |
| rsync on change | Compromise | Complex, fragile, latency |

**What would invalidate this:** Bind mount performance on Mac is unacceptable even with OrbStack. Clone mode needed locally more often than expected.

### D7: Same image for local and VPS

> [ADR-029 D6: EVOLVED — "same image local and VPS" is exactly where the ADR-029 D6 Linux/KVM hard gate is written in: the mechanics proven on macOS/HVF (msb v0.6.4) are FIRM only within that platform scope, and this decision's VPS/Linux half inherits the gate — `rip-cage-4fxg` reconfirmation is required before any VPS/Linux deployment on msb.]

**Firmness: FIRM**

The same Docker image runs on Mac (via OrbStack) and on VPS (via Docker/Podman). Phase 2 VPS portability is a deployment change, not an image change.

**Rationale:** This is cheap foresight. The image is Linux-based regardless (Docker on Mac runs Linux containers). VPS is also Linux. Same image, same hooks, same tools. The only difference is how the container is launched (bind mount vs clone) and where it runs.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Same image everywhere** | Zero porting effort, consistent behavior | Must work on both arm64 (Mac) and amd64 (most VPS) |
| Mac-specific + VPS-specific images | Optimized per platform | Two images to maintain, divergence risk |

**What would invalidate this:** arm64/amd64 differences cause significant issues. VPS needs tools that don't make sense locally (monitoring, etc.).

### D8: Dev credentials only, not `.env` mounting

> [ADR-029 D5: EVOLVED-STRENGTHENED — msb `--secret` non-possession supersedes this decision's "limit damage if dev creds leak" framing: the real credential now need not enter the guest at all for the dominant secret, rather than merely being scoped to a low-value dev credential. Reconciling the alternatives-table rebuttal below: this decision rejected "Network firewall (egress filtering)" as "too restrictive — agents need network for packages, docs, APIs." Host-side egress control shipped anyway ([ADR-012](ADR-012-egress-firewall.md), now re-homed to [ADR-029](ADR-029-msb-migration.md) D2) without the predicted friction — observe-mode-first (and now the ADR-029 D4 repair loop) solved the friction problem this decision anticipated but didn't yet have an answer for.]

**Firmness: FIRM**

Do not mount `.env` files into containers. Inject **dev/test credentials only** via `docker run -e` or `--env-file`. Never inject production credentials into local containers.

**Rationale:** Dev-only credentials are the primary secret protection strategy — simpler and more robust than network firewalls or file-access hooks. If dev credentials leak (via agent exfiltration or any other vector), the damage is limited to dev/test systems. This also avoids two independent holes in `.env` file protection: (1) `restrict-sensitive-paths.sh` uses `"ask"` which can be auto-approved, and (2) `cat .env` via Bash bypasses Read/Edit/Write tool matchers. Rather than patching both holes, the architecturally clean solution is: no production secrets in the container, period.

On VPS (Phase 2), credentials are for the disposable environment. Rotate after use if the VPS handled sensitive data.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Dev credentials via `--env-file`** | No production secrets at risk, architecturally clean | Must maintain separate `.env.dev` files |
| Mount `.env` + hook protection | `.env` file "just works" for apps | Two independent bypass paths, incomplete protection |
| Network firewall (egress filtering) | Blocks exfiltration even with real creds | Too restrictive — agents need network for packages, docs, APIs |
| Docker secrets | Industry standard for secrets | Overkill for local dev, complex setup |

**What would invalidate this:** Projects where dev credentials don't exist or can't replicate production behavior adequately. In that case, accept the risk of injecting production creds into a container with limited blast radius.

### D9: Devcontainer as primary local UX

> [DEAD regardless of migration — the devcontainer path was removed (rip-cage-kt25); `.devcontainer/` is legacy and gitignored. This decision is retired independent of the msb migration; not an ADR-029 disposition.]

**Firmness: FLEXIBLE**

The Dockerfile is structured to work as both a standalone container (via `rc` CLI) and a VS Code devcontainer. Devcontainer is the primary local UX; CLI mode is for headless/VPS use.

**Rationale:** VS Code provides extensions, port forwarding, and file editing natively. Anthropic's own [Claude Code devcontainer](https://code.claude.com/docs/en/devcontainer) validates this pattern — same Dockerfile structure (non-root user, build args, postStartCommand, named volumes). With `bypassPermissions` mode (D5, amended 2026-04-02), permission prompts are eliminated entirely, so the original rationale about VS Code making prompts easier to respond to no longer applies. Devcontainer value is now purely about VS Code's development UX, not prompt handling.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Devcontainer primary + CLI fallback** | Best UX for local, prompts visible, VS Code integration | Requires VS Code; two paths to maintain |
| CLI only (tmux) | Simpler, one path | Must manually attach to see auto mode fallback prompts |
| Devcontainer only | Simplest local story | No headless/VPS story |

**What would invalidate this:** VS Code becomes too heavyweight or devcontainer support regresses. CLI-only workflows prove sufficient for all use cases.

### D10: Beads (bd) in the base image

> **Superseded 2026-12-27 (human ruling, `rip-cage-0xm8.2`): bd and Dolt are in neither image.** They are the recipe `examples/beads`; the live decision is [ADR-005](ADR-005-ecosystem-tools.md) D2. The recipe installs bd's published binary, so the Go builder stage is gone, the change this decision's last line named. The text below is history.

> [ADR-029 D7: REVERSED — `host.docker.internal` does not exist under msb, so the container-connects-to-host-Dolt-server mechanism this decision describes has no path forward as written. Interim posture (stated explicitly): while a cage is up rw on a repo, bd writes happen from exactly one side (single-writer discipline, convention-enforced, not physically guarded) — see [ADR-029](ADR-029-msb-migration.md) D7. The durable host-service topology is captured-not-committed in bead `rip-cage-o7tx`, decided later, not here.]

**Firmness: FLEXIBLE**

**Amended 2026-03-27:** Container bd connects to host's Dolt server via `host.docker.internal` (ADR-004 D1). Dolt is kept in the image as a required dependency for bd v0.62.0+.

The base image includes `bd` CLI and Dolt, enabling beads-based issue tracking inside containers. `.beads/` data comes with the project via bind mount (local) or git clone (VPS). The container's bd connects to the host's Dolt server (set via `BEADS_DOLT_SERVER_MODE=1` and `BEADS_DOLT_SERVER_HOST=host.docker.internal`), avoiding database lock conflicts between host and container.

**Rationale:** Beads is the standard issue tracking tool for this workflow. Without it in the container, agents can't create/close/track issues. The `bd prime` SessionStart hook loads beads context. Dolt is kept because bd v0.62.0+ requires it as a dependency; the container delegates actual Dolt serving to the host to avoid lock conflicts.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **bd + Dolt, connecting to host server** | Full bd functionality, no lock conflicts | Requires host Dolt server running |
| bd without Dolt (BD_NO_DB=true) | Smaller image (~103MB savings) | Incompatible with bd v0.62.0+ |
| Exclude beads entirely | Smaller image | Agents can't track issues |

**What would invalidate this:** Beads replaced by a different issue tracking system. bd publishes pre-built binaries (remove Go builder stage).

### D11: The mount-root repo's git exec surface is read-only; every repo nested below it is hidden

> [ADR-029 D2: EVOLVED — the rationale holds unchanged; the `:ro` sub-mount enforcement mechanism re-implements in msb mount syntax (scoped macOS/HVF per ADR-029 D6 until Linux/KVM reconfirmation). This is a named surviving floor item in ADR-029 D2's new welded-containment-floor enumeration (the `.git/hooks` read-only weld).]
>
> **Evolved 2026-10-16 (rip-cage-rsh9.2, human ruling via brain:rip-cage, option 1).** This decision used to cover `.git/hooks` only, for the `rc up` argument only, and listed `core.hooksPath` as an accepted "multi-step, deliberate" risk. The composed-posture review (`docs/2026-10-03-composed-posture-review.md`) showed the writable `.git/config` is wider than that and single-step: `git config core.fsmonitor <cmd>` makes the host's next `git status` or IDE refresh run `<cmd>` on the host, and filter drivers, `!` aliases, `core.sshCommand` and `core.hooksPath` do the same on other verbs. Under ADR-024's steered-agent threat model, one injected line does it. A second repo mounted by the config got no cover at all. The fallback — a launch-time scan for exec-bearing keys — was rejected: it leaves the window open for the whole session.
>
> **Evolved 2026-11-11 (rip-cage-rsh9.14; evolved by `rip-cage-rsh9.17.1`; human rulings 2026-11-11 recorded as four "HUMAN RULING" comments on `rip-cage-rsh9.14`, FIRM confirmation relayed by brain:rip-cage 2026-11-12).** This decision used to give **every** repo in a read-write mount the pin and the covers. It now gives them to the **mount-root** repo only, and **hides** every repo nested below a mount root. Counter-argument to the old rule, as FIRM discipline requires: its rationale was that a read-only mount holds for every file it covers — but its own "Not covered" names a class it cannot cover (files absent at launch, widest `.git/commondir`), it costs four or more virtiofs devices per repo against a measured ceiling of 104 devices per cage (`rip-cage-rsh9.17.3.2`, `IrqsExhausted` past it, first hit in `rip-cage-npbb`), and its accepted costs (no upstream tracking, no `git remote add`) fall on every repo in a mounted folder. A repo that is not visible has no exec surface, no absent-file class and one device; a repo an agent should work on is cloned onto an agent-owned volume instead (the [`examples/workbench/`](../../examples/workbench/README.md) recipe, shipped in `rip-cage-rsh9.17.2`; D6), where full git works and the host's `.git` is never mounted. The mount-root repo keeps the 2026-10-16 treatment unchanged: `rc up <project>` on a single repo is still the product's default shape.

**Firmness: FIRM**

**Added:** 2026-03-26 (review finding). **Amended** 2026-04-02 and 2026-04-09 (read-only sub-mounts for worktree and bind-mount modes; [design doc](../2026-04-09-git-hooks-ro-bind-mount-design.md)). **Evolved** 2026-10-16 and 2026-11-11 (above).

`/workspace`, and every other read-write mount in the cage config, IS the host filesystem. A guest that writes a repo's hooks or config writes commands the host's git runs with the operator's privileges. So `rc up` makes those parts of the repo at a mount's root read-only, and hides every repo nested below a mount root, before any msb call (`_git_exec_covers`, `cli/lib/protected_paths.sh`):

- **Which repos are scanned:** every `.git` directory inside a read-write bind mount of the cage config (a "view"), at any depth (a set `RC_PROTECTED_SCAN_DEPTH` caps it) — not only the `rc up` argument. Read-only mounts are skipped. **The deepest mount owns its subtree:** a repo whose guest path lies below any deeper mount's target, or exactly on it, is left to that deeper mount — whatever that mount's source and whether it is read-only or read-write — and the outer view emits nothing for it.
- **Mount-root repo — covered:** the repo whose `.git` sits at a view's root, plus each of its submodule gitdirs under `.git/modules` at any nesting (a dir holding `config` beside `HEAD` and `objects`), gets the pin and covers below. So does a nested repo that some **read-write** config line mounts by its own directory: it is a mount root, covered at its own target and at its path in every outer view, and not hidden there — unless it lies inside a hidden repo (next bullet), where the hide wins in the outer view and it is covered only at its own target.
- **Nested repo — hidden:** every other `.git` directory found below a view's root is hidden in that view: one host-side read-only mount of an rc-owned directory holding a single `README.md` ("this is a host git repo rip-cage hides; clone it onto your volume; see the cage-config skill") is laid over the repo's directory at cage create. One hide per (repo, guest path). An old-style submodule whose `.git` is a directory is a nested repo, so it is hidden; `git submodule absorbgitdirs` on the host turns it into a pointer file and a `.git/modules` gitdir, which are covered. A **read-only** own line at another guest path does not exempt it: the repo stays hidden in the read-write view and is readable through the read-only line. **Nothing under a hide gets any cover** — no pin, no pointer-file mount, no protected-name cover (ADR-023 D2(b), ADR-031 D2(b)); the hide is the cover, and it outranks an own-line repo inside it, which is covered only at its own target. A mount rc generates itself (skills, commands, agents, skill symlink parents) whose target lies at or inside a hidden repo is dropped, with one printed line naming the host directory and the fix: mount that repo by its own line; read-only is enough. A repo under a directory that gets a protected-name tmpfs, or whose own directory carries such a name, is left to that tmpfs and gets no rc line; one under a `file:`- or `prune:`-named directory gets no tmpfs and is classified as above.
- **Refused, before any msb call, each with its fixes named:** a config mount whose target lies strictly inside a hidden repo's guest path (mount that repo by its own read-write line, or drop the inner line); and a **read-write** config mount whose source is, or lies inside, any `.git` directory (mount it read-only, or drop the line). Allowed: a read-only mount of or inside a `.git`; a source inside a nested repo but outside its `.git`, targeted outside every hidden path.
- **Device ceiling:** each share and each `--vsock` endpoint is one device from the same pool, and libkrun fails at boot past its limit. On create and on converge — never on attach or resume — `rc up` counts devices: the config file's bind mounts and named volumes, plus every share and every `--vsock` endpoint on the `msb create` argv as executed. Past the measured ceiling (Linux x86_64: 104, `rip-cage-rsh9.17.3.2`) it refuses, naming the count as "devices", the ceiling and the platform, in real, `--dry-run` and `--dry-run --output json` modes alike. On a platform with no measured ceiling it prints the count with "ceiling unmeasured on <platform>" and proceeds.
- **A changed hidden set is a changed config:** the hash of the hidden set is a create-time label. A stopped cage whose label differs from the current scan is recreated at the next `rc up`, with the reason printed; a stopped cage with no such label is recreated only when the current set is non-empty; `--no-reload` refuses on a changed set, or on a missing label with a non-empty set. A running cage keeps its mounts until `rc up --replace`, and `rc up` says so when the scan has changed. `rc up` prints one line per (hidden repo, guest path) and keeps no other record.
- **What, per covered repo:** `.git` mounted read-write over itself — a **pin**: a mount point cannot be renamed, so `mv .git away && git init` fails with EBUSY instead of handing the host a fresh config — then read-only on top, each where it exists: every config source (`config`, `config.worktree`, `worktrees/*/config.worktree`), every pointer that redirects the config (`commondir`, `worktrees/*/commondir`), `info` and `hooks`. Under `extensions.worktreeConfig=true` a missing `config.worktree` could be created by the guest, so `rc up` creates it empty on the host first (git reads an empty file as no config), says so in one line, and covers it read-only like the rest; it creates only where nothing exists at that name, and refuses when one is a symlink, FIFO or anything but a regular file, or when it cannot create one (naming the one `touch` command that fixes them all); `rc up --dry-run` writes nothing and prints "Would create" (rip-cage-npbb ruling, 2026-11-09).
- **`.git` files:** a submodule's or linked worktree's `.git` is a `gitdir:` pointer file. It is mounted read-only over itself, so it cannot be repointed at a gitdir the guest wrote. Besides the scan, each covered repo's `.gitmodules` names where those files sit, so submodules past a capped scan depth are found.
- **Folders above a repo (added 2026-12-28, `rip-cage-p4ss.17`):** a pin on `.git` does not stop a guest from moving a folder above it and building the same host path again with its own config (measured, msb 0.8.5). So `rc up` pins every folder between a read-write view's root and each of these places, which the host's git or bd reaches by itself: a repo that a config line mounts by its own directory, seen through an outer view; a submodule whose gitdir lies in a mounted repo's own `.git/modules`, and that gitdir; and a `.beads` that holds a database or a non-empty `redirect` and is not inside a hidden repo. Folders above any other `.git` get no pin, because tools rename into them: uv keeps an empty `.git` marker in its cache, and a pin there broke every source build (measured). No pin lands on another mount, or at or under a read-only mount, a tmpfs or a deeper config line. If rc cannot work the pins out, it refuses. **It fails open on device count only, on purpose:** a guest can make folders, so a pin that does not fit under the device ceiling is left out instead of refusing the operator's next launch. Mounted repos are pinned first, then `.beads`, then submodules, and `rc up` names each place left open and, where there is one, the config line that closes it. Costs: one device per folder; each pinned folder may grow by its mount's quota again (measured); in the cage it cannot be renamed or deleted, and a hard link or rename(2) across it fails with EXDEV, which `mv` handles by copying and most programs do not.
- **Worktree mode:** rc mounts the main `.git` at `/workspace/.git-main` (itself a mount point) with the same read-only covers, and its own corrected `/workspace/.git` pointer replaces the host's.
- **`.beads` directories (added 2026-12-27, `rip-cage-p4ss.14`; ruled by brain:rip-cage-rsh9, text confirmed by brain:rip-cage):** the host's `bd` is a second tool that runs what a guest can write: a host `bd create`, `update` or `close` runs `on_create`, `on_update` or `on_close` from a `.beads/hooks` (measured, bd 1.3.4). **The fix is `BD_NO_HOOKS=1` in the host's environment.** With it on, those three run no hook by any route tried, and no file under `.beads` could switch hooks back on. It is the operator's to set, because it also stops their own bd hooks; `rc up` warns, naming the line to add, when a cage can write a `.beads`, or make one where there is none yet, and the switch is off in rc's own environment. A host program started without the variable is not protected. **The mounts are a partial layer under it.** The same walk pins each `.beads` in a read-write view, and the one rc mounts itself, like `.git`, and lays five paths read-only on top: `hooks`, `redirect`, `.env`, `config.yaml` and `config.local.yaml`. That stops a script put straight into `hooks` and the three redirections bd reads from the other four (a `redirect`, `BEADS_DIR`, a `db:` key), and it keeps `export.path` and `dolt.auto-push` in the config out of a cage's reach. rc creates a missing one empty (bd reads that as absent), last, after every check that can refuse the launch, and names it. A `.beads` with no database is one read-only mount instead, except at the root of a mount that is no linked git worktree. Refused: a `.beads` symlink that resolves on the host, one of the five as a symlink, a read-write config line whose source lies inside a `.beads`, and a `:` in the path of a `.beads`. **A `.beads` symlink that dangles on the host counts as "no `.beads` yet"** (evolved 2026-12-27, `rip-cage-p4ss.14`; text confirmed by brain:rip-cage; until then every symlinked `.beads` was refused): `rc up` launches, mounts and creates nothing for it, and prints the warning, as it does for a writable project with no `.beads`. Reason: a guest can already create a `.beads` where none exists, so refusing the dangling link protected nothing, and it stopped sandboxes whose link resolves only inside the cage. **What the mounts cannot close:** bd has to write `metadata.json`, and its `dolt_data_dir` can name a second beads directory the guest made, whose hooks a plain host `bd create` then runs (measured from inside a cage: runs with the switch off, not with it on). The same goes for a `.beads` the guest creates in a subfolder, a renamed parent folder of a nested one that has neither a database nor a redirect, and a `hooks` entry that is a symlink to a script the guest can edit. rc does not check where an existing `redirect`, `BEADS_DIR` or `db:` points: such a check was built and dropped, because it cannot be complete while `metadata.json` is writable. **Neither layer covers** a host `bd dolt push` or `bd dolt pull`, which run git and ssh on a cache and a remote URL held in Dolt's own state (evolved 2026-12-28, `rip-cage-p4ss.15`; text confirmed by brain:rip-cage). Accepted residual: bd must write that state, so no mount fits, and no environment setting closes it (measured 2026-12-28, bd 1.3.4, git 2.56.0). The safe way is documented in `docs/reference/safety-stack.md`, not enforced: with the cage stopped, check the remote URL, delete `.beads/embeddeddolt/<db>/.dolt/git-remote-cache`, and run the verb with git limited to https and ssh and Dolt's own ssh transport off. The URL check is part of it: a remote naming this machine over ssh passes the other two. Costs: up to six devices per `.beads`; in-cage `bd config set` and `bd dolt remote add` cannot write `config.yaml`; one new untracked file, `.beads/config.local.yaml` (bd's own ignore file does not list it). In-cage create, update, close and list are unaffected.
- **Project config that host programs run commands from (added 2026-12-28, `rip-cage-p4ss.3`; human ruling option A, "lock"):** Claude Code, pi, VS Code, direnv and mise each read files in a project and run commands those files name. A guest that writes one gets a command run on the host the next time the operator uses that program there. So `rc up` mounts these read-only at the root of every read-write mount: `.claude/settings.json`, `.claude/settings.local.json`, `.mcp.json`, `.pi/`, `.vscode/`, `.envrc` and `.mise.toml`. The names are data, the `lock` lines of `share/rip-cage/agent-config-paths`; the rule is rc's (`_up_scan_config_locks`, `cli/up.sh`). A folder above a locked file is pinned over itself, like `.git`: without the pin a guest moved `.claude` away and put its own in place (measured, msb 0.8.5). `.pi/` and `.vscode/` are locked whole; `.claude` is not, because agents write skills there. Lines are emitted only for a plain file or folder that exists, and rc creates nothing in the project. A symlink or a path of the wrong type gets no mount and never refuses the launch. A config line of the operator's own at or above a path owns it, and an `.envrc` under its protected-paths cover is not mounted twice. A root that also shows through an outer read-write mount is locked in both views, and in the outer view every folder from that mount down to the root is pinned: without the pins a guest moved such a folder away and wrote its own file at the same host path (measured, msb 0.8.5). `rc up` prints one warning naming what it could not lock. A stopped cage whose locked file is gone from the host is recreated at the next `rc up`, because msb does not start a cage on a missing source; `--no-reload` refuses. A cage created before a path could be locked keeps running, and `rc up` names `rc up --replace`. Costs: up to eight devices per mount root, plus one per folder pinned in an outer view; an in-cage agent cannot change these files; a program in the cage cannot write runtime files under `.pi/` either, such as `.pi/factory/` (the way out is a read-write config line for that one folder, `<project>/.pi/factory:/workspace/.pi/factory`, which leaves the rest of `.pi/` locked; measured, msb 0.8.5); and an in-cage `git switch` to a branch that changes one goes through (exit 0) but keeps the old file, prints `unable to unlink old '.mcp.json': Device or resource busy`, and shows it as modified, so a `git commit -a` there would commit the old content and switching back is refused (measured, msb 0.8.5). Make such changes on the host. What stays open is in [ADR-024](ADR-024-prompt-injection-threat-model.md) (named residual, `rip-cage-p4ss.3`).
- **A lock holds all the way down (added 2026-12-29, `rip-cage-p4ss.19`).** `rc` mounts no writable `.git` or `.beads` pin at or under a folder it locks, in the view where it is locked: such a pin would open that part again (measured, msb 0.8.5). A `.beads` there gets none of rc's mounts, and rc creates no files in it. The exception is a config line of the operator's own below the locked folder: it starts a writable view of its own, where the pins stay. The read-only mounts rc adds, locks and covers alike, keep `nosuid`, `noexec` and `nodev` of the config line they sit in, because a mount without them loses them for its part of the tree (measured, msb 0.8.5). They get no `quota`. The empty file or tmpfs that hides a protected path carries none of these.
- **Image default:** `/etc/gitconfig` sets `push.default=current` and `remote.pushDefault=origin`, so a bare `git push` works with no recorded upstream.

**Accepted costs, for a covered (mount-root) repo** (measured live in a cage, msb 0.7.8): in-cage git cannot write repo config. `git push -u`, `git branch --set-upstream-to` and `checkout --track` push or branch but record no upstream — git prints `could not write config file .git/config: Device or resource busy` and exits 0 — so there is no ahead/behind tracking, and `git pull` needs explicit arguments. `git remote add` fails; add remotes host-side. A repo-local `git config` fails; `--global` works. Writes under `.git/info` fail (`info/exclude`, `info/sparse-checkout`; `git gc` warns once about `info/refs` and exits 0). `.gitattributes` stays writable: an attribute only selects a driver, and the driver's command lives in the config this decision covers. A hidden repo costs differently: the agent cannot see or use it at all, by design, and clones it onto its volume instead.

**Not covered — so the claim for a covered repo is "every git config source and pointer that exists at launch is read-only", not "the cage cannot write git config the host runs":** in a covered (mount-root) repo msb can only cover a path that exists, and the pinned `.git` stays writable, so a file git honours that is absent at launch can be created. The widest is `.git/commondir`: per gitrepository-layout(5) git reads it in any gitdir and takes the whole config from the dir it names, so a guest can write a config elsewhere in the mount and point a repo at it (documented behaviour; not probed live). Also `.git/hooks` or `.git/info` when the repo has none, a repo or submodule the guest creates after launch (`git init sub`), a linked worktree it adds, a repo it builds at the path of a hidden one after moving a folder above it (a hidden repo directly under a mount root cannot be moved: its hide is a mount point), which a host `git status` in the outer repo enters by itself when that repo records it as a submodule with its own `.git` directory (measured), a folder reached through a symlink, which the guest can replace, a folder whose path has a tab in it (`rc up` warns), a linked worktree's folder in `.git/worktrees` (one device per worktree, 29 on a real config), and repos past a set `RC_PROTECTED_SCAN_DEPTH` cap — the host's git or IDE may run commands from any of these. Five more, for hides: a nested repo past a set `RC_PROTECTED_SCAN_DEPTH` cap, and one the guest creates after launch, is neither hidden nor covered; a repo whose gitdir is not a `.git` directory under the scanned tree (`--separate-git-dir`, a bare repo, `GIT_DIR`) is neither covered nor hidden; a cage started with `msb start` outside rc skips the hidden-set compare; and in worktree mode rc's own mount of the main repo's `.git` at `/workspace/.git-main` keeps its covers even when that main repo is hidden in another read-write view. Like every rc cover — a hide included — a guest that reaches root can unmount it (the agent's own sudo grant does not, D12): this stops the accident and the injected instruction, not the motivated attacker. The cleaner fix that keeps upstream tracking and `git remote add` is a recipe, not a mechanism: clone the repo onto an agent-owned volume (the [`examples/workbench/`](../../examples/workbench/README.md) recipe, shipped in `rip-cage-rsh9.17.2`, epic `rip-cage-rsh9.17`; survey in [`docs/research/2026-11-agent-sandbox-git-practices.md`](../research/2026-11-agent-sandbox-git-practices.md)).

**Rationale:** A read-only mount is the mechanism the hooks cover already used. It is enforced below every tool and holds for the whole session, for every file it covers; a hide is the same mechanism laid over the whole repo, so nothing of the repo is reachable through that view. Settings.json still denies `Write(.git/hooks/*)` and `Edit(.git/hooks/*)` as documentation of intent; under `bypassPermissions` (D5) the mounts — covers and hides alike — are the enforcement.

**What would invalidate this:** The accepted costs blocking everyday agent work on a mount-root repo — then the strong form, clone-on-volume for that repo too (`examples/workbench/`), never a writable `.git/config`. Or agents routinely needing a nested repo in place rather than cloned — then revisit the fixed hide rule (its escape today is the repo's own read-write line).

### D12: Scoped sudo, not blanket NOPASSWD

> [ADR-029: UNAFFECTED — the scoped-sudo posture is an in-guest floor item independent of the container-vs-microVM boundary and is not itself reversed or retired.]

**Firmness: FIRM** *(evolved 2026-11-09, rip-cage-rsh9.1 — human ruling option A: apt-get/dpkg dropped; the raw `chown` lines replaced by the no-follow `own-agent-dir` helper; the grant admits no root-code-execution path. Evolved 2026-12-15, rip-cage-sk79 design D7 — human ruling YES recorded on rip-cage-sk79's notes: the four `own-agent-dir` lines leave the grant; folder handoff and declared-user starts move to host-run root steps; the floor ships the `as-agent` setuid helper. **Implementation status:** decided, not yet shipped. Release 0.15.0 still ships the four `own-agent-dir` lines and no `as-agent`; the code lands with epic rip-cage-sk79, release 0.16.0)*

**Added:** 2026-03-26 (review finding). **Evolved** 2026-11-09 and 2026-12-15 (above).

The agent user's sudo grant is three exact argvs: `sysctl -w dev.tty.legacy_tiocsti=0`, `sysctl -w vm.drop_caches=3` and `sysctl -w vm.compact_memory=1` (init's removable `drop-init-cache` step hands its leftover page cache back to the host; each argv only frees memory — rip-cage-ky99, 2026-12-09). No package manager, no raw `chown` and no folder helper is granted. The grant is baked in `cage/Dockerfile` and pinned whole by the floor probe's `sudo-scope` check.

Folder handoff and starting entries under a declared non-root user are done by `rc up` as guest root from the host, before and after init (rip-cage-sk79 D1, D3). The root-run code is host-side text, never baked, like the D11 covers (`share/rip-cage/guest-file-covers.sh`). It reads only the root-owned, build-time boot descriptor (`/etc/rip-cage/boot.json`, its `owned_dirs[]` and the `user` key of [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D4), and drops privilege before running any declared command. Every exec it runs is PATH-proof: absolute first program, fixed root-owned PATH, `-w /` or the user's home (rip-cage-byfh). The folder step keeps the no-follow core `own-agent-dir` had: `O_NOFOLLOW` on every path component, a recursive walk by file descriptor that never follows a symlink or leaves its filesystem, and a skip of any file with more than one hard link. It refuses a path not component-wise under the declared user's home, and any `..`.

Nothing the floor ships, through sudo or setuid, runs caller-chosen code as root or as any user other than agent. The one setuid binary the floor ships, `/usr/local/lib/rip-cage/as-agent` (root:root 4755), takes no input except the working directory it inherits, which it enters only after the drop and as agent, falling back to agent's home when agent cannot enter it (rip-cage-sk79.20, human ruling 2026-12-24); it inherits no fd above 2, verifies its drop and aborts on any failure, and execs agent's login shell as agent. It exists so a multiplexer run as a declared user can start pane shells as agent; anyone running it ends as agent, so agent gains nothing. The floor probe pins it by owner, mode and a sha256 recorded at base build. Like every image-content check (ADR-031 D5(b)), that catches an accident, not a hostile extension Dockerfile, which lives host-side (ADR-031 D5(a)). The floor refuses no setuid binary a recipe adds; a recipe's setuid door is the recipe's to prove (rip-cage-sk79 D8).

System packages are installed at build time in the operator's `FROM ghcr.io/jsnyde0/rip-cage:latest` (or `:floor`) Dockerfile ([ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D4).

**Rationale:** Blanket sudo lets the agent disable its own safety stack: rewrite `/etc/claude-code/managed-settings.json`, the command guard and its config, `/etc/rip-cage/boot.json`, the release marker. A scoped grant is only scoped if no granted command runs arbitrary code as root. `apt-get` (`-o APT::Update::Pre-Invoke::=<cmd>`) and `dpkg` (`-i` a package with a maintainer script, `--root`) each do, with no egress needed — the same root-lifecycle-script vector the 2026-03-27 amendment removed `npm install -g` for. Verified live on the pre-fix image: the Pre-Invoke hook wrote `uid=0(root)`. So the original list did not meet its own premise. Runtime installs were also never durable: they live in the ephemeral rootfs overlay and vanish on `rc up --replace`, so the image Dockerfile was already their real home. User-level installs (`mise`, `uv`, `npm` without `-g`, `cargo`) need no root. A caged agent that needs a missing package asks the host, the same loop as a denied egress host.

Boot still needs to hand directories back to the agent, because msb creates mount parent dirs and fresh named volumes as root. Until 2026-12-15 init did that through the sudo-granted `own-agent-dir` helper; history follows, since its no-follow core carries into the host-run step. A raw `chown agent:agent /home/agent/X` grant did that and more: GNU `chown` follows a symlink, so the agent could point X at any root file, run the grant, and own the file — `/etc/passwd` is full root. Measured live on the pre-fix image: the `.claude`, `.claude-state` and `.pi/agent` lines each handed over a root file. `chown -h` is not enough: it still follows symlinks in the intermediate components (`~/.pi`, `~/.local`), and the guest boots with `fs.protected_hardlinks=0`, so the agent can hardlink a root file into the mise tree for `chown -R` to change. The helper closes all three; a caller-side `-L` check cannot, since the agent calls sudo directly. The `sysctl` line closes TIOCSTI keystroke injection — the guest kernel boots with `dev.tty.legacy_tiocsti=1`, and init lowers it each boot. Its exact argv can only lower the value.

**Counter-argument to the 2026-11-09 shape (why "the agent needs a sudo line to own its folders" no longer holds), 2026-12-15:** every `own-agent-dir` call was boot-time, on a mount target present before init (`cage/init/init-rip-cage.sh` mise, `examples/claude/init.d/10-claude`, `examples/pi/init.d/20-pi`). A step the host runs once as guest root before init needs no door the agent can call, so the grant can shrink instead of growing a data-driven target list (rip-cage-n7kw.16.4's proposal). The same host-run seam starts a declared user's entries, which a sudo start-as-user line would otherwise have needed. The cost is a root step on every create and resume; it is host-side text the agent cannot replace, and PATH-proof because msb puts the agent-writable `/.msb/scripts` first on every exec's PATH (measured 2026-12-15, rip-cage-sk79 round 2).

**Counter-argument to the original rationale (why "the agent needs sudo for `apt-get install`" no longer holds):** ADR-031 D4 gives every operator a build-time install path, and runtime installs do not survive a recreate. The capability the original list preserved was a non-durable convenience that cost the whole safety stack.

**Amendment (2026-03-27):** `npm install -g` removed from sudoers. npm lifecycle scripts (`postinstall`) run as root, allowing a malicious package to tamper with the safety stack — the exact vector D12 exists to prevent. Global npm packages should be pre-installed in the Dockerfile. The agent can still `npm install` locally (no sudo) or use `npx`.

**Amendment (2026-03-27):** `chown` scoped from wildcard (`chown *`) to exact paths: `/home/agent/.claude` and `/home/agent/.claude-state`. Pre-created directories in Dockerfile reduce chown necessity; exact-path sudoers serves as fallback when Docker overrides ownership at mount time. Wildcard `chown *` allowed argument-appending attacks (e.g., `sudo chown agent:agent /home/agent/.claude /usr/local/bin/dcg`). The exact-path `chown` lines were themselves replaced by `own-agent-dir` on 2026-11-09 (above).

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Three sysctl argvs; folders and declared-user starts by host-run root steps** (chosen, 2026-12-15) | No agent door to root or to another user; one seam serves folder handoff and declared-user entries | No runtime system-package installs; a host-run root step on every create and resume, which must stay PATH-proof |
| Scoped sudo with the `own-agent-dir` helper and four fixed targets (the 2026-11-09 shape) | Folder handoff inside init, no host step | Rejected — reasoned: every call is boot-time, so the agent door buys nothing; direct: the floor names four agent folders (rip-cage-n7kw.16) |
| One fixed `own-agent-dir *` line reading targets from root-owned build-time data | Recipes add folders with no floor edit | Rejected — direct: human ruling 2026-12-15 Q-B on rip-cage-sk79; reasoned: keeps an agent door the host step makes unneeded |
| Agent-callable sudo helper that starts a declared entry as its user | Mid-session starts | Rejected — direct: human ruling 2026-12-15 Q1 on rip-cage-sk79; reasoned: a new door into another user from the agent side |
| Multiplexer holds CAP_SETUID+CAP_SETGID to drop panes to agent | No setuid binary | Rejected — direct: human ruling 2026-12-15 Q-A; reasoned: the capability pair is root-equivalent for the declared user |
| `sudo -u agent -i` as a declared-user multiplexer's pane shell | No setuid binary | Rejected — direct: spike 2026-12-15, herdr 0.9.4 `agent_pane_busy` in three variants (rip-cage-sk79 notes) |
| Exact-path `chown agent:agent` grants (the pre-2026-11-09 ownership lines) | No helper to maintain | Rejected — direct: a symlinked `~/.pi/agent` made `/etc/rip-cage/release` agent-owned in a live cage (rip-cage-rsh9.1 round 2) |
| `chown -h` on the same paths | One-flag change | Rejected — direct: guest runs `fs.protected_hardlinks=0` and a root file hardlinked into the home succeeded; reasoned: `-h` still follows intermediate symlinks |
| Scoped sudo incl. `apt-get`/`dpkg` (the pre-2026-11-09 list) | Runtime `apt-get install` | Rejected — direct: `apt-get -o APT::Update::Pre-Invoke::=` wrote `uid=0` in a live cage (rip-cage-rsh9.1); each grants root code execution |
| Root-owned wrapper admitting `apt-get install <allowlisted names>` (option B) | Keeps a narrow runtime install | Rejected — direct: human ruling 2026-11-09 on rip-cage-rsh9.1; reasoned: archive packages ship setuid binaries and maintainer scripts, so the wrapper is upkeep for a non-airtight speed bump |
| Blanket NOPASSWD:ALL | Maximum flexibility | Rejected — reasoned: agent can disable every safety hook |
| No sudo at all | Maximum safety | Rejected — direct: init lowers `dev.tty.legacy_tiocsti` each boot (the guest kernel boots with it at 1) and its `drop-init-cache` step frees memory; both need root. (Until 2026-12-15 init also needed sudo for folder handoff; that moved to the host-run step.) |
| `--security-opt=no-new-privileges` / no_new_privs on agent processes | Kernel-level enforcement | Rejected — reasoned: breaks all sudo, including init's sysctl lines; direct: it silently disables setuid, so `as-agent` and a recipe's setuid door run as their caller (rip-cage-sk79 D5/D6 floor promise) |

**What would invalidate this:** An operator workflow that genuinely needs a root-only runtime action the image cannot pre-bake — the signal is agents repeatedly asking the host for the same in-session root action. Add it only as an exact-argv grant that cannot run code as root, and extend the floor probe's pin with it. A folder that must be handed over after boot (a volume attached mid-session), or a declared-user entry that must start on an agent's request, reopens the host-run choice: the first points back at a fixed folder line, the second at a recipe-owned door. An audit finding any way a non-agent caller gains from `as-agent` reopens the helper.

### D13: Image-based devcontainer with `rc init` scaffolding

> [Partially RETIRED / ADR-029 D1: EVOLVED — the devcontainer half is dead independent of the migration (rip-cage-kt25, same as D9). The image-distribution half (pre-built image, no per-project Dockerfile paths) evolves: distribution becomes an msb pull rather than a Docker registry pull, but the "distributable, no source dependency" property survives.]

**Firmness: FIRM**

**Added:** 2026-03-26 (brainstorming session)

The generated `devcontainer.json` references a pre-built image (`rip-cage:latest`) rather than a Dockerfile path. `rc init <path>` scaffolds `.devcontainer/devcontainer.json` into any target project. `rc build` builds the image locally.

**Rationale:** Rip-cage is a distributable tool — as of v0.2.0 it ships via `brew install jsnyde0/rip-cage/rip-cage` with the Docker image pulled from `ghcr.io/jsnyde0/rip-cage` on first `rc up`. Users won't have the source repo cloned, so devcontainer.json cannot reference a Dockerfile path — it must reference an image. Using a pre-built image also means:
- No per-project Dockerfile paths to manage
- `rc init` generates identical config regardless of where rip-cage is installed
- Migration from local image (`rip-cage:latest`) to registry image (`ghcr.io/youruser/rip-cage:latest`) is a one-line change in `rc`'s template
- Works on rip-cage's own repo too (build the image first, then `rc init .`)

This merges the previous Phase 1a (devcontainer) and Phase 1b (`rc` CLI) into a single Phase 1, since `rc` is now the entry point for both paths: `rc init` for devcontainer setup, `rc up` for CLI/tmux mode.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Pre-built image + `rc init`** | Distributable, no source dependency, simple template | Must build image before first use |
| Dockerfile path in devcontainer.json | No pre-build step | Breaks without source repo, path management headache |
| Copy Dockerfile into each project | Self-contained per project | N copies to keep in sync, defeats "one image" principle |
| No `rc init`, manual setup | Less code | Poor UX, error-prone, blocks adoption |

**What would invalidate this:** Per-project Dockerfile customization becomes necessary (e.g., projects need different system deps baked into the image). In that case, consider a layered image approach (project Dockerfile `FROM ghcr.io/jsnyde0/rip-cage:latest`).

### D14: Container self-detection in `rc`

> [ADR-029 D2: re-mechanized — `/.dockerenv` is absent in msb guests (Docker runtime retired), so the decompose-time open item this banner flagged is now resolved below: rip-cage-r5f9 blesses `/etc/rip-cage/release` as the canonical in-guest marker.]

**Firmness: FLEXIBLE**

**Added:** 2026-03-27 (manual testing). **Re-mechanized:** 2026-07-28 (rip-cage-r5f9, msb cutover — mechanism updated in place per ADR-029 D2's edit ledger; firmness held at the original FIRM pending an explicit firmness ruling). **Firmness ruled:** 2026-07-29 (human ruling, relayed via brain:rip-cage) — FLEXIBLE: the principle (rc must reliably self-detect in-cage, unforgeably by the agent) is not in question, but the concrete marker mechanism is one migration old and may evolve with judgment; the invalidation clause below names the known re-open trigger.

The canonical in-guest "inside the cage" marker is a root-owned baked sentinel file, `/etc/rip-cage/release` (root:root, mode 0444), created in `cage/Dockerfile` at image build time and present in every built cage from first boot. `rc` checks `[[ -f /etc/rip-cage/release ]]` at startup and exits with a helpful message if running inside a cage; the in-cage D10 host-only-command guards (`rc allowlist add/promote`, `rc config set/add/remove`) key on the same marker. This prevents confusing errors when the bind-mounted workspace includes `rc` and a user (or agent) tries to run it inside the container, and stops a prompt-injected agent from forging "I'm on the host" by writing an agent-owned marker file.

**Rationale:** `rc` is inherently a host tool — under msb there is no in-guest Docker CLI to fail loudly, so the guard is load-bearing rather than a nicety. Root ownership is the actual security property being bought here: the sandbox agent's sudo grant is scoped (`/etc/sudoers.d/agent`, the fixed-target `own-agent-dir` helper and one exact-argv `sysctl` only — see D12), so it cannot create or chmod a root-owned `/etc/` file. An agent-owned marker (e.g. `/etc/rip-cage/cage-env` as it shipped until rip-cage-73qm, `chown agent:agent`; now root:root 0444, written by rc as guest root) or an env var would be forgeable by a prompt-injected agent trying to convince itself (or a nested tool) that it's outside the cage; a root:root 0444 baked file is not. This mirrors the "root-owned `/etc/` artifact as strong-artifact idiom" already established by the DCG weld (ADR-027 D1/D3).

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Root-owned baked sentinel `/etc/rip-cage/release` (root:root, 0444)** | Unforgeable given the agent's scoped-only sudo; present from build, no runtime step; matches the DCG root-`/etc/` strong-artifact idiom | One more baked file to keep in the image |
| `/.dockerenv` check (retired) | Docker standard, catches any container | Absent under msb — no Docker runtime in the guest at all |
| `ENV RIP_CAGE=1` | Simple, no file needed | msb env-var propagation to the guest was unverified at decision time; trivially forgeable by anything that can set env (no ownership check possible) |
| Reuse existing `/etc/rip-cage/cage-env` | Already present, no new file | `chown agent:agent` at the time — agent-writable, so forgeable by a prompt-injected agent; defeats the purpose (cage-env itself went root:root 0444 in rip-cage-73qm) |
| Check `rc.source.path` label / `command -v docker` | Direct capability tests | Both assume a host-side Docker CLI, which the guard's whole point is to detect the *absence* of |

**What would invalidate this:** msb ships a verified, non-guest-writable env-var propagation channel *and* a reason to prefer it over a file (e.g., filesystem-write restrictions in some future guest mode) — re-open and compare against the sentinel-file mechanism above. Absent that, the sentinel stands.

### D15: Auto-select single container for name-required commands

> [ADR-029: EVOLVED (msb list) — the CWD-match + singleton-fallback resolution strategy carries over unchanged in shape; it resolves against msb sandbox listings rather than `docker ps` output.]

**Firmness: FLEXIBLE**

**Added:** 2026-03-27 (manual testing)

Commands that require a container name (`attach`, `down`, `destroy`, `test`) resolve the target container using a two-tier strategy:

1. **CWD match (primary):** Derive the expected container name from the current working directory (same `container_name()` logic as `rc up`) and check if an rc-managed container with that name exists. This mirrors `rc up`'s default-to-`.` behavior, so `rc down` from a project directory targets that project's container — even when many containers are running.
2. **Singleton fallback:** If no CWD match, auto-select when exactly one rip-cage container exists. When zero or multiple exist, error with a list.

Explicit names still work and are recommended for scripts/orchestrators.

**Rationale:** `rc up` defaults to the current directory when no path is given. But `rc down` and other commands had no CWD awareness — they required an explicit name whenever multiple containers existed. This asymmetry was confusing: `rc up` "just works" from a project directory but `rc down` doesn't. CWD-first resolution makes all commands behave consistently. The singleton fallback preserves backward compatibility for users with a single container.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **CWD match + singleton fallback (current)** | Consistent with `rc up`, works in multi-container setups | Slightly more complex resolution logic |
| Singleton auto-select only (previous) | Simple | Breaks with multiple containers; inconsistent with `rc up` |
| Always require name | Explicit, predictable | Tedious for single-container use |
| Fuzzy match / partial names | Flexible | Ambiguous, error-prone |
| `rc default <name>` | Explicit default | Extra state to manage |

**What would invalidate this:** CWD-based resolution produces surprising results (e.g., hash-suffixed names from `container_name()` collisions). In that case, fall back to explicit names or add `rc default <name>`.

### D16: TUI rendering — locale, tmux config, synchronized output

> [ADR-029: mostly UNAFFECTED — the multiplexer is already composable (session.multiplexer config; tmux is one option among none/tmux/herdr), so this decision's TUI concerns are largely orthogonal to the runtime swap. Only the docker-specific mentions age; the tmux/locale/rendering content itself is not an ADR-029 disposition.]

**Firmness: FLEXIBLE**

**Added:** 2026-03-27 (manual testing)

The container ships with UTF-8 locale (`LANG=C.UTF-8`), `TERM=xterm-256color`, and a `tmux.conf` that enables true color, UTF-8 overrides, and synchronized output (DEC Mode 2026). This makes Claude Code's TUI render correctly inside tmux in the container.

**Rationale:** Claude Code's TUI uses box-drawing characters, 24-bit color, and emits 4,000-6,700 scroll events/sec during streaming. Without proper terminal settings, the TUI renders as garbled text with severe flickering. The fixes are: (1) UTF-8 locale so Unicode renders correctly, (2) `tmux-256color` terminal type so tmux advertises correct capabilities, (3) RGB terminal feature for true color passthrough, (4) synchronized output so tmux batches rapid scroll events into atomic redraws.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **tmux.conf + locale in image** | Works out of the box, no user config | Opinionated tmux config |
| Document manual setup | No image changes | Poor UX, users won't do it |
| Replace tmux with zellij | Better modern TUI support | Less mature, not yet supported by Claude Code |
| Build tmux from source | Full sync support guaranteed | Adds build complexity, larger image |

**What would invalidate this:** Claude Code stops relying on DEC 2026 for flicker-free rendering (e.g., ships its own frame batching). Or Claude Code ships a built-in terminal multiplexer, making tmux unnecessary.

### D17: Mount host skills and commands read-only

> [ADR-029 D6: EVOLVED (mount mechanics only) — the read-only `.rc-context/` staging pattern re-implements on msb mount syntax; the security posture and rationale are unaffected. Scoped macOS/HVF per ADR-029 D6 until Linux/KVM reconfirmation.]

**Firmness: FLEXIBLE**

**Added:** 2026-04-13 | **Revised:** 2026-04-14

Mount `~/.claude/skills/` and `~/.claude/commands/` from the host into the
container read-only. This gives the agent inside the container access to the
same Claude Code skills and slash commands as the host user.

**Mount path:** `rc` mounts to `/home/agent/.rc-context/skills` and
`/home/agent/.rc-context/commands` (the `.rc-context/` staging pattern used
for all host context files). `init-rip-cage.sh` symlinks these to
`~/.claude/skills` and `~/.claude/commands` so Claude Code finds them at the
expected path. Dockerfile pre-creates `~/.claude/` with agent ownership.
The `:ro` flag is invariant.

**Symlink handling:** Skills that are symlinks on the host (e.g., pointing to
`~/code/mapular/platform/skills/send-it/`) will appear as broken symlinks inside
the container. `skill-server.py` (D18) handles this gracefully at read time
(skips broken symlinks with a stderr log). Full symlink resolution at mount time
is a follow-on improvement.

**Rationale:** Skills and commands are user-authored instruction sets (markdown
files, scripts). Without this mount the agent sees an unknown skill error.
The `:ro` flag preserves the safety-stack model: the container can execute
skill logic but cannot modify the host's skill definitions.

**Security posture:** Skills can contain arbitrary instruction text and may
reference shell scripts. However, the mount is read-only, user-authored (same
trust level as CLAUDE.md), and the agent already has full workspace access.
This is distinct from D8 (`.env` mounting refused) because `.env` files contain
secrets with external blast radius; skills contain agent instructions with no
new secret exposure.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Read-only bind mount (direct or via .rc-context)** | No secret exposure, live updates from host | Skills with host-absolute paths (e.g. Python venvs) won't work in container |
| Copy into image at build time | No runtime mount needed | Skills change frequently, would require constant rebuilds |
| Mount `~/.claude/` wholesale | Simpler single mount | Conflicts with init script managing settings.json, projects/, sessions/ |
| No skills support | Simplest | Agent loses access to all user skills |

**What would invalidate this:** Skills contain secrets or sensitive data that
should not be exposed inside the container. In that case, introduce a skills
allowlist in `rc.conf`.

### D18: Skill discovery mechanism in containers

> [ADR-029 D6: EVOLVED (mount mechanics only) — `skill-server.py` and the MCP-shim discovery mechanism are runtime-agnostic (they run in-guest regardless of container vs microVM); only the underlying `.rc-context/` mount mechanics (D17) re-bind. Not otherwise affected by the migration.]

**Firmness: FLEXIBLE**

**Added:** 2026-04-14
**Design:** [Skills in Containers](../../history/2026-04-14-skills-in-containers-design.md)

Skills mounted on disk are not automatically discovered by Claude Code — the
`ms` (meta-skill) MCP server is the required discovery mechanism (confirmed by
Spike 1, see design doc). `ms` is macOS arm64 only and not publicly released as
of 2026-04-14 — it cannot be installed in the container image.

**Decision:** Ship a minimal Python MCP server (`skill-server.py`) in the image
— stdlib only, no pip dependencies. Python3 is already pre-installed. Implements
`list` and `load`/`show` (the tools Claude Code needs), with scan-once startup
caching. Stubs all other tools as empty-success. Registered in `settings.json`
as `mcpServers.meta-skill` with `command: python3`.

**Implementation notes:**
- Stderr for all debug logging (stdout is the protocol channel)
- ANSI sanitization for SKILL.md content in `show`/`load` responses (escape codes corrupt JSON)
- Scan-once startup caching (build in-memory index, serve from memory)
- Broken symlink detection via `path.is_file()` — `Path.resolve()` does not raise on Python 3.11
- Crash resilience: top-level try/except in main loop, log and continue; exit only on stdin EOF/SIGTERM
- JSON parse errors on stdin are logged and skipped, never crash the server
- Wire format matches `ms` exactly (response format probed 2026-04-14; see design doc §"ms Wire Format")

**settings.json merge gap:** The init-time overwrite means project-level `mcpServers`
entries are lost. Pre-existing limitation, out of scope for this decision.

**Upgrade path:** When `ms` publishes Linux binaries, add the binary to the
Dockerfile and swap `command`/`args` in `settings.json` (`python3
skill-server.py` → `/usr/local/bin/ms mcp serve`). The server name stays
identical. Scope: one Dockerfile addition plus two settings.json field changes.

**Rationale:** `ms` adds semantic search, ranking, and quality scoring on top
of basic skill file loading. These UX features have no value for agents inside
containers that invoke skills by exact name. A minimal implementation is
sufficient and forward-compatible.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Minimal Python MCP server** | Self-contained, no host dependency, clean upgrade path | Maintains a skill loading shim until `ms` goes public |
| Native filesystem discovery | Zero new components | Confirmed not to work (Spike 1 failed — Claude Code requires MCP) |
| Skills-to-Commands conversion | Zero MCP infrastructure; commands work via native discovery | Loses progressive disclosure; context bloat with 50+ skills; no `/skill-name` invocation |
| Host MCP forwarding (`--mcp-config`) | No in-container server | Couples to running host process; breaks CI/headless |
| Mount `ms` binary from host | Works immediately on macOS | macOS-only, hidden host coupling, not portable |
| Build `ms` from source | Self-contained image | `anthropics/ms` repo is private |
| Wait for `ms` Linux releases | No new code | Skills broken in containers until then (unacceptable) |

**What would invalidate this:** `ms` publishes a Linux binary via GitHub
releases. At that point, add it to the Dockerfile (same pattern as DCG) and
replace the Python server command in `settings.json`.

### D19: Mount host agent definitions read-only

> [ADR-029 D6: EVOLVED (mount mechanics only) — same disposition as D17: the `.rc-context/` mount pattern re-implements on msb mount syntax; security posture and rationale unaffected. Scoped macOS/HVF per ADR-029 D6 until Linux/KVM reconfirmation.]

**Firmness: FLEXIBLE**

**Added:** 2026-04-14
**Design:** [Agents in Containers](../../history/2026-04-14-agents-in-containers-design.md)

Mount `~/.claude/agents/` from the host into the container read-only, using
the same `.rc-context/` staging pattern as D17 (skills and commands). This
gives agents inside the container access to the same custom subagent types
(`implementer`, `reviewer`, `code-reviewer`, etc.) as the host user.

**Mount path:** `rc` mounts to `/home/agent/.rc-context/agents`. `init-rip-cage.sh`
symlinks this to `~/.claude/agents` so Claude Code finds agent definitions at
the expected path. The `:ro` flag is invariant.

**Symlink handling:** Agent definitions that are symlinks on the host (all six
current definitions point into `mapular-platform/.claude/agents/`) require
their symlink-target parent directory to also be bind-mounted. The existing
`_collect_symlink_parents` function in `rc` handles this — extend it to
include the `agents` directory.

**Rationale:** Without this mount, `Agent(subagent_type: "implementer")` silently
degrades to the generic built-in `Agent`. The degradation is invisible — no
error, just lost behavioral specialization. This is a high-cost silent failure
for the multi-agent architecture (ADR-006).

**Security posture:** Agent definitions are `.md` instruction files — behavioral
prompts, not credentials. Mounting `mapular-platform/.claude/agents/` does not
expose the repo root, `.env` files, or any secrets. Risk profile is identical
to D17 (skills). See [design doc §Security Analysis](../../history/2026-04-14-agents-in-containers-design.md).

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Read-only bind mount via .rc-context** | Same pattern as skills, no new infrastructure | Requires spike to confirm filesystem discovery works (see D20) |
| Mount `~/.claude/` wholesale | Single mount | Conflicts with init-time settings management |
| Per-container agents allowlist | Finer-grained exposure control | Extra config burden; low-risk content doesn't warrant it |
| No agent mounting | Simplest | Silent degradation from specialized → generic agent types |

**What would invalidate this:** Agent definitions contain sensitive instructions
that should not be visible across projects. In that case, introduce an
`agents_allowlist` in `rc.conf` (same pattern proposed for skills in D17).

### D20: Agent definition discovery mechanism

> [ADR-029: UNTOUCHED — filesystem-scanning discovery is runtime-agnostic; the msb migration does not bear on this decision.]

**Firmness: EXPLORATORY**

**Added:** 2026-04-14
**Design:** [Agents in Containers §Discovery Mechanism](../../history/2026-04-14-agents-in-containers-design.md)

The discovery mechanism for agent definitions is unknown as of 2026-04-14.
Skills require an MCP server (D18, Spike 1 confirmed). Whether agents use
filesystem discovery or also require MCP is unconfirmed.

**Working hypothesis:** Agent definitions are discovered via direct filesystem
scanning of `~/.claude/agents/` — not via the `ms` MCP server. Rationale: the
`Agent` tool's `subagent_type` parameter is resolved at tool-call time (not at
session startup like skills), making a filesystem lookup more likely than a
pre-built registry.

**Decision:** Attempt filesystem-only mount (D19) first. Run spike inside a
container: mount agents, call `Agent(subagent_type: "implementer")`, verify
the agent respects implementer instructions.

- **If spike passes:** Filesystem discovery confirmed. D20 is closed — no MCP
  shim needed.
- **If spike fails:** Extend `skill-server.py` to also serve agent definitions,
  or wait for `ms` to publish a Linux binary that handles both.

**Rationale:** Proven-first approach avoids building MCP infrastructure that
may be unnecessary. The spike is low-cost (single container run, one tool call).

**What would invalidate this:** Spike confirms agents also require MCP, or a
future Claude Code version changes the discovery mechanism.

## Related

- [Rip Cage Design](../2026-03-25-rip-cage-design.md) — full design document
- Approval Agent (separate project) — complementary approach (semantic evaluation); future flywheel tool
- [ADR-024 Prompt-Injection Threat Model](ADR-024-prompt-injection-threat-model.md) — expands the threat model the D5 bypassPermissions+hooks framing rests on; "accident" now includes a non-adversarial agent following injected hostile instructions
- [ADR-026 Containment + Delegated Mediation](ADR-026-containment-mediation-identity.md) — the network-composition extension of the container-as-boundary identity: D5's boundary holds *inward* (containment); content mediation (L7 policy, credential injection) is delegated *outward* to a composed mediator. The container stays self-contained for containment; composition is opt-in.
- [AA Design v2](../2026-03-23-approval-agent-design-v2.md) — the guardrails that may run inside containers in Phase 3
- [ACFS](https://github.com/Dicklesworthstone/agentic_coding_flywheel_setup) — Jeffrey Emanuel's flywheel, inspiration for VPS-based approach
- [Claude Code Permission Modes](https://code.claude.com/docs/en/permission-modes) — official docs; we use `bypassPermissions` (was auto mode, amended 2026-04-02)
- [Claude Code Devcontainer](https://code.claude.com/docs/en/devcontainer) — Anthropic's reference devcontainer setup
- [CAAM](https://github.com/Dicklesworthstone/coding_agent_account_manager) — credential manager for multi-account Claude Code; Phase 3 reference for multi-agent credential pooling
- [Worktree Git Mount Design](../2026-04-02-worktree-git-mount-design.md) — transparent git worktree support in containers
- [Review Fixes Design](../2026-03-26-rip-cage-review-fixes.md) — fixes from 3-pass competitive review
- [CLI UX + TUI Rendering Design](../2026-03-27-cli-ux-and-tui-rendering.md) — container self-detection, auto-select, tmux respawn, TUI fixes
- **Competitive landscape:** [ClaudeCage](https://github.com/PACHAKUTlQ/ClaudeCage), [ClaudeBox](https://github.com/RchGrav/claudebox), [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/), [Trail of Bits devcontainer](https://github.com/trailofbits/claude-code-devcontainer), [Spritz](https://github.com/textcortex/spritz)

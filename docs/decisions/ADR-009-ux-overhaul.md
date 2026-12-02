# ADR-009: UX Overhaul

**Status:** Proposed (revised 2026-12-02 — D5 reader split)
**Date:** 2026-04-13
**Design:** [UX Overhaul](../2026-04-13-ux-overhaul-design.md)
**Related:** [ADR-008](ADR-008-open-source-publication.md) (open-source publication), [ADR-003](ADR-003-agent-friendly-cli.md) (agent-friendly CLI)

## Context

Rip-cage v0.1.0 is published and functional. CI passes, the safety stack works, and the repo is public. But the first-user experience has unnecessary friction:

- The quickstart requires 3 commands (`build`, export env, `up`) before anything works
- The README front-loads 9 commands, devcontainer setup, auth internals, and safety stack details
- 12 test scripts clutter the repo root alongside core files
- Documentation is duplicated across README, CLAUDE.md, and AGENTS.md
- The positioning ("Docker-based sandbox for running Claude Code agents safely") is generic — it doesn't answer *when* or *why*

The actual usage pattern for the primary user is: `rc up .` → Claude works → `Ctrl-B d` to detach. Everything else is secondary.

## Decisions

### D1: Harm-reduction positioning

**Firmness: FIRM**

The pitch is: "Running Claude Code with `--dangerously-skip-permissions` is never safe. Rip cage doesn't change that. But many of us do it anyway. If that's you, at least put your Claude in a cage."

Do NOT claim rip-cage makes agents "safe." It limits blast radius. The framing is honest harm reduction, not false promises.

**Rationale:** Users running `--dangerously-skip-permissions` know they're taking a risk. Patronizing them with safety theater loses trust. Acknowledging the risk and offering mitigation earns it. This also sets correct expectations — rip-cage is defense-in-depth, not a guarantee.

**What would invalidate this:** If rip-cage achieves formal sandboxing guarantees (e.g., verified container isolation with no escape vectors). Currently it's a practical safety net, not a formal sandbox.

### D2: Auto-build on first `rc up`

**Firmness: FIRM**

When `rc up` doesn't find the `rip-cage:latest` image, it calls `cmd_build` automatically instead of exiting with an error. The message says: "Building rip-cage image (first run only, takes a few minutes)..."

`rc build` remains available for explicit rebuilds (after Dockerfile changes, etc.).

**Rationale:** Eliminating `rc build` from the quickstart removes one step and ~5 minutes of "is this even going to work?" uncertainty. The build only happens once. Users who clone and immediately `rc up .` should get a working cage.

**Alternatives considered:**

| Approach | Pros | Cons |
|----------|------|------|
| **Auto-build** | Zero-step quickstart, simple | First `rc up` takes 5-10 min silently |
| **Auto-pull from GHCR** | Fast first run (~30s) | Requires GHCR infra, version pinning |
| **Keep explicit build** | User knows what's happening | Extra step, first-time friction |

Auto-pull (ADR-008 D6) is a future optimization. Auto-build is the simple immediate fix.

**What would invalidate this:** If auto-build causes confusion (users not realizing a long build is happening). Mitigated by clear progress output from `docker build`.

### D3: README as focused landing page

**Firmness: FIRM**

The README contains only:
1. One-paragraph harm-reduction pitch
2. Quick start (prerequisites, install, one-command use)
3. "What does the cage do?" (concrete blocked-command examples = aha moment)
4. Worktree workflow (power-user story)
5. Contributing/License links

Everything else lives in `docs/reference/`:
- `docs/reference/cli-reference.md` — full command reference, flags, JSON output
- `docs/reference/auth.md` — OAuth, Keychain, Linux, API key fallback
- `docs/reference/safety-stack.md` — hook config, allowlists, denied commands
- `docs/reference/devcontainer.md` — VS Code setup via `rc init`
- `docs/reference/whats-in-the-box.md` — tools table, Dockerfile architecture

**Rationale:** The README is the first thing people see. It should answer "what is this and how do I try it" in 30 seconds. Detailed reference material belongs one click away, not on the front page. GitHub renders links to docs/ as clickable — there's no discovery penalty.

**What would invalidate this:** If docs/ becomes a graveyard that nobody maintains. Mitigated by keeping docs minimal and linked from README.

**Reconciled in place 2026-09-17 — [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D1** (`rip-cage-ely4.14`, ruled by `brain:rip-cage`): the *intent* holds — a focused landing page with reference one click away — and the two enumerations above are no longer the literal contract. The README additionally carries the two-column "what msb provides / what rip-cage adds" table and the isolation-ladder placement, which [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D1 (later, more specific, FIRM) requires permanently; the worktree-workflow section is gone with the pre-distribution roadmap; and the `docs/reference/` set is whatever `docs/reference/README.md` indexes (`devcontainer.md` was deleted with the VS Code path, `rip-cage-kt25`). Where the two lists and ADR-031 D1 differ, ADR-031 D1 governs.

### D4: Tests move to `tests/`

**Firmness: FIRM**

All 14 test files (13 `test-*.sh` scripts + `test_skill_server.py`) move to `tests/`. Update `Dockerfile` (COPY source paths for 2 test files), `Makefile`, CI workflow, and CONTRIBUTING.md accordingly.

**Rationale:** The repo root currently has 34 items. 14 are tests. Moving them to `tests/` reduces root items to ~20 and gives a cleaner first impression on GitHub. This is standard project layout.

**What would invalidate this:** Nothing — this is pure organization, no behavior change.

### D5: CLAUDE.md and AGENTS.md deduplication

**Firmness: FLEXIBLE**

**AGENTS.md is for contributors:** architecture, philosophy, gotchas, testing
and project task tracking. **CLAUDE.md is exactly `@AGENTS.md`**, with no second
instruction body.

**Agents using rc get caller rules at the surfaces they already read:** the
existing `cage-ops`, `cage-config` and `cage-image` skills,
`docs/reference/cli-reference.md`, and `rc --help`. Each rule has one home;
other surfaces cite it. No pointer skill. Keep the deleted-verb successor
table solely in `cage-ops`.

**Rationale:** The human's 2026-12-02 option-B ruling (`rip-cage-ylwn`)
separates readers, not harness filenames. A caller in another project should
not need rip-cage's contributor context to operate a cage; a contributor
should not load a duplicate file for Claude. This evolves [ADR-003 D4](ADR-003-agent-friendly-cli.md#d4-agent-context-by-reader)
in the same change.

**Alternatives considered:**

| Approach | Warrant |
|---|---|
| **One contributor source; existing caller surfaces** | direct: `rip-cage-ylwn` records the approved option B; the three cage skills already serve callers. |
| Keep CLAUDE.md for contributors and AGENTS.md for callers | reasoned: harness filename chooses the audience accidentally and loads different instructions for the same contributor task. |
| Merge both audiences into AGENTS.md | reasoned: deduplicates harness files but leaves caller guidance in the wrong discovery channel. |

**What would invalidate this:** A required caller rule cannot be found through
the installed cage skills, CLI reference or help without opening the
contributor instruction file.

### D6: Human commands vs agent commands

**Firmness: FLEXIBLE**

The README quickstart shows humans exactly two interactions: `rc up .` and `Ctrl-B d`. Container management commands (`ls`, `attach`, `down`, `destroy`) appear in `docs/reference/cli-reference.md`, not the quickstart.

Agent-facing features follow D5's caller surfaces: the cage skills,
`docs/reference/cli-reference.md` and `rc --help`.

`rc --help` remains comprehensive for both audiences.

**Rationale:** Humans need one command to start and one keystroke to leave. Showing 9 commands upfront creates the impression that rip-cage is complex. It isn't — the complexity is in the safety stack, not the UX.

**What would invalidate this:** If users frequently need `destroy` or `ls` in normal flow. Current evidence: the primary user never uses these manually — agents handle container lifecycle.

### D7: Zero-config first run via `rc.conf` auto-generation

**RETIRED in place 2026-09-15 — [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D3** (human-ratified in-pane, `rip-cage-ely4` sittings 1–2, 2026-09-14/15): the first-run **interactive prompt is deleted**, and `rc.conf` is deleted with the rip-cage config schema ([ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D2). The reason is the one this project's philosophy already states: **agent-first means no prompts.** A TTY dialog on first run is exactly the shape that forces human intervention on a legitimate operation, which defeats the point of a cage an operator can walk away from. Zero-config-first-run as a *goal* is honored differently and better — the `cage-config` skill writes a working project config from a shipped template, so the first run has a config rather than being asked to invent one. **D1 (harm-reduction positioning) is honored, not retired**; [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D1 restates it as crediting msb by name for the isolation rip-cage does not itself provide.

**Firmness: FIRM**

When `RC_ALLOWED_ROOTS` is unset and stdin is a TTY, prompt the user once:

```
rip-cage: no allowed roots configured.
Allow projects under [$HOME]: 
```

Default is `$HOME`. User confirms or types a narrower path. Written to
`~/.config/rip-cage/rc.conf`. Operation continues immediately. One-time only.

When stdin is not a TTY (agent, pipe, `--output json`): auto-allow only the exact
requested path (minimum grant), warn to stderr, do not write config.

See [zero-config first-run design](../../docs/2026-04-13-zero-config-first-run-design.md).

**Rationale:** The remaining first-run step after D2 (auto-build) is `RC_ALLOWED_ROOTS`
configuration. The interactive prompt removes it without weakening the security model:
humans get a guided one-time setup; agents get minimum-grant access unless they've
configured `RC_ALLOWED_ROOTS` explicitly (which they should). The allowlist model
(ADR-003 D3) is preserved — this only changes the "unset" default behavior.

**Alternatives considered:**

| Approach | Pros | Cons |
|----------|------|------|
| **Interactive prompt (current)** | User makes explicit choice; rc.conf written once | Adds TTY detection code path |
| Silent default to `$HOME` | Simpler code | No user awareness; `rc.conf` never created |
| Keep "must be explicit" | Maximum strictness | Blocks every new user; no practical security gain |
| Homebrew tap | Eliminates clone+symlink too | Requires versioned releases first |

**What would invalidate this:** If the interactive prompt causes confusion (users not
understanding what "allowed roots" means). Mitigated by the prompt phrasing ("Allow
projects under") which conveys meaning without requiring prior knowledge of the term.

## Deferred

- **GHCR auto-pull** — Pull pre-built image instead of building locally. Depends on GHCR infra being stable (ADR-008 D6). Auto-build is the bridge.
- **Homebrew tap** — Would eliminate the clone+symlink install step entirely. Requires versioned releases working first.

## canonical_refs

- [ADR-003](ADR-003-agent-friendly-cli.md) D4 — agent context by reader.
- [ADR-008](ADR-008-open-source-publication.md) D6 — publication and image distribution.
- [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D1/D2/D3 — distribution identity, native config and six verbs.
- `rip-cage-ylwn` — human's 2026-12-02 reader-split ruling and rule-fate audit.

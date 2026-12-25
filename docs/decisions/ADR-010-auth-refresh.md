# ADR-010: Credential Hot-Swap via `rc auth refresh`

**Status:** Retired in place (2026-09-28, `rip-cage-ely4.7.17`, landed at `fe2fd73`) — prior: Proposed

> **Retired, 2026-09-28 ([ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D1/D3, `rip-cage-ely4.7.17`).** The Claude login now reaches the cage only through msb `--secret`, from a long-lived `claude setup-token` value in the host secrets file. There is nothing left to hot-swap: the keychain extraction (D2), the in-place credentials-file write (D4) and `rc auth refresh` (D1) are deleted, with no possession fallback. `rc auth` survives as a no-prompt check of that secrets file, re-warranted under ADR-031 D3. Switching accounts is replacing the file and `rc up --replace`. Everything below is the historical record.

> *(Historical — superseded by the 2026-09-28 retirement above.)* **Migration status (ADR-029, 2026-07-10):** This ADR is evolved by [ADR-029](ADR-029-msb-migration.md) D5 — the refresh target shifts under credential non-possession, and D4's own invalidation predicate fires (a different file-sharing backend). **The msb cutover has landed (S1-S14, branch `wave/s13-docs` off `msb-cutover`) — this ADR is NOT retired.** `rc auth refresh` and the keychain-extraction/in-place-write mechanism it describes remain **current, shipped behavior** for the default (`auth.credential_mounts: real`) possession-mode posture — msb didn't change how Claude's own OAuth token reaches the cage by default, only what an *opt-in* non-possession posture looks like (D5). See [ADR-029](ADR-029-msb-migration.md) for the migration decisions.

**Date:** 2026-04-14
**Design:** [Auth Refresh](../2026-04-14-auth-refresh-design.md)
**Related:** [ADR-009](ADR-009-ux-overhaul.md) (UX overhaul — auth docs), [ADR-003](ADR-003-agent-friendly-cli.md) (agent-friendly CLI)

## Context

Rip-cage bind-mounts `~/.claude/.credentials.json` read-write into containers. This file is extracted from the macOS Keychain during `rc up`. When a user switches accounts or refreshes auth on the host, the Keychain updates but the file does not — containers see stale credentials.

The current workaround is `rc destroy` + `rc up`, which destroys the Claude Code session (conversation history, context). This is disproportionate — the credentials file just needs re-extracting from the Keychain, and the bind mount propagates the update to all running containers instantly *provided the file's inode is preserved* — see D4.

## Decisions

### D1: `rc auth refresh` command

**RETIRED 2026-09-28 per [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D1/D3 (`rip-cage-ely4.7.17`, `fe2fd73`):** `rc auth refresh` is deleted with the possession path it refreshed; see the Status note. The 2026-09-15 disposition below is superseded in place.

**HONORED, not evolved — 2026-09-15, [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D3** (human-ratified in-pane, `rip-cage-ely4` sittings 1–2, 2026-09-14/15): `rc auth` **survives the thinning to six verbs, on function.** It was reviewed against [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D3's rule — a verb exists only where plain shell plus a skill cannot do the job identically every run — and passes on both legs: reaching the macOS keychain is not a shell one-liner, and re-applying a refreshed token to an **existing** cage without recreating it by hand is a distinct action an unattended agent needs. The alternative of folding it into `rc doctor` was considered and rejected: `doctor` is diagnostic, and hiding a mutating operation inside a read-only-sounding verb is the wrong seam. The **target** of the refresh still shifts under non-possession per [ADR-029](ADR-029-msb-migration.md) D5 — that earlier evolution is unchanged by this one.

> [ADR-029 D5: EVOLVED — under credential non-possession, the refresh *target* shifts: rather than re-extracting into a file the guest possesses, the natural target becomes the host-side secret store feeding msb `--secret`, refreshed via `msb modify --secret` (proven as a live-rotation primitive). This is an EXPLORATORY direction only — capture, not build-on-pull; the possession-mode fallback (real credentials mounted, per-tool per ADR-026 D7) keeps this decision's file-refresh path, with D4's inode semantics needing re-verification on msb virtiofs (see D4's disposition).] *(Historical as of 2026-11-03: that possession-mode fallback is gone. ADR-031 D1 left no credentials-file mount for claude, and ADR-019 D1 retired pi's `auth.json` mount (rip-cage-3w82). Every credential now rides msb `--secret`; docs/reference/auth.md holds the current shape.)*

**Firmness: FIRM**

Add `rc auth refresh` that re-extracts OAuth credentials from the macOS Keychain to `~/.claude/.credentials.json`. The bind mount propagates the update to all running containers immediately — no restart or destroy needed.

```bash
rc auth refresh   # re-extract credentials from keychain → file → all running containers see it
```

On Linux (no Keychain), print a message directing the user to update `~/.claude/.credentials.json` directly.

**Rationale:** Destroying a container just to refresh credentials loses the Claude Code session, which is expensive (context, conversation history). The credentials file is already bind-mounted read-write, so the infrastructure for live updates exists — users just need a command to trigger the keychain re-extraction instead of remembering the `security find-generic-password -s "Claude Code-credentials" -w > ~/.claude/.credentials.json` incantation.

**Alternatives considered:**

| Approach | Pros | Cons |
|----------|------|------|
| **`rc auth refresh`** | Simple, no restart, preserves session | New command to learn |
| **Inotify/fswatch on keychain** | Fully automatic | Complex, platform-specific, brittle |
| **Document the `security` command** | No code change | User must remember macOS-specific incantation |
| **`rc destroy` + `rc up`** | Already works | Destroys session history — the whole problem |

**What would invalidate this:** If Claude Code changes to auto-refresh the credentials file on the host when `/login` runs (making the bind-mounted file always current). Currently `/login` updates the Keychain but not the file.

### D2: Extract `_extract_credentials` helper (dedup)

**Firmness: FIRM**

Extract the existing inline keychain-to-file logic from `cmd_up` into a shared `_extract_credentials` helper. Both `cmd_up` and `cmd_auth_refresh` call it. No behavior change to `cmd_up`.

**Rationale:** The extraction logic is ~15 lines. Duplicating it would be a maintenance liability. The helper also future-proofs for `rc auth status`, `rc auth clear`, etc.

### D3: `auth` as a command namespace

**Firmness: FLEXIBLE**

Route `rc auth <subcommand>` through `cmd_auth`. Initially only `refresh` is implemented. This leaves room for future subcommands (`status`, `clear`, `check`) without CLI breaking changes.

**Rationale:** `rc auth-refresh` (hyphenated top-level) would work but doesn't compose. `rc auth refresh` is more natural and extensible.

**What would invalidate this:** If no other `auth` subcommands ever materialize. Low cost either way — the namespace routing is ~5 lines.

### D4: Write credentials in place (preserve inode)

> [ADR-029: RE-VERIFY (own predicate fired) — this decision's own "What would invalidate this" clause named the trigger precisely: "a future Docker Desktop release using a different file-sharing backend." msb's virtiofs guest/host share IS a different file-sharing backend than Docker/OrbStack's bind-mount mechanism (even where both happen to be named "virtiofs" — the implementation context differs: a microVM's virtiofs share vs. Docker Desktop's VM-to-container passthrough). The predicate fires, but the honest disposition is **re-verify, not "safe again"**: whether msb virtiofs tracks by inode or by path is unconfirmed, so neither the truncate-in-place pattern here nor a return to atomic-rename can be assumed correct until measured. The `rip-cage-rx8` truncate-not-mv recipe (used elsewhere, e.g. ADR-022 D6's `rc reload` cache rewrite) inherits the same open question. Scoped macOS/HVF per ADR-029 D6 until Linux/KVM reconfirmation. **Linux/KVM measurement (2026-12-24, `rip-cage-9mbw`; Linux 7.2.15 x86_64, msb 0.8.5, alpine guest):** a single-file mount follows a host rename-replace. A running guest read the new content within 50 ms of each of three `mv`-over replacements, and still had it after a stop and start; `ro` and `rw` mounts both follow. macOS/HVF is still unmeasured, so the re-verify stays open there; the decision below is unchanged.]

**Firmness: FIRM**

`_extract_credentials` must write `~/.claude/.credentials.json` **in place** (truncate + write the existing file) rather than via atomic rename (`mv tmp target`). The credential extraction flow:

```
( umask 077; : > "$target" )   # create with 600 perms if absent — no-op if exists
cat "$creds_tmp" > "$target"   # truncate-and-write: preserves the original inode
chmod 600 "$target"            # belt-and-suspenders perms enforcement
```

**Rationale:** Docker's single-file bind mount on macOS (Docker Desktop and OrbStack alike) tracks the *inode* of the source file at `docker run` time, not the path. `mv tmp target` is an atomic rename that allocates a new inode and unlinks the old one — instantly invalidating the bind mount in every already-running container. Symptom: `stat` returns `ENOENT` inside the container, `ls -la` shows `-?????????`, Claude Code reports "Not logged in - please run /login" even after `rc auth refresh`. Truncate-and-write keeps the inode stable, so live containers see the new content immediately via the existing bind mount — which is the entire premise of this ADR.

The trade-off is a sub-millisecond non-atomic write window for a ~1 KB JSON file read infrequently by Claude. Acceptable: a partial read fails fast and Claude retries on the next API call.

**Validation:** With the fix, on macOS `stat -f %i ~/.claude/.credentials.json` returns the same inode before and after `rc auth refresh`, and running containers' bind-mounted view of the file updates in lockstep (matching `mtime`, new token contents readable). With `mv`, the host inode changes and every pre-existing container's mount goes stale at that instant.

**What would invalidate this:** If Docker's macOS bind-mount semantics change to track by path rather than inode (e.g., a future Docker Desktop release using a different file-sharing backend), the atomic-rename pattern would become safe again. Unlikely soon; the inode-tracking behavior is consistent across Docker Desktop's `gRPC FUSE`/`virtiofs` modes and OrbStack as of 2026-05.

## Deferred

- **`rc auth status`** — Show current credential state (valid/expired/missing), which account, expiry time. Useful but not blocking.
- **`rc auth clear`** — Remove cached credentials file. Edge case cleanup.
- **Auto-refresh on token expiry** — Detect expired token inside container and auto-trigger refresh. Complex (needs host-side daemon or polling).

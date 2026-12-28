# What do bd's hooks do on this machine, and what breaks without them?

2026-12-28 · light · caller: brain:rip-cage (`rip-cage-3vf9`) · feeds the human's keep-or-remove call. Nothing was changed: every removal below is a proposal.

Repos A to D are private projects whose names are left out because this repo is public; `brain:rip-cage` has the key.

Terms: a **git hook** is a script git runs by itself on commit, merge, push or checkout. An **agent hook** is a command Claude Code or Codex runs by itself, for example at session start. **Dolt** is bd's database. The **JSONL file** (`.beads/issues.jsonl`) is the text copy of the beads that travels in git.

## Answer

**bd's git hooks can go, after two fixes.** In every repo here that has bd git hooks and a Dolt remote set (switch-desk, dotpi, switch-berlin, repo A), bd's part of all five hooks does no useful work [1]. In repos without a remote, one behaviour is real: after a pull or a branch switch, bd reads the JSONL file into its database [1].

**Fix 1: our own sync scripts can lose a pulled bead change.** If you pull a changed bead and then write any bead, the next session start skips the import, and the session-end export overwrites the pulled change and commits that [5][6]. bd's after-pull import hides this in repos without a remote. **Repos with a remote have the problem today, hooks or not** [6]. Importing just before the export fixed it in a test [6].

**Fix 2: switch-berlin keeps its own lint check inside bd's `pre-commit` file.** Uninstalling bd's hooks there would switch that check off without any error [6].

**`BD_NO_HOOKS=1` does not stop the git hooks.** It stops only bd's own `on_create`, `on_update` and `on_close` scripts [2]. With it set, a merge in a test repo still ran bd's import [6].

**Keep our own four agent hooks, with fix 1, and remove the ones `bd init` wrote into each project.** Those project hooks print bd's full text at every session start: 456,122 bytes in rip-cage [6].

## Per hook: git hooks installed by bd

"Runs here" is what git resolves today: about 236 checkouts (worktrees come and go) across 15 repos under `~/code/personal`. 189 of them are switch-desk worktrees that share one hook folder, and 33 are dotpi's.

| Hook | Runs here? | What it does in bd 1.3.4 | What breaks without it | Replacement | Recommend |
|---|---|---|---|---|---|
| `pre-commit` | 13 repos; not dotpi, harness, rip-cage | Exports beads to the JSONL file, only if `export.auto` is on. It is off in every repo checked, so it does nothing | Nothing | `beads-sync-out.sh` exports at session end | **Remove** |
| `prepare-commit-msg` | same 13 | Adds an `Executed-By:` line if `BD_ACTOR` is set. Our seats set `BEADS_ACTOR`, a different name. The five repos checked hold 0 such commits | Nothing | none needed | **Remove** |
| `pre-push` | same 13 | Only runs an older hook saved as `<name>.old`. A search of the main repos found none | Nothing | none needed | **Remove** |
| `post-merge` | 15 repos, including dotpi and harness | Imports the JSONL file after a merge or pull, only when no Dolt remote is set | Repos with a remote: nothing. Without one: a pulled bead change can be lost (fix 1). In practice that means learning and repo B | fix 1, or `bd import` right after a pull | **Remove after fix 1** |
| `post-checkout` | same 13 as `pre-commit` | Same import, on branch switches | As above | As above | **Remove after fix 1** |
| `on_create`, `on_update`, `on_close` | none exist | Any script with that name in `.beads/hooks` runs on each bd write | Nothing | none needed | **Keep off** with `BD_NO_HOOKS=1` |

Eleven repos have the import live, but most cannot lose anything: adhound has no git remote, rc-factory-probe-fixture has no JSONL file, harness and event-gulper have no database here, and five are clones of other people's projects.

Each git-hook run took 53 to 64 ms in a tiny test repo. The code also queues one usage-report event per run [1]; no network traffic was observed or looked for.

There is a safety reason too. The hook folder sits inside the project, so anything able to write there gets code run as you at the next commit. A cage is the obvious example. rip-cage already covers those files read-only; removing the hooks means there is less to cover.

**Must survive:**

- **switch-berlin's lint check**, below bd's section in `.beads/hooks/pre-commit`. It runs `uv run pre-commit run` and blocks the commit on failure. It covers 26 checkouts. No other bd hook file holds extra code.
- dotpi's `.githooks/pre-push` and `.githooks/pre-commit` are custom, not bd's. Only `post-merge` in that folder is bd's.

## Per hook: agent hooks that call bd

| Hook | Where | What it does | What breaks without it | Recommend |
|---|---|---|---|---|
| `beads-sync-in.sh` | global, session start | Imports the JSONL file when it changed. Rebuilds the database if it will not open | Beads from another machine never arrive, and a fresh clone has no database | **Keep, and fix**: it skips the import when the database is newer than the file, even if the file changed |
| `beads-sync-out.sh` | global, session end | Exports beads, then commits that one file. Never pushes | The JSONL file goes stale and other machines miss changes | **Keep, and fix**: import before exporting. Known cost: `[auto]` commits in the last 30 days were 772 in dotpi, 410 in switch-desk, 101 in rip-cage |
| `bd-prime-filtered.sh` | global, session start and before compaction | Prints a short bd reminder (375 bytes in rip-cage) | Agents lose the reminder | **Keep** (cheap) |
| `bd-close-verdict-check.sh` | global, before `bd close` | Warns when a bead closes without a review verdict. Never blocks | The warning disappears | **Keep**; ours, not bd's |
| `bd prime --hook-json` | project `.claude/settings.json` in adhound, repo A, learning, rc-factory-probe-fixture, rip-cage, switch-desk, repo B, repo C | Prints bd's full text, all stored memories included, next to the short version above | Sessions no longer get the repo's stored bd memories: 198 in rip-cage, 18 in repo B, 3 in switch-desk | **Remove**, after moving any memories worth keeping to `mem` |
| `bd prime` (bare) | repo D; switch-berlin, with a custom note appended | Same, at session start and before compaction | switch-berlin: its memory note goes too | **Remove the bd call, keep switch-berlin's note** |
| `bd codex-hook …` (4 events) | project `.codex/hooks.json` in the same eight repos as `bd prime --hook-json` | Same idea for Codex | Codex sessions lose bd's reminder; the global Codex file has no bd hook | **Remove** if Codex is unused; contents not read |

In the session that wrote this report, Claude Code cut the big output to a 2 KB preview and saved the rest to a file. So the cost was noise and a slower start, not 456 KB of context. Other agents may not cut it.

These global hooks run only in Claude Code. A pull from a plain terminal, Codex or Pi gets no session-start import. They also skip linked worktrees.

## Also found: usage reporting is on

This is not a hook, but it bears on the "feels like malware" worry. bd sends the names of commands run, its version and the platform to its makers, and that is on by default [3][4]. `bd metrics` says events are keyed by an ID derived from the machine, and that issues, paths and typed text are never collected. This machine's settings have it on. `bd metrics off` turns it off. **Recommend: off.**

## How removal would go (not run)

1. **Fix the two sync scripts in dotpi first** (fix 1). Worth doing even if every hook stays.
2. **Move switch-berlin's lint check** to a tracked folder such as `.githooks/`, and point `core.hooksPath` there after the uninstall. Confirm it still blocks a bad commit.
3. **Then one repo at a time:** run `bd hooks uninstall`, then `git config beads.role maintainer`. The uninstall also clears that setting, and bd then prints a warning on commands [6].
4. **Commit the deletion** where the hook files are tracked in git: adhound, repo A, learning, rc-factory-probe-fixture, switch-berlin, switch-desk, repo B.
5. **dotpi is safe with the same command in a test copy:** a stand-in custom `pre-push` came through byte-identical, only `post-merge` went, and the hook folder setting stayed [6].
6. **rip-cage and repo C need a plain `git rm`** of `.beads/hooks/`, since git does not look there. `~/.claude/.beads/hooks` is equally unused.
7. **Edit the project agent-hook files** to drop the bd lines.
8. **Stop them coming back:** always use `bd init --skip-hooks --skip-agents`. `bd hooks install`, `bd doctor --fix` and `bd config apply` can also reinstall them. Our session-start repair already passes both flags [5].

Order matters: **remove the git hooks before clearing any repo's `sync.remote`.** That setting is what keeps the after-merge import switched off.

## The July decisions (D2 to D5)

| Decision | Recommend | Why |
|---|---|---|
| D2: delete the unused hook files in rip-cage and `~/.claude` | **Do it** | Git runs neither |
| D3: rip-cage's Dolt remote, or JSONL only | **JSONL only, but only after fix 1** | The Dolt remote was last pushed 2026-10-01; the JSONL file was committed today. Daily syncing already runs on JSONL. Check ADR-007 first |
| D4: leave the active hooks in other repos | **Reverse it: remove** | After fixes 1 and 2. bd's sync part is off in the repos with a remote, and fix 1 covers the rest |
| D5: delete leftovers | **Do it, after a yes** | `.beads/embeddeddolt.preboot-bak` is still there (200 MB); the stray temp file is gone |

## Findings

- With a Dolt remote set, the import in `post-merge` and `post-checkout` returns early — AUTHORITY
  > "if resolveSyncRemote() != "" {" [1]
  > "skipping JSONL import because sync.remote is configured" [1]
- The export in `pre-commit` returns early unless `export.auto` is on — AUTHORITY
  > "if !config.GetBool("export.auto") {" [1]
- Each git-hook run creates a usage event — AUTHORITY
  > "evt := metrics.NewCommandEvent("hooks-run")" [1]
- The switch covers only bd's own scripts — AUTHORITY
  > "BD_NO_HOOKS=1, which is useful for bulk imports, migrations, or" [2]
  > "store = wireStorageDecorators(store, hookRunner, config.GetBool("no-hooks"))" [2]
- Usage reporting is on by default — AUTHORITY
  > "which commands get run, plus the bd version and OS platform." [3]
  > "v.SetDefault("metrics.disabled", false)" [4]
- Session start skips the import when the file is not newer than the database — AUTHORITY
  > "if [ -n "$store_mtime" ] && [ "$jsonl_mtime" -le "$store_mtime" ]; then" [5]
- Our session-start hook imports, and repairs without reinstalling hooks — AUTHORITY
  > "bd import .beads/issues.jsonl" [5]
  > "--non-interactive --skip-hooks --skip-agents" [5]
- Tests in a throwaway repo, bd 1.3.4, separate home folder [6]:
  - `on_create` fired once without the switch, and not again with `BD_NO_HOOKS=1`.
  - `BD_NO_HOOKS=1 git merge` changed a bead's title from `one` to `one-from-branch`: the import ran.
  - With `sync.remote` set, a merge carrying a newer title left the bead unchanged.
  - Pulled-change loss, using the real sync scripts. Steps: pull a changed bead, write another bead, session start, session end. Git hooks kept, no remote: change survived. Git hooks removed: change lost. Remote set, git hooks kept: change lost. Remote set, with `bd import` before the export: both changes survived.
  - Lint-check loss: with a failing check added below bd's section, a commit was blocked. After `bd hooks uninstall` the file remained, the hook folder setting was cleared, and the same commit went through.
  - `BD_NO_HOOKS=1 BD_ACTOR=seat git commit` still added `Executed-By: seat`; `BEADS_ACTOR=seat` added nothing.

## Dissent and counter-arguments

- **For keeping the import hooks:** a pull updates beads at once, from any program, not only Claude Code. That holds only in repos without a Dolt remote, and bd's own code calls this path a fallback for old setups.
  > "Auto-import: legacy compatibility fallback for projects that have not" [4]
- **The import does not overwrite newer beads.** `bd import --help` says older rows are skipped by default. This was read, not tested.

## Corrections to the brief

- rip-cage's hook path does exist here: `/Users/jonatanpi` is a link to `/home/jonatan`. No bd hook runs because that folder, `.git/hooks`, holds only git's samples. The same link means the Mac-style paths in ten other repos **do** run their hooks.
- `sync-memory-in/out.sh` and `bd-prime-with-cm.sh` are now `beads-sync-in/out.sh` and `bd-prime-filtered.sh`.

## Unverified

- Whether a pulled change has really been lost in a live repo. The loss was shown in tests; no history was searched for a case.
- The Mac was not checked; it has its own copies of these settings.
- Whether these git hooks run inside a cage was not checked.
- `bd hooks uninstall` was tested only on small throwaway repos, not on a real one.
- Whether usage events actually left this machine was not checked.
- `export.auto` could not be read through bd in switch-desk because its database was busy; its config file does not set it, and the default is off [4].

## Sources

1. https://github.com/steveyegge/beads@7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde:cmd/bd/hooks.go:1452-1880 — AUTHORITY · bd v1.3.4, the installed build
   fetched via: `curl -sL https://raw.githubusercontent.com/steveyegge/beads/7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde/cmd/bd/hooks.go`
2. https://github.com/steveyegge/beads@7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde:cmd/bd/main.go:1826-1942 — AUTHORITY · bd v1.3.4
   fetched via: `curl -sL https://raw.githubusercontent.com/steveyegge/beads/7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde/cmd/bd/main.go`
3. https://github.com/steveyegge/beads@7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde:cmd/bd/metrics.go:22-38 — AUTHORITY · bd v1.3.4
   fetched via: `curl -sL https://raw.githubusercontent.com/steveyegge/beads/7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde/cmd/bd/metrics.go`
4. https://github.com/steveyegge/beads@7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde:internal/config/config.go:271-338 — AUTHORITY · bd v1.3.4
   fetched via: `curl -sL https://raw.githubusercontent.com/steveyegge/beads/7ef2fd05eb0cd3bdbde051f93cfc14ccf270cdde/internal/config/config.go`
5. Local file `~/.claude/hooks/beads-sync-in.sh` (source in the dotpi repo) — AUTHORITY · read 2026-12-28
   fetched via: `cat ~/.claude/hooks/beads-sync-in.sh`
6. Local measurements and throwaway-repo tests on this machine, 2026-12-28, bd 1.3.4.
   re-check the size with: `bd prime --hook-json | wc -c`

## Citation check

2026-12-28, by a fresh agent that did not write this. All 11 quotes from the first draft were found in their sources with `quote_match.py --code`, inside the cited line ranges for [1] to [4]. It also found fixes 1 and 2 by reading the code; both were then confirmed by the tests in [6]. The one quote added afterwards (the session-start skip) was checked by the author with the same tool.

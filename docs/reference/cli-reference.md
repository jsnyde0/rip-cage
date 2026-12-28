# CLI Reference

`rc` has six verbs. A verb exists only where plain shell plus a skill cannot do the job identically every run ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D3). An unknown verb prints usage and exits 1.

Twelve verbs were deleted in the same pass. Each one's successor — an msb one-liner, a file edit, or nothing — is tabled in the [`cage-ops`](../../.claude/skills/cage-ops/SKILL.md) skill, which is its sole home.

## Commands

| Command | What it does |
|---|---|
| `rc up [path] [options]` | Create or resume the cage for `path` (default `.`), run init, attach |
| `rc build [--file PATH]` | Build the image from one host-side Dockerfile, then load it into msb's cache |
| `rc auth [--conf FILE] [path]` | No-prompt check that every secret the cage config declares has a usable host file (regular, 0600, yours, non-empty, or exported) in a safe secrets directory; resolves the config like `rc up`, and with no project config checks the shipped template's secrets |
| `rc doctor [name]` · `rc doctor --host` | Per-cage diagnostic (labels + live probes) · host daemon/runtime liveness |
| `rc test [name]` | Run the proving suite inside a cage (`--host`, `--e2e`, `--e2e-security` for the other tiers) |
| `rc destroy <name>` | Remove the cage and the named volumes `rc` created for it |

## Global flags

Pass `--output json` when parsing rc output. Coverage is still landing under
`rip-cage-sygz`: if a verb returns prose, read that prose rather than assuming
the flag failed.

| Flag | Description |
|---|---|
| `--output json` | Machine-readable JSON on stdout; human messages go to stderr. Errors carry `error` and `code`. |
| `--dry-run` | Print what would happen instead of doing it (`up`) |
| `--version` / `-V` | Print the version |
| `rc <verb> --help` / `-h` | Print that verb's usage and exit 0. Needs neither Docker nor msb. Always plain text. |

---

## `rc up`

```
rc up [path] [--conf FILE] [--replace] [--no-reload] [--port PORT] [--env-file FILE]
      [--cpus N] [--memory SIZE] [--new] [--session NAME]
```

`path` is the **project directory**, and defaults to `.` (the current directory). It is never a cage name: the cage name is derived from the directory (see [Cage names](#cage-names)).

`rc up` does the things no config file can hold: it checks every secret the config declares, reads each value from `$XDG_CONFIG_HOME/rip-cage/secrets/<NAME>` and exports it for msb's `--secret`, runs the protected-paths check, and then calls `msb create --conf <file>` with the arguments listed in [What `rc up` adds to the `msb create` argv](config.md#what-rc-up-adds-to-the-msb-create-argv). Before any of that it refuses an msb older than 0.8.5, the floor `RC_MSB_MIN_VERSION` in `cli/lib/msb_runtime.sh` (see [auth.md](auth.md#msb-version-floor)); `rc doctor --host` reports the installed version against it. It also refuses unless msb's active backend (`msb context --format json`, `.kind`) is `local`, and when it cannot read it: remote backends are not supported yet; `msb context reset` switches back.

**`rc up` does not need Docker when a published image exists.** It reads the image from msb's cache, which is what cages boot from. The image is the cage config's `image:` (else `RC_IMAGE`, default `rip-cage:latest`). When that is the image `rc build` makes (`RC_IMAGE`) and msb holds it at rc's version, `rc up` boots it with no `docker` installed or the daemon stopped; when msb lacks it, `rc up` provisions it. With Docker running, it pulls or builds through Docker and loads the result into msb. With no Docker, or its daemon stopped, it runs `msb image pull` on the published image for rc's version and names the result `rip-cage:latest` in msb. That download can break in transit many times, so a failed attempt is retried and finished layers are kept: up to `RC_MSB_PULL_ATTEMPTS` (default 60) attempts, `RC_MSB_PULL_RETRY_DELAY` (default 2) seconds apart, one line on stderr per failure. A missing tag, a refused registry or a full disk is not retried. If the pull fails, `rc up` stops before creating anything (JSON code `IMAGE_PULL_FAILED`) and says whether running it again can help; a rerun resumes the download. Without Docker there is no local-build fallback, so with `RIP_CAGE_IMAGE_REGISTRY=""` (build locally) a missing Docker is still an error. When the config names any other image, msb's copy is all `rc up` reads: present, it boots, and a version label that differs from rc's is only a note; absent, `rc up` runs `msb pull` on it (never Docker), and if that fails refuses before creating anything (JSON code `CONFIG_IMAGE_ABSENT`), printing the `msb load` line that loads a locally built image. With no Docker, `rc up` reads the image's boot descriptor from msb's copy (a one-shot `msb run`), so `RC_MULTIPLEXER` and the default multiplexer work as they do with Docker. Each descriptor read is bounded: `RC_DOCKER_READ_TIMEOUT` (default 120s) for Docker, then `RC_MSB_READ_TIMEOUT` (default 60s) for msb. `rc build` always needs Docker.

| Flag | Description |
|---|---|
| `--conf FILE` | The native msb config to launch with. Default `~/.config/rip-cage/projects/<cage>.yaml`; `$RC_CAGE_CONF` sits between the two. Must resolve outside every mount the config declares. |
| `--replace` | Graceful-stop and recreate a **running** cage against the current config. A running cage is never recreated implicitly, because that kills the live session. |
| `--no-reload` | Resume a **stopped** cage as-is rather than converging it on the current config. |
| `--port`, `--env-file`, `--cpus`, `--memory` | Runtime overrides layered onto the config's own values, passed only when given. |
| `--new` / `--session NAME` | Multiplexer session selection; see below. Mutually exclusive (exit 2 if both). |

### Which recreate am I doing?

- A **stopped** cage converges on a plain `rc up` — it is recreated against the current config.
- A **running** cage needs `rc up --replace`, explicitly.

Either way the recreate is cold: it is a fresh kernel boot, not a resumed process tree. **Host mounts and named volumes survive** — so your Claude session resumes, because the cage's `~/.claude/projects/<project key>` and `~/.claude/sessions` are mounts. **The guest's ephemeral rootfs overlay does not** — anything you installed at runtime and never baked into the image is gone.

### The image check on resume

Before it starts an existing cage, `rc up` checks the cage's image against an **expected tag**: `RC_IMAGE` if set, else the cage config's own `image:` line, else `rip-cage:latest`. So a cage built from a composed image resumes on a plain `rc up`, because its config names that image. If the cage was created from an older build of that tag, a stopped cage refuses and a running one warns; both messages name the cage's tag, the expected tag, and which of the three supplied it. `rc up --replace` moves the cage onto the current build.

### The protected-paths refusal

Before any msb call, `rc up` reads `share/rip-cage/protected-paths` — a shipped list of known credential locations — and:

- **refuses to launch** a config that mounts a listed path directly;
- **refuses the same paths through the config's other host-reading keys** — msb's `--conf` also reads host files through `patches[].copy_file.src`, `patches[].copy_dir.src`, `patch_files[]` (a file of patches; its own copy srcs count), `mounts[].disk`, and an `image` that is a host path (`/…`, `./…`, `{bind: …}`, `{disk: …}`). Each src gets the direct-mount test (resolved, case-insensitive); a directory src holding a listed name anywhere below it is refused too, because a copied or attached tree cannot be covered. Relative paths resolve against the config's directory (a `patch_files` entry's against that file's). The refusal names the key and path. `scripts:` carries inline bodies and reads no host file. Measured on msb 0.7.8; a new msb key that reads a host path needs a line in `_protected_paths_conf_host_srcs`;
- **covers** any listed path found inside a mounted tree, at any depth (an empty read-only file over a file, an empty tmpfs over a directory; the list's `file:` and `prune:` prefixes are defined in its header). `RC_PROTECTED_SCAN_DEPTH=N`, a positive integer, caps the walk; any other value refuses;
- **covers a listed *file* inside a *read-only* mount from inside the cage** — msb cannot create a file cover there, so after boot and before init `rc` bind-mounts an empty file over it as guest root, on every create and resume; if any cover fails, `rc up` stops the cage before init, naming the file. A listed directory inside a read-only mount is covered by msb, as before. Like every cover, a visibility default that in-guest root can undo ([config.md](config.md#the-floor-you-do-not-write-protected-paths));
- **aborts** if the list itself is unreadable.

If msb cannot express the cover for an entry, `rc up` refuses rather than proceeding. Fail closed, never fail open ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2/D5, [ADR-023](../decisions/ADR-023-secret-path-mount-denylist.md)). The list is operator-editable, resolved from `$RC_PROTECTED_PATHS`, then `$XDG_CONFIG_HOME/rip-cage/protected-paths`, then the copy shipped beside `rc` — never from a path any cage config can point at.

### The agent-config-paths list

Three more checks run before any msb call, and read their file names from `share/rip-cage/agent-config-paths` (resolved from `$RC_AGENT_CONFIG_PATHS`, then `$XDG_CONFIG_HOME/rip-cage/agent-config-paths`, then the shipped copy). A `redirect FILE KEY` line makes `rc up` refuse a project whose `FILE` sets that provider base-URL env var — the shipped list names `.claude/settings.json` and four keys ([ADR-024](../decisions/ADR-024-prompt-injection-threat-model.md) D1); `--allow-config-override` turns one launch's refusal into a warning. A `dotdir PATH` line makes `rc up` refuse a `.beads/redirect` that points at, into, or above that directory, compared by realpath. A `lock PATH` line makes `rc up` mount that project path read-only at the root of every read-write mount where it exists ([ADR-002](../decisions/ADR-002-rip-cage-containers.md) D11); a trailing `/` locks a whole folder. What it cannot lock it names in a warning. The checks are `rc`'s; the list only names. A missing, unreadable, malformed or empty list refuses the launch, override or not. The grammar is in the shipped file's header.

### Multiplexer sessions

`RC_MULTIPLEXER` selects a multiplexer; the image's boot descriptor must declare it, or `rc up` refuses before any msb start/exec/create and names what the image does declare. **Unset, a new cage takes the one multiplexer the image's boot descriptor declares** — so a multiplexer composed into the image becomes the cage's default without an env var — and `rc up` logs which it picked. With zero or several declared, the default is `none` (several: `rc up` names them): one shell process per `rc up`, and more agents means more cages. `RC_MULTIPLEXER=none` always means none. The value is **fixed when the cage is created**: an `rc up` on an existing cage with a different `RC_MULTIPLEXER` refuses and names the recreate, `RC_MULTIPLEXER=<name> rc up --replace <path>`; unset, it keeps the stored value. A changed config on a stopped cage no longer carries a new `RC_MULTIPLEXER` through the converge recreate; use `--replace`. That converge recreate, and `rc up --replace`, keep the stored value when `RC_MULTIPLEXER` is unset, so the image default never switches an existing cage. When the image declares exactly one multiplexer and the kept value is another one, or `none`, the recreate still keeps it but logs a note naming both and the switch, `RC_MULTIPLEXER=<declared> rc up --replace <path>`. If the rebuilt image no longer declares the stored value, the converge refuses before stopping the cage and names the stored value and what the image declares. To change it, name the new value: `RC_MULTIPLEXER=<name> rc up --replace <path>`.

With a multiplexer that supports sessions, `--new` skips the picker and creates an auto-named session; `--session NAME` attaches `NAME` or creates it. Non-TTY invocations skip the picker entirely.

### `rc up --output json` — why a boot failed

`init` is `"failed"` when a step between the VM's start and the end of init fails; `rc` then stops the cage. `init_reason` carries the last refusal line of the step that failed (for the floor probe, its last `FAIL` line), or, when the step printed none, its name and exit code. The rest of what the step said is on stderr.

### `rc up --dry-run --output json` — the device count

A cage has a **device ceiling**: past it, libkrun fails the boot. Each config bind mount and named volume is one device, and so is every share and vsock endpoint `rc up` adds ([config.md](config.md#what-rc-up-adds-to-the-msb-create-argv)); tmpfs lines cost none. A real create or converge past the ceiling refuses before any msb call ([ADR-002](../decisions/ADR-002-rip-cage-containers.md) D11). The JSON dry-run reports the count, so a caller can check a config before using it.

The dry-run object carries a `devices` key. It is an object whenever the plan would create the cage (`action` is `would_create`, `would_converge`, `would_build_and_create` or `would_pull_and_create`), and `null` when nothing would be created (`would_attach`, `would_resume`). To count an existing cage against an edited config, add `--replace`: the plan is then a create.

| Field | Type | Meaning |
|---|---|---|
| `devices.total` | integer | Devices the cage would have: `config` + `rc_added`. |
| `devices.config` | integer | The config file's bind mounts and named volumes. |
| `devices.rc_added` | integer | Shares and vsock endpoints `rc up` adds to the `msb create` argv. |
| `devices.ceiling` | integer or `null` | The most devices that boot on this platform; `null` where no ceiling is measured. |
| `devices.platform` | string | The platform the ceiling is for: `uname -s` and `uname -m`, space-separated, e.g. `"Linux x86_64"`. |
| `devices.over_ceiling` | boolean or `null` | `true` when `total` > `ceiling`; `null` when `ceiling` is `null`. |

Over the ceiling, the dry-run still prints the whole plan object, with `devices.over_ceiling: true`, plus `error` (the refusal text) and `code: "DEVICE_CEILING_EXCEEDED"`, and exits 1. A real `rc up` in the same state refuses with the plain `{error, code}` object. On a platform with no measured ceiling, rc proceeds and the dry-run exits 0.

Over the ceiling, a fresh create (the `error` text is cut short here):

```json
{"dry_run":true,"would_build":true,"action":"would_build_and_create","message":"would build rip-cage image, then create container","hidden_repos":[],"devices":{"total":105,"config":101,"rc_added":4,"ceiling":104,"platform":"Linux x86_64","over_ceiling":true},"error":"this cage would have 105 devices (101 from your config, 4 added by rc), past the ceiling of 104 on Linux x86_64: …","code":"DEVICE_CEILING_EXCEEDED"}
```

Under the ceiling, a stopped cage whose config changed (rc prints more keys before `devices`):

```json
{"name":"projects-app","action":"would_converge","dry_run":true,"devices":{"total":42,"config":30,"rc_added":12,"ceiling":104,"platform":"Linux x86_64","over_ceiling":false}}
```

---

## `rc build`

```
rc build [--file PATH]
```

Runs `docker build`, then loads the result into msb's image cache. Those are two separate stores, and **cages boot from msb's** — a bare `docker build` leaves cages running the old image. Both `rc build` and an auto-provisioning `rc up` run the load step and compare the stores afterward, warning loudly (and, on the `rc up` already-present branch, resyncing) when they disagree. If msb is installed and the load itself fails, `rc build` exits non-zero (JSON: code `MSB_LOAD_FAILED`) because msb still holds the previous image; with msb absent from PATH the load is a silent no-op and the build exits 0. `rc up`'s provisioning and resync loads hold the same contract (JSON code `MSB_LOAD_FAILED`, exit before any msb create). After a successful load it prints docker's image id and msb's digest on stderr.

A rebuild under the same tag **replaces msb's cached image in place** (measured on msb 0.7.4): new cages boot the new build, while existing cages keep the image they were created from until `rc up --replace`. Judge a refresh by `msb image inspect <tag> --format json`'s `digest` or `layers[].diff_id`, never its `created_at` — that is when the cache entry first appeared, and a reload does not move it.

`--file PATH` names the Dockerfile. Default is rip-cage's own base Dockerfile. The path **must resolve outside every cage mount** — fail-closed, no opt-out, because a caged agent that could point `rc build` at a path it controls has written its own image.

**`rc build` takes exactly one input.** Docker receives a fixed argv — `-f <path> --build-arg RC_VERSION=<version> -t <tag> <context>` — and nothing else. Any other caller flag, including `-t`, is rejected before any docker call. Set `RC_IMAGE` to build under a different tag.

The reason is not tidiness. Three consecutive reviews found three distinct validator-defeat mechanisms in the same six lines of the old pass-through: `-f` silently swapped the audited Dockerfile (docker's duplicate `-f` is last-wins), `-o type=local` exited 0 without loading the image so the post-build checks passed against a stale one, and `--build-arg BUILDKIT_SYNTAX=<image>` replaced the frontend that interprets the Dockerfile at all. An allowlist of flag *names* cannot catch the third — admission is a value-level question. Fixed argv is the only shape that holds ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5c, [ADR-005 D14](../decisions/ADR-005-ecosystem-tools.md)).

Everything a docker flag used to express belongs in the Dockerfile, which is yours to write. See the [`cage-image`](../../.claude/skills/cage-image/SKILL.md) skill.

---

## `rc test`

| Invocation | Tier |
|---|---|
| `rc test [name]` | The in-cage safety-stack suite. The floor probe runs first, before any other check. |
| `rc test --host` | Host-side suites only; not usable inside a cage. |
| `rc test --e2e` | Full lifecycle end to end (slow; `RC_E2E_REBUILD=1` to rebuild first). |
| `rc test --e2e-security` | Injection-exfil integration probes against real cages (slow). |

`--host`, `--e2e` and `--e2e-security` need a full rip-cage checkout; a Homebrew install does not ship the suite.

The host-tool checks run when the cage's `rc.host-tools` label selects them: with a declared line, the client's list matches the running gatekeeper's `tools.json`, an unlisted verb and tool exit 2, the declared vsock port answers while its neighbour is refused and egress stays denied (a sample of the route, not a proof of msb's isolation); without one, `host-tool --list` exits 5. Nothing on the host is stopped, and no declared verb is called.

The suite runs against **your** composed image, not a reference image someone else built. Checks that depend on a recipe you did not compose report `SKIP` with a reason rather than failing.

---

## `rc destroy`

```
rc destroy <name>
```

Removes the cage and the named volumes `rc` created for it — `msb remove` alone orphans them. No prompt, no flags.

`rc destroy` takes the name you type, or the cage the current directory names. Given neither, or a name that matches nothing, it **refuses with exit 2** and lists the cages it left standing. It never picks one for you. It takes one name per call; a second one is refused and nothing is touched.

It closes by listing the volumes it removed. A volume your config names under `mounts:` stays, and is listed as kept ([config.md](config.md)); delete one with `msb volume remove <name>`. With `--output json` the lists are `volumes_removed`, `volumes_kept` and `volumes_failed`. A volume msb could not remove makes the exit status 1, and the JSON object then also carries `error` and `code: "VOLUME_REMOVE_FAILED"`. A host-tool state directory that could not be removed does the same with `code: "HOST_TOOLS_STATE_DIR_KEPT"`; when both happen, `error` names both and `code` is the volume's. `rc destroy --dry-run` names the volumes it would remove and the ones it would keep, in JSON as `volumes_removed` and `volumes_kept`.

---

## Cage names

Names are derived from the last two path components of the project directory, with a 4-character hash suffix on collision. Read the `name` field from `rc up --output json`; don't construct one. `msb list` enumerates live cages.

The read-only verbs (`doctor`, `test`) resolve a name in three steps: an explicit name, then a match on the current directory, then singleton auto-select when exactly one rc-managed cage exists. `rc destroy` deliberately stops after the second step.

---

## `rc doctor --output json` — per-cage fields

Top-level keys of `rc doctor <name> --output json`:

| Key | Type | Presence | Meaning |
|---|---|---|---|
| `name` | string | always | Resolved cage name. |
| `state` | string | always | `running` (msb `Running`), `exited` (msb `Stopped`), or `unknown` for any other status msb reports. |
| `uptime` | string | always | Time since the last start/stop transition (`Xm`, `Xh Ym`, `Xd Yh`), or `—`. msb exposes one transition timestamp, so a never-started and a stopped-after-running cage are not distinguished. |
| `source_path` | string | always | Host path recorded in the `rc.source.path` label at creation; empty string if unset. |
| `labels` | object | always | One sub-key today: `rc.egress.config-override` (`"true"`/`"false"` — the workspace base-URL-override posture, [ADR-024](../decisions/ADR-024-prompt-injection-threat-model.md) D1). |
| `probes` | object | always | Ten status strings: `posture`, `beads_server`, `auth`, `dead_mounts`, `transcript_persistence`, `skills_mount`, `cwd`, `workspace_resolution`, `bd_version_skew`, `host_auth`. When the cage is down, every one but `transcript_persistence` and `host_auth` is the literal `"not running, no live probe"`; `transcript_persistence` works on a stopped cage too; `host_auth` checks every secret the config declares, so it is computed either way, reads `n/a — …` when the config declares none, `n/a — could not check: …` when there is no config to read, and `FAIL — cannot read secrets` when the config cannot be parsed. Otherwise each is prefixed `OK —` / `WARN —` / `FAIL —` / `INFO —`. |
| `host_tools` | object | always | The host-tool line ([ADR-032](../decisions/ADR-032-host-tool-line.md) D7). Keys: `declared` (bool: the file exists or the cage's `rc.host-tools` label is `present`); `state_dir` (string); `tools` (array of `{name, verbs: [{name, timeout (seconds), possession_mode (bool, true for `returns_secret` verbs)}]}`, from the declaration when it loads, else from `tools.json`); `gatekeeper` (`{state: none\|alive\|dead, pid (number or null), cage_stopped (bool)}`); `presence_drift` (`"added"`, `"removed"` or null); `contents_drift` (bool); `load_error` (string or null); `sentence` (the fixed bypass sentence when declared, else null). |
| `source_path_missing_hint` | string | only when the recorded host path no longer exists | The fix-hint text. The key is **omitted entirely** on a healthy cage, not set to an empty string. |

The `posture` probe is where a recently-denied host surfaces: `rc doctor` mines the cage's trace log for `DNS query denied by network policy domain=<host>` and prints the exact config line to add. See [egress.md](egress.md).

**Exit status** (text and JSON alike): `rc doctor <name>` exits non-zero when any probe row is `FAIL`, so a caller can branch on it; `WARN`, `INFO` and `n/a` rows exit 0. When no exec reaches a running cage, every row that needs one (`beads_server`, `auth`, `dead_mounts`, `skills_mount`, `cwd`, `workspace_resolution`, `bd_version_skew`) reads `FAIL — could not check: no exec into the cage`.

## `rc doctor --host --output json` — host fields

A separate emitter with no overlapping keys.

| Key | Type | Meaning |
|---|---|---|
| `scope` | string | Literal `"host"`. |
| `daemon` | string | Docker daemon reachability, prefixed `OK —` / `FAIL —`. |
| `docker_info_rc` | number | Exit code of the `docker info` probe (`127` not installed, `124` timeout). `0` means reachable. |
| `timeout_seconds` | number | Bound on that probe — `RC_DOCKER_PREFLIGHT_TIMEOUT` if set, else `3`. |
| `docker_path` | string | Resolved path to `docker`; empty string if not installed. |
| `msb` | string | msb reachability, prefixed `OK —` / `FAIL —`. |
| `msb_rc` | number | Exit code of the `msb --version` probe. `0` means reachable. |
| `msb_path` | string | Resolved path to `msb`; empty string if not installed. |
| `msb_version` | string | The x.y.z read from `msb --version`; empty string if unreachable or unreadable. |
| `msb_floor` | string | The minimum msb version `rc up` accepts (`0.8.5`). A `msb_version` below it makes the command exit non-zero. |
| `msb_backend` | string | msb's active backend, `OK — local` or `FAIL —` with the reason; a FAIL makes the command exit non-zero, and `rc up` refuses. |
| `yq` | string | `yq` prerequisite status — resolved path, or an install hint (mikefarah's `yq`, not apt's incompatible one). |
| `global_config` | string | **Protected-paths list status**, despite the legacy key name: the resolved path, or an error saying every `rc up` will refuse to launch. |

---

## Running several agents

One cage per project path is the shape rip-cage is built around; each has its own microVM, its own mounts and its own state. Git worktrees make that cheap — see [the worktree workflow](../../README.md#the-worktree-workflow).

Inside one cage, a multiplexer your image declares can carry several agent slots. Which multiplexer, and whether one at all, is yours to compose ([ADR-005 D12](../decisions/ADR-005-ecosystem-tools.md)); `rc` names none.

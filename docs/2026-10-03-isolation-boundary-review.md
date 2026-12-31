# Isolation-boundary review — where the msb cage boundary can fail (2026-10-03)

Source bead: `dotpi-wyf.10` (dotpi tracker). Findings parent: `rip-cage-p4ss`. Reviewer seat: `driver:dotpi-wyf.10`, dispatched by `brain:dotpi`. Builds on the composed-posture review (`docs/2026-10-03-composed-posture-review.md`, findings `rip-cage-rsh9`); none of those are re-filed here.

Defensive, read-only review. No cage or msb VM was started, stopped or changed, and no rip-cage code was edited. Probes ran on the host only: the protected-paths matcher under bash with the shipped list, `jq`/`tr` byte probes, `ls` of `~/.microsandbox`, and a read-only read of one live cage config in `msb.db`. Anything that needs a live guest is marked **unconfirmed** with the probe it needs.

## What was reviewed

Three boundary surfaces, one read-only reviewer each, with the driver re-checking every high and medium claim in source:

| Surface | Question |
|---|---|
| Shares | What host paths enter the guest, rw or ro, and what host process later reads or runs what the guest wrote there |
| Network | Where egress is enforced, what the guest can reach on the host, LAN and other cages, and whether the rules can be bypassed |
| Host-side parsers and supply chain | Every place the host consumes guest bytes, how the image is built and pinned, and what persists across cages |

The enforcement points themselves hold. Egress is enforced in msb's host-side network stack, which the guest cannot reach. msb has no TCP listener; its control sockets are host-only. Mount identity is virtualised, so guest writes land as the host user and cannot create root-owned host files.

## Ranked findings

| Rank | Bead | Sev | Surface | Finding | Status |
|---|---|---|---|---|---|
| 1 | `rip-cage-p4ss.1` | high | shares | A guest-written `.beads/redirect` makes the next `rc up` mount `~/.claude`, `~/.pi/agent` or another project **rw** into the cage. That is host code execution at the next host Claude or pi launch. Gates refuse `~/.ssh` and `$HOME`, but not these. | **Confirmed** by host probe (`cli/up.sh:1017-1053`) **Disposition 2026-10-16:** fixed (`4998706`). |
| 2 | `rip-cage-p4ss.2` | high | shares / persistence | `rc-mise-cache` is one rw volume shared by every cage and kept past `rc destroy`. One cage can plant a trojaned `node` or shim that every later cage runs. | Confirmed in source; live cross-cage probe pending **Disposition 2026-10-16:** fixed (`515e134`). `rc` warns on a config that still mounts the shared volume (`cf42c2e`). |
| 3 | `rip-cage-p4ss.3` | med | shares | Host tools auto-run guest-written workspace config: Claude hooks, `.mcp.json`, `.pi/`, `.vscode/tasks.json`, `.envrc`, `.mise.toml`. Same class as `rsh9.2`. | Confirmed in source **Disposition 2026-12-28:** fixed (`cf8831d8`). `rc up` mounts these files read-only. A file absent at launch and a symlink are not covered; `rc up` warns about them. macOS is untested. |
| 4 | `rip-cage-p4ss.4` | med | host parsers | Guest bytes reach the host terminal unfiltered: `rc up` error text, `rc doctor` port and status lines, raw `msb exec -t` attach. The tmux recipe relays guest OSC 52 to the **host clipboard**, which is a copy-paste exec primitive. | Confirmed in source and byte probe; herdr unprobed **Disposition 2026-11-27:** fixed (`036b608`). |
| 5 | `rip-cage-p4ss.9` | med | network | Nothing flags weak allow rules. Raw-IP/CIDR and non-443 rules skip DNS-deny, TLS interception and authority checks; one live cage has port-80 rules for Telegram ranges. `strict:false` is not refused. Host, private, link-local and cross-cage reachability is never asserted. | Rule shapes confirmed; reachability unconfirmed **Disposition 2026-12-27:** `rc up` warns on each weak rule shape and does not refuse (`caa5deb`). Reachability is measured in `docs/reference/egress.md`: a default-deny cage reached no host, LAN, metadata or other-cage address. |
| 6 | `rip-cage-p4ss.5` | med | supply chain | Image build is unpinned: `FROM` by tag, claude and pi `@latest`, `curl \| sh` installers, GHCR pulled by mutable tag with no digest or signature. | Confirmed in source **Disposition 2026-12-27:** Fixed. Every download in the image build is checked against a digest, sha256 or commit; `tests/test-image-fetch-pins.sh` fails on the usual unpinned shapes. Debian and npm packages are named exceptions (ADR-005 D3), and so is the GHCR pull (ADR-024 D6). |
| 7 | `rip-cage-p4ss.7` | med | shares | `~/.claude/projects` and `sessions` are mounted whole and rw. Any cage reads and edits every project's transcripts and memory; guest symlinks there may be followed by host Claude. | Unconfirmed **Disposition 2026-11-26:** fixed. The template mounts only the project's own transcripts and a per-cage sessions folder. |
| 8 | `rip-cage-p4ss.8` | med | shares | The whole `~/.claude.json` is mounted ro. It may hold MCP server tokens and every project's entries. | Unconfirmed (owner should list key names only) **Disposition 2026-11-26:** fixed. The template drops the mount and `rc` refuses it. |
| 9 | `rip-cage-p4ss.6` | med | resources | No disk quota on rw shares, named volumes or root disk. A guest can fill the host volume. | Unconfirmed **Disposition 2026-12-27:** The template's project row carries `quota=20G`, and `rc` passes it on to its own mounts (`858da3f`); other host paths stop at msb's 4 GB. Named volumes have no limit, because msb takes none in a config; a request is drafted in `docs/2026-12-27-msb-volume-quota-request.md`. |
| 10 | `rip-cage-p4ss.10` | med→low | network | `rc up --port` publishes with no bind address; the msb default may be all interfaces. | Unconfirmed **Disposition 2026-11-27:** fixed (`d9c752f`). Ports bind to 127.0.0.1; msb already did so by default. |
| 11 | `rip-cage-p4ss.11` | low | mixed | Bundle: doctor turns guest-chosen DNS names into paste-ready allowlist lines; `msb.db` 0644 and runtime logs 0666 (mitigated by `$HOME` 0750); `cage-reach` output not documented as untrusted; 4-digit cage-name hash; host `bd` reading guest-written `.beads` config not yet ruled safe. | Mostly confirmed **Disposition 2026-12-27:** Doctor hint, `cage-reach` warning and name clash fixed (`caa5deb`); file modes documented as a one-user assumption (`858da3f`). Host `bd` was not safe: a cage could make it run code. `BD_NO_HOOKS=1` on the host stops that for create, update and close; `rc up` warns when it is off, and read-only mounts block the direct ways (`rip-cage-p4ss.14`). `bd dolt push`/`pull` are an accepted residual with a documented safe way (`rip-cage-p4ss.15`). |

Filed after this review, from follow-up work:

| Bead | Finding |
|---|---|
| `rip-cage-p4ss.12` | The redirect check compared literal paths, not real ones. **Disposition 2026-11-27:** fixed (`94b9992`). |
| `rip-cage-p4ss.13` | Nothing warned about a config that still mounts the retired shared volume. **Disposition 2026-11-27:** fixed (`cf42c2e`). |
| `rip-cage-p4ss.14` | A cage could make the host's `bd` run its scripts. **Disposition 2026-12-27:** fixed for create, update and close when the host sets `BD_NO_HOOKS=1`; `rc up` warns when it is off (`f147eb5`, `96ea6bc`). |
| `rip-cage-p4ss.15` | A host `bd dolt push` or `pull` can run a command the cage chose. **Disposition 2026-12-28:** residual accepted (ADR-002 D11). The safe way to sync is documented in `docs/reference/safety-stack.md`, not enforced. |
| `rip-cage-p4ss.16` | Named volumes have no disk limit. **Disposition 2026-12-27:** open, waits on msb. |
| `rip-cage-p4ss.17` | A guest could rename a folder above a covered `.git` or `.beads` and build the same host path again. **Disposition 2026-12-28:** fixed (`fb0c1923`, `a0966898`, `f3343492`, `6b119ebb`) for mounted repos, submodules and a `.beads` in use. Pins that do not fit under the device ceiling are left out and named by `rc up`; ADR-002 D11 lists what is not covered. macOS is untested (`rip-cage-p4ss.18`). |
| `rip-cage-p4ss.19` | A repo or `.beads` inside a locked folder got a writable mount there, and a lock dropped `noexec` and `nosuid` of its config line. **Disposition 2026-12-29:** both real, both fixed (`5a28674a`). |

Each bead carries file:line evidence, the gap, a fix direction, the live probe where one is needed, and its own `## Verification target`.

## Extensions to existing beads (commented, not re-filed)

- `rip-cage-rsh9.6` — **DNS-tunnel question closed** for the shipped config, pending one probe. Every rule is an exact domain, gateway DNS applies the same policy, and direct UDP/53 is denied. The residual is any operator `*.suffix` rule. The new raw-IP channel class is rank 5.
- `rip-cage-rsh9.11` — substitution is headers-only (`query:false, body:false`) with `block-and-log`. Reflection of the real header by an allowed host is still unproven; the probe is on the bead.
- `rip-cage-rsh9.1` — persistence angle: attach hooks are read from the live guest's `boot.json` and run on the next `rc up` attach. With root in the guest, that is control over what the human's attach runs.
- `rip-cage-rsh9.2` — rank 3 is the same class with other files; one ro-cover mechanism should serve both.
- `rip-cage-2slc` — rank 7 widens it to cross-project scope and the symlink angle.

## Checked and holding

- Egress default-deny is refused-if-absent, with no opt-out (`cli/up.sh:1385-1417`). Hostname rules are tcp/443 (`cli/lib/msb_flags.sh:222-231`). QUIC is blocked under interception. Upstream TLS is verified and host CAs are not trusted.
- Ingress is default-deny and the live cage publishes no ports.
- The CCTOK value is in neither the guest nor the stored sandbox config. The secret-violation miner is kept apart from the allowlist hint (`cli/lib/msb_runtime.sh:575-610`).
- The worktree `.git-main` gitdir is validated by shape, backlink and location (`cli/up.sh:236-290`). Rank 1 should copy this.
- The secrets-dir ancestor test runs at every rc-generated mount site (`cli/lib/protected_paths.sh:232-251`).
- No host-side `eval` or word-splitting of guest data. Guest values reach jq through `--arg`. `msb exec` always gets an argv array. JSON-mode output escapes control bytes.
- Labels, names and mounts read through `msb inspect` are host-set at create time and are not guest-writable.
- `rc reload` recreates the sandbox, so the overlay is discarded. It only persists on an in-place crash restart.
- Memory and CPU are bounded by the template.

## Probes this review needs (live, throwaway cage)

1. **Rank 2:** in cage A run `touch ~/.local/share/mise/PLANT`; in fresh cage B run `ls` on the same path.
2. **Rank 4:** in a herdr pane run `printf '\e]52;c;%s\a' "$(printf evil|base64)"` while watching the host clipboard.
3. **Rank 5:** fronting and reachability: `curl --resolve evil.example:443:<pypi ip> https://evil.example/`, then `curl -m3` to the host LAN IP, to `169.254.169.254`, to `host.microsandbox.internal:5432` and to another cage's gateway. All must fail fast.
4. **Rank 6:** run `dd` into `/workspace`, the mise volume and `/tmp` while watching host `df`.
5. **Rank 7:** run `ln -s ../../.ssh ~/.claude/projects/x` in the guest and check what the host resolves; `ls ~/.claude/projects` from the guest.
6. **Rank 10:** create a sandbox with `-p 18999:18999`, then `lsof -iTCP:18999 -sTCP:LISTEN -n -P`.
7. **`rsh9.6`:** run `getent hosts zz1.github.com` in a cage, then grep `msb logs` for the denial.
8. **`rsh9.11`:** reflection: an error endpoint must not echo the real token.

## Decisions that want an ADR (proposed, not written)

1. **ADR-015: shared mise cache.** Proposed evolution: make the cache per-project, or ro at runtime with build-time population. The speed win does not cover a cross-cage persistence channel under ADR-024's steered-agent model.
2. **ADR-024: host tools running guest-written workspace config.** Either ro-cover a named deny-list under every rw project mount (together with `rsh9.2`'s `.git/config`), or record it as an explicit accepted residual. Today it is neither.
3. **ADR-029 D2: egress rule shapes.** Record that only port-443 hostname rules get interception and authority checks, that rules are exact-match, and that `strict:false` is refused.
4. **ADR-019 D8: `PI_VERSION=latest`.** Pinning it, plus digest-pinning the image, trades auto-update for a reproducible guest. This is the owner's call.

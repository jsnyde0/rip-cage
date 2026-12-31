# ADR-024: Prompt-Injection-Driven Harm as First-Class Threat Class

**Status:** Accepted (revised 2026-06-09 — D6 added: MCP posture)

> **Migration status (ADR-029, 2026-07-10):** The threat model itself is unaffected by [ADR-029](ADR-029-msb-migration.md) — the axes, vectors, and out-of-scope items in D1/D3/D4/D5 are unchanged. Only the layer *mappings* in D2 evolve (mechanisms re-home to msb), and D6's egress-firewall reference restates as the msb VM boundary. **The msb cutover has landed (S1-S14, branch `wave/s13-docs` off `msb-cutover`) — this ADR is NOT retired.** **The threat model — D1/D3/D4/D5 — is unaffected and remains current, governing doctrine.** Only D2's layer-to-mechanism mapping and D6's egress-firewall reference are restated to name the msb-era mechanisms. See [ADR-029](ADR-029-msb-migration.md) for the migration decisions.

**Date:** 2026-05-27
**Design:** Brainstorm-converged epic — bead created from `/tmp/brainstorm/pi-security-model-design.md` (filed alongside this ADR). D6 added 2026-06-09 (rip-cage-b4c).
**Related:**
- [ADR-002 Rip Cage Containers](ADR-002-rip-cage-containers.md) (D5 framing referenced — container as safety boundary; threat model expansion here updates the rationale that decision rests on; D18 meta-skill MCP shim is the sanctioned in-cage MCP server per D6)
- [ADR-005 Ecosystem Tools](ADR-005-ecosystem-tools.md) (D7 IN-CAGE-DAEMON archetype — `mcp_fragment` reaches MCP-capable agents only; the integration-side counterpart to D6's posture)
- [ADR-012 Network Egress Firewall](ADR-012-egress-firewall.md) (D1 and D8 evolved in place under this threat model; the network-layer firewall is what makes in-cage MCP egress already-contained per D6)
- [ADR-017 SSH-Agent Forwarding](ADR-017-ssh-agent-forwarding-default.md) (D1 evolved in place — scope collapses into network allowlist under this threat model)
- [ADR-019 Pi-Coding-Agent Support](ADR-019-pi-coding-agent-support.md) (D4 evolved in place — Phase 1 promoted to required under this threat model; D9 CLI-over-MCP for bash-only agents — the integration-side counterpart to D6's posture)
- [ADR-023 Secret-Path Mount Denylist](ADR-023-secret-path-mount-denylist.md) (mount-side accident closure under this threat model)
- [ADR-030 Classify-by-Use Secret Posture](ADR-030-classify-by-use-secret-posture.md) (D2 exfil axis evolved in place — two content-level layers for project secrets, Class-C masking + Class-A non-possession, plus the reflection residual)
- Project [CLAUDE.md](../../CLAUDE.md) philosophy section ("layers not walls / 80/20 / autonomy is the product / annoying is a design signal") — preserved by this ADR; the philosophy's surface grows to admit the new threat class.

## Context

Rip-cage's existing philosophy and ADR-002 D5 framing implicitly cover one threat class: **honest-mistake accidents by the agent.** The framing ("agent not adversarial") explicitly excluded adversarial-agent threats as out of scope; the cage's job was to limit blast radius of an agent that's trying to do the right thing but gets confused.

That framing did not encode a third reality: **a non-adversarial agent following hostile instructions injected via attacker-controlled content.** The agent itself is still trying to do its job — its goals are intact — but its instructions have been hijacked by content the agent reads as part of normal operation: a fetched README, a third-party MCP server's output, a workspace file written by another agent, a malicious package's install script.

Three rounds of research during the brainstorm that produced this ADR confirmed:

- Documented Claude Code attack vectors include DNS subdomain exfil via auto-approved `ping`/`dig` (a documented exfil *technique* — a ~100 bytes/query covert channel — with no CVE assigned to the DNS-specific class; the adjacent allowlist-bypass network-exfil flaw is [CVE-2025-55284](https://nvd.nist.gov/vuln/detail/CVE-2025-55284), Claude Code < 1.0.4) and the project-file `ANTHROPIC_BASE_URL` redirect that fires API requests with the key before the trust prompt ([CVE-2026-21852](https://nvd.nist.gov/vuln/detail/CVE-2026-21852), Claude Code < 2.0.65, per Check Point Research's "Caught in the Hook" disclosure; note [CVE-2025-59536](https://nvd.nist.gov/vuln/detail/CVE-2025-59536) in the same disclosure is the *separate* startup-trust RCE, not this base-URL redirect).
- Peer agent sandboxes (Anthropic devcontainer, OpenAI Codex sandbox, StepSecurity harden-runner, Cursor agent sandboxing, Vercel Sandbox) all encode prompt-injection-driven exfil as an explicit concern in their egress designs — rip-cage was the outlier in not naming it.
- Simon Willison's "lethal trifecta" (private data access + untrusted content + external comms) and Meta's Nov 2025 "Agents Rule of Two" both frame the threat as a first-class concern for agentic systems.

This ADR canonicalizes the expanded threat model. **It does not displace any existing philosophy or decision.** "Agent not adversarial / layers not walls / 80/20 / autonomy is the product" all remain in force. What changes is that "accident" now includes "honest agent following hostile instructions" — the surface the existing philosophy covers grows; the philosophy's shape does not.

## Decisions

### D1: Prompt-injection-driven harm is in scope

**Firmness: FIRM**

The cage's blast-radius-reduction goal explicitly covers harm caused by a non-adversarial agent following hostile instructions injected via attacker-controlled content. This is admitted alongside the existing "honest-mistake accidents" class, not in place of it.

**Rationale:** the prior implicit framing ("agent not adversarial") only protected against agents trying to do the right thing. Prompt injection turns a well-intentioned agent into a confused deputy that has been hijacked by attacker-controlled content. Without explicit admission of this threat class in the threat model, every layer's coverage decision is being made against an incomplete picture.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Admit as first-class threat class (this decision)** | Layer design now has a coherent target | Threat-model expansion ripples into multiple ADR evolutions |
| Bifurcate cages into accident-mode vs injection-hardened mode | Tighter control per cage | `direct:` rejected during brainstorm — fragments cage behavior, multiplies config surface, "it's annoying" risk on hardened mode pushes users to disable it |
| Treat injection as out of scope | Smaller surface | `direct:` rejected — user's stated primary concern is exfil-via-injection; ignoring would defeat the cage's purpose for the user |

**What would invalidate this:** evidence that rip-cage users routinely face motivated targeted adversaries (e.g., shared multi-tenant cages, hostile-codebase research mode) — at which point the "agent not adversarial" carve-out itself would need re-examination, beyond this ADR.

### D2: Two harm axes named explicitly — exfiltration and on-device harm

> [ADR-029 D2/D3/D5: EVOLVED — the axes themselves (exfiltration, on-device harm) are unaffected; the layer-mapping table below re-maps mechanism-by-mechanism (see inline notes on the Egress firewall and ssh-agent-scope rows) and gains a DNS-exfil residual note per ADR-029 D2 item 3. The credential-exfil axis largely closes at cutover — msb `--secret` non-possession means the dominant secret (Claude's token) is never a real credential inside the guest — with the per-tool boundary named honestly: pi stays possession-mode (no static openai-codex token), so the axis does not close uniformly across tools. The t7cu fixed-`/workspace`-path residual (below) survives conceptually under msb's fixed guest mount path — marked re-verify, not assumed identical.]

**Firmness: FIRM**

Under D1's threat class, two distinct harm axes are in scope:

- **Exfiltration:** sensitive information leaves the cage. Targets include credentials, workspace contents, host files reachable via mounts (covered by ADR-023 mount denylist), **project secrets sitting in the mounted workspace tree** (content-level layers per ADR-030 — Class-C masking / Class-A non-possession — atop the egress-firewall row), and host files reachable via ssh-agent forwarding (covered by ADR-017 evolution).
- **On-device harm:** files inside the cage or its mounts are deleted/corrupted/rewritten; resources consumed (fork bomb, disk fill). Targets include the workspace, mounted dotfiles, cage configuration, and any host paths the cage can reach via mounts.

Layer mapping (informative — load-bearing decisions live in their own ADRs):

| Layer | Exfil axis | On-device-harm axis |
|---|---|---|
| DCG (ADR-004) — chaining-robust (unanchored whole-command regex) | weak (curl is not destructive) | strong |
| ~~Compound-blocker~~ (removed rip-cage-4r8; see ADR-002 D5 — DCG is chaining-robust) | n/a | n/a |
| Mount denylist (ADR-023) | strong (creds not in cage) | strong (host files not reachable) |
| Egress firewall (ADR-012, evolved) — **re-maps to msb host-side egress (ADR-029 D2) at cutover; shipped as ADR-012 until then** | strong (network-layer block) | n/a |
| ssh-agent scope (ADR-017, evolved) — **retired (ADR-029 D3); HTTPS tokens + `--secret` replace this row at cutover** | strong (cannot mirror to attacker repo) | n/a |
| Workspace-trust (epic-introduced) | strong (no base-URL redirect) | n/a |
| DNS default-deny (msb, ADR-029 D2 item 3) — **new row, cutover-only; re-homes the ADR-012 D9 DNS sidecar** | strong, with accepted narrow residual (subdomains of an *allowlisted* domain are not otherwise flagged — requires attacker NS control over an allowed domain) | n/a |
| Class-C masking (ADR-030 D4, Tier 1 `mounts.mask`) — **content-level; opt-in per path, default empty** | strong for *unused* project secrets in the mounted tree (masked content is not readable in-cage, so cannot be exfiltrated); scoped to declared Class-C paths only | n/a |
| Class-A non-possession (ADR-030 Tier 2, reuses ADR-029 D5 `--secret`) — **content-level; opt-in per credential, never default for project secrets** | strong for wire-bearer *project* secrets (real value never in-guest), **with the reflection residual below** | n/a |
| Host-mediated path (ADR-032) — **a declared line from the cage to a host command; a path around the egress layers, so it carries its own** | strong for what a verb's argv cannot reach: typed verbs executed as argv, never a shell (D3); a host-side declaration the cage cannot edit, with the authority-directory check keeping it unmounted (D2); a rebuilt three-variable environment and a fresh per-call cwd/`HOME`, so a tool holds no `rc up` secret (D6); the `rc doctor` bypass sentence names the path beside `network.allow` (D7). **Residuals: the verb set is the blast radius** (a declared verb reaches whatever its command reaches); **the pre-epic window** (ADR-032 D2: a cage created before that ADR with `~/.local/state` or a parent mounted read-write keeps the mount until its next `rc up`, which refuses it) | strong for the same reasons: argv-only execution, typed slots, the declaration and state directory out of every mount (ADR-032 D2, D3, D6); the same two residuals |

> [ADR-032, 2026-11-06: EVOLVED — the table gains the **host-mediated path** row above, on both axes (ADR-032 D7 is the decision that says the line is a path around the egress allowlist, and why `rc doctor` says so). Its layers are ADR-032's own D2, D3, D6 and D7; its residuals are the verb set and the pre-epic window, both named in the row.]

> [ADR-030, 2026-07-27: EVOLVED — the exfil axis gains **two content-level layers** for *project* secrets in the mounted workspace tree, which were previously defended by the egress-firewall row alone: **Class-C masking** (ADR-030 D4 boot-time `ro` overmount) reduces what is readable in-cage, and **Class-A non-possession** (ADR-030 Tier 2, the ADR-029 D5 `--secret` mechanism generalized to a project credential) keeps a wire-bearer's real value off the guest. Both are opt-in (ADR-030 D2's zero-work-default gradient); neither is default for project secrets. **Reflection residual (observed live, spike S2, `rip-cage-x640`):** a bound host that *reflects* the substituted real value in its response body defeats Class-A non-possession — the guest reads the real value back, and the violation guard (which keys on the placeholder) is blind, so the reflected value can then ride egress to any allowlisted host. Prompt-injection-relevant: an injected agent could deliberately elicit reflection via error pages / echo endpoints. Probe complete (`rip-cage-x640`, 2026-07-27): msb 0.6.4 has **no** response-path scrubbing — verified in the upstream secret-handler source (substitution is outbound-only) — so the gap is genuine, not config-closable. Interim operational guidance is in `docs/reference/secret-posture.md`; an upstream feature request (Daytona-style response scrubbing) is drafted and tracked in `rip-cage-yk3s`, pending human authorization to file. This residual is part of D2's threat surface, not a closed layer.]

**Named residual (rip-cage-t7cu, 2026-07-06):** Claude Code's workspace-trust gate (`checkHasTrustDialogAccepted`) keys off `~/.claude.json`'s `projects[<cwd>].hasTrustDialogAccepted` (checked for the exact cwd and every filesystem ancestor up to `/`) — it is a **per-path**, not per-content, trust flag. Because rip-cage always mounts the workspace at the fixed in-container path `/workspace` regardless of which host project a cage corresponds to, this key structurally collapses across every cage that shares the same `~/.claude.json`: the first cage (any project) for which a user accepts the trust dialog persists `projects["/workspace"].hasTrustDialogAccepted:true`, and every later cage carrying that same file inherits pre-accepted trust regardless of that cage's actual workspace content. This is a property of rip-cage's fixed mount path, not of any single ADR-024 layer decision, and it predates t7cu — it already applied to every possession-posture (`auth.per_tool.claude: real`) cage. t7cu's effect is to extend its reach: non-possession cages previously never carried `~/.claude.json` at all (mount fully suppressed) and so were incidentally immune (no `projects{}` map existed for the dialog to consult); after t7cu they carry the real file (read-only) when the host has one, and so can inherit the same collapsed trust state. **Accepted, not fixed here:** (1) the egress firewall row above already blocks the network-layer exfil (base-URL redirect) this gate exists to prevent, independent of trust-dialog state; (2) under non-possession specifically, the credential riding along is a worthless placeholder token, so a bypassed-trust early redirect captures nothing of value. Closing the root cause (fixed `/workspace` mount path causing project-key collapse) is out of scope for a credential-gate re-scope bead — it is a candidate for its own future bead if the residual is judged to need active closure.

> [2026-09-30, rip-cage-7812 + rip-cage-ik49: EVOLVED — the collapse above no longer rests on a human's one-time acceptance. Init (the claude recipe's hook `10-claude`; 0.15.0 and 0.16.0 lacked it, rip-cage-ps30) writes `projects["/workspace"].hasTrustDialogAccepted: true` into the writable `.claude.json` claude reads, on every boot of a base-image cage that uses the default two-line `.claude.json` seed, and the `examples/claude` recipe's session wrapper writes it into each session's copy. Such a cage therefore starts with `/workspace` trusted, whatever the host file says. The one exception is a cage whose config mounts the whole host `~/.claude`: init writes nothing into an operator mount (ADR-019 D3, `docs/reference/config.md` whole-`~/.claude` bullet), so there the trust state is whatever the host file carries. Both acceptance reasons above hold unchanged: the egress allowlist blocks the base-URL exfil the dialog guards against, and under `--secret` the guest holds only a placeholder token. It also answers the ADR-029 re-verify below: under msb the key and the fixed path resolve as they did under Docker — `tests/test-claude-unattended-start-live.sh` U13c shows the dialog return when the key is removed. Since rip-cage-ps30 the hook also keeps, across boots, every path already marked trusted in that agent-writable file (the path and the flag, nothing else); the wrapper's session copies always did. Neither acceptance reason depends on which path is trusted.]

> [ADR-029: RE-VERIFY, not decided — msb guests also mount the workspace at a fixed guest path, so this residual survives *conceptually* (the structural cause — a fixed mount path collapsing a per-path trust key — is not itself Docker-specific). Whether `~/.claude.json`'s trust-dialog key and mount path resolve identically under msb is unconfirmed; this is flagged for re-verification at cutover, not assumed to carry over unchanged.]

**Rationale:** distinct enforcement layers cover distinct axes. Naming the axes explicitly avoids "layer X protects against prompt injection" hand-waving — each layer's contribution to each axis is auditable.

**What would invalidate this:** discovery of a third axis (e.g., agent-to-agent compromise via shared workspace) that doesn't fit either name. Threat model gets extended; the two-axis carve-out narrows.

### D3: Hostile-input vectors named explicitly

**Firmness: FIRM**

The threat model names the following hostile-input vectors so layer design can target them:

1. **Web fetches by the agent** — `curl`, `wget`, MCP fetch tools, language SDK HTTP clients.
2. **Fetched/cloned repository content** — READMEs, code, comments in repos cloned during work.
3. **Third-party MCP server outputs** — any MCP server the agent loads contributes both tools and tool-result content; both can carry injection.
4. **Workspace files authored by other agents or fetched externally** — files in `/workspace` written by sibling agents, downloaded artifacts, package READMEs.
5. **Package-install scripts** — `npm install`'s post-install scripts, `pip install`'s `setup.py`, equivalents in other ecosystems.

**Rationale:** enumeration enables targeted layer design. "Hostile input could come from anywhere" produces vague, defense-in-depth-by-default designs; named vectors produce layer assignments. Out-of-scope vectors (e.g., side channels, hardware-level attacks) are excluded by D4.

**What would invalidate this:** a real exfil incident via a vector NOT on this list, demonstrating the list is non-exhaustive in ways that matter. Vector added; layer assignment re-derived.

### D4: Explicit out-of-scope items

**Firmness: FIRM**

The following are EXPLICIT non-goals — not oversights:

1. **Motivated targeted attacker with persistent toolkit.** Same explicit non-goal as before D1. Rip-cage is not a security boundary against someone studying internals to build bypasses.
2. **Adversarial agent.** Agent intentionally working against the user. Same explicit non-goal. The threat class admitted in D1 covers *non-adversarial* agents following hostile instructions; it does not cover agents whose own goals are hostile.
3. **Novel injection vectors that bypass every named layer.** Implicit in "limits blast radius, doesn't make agents safe." Not pursued further at the threat-model level.
4. **Side channels.** Timing, power analysis, hardware-level attacks. Out of scope by default for any practical software boundary.

**Rationale:** explicit non-goals prevent scope creep at layer-design time. A future bead arguing "we need to defend against X" should check this list before assuming it's in scope.

**What would invalidate this:** a real incident in any of the named non-goal classes that the user judges should be in-scope. Non-goal list narrows; new threat class admitted; layer design re-evaluated.

### D5: Implicit assumption preserved — injection-affected agent is still "trying to do its job"

**Firmness: FIRM**

The cage's layers assume the agent, even when its instructions are hijacked by injection, is still trying to do its declared job. Specifically:

- A blocked action surfaces as a refusal the agent will tell the user about, not as something the agent silently routes around.
- Self-describing error messages (per ADR-001 fail-loud and per the epic's host-agent-fix-path discipline) are useful: the agent reads them and acts on them in good faith.
- "Layers, not walls" remains coherent: each layer raises friction for a specific harm class; an honest agent (even an injection-affected one) does not coordinate across layers to find a bypass.

This assumption is what distinguishes D1's threat class from "adversarial agent" (D4 #2). An adversarial agent would defeat layers-not-walls by treating refusals as obstacles to route around. The injection-affected agent, by definition, has goals compatible with the user's; only its instructions are hostile. The instructions are subject to the same friction layers apply to honest mistakes — that's what makes the layers work.

**Rationale:** without this assumption, "layers not walls" collapses; every layer would need to be a wall (because the agent would otherwise bypass it), and the cage would have to satisfy a much harder design problem. The assumption is load-bearing for the existing philosophy AND for D1's admissibility.

**What would invalidate this:** evidence that injection-affected agents in practice do coordinate-across-layers to bypass (e.g., a prompt-injected agent that, when egress is blocked, switches to writing exfil data into a git commit that the user later pushes). At that point, the line between "injection-affected" and "adversarial" effectively collapses for that vector, and either the threat model or the layer set needs to harden.

### D6: MCP posture — CLI-over-bash is the blessed integration path; third-party MCP servers are allowed-but-unsupported (acknowledged residual risk)

**Firmness: FLEXIBLE** *(added 2026-06-09, rip-cage-b4c — retires the MCP-server-trust research bead via its "acknowledged-residual-risk" option.)*

Rip-cage's **blessed** way for an in-cage agent to reach a service or tool is **CLI-over-bash** — invoking the service's own command-line interface over the agent's bash tool, not loading it as an MCP server. This is the integration-side counterpart to [ADR-019 D9](ADR-019-pi-coding-agent-support.md) (bash-only agents reach in-cage daemons via the daemon's CLI) and [ADR-005 D7](ADR-005-ecosystem-tools.md) (a daemon's optional `mcp_fragment` reaches MCP-capable agents *only*); here it is elevated from "how bash-only agents cope" to "the preferred path for *all* agents," because it is agent-agnostic (works for any agent with a bash tool, pi and Claude alike) and rides the cage's existing bash + egress controls rather than MCP's separate process/declaration surface.

Consequences of the posture:

- **Third-party / user-added MCP servers are NOT a blessed surface.** They remain *allowed but unsupported*. An agent (or user) that loads one accepts the MCP hostile-input vectors already named in D3 (tool-declaration injection, tool-result injection) and — for **host-placed** MCP only — possible out-of-proxy egress. Rip-cage does not certify, sandbox, or gate them.
- **In-cage MCP egress is already contained, so the residual exposure is narrow.** A MCP server running *inside* the cage has its network egress intercepted by the L7 egress firewall (ADR-012) like any other process — the firewall is network-layer and process-agnostic, so MCP-origin traffic is not special. The genuinely-uncovered case is therefore only **host-side MCP placement** (e.g. a `host.docker.internal` shim), which originates outside the cage's network namespace and so escapes the cage firewall. That narrow gap is the acknowledged residual risk.
- **The `meta-skill` skill-server (`skill-server.py`) is the one *sanctioned* in-cage MCP server and is out of scope of this posture.** It is a harness-internal skill-discovery shim with **no network egress** (it reads mounted skill files), transient by design — slated for replacement when the official `ms` tool ships Linux binaries ([ADR-002 D18](ADR-002-rip-cage-containers.md)). It is not a third-party trust surface and is not what "MCP not blessed" refers to.
- **No MCP trust machinery is built at this time** — deliberately no MCP allowlist analogous to `network.allowed_hosts`, no per-server / per-tool trust, no nested MCP sandboxing.

> [ADR-029, LANDED: this decision's own rationale below restates its "L7 egress firewall" / "cage's network-layer firewall" reference as msb VM-boundary capture, post-cutover: msb's `--net-default deny` + `--net-rule` + DNS default-deny is the mechanism that neutralizes in-cage MCP egress, in place of ADR-012's (now-retired) SNI router.]

> [ADR-032, 2026-11-06: EVOLVED — the **host-placed shim residual** above now has a declared, verb-scoped path: [ADR-032](ADR-032-host-tool-line.md) D1/D3 give a cage a typed call to a host command, declared host-side and run as argv. This narrows the residual rather than removing it: an undeclared host-placed shim is still outside every layer here. Nothing in this decision's CLI-over-bash posture changes.]

**Named residual (ADR-032 D2, 2026-11-06) — the pre-epic mount window.** A cage created before ADR-032 with `~/.local/state` (or a parent of it) mounted read-write keeps that mount until its next `rc up`, which refuses it; until then the cage can see a state directory that another cage's first host-tool declaration creates, and so could rewrite that cage's normalized declaration or redirect rc's stop. To close it, drop the read-write `~/.local/state` row from the config (the next `rc up` refuses that row before any msb call, naming the directory), then recreate the cage (`rc up --replace`).

**Named residual (ADR-032 D6 Isolation, first recorded here 2026-11-06) — host-side code a cage can influence.** Every host binary rc runs lives somewhere, and a cage that mounts that somewhere read-write can rewrite it for the next `rc up`. A cage whose workspace is the rip-cage checkout could edit `rc`, `cli/*.sh` and the gatekeeper; since 2026-12-27 `rc up` refuses a writable config mount of the folder `rc` runs from (`rip-cage-rsh9.8`, `caa5deb`, [ADR-031](ADR-031-opinionated-distribution-of-microsandbox.md) D5(a)). Still open: a cage that mounts `~/.local` can edit `rc` and `msb` in `~/.local/bin`; a declared tool's own install is checked against *this* cage's mounts only, so a second cage of the same operator can mount it. The host runs the edited file on its next `rc up`. No ADR-024 text named rc's own source before this note. One operator, one trust domain; this is the same blast-radius posture as the host-placed shim, and the one instruction that follows is: **keep `~/.local`, the rc checkout and every declared tool's install out of your mounts.**

**Named residual (rip-cage-p4ss.3, 2026-12-28) — project config that host programs run commands from.** [ADR-002](ADR-002-rip-cage-containers.md) D11 locks the listed files that exist at the root of a read-write mount when the cage is created. An injected agent can still plant a command for a host program through what a mount cannot reach:

- **A listed file that does not exist at launch.** A mount needs a target and rc makes no file in a project, so the guest can create it. `rc up` names each one.
- **A symlink at a listed path or at a folder above it.** The guest can replace the link itself. `rc up` names each one.
- **A listed file in a plain subfolder**, such as `packages/app/.vscode/`. Only mount roots are locked, and `rc up` does not name these. A nested git repo is hidden whole (D11).
- **A script that a locked file points at.** `.claude/settings.json` may name `./scripts/hook.sh`, which stays writable, like any project code the host runs.
- **The operator's own choice:** a read-write config line that puts something else at or above a listed path; one that shows a listed path, or a folder holding one, a second time (`<project>/.pi:/pi2`), where it stays writable; one for a folder inside a locked one (`.pi/factory`); or a copy of the list without its `lock` lines. `rc up` warns by name about a line that shows a listed path a second time, and says so when the list has no `lock` lines.
- **A cage created before the lock, or before the file appeared,** until `rc up --replace`. `rc up` names the paths. The cage may have written a file that appeared later, so read it before you lock it.
- **Another spelling on a case-insensitive host disk (macOS default); untested.** The locks are by exact name. A guest write to `.MCP.json` or `.PI/x` goes through the writable folder above, and the host disk probably resolves it to the locked file. Reasoned, not run on a Mac.
- **Files that are not on the list.** `mise.toml` without the dot is the known one: mise reads it like `.mise.toml`, and locking it would stop an agent from adding a tool or a task to the project's main mise file. Left open so agents can edit it (brain:rip-cage, 2026-12-28).

What to do: look at any of these that a cage added or changed before you open the project with those programs on the host.

**Named residual (rip-cage-jnxo.3, accepted 2026-12-27) — the image download is trusted by tag.** `rc` pulls the cage image from GHCR by its version tag (`_pull_or_build` in `cli/build.sh`) and checks no digest and no signature; releases publish none. Whoever can write that package can put another image under a published tag, and every cage created from a fresh pull then runs it, guard binaries and floor probe included. The release workflow refuses to overwrite a published version ([ADR-008](ADR-008-open-source-publication.md) D4), which stops an accident, not someone holding a package-write credential. Accepted because one person publishes and the users are people that person knows; `rc build` from a checkout avoids the download. Revisit when a second person can publish, or when rip-cage has users the maintainer does not know; the design options are in the [tap release-path review](../2026-10-03-tap-release-path-review.md), ADR proposal 1.

**Rationale:** the scary part of an untrusted MCP server is covert exfil, and the cage's network-layer firewall already neutralizes that for anything running inside the cage (pre-cutover, [ADR-012](ADR-012-egress-firewall.md)'s SNI router; post-cutover, the msb VM-boundary capture per [ADR-029](ADR-029-msb-migration.md) D2). The remaining hole (host-placed MCP) is not reachable by anything rip-cage ships today. Building a trust system for a surface that is (a) already firewall-covered in its common placement and (b) not used as a blessed path would be over-engineering against the cage's stated threat model (D4 #2 agent-not-adversarial; CLAUDE.md "layers not walls / 80/20 / autonomy is the product"). CLI-over-bash gives the same capability through a path the cage already governs.

**Alternatives considered:**

| Approach | Pros | Cons |
|---|---|---|
| **Declare CLI-first posture; third-party MCP allowed-but-unsupported (this decision)** | Zero new code; closes the open research item; consistent with the just-landed CLI-over-MCP integration decisions; rides existing egress controls | Names a residual risk (host-placed MCP) it does not close; relies on users not treating MCP as a supported surface |
| Same posture **plus** close the host-side out-of-proxy egress gap now | Turns the named residual into a mitigated one | `reasoned:` rejected for now — no host-placed MCP server runs in any cage today, so the gap is not reachable by anything shipped; deferred behind revisit-trigger 1 rather than built speculatively |
| Full MCP trust model — MCP allowlist + per-server/per-tool trust + nested sandboxing | MCP becomes a first-class governed surface | `reasoned:` over-engineered against the threat model — in-cage MCP egress is already firewall-caught, so most of the machinery defends a surface the network layer already covers; `direct:` CLAUDE.md philosophy ("layers not walls / 80/20-not-100/0") treats this kind of wall-building as the over-strict failure mode |

**What would invalidate this** (revisit triggers):

1. Rip-cage decides to **support host-placed MCP servers** as a blessed surface → then the host-side out-of-proxy egress gap must be closed (it is currently the named residual).
2. A concrete need arises to run an **untrusted third-party MCP server as a first-class / blessed surface** — at which point per-server trust becomes worth its cost.
3. **pi (or another bash-only agent) gains a native MCP client** — MCP becomes a default reach path again, and "CLI-first" stops being the universal answer. **Fired 2026-12-24 (rip-cage-r2rq):** pi has had an MCP client since 0.99 and the image now pins 1.11. This decision stands unchanged until the revisit, `rip-cage-ncg5`. (The ADR-019 D8 guard-parity check does not see MCP tools, so it would not have reported this.)
4. The threat model shifts to admit an **adversarial** (not merely injection-affected) agent (D4 #2 narrows) — a hostile agent could use an MCP server as a deliberate exfil channel, which CLI-first does not prevent.

## Consequences

**Positive:**
- Layer design across the security stack has a coherent threat-model target. Each layer's contribution to each axis is auditable per D2's table.
- Existing FIRM ADRs (012 D1+D8, 017 D1, 019 D4) can evolve coherently in place under this threat model without supersession chains.
- The cage's philosophy ("layers not walls / 80/20") gains an explicit threat-class without changing shape.

**Negative:**
- Several existing FIRM decisions need in-place evolution to remain coherent under D1. The brainstorm-converged epic (filed alongside this ADR) carries that evolution work.
- "Out of scope" items (D4) require active enforcement at design-review time — future beads will be tempted to expand the threat model implicitly. The explicit non-goals list is the gate.

## Carry-forward

- `docs/reference/safety-stack.md` and `CLAUDE.md` philosophy section reference this ADR.
- The epic implementing the layer changes (egress whitelist + observe-mode + DNS inspection + HTTP/3 block + ssh-agent scope + pi parity + workspace-trust + agent-first CLI for the fix path) is the immediate consumer.
- Future ADR work touching any in-cage safety layer references this ADR's threat model unless explicitly diverging.

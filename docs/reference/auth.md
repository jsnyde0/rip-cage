# Auth

Rip cage runs Claude Code on your subscription through one long-lived token you save once on the host. No API key required.

**Claude Code's login reaches the cage through exactly one mechanism: msb `--secret`.** The guest never holds the real token — only a placeholder, substituted on the wire toward `api.anthropic.com`. There is no possession path and no fallback. `rc doctor <cage>`'s `auth` probe confirms a live cage is authenticated.

Proven for the real Claude Code CLI by the July spike [`docs/2026-07-09-msb-spike-claude-nonpossession.md`](../2026-07-09-msb-spike-claude-nonpossession.md) (`rip-cage-cmqb`): placeholder-only in the guest environment and `/proc`, wire-level substitution toward `api.anthropic.com` confirmed with a real completion.

---

## The one mechanism

The shipped template declares:

```yaml
secrets:
  CCTOK:
    allow:
      - "api.anthropic.com"
    substitution:
      headers: true
      header_fields: ["authorization"]

env:
  CLAUDE_CODE_OAUTH_TOKEN: "\x24MSB_CCTOK"
```

msb injects the real value on the wire toward `api.anthropic.com` only; the guest holds the placeholder, `$` + `MSB_CCTOK` — on disk, in its environment, in `/proc`. The config writes it as `"\x24MSB_CCTOK"`, which YAML decodes to the same string (measured on msb 0.7.4).

**The placeholder is never spelled verbatim in `docs/reference/`, the README, the template or the skills.** A caged agent that reads such a text and quotes it puts the placeholder into its next model request body, and that body stays in the conversation history for every later call. Measured on msb 0.8.5, rip-cage's floor (`rip-cage-hmm4`, 2026-12-21, fake secret values, a stock-template `CCTOK` entry): a body carrying `$` + `MSB_CCTOK` passes unchanged toward `CCTOK`'s own allowed hosts (`api.anthropic.com` answered its own 401; an echo host bound to `CCTOK` returned the placeholder unsubstituted), so Claude Code quoting its own placeholder is now harmless (upstream #1700, msb 0.7.5). The same body toward any host its secret is **not** bound to is refused with a 403 `secret_policy_denied`, and so is another secret's placeholder toward `api.anthropic.com`. A cage often binds more than one secret (the stock image ships Claude Code and pi; the template binds `CCTOK` by default), so a pi agent on OpenRouter that quoted `$` + `MSB_CCTOK` would have every later call refused, losing its session. The guarded text is read by whichever agent is caged, so the rule stays for every name, `CCTOK` included: the prose says `$` + `MSB_<NAME>` and the YAML says `\x24`. `tests/test-no-verbatim-placeholder.sh` holds that line. Revisit it if msb stops refusing a bound secret's placeholder toward a host it is not bound to (a `passthrough` list per secret, msb 0.7.0 #1356, lifts it for named hosts only). `init-rip-cage.sh` reads only what the config mounted; it never touches a keychain, and there is no Claude credentials file in the guest.

### msb version floor

rip-cage needs **msb 0.8.5 or newer**. Before 0.8.5 (from 0.7.16), a program built or installed inside the cage onto a shared mount (a binary compiled into `/workspace`, a mise toolchain in its volume) fails to run: Permission denied, exit 126 ([superradcompany/microsandbox#2121](https://github.com/superradcompany/microsandbox/issues/2121), fixed by #2125); raised from 0.8.4 by rip-cage-t4d9. Before 0.8.4, msb forwards non-HTTP bytes sent inside an intercepted TLS connection to a name-allowed host, and runs secret substitution on them ([superradcompany/microsandbox#2186](https://github.com/superradcompany/microsandbox/issues/2186), fixed by #2192). The shipped template runs exactly that shape: `strict` on by default, CCTOK bound, so msb intercepts. 0.8.2 also stopped hostname-allowed UDP (QUIC) slipping past `strict` (#2164). Raised to 0.8.4 from 0.7.8 by rip-cage-i66t. Upgrading to 0.8.x has a one-time step: an image an older msb loaded cannot start a **new** cage until it is loaded again (`rc build`, or `docker save <image> | msb load --tag <image>`); `rc up` names this when it happens. Existing cages resume as they are.

The 0.7.8 floor before it came from the template's header scoping. The shipped template scopes CCTOK to the `Authorization` header with `substitution.header_fields`, a key msb ships from 0.7.8 ([superradcompany/microsandbox#1639](https://github.com/superradcompany/microsandbox/pull/1639)); an older msb refuses that config or substitutes into every header, where a host that echoes a header hands the real token back ([secret-posture.md](secret-posture.md#the-header-echo-leak), rip-cage-2a7t). The earlier floor, 0.7.4, came from msb 0.7.3: on it the `--secret` substitution drops any TLS request whose body contains a `%` — the guest sees `unexpected eof` and claude reports `API Error: Connection dropped (ECONNRESET)` — and claude's real requests always carry one, so a CCTOK-bound cage cannot make a single model call ([superradcompany/microsandbox#1664](https://github.com/superradcompany/microsandbox/issues/1664), fixed in 0.7.4). `rc up` refuses an older msb and names the upgrade, `msb update`, which restarts running cages. `rc doctor --host` shows the installed version against the floor. The floor is one constant, `RC_MSB_MIN_VERSION` in `cli/lib/msb_runtime.sh`.

`rc up` also refuses when it cannot read a version out of `msb --version` (`MSB_VERSION_UNREADABLE`), and quotes what msb printed. The floor guards a secret leak, so a version rc cannot check does not pass.

### The token, and where it lives

The shipped default is the **long-lived** token from `claude setup-token`: saved once, nothing to refresh, so it suits an unattended cage. The steps below set it up. A regular `/login` token also works, for about 8 hours at a time ([below](#a-regular-login-token)).

Get one, once, on the host, then save it to `$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK` (typically `~/.config/rip-cage/secrets/CCTOK`), mode `0600`, host-side, outside every cage mount ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5(a)):

```bash
claude setup-token
# paste the printed token into the file above, then:
chmod 600 ~/.config/rip-cage/secrets/CCTOK
```

`rc up` reads that file and exports it for msb, so an unattended run needs no pre-export.

For every `secrets:` name, `rc up` reads the value only from a regular file you own with mode `0600`, in a secrets directory that is yours and not writable by group or others; a symlink, a looser mode or a writable directory is named in a warning, the value is not read, and msb then fails loud on the unset variable. A `0700` directory is recommended; `0755` is not refused (rip-cage-rsh9.13).

A cage config mount that equals, lies inside, or contains `$XDG_CONFIG_HOME/rip-cage/secrets` is refused before any msb call (`SECRETS_DIR_INSIDE_MOUNT`), and `rc up`'s printed suggestion for a skill-symlink row never names a source that would be, contain or lie inside it (it names the target alone, or none) — either way, the file above never rides into a cage as a mounted directory.

### `rc auth`

```bash
rc auth
```

A no-prompt check of **every secret the cage config declares**. `rc auth [--conf FILE] [path]` resolves the config exactly as `rc up` does (`path` defaults to `.` and goes through the same validation; then `--conf`, else `RC_CAGE_CONF`, else `projects/<cage>.yaml`). With none of those set and no project config yet (onboarding, right after saving the token), it checks the secrets the shipped template declares and prints `no project config yet; checking the shipped template's secrets`. rc names no secret itself. The secrets directory must be owned by you and not group/other-writable (the same rule `rc up` applies before reading any file). Each secret passes when its name is exported in your environment (a plain shell variable does not count), or when `$XDG_CONFIG_HOME/rip-cage/secrets/<NAME>` is a regular file (a symlink is refused) that you own, mode `0600`, readable and non-empty. It never prompts, never opens a browser, never reads a keychain. On failure it exits non-zero and names the first bad secret, its file and the problem (`--output json`: code `AUTH_SECRET_INVALID`, formerly `AUTH_CCTOK_INVALID`). A config with no `secrets:` block passes; one whose secrets block cannot be read fails closed. JSON on success: `{"status":"ok","config":<file>,"template":<bool>,"secrets":[<names>]}` (before rip-cage-n7kw.12.2 it was `{"status":"ok","file":<file>}`).

rc checks no value's shape (the setup-token shape check was retired 2026-12-15, ADR-031 D3): a wrong Claude token shows as a 401 on the first call. The `cage-config` skill's done condition runs one real prompt to catch it.

`rc up` runs the same check on every declared secret before any msb call (`--dry-run` included), and fails loud rather than handing an unauthenticated cage to a walk-away run.

### A regular `/login` token

The access token of an ordinary host `/login` rides the same `CCTOK` swap (measured by `rip-cage-i98t`, 2026-10-27, Linux, msb 0.7.8: a real turn completed and the guest held only the placeholder). It lasts **8 hours**, and the cage cannot renew it, because the refresh token stays on the host. Claude Code on the host renews the login; you then hand the cage the new value:

```bash
# start with the host's current login (Linux path; the macOS keychain was not measured)
CCTOK=$(jq -r .claudeAiOauth.accessToken ~/.claude/.credentials.json) rc up <project>

# later, once the host has renewed it: swap the value on the running cage, no restart
CCTOK=$(jq -r .claudeAiOauth.accessToken ~/.claude/.credentials.json) \
  msb modify <cage> --secret CCTOK@api.anthropic.com
```

An exported `CCTOK` wins over the secrets file. The `msb modify` above names no substitution option, so the config's header scoping is kept (`msb modify --help`, 0.8.5). rc ships no refresher: a run longer than the token's remaining life needs you, or a host-side timer of yours, to do the second step. A value the API rejects shows as a 401 on the next call; how a session behaves at the moment of expiry was not measured.

### Switching accounts

Replace the contents of the CCTOK file with the other account's setup-token (same command as above), `chmod 600` again, then recreate:

```bash
rc up --replace <project>
```

A cage already running does not pick this up live — the value is read once, at launch. For rotating between several accounts, see the [multi-account rotation guide](../guides/multi-account-rotation.md).

### `rc doctor`

```
  auth           : OK — CLAUDE_CODE_OAUTH_TOKEN present (msb --secret placeholder, non-possession)
  auth (host)    : OK — CCTOK (0600 files or exported)
```

`auth` is the in-cage probe (needs a live cage). It reads the cage's config and checks every `env:` variable that carries a declared secret's placeholder (`$` then `MSB_<NAME>`): OK when each is set in-cage, FAIL naming the missing ones. With the shipped template that is `CLAUDE_CODE_OAUTH_TOKEN`, bound to `CCTOK`. `n/a` when the config binds no secret to an env var (a cage that passes `ANTHROPIC_API_KEY` with `--env-file` has nothing for it to check); WARN when the config cannot be read. rc names no agent's variable here. `auth (host)` is the host-side counterpart: the same check `rc auth` runs, looping every secret the cage's config declares (`n/a` when it declares none, so an API-key cage never shows FAIL; FAIL names the first bad one). JSON: `probes.host_auth`, next to `probes.auth`. `rc doctor` needs an existing cage; before anything boots, run `rc auth` directly.

---

## API key — still possession

`rc up --env-file <path>` with `ANTHROPIC_API_KEY` set in that file works, and reaches the guest as a real value — this one **is** possession, not the `--secret` mechanism above. Use it if you'd rather authenticate with a plain API key than a Claude login.

The shipped template always declares `secrets: CCTOK`, so `rc auth` and the `rc up` pre-check refuse by default until the file exists — to use `ANTHROPIC_API_KEY` instead, pass it with `rc up --env-file <path>` and delete the `secrets: CCTOK` block and the `CLAUDE_CODE_OAUTH_TOKEN` env line from this cage's config (the template's comment above `CCTOK` says the same). A key exported in your shell does not reach the cage.

Full model for credentials you nominate yourself, including the shapes `--secret` does not protect: [secret-posture.md](secret-posture.md).

---

## pi auth

**rc never mounts the host's `~/.pi/agent/auth.json`.** That file holds every login the operator's pi has made, the Anthropic subscription included, and a read-write bind would let the guest rewrite a host file. pi's state dir is `PI_CODING_AGENT_DIR=/home/agent/.pi/agent`, cage-local ([ADR-019](../decisions/ADR-019-pi-coding-agent-support.md) D1; the pi recipe's Dockerfile snippet sets it, and `rc up` still sets it until the stock image carries that line). The cage-config skill never writes a row for `auth.json` either.

**Provider API keys ride msb `secrets:`** in the project config, the same mechanism as the Claude login above: a `secrets:` entry binds the key to the provider's host, an `env:` line exposes the placeholder under the variable name pi reads (for example `OPENROUTER_API_KEY`), and `network.allow` carries the provider's `:tcp:443` line. The guest holds only the placeholder. How to write the entry and where the value lives on the host: the [`cage-config`](../../.claude/skills/cage-config/SKILL.md) skill.

**Subscription logins** (openai-codex) ride the same `secrets:` path: the operator's host pi keeps the real token fresh, and `examples/pi-providers/codex-secret.sh` copies it into a secret file and writes the placeholder `auth.json` the cage mounts `:ro`. Recipe: [`pi-providers.md`](../../.claude/skills/cage-config/recipes/pi-providers.md).

**Providers.** pi supports OpenAI, Gemini, Mistral, Groq, Cerebras, xAI, OpenRouter, Azure OpenAI and more — see [pi's provider docs](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/providers.md). A provider key exported in the host shell does **not** reach the guest: `rc up` forwards no provider API-key variable, so a `secrets:` binding is the non-possession path for a provider key ([ADR-019](../decisions/ADR-019-pi-coding-agent-support.md) D5). Two explicit acts put the real key in the guest (possession): `rc up --env-file` ("API key — still possession" above), or a literal value in the config's `env:` block — rc does not check that an `env:` value is an msb placeholder. `rc up` forwards no pi variable from your shell; a knob such as `PI_SKIP_VERSION_CHECK` is an `env:` line in the cage config (the template shows it).

**A cage created before this change** carries the old read-write `auth.json` mount until `rc up --replace` recreates it; `rc up` on such a cage resumes it as-is and does not flag the mount.

**A cage created while a provider key was exported in the host shell** — before the passthrough retired (rip-cage-rsh9.4) — keeps that real key in its guest env on every plain resume: `msb start` takes no env, and a stopped cage converges only when its config file changes. `rc up --replace` recreates it without the key; `rc up` does not flag it.

### Subscription auth — read before using

> Subscription OAuth logins raise policy questions. rc ships a path for openai-codex only (the recipe above); it ships none for the Anthropic subscription.
>
> - **pi → Anthropic OAuth (Claude Max/Pro):** this sends subscription credentials through a third-party harness. Anthropic's January 2026 enforcement action against third-party Claude access tools applies; review the [Anthropic Consumer Terms](https://www.anthropic.com/legal/consumer-terms). Do not use pi with the Anthropic subscription.
> - **pi → OpenAI Codex (ChatGPT Plus/Pro):** pi's own docs carry a "personal use only" statement for this flow. Driving automated agent sessions with it sits in a gray area under the [OpenAI Service Terms](https://openai.com/policies/service-terms/).
>
> There is no runtime banner for this ([ADR-019](../decisions/ADR-019-pi-coding-agent-support.md) D6). The callout lives here, findable and version-controlled.

### Why rip-cage ships no paranoid mode

A related project takes the opposite approach: an `LD_PRELOAD` syscall firewall, a V8 filesystem hook, a SUID vault binary, and removal of `su`/`mount`/`passwd`. Rip cage deliberately declines all of it ([ADR-019](../decisions/ADR-019-pi-coding-agent-support.md) D7).

That project targets a motivated attacker. Rip cage's threat model is an autonomous agent's *accidents*, plus injected instructions it follows in good faith. Adversarial mitigations add fragility and detection-evasion-flavored UX: a write blocked at the `LD_PRELOAD` level makes an agent retry and fail confusingly, which trades away the autonomy the cage exists to protect. The layers rip-cage already runs catch the realistic failure modes.

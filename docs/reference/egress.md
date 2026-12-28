# Network egress

Every cage boots **default-deny**. Nothing leaves it except the hosts its config names.

This is msb's, at the VM boundary — not a process rip-cage runs inside the cage. What rip-cage adds is the repair loop that makes default-deny livable: when something is blocked, `rc doctor` tells you the exact line to add.

## The allowlist

```yaml
network:
  policy: none
  allow:
    - "api.anthropic.com:tcp:443"
    - "github.com:tcp:443"
```

`policy: none` **is** msb's deny-everything-not-listed. `rc up` refuses, before any msb call, a config that does not declare it.

### Strict hostname checking (msb 0.7.3+)

msb 0.7.3 turned `network.strict` on by default. (rip-cage's msb floor is 0.8.5; see [auth.md](auth.md#msb-version-floor). The 0.7.3 measurements below were not re-run on a later msb.) Under it, an HTTPS request to a host allowed by **name** is checked against the request's real authority (the `Host` inside the TLS session), not just the name the guest put in SNI. That check needs TLS interception, and msb intercepts while the config binds a secret.

Measured on 0.7.3:

- **The template works as shipped.** Its CCTOK secret turns interception on, so every allowed name connects under strict.
- **A config with no `secrets:` entry breaks.** Every allowed HTTPS host fails at the handshake: `curl: (35) TLS connect error ... unexpected eof`. The trace log carries `TCP egress denied by strict hostname policy sni="<host>"` at debug level; `rc doctor` mines it into a `STRICT-HOSTNAME` clause naming the host and the `strict: false` fix.
- **`strict: false` under `network:` fixes that shape**, and default-deny still holds: unlisted names do not resolve, unlisted raw IPs do not connect. It is not free: without strict, a name-allowed connection is trusted on the guest's SNI, which leaves room for domain fronting through a CDN the allowed host shares. That is msb 0.6.x behaviour.
- **A non-TLS stream or a bare-IP HTTPS call to an IP- or CIDR-allowed target on port 443 connects, then stalls, while a secret is bound, strict on or off.** Raw MTProto to a CIDR-allowed `149.154.167.51:443` and `curl https://1.1.1.1/` to an allowed `1.1.1.1:443` both connected, then hung until the client timed out. The trace log shows msb's TLS proxy holding the connection (`TLS proxy task ended ... error=channel closed` or `SNI extraction timed out`, debug level), never the strict-policy line, so nothing names the cause; `strict: false` changed nothing. The same allowed IP on port 80 answered a plain-HTTP request, and an unlisted IP was refused at connect. TLS naming a host to an IP-allowed target was not measured. `--tls-bypass` takes domains only. Measured 2026-09-29 on msb 0.7.3, template config with its secret bound.

**Port 80 carried a non-TLS, IP-only protocol (MTProto) past that stall.** The stall was measured on 443 only; the same IP- or CIDR-allowed target on `tcp:80` passed a raw stream through while a secret was bound. Measured inside a CCTOK-bound cage, strict on by default, with `"149.154.160.0/20:tcp:80"` and the other Telegram DC CIDRs on `:80` allowed: a raw TCP connect to `149.154.167.51:80` succeeded while `:443` (not allowed) was refused, and Telethon 1.43 over `ConnectionTcpFull`, with the session pinned by `session.set_dc(2, "149.154.167.51", 80)`, completed the auth-key exchange and `help.GetNearestDc` answered `NearestDc(country='DE', this_dc=2)`. This works only while the **client itself stays on port 80**: a Telethon session stores port 443 by default, and a DC migration (media served from another DC, say) takes addresses from Telegram's config, which often say 443 — and 443 stalls as above. Allowing the CIDR on `:80` opens the path; the client has to be pinned to it. Measured 2026-09-29 on msb 0.7.3 by the switch-berlin dogfood agent (`rip-cage-xrrh`).

`rc up` warns, naming the line, when a config binds no secret and does not set `strict`. msb accepts the key from 0.6.18 on; older msb refuses a config that carries it.

### Rules that open more than one host

`"<hostname>:tcp:443"` is the only rule shape with every check on it: msb answers DNS for that name alone, intercepts the TLS session while a secret is bound, and compares the request's real host with the rule. `rc up` names each entry that has less. It warns and never refuses, because each shape has a real use.

| Rule | What it gives up |
|---|---|
| An IP or CIDR (`149.154.160.0/20:tcp:443`) | No DNS check and no request-host check. |
| Any port but 443, or no port (`example.org:tcp:80`, `example.org`) | No TLS interception, so no request-host check. On port 80 the traffic is also plain text. |
| A suffix (`*.example.org:tcp:443`) | Every name under it. A lookup of `<data>.example.org` reaches that domain's own DNS server, so names can carry data out. |
| A group (`private`, `host`, `public`) or `host.microsandbox.internal` | Your LAN, or services on this machine. |
| `dns` | A DNS lookup of any name, through msb's own resolver, so names can carry data out. It opens no connection to the name it looked up (measured, msb 0.8.5). The hostname rules do not need it: each already allows the lookup of its own name. |
| `strict: false` while a secret is bound | The request-host check, for every rule. With no secret bound it is the right line, and `rc up` stays quiet. |

Measured on msb 0.8.5 (2026-12-27) in a scratch cage with four hostname rules on port 443, aimed at this host's own addresses, with a listener running and a second cage that allowed `private` and `host` as the control:

| Target | Default-deny cage | Control cage |
|---|---|---|
| The host's LAN address | refused, under 1 ms | connected |
| `host.microsandbox.internal` | refused, 4 ms | connected |
| The cage's own gateway | refused, under 1 ms | timed out |
| `169.254.169.254` (cloud metadata) | msb answers 403 `network_policy_denied` | the same 403 |
| Another running cage | refused, under 1 ms | timed out, though that cage's listener answered locally |
| An allowed address under another name (`curl --resolve evil.example:443:<pypi address>`) | 403 | not run |
| An allowed name with a false `Host` header | connection cut | not run |

A denied name never reached the upstream resolver: a logging DNS server saw only allowed names, while msb logged the denied ones.

**The config's `allow` list is the only source.** The tools manifest used to union its own egress declarations into this set; that union is gone with the manifest ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D4), so what an operator reads in the config is exactly what msb enforces. The curated defaults every coding agent needs ship in the config template rather than being merged in behind your back.

`rc` never emits `--net-default`. That flag **replaces** the allow list a `--conf` file carries, which is how every cage once briefly ended up reaching nothing.

### Name the port

Each entry is `<host>:tcp:<port>`. A **bare host records every port** — narrower is better, and `tcp:443` covers the HTTPS that nearly everything a coding agent does rides on.

The DNS forwarder gates on the same list, so there is no separate `udp:53` rule to add.

## There is no observe mode

msb logs nothing for *allowed* flows — only denials. Rebuilding an observe-everything-then-promote workflow on top of that would mean rebuilding the in-cage engine the msb cutover deleted, so it is not done.

What replaces it is a **curated default list** in the shipped config template (the hosts a basic Claude turn, a git push over HTTPS, and the common package registries need), plus the repair loop below for everything else.

---

## The repair loop: deny → fix → relaunch

### 1. Something is blocked

From inside the cage it looks like the host is down, not like a clean refusal. Measured on msb 0.7.3:

| Denial | Client-side symptom | Logged? |
|---|---|---|
| A denied **domain** | DNS resolution fails — `curl: (6) Could not resolve host` | **Yes**, at trace level |
| An allowed domain, **no secret bound, `strict` unset** | TLS handshake cut — `curl: (35) TLS connect error` | Yes, at debug level (`denied by strict hostname policy`); see [strict](#strict-hostname-checking-msb-073) |
| A denied **IP** | TCP connect fails within a couple of milliseconds — `curl: (7) Failed to connect` | No, at any verbosity |
| An allowed domain on a **denied port** | Dropped at the NIC; connection refused | No, at any verbosity |
| A bound secret's placeholder sent to an allowed host the secret is **not** for | `HTTP 403` with body `{"code":"secret_policy_denied","domain":"<host>",...}` (msb 0.7.9+; before, a dropped connection) | Yes, at warn level; `rc doctor` reports it as a SECRET-VIOLATION warning, never as a host to allow |
| A bound secret's placeholder sent to the secret's **own** host, after msb forgot the address (microsandbox#2311) | The same `HTTP 403` `secret_policy_denied`, toward the right host | Yes, the same warn line; `rc doctor` reports it as SECRET-HOST-TIE, a false block; see [below](#a-secret-blocked-toward-its-own-host) |
| Non-HTTP bytes inside TLS to a name-allowed host, `strict` on | Connection closed after the handshake; nothing reaches the server (msb 0.8.4+) | At debug level only (`request blocked by secret policy`) |

The last two rows were measured on msb 0.8.4 in a template-config cage (rip-cage-i66t).

Both failures are immediate, which is a change: msb before 0.6.10 fake-accepted the connect on a full host denial and hung, delivering zero bytes.

### 2. Find out what was denied

`rc doctor` mines the cage's trace log for `DNS query denied by network policy domain=<host>` and turns it into a fix-hint:

```bash
$ rc doctor my-cage
...
Live probes:
  posture : OK — net-default=deny, 12 allow-rule(s); recently denied: files.example-cdn.net
```

**Only DNS-stage denials are mineable**, which is why the hint is DNS-keyed.

### 3. Add the host

Edit the cage config — `~/.config/rip-cage/projects/<cage>.yaml` — and add the line:

```yaml
network:
  allow:
    - "files.example-cdn.net:tcp:443"
```

This is host-side work. It is not reachable from inside the cage, on purpose: a prompt-injected agent must not be able to widen its own egress ([ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D5a). A caged agent that hits this wall surfaces the request in prose and waits.

### 4. Relaunch

```bash
rc up --replace ~/code/my-project
```

**This is a cold recreate, not a hot reload.** msb's net rules have no live-mutation path on a running sandbox — `msb modify` carries no network parameter — so the cage is gracefully stopped, removed, and created again against the now-current config.

- **Survives:** everything host-mounted or volume-backed — the workspace, `~/.claude/{projects,sessions}` (so the Claude session **resumes**), any read-only file a config line mounts (pi's placeholder `auth.json` included), and the named volumes.
- **Lost:** only the guest's own ephemeral rootfs overlay — anything you installed at runtime and never baked into the image.

A **stopped** cage converges on a plain `rc up`; `--no-reload` resumes it with the old rules instead. A **running** cage never recreates implicitly, because that would kill the live session.

### 5. Retry

Every resume is a fresh kernel boot, so init re-runs and multiplexer state re-registers on its own.

---

## When the fix-hint says nothing

If the failing domain is **already** in `network.allow` and does not appear under "recently denied", the DNS-stage miner saw nothing to mine — the name resolved fine and the drop happened silently at the NIC. **That is the wrong-port signature.**

Check the port on that host's entry. There is no log line to find and no fix-hint to mine for this class; it is an msb-side gap, tracked in `rip-cage-ffmc`.

The old way of telling the two apart is gone. Through msb 0.6.9 a full host denial hung while a wrong-port denial refused instantly, so an instant refusal told you which case you were in. Since 0.6.18 both refuse instantly (re-measured on 0.7.3).

---

## A secret blocked toward its own host

`rc doctor` prints `SECRET-HOST-TIE` when msb blocked a secret toward a host on that secret's own `allow` list. Nothing left the cage, and it is not an exfil attempt: it is an msb bug, [microsandbox#2311](https://github.com/superradcompany/microsandbox/issues/2311), open as of msb 0.8.5.

msb remembers which name an address belongs to only for the DNS answer's TTL, and it checks that once per new connection. A client that dials from its own DNS cache after the answer aged out reaches the right host at an address msb no longer ties to the name, so msb refuses to swap the secret in and answers `403 secret_policy_denied`.

It needs two things together (measured on msb 0.8.5, rip-cage-l176):

- **A broad address rule in `network.allow`**, such as `"public:tcp:443"`. With only name-per-line entries, as the shipped template has, msb looks the name up again on reconnect and the block does not happen.
- **A client that keeps DNS answers longer than their TTL.** bun does, for 30 s, and Claude Code and pi are bun programs.

The shipped template carries the workaround as a visible line under `env:`, `BUN_CONFIG_DNS_TIME_TO_LIVE_SECONDS: "0"`, which makes bun ask DNS before every new connection. Keep that line if your config has a broad rule; delete it once an msb release fixes #2311. A non-bun client (curl, python) that holds an address across a long gap can still hit the block; retrying after a fresh lookup clears it. Never add the host to `network.allow` for this: it is already allowed.

## Worked example: pushing to GitHub over HTTPS

Reachability and credential injection are **two separate declarations**. A host must be on the allow list or the connection dies before any secret is considered; a `secrets:` entry is what puts the real token on the wire.

```yaml
# ~/.config/rip-cage/projects/<cage>.yaml
secrets:
  GH_TOKEN:                       # NO value: — msb reads the host env var of this name
    allow:
      - "github.com"
    substitution:                 # only the header git/gh send it in (Basic auth is decoded and matched too)
      headers: true
      header_fields: ["authorization"]

env:
  GH_TOKEN: "\x24MSB_GH_TOKEN"       # what git sees: the placeholder

network:
  policy: none
  allow:
    - "github.com:tcp:443"
```

```bash
mkdir -p ~/.config/rip-cage/secrets
printf %s 'ghp_your_scoped_token' > ~/.config/rip-cage/secrets/GH_TOKEN
chmod 600 ~/.config/rip-cage/secrets/GH_TOKEN
rc up ~/code/my-project
```

Inside the cage, `git push` authenticates as `https://x-access-token:$GH_TOKEN@github.com/...`. The guest holds only the placeholder; msb substitutes the real token on the wire toward `github.com` and nowhere else ([ADR-029](../decisions/ADR-029-msb-migration.md) D3/D5). A placeholder sent toward any other host is blocked and logged.

**`rc up` fills the host variable for you** from `~/.config/rip-cage/secrets/<NAME>`, so an unattended run needs no pre-export. Without that file, export the variable yourself; msb fails loud naming it before any sandbox is created.

There is no ssh cluster to configure — git goes over HTTPS ([ADR-029](../decisions/ADR-029-msb-migration.md) D3).

---

## What this does not do

msb's netstack allows and denies **by destination host**. It carries no content-layer policy, and the mediator seam that once composed one is deleted, not merely undocumented. You do not get:

- **Request-level policy** — method, path, or body rules; structured per-request refusals.
- **Credential handling beyond a per-host `--secret` binding** — for instance a shared credential needing different treatment per request path.
- **Human-in-the-loop approval**, or full request/response audit logging beyond msb's own denial log.

If you need any of those, it is fully operator-composed and unwired today: there is no archetype, launch hook, or forward-to seam left to attach to. [clawpatrol](https://github.com/denoland/clawpatrol) is an **alternative appliance** — something you run instead of rip-cage's containment, not a composition target.

---

## Diagnosing

- **`rc doctor <cage>`** reads the declared policy from `msb inspect` (default action plus rule count) and reports recently denied domains from the trace log. That is a declaration read plus a recent-denial signal — not a live re-proof that enforcement works.
- **Enforcement itself** is proven by the effect probes, `tests/test-msb-*-effect-probes.sh`, which send real traffic and check what arrives.

## See also

- [config.md](config.md) — the whole config file, field by field
- [secret-posture.md](secret-posture.md) — which credentials are worth the non-possession rework
- [auth.md](auth.md) — Claude and pi's own logins, a separate concern from git host tokens
- [ADR-029](../decisions/ADR-029-msb-migration.md) D2/D4 — the msb egress model and the repair loop it replaced observe mode with
- [ADR-031](../decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2/D3 — one config file, and why the old hot-reload verb folded into `rc up --replace`

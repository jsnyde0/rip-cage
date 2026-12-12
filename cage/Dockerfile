# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The line above pins the BuildKit frontend that interprets this file, by
# version AND digest (rip-cage-zqjz.2.1), instead of whatever BuildKit defaults
# to. It does NOT beat a `--build-arg BUILDKIT_SYNTAX=<image>`: measured on
# buildx 0.38.1 / docker 29.9.2, that build-arg wins over this line. rc build
# refusing --build-arg (rip-cage-zqjz.2) is what closes that vector. The pin
# also guarantees COPY --chmod (rip-cage-z59s). Bump it
# like the other pins below: by hand, digest from
# `docker buildx imagetools inspect docker/dockerfile:<x.y>`.
# Stage 1: Go builder for beads (bd)
# BEADS_VERSION tracks the host's bd exactly: rc doctor's workspace-resolution
# probe FAILs when the baked bd can't read a host-written store (rip-cage-t26l).
# The builder tag is pinned to a patch release because upstream's go.mod
# requires a minimum Go patch and the golang image sets GOTOOLCHAIN=local.
FROM golang:1.26.7-trixie AS go-builder
ARG BEADS_VERSION=v1.3.0
RUN apt-get update && apt-get install -y libicu-dev libzstd-dev pkg-config git && rm -rf /var/lib/apt/lists/*
# Clone + build (not `go install @latest`): upstream's go.mod carries a `replace`
# directive, which `go install` rejects unless the module is the main module.
# -s -w drops the symbol table and DWARF debug info (~54 MB of bd-real's 208 MB);
# panics still print function names and lines (rip-cage-4bvb).
RUN git clone --depth=1 --branch ${BEADS_VERSION} https://github.com/steveyegge/beads.git /src/beads \
 && cd /src/beads \
 && go build -ldflags='-s -w' -o /go/bin/bd ./cmd/bd

# Stage 2: Runtime (previously Stage 3+4; rust-builder removed in rip-cage-wlwc.10 — dcg is opt-in via manifest ADR-025 D2/ADR-005 D12)
# Stage 4: Runtime — sentinel for manifest from-source builder stage injection (rip-cage-buuo.2)
FROM debian:trixie

ARG CLAUDE_CODE_VERSION=latest
ARG PI_VERSION=latest
ARG BUN_VERSION=1.3.14

# Terminal / locale — needed for Claude Code's TUI to render correctly in a terminal multiplexer
ENV TERM=xterm-256color
ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8
ENV MISE_TRUSTED_CONFIG_PATHS=/workspace
# claude reads its global config from $CLAUDE_CONFIG_DIR/.claude.json. Pointing it at
# the default dir puts that file in the cage's own ~/.claude, a writable copy init
# builds from its synthesised seed (rip-cage-jimf.9); the host ~/.claude.json is never
# mounted (rip-cage-p4ss.8). settings.json, projects/, sessions/ stay put.
ENV CLAUDE_CONFIG_DIR=/home/agent/.claude

# No package docs, man pages, info pages or translations (~130 MB across the
# apt, nodejs and gh installs; rip-cage-4bvb). dpkg skips the paths at unpack,
# so this must come BEFORE the first apt-get install: a later `rm` only hides
# bytes an earlier layer still ships. Copyright files stay. A default, not
# floor: an extending Dockerfile that wants docs for its own installs removes
# this file first (`RUN rm /etc/dpkg/dpkg.cfg.d/rip-cage-nodoc`).
RUN printf '%s\n' \
      'path-exclude /usr/share/doc/*' \
      'path-include /usr/share/doc/*/copyright' \
      'path-exclude /usr/share/man/*' \
      'path-exclude /usr/share/info/*' \
      'path-exclude /usr/share/locale/*' \
      'path-include /usr/share/locale/locale.alias' \
      > /etc/dpkg/dpkg.cfg.d/rip-cage-nodoc

# System packages
# iptables/ip6tables-legacy + dnsutils were installed for the in-cage egress
# firewall/DNS-resolver engine (rip_cage_router.py/rip_cage_dns.py,
# init-firewall.sh) -- retired per ADR-029 D2 (containment is msb's job now).
RUN apt-get update && apt-get install -y \
    curl wget git ssh openssh-client zsh jq sudo \
    build-essential pkg-config libicu-dev libzstd-dev \
    python3 python3-venv perl ca-certificates gnupg \
    openssl procps xxd \
    && rm -rf /var/lib/apt/lists/*

# uv (Python package manager). Installed straight into /usr/local/bin: the
# installer's default (/root/.local/bin) left a second 38 MB copy behind once
# the binaries were copied onto PATH (rip-cage-pawn). No PATH edit to any rc file.
RUN curl -LsSf https://astral.sh/uv/install.sh \
      | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh \
    && /usr/local/bin/uv --version && /usr/local/bin/uvx --version

# Mise (project toolchain provisioner) — see ADR-015
ARG MISE_VERSION=2026.4.5
RUN curl -fsSL https://mise.run | MISE_VERSION=v${MISE_VERSION} MISE_INSTALL_PATH=/usr/local/bin/mise sh \
    && chmod +x /usr/local/bin/mise \
    && /usr/local/bin/mise --version

# Node 22 LTS
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y nodejs \
    && rm -rf /var/lib/apt/lists/*

# npm resilience: cap per-request stall at 90s (npm default is 5 min) so a flaky
# registry fails fast instead of hanging the build for ~80 min across many
# transitive deps. Outer retry loops (below) absorb transient EIDLETIMEOUTs.
# Written to /root/.npmrc — inherited by every npm install in this stage.
# Every `npm install -g` RUN below ends by removing /root/.npm, npm's download
# cache (~460 MB across the three installs). It must go in the SAME RUN: a later
# layer's rm only hides bytes the earlier layer still ships (rip-cage-pawn;
# tests/test-image-waste.sh checks both the path and the layer history).
RUN npm config set fetch-timeout 90000 \
    && npm config set fetch-retries 1 \
    && npm config set fetch-retry-mintimeout 5000 \
    && npm config set fetch-retry-maxtimeout 20000

# Bun. npm installs every CPU build of bun as an optional @oven/* package;
# bun's postinstall copies the one this machine runs into bun/bin, so the
# packages are dead weight (~260 MB) and go in the same RUN (rip-cage-pawn).
RUN npm install -g bun@${BUN_VERSION} \
    && rm -rf "$(npm root -g)/bun/node_modules/@oven" /root/.npm \
    && bun --version

# gh CLI
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list > /dev/null \
    && apt-get update && apt-get install -y gh \
    && rm -rf /var/lib/apt/lists/*

# DCG (Dangerous Command Guard): opt-in via examples/dcg recipe (rip-cage-wlwc.10).
# Binary, guard wrapper, cage config, and sentinel are all provisioned by the recipe.
# Un-baked from the base image (ADR-025 D2/D3: dcg engine is a composable recipe, not floor).

# Dolt (storage backend for beads) — required by bd v0.62.0+
# Sync (push/pull) won't work without SSH keys, but local ops work fine
ARG DOLT_VERSION=1.84.0
RUN curl -fsSL https://github.com/dolthub/dolt/releases/download/v${DOLT_VERSION}/install.sh | bash

# bd (beads issue tracker)
# bd-real is compiled in the golang:1.26.x-trixie builder, which links against
# the same ICU76 that trixie's runtime ships — no soname shim needed.
COPY --from=go-builder /go/bin/bd /usr/local/bin/bd-real
COPY --chmod=0755 cage/substrate/bd-wrapper.sh /usr/local/bin/bd
RUN chmod +x /usr/local/bin/bd /usr/local/bin/bd-real

# Claude Code — bounded retry loop survives transient registry flakiness.
RUN for i in 1 2 3; do \
      npm install -g @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION} && break; \
      [ "$i" = 3 ] && exit 1; \
      echo "claude-code npm install failed (attempt $i/3); retrying in 10s" && sleep 10; \
    done \
    && rm -rf /root/.npm

# Pi coding agent — bounded retry loop survives transient registry flakiness.
# pi's koffi dependency ships a prebuild for ~17 OS/CPU pairs; only this
# machine's linux_<arch> one loads, so the rest (~24 MB) go in the same RUN,
# and the RUN fails if koffi then no longer loads (rip-cage-4bvb). An arch with
# no matching directory keeps them all.
RUN for i in 1 2 3; do \
      npm install -g @mariozechner/pi-coding-agent@${PI_VERSION} && break; \
      [ "$i" = 3 ] && exit 1; \
      echo "pi-coding-agent npm install failed (attempt $i/3); retrying in 10s" && sleep 10; \
    done \
    && _k="$(npm root -g)/@mariozechner/pi-coding-agent/node_modules/koffi" \
    && _keep="linux_$(node -p process.arch)" \
    && if [ -d "${_k}/build/koffi/${_keep}" ]; then \
         find "${_k}/build/koffi" -mindepth 1 -maxdepth 1 ! -name "${_keep}" -exec rm -rf {} +; \
       fi \
    && node -e "require('${_k}')" \
    && rm -rf /root/.npm

# Per-tool launch wrappers (ADR-027 D4, ADR-031 D4). The manifest's launch_args
# codegen is gone; the wrapper is baked here for claude and pi instead, and an
# extension contributes its launch command through the boot descriptor's
# tools[].launch field. ONE generic file serves both — it names no tool (its own
# basename selects the descriptor entry), so the base image stays tool-agnostic
# (ADR-005 D12) and no cross-recipe path is hardcoded in any launch leg.
# The real binary moves to a fixed rip-cage-owned path and the wrapper takes its
# place, so NOTHING here depends on PATH order: the wrapper IS the binary at the
# name npm installed, and it resolves the real one by absolute path. (An
# extension that prepends to PATH must not be able to shadow either half --
# measured hazard, rip-cage-ely4.16.) `command -v` finds wherever npm's prefix
# actually put it rather than assuming a directory, and <tool>-real is an
# ABSOLUTE symlink to the resolved target: npm's own bin entry is a RELATIVE
# symlink, which would dangle the moment it moved to another directory.
COPY --chmod=0755 cage/boot/tool-launch-wrapper /usr/local/lib/rip-cage/tool-launch-wrapper
RUN mkdir -p /usr/local/lib/rip-cage/bin \
    && for _t in claude pi; do \
         _p="$(command -v "${_t}")" || { echo "base image: ${_t} not on PATH after install" >&2; exit 1; }; \
         _real="$(readlink -f "${_p}")"; \
         ln -sfn "${_real}" "/usr/local/lib/rip-cage/bin/${_t}-real"; \
         rm -f "${_p}"; \
         cp /usr/local/lib/rip-cage/tool-launch-wrapper "${_p}"; \
         chmod 0755 "${_p}"; \
       done

# Non-root user. The sudo grant is scoped to commands that cannot run code as
# root or hand the agent a root file (ADR-002 D12): own-agent-dir with each of
# its four fixed targets (init hands root-created mount parents and volumes back
# to the agent; the helper refuses a symlink anywhere in the path and skips
# hardlinks, which a raw `chown` grant did not -- rip-cage-rsh9.1 round 2), and
# one exact-argv sysctl that can only LOWER legacy_tiocsti (closes TIOCSTI
# keystroke injection; init runs it each boot), and two exact-argv sysctls that
# can only drop clean page cache and compact memory (init's drop-init-cache step
# hands its leftover cache back to the host, rip-cage-ky99). No package manager: apt-get/dpkg
# each run arbitrary code as root, so installs belong in the FROM-extension
# Dockerfile at build time (ADR-031 D4, rip-cage-rsh9.1).
RUN groupadd -g 1000 agent \
    && useradd -m -u 1000 -g agent -s /usr/bin/zsh agent \
    && echo "agent ALL=(ALL) NOPASSWD: /usr/sbin/sysctl -w dev.tty.legacy_tiocsti\=0, /usr/sbin/sysctl -w vm.drop_caches\=3, /usr/sbin/sysctl -w vm.compact_memory\=1,/usr/local/lib/rip-cage/own-agent-dir claude, /usr/local/lib/rip-cage/own-agent-dir claude-state, /usr/local/lib/rip-cage/own-agent-dir pi-agent, /usr/local/lib/rip-cage/own-agent-dir mise" > /etc/sudoers.d/agent \
    && chmod 0440 /etc/sudoers.d/agent

# rip-proxy user + /opt/rip-cage-proxy venv (PyYAML/dnspython for the SNI
# router + DNS resolver sidecar) and /etc/rip-cage/ca (the deleted
# init-mediator.sh's MITM CA install target) retired with the in-cage egress
# engine (ADR-029 D2).
# cage-env carries CAGE_HOST_ADDR (ADR-016 D2) and every shell sources it, so it
# is root:root 0444: an agent-writable copy let a prompt-injected agent plant
# code into the next launch (rip-cage-73qm). rc rewrites it as guest root before
# init each boot (share/rip-cage/guest-cage-env.sh); the floor probe's
# guard-file check fails the boot if it is ever agent-writable.
RUN mkdir -p /etc/rip-cage \
    && : > /etc/rip-cage/cage-env \
    && chown root:root /etc/rip-cage/cage-env \
    && chmod 0444 /etc/rip-cage/cage-env

# Canonical in-guest "inside the cage" marker (ADR-002 D14, rip-cage-r5f9):
# root-owned, root:root 0444, like cage-env above. The whole point is injection-resistance: the agent's sudo grant is
# scoped (see the sudoers.d/agent line below) and cannot touch a root-owned
# /etc/ file, so this is unforgeable by a prompt-injected agent trying to
# convince a tool it's on the host. Replaces the retired /.dockerenv check
# (absent in msb guests — no Docker runtime in-guest at all).
RUN : > /etc/rip-cage/release \
    && chown root:root /etc/rip-cage/release \
    && chmod 0444 /etc/rip-cage/release

# ADR-002 D11: rc mounts each repo's .git/config read-only, so `git push -u`
# pushes but records no upstream. push.default=current lets a bare `git push`
# push the branch to its same-named remote branch anyway (rip-cage-rsh9.2).
# System level, so an agent's own ~/.gitconfig can still override it.
RUN git config --system push.default current \
    && git config --system remote.pushDefault origin

# Copy rip-cage files — stable files first (fewer cache busts), frequently-edited last
RUN mkdir -p /etc/ssh/ssh_config.d
COPY --chmod=0644 cage/guards/ssh/known_hosts.github /etc/ssh/ssh_known_hosts
COPY --chmod=0644 cage/guards/ssh/ssh_config /etc/ssh/ssh_config.d/00-rip-cage.conf
RUN chmod 0644 /etc/ssh/ssh_known_hosts /etc/ssh/ssh_config.d/00-rip-cage.conf
COPY --chmod=0755 tests/test-safety-stack.sh /usr/local/lib/rip-cage/test-safety-stack.sh
COPY --chmod=0755 tests/run-recipe-smokes.sh /usr/local/lib/rip-cage/run-recipe-smokes.sh
# The host-tool line's in-guest checks (ADR-032 D7), run by `rc test`: root-owned and
# 0555 like the floor probe, so the agent cannot edit the check of its own route.
COPY tests/test-host-tool.sh /usr/local/lib/rip-cage/test-host-tool.sh
RUN chown root:root /usr/local/lib/rip-cage/test-host-tool.sh \
    && chmod 0555 /usr/local/lib/rip-cage/test-host-tool.sh
COPY --chmod=0644 cage/agent/settings.json /etc/rip-cage/settings.json
# The Claude preferences key allowlist (ADR-027 D5, floor): init copies only these
# top-level keys from the operator's preferences file into the user-level settings.
# Root-owned 0444, guarded by the floor probe. An operator widens it with a COPY
# over this path in their own Dockerfile, never by editing rip-cage.
COPY cage/agent/preference-keys /etc/rip-cage/preference-keys
RUN chown root:root /etc/rip-cage/preference-keys \
    && chmod 0444 /etc/rip-cage/preference-keys
# cage-claude.md, cage-pi.md and the CC managed-settings floor-lock are provisioned
# by composable recipes — examples/claude/, examples/pi/ and examples/dcg/
# respectively: each recipe's Dockerfile.snippet COPYs its own file under USER root.
# Un-baked from base image per rip-cage-wlwc.2.2 (ADR-005 D12; floor-lock preserved:
# the snippet writes chown root:root, parent dir root-owned — ADR-027 D3). The
# recipe dir holds the only copy of each (rip-cage-hb4w).
# Boot descriptor (ADR-031 D4) — the one declarative file init reads at boot,
# at the fixed path /etc/rip-cage/boot.json. Root-owned and not agent-writable:
# it declares what starts inside the cage, so an agent that could edit it could
# start whatever it liked. Extensions merge fragments in at BUILD time via
# rc-boot-merge (root context, before USER agent). Schema: the file's own
# _readme key, and one line in docs/reference/in-cage-daemon.md.
COPY --chmod=0444 cage/boot/boot.json /etc/rip-cage/boot.json
COPY --chmod=0755 cage/boot/rc-boot-merge /usr/local/bin/rc-boot-merge
RUN chmod 0755 /usr/local/bin/rc-boot-merge \
    && chown root:root /etc/rip-cage/boot.json \
    && chmod 0444 /etc/rip-cage/boot.json
# The fail-closed floor probe (ADR-031 D5b) — replaces the retired declaration
# validator (ADR-005 D11). init runs it FIRST at every boot and refuses to start
# the agent shell on any FAIL; `rc test` runs the same file. Root-owned and 0555
# (read+execute, no write for anyone): an agent that could edit the probe could
# edit away the property it is about to fail. Its check list is derived from THIS
# file — add a floor property here, add its check there in the same change.
COPY --chmod=0555 cage/floor/floor-probe.sh /usr/local/lib/rip-cage/floor-probe.sh
RUN chown root:root /usr/local/lib/rip-cage/floor-probe.sh \
    && chmod 0555 /usr/local/lib/rip-cage/floor-probe.sh
COPY --chmod=0755 cage/init/init-rip-cage.sh /usr/local/bin/init-rip-cage.sh
# The init hook folder (rip-cage-n7kw.3, ADR-027 D3): init runs every executable
# file here, in name order, as the agent, on every boot. A recipe adds one with
# `COPY --chmod=0555 <hook> /etc/rip-cage/init.d/NN-name` (COPY files are
# root-owned whatever USER is). Root-owned 0755 and probe-checked (guard-file):
# the rootfs overlay survives a resume, so an agent-writable folder would let an
# injected agent plant code that runs at every boot (ADR-024).
RUN install -d -o root -g root -m 0755 /etc/rip-cage/init.d
# The claude recipe's init hook (rip-cage-n7kw.12.3): settings.json, CLAUDE.md, asset
# links, session persistence, the .claude.json seed, the claude --version refusal and the
# no-auth warning used to be init's own steps. Baked here so stock
# rip-cage:latest behaves as before; examples/claude/Dockerfile.snippet COPYs the same
# file. Transitional: it leaves the base image when rip-cage-n7kw.11 makes the base
# image agent-neutral. Root-owned 0555 like every hook (the floor probe checks it).
COPY --chmod=0555 examples/claude/init.d/10-claude /etc/rip-cage/init.d/10-claude
# The pi recipe's init hook (rip-cage-n7kw.12.5): ~/.pi/agent and extensions/, the staged
# pi substrate links and the pi presence check used to be init's own steps. Baked here for
# the same reason and with the same exit as 10-claude; examples/pi/Dockerfile.snippet COPYs
# the same file. Side effect accepted: stock rip-cage:latest now creates
# ~/.pi/agent/extensions on every boot.
COPY --chmod=0555 examples/pi/init.d/20-pi /etc/rip-cage/init.d/20-pi
# init's last step (rip-cage-ky99): drops its leftover page cache. A default,
# not floor -- an extending Dockerfile turns it off with `RUN rm` on this path.
COPY --chmod=0755 cage/init/drop-init-cache /usr/local/lib/rip-cage/drop-init-cache
# The host-tool line's in-cage client (ADR-032 D6): root-owned, 0555, probe-checked
# (guard-file /usr/local/bin/host-tool) like the floor probe above.
COPY cage/substrate/host-tool /usr/local/bin/host-tool
RUN chown root:root /usr/local/bin/host-tool \
    && chmod 0555 /usr/local/bin/host-tool
# The agent's only ownership grant (ADR-002 D12): root-owned 0555 so the agent
# cannot edit what sudo runs; probe-checked (guard-file).
COPY cage/substrate/own-agent-dir /usr/local/lib/rip-cage/own-agent-dir
RUN chown root:root /usr/local/lib/rip-cage/own-agent-dir \
    && chmod 0555 /usr/local/lib/rip-cage/own-agent-dir
COPY --chmod=0644 cage/substrate/skill-server.py /usr/local/lib/rip-cage/skill-server.py
COPY --chmod=0755 tests/test-skills.sh /usr/local/lib/rip-cage/test-skills.sh
COPY --chmod=0644 tests/_agent-readability.sh /usr/local/lib/rip-cage/_agent-readability.sh
COPY --chmod=0755 tests/test-bd-roundtrip.sh /usr/local/lib/rip-cage/test-bd-roundtrip.sh
RUN chmod +x /usr/local/bin/init-rip-cage.sh \
    /usr/local/lib/rip-cage/test-safety-stack.sh \
    /usr/local/lib/rip-cage/test-skills.sh \
    /usr/local/lib/rip-cage/test-bd-roundtrip.sh \
    /usr/local/lib/rip-cage/run-recipe-smokes.sh

# Pi's dcg-gate.ts guard is provisioned by the composable examples/dcg recipe (its
# Dockerfile.snippet COPYs it under USER root) at its OWN separate root-owned load
# path /etc/rip-cage/pi/dcg-gate.ts — NOT inside the agent's extensions/ dir, which
# is agent-owned (olen retired per ADR-027 D1/D3; the guard loads via the recipe's
# boot-fragment tools[].launch: pi-real -e <path>). Relocated from pi recipe to dcg recipe
# per rip-cage-l72i.1 (ADR-027 D4): pi recipe no longer names dcg (ADR-005 D12).
# Un-baked from base image per rip-cage-wlwc.2.2 (ADR-005 D12).

USER agent
WORKDIR /home/agent
# Pre-create mount targets so Docker inherits agent ownership on first use.
# If msb creates a mount target root-owned, init-rip-cage.sh hands it back via
# `sudo own-agent-dir` (see sudoers above). ~/.claude/projects is the parent of the
# template's narrowed per-project mount (ADR-027 D5): created here, msb does not make
# it root-owned, and init can link -workspace inside it.
RUN mkdir -p /home/agent/.claude /home/agent/.claude/projects /home/agent/.claude-state /home/agent/.local/share/mise
# Mise global config: enable idiomatic version file detection for tools that use
# .nvmrc (node) and packageManager field in package.json (yarn). Without this,
# mise's core backends don't detect these files even with legacy_version_file=true.
# See: ADR-015 D3 (init.rip-cage.sh hooks), Tier 2 test scenarios.
RUN mkdir -p /home/agent/.config/mise \
    && printf '[settings]\nidiomatic_version_file_enable_tools = ["node", "yarn"]\n' \
       > /home/agent/.config/mise/config.toml
COPY --chown=agent:agent --chmod=0644 cage/agent/zshrc /home/agent/.zshrc
# Pi cage-pi.md is provisioned by the examples/pi recipe: examples/pi/Dockerfile.snippet
# COPYs examples/pi/cage-pi.md under USER root. Pi's launch command comes from the
# per-tool launch wrapper above: the boot descriptor's tools[].launch when a recipe
# declares one (examples/dcg does), else the real binary directly.
# (rip-cage-wlwc.2.2: un-baked from base image per ADR-005 D12)

# Version label — baked in at build time so rc up can detect stale local images.
# Placed last so version bumps don't invalidate upstream layer cache.
# ADR-008 D6.
ARG RC_VERSION=""
LABEL org.opencontainers.image.version="${RC_VERSION}"

CMD ["zsh"]

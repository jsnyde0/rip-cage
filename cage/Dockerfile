# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The line above pins the BuildKit frontend that interprets this file, by
# version AND digest (rip-cage-zqjz.2.1), instead of whatever BuildKit defaults
# to. It does NOT beat a `--build-arg BUILDKIT_SYNTAX=<image>`: measured on
# buildx 0.38.1 / docker 29.9.2, that build-arg wins over this line. rc build
# refusing --build-arg (rip-cage-zqjz.2) is what closes that vector. The pin
# also guarantees COPY --chmod (rip-cage-z59s). Bump it
# by hand (the weekly job does not cover it), digest from
# `docker buildx imagetools inspect docker/dockerfile:<x.y>`.

# The base of the floor and of the as-agent builder, pinned by digest (ADR-005 D3): a
# rebuild gets the same Debian until this line is bumped. A weekly PR does that
# (docs/reference/release-ceremony.md step 1b).
ARG DEBIAN_IMAGE=debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c

# Stage 1: the as-agent pane helper (rip-cage-sk79 D5), compiled from
# cage/substrate/as-agent.c. Linked dynamically on purpose: a static build
# crashed in glibc NSS (getpwnam). Same DEBIAN_IMAGE as the floor, so the glibc
# it links against is the one it runs on.
FROM ${DEBIAN_IMAGE} AS as-agent-builder
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev && rm -rf /var/lib/apt/lists/*
COPY --chmod=0644 cage/substrate/as-agent.c /src/as-agent.c
RUN mkdir /out && gcc -O2 -Wall -Wextra -Werror -D_FORTIFY_SOURCE=2 -fstack-protector-strong \
    -Wl,-z,relro,-z,now -o /out/as-agent /src/as-agent.c

# Stage 2: floor-base — the agent-free image every cage builds on (rip-cage-n7kw.11.2,
# ADR-031 D4). It installs and configures no agent: no agent binary, config dir,
# settings template or init hook. `docker build --target floor` stops here, and the
# floor probe passes on it alone. An agent arrives by its recipe's snippet, pasted
# into the default stage at the end of this file.
FROM ${DEBIAN_IMAGE} AS floor-base

# Terminal / locale — needed for agent TUIs to render correctly in a terminal multiplexer
ENV TERM=xterm-256color
ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8

# No package docs, man pages, info pages or translations (~130 MB across the
# apt installs; rip-cage-4bvb). dpkg skips the paths at unpack,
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
# Only what the floor, init and the in-image tests run: the tools an agent uses
# (compilers, uv, gh) come with examples/dev-tools, the default stage's first recipe.
# Not the `ssh` metapackage: it pulls in openssh-server, which no cage runs
# (rip-cage-0xm8.1.1).
RUN apt-get update && apt-get install -y \
    curl git openssh-client zsh jq sudo \
    python3 perl ca-certificates openssl procps \
    && rm -rf /var/lib/apt/lists/*

# DCG (Dangerous Command Guard): opt-in via examples/dcg recipe (rip-cage-wlwc.10).
# Binary, guard wrapper, cage config, and sentinel are all provisioned by the recipe.
# Un-baked from the base image (ADR-025 D2/D3: dcg engine is a composable recipe, not floor).

# Per-tool launch wrapper (ADR-027 D4, ADR-031 D4). An agent recipe wraps its
# binary with it after installing it, and contributes its launch command through
# the boot descriptor's tools[].launch field. ONE generic file serves every tool —
# it names none (its own basename selects the descriptor entry), so the floor
# stays tool-agnostic (ADR-005 D12) and no cross-recipe path is hardcoded in any
# launch leg.
# The real binary moves to a fixed rip-cage-owned path and the wrapper takes its
# place, so NOTHING here depends on PATH order: the wrapper IS the binary at the
# name npm installed, and it resolves the real one by absolute path. (An
# extension that prepends to PATH must not be able to shadow either half --
# measured hazard, rip-cage-ely4.16.) `command -v` finds wherever npm's prefix
# actually put it rather than assuming a directory, and <tool>-real is an
# ABSOLUTE symlink to the resolved target: npm's own bin entry is a RELATIVE
# symlink, which would dangle the moment it moved to another directory.
COPY --chmod=0755 cage/boot/tool-launch-wrapper /usr/local/lib/rip-cage/tool-launch-wrapper
# rc-wrap-tool <name> does those steps for one tool; it names no tool itself. Floor:
# every agent recipe's snippet calls it after its own install (rip-cage-n7kw.11.1).
COPY --chmod=0755 cage/boot/rc-wrap-tool /usr/local/bin/rc-wrap-tool

# Non-root user. The sudo grant is scoped to commands that cannot run code as
# root or hand the agent a root file (ADR-002 D12): no ownership command at all
# (rc hands root-created mount parents and volumes to their users as guest root
# before init, from the boot descriptor's owned_dirs[] -- rip-cage-sk79.3), and
# one exact-argv sysctl that can only LOWER legacy_tiocsti (closes TIOCSTI
# keystroke injection; init runs it each boot), and two exact-argv sysctls that
# can only drop clean page cache and compact memory (init's drop-init-cache step
# hands its leftover cache back to the host, rip-cage-ky99). No package manager: apt-get/dpkg
# each run arbitrary code as root, so installs belong in the FROM-extension
# Dockerfile at build time (ADR-031 D4, rip-cage-rsh9.1).
RUN groupadd -g 1000 agent \
    && useradd -m -u 1000 -g agent -s /usr/bin/zsh agent \
    && echo "agent ALL=(ALL) NOPASSWD: /usr/sbin/sysctl -w dev.tty.legacy_tiocsti\=0, /usr/sbin/sysctl -w vm.drop_caches\=3, /usr/sbin/sysctl -w vm.compact_memory\=1" > /etc/sudoers.d/agent \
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
# scoped (see the sudoers.d/agent line above) and cannot touch a root-owned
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
# Each agent's settings template, preference-key allowlist, topology doc and init
# hook, and a guard recipe's floor-lock, are provisioned by its recipe: the
# recipe's Dockerfile.snippet COPYs them root-owned under USER root (ADR-005 D12,
# ADR-027 D3). The recipe dir holds the only copy of each recipe-owned file.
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
# The pane helper (rip-cage-sk79 D5, ADR-002 D12): the floor's one setuid-root
# binary. Whoever runs it ends as agent's login shell, or nothing runs, so a
# multiplexer run as a declared user can start each pane as agent. Its sha256 is
# recorded in the same step, root-owned 0444; the floor probe checks owner,
# mode 4755 and that hash (pane-helper), and guards the hash file.
COPY --from=as-agent-builder /out/as-agent /usr/local/lib/rip-cage/as-agent
RUN chown root:root /usr/local/lib/rip-cage/as-agent \
    && chmod 4755 /usr/local/lib/rip-cage/as-agent \
    && sha256sum /usr/local/lib/rip-cage/as-agent | cut -d' ' -f1 > /usr/local/lib/rip-cage/as-agent.sha256 \
    && chown root:root /usr/local/lib/rip-cage/as-agent.sha256 \
    && chmod 0444 /usr/local/lib/rip-cage/as-agent.sha256
COPY --chmod=0755 cage/init/init-rip-cage.sh /usr/local/bin/init-rip-cage.sh
# The boot descriptor's daemon start/health/restart code (rip-cage-sk79.5.4):
# init sources it as agent, and the declared-user supervisor run-declared as
# its user. Root-owned 0444 and probe-checked (guard-file): code a declared
# user runs must not be agent-writable.
COPY --chmod=0444 cage/init/daemon-lib.sh /usr/local/lib/rip-cage/daemon-lib.sh
# The declared-user supervisor (rip-cage-sk79.5.7): rc up's launcher runs it as
# a daemon's declared user, after init, to start that one entry from
# daemon-lib.sh with its pidfiles in the user's own run dir. Root-owned 0555 and
# probe-checked (guard-file).
COPY --chmod=0555 cage/init/run-declared /usr/local/lib/rip-cage/run-declared
# The init hook folder (rip-cage-n7kw.3, ADR-027 D3): init runs every executable
# file here, in name order, as the agent, on every boot. A recipe adds one with
# `COPY --chmod=0555 <hook> /etc/rip-cage/init.d/NN-name` (COPY files are
# root-owned whatever USER is). Root-owned 0755 and probe-checked (guard-file):
# the rootfs overlay survives a resume, so an agent-writable folder would let an
# injected agent plant code that runs at every boot (ADR-024).
RUN install -d -o root -g root -m 0755 /etc/rip-cage/init.d
# init's last step (rip-cage-ky99): drops its leftover page cache. A default,
# not floor -- an extending Dockerfile turns it off with `RUN rm` on this path.
COPY --chmod=0755 cage/init/drop-init-cache /usr/local/lib/rip-cage/drop-init-cache
# The host-tool line's in-cage client (ADR-032 D6): root-owned, 0555, probe-checked
# (guard-file /usr/local/bin/host-tool) like the floor probe above.
COPY cage/substrate/host-tool /usr/local/bin/host-tool
RUN chown root:root /usr/local/bin/host-tool \
    && chmod 0555 /usr/local/bin/host-tool
COPY --chmod=0755 tests/test-skills.sh /usr/local/lib/rip-cage/test-skills.sh
COPY --chmod=0644 tests/_agent-readability.sh /usr/local/lib/rip-cage/_agent-readability.sh
RUN chmod +x /usr/local/bin/init-rip-cage.sh \
    /usr/local/lib/rip-cage/test-safety-stack.sh \
    /usr/local/lib/rip-cage/test-skills.sh \
    /usr/local/lib/rip-cage/run-recipe-smokes.sh

USER agent
WORKDIR /home/agent
# Agent-owned before any mount lands: msb creates a mount target's missing
# parents root-owned, and per-user tools write here. A recipe
# creates its own mount targets.
RUN mkdir -p /home/agent/.local/share
COPY --chown=agent:agent --chmod=0644 cage/agent/zshrc /home/agent/.zshrc
CMD ["zsh"]

# Stage 3: floor — floor-base plus the version label, and nothing else: what
# `docker build --target floor` builds and release.yml publishes as :floor
# (rip-cage-n7kw.11.7). The label sits in its own stage because BuildKit carries
# a stage's ARG into every stage built FROM it: an ARG in floor-base would put
# RC_VERSION in each default-stage step's cache key, so every release would
# rebuild and re-ship the agent layers. The default stage builds FROM floor-base
# too and labels itself; tests/test-default-stage-recipe-drift.sh holds this
# stage to these two lines. ADR-008 D6.
FROM floor-base AS floor
ARG RC_VERSION=""
LABEL org.opencontainers.image.version="${RC_VERSION}"

# Stage 4: default — rip-cage:latest, what `rc build` builds (ADR-031 D4,
# rip-cage-n7kw.11.2): the floor plus the recipe blocks below. Each
# recipe block between its BEGIN/END markers is its examples/<r>/Dockerfile.snippet
# pasted byte for byte; tests/test-default-stage-recipe-drift.sh fails when one
# drifts. Edit the snippet, then re-paste it here. A Dockerfile built FROM the floor
# composes its own set instead.
FROM floor-base AS default

# BEGIN recipe examples/dev-tools/Dockerfile.snippet
# dev-tools, the command-line tools a coding agent reaches for — paste into a
# Dockerfile built FROM the rip-cage floor, between FROM and the end. The default
# rip-cage image already carries these lines; do not paste them on top of it.
#
# Nothing in rip-cage uses these tools (ADR-005 D12): delete the part you do not want,
# and its line in smoke.sh. COPY paths are relative to the rip-cage repo root: build
# with the repo root as the context, or mirror examples/dev-tools/ at that path in yours.
#
# USER root is required to install. The snippet ends on USER agent — an image that
# ends on root boots a root shell with every mount stranded (measured, rip-cage-ely4.16).

USER root

# The C toolchain (build-essential, pkg-config) for npm and pip packages that compile,
# Python virtual environments, and small utilities.
RUN apt-get update && apt-get install -y \
    build-essential pkg-config python3-venv \
    gnupg wget xxd \
    && rm -rf /var/lib/apt/lists/*

# uv (Python package manager): the release binaries, checked against a pinned sha256
# per CPU type. The weekly PR moves each version below and its sums together.
ARG UV_VERSION=0.14.0
ARG UV_SHA256_AMD64=5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9
ARG UV_SHA256_ARM64=8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef
RUN case "$(dpkg --print-architecture)" in \
      amd64) cpu=x86_64 sum="$UV_SHA256_AMD64" ;; \
      arm64) cpu=aarch64 sum="$UV_SHA256_ARM64" ;; \
      *) echo "no pinned uv release for this CPU type" >&2; exit 1 ;; \
    esac \
    && dir="uv-${cpu}-unknown-linux-gnu" \
    && curl -fsSL -o /tmp/uv.tar.gz "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/${dir}.tar.gz" \
    && echo "${sum}  /tmp/uv.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/uv.tar.gz -C /usr/local/bin --strip-components=1 --no-same-owner "${dir}/uv" "${dir}/uvx" \
    && rm -f /tmp/uv.tar.gz \
    && /usr/local/bin/uv --version && /usr/local/bin/uvx --version

# gh, the GitHub CLI: the release binary, checked the same way.
ARG GH_VERSION=2.108.0
ARG GH_SHA256_AMD64=09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e
ARG GH_SHA256_ARM64=46bb1b078dc84ce817b6a14dc1eeb3e1d7c7e6c16f61a84b73ed8a2f4466df02
RUN cpu="$(dpkg --print-architecture)" \
    && case "$cpu" in \
         amd64) sum="$GH_SHA256_AMD64" ;; \
         arm64) sum="$GH_SHA256_ARM64" ;; \
         *) echo "no pinned gh release for $cpu" >&2; exit 1 ;; \
       esac \
    && dir="gh_${GH_VERSION}_linux_${cpu}" \
    && curl -fsSL -o /tmp/gh.tar.gz "https://github.com/cli/cli/releases/download/v${GH_VERSION}/${dir}.tar.gz" \
    && echo "${sum}  /tmp/gh.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/gh.tar.gz -C /usr/local/bin --strip-components=2 --no-same-owner "${dir}/bin/gh" \
    && install -d /usr/share/doc/gh \
    && tar -xzOf /tmp/gh.tar.gz "${dir}/LICENSE" > /usr/share/doc/gh/copyright \
    && rm -f /tmp/gh.tar.gz \
    && /usr/local/bin/gh --version

# `rc test` runs every script in recipe-tests/.
COPY --chmod=0755 examples/dev-tools/smoke.sh /usr/local/lib/rip-cage/recipe-tests/dev-tools-smoke.sh

USER agent
# END recipe examples/dev-tools/Dockerfile.snippet

# BEGIN recipe examples/claude/Dockerfile.snippet
# Claude Code, complete — paste into a Dockerfile built FROM the rip-cage floor,
# between FROM and the end. The default rip-cage image already carries these lines;
# do not paste them on top of it.
#
# Installs node (unless the image already has it), the claude binary, its config
# dir, the floor's launch wrapper in front of it, the cage settings template, the
# preference-key allowlist, the skill-discovery shim, the session-isolation
# wrapper, the cage-topology doc, the init hook and the boot-descriptor entry.
#
# COPY paths are relative to the rip-cage repo root: build with the repo root as
# the context, or mirror examples/claude/, cage/agent/ and
# cage/substrate/skill-server.py at those paths in yours.
#
# No destructive-command guard here: a guard recipe wires its own Claude Code
# hook (examples/dcg/ does, via managed-settings.json).
#
# USER root is required: every file below is root-owned so the agent can run or
# read it but not replace or edit it. The snippet ends on USER agent — an image
# that ends on root boots a root shell with every mount stranded (measured,
# rip-cage-ely4.16). Resolve by ABSOLUTE PATH only in anything you add here — do
# not prepend to PATH to shadow `claude`.

USER root

# Node 22 LTS, shared with every npm recipe: skipped when the image already has
# npm. Node's own release, checked against a pinned sha256 per CPU type; the weekly
# PR moves the version and both sums together, within Node 22. The npm settings cap
# a stalled request at 90s so a flaky registry fails fast; the retry loop below
# absorbs it.
# apt does not know this Node: installing Debian's nodejs later replaces it with Node 20.
ARG NODE_VERSION=22.24.0
ARG NODE_SHA256_AMD64=041b90ba23e6cdf953295aa9eb437e4eba1e161eb492d52b63c1860ae428a463
ARG NODE_SHA256_ARM64=c43161714546e5d65752727747aa2cec49248b03429bc26d406a8c1b097cee85
RUN command -v npm >/dev/null 2>&1 || { \
      case "$(dpkg --print-architecture)" in \
        amd64) cpu=x64 sum="$NODE_SHA256_AMD64" ;; \
        arm64) cpu=arm64 sum="$NODE_SHA256_ARM64" ;; \
        *) echo "no pinned Node release for this CPU type" >&2; exit 1 ;; \
      esac \
      && dir="node-v${NODE_VERSION}-linux-${cpu}" \
      && curl -fsSL -o /tmp/node.tar.gz "https://nodejs.org/dist/v${NODE_VERSION}/${dir}.tar.gz" \
      && echo "${sum}  /tmp/node.tar.gz" | sha256sum -c - \
      && tar -xzf /tmp/node.tar.gz -C /usr --strip-components=1 --no-same-owner \
           "${dir}/bin" "${dir}/include" "${dir}/lib" \
      && install -d /usr/share/doc/nodejs \
      && tar -xzOf /tmp/node.tar.gz "${dir}/LICENSE" > /usr/share/doc/nodejs/copyright \
      && rm -f /tmp/node.tar.gz; } \
    && npm config set fetch-timeout 90000 \
    && npm config set fetch-retries 1 \
    && npm config set fetch-retry-mintimeout 5000 \
    && npm config set fetch-retry-maxtimeout 20000

# Claude Code — bounded retry loop survives transient registry flakiness. The npm
# download cache goes in the same RUN (a later rm only hides bytes, rip-cage-pawn).
# Pinned (ADR-005 D3); a weekly PR bumps it (docs/reference/release-ceremony.md step 1b).
ARG CLAUDE_CODE_VERSION=2.1.358
RUN for i in 1 2 3; do \
      npm install -g @anthropic-ai/claude-code@${CLAUDE_CODE_VERSION} && break; \
      [ "$i" = 3 ] && exit 1; \
      echo "claude-code npm install failed (attempt $i/3); retrying in 10s" && sleep 10; \
    done \
    && rm -rf /root/.npm

# claude reads its global config from $CLAUDE_CONFIG_DIR/.claude.json. Pointing it at
# the default dir puts that file in the cage's own ~/.claude, a writable copy init
# builds from its synthesised seed (rip-cage-jimf.9); the host ~/.claude.json is never
# mounted (rip-cage-p4ss.8).
ENV CLAUDE_CONFIG_DIR=/home/agent/.claude

# The floor's launch wrapper goes in front of `claude`; the real binary moves to
# /usr/local/lib/rip-cage/bin/claude-real. The floor probe requires it for every
# boot-descriptor tools[] name (check "path-resolution claude").
RUN rc-wrap-tool claude

# The settings template 10-claude installs each boot: bypassPermissions, deny
# rules, the skill-discovery MCP server. Root-owned; the floor probe checks it.
COPY --chmod=0644 cage/agent/settings.json /etc/rip-cage/settings.json
# The preference-key allowlist (ADR-027 D5): 10-claude copies only these top-level
# keys from the operator's preferences file. Root-owned 0444, probe-checked. Widen it
# with a COPY over this path in your own Dockerfile.
COPY cage/agent/preference-keys /etc/rip-cage/preference-keys
RUN chown root:root /etc/rip-cage/preference-keys \
    && chmod 0444 /etc/rip-cage/preference-keys
# The skill-discovery MCP shim settings.json registers as meta-skill.
COPY --chmod=0644 cage/substrate/skill-server.py /usr/local/lib/rip-cage/skill-server.py

# Session-isolation wrapper. Wired as the "claude" tool's tools[].launch command
# (boot-fragment.json below), so the launch wrapper execs this in place of the
# real binary — see cage/boot/tool-launch-wrapper.
COPY examples/claude/claude-session-wrapper.sh /usr/local/lib/rip-cage/claude-session-wrapper.sh
RUN chown root:root /usr/local/lib/rip-cage/claude-session-wrapper.sh \
    && chmod 0755 /usr/local/lib/rip-cage/claude-session-wrapper.sh

# Cage-topology doc; the init hook appends it to ~/.claude/CLAUDE.md.
COPY examples/claude/cage-claude.md /etc/rip-cage/cage-claude.md
RUN mkdir -p /etc/rip-cage \
    && chown root:root /etc/rip-cage/cage-claude.md && chmod 0644 /etc/rip-cage/cage-claude.md

# Init hook: installs ~/.claude/settings.json (merged with the workspace's own, plus
# CAGE_HOST_ADDR), the CLAUDE.md files, the staged skills/commands/agents/output-styles
# links, session persistence, the .claude.json seed, the claude --version refusal and the
# no-auth warning at every boot. COPY files are root-owned whatever USER
# is; 0555 keeps it unwritable by the agent (the floor probe checks the folder).
COPY --chmod=0555 examples/claude/init.d/10-claude /etc/rip-cage/init.d/10-claude

COPY examples/claude/boot-fragment.json /tmp/claude-boot.json
RUN rc-boot-merge /tmp/claude-boot.json && rm -f /tmp/claude-boot.json

USER agent
# Mount targets, created as the agent so they are agent-owned; a mount msb creates
# root-owned is handed back before init by rc's own-dir step (owned_dirs[] in
# boot-fragment.json). ~/.claude/projects
# is the parent of the template's narrowed per-project mount (ADR-027 D5).
RUN mkdir -p /home/agent/.claude /home/agent/.claude/projects /home/agent/.claude-state
# END recipe examples/claude/Dockerfile.snippet

# BEGIN recipe examples/pi/Dockerfile.snippet
# pi coding agent, complete — paste into a Dockerfile built FROM the rip-cage
# floor, between FROM and the end. The default rip-cage image already carries
# these lines; do not paste them on top of it.
#
# Installs node (unless the image already has it), the pi binary, its config dir,
# the floor's launch wrapper in front of it, the cage-topology doc, the init hook
# and the boot-descriptor entry. COPY paths are relative to the rip-cage repo
# root: build with the repo root as the context, or mirror examples/pi/ at that
# path in yours.
#
# USER root is required (every file below is root-owned so the agent can read
# but not edit it). The snippet ends on USER agent — an image that ends on root
# boots a root shell with every mount stranded (measured, rip-cage-ely4.16).
#
# WANT THE DCG GUARD ON pi TOO? Compose examples/dcg/ AFTER this snippet — its
# own boot-fragment.json owns pi's tools[].launch field. See examples/dcg/README.md
# and this file's own README for how the two combine.

USER root

# Node 22 LTS, shared with every npm recipe: skipped when the image already has
# npm. Node's own release, checked against a pinned sha256 per CPU type; the weekly
# PR moves the version and both sums together, within Node 22. The npm settings cap
# a stalled request at 90s so a flaky registry fails fast; the retry loop below
# absorbs it.
# apt does not know this Node: installing Debian's nodejs later replaces it with Node 20.
ARG NODE_VERSION=22.24.0
ARG NODE_SHA256_AMD64=041b90ba23e6cdf953295aa9eb437e4eba1e161eb492d52b63c1860ae428a463
ARG NODE_SHA256_ARM64=c43161714546e5d65752727747aa2cec49248b03429bc26d406a8c1b097cee85
RUN command -v npm >/dev/null 2>&1 || { \
      case "$(dpkg --print-architecture)" in \
        amd64) cpu=x64 sum="$NODE_SHA256_AMD64" ;; \
        arm64) cpu=arm64 sum="$NODE_SHA256_ARM64" ;; \
        *) echo "no pinned Node release for this CPU type" >&2; exit 1 ;; \
      esac \
      && dir="node-v${NODE_VERSION}-linux-${cpu}" \
      && curl -fsSL -o /tmp/node.tar.gz "https://nodejs.org/dist/v${NODE_VERSION}/${dir}.tar.gz" \
      && echo "${sum}  /tmp/node.tar.gz" | sha256sum -c - \
      && tar -xzf /tmp/node.tar.gz -C /usr --strip-components=1 --no-same-owner \
           "${dir}/bin" "${dir}/include" "${dir}/lib" \
      && install -d /usr/share/doc/nodejs \
      && tar -xzOf /tmp/node.tar.gz "${dir}/LICENSE" > /usr/share/doc/nodejs/copyright \
      && rm -f /tmp/node.tar.gz; } \
    && npm config set fetch-timeout 90000 \
    && npm config set fetch-retries 1 \
    && npm config set fetch-retry-mintimeout 5000 \
    && npm config set fetch-retry-maxtimeout 20000

# Pi coding agent — bounded retry loop survives transient registry flakiness.
# --engine-strict fails the build when the image's node is older than pi asks for
# (1.11 wants >= 22.19); npm only warns by default, and the node step above keeps
# a node that is already there.
# Pinned (ADR-019 D8); a weekly PR bumps it (docs/reference/release-ceremony.md step 1b).
ARG PI_VERSION=1.12.0
RUN for i in 1 2 3; do \
      npm install -g @earendil-works/pi-coding-agent@${PI_VERSION} --engine-strict && break; \
      [ "$i" = 3 ] && exit 1; \
      echo "pi-coding-agent npm install failed (attempt $i/3); retrying in 10s" && sleep 10; \
    done \
    && rm -rf /root/.npm

# pi's config dir, container-local. Equals pi's own default; set explicitly so
# 20-pi links the staged pi substrate into it (ADR-019 D1/D3).
ENV PI_CODING_AGENT_DIR=/home/agent/.pi/agent

# The floor's launch wrapper goes in front of `pi`; the real binary moves to
# /usr/local/lib/rip-cage/bin/pi-real. The floor probe requires it for every
# boot-descriptor tools[] name (check "path-resolution pi").
RUN rc-wrap-tool pi

COPY examples/pi/cage-pi.md /etc/rip-cage/cage-pi.md
RUN mkdir -p /etc/rip-cage \
    && chown root:root /etc/rip-cage/cage-pi.md && chmod 0644 /etc/rip-cage/cage-pi.md

# Init hook: creates ~/.pi/agent and its extensions/ dir, links the staged pi substrate,
# logs pi's version and refuses the boot when pi is missing, at every boot. COPY files are
# root-owned whatever USER is; 0555 keeps it unwritable by the agent (the floor probe
# checks the folder).
COPY --chmod=0555 examples/pi/init.d/20-pi /etc/rip-cage/init.d/20-pi

# The boot-descriptor entry: { "name": "pi", "state": [~/.pi/agent/sessions] }, no
# launch, so the wrapper execs pi-real directly, plus owned_dirs[] (~/.pi/agent and
# its sessions dir, the parent of the template's per-project row, handed to the
# agent before init). rc-boot-merge replaces a tools[] entry by name, wholesale, so when the
# descriptor already names pi only owned_dirs is merged: the merge must never
# wipe a launch line a guard recipe merged earlier.
COPY examples/pi/boot-fragment.json /tmp/pi-boot.json
RUN if jq -e '(.tools // []) | any(.name == "pi")' /etc/rip-cage/boot.json >/dev/null; then \
      jq '{owned_dirs}' /tmp/pi-boot.json > /tmp/pi-owned.json && rc-boot-merge /tmp/pi-owned.json; \
    else rc-boot-merge /tmp/pi-boot.json; fi \
    && rm -f /tmp/pi-boot.json /tmp/pi-owned.json

USER agent
# END recipe examples/pi/Dockerfile.snippet

# Version label — baked in at build time so rc up can detect stale local images.
# Placed last so version bumps don't invalidate upstream layer cache.
# ADR-008 D6.
ARG RC_VERSION=""
LABEL org.opencontainers.image.version="${RC_VERSION}"

CMD ["zsh"]

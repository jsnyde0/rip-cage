<!-- begin:rip-cage-topology-pi -->
## Rip-Cage Topology for Pi (cage-authored)

> **Discovery**: This file lives at `/etc/rip-cage/cage-pi.md` inside every
> rip-cage container and is surfaced via a reference in `~/.claude/CLAUDE.md`
> (inside the `<!-- begin:rip-cage-topology -->` fence). It is never appended
> to `~/.pi/agent/AGENTS.md` — that file is host-owned and rip-cage does not
> mutate it (ADR-019 D3). Pi agents can read this file directly at its known
> path or follow the reference in `~/.claude/CLAUDE.md`.

## Rip-Cage Network Topology (cage-authored)

You are running inside a **rip-cage** sandbox (msb / libkrun microVM) on the
user's host (macOS or Linux). This section tells you where things are and how
to reach them from *inside* the cage.

### Filesystem

- `/workspace` is the only host path mounted in. Everything outside `/workspace`
  is cage-local (ephemeral, lost on `rc destroy`).
- Cage `$HOME` is `/home/agent` — agent-local, not the user's real home.
- On a macOS host, `grep` on a `/workspace` file bigger than about 96 KiB can
  print `binary file matches` on stderr instead of the matching lines, and
  exit 0. It is an msb bug, not a binary file
  (superradcompany/microsandbox#1683). Grep text with `-a`, e.g.
  `grep -rna <pattern> /workspace/src --exclude-dir=__pycache__`, so a miss
  is a real miss.

### Networking

- `localhost` and `127.0.0.1` refer to the **cage**, not the host. A service
  on `localhost:5432` inside the cage is a service running in this container.
- To reach a service running on the **host**, use `$CAGE_HOST_ADDR`
  (set by init; falls back to the first of `host.microsandbox.internal`, `host.docker.internal`, `host.orb.internal` that resolves). Example:
  ```bash
  # Probe a specific host port without guessing
  python3 -c "import socket; s=socket.socket(); s.settimeout(2); \
    s.connect(('$CAGE_HOST_ADDR', 5432)); print('OPEN')"
  ```
- A sibling `docker-compose` service from *another* project is only reachable
  from the cage if one of these is true:
  (a) that service publishes its port via `ports:` in its compose file, in
      which case it's reachable at `$CAGE_HOST_ADDR:<published-port>`; or
  (b) you ask the operator to publish it (the cage cannot join a host compose
      network).
  If neither applies, you will see `connection refused` or `no route` no
  matter what hostname or IP you try.
- The egress allowlist (msb default-deny, ADR-031) restricts *internet* access, not host access.
  "I can reach `$CAGE_HOST_ADDR`" and "I can reach github.com" are independent
  questions — do not conflate `connection refused` (no service on that port)
  with `firewall blocked` (destination not in allowlist).

### Debug recipes

```bash
# Is the host bridge resolvable?
getent hosts "$CAGE_HOST_ADDR"

# Is a specific host port reachable?
python3 -c "import socket; s=socket.socket(); s.settimeout(2); \
  s.connect(('$CAGE_HOST_ADDR', PORT)); print('OPEN')"

# Where am I? (runtime / bridge name)
echo "CAGE_HOST_ADDR=$CAGE_HOST_ADDR"
```

### Precedents inside the cage that already use this bridge

- Beads Dolt server (ADR-007): `BEADS_DOLT_SERVER_HOST=host.microsandbox.internal`

### Notable pi state paths

- Pi config dir (ADR-019 D1): `~/.pi/agent` (`PI_CODING_AGENT_DIR=/home/agent/.pi/agent`). It holds no real credential: pi's credential is an msb secret placeholder, in an env var or, for openai-codex, a placeholder `auth.json` the operator mounts `:ro` (ADR-019 D1/D5)
- Pi extensions: `~/.pi/agent/extensions/` — global pi extensions directory

If a tool *inside* the cage works but your new connection doesn't, the problem
is almost always (a) wrong hostname (`localhost` instead of `$CAGE_HOST_ADDR`),
or (b) no published port on the target compose service.
<!-- end:rip-cage-topology-pi -->

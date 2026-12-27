#!/usr/bin/env bash
# MANUAL-ONLY PROBE -- marker: manual-only-probe(live msb cage) -- needs a live msb and a loaded rip-cage image, so no automated tier runs it; run by hand with 'bash tests/test-dind-compose-disk-kind-live.sh'. Whether to wire it into NEEDS_CONTAINER or delete it is rip-cage-b8kd.14's call (rip-cage-1as6.10).
# tests/test-dind-compose-disk-kind-live.sh -- LIVE effect-based proof for
# the DinD/compose disk-kind docker-data volume surface (rip-cage-75rq, S11
# of the msb migration epic rip-cage-tsf2).
#
# Wires the proven-but-unwired capability (findings §10b): a cage running
# nested Docker/compose needs /var/lib/docker on a **disk-kind** (virtio-blk)
# msb named volume, not the virtiofs default, because docker's overlay2
# storage driver cannot write whiteout files onto virtiofs/overlayfs.
#
# C1 boots with `msb run --conf` on a native config: network.allow plus the
# volume as a `named:` mount row. msb's config takes no kind or size on such a
# row, so the disk volume is made first with `msb volume create --kind disk`.
#
# In-cage client knobs the spike found necessary (findings §10b) are
# IMAGE-SPECIFIC boot-time/runtime knobs, so this
# test applies them directly at `msb run`/exec time (confirmed live during
# this bead's own pre-flight: `--init auto` does NOT reliably hand off to
# docker:dind's dockerd -- it falls back to a generic /sbin/init and
# dockerd never starts; the explicit
# `--init /usr/local/bin/dockerd-entrypoint.sh --init-arg dockerd` form is
# required):
#   - `--init /usr/local/bin/dockerd-entrypoint.sh --init-arg dockerd` at
#     `msb run` time, so dockerd is PID1-supervised (survives `msb exec`
#     returning), not a backgrounded child of a transient exec session.
#   - `PGSSLMODE=disable` on the psql client (SSL negotiation stalls
#     through the nested-docker network otherwise).
#   - connect to the compose service over TCP from the cage, never
#     `docker exec` into the nested container (that path hangs on a nested
#     TTY/stream issue per findings §10b).
#
# Per the msb-verification discipline (bd memory
# msb-netstack-fake-accepts-tcp-connect-not-egress; msb <0.6.10 ONLY for the
# mechanic it is named for, durable for the discipline) and this bead's own
# acceptance text, every assertion here is a REAL effect -- an actual
# written-then-read-back value, a REAL overlay2 mount error, a REAL
# same-PID liveness check -- never a container "healthy" status or
# connect()-success.
#
# Coverage (mirrors the bead's acceptance criteria):
#   C1  a compose-launched postgres service, backed by the disk-kind
#       volume, accepts a real write+read round trip over TCP [criterion 1]
#   C2  a virtiofs-dir volume for the SAME guest path (/var/lib/docker)
#       genuinely fails overlay2 -- real mount error captured, not a status
#       check [criterion 2, negative control]
#   C3  dockerd survives the --init handoff: same PID, still responsive,
#       across independent `msb exec` calls returning [criterion 3]
#
# NEEDS_CONTAINER + NEEDS_MSB + the docker:dind image loaded into msb +
# live network egress (nested `docker pull` of postgres:16-alpine, `apk add
# postgresql-client`). Self-skips (exit 0, SKIP: ...) when any prerequisite
# is missing -- never fakes a PASS.

set -uo pipefail

DIND_IMAGE="docker:dind"
RUN_ID="$$"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: jq not available -- skipping $(basename "$0")"
  exit 0
fi
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not available -- skipping $(basename "$0")"
  exit 0
fi
if ! msb image list --format json >/dev/null 2>&1; then
  echo "SKIP: msb not responsive -- skipping $(basename "$0")"
  exit 0
fi
if ! grep -qF "\"reference\": \"${DIND_IMAGE}\"" <<<"$(msb image list --format json 2>/dev/null)"; then
  echo "SKIP: ${DIND_IMAGE} not loaded into msb -- skipping $(basename "$0") (run: msb pull docker:dind)"
  exit 0
fi

CAGE_C1="75rq-probe-c1-${RUN_ID}"
CAGE_C2="75rq-probe-c2-${RUN_ID}"
VOL_DISK="75rq-diskvol-${RUN_ID}"
VOL_DIR="75rq-dirvol-${RUN_ID}"
SCRATCH_DIR=$(mktemp -d)
INIT_FLAGS=(--init /usr/local/bin/dockerd-entrypoint.sh --init-arg dockerd)
# The cage's own command only idles. With none, msb runs the image's default
# command too: a second dockerd, which exits on the first one's pid file; msb
# then drains the cage and every later exec hangs (seen on msb 0.8.5).
IDLE_CMD=(-- sleep 3600)

cleanup() {
  msb remove -f "$CAGE_C1" >/dev/null 2>&1 || true
  msb remove -f "$CAGE_C2" >/dev/null 2>&1 || true
  msb volume remove "$VOL_DISK" >/dev/null 2>&1 || true
  msb volume remove "$VOL_DIR" >/dev/null 2>&1 || true
  rm -rf "$SCRATCH_DIR"
  rm -f /tmp/75rq-*.err
}
trap cleanup EXIT

# ===========================================================================
# C1: disk-kind volume -> real compose-service write+read round trip over TCP
# ===========================================================================
echo ""
echo "=== C1: disk-kind docker-data volume -> real compose postgres write+read round trip over TCP ==="

# network.allow covers what nested dockerd/apk need to reach: the registry
# pull path (registry-1.docker.io, auth.docker.io, production.cloudfront.
# docker.com -- the actual blob-storage CDN host, confirmed live) and the
# Alpine package CDN (apk add postgresql-client below). `policy: none` is
# default-deny: with these lines missing, every pull fails in DNS, which looks
# like a flaky network from inside the guest. `strict: false` because nested
# dockerd's HTTPS is not intercepted here (no secret is bound), and strict mode
# cuts HTTPS it cannot read.
cat > "${SCRATCH_DIR}/cage.yaml" <<YAML
network:
  policy: none
  strict: false
  allow:
    - "registry-1.docker.io:tcp:443"
    - "auth.docker.io:tcp:443"
    - "production.cloudfront.docker.com:tcp:443"
    - "cdn.alpinelinux.org:tcp:443"
mounts:
  - named: "${VOL_DISK}"
    target: /var/lib/docker
YAML
if msb volume create --name "$VOL_DISK" --kind disk --size 6G >/tmp/75rq-c1-volcreate.err 2>&1; then
  pass "C1 setup: disk-kind volume created"
else
  fail "C1 setup: failed to create the disk-kind volume" "$(cat /tmp/75rq-c1-volcreate.err)"
fi

if msb run -d --name "$CAGE_C1" --replace --conf "${SCRATCH_DIR}/cage.yaml" "${INIT_FLAGS[@]}" "$DIND_IMAGE" "${IDLE_CMD[@]}" >/tmp/75rq-c1-boot.err 2>&1; then
  pass "C1 setup: cage boots from the native config, disk-kind volume + --init dockerd handoff"
else
  fail "C1 setup: cage failed to boot" "$(cat /tmp/75rq-c1-boot.err)"
fi

# Poll for dockerd readiness under the --init handoff (boot-time variance)
# instead of a single fixed sleep.
for _ in 1 2 3 4 5 6; do
  msb exec "$CAGE_C1" -- sh -c 'docker info >/dev/null 2>&1' && break
  sleep 5
done

C1_STORAGE_DRIVER=$(msb exec "$CAGE_C1" -- sh -c "docker info 2>/dev/null | grep -i 'Storage Driver'" 2>/tmp/75rq-c1-info.err)
if [[ "$C1_STORAGE_DRIVER" == *"overlayfs"* ]]; then
  pass "C1: nested dockerd reports overlayfs storage driver on the disk-kind volume"
else
  fail "C1: expected overlayfs storage driver" "$C1_STORAGE_DRIVER stderr=$(cat /tmp/75rq-c1-info.err)"
fi

printf '%s\n' \
  'services:' \
  '  db:' \
  '    image: postgres:16-alpine' \
  '    environment:' \
  '      POSTGRES_PASSWORD: s11pass' \
  '      POSTGRES_USER: s11user' \
  '      POSTGRES_DB: s11db' \
  '    ports:' \
  '      - "15432:5432"' \
  > "${SCRATCH_DIR}/compose.yml"

msb exec "$CAGE_C1" -- mkdir -p /tmp/75rq-compose >/dev/null 2>&1
if msb copy "${SCRATCH_DIR}/compose.yml" "${CAGE_C1}:/tmp/75rq-compose/compose.yml" >/tmp/75rq-c1-copy.err 2>&1; then
  pass "C1 setup: compose.yml staged into the cage via msb copy"
else
  fail "C1 setup: failed to stage compose.yml" "$(cat /tmp/75rq-c1-copy.err)"
fi

# Pre-warm the image via a direct `docker pull` (retried -- ordinary
# registry-network resilience, not a workaround for anything msb-specific)
# before compose up. The config's network.allow names the registry hosts.
for _ in 1 2 3; do
  msb exec "$CAGE_C1" -- sh -c 'docker pull postgres:16-alpine >/dev/null 2>&1' && break
  sleep 5
done

C1_COMPOSE_UP_OK=""
for _ in 1 2 3; do
  if msb exec -w /tmp/75rq-compose "$CAGE_C1" -- docker compose up -d >/tmp/75rq-c1-compose-up.err 2>&1; then
    C1_COMPOSE_UP_OK=1
    break
  fi
  sleep 4
done
if [[ -n "$C1_COMPOSE_UP_OK" ]]; then
  pass "C1 setup: docker compose up -d created the postgres service on the disk-kind volume"
else
  fail "C1 setup: docker compose up -d failed after retries" "$(cat /tmp/75rq-c1-compose-up.err)"
fi

# --- real write+read round trip over TCP from the CAGE (not `docker exec`
# into the nested container), PGSSLMODE=disable per findings §10b ---
for _ in 1 2 3; do
  msb exec "$CAGE_C1" -- sh -c 'command -v psql >/dev/null 2>&1 || apk add --no-cache postgresql-client >/dev/null 2>&1'
  if msb exec "$CAGE_C1" -- sh -c 'command -v psql' >/dev/null 2>&1; then
    break
  fi
  sleep 5
done

# Wait for postgres to answer a query over TCP: first start runs initdb, and
# until the real server listens the published port accepts and then drops the
# connection. The write below still runs once and must succeed.
for _ in $(seq 1 30); do
  msb exec "$CAGE_C1" -- sh -c 'PGPASSWORD=s11pass PGSSLMODE=disable PGCONNECT_TIMEOUT=5 psql -h 127.0.0.1 -p 15432 -U s11user -d s11db -tAc "SELECT 1"' >/dev/null 2>&1 && break
  sleep 2
done

# Write and read as SEPARATE statements/calls so the read's output is
# EXACTLY the value (not concatenated with CREATE TABLE/INSERT status
# lines from a combined multi-statement -c call).
C1_WRITE_VALUE="75rq-$(date +%s)-${RUN_ID}"
msb exec "$CAGE_C1" -- sh -c "PGPASSWORD=s11pass PGSSLMODE=disable psql -h 127.0.0.1 -p 15432 -U s11user -d s11db -c \"CREATE TABLE IF NOT EXISTS s11_probe(val text); INSERT INTO s11_probe VALUES ('${C1_WRITE_VALUE}');\"" >/tmp/75rq-c1-write.err 2>&1
C1_QUERY_OUT=$(msb exec "$CAGE_C1" -- sh -c "PGPASSWORD=s11pass PGSSLMODE=disable psql -h 127.0.0.1 -p 15432 -U s11user -d s11db -tAc \"SELECT val FROM s11_probe WHERE val = '${C1_WRITE_VALUE}';\"" 2>/tmp/75rq-c1-query.err)
if [[ "$C1_QUERY_OUT" == "$C1_WRITE_VALUE" ]]; then
  pass "C1: REAL write+read round trip over TCP -- wrote '${C1_WRITE_VALUE}', read back the SAME value (not a healthy-container status)"
else
  fail "C1: expected the written value read back over TCP" "wrote='${C1_WRITE_VALUE}' got='${C1_QUERY_OUT}' write_stderr=$(cat /tmp/75rq-c1-write.err) read_stderr=$(cat /tmp/75rq-c1-query.err)"
fi

msb remove -f "$CAGE_C1" >/dev/null 2>&1 || true
# C3 re-creates VOL_DISK fresh below; remove it here so that create isn't a
# collide-with-C1's-leftover-volume false failure (the volume's cross-cage
# persistence itself is proven separately in the msb spike findings, not
# re-tested here).
msb volume remove "$VOL_DISK" >/dev/null 2>&1 || true

# ===========================================================================
# C2: negative control -- a virtiofs-dir volume for the SAME path
# (/var/lib/docker) genuinely fails overlay2
# ===========================================================================
echo ""
echo "=== C2 (negative control): virtiofs-dir volume at /var/lib/docker fails overlay2 with a REAL error ==="

if msb volume create --name "$VOL_DIR" --kind dir >/tmp/75rq-c2-volcreate.err 2>&1; then
  pass "C2 setup: dir-kind (virtiofs) volume created"
else
  fail "C2 setup: failed to create dir-kind volume" "$(cat /tmp/75rq-c2-volcreate.err)"
fi

if msb run -d --name "$CAGE_C2" --replace --mount-named "${VOL_DIR}:/var/lib/docker" "${INIT_FLAGS[@]}" "$DIND_IMAGE" "${IDLE_CMD[@]}" >/tmp/75rq-c2-boot.err 2>&1; then
  pass "C2 setup: negative-control cage boots with a virtiofs-dir volume at /var/lib/docker"
else
  fail "C2 setup: negative-control cage failed to boot" "$(cat /tmp/75rq-c2-boot.err)"
fi

for _ in 1 2 3 4 5 6; do
  msb exec "$CAGE_C2" -- sh -c 'docker info >/dev/null 2>&1' && break
  sleep 5
done

# Retry the pull specifically (ordinary registry-network resilience) so a
# failed PULL never masquerades as the overlay2 failure we're actually
# probing for here. This cage boots with a plain --mount-named (no config,
# so no default-deny) -- open egress by design,
# since C2 is a negative control isolating the storage-driver behavior, not
# a probe of the net-rule surface.
for _ in 1 2 3; do
  msb exec "$CAGE_C2" -- sh -c 'docker pull postgres:16-alpine >/dev/null 2>&1' && break
  sleep 4
done
# _is_mount_failure TEXT -- docker's own words for "the storage driver could not
# mount this": overlay2's, or the containerd snapshotter's (docker 29), whose
# reason after the prefix varies per run.
_is_mount_failure() {
  [[ "$1" == *"mount callback failed on /tmp/containerd-mount"* ]] && return 0
  [[ "$1" == *"overlay"* && ( "$1" == *"invalid argument"* || "$1" == *"whiteout"* || "$1" == *"operation not permitted"* ) ]]
}
C2_RUN_ERR=$(msb exec "$CAGE_C2" -- sh -c 'docker run --rm postgres:16-alpine echo hello' 2>&1)
if _is_mount_failure "$C2_RUN_ERR"; then
  pass "C2: virtiofs-dir volume genuinely fails to mount a container with a REAL error (confirms disk-kind is required, not incidental): $(grep -m1 -E 'mount callback failed|overlay' <<<"$C2_RUN_ERR")"
else
  fail "C2: expected a real mount failure on the virtiofs-dir volume" "$C2_RUN_ERR"
fi
# The same match must stay red for the two failures that are not about storage.
C2_PULL_ERR=$(msb exec "$CAGE_C2" -- sh -c 'docker run --rm postgres:no-such-tag-75rq echo hello' 2>&1)
C2_DEAD_ERR=$(msb exec "$CAGE_C2" -- sh -c 'docker -H unix:///no-daemon.sock run --rm postgres:16-alpine echo hello' 2>&1)
if [[ -n "$C2_PULL_ERR" && -n "$C2_DEAD_ERR" ]] && ! _is_mount_failure "$C2_PULL_ERR" && ! _is_mount_failure "$C2_DEAD_ERR"; then
  pass "C2 control: a failed pull and a dead daemon are not taken for a mount failure"
else
  fail "C2 control: a failed pull or a dead daemon reads as a mount failure" "pull='${C2_PULL_ERR}' dead='${C2_DEAD_ERR}'"
fi

msb remove -f "$CAGE_C2" >/dev/null 2>&1 || true

# ===========================================================================
# C3: dockerd survives the --init handoff (not reaped when msb exec returns)
# ===========================================================================
echo ""
echo "=== C3: dockerd survives via --init handoff -- not reaped when msb exec returns ==="

if msb volume create --name "$VOL_DISK" --kind disk --size 6G >/tmp/75rq-c3-volcreate.err 2>&1; then
  pass "C3 setup: disk-kind volume (re)created"
else
  fail "C3 setup: failed to create disk-kind volume" "$(cat /tmp/75rq-c3-volcreate.err)"
fi

if msb run -d --name "$CAGE_C1" --replace --mount-named "${VOL_DISK}:/var/lib/docker:kind=disk,size=6G" "${INIT_FLAGS[@]}" "$DIND_IMAGE" "${IDLE_CMD[@]}" >/tmp/75rq-c3-boot.err 2>&1; then
  pass "C3 setup: cage boots with disk-kind volume + --init dockerd handoff"
else
  fail "C3 setup: cage failed to boot" "$(cat /tmp/75rq-c3-boot.err)"
fi

for _ in 1 2 3 4 5 6; do
  msb exec "$CAGE_C1" -- sh -c 'pgrep dockerd >/dev/null 2>&1' && break
  sleep 5
done

C3_PID_BEFORE=$(msb exec "$CAGE_C1" -- sh -c 'pgrep dockerd' 2>/tmp/75rq-c3-pid1.err)
if [[ -n "$C3_PID_BEFORE" ]]; then
  pass "C3: dockerd is running (pid=${C3_PID_BEFORE}) after the --init handoff"
else
  fail "C3: expected a live dockerd pid" "$(cat /tmp/75rq-c3-pid1.err)"
fi

# An independent `msb exec` call that fully returns -- if dockerd were a
# backgrounded child of an exec session (the pre-handoff footgun findings
# §10b documents), it would be reaped here.
msb exec "$CAGE_C1" -- sh -c 'echo unrelated-command-that-returns' >/dev/null 2>&1

C3_PID_AFTER=$(msb exec "$CAGE_C1" -- sh -c 'pgrep dockerd' 2>/tmp/75rq-c3-pid2.err)
C3_RESPONSIVE=$(msb exec "$CAGE_C1" -- sh -c 'docker version --format "{{.Server.Version}}"' 2>/tmp/75rq-c3-responsive.err)
if [[ -n "$C3_PID_AFTER" && "$C3_PID_AFTER" == "$C3_PID_BEFORE" && -n "$C3_RESPONSIVE" ]]; then
  pass "C3: dockerd SURVIVES -- SAME pid (${C3_PID_AFTER}) and still responsive (docker ${C3_RESPONSIVE}) after an independent msb exec returned"
else
  fail "C3: expected dockerd to survive with the same pid and stay responsive" "before='${C3_PID_BEFORE}' after='${C3_PID_AFTER}' responsive='${C3_RESPONSIVE}' stderr=$(cat /tmp/75rq-c3-pid2.err)"
fi

msb remove -f "$CAGE_C1" >/dev/null 2>&1 || true

echo ""
if (( FAILURES > 0 )); then
  echo "=== test-dind-compose-disk-kind-live.sh: ${FAILURES}/${TOTAL} failure(s) ==="
  exit 1
fi
echo "=== test-dind-compose-disk-kind-live.sh: all ${TOTAL} tests passed ==="

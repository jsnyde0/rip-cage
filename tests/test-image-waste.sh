#!/usr/bin/env bash
# test-image-waste.sh -- the base image carries no install leftovers
# (rip-cage-pawn). Measured on a desk image built FROM rip-cage, three of the
# base's install steps left ~800 MB nothing at runtime reads:
#
#   W1  /root/.npm               npm's download cache (every `npm install -g`)
#   W2  bun's @oven/* packages   npm installs every CPU build of bun; bun's own
#                                postinstall copies the one it picked into
#                                bun/bin, and the packages stay behind
#   W3  /root/.local/bin/uv(x)   uv's installer default; the image copied the
#                                binaries to /usr/local/bin and kept both
#
# Each path is removed in the SAME RUN layer that creates it, or a later layer
# only hides the bytes. So L1 also reads the image's layer history: a layer
# that deletes one of these paths and is not the install layer would still
# pass W1-W3 while saving nothing.
#
# T1 is the other half: every tool the strip touches still answers --version.
#
# Tier: NEEDS_CONTAINER (needs a built image). RC_WASTE_IMAGE names the image
# under test, default rip-cage:latest. Self-skips without docker or the image.
set -uo pipefail

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1${2:+ -- got: $2}"; FAILURES=$((FAILURES + 1)); }

IMAGE="${RC_WASTE_IMAGE:-rip-cage:latest}"

if ! command -v docker >/dev/null 2>&1; then
  echo "SKIP: docker is required to inspect the built image (NEEDS_CONTAINER)."
  exit 0
fi
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "SKIP: image $IMAGE is not built (NEEDS_CONTAINER)."
  exit 0
fi

# One root shell reads every path, so the answer is the image's, not the agent's view.
_root() { docker run --rm --user root --entrypoint sh "$IMAGE" -c "$1" 2>&1; }

echo "=== W1-W3: no install leftovers in $IMAGE ==="
for spec in \
  "W1:/root/.npm" \
  "W2:/usr/lib/node_modules/bun/node_modules/@oven" \
  "W3:/root/.local/bin/uv" \
  "W3:/root/.local/bin/uvx"; do
  id="${spec%%:*}"; path="${spec#*:}"
  if out=$(_root "test -e '$path' && du -sh '$path'"); then
    fail "$id $path is absent" "$out"
  else
    pass "$id $path is absent"
  fi
done

echo "=== L1: each removal rides its install layer ==="
# A RUN that removes the npm cache or bun's @oven packages must also be the
# RUN that installs with npm; otherwise the bytes sit in an earlier layer.
hist=$(docker history --no-trunc --format '{{.CreatedBy}}' "$IMAGE" 2>&1)
stray=$(printf '%s\n' "$hist" | grep -E 'rm -rf[^|]*(/root/\.npm|@oven)' | grep -v 'npm install' || true)
if [[ -z "$stray" ]]; then
  pass "L1 no layer removes npm leftovers apart from its install"
else
  fail "L1 no layer removes npm leftovers apart from its install" "$(printf '%s' "$stray" | cut -c1-200)"
fi

echo "=== T1: every touched tool still answers ==="
for tool in claude pi bun uv uvx; do
  if out=$(docker run --rm --entrypoint "$tool" "$IMAGE" --version 2>&1) && [[ -n "$out" ]]; then
    pass "T1 $tool --version: $(printf '%s' "$out" | head -1)"
  else
    fail "T1 $tool --version exits 0" "$out"
  fi
done

echo
if [[ "$FAILURES" -gt 0 ]]; then
  echo "$FAILURES check(s) failed"
  exit 1
fi
echo "All image-waste checks passed"

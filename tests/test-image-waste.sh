#!/usr/bin/env bash
# test-image-waste.sh -- the base image carries no install leftovers
# (rip-cage-pawn). Measured on a desk image built FROM rip-cage, three of the
# base's install steps left ~800 MB nothing at runtime reads:
#
#   W1  /root/.npm               npm's download cache (every `npm install -g`)
#   (W2, bun's @oven/* packages, left with bun: examples/bun, rip-cage-0xm8.4.)
#   W3  /root/.local/bin/uv(x)   uv's installer default; the image copied the
#                                binaries to /usr/local/bin and kept both
#
# Each path is removed in the SAME RUN layer that creates it, or a later layer
# only hides the bytes. So L1 also reads the image's layer history: a layer
# that deletes one of these paths and is not the install layer would still
# pass W1-W3 while saving nothing.
#
# A second pass (rip-cage-4bvb) adds three more classes:
#
#   W4  docs, man pages, info, translations   dpkg path-exclude config written
#                                before the first apt-get install, so no package
#                                lays them down (copyright files are kept)
#   W5  bd-real's debug info     the go-builder links with -s -w
#   W6  libicu-dev, libzstd-dev, openssh-server   bd's build headers stay in the
#                                go-builder stage, and no cage runs an ssh server
#                                (rip-cage-0xm8.1.1)
#   W7  koffi, ~24 MB of native prebuilds   pi 1.x no longer depends on it; it
#                                comes back only with the retired pi package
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

echo "=== W1, W3: no install leftovers in $IMAGE ==="
for spec in \
  "W1:/root/.npm" \
  "W3:/root/.local/bin/uv" \
  "W3:/root/.local/bin/uvx"; do
  id="${spec%%:*}"; path="${spec#*:}"
  # /usr/local/bin/uv is the known-present path: a dead `docker run` is not absence.
  if out=$(_root "test -e /usr/local/bin/uv || exit 3; if test -e '$path'; then du -sh '$path'; exit 1; fi; echo absent") \
      && [[ "$out" == *absent ]]; then
    pass "$id $path is absent"
  else
    fail "$id $path is absent" "${out:-probe failed}"
  fi
done

echo "=== W4: no package docs, man pages or translations beyond the debian base ==="
# The base layer (debian:trixie) ships ~8M docs, ~5M man, ~32M locale we
# cannot reclaim; the ceilings sit just above it. Before the strip: 69M/29M/77M.
for spec in "/usr/share/doc:15" "/usr/share/man:8" "/usr/share/locale:40"; do
  path="${spec%%:*}"; cap="${spec#*:}"
  mb=$(_root "du -sm '$path' | cut -f1")
  if [[ "$mb" =~ ^[0-9]+$ ]] && (( mb <= cap )); then
    pass "W4 $path is ${mb}M (<= ${cap}M)"
  else
    fail "W4 $path is <= ${cap}M" "$mb"
  fi
done
if out=$(_root "test -f /usr/share/doc/git/copyright && test -f /usr/share/doc/nodejs/copyright"); then
  pass "W4 package copyright files are kept"
else
  fail "W4 package copyright files are kept" "$out"
fi

echo "=== W5: bd-real carries no debug info ==="
out=$(_root "readelf -S /usr/local/bin/bd-real | grep -c '\.debug_' || true")
if [[ "$out" == "0" ]]; then
  pass "W5 bd-real has no .debug_* sections"
else
  fail "W5 bd-real has no .debug_* sections" "$out"
fi

echo "=== W6: no bd build headers and no ssh server ==="
# git is the known-installed package: a dead `docker run` is not absence.
# shellcheck disable=SC2016  # dpkg-query expands these fields, not the shell
out=$(_root 'dpkg-query -W -f "\${db:Status-Abbrev} \${Package}\n" git libicu-dev libzstd-dev openssh-server 2>/dev/null | grep "^ii"; echo PROBED')
if [[ "$out" == "ii  git"$'\n'PROBED ]]; then
  pass "W6 libicu-dev, libzstd-dev and openssh-server are not installed"
else
  fail "W6 libicu-dev, libzstd-dev and openssh-server are not installed" "$out"
fi

echo "=== W7: pi brings no koffi and no retired @mariozechner package ==="
# The new package's dir is the known-present path: a dead `docker run` is not absence.
if out=$(_root "test -d /usr/lib/node_modules/@earendil-works/pi-coding-agent || exit 3; find /usr/lib/node_modules -type d \( -name koffi -o -name @mariozechner \) -prune; echo PROBED") \
    && [[ "$out" == PROBED ]]; then
  pass "W7 no koffi and no @mariozechner package"
else
  fail "W7 no koffi and no @mariozechner package" "${out:-probe failed}"
fi

echo "=== L1: each removal rides its install layer ==="
# A RUN that removes the npm cache must also be the RUN that installs with
# npm; otherwise the bytes sit in an earlier layer.
hist_rc=0
hist=$(docker history --no-trunc --format '{{.CreatedBy}}' "$IMAGE" 2>&1) || hist_rc=$?
stray=$(printf '%s\n' "$hist" | grep -E 'rm -rf[^|]*/root/\.npm' | grep -v 'npm install' || true)
# Docs, man pages and translations leave by dpkg config, never by a later rm.
stray+=$(printf '%s\n' "$hist" | grep -E 'rm -rf[^|]*/usr/share/(doc|man|locale|info)' || true)
if [[ $hist_rc -ne 0 || "$hist" != *"npm install"* ]]; then
  fail "L1 cannot read the image's layer history" "exit ${hist_rc}, or no npm install layer in it"
elif [[ -z "$stray" ]]; then
  pass "L1 no layer removes npm leftovers apart from its install"
else
  fail "L1 no layer removes npm leftovers apart from its install" "$(printf '%s' "$stray" | cut -c1-200)"
fi

# The default image's tool set: the floor (bd/Dolt included) plus the claude and pi
# recipes. mise and bun are recipes, so T3 checks they are gone (rip-cage-0xm8.4).
echo "=== T1: every default-image tool still answers ==="
for tool in claude pi uv uvx bd node gh; do
  if out=$(docker run --rm --entrypoint "$tool" "$IMAGE" --version 2>&1) && [[ -n "$out" ]]; then
    pass "T1 $tool --version: $(printf '%s' "$out" | head -1)"
  else
    fail "T1 $tool --version exits 0" "$out"
  fi
done
# Dolt (bd's storage engine) takes a subcommand, not a flag.
if out=$(docker run --rm --entrypoint dolt "$IMAGE" version 2>&1) && [[ -n "$out" ]]; then
  pass "T1 dolt version: $(printf '%s' "$out" | head -1)"
else
  fail "T1 dolt version exits 0" "$out"
fi

echo "=== T3: no mise or bun in the default image ==="
# uv is the known-present tool: a dead `docker run` is not absence.
out=$(docker run --rm --entrypoint sh "$IMAGE" -c 'command -v uv; command -v mise; command -v bun; echo PROBED' 2>&1)
if [[ "$out" == /usr/local/bin/uv$'\n'PROBED ]]; then
  pass "T3 mise and bun are absent"
else
  fail "T3 mise and bun are absent" "$out"
fi

echo
if [[ "$FAILURES" -gt 0 ]]; then
  echo "$FAILURES check(s) failed"
  exit 1
fi
echo "All image-waste checks passed"

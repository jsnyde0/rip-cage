#!/usr/bin/env bash
# tests/test-dockerfile-copy-modes.sh -- static pins on cage/Dockerfile.
#
#   M1 (rip-cage-z59s) every COPY from the build context carries --chmod=<mode>,
#      so the image's file modes do not depend on the checkout's umask (a
#      umask-002 clone used to ship settings.json 0664 and bd 0775, which the
#      floor probe refuses). COPY --from=<stage> is exempt: its mode comes
#      from the builder stage, not the checkout.
#   M2 no COPY into a root-owned path grants group or world write
#   S1 (rip-cage-zqjz.2.1) line 1 is a `# syntax=` directive pinning the
#      frontend by version AND sha256 digest, never a floating tag alone
#
# Host-only, no docker.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DF="${SCRIPT_DIR}/../cage/Dockerfile"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

copies="$(grep -nE '^COPY ' "$DF" | grep -v -- '--from=')"
missing="$(grep -v -- '--chmod=' <<<"$copies" || true)"
if [[ -z "$copies" ]]; then
  fail "M1 found no COPY lines (grep target moved?)"
elif [[ -n "$missing" ]]; then
  fail "M1 COPY without --chmod (mode follows the checkout's umask): ${missing}"
else
  pass "M1 all $(wc -l <<<"$copies" | tr -d ' ') context COPY lines carry --chmod"
fi

loose="$(grep -oE -- '--chmod=[0-7]+' <<<"$copies" | sed 's/--chmod=//' | awk '{m=$0; g=substr(m,length(m)-1,1); o=substr(m,length(m),1); if (g ~ /[2367]/ || o ~ /[2367]/) print m}')"
if [[ -n "$loose" ]]; then
  fail "M2 a COPY mode grants group/world write: ${loose}"
else
  pass "M2 no COPY mode grants group or world write"
fi

line1="$(head -1 "$DF")"
if [[ "$line1" =~ ^#\ syntax=docker/dockerfile:[0-9]+\.[0-9]+(\.[0-9]+)?@sha256:[0-9a-f]{64}$ ]]; then
  pass "S1 frontend pinned by version and digest: ${line1#\# syntax=}"
else
  fail "S1 line 1 is not a version+digest syntax pin: ${line1}"
fi

echo ""
[[ "$FAILURES" -eq 0 ]] && { echo "All tests passed"; exit 0; }
echo "${FAILURES} test(s) failed"; exit 1

#!/usr/bin/env bash
# tests/test-dockerfile-copy-modes.sh -- static pins on cage/Dockerfile.
#
#   M1 (rip-cage-z59s) every COPY from the build context sets an explicit mode
#      (--chmod=<mode>, or an octal `RUN chmod` of its destination within 3 lines),
#      so the image's file modes do not depend on the checkout's umask (a
#      umask-002 clone used to ship settings.json 0664 and bd 0775, which the
#      floor probe refuses). COPY --from=<stage> is exempt: its mode comes
#      from the builder stage, not the checkout. So is a COPY into /tmp/: a
#      recipe's boot fragment staged there is read by the next root RUN and
#      deleted in it (rip-cage-n7kw.11.2), so no mode of it reaches the image.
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
# A COPY without --chmod passes only if one of the next 3 lines sets an octal
# mode on its destination (`chmod 0555 <dst>`); `chmod +x` does not count, it
# leaves a umask-002 group-write bit in place.
missing=""
while IFS= read -r row; do
  [[ "$row" == *"--chmod="* ]] && continue
  n="${row%%:*}"; dst="${row##* }"
  [[ "$dst" == /tmp/* ]] && continue
  if ! grep -qE "chmod 0[0-7]{3} ([^ ]+ )*${dst}( |\$)" <<<"$(sed -n "$((n + 1)),$((n + 3))p" "$DF")"; then
    missing+="${row}"$'\n'
  fi
done <<<"$copies"
if [[ -z "$copies" ]]; then
  fail "M1 found no COPY lines (grep target moved?)"
elif [[ -n "$missing" ]]; then
  fail "M1 COPY without --chmod (mode follows the checkout's umask): ${missing}"
else
  pass "M1 all $(wc -l <<<"$copies" | tr -d ' ') context COPY lines set an explicit mode (--chmod or an octal RUN chmod)"
fi

loose="$({ grep -oE -- '--chmod=[0-7]+' <<<"$copies" | sed 's/--chmod=//'; grep -oE 'chmod 0[0-7]{3}' "$DF" | sed 's/chmod //'; } | awk '{m=$0; g=substr(m,length(m)-1,1); o=substr(m,length(m),1); if (g ~ /[2367]/ || o ~ /[2367]/) print m}')"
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

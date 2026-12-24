#!/usr/bin/env bash
# tests/test-init-names-no-agent.sh -- ratchet (rip-cage-n7kw.12.8): cage/init/init-rip-cage.sh
# names no agent. Every claude/pi/codex/anthropic/CCTOK/PI_CODING/dcg wiring lives in a
# recipe's init hook (examples/<recipe>/init.d/), so init stays generic.
# The grep is parent n7kw.12 acceptance 1, verbatim. EXCEPTIONS below: none today. A line
# may be listed only if it is a generic string that cannot be reworded; give its reason.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INIT="${SCRIPT_DIR}/../cage/init/init-rip-cage.sh"
# EXCEPTIONS (extended-regex of whole matching lines, empty = none):
EXCEPT_RE=''
# A missing or empty init would grep clean.
[[ -s "$INIT" ]] || { echo "FAIL  subject missing or empty: $INIT"; echo "--- Results: 1 failure(s) ---"; exit 1; }
hits="$(grep -n -i -E 'claude|\bpi\b|codex|anthropic|CCTOK|PI_CODING|dcg' "$INIT")"
[[ -n "$EXCEPT_RE" ]] && hits="$(grep -v -E "$EXCEPT_RE" <<<"$hits")"
if [[ -z "$hits" ]]; then
  echo "PASS  init-rip-cage.sh names no agent"
  echo "--- Results: 0 failure(s) ---"
else
  echo "FAIL  init-rip-cage.sh names an agent:"
  echo "$hits"
  echo "--- Results: 1 failure(s) ---"
  exit 1
fi

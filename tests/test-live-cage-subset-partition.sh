#!/usr/bin/env bash
# test-live-cage-subset-partition.sh -- rip-cage-1gfe (ADR-013 D5).
#
# Every NEEDS_CONTAINER file in tests/run-host.sh lands in exactly one place:
# the live-cage CI job's LIVE_SUBSET (.github/workflows/live-cage-kvm.yml), or
# that workflow's named exclusion list (the comment lines "#     test-*.sh  why"),
# which the release ceremony's local live run covers. A new live file added to
# NEEDS_CONTAINER and forgotten here would otherwise run nowhere on a schedule:
# the exact gap rip-cage-1as6.6 found.
#
# Host-only: reads two files, boots nothing. Needs yq (mikefarah v4).
#
# Negative controls: the same check runs on scratch copies with one subset
# entry dropped, and with one name in both lists, and must FAIL on each.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
RUN_HOST="${REPO}/tests/run-host.sh"
WF="${REPO}/.github/workflows/live-cage-kvm.yml"

if ! command -v yq >/dev/null 2>&1; then
  echo "SKIP: yq not on PATH"
  exit 0
fi

FAILS=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILS=$((FAILS + 1)); }

# needs_container <run-host.sh>: the NEEDS_CONTAINER basenames, one per line.
needs_container() {
  awk '/^NEEDS_CONTAINER=\(/{on=1; next} on && /^\)/{exit} on' "$1" \
    | grep -oE '^[[:space:]]*"[^"]+"' | tr -d ' "' | sort
}
# live_subset <workflow>: LIVE_SUBSET basenames, one per line.
live_subset() { yq '.env.LIVE_SUBSET' "$1" | tr ',' '\n' | sed 's/[[:space:]]//g' | grep -v '^$' | sort; }
# excluded <workflow>: the named exclusions ("#     test-x.sh   reason").
excluded() { grep -oE '^#[[:space:]]+test-[A-Za-z0-9._-]+\.sh[[:space:]]' "$1" | awk '{print $2}' | sort; }

# check <run-host.sh> <workflow>: prints one line per violation; exit 1 if any.
check() {
  local nc sub exc bad=0
  nc="$(needs_container "$1")"; sub="$(live_subset "$2")"; exc="$(excluded "$2")"
  [[ -n "$nc" && -n "$sub" ]] || { echo "empty list (parse failed)"; return 1; }
  local both; both="$(comm -12 <(echo "$sub") <(echo "$exc"))"
  [[ -z "$both" ]] || { echo "in both subset and exclusions: $both"; bad=1; }
  local nowhere; nowhere="$(comm -23 <(echo "$nc") <(sort -u <(echo "$sub"; echo "$exc")))"
  [[ -z "$nowhere" ]] || { echo "NEEDS_CONTAINER file in neither list: $nowhere"; bad=1; }
  local stray; stray="$(comm -13 <(echo "$nc") <(sort -u <(echo "$sub"; echo "$exc")))"
  [[ -z "$stray" ]] || { echo "listed but not in NEEDS_CONTAINER: $stray"; bad=1; }
  return "$bad"
}

# P1: the real files partition cleanly.
if out="$(check "$RUN_HOST" "$WF")"; then
  pass "P1 every NEEDS_CONTAINER file is in exactly one of LIVE_SUBSET / named exclusions ($(needs_container "$RUN_HOST" | wc -l | tr -d ' ') files)"
else
  fail "P1 partition broken: $out"
fi

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/rc-1gfe.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

# N1: drop the first subset entry -> that file is in neither list.
first="$(live_subset "$WF" | head -1)"
sed "s/\b${first},//" "$WF" > "$SCRATCH/drop.yml"
if out="$(check "$RUN_HOST" "$SCRATCH/drop.yml")"; then
  fail "N1 dropping ${first} from LIVE_SUBSET went unnoticed"
elif [[ "$out" == *"$first"* ]]; then
  pass "N1 dropping ${first} from LIVE_SUBSET is caught"
else
  fail "N1 caught, but not naming ${first}: $out"
fi

# N2: name a subset file in the exclusion list too -> in both.
sed "s|^#   Credentialed|#     ${first}  dup\n#   Credentialed|" "$WF" > "$SCRATCH/dup.yml"
if out="$(check "$RUN_HOST" "$SCRATCH/dup.yml")"; then
  fail "N2 ${first} in both lists went unnoticed"
elif [[ "$out" == *"in both"* ]]; then
  pass "N2 a file in both lists is caught"
else
  fail "N2 caught, but for another reason: $out"
fi

[[ "$FAILS" -eq 0 ]] || exit 1

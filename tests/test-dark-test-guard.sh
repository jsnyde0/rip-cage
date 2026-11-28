#!/usr/bin/env bash
# tests/test-dark-test-guard.sh -- rip-cage-1as6.10: no dark test files.
#
# A tests/test-*.sh that no runner invokes never runs, so it can rot green
# forever (ADR-013 D2: a test is in the suite or deleted). This guard lists
# every tests/test-*.sh and fails on one that is neither
#   (a) named by a runner — a `run_test "${SCRIPT_DIR}/<file>"` line in
#       tests/run-host.sh, or a non-comment line naming the file in the
#       Makefile, .github/workflows/*.yml, cli/test.sh or cage/Dockerfile;
#   (b) nor carrying the inline marker `marker: manual-only-probe(<scope>)`
#       in its first 60 lines, with the reason beside it (the convention
#       test-run-host-driver.sh started);
#   (c) nor on PENDING below, the dark files whose wire/mark/delete call is
#       an open bead.
# A PENDING entry that is now registered, marked or deleted is a FAIL too, so
# the list only shrinks.
#
# Reachability is per runner (mem not-wired-into-the-host-test): a file named
# only in another test file's prose is still dark.
#
# Self-check first: the guard runs against a scratch copy of the runner files
# with a planted empty tests/test-zz-dark.sh and must flag exactly that file,
# so a guard that cannot fail goes red here.
#
# HOST_ONLY, hermetic, <2 s.
#
# reads-only-probe(run-host.sh): this file reads the driver's run_test lines
# as text and never executes the driver (rip-cage-t0j0's case (j) verifies).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

# Dark files with an open decision bead. Remove an entry when its bead lands.
PENDING=(
  "test-msb-deny-visibility.sh"               # rip-cage-b8kd.14
  "test-msb-engine-deletion-effect-probes.sh" # rip-cage-b8kd.14
  "test-msb-flags-effect-probes.sh"           # rip-cage-b8kd.14
  "test-msb-lifecycle-create-resume.sh"       # rip-cage-b8kd.14
  "test-msb-lifecycle-doctor.sh"              # rip-cage-b8kd.14
  "test-msb-mount-denylist-live.sh"           # rip-cage-b8kd.14
  "test-msb-mount-shape-resume-guard-live.sh" # rip-cage-b8kd.14
)

# _dg_registered ROOT BASENAME -- 0 when a runner under ROOT invokes BASENAME.
_dg_registered() {
  local root="$1" base="$2" f
  # Process substitution, not a pipe: under pipefail, grep -q closing early
  # would SIGPIPE the producer and read as "not found".
  if [[ -f "${root}/tests/run-host.sh" ]] \
     && grep -qF "run_test \"\${SCRIPT_DIR}/${base}\"" < <(grep -v '^[[:space:]]*#' "${root}/tests/run-host.sh"); then
    return 0
  fi
  for f in "${root}/Makefile" "${root}"/.github/workflows/*.yml "${root}"/.github/workflows/*.yaml \
           "${root}/cli/test.sh" "${root}/cage/Dockerfile"; do
    [[ -f "$f" ]] || continue
    if grep -qF "$base" < <(grep -v '^[[:space:]]*#' "$f"); then
      return 0
    fi
  done
  return 1
}

# _dg_marked FILE -- 0 when FILE carries the manual-only marker in its header.
_dg_marked() {
  grep -q 'marker: manual-only-probe(' < <(head -n 60 "$1")
}

_dg_pending() {
  local base="$1" p
  for p in "${PENDING[@]}"; do
    [[ "$p" == "$base" ]] && return 0
  done
  return 1
}

# _dg_dark ROOT -- print the basename of every dark, unmarked, non-pending file.
_dg_dark() {
  local root="$1" f base
  for f in "${root}"/tests/test-*.sh; do
    [[ -f "$f" ]] || continue
    base="$(basename "$f")"
    _dg_registered "$root" "$base" && continue
    _dg_marked "$f" && continue
    _dg_pending "$base" && continue
    echo "$base"
  done
}

echo "=== test-dark-test-guard.sh ==="

# Self-check: planted dark file in a scratch copy of the runners.
DG_TMP=$(mktemp -d "${TMPDIR:-/tmp}/rc-dark-guard.XXXXXX")
trap 'rm -rf "$DG_TMP"' EXIT
mkdir -p "${DG_TMP}/tests" "${DG_TMP}/.github/workflows" "${DG_TMP}/cli" "${DG_TMP}/cage"
cp "${REPO_ROOT}/tests/run-host.sh" "${DG_TMP}/tests/"
cp "${REPO_ROOT}/Makefile" "${DG_TMP}/"
cp "${REPO_ROOT}"/.github/workflows/*.yml "${DG_TMP}/.github/workflows/"
cp "${REPO_ROOT}/cli/test.sh" "${DG_TMP}/cli/"
cp "${REPO_ROOT}/cage/Dockerfile" "${DG_TMP}/cage/"
: > "${DG_TMP}/tests/test-zz-dark.sh"
: > "${DG_TMP}/tests/test-zz-registered.sh"
# shellcheck disable=SC2016  # the literal ${SCRIPT_DIR} is the point: it mimics a driver line
printf '  run_test "${SCRIPT_DIR}/test-zz-registered.sh"  # planted\n' >> "${DG_TMP}/tests/run-host.sh"
printf '#!/usr/bin/env bash\n# marker: manual-only-probe(self-check) -- planted marked file\n' > "${DG_TMP}/tests/test-zz-marked.sh"
SELF=$(_dg_dark "$DG_TMP")
if [[ "$SELF" == "test-zz-dark.sh" ]]; then
  pass "self-check: a planted unregistered file is flagged by name; a marked one and a registered one are not"
else
  fail "self-check: a planted unregistered file is flagged by name; a marked one and a registered one are not" "flagged: '${SELF//$'\n'/, }'"
fi

# The real tree.
DARK=$(_dg_dark "$REPO_ROOT")
if [[ -z "$DARK" ]]; then
  pass "every tests/test-*.sh is run by a runner, marked manual-only, or pending on a bead"
else
  while IFS= read -r base; do
    fail "dark test file: tests/${base}" "no runner invokes it and it carries no 'marker: manual-only-probe(<scope>)' line; register it in tests/run-host.sh, mark it with a reason, or delete it"
  done <<<"$DARK"
fi

# PENDING only shrinks.
STALE=0
for p in "${PENDING[@]}"; do
  if [[ ! -f "${REPO_ROOT}/tests/${p}" ]] || _dg_registered "$REPO_ROOT" "$p" || _dg_marked "${REPO_ROOT}/tests/${p}"; then
    fail "stale PENDING entry: ${p}" "it is deleted, registered or marked now; remove it from PENDING in this file"
    STALE=1
  fi
done
[[ "$STALE" -eq 0 ]] && pass "every PENDING entry is still dark (${#PENDING[@]} entries)"

echo ""
echo "=== $((TOTAL - FAILURES))/$TOTAL passed ==="
[[ "$FAILURES" -eq 0 ]]

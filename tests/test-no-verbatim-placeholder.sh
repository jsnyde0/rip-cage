#!/usr/bin/env bash
set -uo pipefail

# tests/test-no-verbatim-placeholder.sh -- no cage-visible text spells an msb
# secret placeholder verbatim (rip-cage-ureo, widened by rip-cage-6ixm).
#
# msb refuses (403 secret_policy_denied) any request whose body carries a bound
# secret's placeholder (a "$" then MSB_ then the secret's name) toward a host
# that secret is not bound to; toward its own hosts it passes unchanged since
# msb 0.7.5 (#1700). Measured on msb 0.8.5 by rip-cage-hmm4. A cage binds
# several secrets (the template binds CCTOK, the stock image also ships pi),
# and the rip-cage checkout is commonly mounted into cages, so a caged agent
# that quoted such a text toward its own provider would send the placeholder
# in every later model call and lose its session. The rule therefore covers
# every name, CCTOK included. Prose writes `$` + `MSB_<NAME>`; YAML writes
# "\x24MSB_<NAME>", which decodes to the same value (measured on msb 0.7.4).
#
# Scope: docs/reference, docs/decisions, docs/*.md, README.md, CLAUDE.md,
# share/, .claude/skills, examples/, cli/ and the host-gate driver -- the text a
# caged agent is pointed at. tests/ at large is NOT guarded: its files need the
# literal to test the mechanism. The YAML escape "\x24MSB_<NAME>" is the
# sanctioned form and does not match the needle.
#
# ALLOW: a file that may keep the literal, one reason each. An entry that no
# longer holds a hit fails (delete it), so the list cannot rot.
#
# Remove this test only when msb no longer refuses a bound secret's placeholder
# toward a host it is not bound to (docs/reference/auth.md has the measurement).

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

# Built from parts so this file does not itself carry the string.
NEEDLE='$'"MSB_"

RUNNER="tests/run-host"'.sh'   # built from parts: the driver-path references are ratcheted
# docs/*.md is expanded by the shell inside REPO_ROOT; the others are literal.
PATHS=(docs/reference docs/decisions README.md CLAUDE.md share .claude/skills examples cli "$RUNNER")
ALLOW=(
  "docs/decisions/ADR-029-msb-migration.md|FIRM ADR: its prose is edited only by the brain (rip-cage-6ixm)"
  "docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md|FIRM ADR: its prose is edited only by the brain (rip-cage-6ixm)"
  "${RUNNER}|a pre-existing run_test comment names the CCTOK placeholder; the file takes only appended run_test lines (rip-cage-6ixm)"
  "docs/2026-07-07-microvm-spike-findings.md|dated spike record: the literal is the measured evidence"
  "docs/2026-07-09-msb-spike-claude-nonpossession.md|dated spike record: the literal is the measured evidence"
  "docs/2026-07-09-msb-spike-egress-observability.md|dated spike record: the literal is the measured evidence"
  "docs/2026-07-09-msb-spike-https-git-push.md|dated spike record: the literal is the measured evidence"
)

cd "$REPO_ROOT" || exit 1
# shellcheck disable=SC2206  # intentional glob expansion of docs/*.md
PATHS+=(docs/*.md)
for _p in "${PATHS[@]}"; do
  if [[ ! -e "$_p" ]]; then
    echo "FAIL: guarded path ${_p} is missing -- update PATHS, or this test checks nothing"
    exit 1
  fi
done

_rc=0
hits=$(grep -rnF -- "$NEEDLE" "${PATHS[@]}") || _rc=$?
if [[ "$_rc" -gt 1 ]]; then
  echo "FAIL: grep exited ${_rc} over the guarded paths"
  exit 1
fi

fail=0
for _e in "${ALLOW[@]}"; do
  _f="${_e%%|*}"
  if ! grep -qF -- "${_f}:" <<<"$hits"; then
    echo "FAIL: ALLOW entry ${_f} holds no verbatim placeholder any more -- delete the entry"
    fail=1
  fi
  hits=$(grep -vF -- "${_f}:" <<<"$hits")
done
hits=$(grep -v '^$' <<<"$hits")

if [[ -n "$hits" ]]; then
  # shellcheck disable=SC2016  # literal backticks and dollar, printed as-is
  printf '%s\n' 'FAIL: verbatim msb placeholder found (write `$` + `MSB_<NAME>` in prose, "\x24MSB_<NAME>" in YAML):'
  printf '%s\n' "$hits"
  exit 1
fi
[[ "$fail" -eq 0 ]] || exit 1
echo "PASS: no unlisted verbatim msb placeholder in the guarded paths (${#ALLOW[@]} allowlisted files)"
exit 0

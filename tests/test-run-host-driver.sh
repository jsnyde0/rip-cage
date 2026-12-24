#!/usr/bin/env bash
# Unit/integration tests for tests/run-host.sh's batch-selection + ledger +
# aggregator support (rip-cage-7atw.13).
#
# MANUAL-ONLY PROBE -- marker: manual-only-probe(run-host.sh)
#
# This file is run BY HAND and is wired into NO automated path: it is not in
# run-host.sh's own `run_test` list, not in `make test`, not in CI. That
# exclusion is deliberate (ruled 2026-09-05, rip-cage-t0j0), not drift.
#
# Why: run-host.sh must never be invoked by a file that run-host.sh itself
# runs. Two suite runs on one host share the msb daemon, the mutable
# `rip-cage:latest` tag and the `T-tmp.*` scratch-cage namespace, so each
# contaminates the other and probes go red for reasons that are not defects --
# see the "Shared-host concurrency" section of `.claude/verification.md` (the
# `###` heading at .claude/verification.md:56), which also lists this file
# under its manual-only probes row. Registering this file would make that
# contamination structural rather than accidental, and the child run's own
# TOTALS block would land inside the parent's ledger besides.
#
# Run it by hand from the repo root:
#
#     bash tests/test-run-host-driver.sh
#
# Enforced by case (j) of tests/test-rc-decomposition-structure.sh: any
# tests/test-*.sh that names run-host.sh's path outside comments and output
# statements fails that case unless it carries the marker above.
#
# These tests invoke run-host.sh as a real subprocess (never source it — it
# has top-level side effects). They stay fast/host-only by using --list
# (enumeration only, no test execution) and --dry-run (selection + ledger
# plumbing without executing test bodies) wherever the assertion doesn't
# specifically need a real PASS/FAIL row; a small number of cases DO invoke a
# real, fast, host-only test file (test-doctor-version-skew.sh) to prove the
# ledger captures genuine PASS/FAIL/duration data end-to-end.
#
# Coverage:
#   L1  --list enumerates the driver's full ordered test set (no dupes, count
#       matches an independent grep of run_test/run_pytest call lines)
#   L2  --list is stable across repeated invocations (determinism)
#   B1  --batch K/N over --list partitions deterministically: union of all N
#       slices == the unfiltered --list output, slices pairwise disjoint
#   B2  --batch is stable across repeated invocations of the same slice
#   O1  --only <glob> selects exactly the matching basenames from --list
#   D2  --dry-run sweeps no stranded scratch cage.
#   D1  --dry-run + --ledger writes one SKIP(dry-run) row per selected file,
#       no test bodies executed (near-instant)
#   R1  a real --only run against a fast host-only test writes a genuine PASS
#       ledger row with a numeric duration
#   H1  --ledger writes a run-header line stamping commit/image_digest/rc_e2e
#   A1  --ledger-summary unions multiple ledger files against the driver's own
#       enumeration and reports zero PASS/FAIL/SKIP counts with zero never-run
#       files when the batch ledgers are complete
#   A2  RED CONTROL: deleting one file's rows from the ledger union makes
#       --ledger-summary flag that file as NEVER-RUN and exit non-zero
#   H2  --host-only runs the two mixed suites' host checks and starts no
#       sandbox (recording fake msb)
#   N1-N4  an --only / --expect-no-skip pattern matching no known test exits
#       non-zero and is named; an empty --batch slice of a known one exits 0
#   F1  run_test's FAIL branch (same awk-extraction idiom as
#       test-doctor-version-skew.sh/test-ls-mode-source.sh): extracts the
#       REAL run_test/_rh_is_selected/_rh_ledger_row/_is_needs_container
#       function bodies and calls run_test against a genuine throwaway
#       always-exits-1 fixture script -- proves the FAIL row + FAILED_TESTS
#       bookkeeping without needing a real suite test to fail on demand.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_HOST="${SCRIPT_DIR}/run-host.sh"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# --- L1: --list enumerates the full ordered set; count matches an
# independent grep of the top-level run_test/run_pytest call lines in
# run-host.sh (independent source of truth -- not the same code path). ---
list_out="$(bash "$RUN_HOST" --list 2>/tmp/rh_l1_err.txt)"
list_rc=$?
expected_count="$(grep -cE '^[[:space:]]*run_test |^[[:space:]]*run_pytest ' "$RUN_HOST")"
actual_count="$(printf '%s\n' "$list_out" | grep -c .)"
dup_count="$(printf '%s\n' "$list_out" | sort | uniq -d | grep -c . || true)"
if [[ "$list_rc" -eq 0 && "$actual_count" == "$expected_count" && "$dup_count" -eq 0 ]]; then
  pass "L1 --list enumerates the full ordered set ($actual_count entries, matches independent grep count, no dupes)"
else
  fail "L1 --list enumerates the full ordered set" "rc=$list_rc actual=$actual_count expected=$expected_count dupes=$dup_count stderr=$(cat /tmp/rh_l1_err.txt)"
fi

# --- L2: --list is deterministic across repeated invocations ---
list_out2="$(bash "$RUN_HOST" --list 2>/dev/null)"
if [[ "$list_out" == "$list_out2" ]]; then
  pass "L2 --list is stable/deterministic across repeated invocations"
else
  fail "L2 --list is stable/deterministic across repeated invocations" "two invocations produced different output"
fi

# --- B1: --batch K/N partitions the full enumeration completely and
# disjointly. Uses N=5 (does not evenly divide 111) to exercise the
# remainder case. ---
: > "$WORKDIR/union.txt"
disjoint_ok=true
for k in 1 2 3 4 5; do
  slice="$(bash "$RUN_HOST" --batch "${k}/5" --list 2>/dev/null)"
  printf '%s\n' "$slice" >> "$WORKDIR/union.txt"
  printf '%s\n' "$slice" > "$WORKDIR/slice_${k}.txt"
done
sort "$WORKDIR/union.txt" | grep . > "$WORKDIR/union_sorted.txt"
printf '%s\n' "$list_out" | sort > "$WORKDIR/full_sorted.txt"
if diff -q "$WORKDIR/union_sorted.txt" "$WORKDIR/full_sorted.txt" >/dev/null 2>&1; then
  pass "B1 union of --batch 1/5..5/5 == unfiltered --list (completeness)"
else
  fail "B1 union of --batch 1/5..5/5 == unfiltered --list (completeness)" "$(diff "$WORKDIR/union_sorted.txt" "$WORKDIR/full_sorted.txt" | head -5)"
fi
for a in 1 2 3 4 5; do
  for b in 1 2 3 4 5; do
    [[ "$a" -ge "$b" ]] && continue
    overlap="$(comm -12 <(sort "$WORKDIR/slice_${a}.txt") <(sort "$WORKDIR/slice_${b}.txt") | grep -c . || true)"
    if [[ "$overlap" -ne 0 ]]; then
      disjoint_ok=false
    fi
  done
done
if $disjoint_ok; then
  pass "B1b --batch slices are pairwise disjoint"
else
  fail "B1b --batch slices are pairwise disjoint" "found overlapping basenames between slices"
fi

# --- B2: same K/N is stable across repeated invocations ---
slice_1_again="$(bash "$RUN_HOST" --batch 2/5 --list 2>/dev/null)"
if [[ "$slice_1_again" == "$(cat "$WORKDIR/slice_2.txt")" ]]; then
  pass "B2 --batch 2/5 is stable/deterministic across repeated invocations"
else
  fail "B2 --batch 2/5 is stable/deterministic across repeated invocations" "slice changed between invocations"
fi

# --- O1: --only <glob> selects exactly the matching basenames ---
# The glob is DERIVED from --list, never hardcoded (rip-cage-f2y2). A literal
# cluster glob goes vacuous the moment that cluster is retired wholesale: the
# original 'test-ssh-*.sh' fixture stopped matching anything at cfa2a33
# (ADR-029 D3 deleted the ssh cluster), expected and actual then agreed at
# empty, and the -n non-emptiness arm below failed the case on the emptiness.
# Derivation: the first 'test-<token>-' basename prefix that --list itself
# returns with >= 2 matches. Keeps the -n arm -- it is what makes the
# assertion falsifiable; without it the case passes when --only selects
# nothing at all.
only_prefix="$(printf '%s\n' "$list_out" \
  | sed -n 's/^\(test-[^-]*-\).*\.sh$/\1/p' \
  | awk '{ if (!($0 in c)) order[++n]=$0; c[$0]++ }
         END { for (i=1;i<=n;i++) if (c[order[i]] >= 2) { print order[i]; exit } }')"
only_glob="${only_prefix}*.sh"
only_out="$(bash "$RUN_HOST" --only "$only_glob" --list 2>/dev/null)"
expected_only="$(printf '%s\n' "$list_out" | grep -E "^${only_prefix}.*\.sh$" | sort)"
actual_only="$(printf '%s\n' "$only_out" | sort)"
if [[ -n "$only_prefix" && "$actual_only" == "$expected_only" && -n "$actual_only" ]]; then
  pass "O1 --only '$only_glob' (derived from --list) selects exactly the matching basenames"
else
  fail "O1 --only '$only_glob' (derived from --list) selects exactly the matching basenames" "prefix=[$only_prefix] expected=[$expected_only] actual=[$actual_only]"
fi

# --- D1: --dry-run + --ledger writes one SKIP(dry-run) row per selected
# file, near-instant (no test body executed). Uses --batch 1/20 to keep the
# selected subset small. ---
dry_ledger="$WORKDIR/dry.ledger"
dry_selected="$(bash "$RUN_HOST" --batch 1/20 --list 2>/dev/null)"
bash "$RUN_HOST" --batch 1/20 --dry-run --ledger "$dry_ledger" >/dev/null 2>&1
dry_rc=$?
dry_rows="$(grep -vc '^#' "$dry_ledger" 2>/dev/null || echo 0)"
expected_dry_rows="$(printf '%s\n' "$dry_selected" | grep -c .)"
dry_all_skip="$(awk -F'|' '!/^#/ && $2 != "SKIP" {c++} END{print c+0}' "$dry_ledger")"
dry_all_reason="$(awk -F'|' '!/^#/ && $4 != "dry-run" {c++} END{print c+0}' "$dry_ledger")"
if [[ "$dry_rc" -eq 0 && "$dry_rows" == "$expected_dry_rows" && "$dry_all_skip" -eq 0 && "$dry_all_reason" -eq 0 ]]; then
  pass "D1 --dry-run --ledger writes one SKIP(dry-run) row per selected file ($dry_rows rows)"
else
  fail "D1 --dry-run --ledger writes one SKIP(dry-run) row per selected file" "rc=$dry_rc rows=$dry_rows expected=$expected_dry_rows non-skip=$dry_all_skip bad-reason=$dry_all_reason"
fi

# --- D2: --dry-run sweeps no scratch cage (rip-cage-b8kd.6). The registry names
# a cage the fake msb reports as existing, so a sweep would run `rc destroy`
# (msb stop/remove in the call log) and rewrite the registry. ---
mkdir -p "$WORKDIR/d2bin"
printf '#!/usr/bin/env bash\necho "msb $*" >> "%s"\necho "{}"\nexit 0\n' "$WORKDIR/d2.log" > "$WORKDIR/d2bin/msb"
chmod +x "$WORKDIR/d2bin/msb"
: > "$WORKDIR/d2.log"
printf 'rc-t-d2-stranded\n' > "$WORKDIR/d2.registry"
PATH="$WORKDIR/d2bin:$PATH" RC_TEST_CAGE_REGISTRY="$WORKDIR/d2.registry" \
  bash "$RUN_HOST" --only 'test-doctor-version-skew.sh' --dry-run >/dev/null 2>"$WORKDIR/d2.err"
d2_rc=$?
if [[ "$d2_rc" -eq 0 && "$(cat "$WORKDIR/d2.registry")" == "rc-t-d2-stranded" ]] \
  && ! grep -qE 'd2-stranded|^msb (stop|remove|rm|list)' "$WORKDIR/d2.log" "$WORKDIR/d2.err"; then
  pass "D2 --dry-run leaves a stranded scratch cage and its registry line alone"
else
  fail "D2 --dry-run leaves a stranded scratch cage alone" "rc=$d2_rc registry=[$(cat "$WORKDIR/d2.registry")] calls=[$(tr '\n' ';' < "$WORKDIR/d2.log")] err=[$(tail -2 "$WORKDIR/d2.err")]"
fi

# --- H1: --ledger writes a run-header line stamping commit/image_digest/rc_e2e ---
header_line="$(grep '^#RUN' "$dry_ledger" | head -1)"
current_commit="$(git -C "$SCRIPT_DIR" rev-parse HEAD)"
if [[ "$header_line" == *"commit=${current_commit}"* && "$header_line" == *"image_digest="* && "$header_line" == *"rc_e2e="* && "$header_line" == *"timestamp="* ]]; then
  pass "H1 ledger run-header stamps commit/image_digest/rc_e2e/timestamp"
else
  fail "H1 ledger run-header stamps commit/image_digest/rc_e2e/timestamp" "header=[$header_line]"
fi

# --- P2: REGRESSION. With RC_TEST_STAMP_COMMIT/RC_TEST_STAMP_IMAGE_DIGEST
# unset, header stamping must be byte-identical to today's auto-derivation:
# commit == real `git rev-parse HEAD`, image_digest == real `docker image
# inspect`. `env -u` guards against the pin vars leaking in from this
# harness's own environment. ---
independent_commit="$(git -C "$SCRIPT_DIR" rev-parse HEAD)"
independent_digest=""
if command -v docker >/dev/null 2>&1; then
  independent_digest="$(docker image inspect --format '{{.Id}}' rip-cage:latest 2>/dev/null || true)"
fi
[[ -z "$independent_digest" ]] && independent_digest="unavailable"
env -u RC_TEST_STAMP_COMMIT -u RC_TEST_STAMP_IMAGE_DIGEST \
  bash "$RUN_HOST" --only 'test-doctor-version-skew.sh' --dry-run --ledger "$WORKDIR/p2_ledger" >/dev/null 2>&1
p2_header="$(grep '^#RUN' "$WORKDIR/p2_ledger")"
if [[ "$p2_header" == *"commit=${independent_commit}"* && "$p2_header" == *"image_digest=${independent_digest}"* ]]; then
  pass "P2 REGRESSION: pin env vars unset -> header stamping unchanged (auto-derived commit + image_digest)"
else
  fail "P2 REGRESSION: pin env vars unset -> header stamping unchanged (auto-derived commit + image_digest)" "header=[$p2_header] expected_commit=$independent_commit expected_digest=$independent_digest"
fi

# --- P1: RC_TEST_STAMP_COMMIT / RC_TEST_STAMP_IMAGE_DIGEST pin the header
# stamps VERBATIM, bypassing per-invocation auto-derivation entirely. This
# is what lets the .14 multi-hour batched baseline capture stay coherent
# even though a concurrent session commits to main mid-run (moving the
# auto-derived commit) and rip-cage:latest may be rebuilt (moving the
# auto-derived image_digest) between batches. Simulated here via an
# obviously-fake pinned value that can never coincide with the real
# auto-derived commit (independently captured first, for contrast) --
# stronger evidence than mutating real git HEAD, and it does not touch the
# shared repo's history (a concurrent session is actively committing here). ---
real_commit_for_contrast="$(git -C "$SCRIPT_DIR" rev-parse HEAD)"
pinned_commit="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
pinned_digest="sha256:pinnedpinnedpinnedpinnedpinnedpinnedpinnedpinnedpinnedpinnedpin0"
if [[ "$pinned_commit" == "$real_commit_for_contrast" ]]; then
  fail "P1 fixture sanity" "pinned_commit fixture collided with the real HEAD -- pick a different fake sha"
else
  : > "$WORKDIR/p1_l1"
  : > "$WORKDIR/p1_l2"
  RC_TEST_STAMP_COMMIT="$pinned_commit" RC_TEST_STAMP_IMAGE_DIGEST="$pinned_digest" \
    bash "$RUN_HOST" --batch 1/2 --dry-run --ledger "$WORKDIR/p1_l1" >/dev/null 2>&1
  RC_TEST_STAMP_COMMIT="$pinned_commit" RC_TEST_STAMP_IMAGE_DIGEST="$pinned_digest" \
    bash "$RUN_HOST" --batch 2/2 --dry-run --ledger "$WORKDIR/p1_l2" >/dev/null 2>&1
  p1_h1="$(grep '^#RUN' "$WORKDIR/p1_l1")"
  p1_h2="$(grep '^#RUN' "$WORKDIR/p1_l2")"
  p1_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/p1_l1" "$WORKDIR/p1_l2" 2>&1)"
  p1_rc=$?
  if [[ "$p1_h1" == *"commit=${pinned_commit}"* && "$p1_h1" == *"image_digest=${pinned_digest}"* \
     && "$p1_h2" == *"commit=${pinned_commit}"* && "$p1_h2" == *"image_digest=${pinned_digest}"* \
     && "$p1_rc" -eq 0 ]] \
     && ! grep -qi 'incoherent' <<<"$p1_out"; then
    pass "P1 pinned stamps: every header carries the exact pinned values; union coherent despite would-be-differing auto-derivation"
  else
    fail "P1 pinned stamps: every header carries the exact pinned values; union coherent despite would-be-differing auto-derivation" "h1=[$p1_h1] h2=[$p1_h2] rc=$p1_rc out=$p1_out"
  fi
fi

# --- R1: a real (non-dry) run against a fast host-only test writes a
# genuine PASS row with a numeric duration. test-doctor-version-skew.sh is a
# pure _doctor_bd_version_compare unit test (no docker needed), confirmed
# PASS in isolation as part of this same change. ---
real_ledger="$WORKDIR/real.ledger"
bash "$RUN_HOST" --only 'test-doctor-version-skew.sh' --ledger "$real_ledger" >/tmp/rh_r1_out.txt 2>&1
real_rc=$?
real_row="$(grep -v '^#' "$real_ledger" | grep '^test-doctor-version-skew.sh|')"
if [[ "$real_rc" -eq 0 && "$real_row" == test-doctor-version-skew.sh\|PASS\|*  ]]; then
  dur_field="$(printf '%s' "$real_row" | awk -F'|' '{print $3}')"
  if [[ "$dur_field" =~ ^[0-9]+$ ]]; then
    pass "R1 real run writes a genuine PASS row with numeric duration (row=$real_row)"
  else
    fail "R1 real run writes a genuine PASS row with numeric duration" "duration field not numeric: [$dur_field] row=[$real_row]"
  fi
else
  fail "R1 real run writes a genuine PASS row with numeric duration" "rc=$real_rc row=[$real_row] driver_output=$(cat /tmp/rh_r1_out.txt)"
fi

# --- A1: --ledger-summary unions batch ledgers against the driver's own
# full enumeration; zero PASS/FAIL/SKIP counts with zero never-run files
# when the batch union is complete. Built via 4 --dry-run batch slices
# (sanctioned fast route -- no need to execute the whole suite for real to
# prove union-completeness/zero-row detection). ---
# Derived, not hardcoded: the total enumeration count comes from --list
# itself (already independently cross-checked against a grep of run_test/
# run_pytest call lines by L1 above). Asserting against a literal here would
# break every time a test file is added/removed elsewhere in the suite (as
# happened: a concurrent bead wired 2 more files in, 111 -> 113) and would
# train maintainers to just bump the magic number -- exactly how a real
# never-run regression later goes unnoticed. ---
total_enum="$(printf '%s\n' "$list_out" | grep -c .)"

: > "$WORKDIR/a1_l1"
: > "$WORKDIR/a1_l2"
bash "$RUN_HOST" --batch 1/4 --dry-run --ledger "$WORKDIR/a1_l1" >/dev/null 2>&1
bash "$RUN_HOST" --batch 2/4 --dry-run --ledger "$WORKDIR/a1_l1" >/dev/null 2>&1
bash "$RUN_HOST" --batch 3/4 --dry-run --ledger "$WORKDIR/a1_l2" >/dev/null 2>&1
bash "$RUN_HOST" --batch 4/4 --dry-run --ledger "$WORKDIR/a1_l2" >/dev/null 2>&1
summary_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/a1_l1" "$WORKDIR/a1_l2" 2>&1)"
summary_rc=$?
if [[ "$summary_rc" -eq 0 ]] && grep -qE "^TOTALS: PASS=0 FAIL=0 SKIP=${total_enum} ZERO=0 MALFORMED=0 ENUMERATED=${total_enum}\$" <<<"$summary_out"; then
  pass "A1 --ledger-summary over a complete 4-way batch union: ZERO=0, all ${total_enum} accounted for"
else
  fail "A1 --ledger-summary over a complete 4-way batch union: ZERO=0, all ${total_enum} accounted for" "rc=$summary_rc totals_line=$(printf '%s\n' "$summary_out" | grep '^TOTALS')"
fi

# --- A2: RED CONTROL. Delete one file's rows from the ledger union (a
# genuinely batched real ledger, not a synthetic fixture) -- the aggregator
# must flag that file as NEVER-RUN and exit non-zero. This is the
# completeness harness the bead's design calls out explicitly. ---
victim="$(grep -v '^#' "$WORKDIR/a1_l2" | head -1 | awk -F'|' '{print $1}')" # a file actually present in a1_l2's rows
grep -v "^${victim}|" "$WORKDIR/a1_l2" > "$WORKDIR/a1_l2_redacted"
red_summary_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/a1_l1" "$WORKDIR/a1_l2_redacted" 2>&1)"
red_summary_rc=$?
skip_after_removal=$((total_enum - 1))
if [[ "$red_summary_rc" -ne 0 ]] \
   && grep -qF "ZERO-ROW: ${victim}" <<<"$red_summary_out" \
   && grep -qE "^TOTALS: PASS=0 FAIL=0 SKIP=${skip_after_removal} ZERO=1 MALFORMED=0 ENUMERATED=${total_enum}\$" <<<"$red_summary_out"; then
  pass "A2 RED CONTROL: deleting ${victim}'s rows makes --ledger-summary flag it NEVER-RUN and exit non-zero"
else
  fail "A2 RED CONTROL: deleting ${victim}'s rows makes --ledger-summary flag it NEVER-RUN and exit non-zero" "rc=$red_summary_rc victim=$victim output=$red_summary_out"
fi

# --- A3: RED CONTROL. A batched real-world run can land its slices at
# DIFFERENT commits/images/RC_E2E postures (a multi-hour kill-resumable run
# -- exactly rip-cage-7atw.14's baseline capture shape). A union that is
# file-complete (ZERO=0) but stamped from incoherent runs is NOT a valid
# single-revision baseline and must not silently report success. Mutate one
# ledger's real run-header commit to a different (fake) value and confirm
# the aggregator detects and reports the divergence, exiting non-zero even
# though every file has a row. ---
: > "$WORKDIR/a3_l1"
: > "$WORKDIR/a3_l2"
bash "$RUN_HOST" --batch 1/2 --dry-run --ledger "$WORKDIR/a3_l1" >/dev/null 2>&1
bash "$RUN_HOST" --batch 2/2 --dry-run --ledger "$WORKDIR/a3_l2" >/dev/null 2>&1
sed -i.bak 's/^#RUN commit=[^ ]*/#RUN commit=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef/' "$WORKDIR/a3_l2"
a3_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/a3_l1" "$WORKDIR/a3_l2" 2>&1)"
a3_rc=$?
# The incoherence warning must not swallow the rest of the report -- the
# per-file completeness table + TOTALS line still need to print alongside
# it, so an operator sees BOTH "which files ran" and "why this isn't a
# valid single-revision baseline" in one report.
if [[ "$a3_rc" -ne 0 ]] \
   && grep -qi 'incoherent' <<<"$a3_out" \
   && grep -q 'commit' <<<"$a3_out" \
   && grep -q 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef' <<<"$a3_out" \
   && grep -q '^TOTALS: ' <<<"$a3_out"; then
  pass "A3 RED CONTROL: divergent commit stamps across a file-complete union -> flagged incoherent + non-zero exit, table still shown"
else
  fail "A3 RED CONTROL: divergent commit stamps across a file-complete union -> flagged incoherent + non-zero exit, table still shown" "rc=$a3_rc output=$a3_out"
fi

# --- A4: sanity companion to A3 -- SAME commit/image/rc_e2e stamps (the
# normal case, e.g. A1's batches) must NOT be flagged incoherent. Guards
# against A3's fix being overzealous (e.g. flagging on any multi-line
# header rather than on genuine value divergence). ---
a4_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/a1_l1" "$WORKDIR/a1_l2" 2>&1)"
if ! grep -qi 'incoherent' <<<"$a4_out"; then
  pass "A4 coherent (same-commit) union is NOT flagged incoherent"
else
  fail "A4 coherent (same-commit) union is NOT flagged incoherent" "output=$a4_out"
fi

# --- I1: RED CONTROL for the ACTUAL mac-mini kill failure mode (not just
# "file missing"). Append-resume after a mid-write SIGTERM can tear the
# FINAL row of a ledger file: the row's content lands but its trailing
# newline doesn't (no fsync boundary between them), so the NEXT invocation's
# "#RUN ..." header concatenates directly onto the same line. Reproduce
# this exactly: two REAL single-row ledgers, then splice header #2 onto the
# end of row #1's line (no separating newline) -- the shape a torn write
# actually leaves on disk. The aggregator must DETECT this as malformed
# (not silently accept the glued line as a normal SKIP row via a merely
# NF>=4 check, and not silently vanish it either). ---
bash "$RUN_HOST" --only 'test-doctor-version-skew.sh' --dry-run --ledger "$WORKDIR/i1_l1" >/dev/null 2>&1
bash "$RUN_HOST" --only 'test-doctor-version-skew.sh' --dry-run --ledger "$WORKDIR/i1_l2" >/dev/null 2>&1
row1="$(grep -v '^#' "$WORKDIR/i1_l1")"      # command substitution strips the trailing newline
header2="$(grep '^#RUN' "$WORKDIR/i1_l2")"
row2="$(grep -v '^#' "$WORKDIR/i1_l2")"
{
  grep '^#RUN' "$WORKDIR/i1_l1"           # header #1, intact
  printf '%s%s\n' "$row1" "$header2"      # TORN: row1 + header2 glued onto ONE line
  printf '%s\n' "$row2"                   # row2 resumes normally on its own line
} > "$WORKDIR/i1_torn"
i1_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/i1_torn" 2>&1)"
i1_rc=$?
if [[ "$i1_rc" -ne 0 ]] \
   && grep -qi 'malformed' <<<"$i1_out" \
   && grep -q 'test-doctor-version-skew.sh' <<<"$i1_out"; then
  pass "I1 RED CONTROL: a torn (no-newline, header-glued) row is detected as malformed, not silently accepted or vanished"
else
  fail "I1 RED CONTROL: a torn (no-newline, header-glued) row is detected as malformed, not silently accepted or vanished" "rc=$i1_rc output=$i1_out"
fi

# --- G1: basename-collision guard. If the SAME basename appears more than
# once across the unioned ledgers (e.g. two overlapping/misconfigured
# batches both ran it), the aggregator must count it exactly ONCE in
# TOTALS -- using the LATEST row deterministically -- not double-count it
# or silently average/concatenate conflicting statuses. (The complementary
# guard against a duplicate basename in the driver's OWN enumeration is L1's
# no-dupes check on --list output above.) ---
: > "$WORKDIR/coll_ledger"
bash "$RUN_HOST" --only 'test-doctor-version-skew.sh' --dry-run --ledger "$WORKDIR/coll_ledger" >/dev/null 2>&1
printf 'test-doctor-version-skew.sh|FAIL|7||2026-01-01T00:00:00Z\n' >> "$WORKDIR/coll_ledger"
coll_out="$(bash "$RUN_HOST" --ledger-summary "$WORKDIR/coll_ledger" 2>&1)"
if grep -q '^test-doctor-version-skew.sh: FAIL' <<<"$coll_out" \
   && grep -qE '^TOTALS: PASS=0 FAIL=1 ' <<<"$coll_out"; then
  pass "G1 basename collision: same file appearing twice is counted once, latest row wins"
else
  fail "G1 basename collision: same file appearing twice is counted once, latest row wins" "output=$coll_out"
fi

# --- S1/S2/S3: ledger rows of the two rh-*-skip fixtures (rip-cage-b8kd.18.2).
# Each fixture exists to prove run-host.sh ledgers a self-skip as SKIP; nothing
# else reads their rows, so a classifier regression to PASS would fail nothing.
# Ledger row shape: base|STATUS|duration|reason|timestamp.
_ledger_row() { grep -v '^#' "$1" | grep "^$2|" | head -1; }

# S1: colon form ("SKIP: ...") -> SKIP, exit 0
bash "$RUN_HOST" --only 'test-rh-expected-skip-fixture.sh' --ledger "$WORKDIR/s1.ledger" >/dev/null 2>&1
s1_rc=$?
s1_row="$(_ledger_row "$WORKDIR/s1.ledger" test-rh-expected-skip-fixture.sh)"
if [[ "$s1_rc" -eq 0 && "$s1_row" == test-rh-expected-skip-fixture.sh\|SKIP\|* ]]; then
  pass "S1 expected-skip fixture (colon form) ledgers SKIP, exit 0 (row=$s1_row)"
else
  fail "S1 expected-skip fixture (colon form) ledgers SKIP, exit 0" "rc=$s1_rc row=[$s1_row]"
fi

# S2: non-colon form ("SKIP (NEEDS_CONTAINER / RC_E2E): ...") -> SKIP, exit 0
bash "$RUN_HOST" --only 'test-rh-non-colon-skip-fixture.sh' --ledger "$WORKDIR/s2.ledger" >/dev/null 2>&1
s2_rc=$?
s2_row="$(_ledger_row "$WORKDIR/s2.ledger" test-rh-non-colon-skip-fixture.sh)"
if [[ "$s2_rc" -eq 0 && "$s2_row" == test-rh-non-colon-skip-fixture.sh\|SKIP\|* ]]; then
  pass "S2 non-colon skip fixture ledgers SKIP, exit 0 (row=$s2_row)"
else
  fail "S2 non-colon skip fixture ledgers SKIP, exit 0" "rc=$s2_rc row=[$s2_row]"
fi

# S3: the expected-skip fixture under --expect-no-skip -> FAIL with its reason, non-zero exit
bash "$RUN_HOST" --only 'test-rh-expected-skip-fixture.sh' \
  --expect-no-skip 'test-rh-expected-skip-fixture.sh' --ledger "$WORKDIR/s3.ledger" >/dev/null 2>&1
s3_rc=$?
s3_row="$(_ledger_row "$WORKDIR/s3.ledger" test-rh-expected-skip-fixture.sh)"
if [[ "$s3_rc" -ne 0 && "$s3_row" == test-rh-expected-skip-fixture.sh\|FAIL\|*\|expected-no-skip\|* ]]; then
  pass "S3 expected-skip fixture under --expect-no-skip ledgers FAIL (expected-no-skip), non-zero exit (rc=$s3_rc)"
else
  fail "S3 expected-skip fixture under --expect-no-skip ledgers FAIL (expected-no-skip), non-zero exit" "rc=$s3_rc row=[$s3_row]"
fi

# --- H2: under --host-only the two mixed suites are not skipped whole, pass,
# and start no sandbox (ADR-013 D6). The fake msb records its calls and lists a
# cached alpine image, so only RC_HOST_ONLY can stop the boots. ---
mkdir "$WORKDIR/h2-bin"
cat >> "$WORKDIR/h2-bin/msb" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >> "$(dirname "$0")/calls.log"
[[ "${1:-} ${2:-}" == "image list" ]] && echo '[{"reference":"alpine"}]'
exit 0
FAKE
chmod +x "$WORKDIR/h2-bin/msb"
for h2_file in test-multiplexer-composable.sh test-scratch-cage-cleanup.sh; do
  h2_out="$(RC_E2E=1 PATH="$WORKDIR/h2-bin:$PATH" bash "$RUN_HOST" --host-only --only "$h2_file" 2>&1)"
  h2_rc=$?
  h2_boots="$(grep -E '^(create|run|start)( |$)' "$WORKDIR/h2-bin/calls.log" 2>/dev/null)"
  if [[ $h2_rc -eq 0 && -z "$h2_boots" && "$h2_out" == *"SKIP (host-only)"* ]]; then
    pass "H2 --host-only runs $h2_file's host checks and starts no sandbox"
  else
    fail "H2 --host-only runs $h2_file's host checks and starts no sandbox" "rc=$h2_rc boots=[$h2_boots] out=$(tail -5 <<<"$h2_out")"
  fi
done

# --- N1-N4: a pattern that matches no known test fails and is named
# (rip-cage-r69f.37). N1/N2 drive a real (non-dry, non-list) run, so it gets the
# D2 fake msb, its own cage registry and its own suite lock. ---
_nrun() {
  PATH="$WORKDIR/d2bin:$PATH" RC_TEST_CAGE_REGISTRY="$WORKDIR/n.registry" \
    RC_RUN_HOST_LOCK="$WORKDIR/n.lock" bash "$RUN_HOST" --host-only "$@" 2>&1
}
n_known='test-rh-expected-skip-fixture.sh'

n1_out="$(_nrun --only 'zz-n1-no-such-test.sh')"
n1_rc=$?
if [[ "$n1_rc" -ne 0 && "$n1_out" == *"--only"*"'zz-n1-no-such-test.sh'"* && "$n1_out" != *"TOTALS:"* ]]; then
  pass "N1 --only matching no known test exits non-zero and names the pattern (rc=$n1_rc)"
else
  fail "N1 --only matching no known test exits non-zero and names the pattern" "rc=$n1_rc out=$(tail -5 <<<"$n1_out")"
fi

n2_out="$(_nrun --only "$n_known" --expect-no-skip 'zz-n2-no-such-test.sh')"
n2_rc=$?
if [[ "$n2_rc" -ne 0 && "$n2_out" == *"--expect-no-skip"*"'zz-n2-no-such-test.sh'"* && "$n2_out" != *"TOTALS:"* ]]; then
  pass "N2 --expect-no-skip matching no known test exits non-zero and names the pattern (rc=$n2_rc)"
else
  fail "N2 --expect-no-skip matching no known test exits non-zero and names the pattern" "rc=$n2_rc out=$(tail -5 <<<"$n2_out")"
fi

# N3: every unmatched pattern is named, in both lists (the env spelling CI uses),
# and a matched one is not.
n3_out="$(RC_TEST_EXPECT_NO_SKIP="$n_known,zz-n3-env.sh" \
  bash "$RUN_HOST" --only "zz-n3-a.sh,$n_known,zz-n3-b*" --list 2>&1)"
n3_rc=$?
if [[ "$n3_rc" -ne 0 && "$n3_out" == *"'zz-n3-a.sh'"* && "$n3_out" == *"'zz-n3-b*'"* \
   && "$n3_out" == *"'zz-n3-env.sh'"* && "$n3_out" != *"'$n_known'"* ]]; then
  pass "N3 each unmatched pattern is named, matched ones are not (rc=$n3_rc)"
else
  fail "N3 each unmatched pattern is named, matched ones are not" "rc=$n3_rc out=$n3_out"
fi

# N4: a known pattern whose test is outside this --batch slice leaves the slice
# legitimately empty. The first listed test has ordinal 1, so slice 2/2 lacks it.
n4_first="$(head -1 <<<"$list_out")"
n4_out="$(bash "$RUN_HOST" --only "$n4_first" --expect-no-skip "$n4_first" --batch 2/2 --list 2>&1)"
n4_rc=$?
if [[ "$n4_rc" -eq 0 && -z "$n4_out" ]]; then
  pass "N4 an empty --batch slice of a known pattern exits 0"
else
  fail "N4 an empty --batch slice of a known pattern exits 0" "rc=$n4_rc out=$n4_out"
fi

# --- F1: run_test's FAIL branch, exercised via the REAL extracted function
# bodies (same idiom as test-doctor-version-skew.sh) against a genuine
# throwaway always-fails fixture. Proves the FAIL row + FAILED_TESTS
# bookkeeping without relying on some real suite test happening to fail. ---
_extract_fn() {
  awk -v fn="$1" '
    $0 ~ ("^" fn "\\(\\) \\{") { found=1 }
    found { print }
    found && /^}$/ { exit }
  ' "$RUN_HOST"
}
# shellcheck disable=SC1090  # dynamically extracted from run-host.sh, not a static path
eval "$(_extract_fn _is_needs_container)"
# shellcheck disable=SC1090
eval "$(_extract_fn _rh_matches_only)"
# shellcheck disable=SC1090
eval "$(_extract_fn _rh_is_selected)"
# shellcheck disable=SC1090
eval "$(_extract_fn _rh_ledger_row)"
# shellcheck disable=SC1090
eval "$(_extract_fn run_test)"
# run_test runs the body through _rh_run_bounded (extracted under another name,
# wrapped below). Leak reporting and driver cleanup are not under test.
# shellcheck disable=SC1090
eval "$(_extract_fn _rh_run_bounded | sed 's/^_rh_run_bounded()/_f1_run_bounded()/')"
# shellcheck disable=SC1090
eval "$(_extract_fn _rh_kill_group)"
_rh_leak_snapshot() { :; }
_rh_leak_report() { :; }
_rh_image_guard_tripped() { return 1; }
_run_host_cleanup() { :; }
# shellcheck disable=SC2034  # read by the extracted _rh_run_bounded
RH_FILE_TIMEOUT=60

if ! declare -F run_test >/dev/null 2>&1; then
  fail "F1 run_test FAIL branch writes a FAIL row + records FAILED_TESTS" "run_test not found after extraction -- awk pattern drifted from run-host.sh"
else
  # shellcheck disable=SC2034  # read by the dynamically eval'd run_test/_rh_* bodies above, invisible to static analysis
  FAILED_TESTS=()
  # shellcheck disable=SC2034
  NEEDS_CONTAINER=()
  # shellcheck disable=SC2034
  HOST_ONLY_MODE=false
  # shellcheck disable=SC2034
  RH_DRY_RUN=false
  # shellcheck disable=SC2034
  RH_BATCH_N=""
  # shellcheck disable=SC2034
  RH_ONLY_FILTER=""
  # shellcheck disable=SC2034
  RH_LEDGER_PATH="$WORKDIR/fail.ledger"
  _RH_MODE="run"
  _RH_CALL_INDEX=0
  printf '#!/usr/bin/env bash\nexit 1\n' > "$WORKDIR/always-fail.sh"
  chmod +x "$WORKDIR/always-fail.sh"
  # The ledger row carries no exit status, so record the one run_test acts on:
  # a 127 from a helper the extraction missed also writes a FAIL row.
  f1_status=""
  _rh_run_bounded() {
    f1_status=0
    _f1_run_bounded "$@" || f1_status=$?
    return "$f1_status"
  }
  run_test "$WORKDIR/always-fail.sh"
  fail_row="$(grep -v '^#' "$WORKDIR/fail.ledger" | grep '^always-fail.sh|')"
  recorded="${FAILED_TESTS[*]:-}"
  if [[ "$f1_status" == 1 && "$fail_row" == always-fail.sh\|FAIL\|*  && "$recorded" == *"always-fail.sh"* ]]; then
    pass "F1 run_test FAIL branch writes a FAIL row + records FAILED_TESTS on exit 1 (row=$fail_row)"
  else
    fail "F1 run_test FAIL branch writes a FAIL row + records FAILED_TESTS on exit 1" "exit=[$f1_status] row=[$fail_row] FAILED_TESTS=[$recorded]"
  fi
fi

echo ""
echo "=== run-host-driver tests: $((TOTAL - FAILURES))/$TOTAL passed, $FAILURES failed ==="
if [[ $FAILURES -gt 0 ]]; then
  exit 1
fi
exit 0

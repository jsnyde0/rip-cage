#!/usr/bin/env bash
# Unit tests for rc doctor's generic dead-handle detection over single-file
# msb bind mounts (rip-cage-uben; retargeted onto msb, rip-cage-5iti S10).
#
# A dead handle: `msb inspect` keeps listing the mount, but the in-cage
# destination path goes ENOENT. Docker bind mounts did this when a host tool
# replaced the file by rename; msb on Linux does not (rip-cage-9mbw), macOS is
# not measured, so the probe reports the state and claims no cause.
# DIRECTORY mounts recover by themselves and must be skipped
# with no extra `msb exec` probe (no "stat storm").
#
# DESTINATION-FIRST predicate (rip-cage-uben live-negative-control fix,
# 2026-07-06): the in-cage destination is probed BEFORE looking at the host
# source's type/existence. A healthy destination is reported HEALTHY
# unconditionally, regardless of host source state — a working mount is
# never a fault, even when the host source path is never host-visible at
# all (e.g. the ssh-agent-forwarding socket, materialized only inside the
# container's mount namespace on macOS/OrbStack). Only a DEAD destination
# triggers a look at the host source, to give an honest, differentiated
# diagnosis instead of one fixed cause.
#
# Tests two pure helpers extracted from rc via the awk-extraction idiom (same
# as test-doctor-version-skew.sh / test-ls-mode-source.sh), with `msb`
# stubbed via a PATH shim — host-only, no live cage required:
#   _doctor_dead_file_mounts <name>            — raw enumeration
#   _doctor_format_dead_mounts <name> <src_path> — doctor-probe display string
#
# rip-cage-5iti (S10, msb migration test-suite port): _doctor_dead_file_mounts
# / _doctor_format_dead_mounts / _doctor_format_auth_probe were rewritten onto
# msb by rip-cage-rj68 (S6) — they now read `msb inspect NAME --format json`
# (`.config.mounts[]` with `host`/`guest` fields) and `msb exec NAME -- ...`
# (cli/lib/msb_runtime.sh's `_msb_inspect_json`/`_msb_exec`/`_msb_label`), not
# `docker inspect --format '{{json .Mounts}}'` / `docker exec`. This file's
# stub was retargeted accordingly (same idiom as test-config-ro-mount.sh's
# `_write_msb_inspect_stub` / test-credential-mounts.sh's
# `_write_msb_inspect_stub`); each subshell also sources
# cli/lib/msb_runtime.sh directly (not awk-extracted, since it defines the
# `_msb_*` primitives the awk-extracted doctor.sh functions call into) so
# that `msb` is invoked via the PATH-stubbed binary above, never the real one.
#
# Coverage:
#   D1  dead handle: mount listed, host source still a regular file, in-cage
#       destination dead -> FAIL line naming the destination path + repair
#       hint ("rc up --replace") + the raw helper reports exit 0
#       (probe failures never abort `rc doctor` itself — matches existing
#       convention: cmd_doctor only exits non-zero on container-not-found).
#   D2  healthy single-file mount -> no FAIL false positive (OK line).
#   D3  directory-sourced bind mount -> ignored: no msb exec probe issued
#       against its destination (no stat storm), no false positive.
#   D4  destination dead AND host source genuinely deleted (not renamed) ->
#       distinct wording (WARN prefix + "deleted, not renamed" phrasing
#       asserted directly; the dead-handle FAIL requires the host path to
#       still resolve to a regular file).
#   D5  Mounts array with MULTIPLE single-file binds, mixed dead/healthy ->
#       both dead destinations reported (join-logic at cli/doctor.sh:_doctor_format_dead_mounts), the
#       healthy one in the same array is not flagged; same stub also proves
#       the empty-Mounts-array branch ("no single-file bind mounts to check").
#   D6  REGRESSION (live negative-control, ssh-agent socket): host source
#       path does NOT exist at all (not host-visible -- OrbStack magic path),
#       but the in-cage destination IS healthy -> reported HEALTHY only, NOT
#       a WARN/FAIL of any kind. Guards the cry-wolf bug where every healthy
#       macOS cage WARNed forever on the ssh-agent-socket mount.
#   D7  destination dead AND host source exists but is NOT a regular file
#       (a FIFO, standing in for a socket) -> plain WARN wording, distinct
#       from both the dead-handle FAIL and the "deleted, not renamed" WARN
#       (source here is neither a plain file nor missing -- it exists as a
#       non-regular file).
#   D8  dead handle -> DEAD even when the guest answers every `test -s`:
#       the agent-named seed-sibling class is deleted (rip-cage-n7kw.16.1).
#
# Also tests a THIRD pure helper, co-located here because it shares the same
# msb-stub idiom:
#   _doctor_format_auth_probe <name> -- the in-cage auth probe, generic since
#   rip-cage-n7kw.16.1: it checks each env var the cage config binds to a
#   secret placeholder. A1-A5 feed a made-up secret, never an agent's name.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# _doctor_dead_file_mounts / _doctor_format_dead_mounts / _doctor_format_auth_probe
# live in cli/doctor.sh post-decomposition (rip-cage-gto1), not the rc shim --
# every awk-extraction site below uses $RC as the extraction source.
RC="${SCRIPT_DIR}/../cli/doctor.sh"
# The _msb_* primitives (_msb_inspect_json, _msb_exec, _msb_label) these
# functions call into live here (cli/lib/msb_runtime.sh) -- sourced whole
# (function-defs only, no top-level side effects) rather than awk-extracted,
# since the subshell needs the real primitive bodies, and they only shell
# out to `msb`, which is PATH-stubbed per block below.
MSB_LIB="${SCRIPT_DIR}/../cli/lib/msb_runtime.sh"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

DOCTOR_DM_TMP=$(mktemp -d)
trap 'rm -rf "$DOCTOR_DM_TMP"' EXIT

echo "=== test-doctor-dead-mount.sh ==="
echo ""

# ---------------------------------------------------------------------------
# D1: dead handle -- host source still a regular file, in-cage stat fails.
# ---------------------------------------------------------------------------
echo "-- D1: dead handle detected --"

D1_HOST_FILE="${DOCTOR_DM_TMP}/d1-credentials.json"
printf '{"fake":"creds"}' > "$D1_HOST_FILE"
D1_DST="/home/agent/.claude/.credentials.json"

D1_MOUNTS_JSON=$(cat <<JSON
[{"type":"bind","host":"${D1_HOST_FILE}","guest":"${D1_DST}"}]
JSON
)

D1_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d1-stub-XXXXXX")
cat > "${D1_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":${D1_MOUNTS_JSON}}}'; exit 0 ;;
  *"test -e ${D1_DST}"*) exit 1 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D1_STUB_DIR}/msb"

D1_RAW_EXIT=0
D1_RAW=$(PATH="${D1_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_dead_file_mounts 'd1-cage'
") || D1_RAW_EXIT=$?

if [[ "$D1_RAW" == *"DEAD ${D1_DST}"* ]]; then
  pass "D1a raw helper reports DEAD for the severed destination"
else
  fail "D1a raw helper reports DEAD for the severed destination" "got: $D1_RAW"
fi
if [[ "$D1_RAW_EXIT" -eq 0 ]]; then
  pass "D1b raw helper exits 0 even when it finds a dead handle (probe, not abort)"
else
  fail "D1b raw helper exits 0 even when it finds a dead handle" "got exit $D1_RAW_EXIT"
fi

D1_FMT_EXIT=0
D1_FMT=$(PATH="${D1_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd1-cage' '/some/workspace/path'
") || D1_FMT_EXIT=$?

if [[ "$D1_FMT" == FAIL* ]]; then
  pass "D1c formatted probe starts with FAIL"
else
  fail "D1c formatted probe starts with FAIL" "got: $D1_FMT"
fi
if [[ "$D1_FMT" == *"$D1_DST"* ]]; then
  pass "D1d formatted probe names the dead destination path"
else
  fail "D1d formatted probe names the dead destination path" "got: $D1_FMT"
fi
if [[ "$D1_FMT" == *"cause unknown"* && "$D1_FMT" != *"was replaced by atomic rename"* ]]; then
  pass "D1g formatted probe says the cause is unknown instead of blaming an atomic rename (rip-cage-9mbw)"
else
  fail "D1g formatted probe says the cause is unknown" "got: $D1_FMT"
fi
# The hint used to read "rc down <name> && rc up <path>". `rc down` retired with
# the six-verb thinning (rip-cage-ely4.10 / ADR-031 D3) and the stop-then-start
# pair folded into one explicit recreate, so the hint now names `rc up --replace`.
# The property is unchanged: a dead mount handle must be told how to re-bind.
if [[ "$D1_FMT" == *"rc up --replace"* ]]; then
  pass "D1e formatted probe includes the repair hint (rc up --replace)"
else
  fail "D1e formatted probe includes the repair hint (rc up --replace)" "got: $D1_FMT"
fi
if [[ "$D1_FMT_EXIT" -eq 0 ]]; then
  pass "D1f formatter itself exits 0 (matches cmd_doctor's exit-code convention: probe FAIL text, not process abort)"
else
  fail "D1f formatter exits 0" "got exit $D1_FMT_EXIT"
fi
rm -rf "${D1_STUB_DIR}"
rm -f "$D1_HOST_FILE"

# ---------------------------------------------------------------------------
# D2: healthy single-file mount -- host source is a file, in-cage stat OK.
# ---------------------------------------------------------------------------
echo ""
echo "-- D2: healthy single-file mount --"

D2_HOST_FILE="${DOCTOR_DM_TMP}/d2-credentials.json"
printf '{"fake":"creds"}' > "$D2_HOST_FILE"
D2_DST="/home/agent/.claude/.credentials.json"

D2_MOUNTS_JSON=$(cat <<JSON
[{"type":"bind","host":"${D2_HOST_FILE}","guest":"${D2_DST}"}]
JSON
)

D2_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d2-stub-XXXXXX")
cat > "${D2_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":${D2_MOUNTS_JSON}}}'; exit 0 ;;
  *"test -e ${D2_DST}"*) exit 0 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D2_STUB_DIR}/msb"

D2_FMT=$(PATH="${D2_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd2-cage' '/some/workspace/path'
")

if [[ "$D2_FMT" == OK* ]]; then
  pass "D2a healthy mount -> OK, no false-positive FAIL"
else
  fail "D2a healthy mount -> OK" "got: $D2_FMT"
fi
if [[ "$D2_FMT" != *FAIL* ]]; then
  pass "D2b healthy mount output does not contain FAIL anywhere"
else
  fail "D2b healthy mount output does not contain FAIL anywhere" "got: $D2_FMT"
fi
rm -rf "${D2_STUB_DIR}"
rm -f "$D2_HOST_FILE"

# ---------------------------------------------------------------------------
# D3: directory-sourced bind mount is ignored -- no msb exec probe issued
# against it (no stat storm), and it never produces a false positive.
# ---------------------------------------------------------------------------
echo ""
echo "-- D3: directory mount ignored --"

D3_HOST_DIR="${DOCTOR_DM_TMP}/d3-workspace-dir"
mkdir -p "$D3_HOST_DIR"
D3_DST="/workspace"
D3_MARKER="${DOCTOR_DM_TMP}/d3-exec-called-marker"
rm -f "$D3_MARKER"

D3_MOUNTS_JSON=$(cat <<JSON
[{"type":"bind","host":"${D3_HOST_DIR}","guest":"${D3_DST}"}]
JSON
)

D3_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d3-stub-XXXXXX")
cat > "${D3_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":${D3_MOUNTS_JSON}}}'; exit 0 ;;
  *"test -e ${D3_DST}"*) touch '${D3_MARKER}'; exit 0 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D3_STUB_DIR}/msb"

D3_RAW=$(PATH="${D3_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_dead_file_mounts 'd3-cage'
")

if [[ -f "$D3_MARKER" ]]; then
  fail "D3a directory mount does not trigger a msb exec probe" "marker file was created -- msb exec was called against a directory-sourced mount"
else
  pass "D3a directory mount does not trigger a msb exec probe (no stat storm)"
fi
if [[ "$D3_RAW" != *"$D3_DST"* ]]; then
  pass "D3b directory mount produces no finding at all (silently skipped)"
else
  fail "D3b directory mount produces no finding at all" "got: $D3_RAW"
fi
rm -rf "${D3_STUB_DIR}"

# ---------------------------------------------------------------------------
# D4: host source genuinely deleted (not renamed) -- distinct wording, must
# NOT read as the dead-handle FAIL (which requires the host path to still
# resolve to a file; a plain deletion is a different, honest story).
# ---------------------------------------------------------------------------
echo ""
echo "-- D4: host source genuinely deleted --"

D4_HOST_FILE="${DOCTOR_DM_TMP}/d4-does-not-exist.json"
rm -f "$D4_HOST_FILE"   # ensure absent
D4_DST="/home/agent/.claude.json"

D4_MOUNTS_JSON=$(cat <<JSON
[{"type":"bind","host":"${D4_HOST_FILE}","guest":"${D4_DST}"}]
JSON
)

D4_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d4-stub-XXXXXX")
cat > "${D4_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":${D4_MOUNTS_JSON}}}'; exit 0 ;;
  *"test -e ${D4_DST}"*) exit 1 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D4_STUB_DIR}/msb"

D4_FMT=$(PATH="${D4_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd4-cage' '/some/workspace/path'
")

if [[ "$D4_FMT" == WARN* ]]; then
  pass "D4a deleted-source case reports WARN (not FAIL — distinct severity from a dead handle)"
else
  fail "D4a deleted-source case reports WARN" "got: $D4_FMT"
fi
if [[ "$D4_FMT" == *"deleted, not renamed"* ]]; then
  pass "D4a2 deleted-source case names the honest 'deleted, not renamed' story directly (not a hyphen/space string-diff proxy)"
else
  fail "D4a2 deleted-source case names 'deleted, not renamed' directly" "got: $D4_FMT"
fi
if [[ "$D4_FMT" == *"${D4_HOST_FILE}"* || "$D4_FMT" == *"${D4_DST}"* ]]; then
  pass "D4b deleted-source case names the missing path"
else
  fail "D4b deleted-source case names the missing path" "got: $D4_FMT"
fi
rm -rf "${D4_STUB_DIR}"

# ---------------------------------------------------------------------------
# D5: Mounts array with MULTIPLE single-file binds -- two dead, one healthy.
# Covers the join-logic at cli/doctor.sh:_doctor_format_dead_mounts (dead_list joined "path1, path2") and
# the mixed-array path (a healthy sibling in the SAME array must not be
# flagged). Reuses the same stub for the empty-Mounts-array branch too (swaps
# only the mounts-json fixture file content -- no second stub dir needed).
# ---------------------------------------------------------------------------
echo ""
echo "-- D5: multiple single-file binds, mixed dead/healthy --"

D5_HOST_FILE_1="${DOCTOR_DM_TMP}/d5-dead1.json"
D5_HOST_FILE_2="${DOCTOR_DM_TMP}/d5-dead2.json"
D5_HOST_FILE_3="${DOCTOR_DM_TMP}/d5-healthy.json"
printf '{"fake":"creds1"}' > "$D5_HOST_FILE_1"
printf '{"fake":"creds2"}' > "$D5_HOST_FILE_2"
printf '{"fake":"creds3"}' > "$D5_HOST_FILE_3"

D5_DST_1="/home/agent/.claude/.credentials.json"
D5_DST_2="/home/agent/.claude.json"
D5_DST_3="/home/agent/.pi/agent/auth.json"

D5_MOUNTS_FILE="${DOCTOR_DM_TMP}/d5-mounts.json"
cat > "$D5_MOUNTS_FILE" <<JSON
[{"type":"bind","host":"${D5_HOST_FILE_1}","guest":"${D5_DST_1}"},
 {"type":"bind","host":"${D5_HOST_FILE_2}","guest":"${D5_DST_2}"},
 {"type":"bind","host":"${D5_HOST_FILE_3}","guest":"${D5_DST_3}"}]
JSON

D5_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d5-stub-XXXXXX")
cat > "${D5_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) printf '{"config":{"mounts":'; cat "${D5_MOUNTS_FILE}"; printf '}}'; exit 0 ;;
  *"test -e ${D5_DST_1}"*) exit 1 ;;
  *"test -e ${D5_DST_2}"*) exit 1 ;;
  *"test -e ${D5_DST_3}"*) exit 0 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D5_STUB_DIR}/msb"

D5_RAW=$(PATH="${D5_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_dead_file_mounts 'd5-cage'
")

if [[ "$D5_RAW" == *"DEAD ${D5_DST_1}"* && "$D5_RAW" == *"DEAD ${D5_DST_2}"* ]]; then
  pass "D5a raw helper reports DEAD for BOTH severed destinations in a mixed array"
else
  fail "D5a raw helper reports DEAD for both severed destinations" "got: $D5_RAW"
fi
if [[ "$D5_RAW" == *"HEALTHY ${D5_DST_3}"* ]]; then
  pass "D5b raw helper reports HEALTHY for the third (healthy) destination in the same array"
else
  fail "D5b raw helper reports HEALTHY for the healthy destination" "got: $D5_RAW"
fi

D5_FMT=$(PATH="${D5_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd5-cage' '/some/workspace/path'
")

if [[ "$D5_FMT" == FAIL* ]]; then
  pass "D5c formatted probe starts with FAIL when any mount in the array is dead"
else
  fail "D5c formatted probe starts with FAIL" "got: $D5_FMT"
fi
if [[ "$D5_FMT" == *"${D5_DST_1}, ${D5_DST_2}"* ]]; then
  pass "D5d formatted probe joins BOTH dead destinations (\"path1, path2\" join logic)"
else
  fail "D5d formatted probe joins both dead destinations" "got: $D5_FMT"
fi
if [[ "$D5_FMT" != *"${D5_DST_3}"* ]]; then
  pass "D5e formatted probe does NOT flag the healthy destination from the same array"
else
  fail "D5e formatted probe does not flag the healthy destination" "got: $D5_FMT"
fi

# D5f: same stub, empty Mounts array -> "no single-file bind mounts to check".
printf '[]' > "$D5_MOUNTS_FILE"

D5_EMPTY_FMT=$(PATH="${D5_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd5-empty-cage' '/some/workspace/path'
")

if [[ "$D5_EMPTY_FMT" == "OK — no single-file bind mounts to check" ]]; then
  pass "D5f empty Mounts array -> OK, 'no single-file bind mounts to check' branch"
else
  fail "D5f empty Mounts array -> no-mounts-to-check branch" "got: $D5_EMPTY_FMT"
fi

rm -rf "${D5_STUB_DIR}"

# ---------------------------------------------------------------------------
# D6: REGRESSION -- ssh-agent-forwarding socket. Host source path does NOT
# exist at all as a host-visible file (on macOS/OrbStack, the socket is
# materialized only inside the container's mount namespace -- the host stat
# genuinely fails), but the in-cage destination IS healthy. Must be reported
# HEALTHY ONLY -- no WARN, no FAIL, nothing alarming. This is the exact live
# negative-control failure: destination-first must short-circuit to healthy
# BEFORE ever looking at (and WARNing on) the host source's non-existence.
# ---------------------------------------------------------------------------
echo ""
echo "-- D6: ssh-agent-socket regression (missing host source + healthy destination) --"

D6_HOST_SOCK="${DOCTOR_DM_TMP}/does-not-exist/ssh-auth.sock"
# Deliberately do NOT create this path or its parent dir -- the whole point
# is that it is NEVER host-visible (OrbStack materializes it only in-cage).
D6_DST="/run/host-services/ssh-auth.sock"

D6_MOUNTS_JSON=$(cat <<JSON
[{"type":"bind","host":"${D6_HOST_SOCK}","guest":"${D6_DST}"}]
JSON
)

D6_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d6-stub-XXXXXX")
cat > "${D6_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":${D6_MOUNTS_JSON}}}'; exit 0 ;;
  *"test -e ${D6_DST}"*) exit 0 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D6_STUB_DIR}/msb"

D6_RAW=$(PATH="${D6_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_dead_file_mounts 'd6-cage'
")

if [[ "$D6_RAW" == "HEALTHY ${D6_DST}" ]]; then
  pass "D6a raw helper reports ONLY 'HEALTHY <dst>' for a missing-host-source + healthy-destination mount (no other line)"
else
  fail "D6a raw helper reports only HEALTHY for the ssh-agent-socket case" "got: $D6_RAW"
fi

D6_FMT=$(PATH="${D6_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd6-cage' '/some/workspace/path'
")

if [[ "$D6_FMT" == OK* ]]; then
  pass "D6b formatted probe is OK for the ssh-agent-socket case (no cry-wolf WARN on healthy macOS cages)"
else
  fail "D6b formatted probe is OK for the ssh-agent-socket case" "got: $D6_FMT"
fi
if [[ "$D6_FMT" != *WARN* && "$D6_FMT" != *FAIL* ]]; then
  pass "D6c formatted probe contains no WARN or FAIL wording at all"
else
  fail "D6c formatted probe contains no WARN or FAIL wording" "got: $D6_FMT"
fi
rm -rf "${D6_STUB_DIR}"

# ---------------------------------------------------------------------------
# D7: destination dead, host source EXISTS but is NOT a regular file (a FIFO,
# standing in for a socket that IS host-visible, e.g. on native Linux
# Docker). Must get plain wording distinct from both the dead-handle FAIL
# and the "deleted, not renamed" WARN -- the source here is neither a plain
# file nor genuinely missing.
# ---------------------------------------------------------------------------
echo ""
echo "-- D7: dead destination, non-regular-file host source (FIFO) --"

D7_HOST_FIFO="${DOCTOR_DM_TMP}/d7-some.sock"
mkfifo "$D7_HOST_FIFO"
D7_DST="/run/host-services/ssh-auth.sock"

D7_MOUNTS_JSON=$(cat <<JSON
[{"type":"bind","host":"${D7_HOST_FIFO}","guest":"${D7_DST}"}]
JSON
)

D7_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d7-stub-XXXXXX")
cat > "${D7_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":${D7_MOUNTS_JSON}}}'; exit 0 ;;
  *"test -e ${D7_DST}"*) exit 1 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D7_STUB_DIR}/msb"

D7_RAW=$(PATH="${D7_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_dead_file_mounts 'd7-cage'
")

if [[ "$D7_RAW" == *"DEAD_OTHER ${D7_DST}"* ]]; then
  pass "D7a raw helper reports DEAD_OTHER (not plain DEAD) for a dead destination with a non-regular-file source"
else
  fail "D7a raw helper reports DEAD_OTHER for non-regular-file source" "got: $D7_RAW"
fi

D7_FMT=$(PATH="${D7_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  eval \"\$(awk '
    /^_doctor_format_dead_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_format_dead_mounts 'd7-cage' '/some/workspace/path'
")

if [[ "$D7_FMT" == WARN* ]]; then
  pass "D7b formatted probe reports WARN (not FAIL) for a dead destination with a non-regular-file source"
else
  fail "D7b formatted probe reports WARN for non-regular-file source" "got: $D7_FMT"
fi
if [[ "$D7_FMT" != *"dead handle"* ]]; then
  pass "D7c formatted probe does not reuse the regular-file dead-handle wording"
else
  fail "D7c formatted probe does not reuse the dead-handle wording" "got: $D7_FMT"
fi
if [[ "$D7_FMT" != *"deleted, not renamed"* ]]; then
  pass "D7d formatted probe does not reuse the 'deleted, not renamed' (source-missing) wording -- the source is NOT missing, just non-regular"
else
  fail "D7d formatted probe does not reuse the source-missing wording" "got: $D7_FMT"
fi
if [[ "$D7_FMT" == *"${D7_DST}"* ]]; then
  pass "D7e formatted probe names the dead destination path"
else
  fail "D7e formatted probe names the dead destination path" "got: $D7_FMT"
fi
rm -rf "${D7_STUB_DIR}"

# ---------------------------------------------------------------------------
# D8: no seed-sibling softening (rip-cage-n7kw.16.1 (b)). The SEEDED class
# keyed on one agent's naming (<dir>/.claude/<base>.seed) and its only
# producer, a ~/.claude.json file mount, is refused by protected-paths, so it
# is deleted. A dead handle is DEAD even when the guest would answer every
# `test -s` with success.
# ---------------------------------------------------------------------------
echo ""
echo "-- D8: dead handle stays DEAD; no seed lookup --"

D8_HOST_FILE="${DOCTOR_DM_TMP}/d8-config.json"
printf '{"x":1}' > "$D8_HOST_FILE"
D8_DST="/home/agent/.tool.json"
D8_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-dm-d8-stub-XXXXXX")
cat > "${D8_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) echo '{"config":{"mounts":[{"type":"bind","host":"${D8_HOST_FILE}","guest":"${D8_DST}"}]}}'; exit 0 ;;
  *"test -e ${D8_DST}"*) exit 1 ;;
  *"test -s "*) exit 0 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "${D8_STUB_DIR}/msb"

D8_RAW=$(PATH="${D8_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  eval \"\$(awk '
    /^_doctor_dead_file_mounts\(\)/ { found=1 }
    found { print }
    found && /^\}\$/ { exit }
  ' '$RC')\"
  _doctor_dead_file_mounts 'd8-cage'
")
rm -rf "${D8_STUB_DIR}"
if [[ "$D8_RAW" == "DEAD ${D8_DST}" ]]; then
  pass "D8a raw helper reports DEAD with no seed lookup"
else
  fail "D8a raw helper reports DEAD with no seed lookup" "got: $D8_RAW"
fi
if ! grep -n 'SEEDED\|\.seed' "$RC" >/dev/null; then
  pass "D8b cli/doctor.sh carries no seed-sibling class"
else
  fail "D8b cli/doctor.sh carries no seed-sibling class" "$(grep -n 'SEEDED\|\.seed' "$RC" | head -3)"
fi
rm -f "$D8_HOST_FILE"

# ---------------------------------------------------------------------------
# A1-A5: the in-cage auth probe is generic (rip-cage-n7kw.16.1 (a)). It reads
# the cage's config (the rc.cage-conf label), finds each env: line whose value
# carries a declared secret's placeholder ($MSB_<NAME>), and checks that env
# var in the guest. No agent's variable is named in rc: these cases feed a
# made-up secret ZZTOK bound to MY_AGENT_KEY and expect the same behaviour
# the Claude login (CCTOK -> CLAUDE_CODE_OAUTH_TOKEN) gets.
# ---------------------------------------------------------------------------
_a_stub() { # _a_stub DIR CONF PRESENT_VARS...
  local _dir="$1" _conf="$2"; shift 2
  local _present="$*"
  mkdir -p "$_dir"
  cat > "${_dir}/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" inspect "*) printf '{"config":{"labels":{"rc.cage-conf":"%s"}}}\n' "${_conf}"; exit 0 ;;
  *" exec "*)
    _var="\${*: -1}"
    for _p in ${_present}; do [[ "\$_p" == "\$_var" ]] && exit 0; done
    exit 1 ;;
  *) echo "stub: unhandled args: \$*" >&2; exit 1 ;;
esac
STUB
  chmod +x "${_dir}/msb"
}
_a_run() { # _a_run STUBDIR -- run the probe against the stub
  PATH="${1}:$PATH" bash -c "
    source '$MSB_LIB'
    eval \"\$(awk '
      /^_doctor_secret_env_targets\(\)/ || /^_doctor_format_auth_probe\(\)/ { found=1 }
      found { print }
      found && /^\}\$/ { found=0 }
    ' '$RC')\"
    _doctor_format_auth_probe 'a-cage'
  " 2>&1
}

echo ""
echo "-- A1: a non-Claude secret bound to an env var, present in-cage -> OK --"
A_DIR="${DOCTOR_DM_TMP}/a"
mkdir -p "$A_DIR"
cat > "${A_DIR}/one.yaml" <<'YAML'
secrets:
  ZZTOK:
    allow: ["api.example.test"]
env:
  MY_AGENT_KEY: "\x24MSB_ZZTOK"
  PLAIN_KNOB: "1"
YAML
_a_stub "${A_DIR}/s1" "${A_DIR}/one.yaml" MY_AGENT_KEY
A1_FMT=$(_a_run "${A_DIR}/s1")
if [[ "$A1_FMT" == OK* && "$A1_FMT" == *MY_AGENT_KEY* && "$A1_FMT" != *PLAIN_KNOB* ]]; then
  pass "A1 probe reports OK naming the bound env var MY_AGENT_KEY (and not the unbound PLAIN_KNOB)"
else
  fail "A1 probe reports OK for the bound env var" "got: $A1_FMT"
fi

echo ""
echo "-- A2: the bound env var is missing in-cage -> FAIL naming it --"
_a_stub "${A_DIR}/s2" "${A_DIR}/one.yaml"
A2_FMT=$(_a_run "${A_DIR}/s2")
if [[ "$A2_FMT" == FAIL* && "$A2_FMT" == *MY_AGENT_KEY* && "$A2_FMT" == *ZZTOK* ]]; then
  pass "A2 probe FAILs naming MY_AGENT_KEY and its secret ZZTOK"
else
  fail "A2 probe FAILs naming the missing env var" "got: $A2_FMT"
fi

echo ""
echo "-- A3: two bindings, one missing -> FAIL naming only the missing one --"
cat > "${A_DIR}/two.yaml" <<'YAML'
secrets:
  ZZTOK:
    allow: ["api.example.test"]
  YYTOK:
    allow: ["other.example.test"]
env:
  MY_AGENT_KEY: "\x24MSB_ZZTOK"
  OTHER_KEY: "Bearer \x24MSB_YYTOK"
  DECOY_KEY: "\x24MSB_ZZTOKEXTRA"
YAML
_a_stub "${A_DIR}/s3" "${A_DIR}/two.yaml" MY_AGENT_KEY
A3_FMT=$(_a_run "${A_DIR}/s3")
if [[ "$A3_FMT" == FAIL* && "$A3_FMT" == *OTHER_KEY* && "$A3_FMT" != *DECOY_KEY* ]]; then
  pass "A3a probe FAILs naming OTHER_KEY; a lookalike placeholder (\$MSB_ZZTOKEXTRA) binds nothing"
else
  fail "A3a probe FAILs naming only the missing bound env var" "got: $A3_FMT"
fi
_a_stub "${A_DIR}/s3b" "${A_DIR}/two.yaml" MY_AGENT_KEY OTHER_KEY
A3B_FMT=$(_a_run "${A_DIR}/s3b")
if [[ "$A3B_FMT" == OK* && "$A3B_FMT" == *MY_AGENT_KEY* && "$A3B_FMT" == *OTHER_KEY* ]]; then
  pass "A3b both bound env vars present -> OK naming both"
else
  fail "A3b both bound env vars present -> OK" "got: $A3B_FMT"
fi

echo ""
echo "-- A4: config binds no secret to an env var -> n/a, never FAIL --"
cat > "${A_DIR}/none.yaml" <<'YAML'
env:
  PLAIN_KNOB: "1"
YAML
_a_stub "${A_DIR}/s4" "${A_DIR}/none.yaml"
A4_FMT=$(_a_run "${A_DIR}/s4")
if [[ "$A4_FMT" == n/a* ]]; then
  pass "A4 no secret-bound env var -> n/a (an API-key cage never reads FAIL)"
else
  fail "A4 no secret-bound env var -> n/a" "got: $A4_FMT"
fi

echo ""
echo "-- A5: config unresolvable (rc.cage-conf names no file) -> WARN, not OK --"
_a_stub "${A_DIR}/s5" "${A_DIR}/absent.yaml" MY_AGENT_KEY
A5_FMT=$(_a_run "${A_DIR}/s5")
if [[ "$A5_FMT" == WARN* ]]; then
  pass "A5 unreadable config -> WARN (cannot tell which env vars a secret binds)"
else
  fail "A5 unreadable config -> WARN" "got: $A5_FMT"
fi

# ---------------------------------------------------------------------------
# U (rip-cage-r69f.11): a lookup that fails says "could not check". It never
# reads as absence ("no skills mount", "no .beads/", "no ... mounts to check").
# ---------------------------------------------------------------------------
echo ""
echo "-- U: a failed exec or inspect -> could not check, never absence --"
U_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-ddm-u-XXXXXX")
# U_EXEC: ok = guest commands run and find nothing; else every exec fails.
# U_INSPECT: what `msb inspect` prints; "fail" = it exits 1.
cat > "${U_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  " --version ") echo "msb 99.0.0"; exit 0 ;;   # rc's own preflight, before doctor
  *" inspect "*) [[ "$U_INSPECT" == fail ]] && exit 1; printf '%s\n' "$U_INSPECT"; exit 0 ;;
  *" exec "*" true ") [[ "$U_EXEC" == ok ]] && exit 0 ;;
esac
exit 1
STUB
chmod +x "${U_DIR}/msb"
_u_probe() { # FUNCTION EXEC INSPECT
  U_EXEC="$2" U_INSPECT="$3" PATH="${U_DIR}:$PATH" bash -c "
    source '$MSB_LIB'
    $(awk '/^_doctor_[a-z_]*\(\)/ { on=1 } on { print } on && /^\}$/ { on=0 }' "$RC")
    $1 u-cage /some/path
  " 2>/dev/null
}
_u_expect() { # LABEL ROW ABSENCE-WORDS
  if [[ "$2" == *"could not check"* && "$2" != *"$3"* ]]; then pass "U $1 -> could not check"; else fail "U $1 -> could not check" "got: $2"; fi
}
_u_expect "file mounts, inspect fails" "$(_u_probe _doctor_format_dead_mounts ok fail)" "no single-file"
_u_expect "file mounts, inspect prints no JSON" "$(_u_probe _doctor_format_dead_mounts ok 'oops')" "no single-file"
_u_expect "file mounts, inspect has no config" "$(_u_probe _doctor_format_dead_mounts ok '{}')" "no single-file"
# Controls: the lookup works and finds nothing -> the old rows.
_u_same() { if [[ "$2" == "$3"* ]]; then pass "U0 $1 -> unchanged"; else fail "U0 $1 -> unchanged" "got: $2"; fi; }
_u_same "skills, none mounted" "$(_u_probe _doctor_format_skills_mount_probe ok '{}')" "INFO — no skills mount"
_u_same "workspace, neither store" "$(_u_probe _doctor_format_workspace_resolution_probe ok '{}')" "INFO — no .beads/ in workspace"
_u_same "file mounts, none" "$(_u_probe _doctor_format_dead_mounts ok '{"config":{"mounts":[]}}')" "OK — no single-file bind mounts"
# The real `rc doctor` on a running cage no exec reaches (rip-cage-34in.14): one
# check in cmd_doctor covers every row that execs. The config binds a secret,
# the host has a bd and the cage a file mount, so no row is n/a for another reason.
cat > "${U_DIR}/cage.yaml" <<'YAML'
image: rip-cage:latest
env:
  DEMO_KEY: "$MSB_DEMO"
secrets:
  DEMO:
    allow: ["example.com"]
YAML
echo x > "${U_DIR}/one-file"
printf '#!/usr/bin/env bash\necho "bd version 9.9.9"\n' > "${U_DIR}/bd"
chmod +x "${U_DIR}/bd"
U_CAGE=$(jq -nc --arg d "$U_DIR" '{status: "Running", config: {
  labels: {"rc.source.path": $d, "rc.cage-conf": ($d + "/cage.yaml")},
  mounts: [{type: "Bind", host: ($d + "/one-file"), guest: "/home/agent/one-file"}]}}')
_u_doctor() { # EXEC -> U_JSON, U_ST: the real rc doctor's JSON and exit status
  U_JSON=$(U_EXEC="$1" U_INSPECT="$U_CAGE" HOME="$U_DIR" XDG_CONFIG_HOME="${U_DIR}/.config" \
    XDG_STATE_HOME="${U_DIR}/.state" PATH="${U_DIR}:$PATH" \
    "${SCRIPT_DIR}/../rc" --output json doctor u-cage 2>/dev/null </dev/null)
  U_ST=$?
}
_u_doctor fail
for _row in beads_server auth skills_mount workspace_resolution bd_version_skew cwd dead_mounts; do
  _got=$(jq -r --arg r "$_row" '.probes[$r]' <<<"$U_JSON" 2>/dev/null)
  if [[ "$_got" == "FAIL — could not check: no exec into the cage" ]]; then pass "U rc doctor, exec fails: ${_row} -> could not check"
  else fail "U rc doctor, exec fails: ${_row} -> could not check" "got: ${_got:-no row} (exit $U_ST)"; fi
done
if [[ "$U_ST" -eq 1 ]]; then pass "U rc doctor, exec fails: exits 1"; else fail "U rc doctor, exec fails: exits 1" "exit $U_ST"; fi
_u_doctor ok
if [[ "$U_JSON" != *"no exec into the cage"* && "$(jq -r '.probes.auth' <<<"$U_JSON" 2>/dev/null)" == *"not set in-cage: DEMO_KEY"* ]]; then
  pass "U0 rc doctor, exec works: the rows report what they found"
else fail "U0 rc doctor, exec works: the rows report what they found" "$U_JSON"; fi
rm -rf "$U_DIR"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo ""
echo "=== doctor-dead-mount tests: $((TOTAL - FAILURES))/$TOTAL passed, $FAILURES failed ==="
if [[ $FAILURES -gt 0 ]]; then
  exit 1
fi
exit 0

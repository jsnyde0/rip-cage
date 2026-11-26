#!/usr/bin/env bash
# tests/test-cage-claude-projects-host-bound.sh -- unit tests for
# _cage_claude_projects_host_bound (cli/lib/msb_runtime.sh), the pre-reload
# transcript-persistence predicate (rip-cage-aa4t).
#
# `rc up --replace` cold-recreates a cage (stop -> remove -> create). On a
# cage whose config lacks the template's ~/.claude/projects mount (rc appends
# none since rip-cage-mxr8), or one created by a pre-2026-07-08 `rc`, the guest's
# caged-claude conversation transcripts live only on the ephemeral rootfs
# overlay and are DESTROYED by the recreate. This predicate distinguishes
# "host-bound" (persistence survives the recreate) from "not host-bound"
# (recreate would silently lose in-flight conversations) from "couldn't
# check" (msb inspect itself failed -- e.g. cage gone/unresponsive; callers
# must not treat this the same as "not host-bound", or a flaky inspect call
# would spuriously block every reload).
#
# `msb` is stubbed via a PATH shim -- host-only, no live cage required,
# matching tests/test-doctor-dead-mount.sh's idiom.
#
# Coverage:
#   R1  mounts[] contains a host-bind entry for /home/agent/.claude/projects
#       -> return 0 (host-bound)
#   R2  mounts[] present but no such entry (legacy cage, no host bind) ->
#       return 1 (not host-bound)
#   R3  mounts[] is empty -> return 1 (not host-bound)
#   R4  msb inspect itself fails (cage absent/unresponsive) -> return 2
#       (distinct "couldn't check" -- not 1)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MSB_LIB="${SCRIPT_DIR}/../cli/lib/msb_runtime.sh"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

echo "=== test-cage-claude-projects-host-bound.sh ==="
echo ""

# ---------------------------------------------------------------------------
# R1: host-bound -- mounts[] has the cage's own projects/<key> guest path with a
# host source (the narrowed shape, ADR-027 D5, rip-cage-p4ss.7).
# ---------------------------------------------------------------------------
echo "-- R1: host-bound projects mount present --"

R1_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-r1-stub-XXXXXX")
cat > "${R1_STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" inspect "*) echo '{"status":"Running","config":{"mounts":[{"type":"bind","host":"/Users/jonatanpi/.claude/projects/-Users-x-ws","guest":"/home/agent/.claude/projects/-Users-x-ws"},{"type":"bind","host":"/Users/jonatanpi/.claude/sessions/c","guest":"/home/agent/.claude/sessions"}]}}'; exit 0 ;;
  *) echo "stub: unhandled args: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${R1_STUB_DIR}/msb"

R1_RC=0
PATH="${R1_STUB_DIR}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'r1-cage'" || R1_RC=$?
if [[ "$R1_RC" -eq 0 ]]; then
  pass "R1 host-bound mount -> return 0"
else
  fail "R1 host-bound mount -> return 0" "got exit $R1_RC"
fi
rm -rf "${R1_STUB_DIR}"

# ---------------------------------------------------------------------------
# R2: mounts[] present, but no projects entry (legacy cage).
# ---------------------------------------------------------------------------
echo ""
echo "-- R2: mounts present, no projects entry --"

R2_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-r2-stub-XXXXXX")
cat > "${R2_STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" inspect "*) echo '{"status":"Running","config":{"mounts":[{"type":"bind","host":"/some/workspace","guest":"/workspace"}]}}'; exit 0 ;;
  *) echo "stub: unhandled args: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${R2_STUB_DIR}/msb"

R2_RC=0
PATH="${R2_STUB_DIR}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'r2-cage'" || R2_RC=$?
if [[ "$R2_RC" -eq 1 ]]; then
  pass "R2 no projects entry -> return 1 (not host-bound)"
else
  fail "R2 no projects entry -> return 1" "got exit $R2_RC"
fi
rm -rf "${R2_STUB_DIR}"

# ---------------------------------------------------------------------------
# R3: mounts[] empty.
# ---------------------------------------------------------------------------
echo ""
echo "-- R3: mounts empty --"

R3_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-r3-stub-XXXXXX")
cat > "${R3_STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" inspect "*) echo '{"status":"Running","config":{"mounts":[]}}'; exit 0 ;;
  *) echo "stub: unhandled args: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${R3_STUB_DIR}/msb"

R3_RC=0
PATH="${R3_STUB_DIR}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'r3-cage'" || R3_RC=$?
if [[ "$R3_RC" -eq 1 ]]; then
  pass "R3 empty mounts -> return 1 (not host-bound)"
else
  fail "R3 empty mounts -> return 1" "got exit $R3_RC"
fi
rm -rf "${R3_STUB_DIR}"

# ---------------------------------------------------------------------------
# R4: msb inspect itself fails (cage absent/unresponsive) -- distinct "couldn't
# check" return (2), not conflated with "not host-bound" (1).
# ---------------------------------------------------------------------------
echo ""
echo "-- R4: msb inspect fails --"

R4_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-r4-stub-XXXXXX")
cat > "${R4_STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case " $* " in
  *" inspect "*) exit 1 ;;
  *) echo "stub: unhandled args: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "${R4_STUB_DIR}/msb"

R4_RC=0
PATH="${R4_STUB_DIR}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'r4-cage'" || R4_RC=$?
if [[ "$R4_RC" -eq 2 ]]; then
  pass "R4 msb inspect failure -> return 2 (couldn't check, distinct from not-host-bound)"
else
  fail "R4 msb inspect failure -> return 2" "got exit $R4_RC"
fi
rm -rf "${R4_STUB_DIR}"

# ---------------------------------------------------------------------------
# R5: a sessions-only mount is not host-bound for projects (the projects
# mount is what carries transcripts); R6: a legacy whole-dir projects mount
# still counts as host-bound.
# ---------------------------------------------------------------------------
echo ""
echo "-- R5/R6: sessions-only, legacy whole-dir --"
for _case in R5:1:'{"type":"bind","host":"/h/.claude/sessions/c","guest":"/home/agent/.claude/sessions"}' R6:0:'{"type":"bind","host":"/h/.claude/projects","guest":"/home/agent/.claude/projects"}'; do
  _id="${_case%%:*}"; _rest="${_case#*:}"; _want="${_rest%%:*}"; _mount="${_rest#*:}"
  _d=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-${_id}-stub-XXXXXX")
  printf '#!/usr/bin/env bash\ncase " $* " in\n  *" inspect "*) echo '"'"'{"status":"Running","config":{"mounts":[%s]}}'"'"'; exit 0 ;;\n  *) exit 1 ;;\nesac\n' "$_mount" > "${_d}/msb"
  chmod +x "${_d}/msb"
  _got=0
  PATH="${_d}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'x-cage'" || _got=$?
  if [[ "$_got" -eq "$_want" ]]; then pass "$_id -> return $_want"; else fail "$_id -> return $_want" "got exit $_got"; fi
  find "$_d" -delete
done

# ---------------------------------------------------------------------------
# R7/R8 (rip-cage-p4ss.7 QA fold-in): the cage's rc.source.path label fixes the
# key rc computed; a mount of projects/<other key> is NOT host-bound.
# ---------------------------------------------------------------------------
echo ""
echo "-- R7/R8: mounted key vs the computed key --"
_key_stub() { # DIR GUESTKEY
  printf '#!/usr/bin/env bash\ncase " $* " in\n  *" inspect "*) echo '"'"'{"status":"Running","config":{"labels":{"rc.source.path":"/tmp/my proj.d"},"mounts":[{"type":"bind","host":"/h/.claude/projects/%s","guest":"/home/agent/.claude/projects/%s"}]}}'"'"'; exit 0 ;;\n  *) exit 1 ;;\nesac\n' "$2" "$2" > "$1/msb"
  chmod +x "$1/msb"
}
R7_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cpb-r7-stub-XXXXXX")
_key_stub "$R7_DIR" "-tmp-WRONG"
R7_RC=0
PATH="${R7_DIR}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'r7-cage'" || R7_RC=$?
if [[ "$R7_RC" -eq 1 ]]; then pass "R7 mounted key != computed key -> return 1"; else fail "R7 wrong key -> 1" "got exit $R7_RC"; fi
_key_stub "$R7_DIR" "-tmp-my-proj-d"
R8_RC=0
PATH="${R7_DIR}:$PATH" bash -c "source '$MSB_LIB'; _cage_claude_projects_host_bound 'r8-cage'" || R8_RC=$?
if [[ "$R8_RC" -eq 0 ]]; then pass "R8 mounted key == computed key -> return 0"; else fail "R8 matching key -> 0" "got exit $R8_RC"; fi
find "$R7_DIR" -delete

# ---------------------------------------------------------------------------
echo ""
if [[ "$FAILURES" -gt 0 ]]; then
  echo "FAILED: $FAILURES of $TOTAL tests"
  exit 1
fi
echo "All $TOTAL tests passed."

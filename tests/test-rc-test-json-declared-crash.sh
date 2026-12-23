#!/usr/bin/env bash
set -uo pipefail

# tests/test-rc-test-json-declared-crash.sh -- host-tier proof for
# rip-cage-r69f.6: when a declared-user check crashes (exits non-zero with
# output but no FAIL line, as a Python traceback does), `rc test` fails in JSON
# mode as it does in text mode. JSON mode used to report overall "pass", exit 0.
#
#   C1  control: every check passes            -> json pass, exit 0
#   C2  the root check prints a traceback      -> json fail, exit 1, and a
#       failed check in .checks names it
#   C3  the agent check prints a traceback     -> the same
#   C4  the root check crashes, text mode      -> exit 1, with a FAIL line
#
# Drives the real rc against a stub msb on PATH.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-test-decl) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws" "$T/home/.config"

# The declared-user checks arrive as `python3 -I -c <text> root|agent`; every
# other exec is a suite and prints one PASS line.
cat > "$T/bin/msb" <<STUB
#!/usr/bin/env bash
case " \$* " in
  *" context "*) echo '{"kind":"local","source":"default"}'; exit 0 ;;
  *" --version "*) echo "msb 0.8.5"; exit 0 ;;
  *" inspect "*) echo '{"status":"Running","config":{"labels":{"rc.source.path":"$T/ws"}}}'; exit 0 ;;
esac
for _who in root agent; do
  if [[ "\$*" == *python3*" \${_who}" ]]; then
    if [[ "\${CRASH:-}" == "\$_who" ]]; then
      echo "Traceback (most recent call last):"; echo "OSError: boom"; exit 1
    fi
    echo "PASS  [1] declared-live: \${_who} stub"; exit 0
  fi
done
echo "PASS  [1] stub suite"
exit 0
STUB
chmod +x "$T/bin/msb"

_rc_test() { HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" PATH="$T/bin:$PATH" bash "$RC" "$@" test r69f-stub-cage 2>/dev/null </dev/null; }

OUT=$(CRASH='' _rc_test --output json); _rc=$?
if [[ $_rc -eq 0 && "$(jq -r .overall <<<"$OUT" 2>/dev/null)" == pass ]]; then
  pass "C1 all checks pass -> overall pass, exit 0"
else
  fail "C1 exit ${_rc}: $(jq -c '{overall, failed: [.checks[] | select(.status == "fail")]}' <<<"$OUT" 2>/dev/null || echo "$OUT")"
fi
if [[ "$(jq '[.checks[] | select(.name | startswith("declared-live"))] | length' <<<"$OUT" 2>/dev/null)" == 2 ]]; then
  pass "C1 both declared-user checks ran"
else
  fail "C1 the stub never saw the two declared-user checks: ${OUT}"
fi

for _case in C2:root C3:agent; do
  _who="${_case#*:}"
  OUT=$(CRASH="$_who" _rc_test --output json); _rc=$?
  if [[ $_rc -eq 1 && "$(jq -r .overall <<<"$OUT" 2>/dev/null)" == fail ]]; then
    pass "${_case%:*} the ${_who} check crashes -> overall fail, exit 1"
  else
    fail "${_case%:*} the ${_who} check crashed, yet overall=$(jq -r .overall <<<"$OUT" 2>/dev/null) exit=${_rc}"
  fi
  if jq -e --arg w "$_who" '.checks | any(.status == "fail" and (.name | contains($w + " checks exited 1")))' <<<"$OUT" >/dev/null 2>&1; then
    pass "${_case%:*} .checks names the crashed ${_who} check"
  else
    fail "${_case%:*} .checks does not say which check failed: $(jq -c .checks <<<"$OUT" 2>/dev/null)"
  fi
done

OUT=$(CRASH=root _rc_test); _rc=$?
if [[ $_rc -eq 1 ]] && grep -q '^FAIL .*root checks exited 1' <<<"$OUT"; then
  pass "C4 text mode: exit 1 with a FAIL line"
else
  fail "C4 text mode: exit ${_rc}: ${OUT}"
fi

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "FAILED: $FAILURES check(s)"
  exit 1
fi
echo "All checks passed."

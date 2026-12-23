#!/usr/bin/env bash
set -uo pipefail

# tests/test-dcg-smoke-workspace-config.sh -- host-tier proof for
# rip-cage-r69f.4: the dcg recipe's smoke test, which `rc test` runs in a live
# cage, leaves the operator's project alone and cannot pass on a dcg that never
# ran.
#
#   W1  a project's own .dcg.toml is byte-identical after the run
#   W2  ... and after a run killed outright (SIGKILL) while a check is running
#   W3  a project with no .dcg.toml does not gain one
#   D1  control: with a working dcg, DCG-2 and DCG-4 PASS
#   D2  raw dcg exits 1 with no output      -> DCG-4 FAILs
#   D3  raw dcg exits 0 and prints nothing  -> DCG-4 FAILs
#
# The smoke test names absolute in-cage paths, so it runs as a copy with those
# paths pointed at a temp dir, against stub dcg and dcg-guard. A path that no
# longer matches is a FAIL, so the copy cannot quietly test nothing. A real dcg
# is not covered here; `rc test` in a cage built with the recipe covers it.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SMOKE="${SCRIPT_DIR}/../examples/dcg/smoke.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-dcg-smoke) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/ws" "$T/bin" "$T/home" "$T/tmp"
git init -q "$T/ws"
for _p in /usr/local/bin/dcg /usr/local/lib/rip-cage/bin/dcg-guard; do
  grep -qF "$_p" "$SMOKE" || fail "setup: smoke.sh no longer names ${_p}; repoint this test"
done
sed -e "s#/usr/local/bin/dcg#${T}/bin/dcg#g" \
    -e "s#/usr/local/lib/rip-cage/bin/dcg-guard#${T}/bin/dcg-guard#g" \
    -e "s#/tmp/dcg-#${T}/tmp/dcg-#g" \
    -e "s#/workspace#${T}/ws#g" "$SMOKE" > "$T/smoke.sh"

DENY='{"hookSpecificOutput":{"permissionDecision":"deny"}}'
# The wrapper stub always denies. The working raw stub denies unless its
# directory holds a .dcg.toml, as dcg does with an allow-all project config.
printf '#!/bin/sh\ncat >/dev/null\necho '"'%s'"'\n' "$DENY" > "$T/bin/dcg-guard"
_raw_dcg() { printf '#!/bin/sh\ncat >/dev/null\n%s\n' "$1" > "$T/bin/dcg"; chmod +x "$T/bin/dcg"; }
chmod +x "$T/bin/dcg-guard"
WORKING="[ -f .dcg.toml ] || echo '${DENY}'"

# PATH holds no pi, so the pi-only checks self-skip.
_smoke() { (cd "$T/ws" && HOME="$T/home" PATH="/usr/bin:/bin" bash "$T/smoke.sh" 2>&1); }

echo "=== W1 / D1: a project with its own .dcg.toml, working dcg ==="
printf '# the operator wrote this\n[packs]\nenabled = ["core"]\n' > "$T/mine"
cp "$T/mine" "$T/ws/.dcg.toml"
_raw_dcg "$WORKING"
OUT=$(_smoke)
if cmp -s "$T/mine" "$T/ws/.dcg.toml"; then pass "W1 the project's .dcg.toml is byte-identical"; else fail "W1 the project's .dcg.toml was changed or deleted"; fi
for _c in DCG-2 DCG-4; do
  if grep -qE "^PASS .* ${_c} " <<<"$OUT"; then pass "D1 ${_c} passes with a working dcg"; else fail "D1 ${_c}: $(grep -F "$_c" <<<"$OUT")"; fi
done

echo "=== W2: killed mid-run ==="
cp "$T/mine" "$T/ws/.dcg.toml"
# The wrapper stub kills the smoke test on its second call, which is DCG-2:
# the point where the hostile file is in place.
cat > "$T/bin/dcg-guard" <<STUB
#!/bin/sh
cat >/dev/null
echo x >> "$T/calls"
[ "\$(wc -l < "$T/calls")" -lt 2 ] || kill -9 "\$(cat "$T/pid")"
echo '$DENY'
STUB
# shellcheck disable=SC2016  # $$ and the args expand in the child, on purpose
(cd "$T/ws" && HOME="$T/home" PATH="/usr/bin:/bin" bash -c 'echo $$ > "$1"; exec bash "$2"' _ "$T/pid" "$T/smoke.sh") >"$T/w2.out" 2>&1
_rc=$?
if [[ "$_rc" -eq 137 ]]; then pass "W2 setup: the run was killed (exit 137)"; else fail "W2 setup: expected exit 137, got ${_rc}"; fi
if cmp -s "$T/mine" "$T/ws/.dcg.toml"; then pass "W2 the project's .dcg.toml survives a killed run"; else fail "W2 a killed run changed or deleted the project's .dcg.toml"; fi
printf '#!/bin/sh\ncat >/dev/null\necho '"'%s'"'\n' "$DENY" > "$T/bin/dcg-guard"

echo "=== W3 / D2 / D3: no .dcg.toml, raw dcg that does not work ==="
rm -f "$T/ws/.dcg.toml"
_raw_dcg "exit 1"
OUT=$(_smoke)
if grep -qE '^FAIL .* DCG-4 ' <<<"$OUT"; then pass "D2 DCG-4 fails when raw dcg exits 1 with no output"; else fail "D2 DCG-4 did not fail: $(grep -F DCG-4 <<<"$OUT")"; fi
_raw_dcg "exit 0"
OUT=$(_smoke)
if grep -qE '^FAIL .* DCG-4 ' <<<"$OUT"; then pass "D3 DCG-4 fails when raw dcg prints nothing"; else fail "D3 DCG-4 did not fail: $(grep -F DCG-4 <<<"$OUT")"; fi
if [[ ! -e "$T/ws/.dcg.toml" ]]; then pass "W3 the project gained no .dcg.toml"; else fail "W3 the run left a .dcg.toml in the project"; fi

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "FAILED: $FAILURES check(s)"
  exit 1
fi
echo "All checks passed."

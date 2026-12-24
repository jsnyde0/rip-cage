#!/usr/bin/env bash
set -uo pipefail

# tests/test-destroy-arguments-and-errors.sh -- host-tier proof for
# rip-cage-r69f.7 and rip-cage-j5o9: rc destroy removes one named cage, repeats
# msb's own reason when a removal fails, and says exactly which volumes went.
#
#   A1  two names                         -> exit 2, no msb remove of any kind
#   A2  the same, --output json           -> code DESTROY_ONE_NAME
#   E1  `msb remove` fails                -> msb's text, never "not found"; exit
#       1; no volume removed
#   E2  the same, --output json           -> code MSB_ERROR
#   V1  a volume removal fails            -> msb's text, exit 1, and the closing
#       line does not claim that volume
#   V3  the same as V1, --output json     -> code VOLUME_REMOVE_FAILED and an
#       error naming the volume; the lists are still there (rip-cage-r69f.46)
#   S1  the host-tool state directory cannot be removed, --output json -> code
#       HOST_TOOLS_STATE_DIR_KEPT and an error naming it (rip-cage-r69f.49)
#   S2  the same with a volume failing too -> error names both, code is the
#       volume's
#   V2  a volume that never existed       -> a warning only, exit 0
#   K1  the cage has a config-named volume -> not removed, and named as kept
#   K2  the same, --output json           -> volumes_removed / volumes_kept
#   K3  --dry-run, text and json          -> the same volume is named as kept,
#       and nothing is removed (rip-cage-r69f.46)
#   G1  the cage is gone, its volumes are not -> the closing line does not claim
#       to have destroyed the cage
#
# A stub msb on PATH stands in for the real one and logs every call; its two
# "not found" texts were copied from msb 0.8.5. No real cage is touched.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-destroy-args) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ws" "$T/home/.config"
CALLS="$T/calls.log"

# REMOVE_ERR: `msb remove` fails with this text. VOL_ERR: removing the
# rc-history volume fails with this text. rc-mise-cache-* never exists.
cat > "$T/bin/msb" <<STUB
#!/usr/bin/env bash
echo "msb \$*" >> "$CALLS"
case "\${1:-} \${2:-}" in
  "context "*) echo '{"kind":"local","source":"default"}'; exit 0 ;;
  "--version "*) echo "msb 0.8.5"; exit 0 ;;
  "inspect "*)
    [[ -z "\${GONE:-}" ]] || { echo "error: sandbox not found: \$2" >&2; exit 1; }
    echo '{"status":"Stopped","config":{"labels":{"rc.source.path":"$T/ws"},"mounts":[{"type":"Named","name":"desk-clones","guest":"/clones"},{"type":"Named","name":"rc-state-cage-a","guest":"/s"},{"type":"Bind","guest":"/workspace"}]}}'
    exit 0 ;;
  "remove "*)
    [[ -z "\${REMOVE_ERR:-}" ]] || { echo "\$REMOVE_ERR" >&2; exit 1; }
    exit 0 ;;
  "volume remove")
    case "\$3" in
      rc-mise-cache-*) echo "error: volume not found: \$3" >&2; exit 1 ;;
      rc-history-*) [[ -z "\${VOL_ERR:-}" ]] || { echo "\$VOL_ERR" >&2; exit 1; } ;;
    esac
    exit 0 ;;
esac
exit 0
STUB
chmod +x "$T/bin/msb"

# _destroy [rc global flags --] NAMES... -> RCODE, OUT (stdout), ERR, and CALLS
_destroy() {
  local _g=()
  while [[ "$1" != "--" ]]; do _g+=("$1"); shift; done
  shift
  : > "$CALLS"
  HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" RC_STATE_DIR="$T/state" PATH="$T/bin:$PATH" \
    bash "$RC" ${_g[@]+"${_g[@]}"} destroy "$@" >"$T/out" 2>"$T/err" </dev/null
  RCODE=$?
  OUT=$(cat "$T/out"); ERR=$(cat "$T/err")
}
_removals() { grep -E '^msb (remove|volume remove)' "$CALLS"; }

echo "=== A: two names ==="
_destroy -- cage-a cage-b
if [[ $RCODE -eq 2 && -z "$(_removals)" ]]; then pass "A1 two names: exit 2, nothing removed"; else fail "A1 exit ${RCODE}; removals: $(_removals)"; fi
if grep -qF "cage-a" <<<"$ERR" && grep -qF "cage-b" <<<"$ERR"; then pass "A1 the message names both"; else fail "A1 message: ${ERR}"; fi
_destroy --output json -- cage-a cage-b
if [[ $RCODE -ne 0 && "$(jq -r .code <<<"$OUT" 2>/dev/null)" == DESTROY_ONE_NAME && -z "$(_removals)" ]]; then pass "A2 json: DESTROY_ONE_NAME, nothing removed"; else fail "A2 exit ${RCODE}: ${OUT}"; fi

echo "=== E: msb cannot remove the sandbox ==="
export REMOVE_ERR="error: daemon unreachable"
_destroy -- cage-a
if [[ $RCODE -eq 1 ]] && grep -qF "daemon unreachable" <<<"$ERR"; then pass "E1 exit 1 with msb's own text"; else fail "E1 exit ${RCODE}: ${ERR}"; fi
if ! grep -qi "not found" <<<"$OUT$ERR"; then pass "E1 never says 'not found'"; else fail "E1 says not found: ${OUT}${ERR}"; fi
if ! grep -q "volume remove" "$CALLS"; then pass "E1 no volume removed"; else fail "E1 removed volumes of a cage that is still there"; fi
_destroy --output json -- cage-a
if [[ "$(jq -r .code <<<"$OUT" 2>/dev/null)" == MSB_ERROR ]] && grep -qF "daemon unreachable" <<<"$OUT"; then pass "E2 json: MSB_ERROR with msb's text"; else fail "E2 ${OUT}"; fi
unset REMOVE_ERR

echo "=== V: volumes ==="
export VOL_ERR="error: device busy"
_destroy -- cage-a
if [[ $RCODE -eq 1 ]] && grep -qF "device busy" <<<"$ERR"; then pass "V1 a failed volume removal: exit 1 with msb's text"; else fail "V1 exit ${RCODE}: ${ERR}"; fi
if ! grep -qF "rc-history-cage-a" <<<"$OUT" && ! grep -qF "and volumes destroyed" <<<"$OUT"; then pass "V1 stdout does not claim the volume went"; else fail "V1 stdout: ${OUT}"; fi
_destroy --output json -- cage-a
if [[ $RCODE -eq 1 ]] && jq -se 'length == 1 and (.[0] | .code == "VOLUME_REMOVE_FAILED" and (.error | contains("rc-history-cage-a")) and .volumes_failed == ["rc-history-cage-a"] and .volumes_removed == ["rc-state-cage-a"])' <<<"$OUT" >/dev/null 2>&1; then pass "V3 json: VOLUME_REMOVE_FAILED, naming the volume"; else fail "V3 exit ${RCODE}: ${OUT}"; fi
unset VOL_ERR
_destroy -- cage-a
if [[ $RCODE -eq 0 ]] && grep -qF "volume rc-mise-cache-cage-a not found" <<<"$OUT"; then pass "V2 a volume that never existed is a warning, exit 0"; else fail "V2 exit ${RCODE}: ${OUT}${ERR}"; fi

echo "=== S: the host-tool state directory stays behind ==="
# A read-only parent: the directory's contents go, the directory cannot.
SD="$T/state/cage-a"
if [[ "$(id -u)" -eq 0 ]]; then
  echo "SKIP: S1 S2 need a non-root user (root ignores a read-only parent)"
else
  mkdir -p "$SD"; chmod 700 "$SD"; chmod 555 "$T/state"
  _destroy --output json -- cage-a
  if [[ $RCODE -eq 1 && -d "$SD" ]] && jq -se --arg d "$SD" 'length == 1 and (.[0] | .code == "HOST_TOOLS_STATE_DIR_KEPT" and (.error | contains($d)) and .volumes_failed == [] and .volumes_removed == ["rc-state-cage-a", "rc-history-cage-a"])' <<<"$OUT" >/dev/null 2>&1; then pass "S1 json: HOST_TOOLS_STATE_DIR_KEPT, naming the directory"; else fail "S1 exit ${RCODE}: ${OUT} ${ERR}"; fi
  export VOL_ERR="error: device busy"
  _destroy --output json -- cage-a
  if [[ $RCODE -eq 1 && -d "$SD" ]] && jq -se --arg d "$SD" 'length == 1 and (.[0] | .code == "VOLUME_REMOVE_FAILED" and (.error | contains($d) and contains("rc-history-cage-a")))' <<<"$OUT" >/dev/null 2>&1; then pass "S2 json: with a failed volume too, the error names both"; else fail "S2 exit ${RCODE}: ${OUT} ${ERR}"; fi
  unset VOL_ERR
  chmod 755 "$T/state"
  _destroy --output json -- cage-a
  if [[ $RCODE -eq 0 && ! -e "$SD" ]] && jq -e 'has("code") | not' <<<"$OUT" >/dev/null 2>&1; then pass "S3 json: once it can be removed, it goes, with no code"; else fail "S3 exit ${RCODE}: ${OUT} ${ERR}"; fi
  _destroy -- cage-a
fi

echo "=== K: a volume the config names ==="
if ! grep -q "volume remove desk-clones" "$CALLS"; then pass "K1 the config-named volume is not removed"; else fail "K1 removed desk-clones"; fi
if grep -qE "kept.*desk-clones" <<<"$OUT" && grep -qE "removed: rc-state-cage-a rc-history-cage-a\.$" <<<"$OUT"; then pass "K1 the message names what went and what stayed"; else fail "K1 message: ${OUT}"; fi
_destroy --output json -- cage-a
if jq -e '.volumes_removed == ["rc-state-cage-a", "rc-history-cage-a"] and .volumes_kept == ["desk-clones"] and .volumes_failed == [] and (has("code") | not)' <<<"$OUT" >/dev/null 2>&1; then pass "K2 json lists removed, kept and failed volumes"; else fail "K2 ${OUT}"; fi
_destroy --dry-run -- cage-a
if [[ $RCODE -eq 0 && -z "$(_removals)" ]] && grep -qE "^Would keep volumes.*: desk-clones$" <<<"$OUT"; then pass "K3 the dry run names the kept volume and removes nothing"; else fail "K3 exit ${RCODE}: ${OUT}${ERR}"; fi
_destroy --dry-run --output json -- cage-a
if [[ $RCODE -eq 0 && -z "$(_removals)" ]] && jq -e '.volumes_kept == ["desk-clones"] and (.volumes_removed | index("desk-clones")) == null' <<<"$OUT" >/dev/null 2>&1; then pass "K3 json: volumes_kept lists it"; else fail "K3 json exit ${RCODE}: ${OUT}${ERR}"; fi

echo "=== G: only the volumes are left ==="
export GONE=1
_destroy -- cage-a
if [[ $RCODE -eq 0 ]] && grep -qF "cage-a was already gone. Volumes removed: rc-state-cage-a rc-history-cage-a." <<<"$OUT" && ! grep -q "cage-a destroyed" <<<"$OUT"; then pass "G1 says the cage was already gone, and names the volumes"; else fail "G1 exit ${RCODE}: ${OUT}${ERR}"; fi
unset GONE

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "FAILED: $FAILURES check(s)"
  exit 1
fi
echo "All checks passed."

#!/usr/bin/env bash
# tests/test-secret-file-checks.sh -- every secrets: name gets the file checks
# `rc auth` runs for CCTOK (rip-cage-rsh9.13 item 1). _up_prepare_conf_secret_env
# exports a secret's value only from a regular, user-owned, 0600 file in a
# secrets dir no other user can write; otherwise it warns (never printing the
# value) and exports nothing, so msb fails loud naming the unset variable.
#   F1 a 0600 regular file: exported
#   F2 a 0644 file: not exported, warning names the file
#   F3 a symlinked file: not exported, warning says symlink
#   F4 a group-writable secrets dir: not exported, warning names the dir
#   F5 the fake value never appears in rc's output
# Host-only; XDG_CONFIG_HOME is a temp dir, the operator's secrets are never read.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="${RC_UNDER_TEST:-${SCRIPT_DIR}/../rc}"
FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not installed"; exit 0; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
XDG="${T}/xdg"; SD="${XDG}/rip-cage/secrets"
mkdir -p "$SD"; chmod 700 "$SD"
CONF="${T}/cage.yaml"
printf 'secrets:\n  OTHER_KEY:\n    hosts:\n      - example.com\n' > "$CONF"
FAKE="fake-secret-value-$$-0123456789"

# prep -> sets GOT (child-process view of OTHER_KEY) and OUT (rc's stdout+stderr)
prep() {
  OUT=$(XDG_CONFIG_HOME="$XDG" bash -c '
    unset OTHER_KEY
    source "$1"
    _up_prepare_conf_secret_env "$2"
    printf "GOT=%s\n" "$(printenv OTHER_KEY | wc -c | tr -d " ")"
  ' _ "$RC" "$CONF" 2>&1)
  GOT=$(grep -o '^GOT=[0-9]*' <<<"$OUT" | cut -d= -f2)
}
ALL=""

printf '%s' "$FAKE" > "${SD}/OTHER_KEY"; chmod 600 "${SD}/OTHER_KEY"
prep; ALL+="$OUT"
if [[ "${GOT:-0}" -gt 0 ]]; then pass "F1 a 0600 regular file is exported"; else fail "F1" "$OUT"; fi

chmod 644 "${SD}/OTHER_KEY"
prep; ALL+="$OUT"
if [[ "${GOT:-1}" -eq 0 ]] && grep -qF "${SD}/OTHER_KEY" <<<"$OUT" && grep -q '0600' <<<"$OUT"; then
  pass "F2 a 0644 file is not exported, the warning names it"
else fail "F2" "$OUT"; fi

rm -f "${SD}/OTHER_KEY"
printf '%s' "$FAKE" > "${T}/real-secret"; chmod 600 "${T}/real-secret"
ln -s "${T}/real-secret" "${SD}/OTHER_KEY"
prep; ALL+="$OUT"
if [[ "${GOT:-1}" -eq 0 ]] && grep -qi 'symlink' <<<"$OUT"; then
  pass "F3 a symlinked file is not exported, the warning says symlink"
else fail "F3" "$OUT"; fi

rm -f "${SD}/OTHER_KEY"
printf '%s' "$FAKE" > "${SD}/OTHER_KEY"; chmod 600 "${SD}/OTHER_KEY"
chmod 770 "$SD"
prep; ALL+="$OUT"
if [[ "${GOT:-1}" -eq 0 ]] && grep -qF "$SD" <<<"$OUT" && grep -q 'writable' <<<"$OUT"; then
  pass "F4 a group-writable secrets dir: nothing exported, the warning names the dir"
else fail "F4" "$OUT"; fi
chmod 700 "$SD"

if grep -qF "$FAKE" <<<"$ALL"; then fail "F5 the secret value appeared in rc's output"; else pass "F5 the value never appears in rc's output"; fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All ${TOTAL} checks passed"; exit 0; fi
echo "${FAILURES} of ${TOTAL} checks FAILED"; exit 1

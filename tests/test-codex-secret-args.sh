#!/usr/bin/env bash
# tests/test-codex-secret-args.sh -- rip-cage-r69f.22: examples/pi-providers/codex-secret.sh
# writes the real token only when run with no argument. --help prints usage and writes
# nothing; an unknown or extra argument is refused and writes nothing. Every run uses a
# temp HOME and XDG_CONFIG_HOME and a made-up token. Host-only; needs jq.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="${SCRIPT_DIR}/../examples/pi-providers/codex-secret.sh"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT

FAILURES=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1 -- $2"; FAILURES=$((FAILURES + 1)); }

b64url() { base64 | tr -d '\n=' | tr '+/' '-_'; }
_payload='{"https://api.openai.com/auth":{"chatgpt_account_id":"acct-made-up"},"exp":4000000000}'
TOKEN="hdr.$(printf '%s' "$_payload" | b64url).made-up-signature"
jq -n --arg t "$TOKEN" '{"openai-codex": {access: $t}}' > "$T/auth.json" || exit 1

# run <case-dir> [args...]: sets RC and OUT (stdout+stderr). env -i keeps the
# caller's PI_CODING_AGENT_DIR and friends away from the helper.
run() {
  local d="$T/$1"
  shift
  mkdir -p "$d/home" "$d/config"
  OUT="$(env -i PATH="$PATH" HOME="$d/home" XDG_CONFIG_HOME="$d/config" PI_AUTH="$T/auth.json" \
    bash "$HELPER" "$@" 2>&1)"
  RC=$?
}
# Everything a run created under its HOME and config dir.
created() { find "$T/$1/home" "$T/$1/config" -mindepth 1; }

# check <case-dir> <zero|nonzero> [args...]: the exit status, usage text, no new file.
check() {
  local d="$1" want="$2" label
  shift 2
  label="args:$(printf ' [%s]' "$@")"
  run "$d" "$@"
  if { [[ "$want" == zero && $RC -eq 0 ]] || [[ "$want" == nonzero && $RC -ne 0 ]]; } &&
    grep -qi 'usage: codex-secret.sh' <<<"$OUT"; then
    pass "$label exits $want with usage"
  else
    fail "$label exits $want with usage" "rc=$RC"
  fi
  if [[ -z "$(created "$d")" ]]; then
    pass "$label writes nothing"
  else
    fail "$label writes nothing" "$(created "$d" | tr '\n' ' ')"
  fi
}

check help zero --help
check bogus nonzero --bogus
check typo nonzero --print-placeholdr
check empty nonzero ""
check extra nonzero --print-placeholder extra
check help-extra nonzero --help extra

run print --print-placeholder
if [[ $RC -eq 0 && "$OUT" == *.rc-placeholder && "$OUT" != *made-up-signature* && -z "$(created print)" ]]; then
  pass "--print-placeholder prints the placeholder and writes nothing"
else
  fail "--print-placeholder prints the placeholder and writes nothing" "rc=$RC"
fi

run noargs
_conf="$T/noargs/config/rip-cage"
if [[ $RC -eq 0 && "$(cat "$_conf/secrets/CODEX" 2>/dev/null)" == "$TOKEN" &&
  -s "$_conf/pi-codex/auth.json" && -s "$_conf/codex-cli/auth.json" ]]; then
  pass "no argument writes the token and both placeholder files"
else
  fail "no argument writes the token and both placeholder files" "rc=$RC"
fi

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

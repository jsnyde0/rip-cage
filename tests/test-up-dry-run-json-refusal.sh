#!/usr/bin/env bash
set -uo pipefail

# tests/test-up-dry-run-json-refusal.sh -- host-tier proof for rip-cage-34nz:
# a refusal inside mount preparation reaches `rc --output json up` callers as
# one JSON error object. The preparation's stdout is held back, so a refusal
# there used to exit 1 with nothing on stdout.
#
#   J1  json dry run, refused .beads/redirect -> exit 1, stdout is exactly one
#       JSON object {error, code: MOUNT_PREPARATION_REFUSED}, stderr keeps the
#       "Error:" line.
#   J2  json dry run, legitimate redirect     -> exit 0, exactly one plan object
#       with dry_run true and no error key.
#   J3  human dry run, refused redirect       -> exit 1, the Error line, no JSON.
#   J4  json dry run, bad --env-file (unreadable, missing, not a regular file,
#       on a protected path) -> exit 1, stdout is exactly one JSON error object. These refuse in the
#       preflight, before the held-back preparation (rip-cage-x2p1.24).
#
# Every run is behind fake docker + msb PATH shims under a temp HOME.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-dry-json-refusal) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

BIN="${T}/bin"
H="${T}/home"
mkdir -p "$BIN" "$H/.config/rip-cage" "$H/.claude" "$H/code/main/.beads"
printf '#!/usr/bin/env bash\nexit 0\n' > "${BIN}/docker"
cat > "${BIN}/msb" <<'FAKEEOF'
#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
[[ "${1:-}" == "context" ]] && echo '{"kind":"local","source":"default"}'
exit 0
FAKEEOF
chmod +x "${BIN}/docker" "${BIN}/msb"
# metadata.json is planted so only the "resolves to a .beads dir" rule refuses.
printf '{}\n' > "$H/.claude/metadata.json"
printf '{"dolt_mode":"embedded"}\n' > "$H/code/main/.beads/metadata.json"

UP_ARGS=()   # extra `rc up` flags
# _run LABEL REDIRECT RC-GLOBAL-ARGS... -> RCODE, OUT (stdout), ERR (stderr)
_run() {
  local _ws="$H/code/ws-$1" _conf="${T}/conf-$1.yaml" _redirect="$2"
  shift 2
  mkdir -p "$_ws/.beads"
  printf '%s\n' "$_redirect" > "$_ws/.beads/redirect"
  cat > "$_conf" <<CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${_ws}:/workspace"
network:
  policy: none
  allow:
    - "api.anthropic.com:tcp:443"
CONF
  HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
    bash "$RC" "$@" up --dry-run ${UP_ARGS[@]+"${UP_ARGS[@]}"} "$_ws" >"${T}/out" 2>"${T}/err" </dev/null
  RCODE=$?
  OUT=$(cat "${T}/out")
  ERR=$(cat "${T}/err")
}

echo "=== J1: json dry run, refused redirect ==="
_run J1 "../../.claude" --output json
if [[ $RCODE -eq 1 ]]; then pass "J1 exits 1"; else fail "J1 exit ${RCODE}: ${OUT}"; fi
if jq -se 'length == 1 and .[0].code == "MOUNT_PREPARATION_REFUSED"
           and (.[0].error | startswith(".beads/redirect"))' <<<"$OUT" >/dev/null 2>&1; then
  pass "J1 stdout is one JSON error object naming the refusal"
else
  fail "J1 stdout is not one MOUNT_PREPARATION_REFUSED object: '${OUT}'"
fi
if grep -q '^Error: \.beads/redirect' <<<"$ERR"; then
  pass "J1 stderr keeps the Error line"
else
  fail "J1 stderr lost the Error line: ${ERR}"
fi

echo "=== J2: json dry run, legitimate redirect ==="
_run J2 "../main/.beads" --output json
if [[ $RCODE -eq 0 ]]; then pass "J2 exits 0"; else fail "J2 exit ${RCODE}: ${OUT} ${ERR}"; fi
if jq -se 'length == 1 and .[0].dry_run == true and (.[0] | has("error") | not)' <<<"$OUT" >/dev/null 2>&1; then
  pass "J2 stdout is one plan object with no error"
else
  fail "J2 stdout is not one clean plan object: '${OUT}'"
fi

echo "=== J3: human dry run, refused redirect ==="
_run J3 "../../.claude"
if [[ $RCODE -eq 1 ]] && grep -q '^Error: \.beads/redirect' <<<"$ERR" && ! grep -q 'MOUNT_PREPARATION_REFUSED' <<<"$OUT$ERR"; then
  pass "J3 exits 1 with the Error line and no JSON"
else
  fail "J3 exit ${RCODE}; stdout '${OUT}'; stderr '${ERR}'"
fi

# _env_case LABEL ENV-FILE ERROR-PREFIX
_env_case() {
  UP_ARGS=(--env-file "$2")
  _run "$1" "../main/.beads" --output json
  UP_ARGS=()
  if [[ $RCODE -eq 1 ]] && jq -se --arg p "$3: " 'length == 1 and .[0].code == "MOUNT_PREPARATION_REFUSED"
             and (.[0].error | startswith($p))' <<<"$OUT" >/dev/null 2>&1; then
    pass "$1 exits 1 with one JSON error object: $3"
  else
    fail "$1 exit ${RCODE}; stdout '${OUT}'; stderr '${ERR}'"
  fi
}

echo "=== J4: json dry run, bad env file ==="
printf 'A=1\n' > "${T}/unreadable.env"
chmod 000 "${T}/unreadable.env"
if [[ -r "${T}/unreadable.env" ]]; then
  echo "SKIP: J4-unreadable: mode 000 is still readable (running as root)"
else
  _env_case J4-unreadable "${T}/unreadable.env" "cannot read env file"
fi
_env_case J4-missing "${T}/no-such.env" "env file not found"
_env_case J4-directory "${T}/bin" "env file is not a regular file"
mkdir -p "${T}/.aws"
printf 'A=1\n' > "${T}/.aws/x.env"
_env_case J4-denylisted "${T}/.aws/x.env" "env file matched secret-path denylist pattern '.aws'"
if grep -q "^Error: refusing to mount .*/\.aws/x\.env " <<<"$ERR"; then
  pass "J4-denylisted stderr keeps the Error line"
else
  fail "J4-denylisted stderr lost the Error line: ${ERR}"
fi
# The file came from a flag, so the hint names the flag and the list, not a
# config line that does not exist (rip-cage-x2p1.27.7).
if grep -qF -- '--env-file' <<<"$ERR" && grep -qF 'protected-paths' <<<"$ERR" && ! grep -q 'mount line' <<<"$ERR"; then
  pass "J4-denylisted hint names --env-file and the protected-paths list, no mount line"
else
  fail "J4-denylisted hint is wrong: ${ERR}"
fi

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "FAILED: $FAILURES check(s)"
  exit 1
fi
echo "All checks passed."

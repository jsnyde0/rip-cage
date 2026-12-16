#!/usr/bin/env bash
# tests/test-guest-cage-env.sh -- host-tier proof for rip-cage-73qm:
# share/rip-cage/guest-cage-env.sh writes cage-env 0444 with the sandbox's
# CAGE_HOST_ADDR (or the literal fallback), refuses a value outside a hostname
# charset, and rc's init path runs it as guest root before init-rip-cage.sh.
# The in-cage half (the agent's append fails) is test-safety-stack.sh's.
# Section 6 pins the same bead's hook audit: the shipped settings template
# starts its one interpreter (the meta-skill MCP shim) with python3 -I, so an
# inherited PYTHONPATH cannot load planted code into it.
# shellcheck disable=SC2016  # single-quoted literals are deliberate: injected values and grepped source text
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GEN="${SCRIPT_DIR}/../share/rip-cage/guest-cage-env.sh"
UP="${SCRIPT_DIR}/../cli/up.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

[ -f "$GEN" ] || { echo "FAIL: $GEN not found"; exit 1; }
D=$(mktemp -d /tmp/rc-cageenv-XXXXXX) || exit 1
trap 'rm -rf "$D"' EXIT
F="$D/cage-env"

run() { env -u CAGE_HOST_ADDR "$@" RC_GUEST_CAGE_ENV_FILE="$F" bash "$GEN" 2>"$D/err"; }

# 1. the sandbox's value is written, mode 0444
: > "$F"; chmod 0644 "$F"
if run CAGE_HOST_ADDR=host.microsandbox.internal \
   && [ "$(cat "$F")" = 'export CAGE_HOST_ADDR="host.microsandbox.internal"' ]; then
  pass "writes the sandbox's CAGE_HOST_ADDR"
else fail "writes the sandbox's CAGE_HOST_ADDR (got: $(cat "$F" 2>&1))"; fi
m=$(stat -c '%a' "$F"); if [ "$m" = 444 ]; then pass "mode 0444"; else fail "mode is $m, expected 444"; fi

# 2. unset -> the literal fallback init's probe also picks
rm -f "$F"
if run && [ "$(cat "$F")" = 'export CAGE_HOST_ADDR="host.microsandbox.internal"' ]; then
  pass "unset CAGE_HOST_ADDR falls back to host.microsandbox.internal"
else fail "unset fallback (got: $(cat "$F" 2>&1))"; fi

# 3. an IP is accepted
if run CAGE_HOST_ADDR=192.168.1.20 && grep -qx 'export CAGE_HOST_ADDR="192.168.1.20"' "$F"; then
  pass "an IP value is written"
else fail "an IP value is written"; fi

# 4. a value that would inject shell into a sourced file is refused, file kept
rm -f "$F"; printf 'export CAGE_HOST_ADDR="keep"\n' > "$F"
for bad in 'x"; touch /tmp/pwn; "' 'a b' '$(id)' $'h\nexport NODE_OPTIONS=x'; do
  if run CAGE_HOST_ADDR="$bad"; then fail "refuses injected value: $(printf %q "$bad")"
  elif grep -qx 'export CAGE_HOST_ADDR="keep"' "$F" && grep -q 'not a hostname or IP' "$D/err"; then
    pass "refuses injected value $(printf %q "$bad"), file untouched"
  else fail "refusal left the file changed or named no error: $(cat "$D/err")"; fi
done
if compgen -G "$D/.cage-env.*" >/dev/null; then fail "temp file left behind"; else pass "no temp file left behind"; fi

# 5. rc wires it: _up_init_container runs it as guest root, after the covers,
#    before init-rip-cage.sh, and a failure stops init (fail closed)
body=$(sed -n '/^_up_init_container() {/,/^}/p' "$UP")
cov=$(printf '%s\n' "$body" | grep -n '_up_apply_guest_file_covers' | head -1 | cut -d: -f1)
env_l=$(printf '%s\n' "$body" | grep -n 'guest-cage-env.sh' | head -1 | cut -d: -f1)
ini=$(printf '%s\n' "$body" | grep -n 'init-rip-cage.sh' | head -1 | cut -d: -f1)
if [ -n "$env_l" ] && [ -n "$cov" ] && [ -n "$ini" ] && [ "$cov" -lt "$env_l" ] && [ "$env_l" -lt "$ini" ]; then
  pass "_up_init_container runs guest-cage-env.sh after the covers, before init"
else fail "_up_init_container order (covers=$cov cage-env=$env_l init=$ini)"; fi
if printf '%s\n' "$body" | grep -qF -- '_msb_exec_root "$_name" --keep-env -- /bin/bash -c "$_cage_env_text" rc-cage-env'; then
  pass "runs as guest root, PATH-proof, keeping msb's environment for CAGE_HOST_ADDR"
else fail "not run via _msb_exec_root --keep-env with an absolute /bin/bash"; fi

# 5b. rip-cage-byfh: every guest-root exec in rc is PATH-proof. msb puts the
#     agent-writable /.msb/scripts first on PATH, so a bare name run as root
#     could be an agent plant. Only _msb_exec_root may pass `-u root`.
RT="${SCRIPT_DIR}/../cli/lib/msb_runtime.sh"
_raw=$(grep -rnE -- '(_msb_exec|msb exec)[^#]*-u "?root' "${SCRIPT_DIR}/../cli" "${SCRIPT_DIR}/../rc" | grep -v '^[^:]*:[0-9]*: *#' | grep -vF "${RT}:" || true)
if [ -z "$_raw" ]; then pass "no root exec in cli/ or rc bypasses _msb_exec_root"
else fail "root exec outside _msb_exec_root: $_raw"; fi
_shape=$( # shellcheck source=/dev/null
  source "$RT"
  # shellcheck disable=SC2329
  _msb_exec() { printf '%s\n' "$*"; }
  _msb_exec_root cage -- /bin/true a b
  _msb_exec_root cage --keep-env -- /bin/bash -c x
  _msb_exec_root cage -- bash -c x 2>/dev/null || echo "REFUSED $?")
P='PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'
if printf '%s\n' "$_shape" | grep -qxF "cage -u root -w / -- /usr/bin/env -i $P /bin/true a b"; then
  pass "_msb_exec_root: cwd /, env -i, fixed PATH, absolute program"
else fail "_msb_exec_root default shape: $_shape"; fi
if printf '%s\n' "$_shape" | grep -qxF "cage -u root -w / -- /usr/bin/env $P /bin/bash -c x"; then
  pass "_msb_exec_root --keep-env overrides only PATH"
else fail "_msb_exec_root --keep-env shape: $_shape"; fi
if printf '%s\n' "$_shape" | grep -qx "REFUSED 2"; then pass "_msb_exec_root refuses a bare program name"
else fail "_msb_exec_root ran a bare name: $_shape"; fi
if printf '%s\n' "$body" | grep -A2 'rc-cage-env' | grep -qF '_UP_INIT_OK=false; return 0'; then
  pass "a failed write stops init (fail closed)"
else fail "a failed write does not stop init"; fi

# 5c. rip-cage-yv8y: rc runs every baked script through /bin/bash, never by
#     path. The baked scripts start with `#!/usr/bin/env bash`, and msb puts the
#     agent-writable /.msb/scripts first on PATH, so on a running cage an exec
#     by path would run an agent-planted bash (it could forge rc test's floor
#     verdict). Sweep: an msb exec whose program is a baked .sh path is a fail.
_yv=$(grep -rnE -- '(_msb_exec|msb exec)[^#]*-- "?/usr/local/(lib/rip-cage|bin)/[^ ]*' "${SCRIPT_DIR}/../cli" "${SCRIPT_DIR}/../rc" \
  | grep -v '^[^:]*:[0-9]*: *#' | grep -vE -- '-- "?/usr/local/(lib/rip-cage|bin)/[^ "]*"? (/|-)' \
  | grep -E -- '-- "?/usr/local/(lib/rip-cage|bin)/[^ "]*\.sh' || true)
if [[ -z "$_yv" ]]; then pass "no rc exec runs a baked .sh script by path (all go through /bin/bash)"
else fail "rc execs a baked script by path (runs a planted bash via #!/usr/bin/env): $_yv"; fi
for _site in 'floor-probe.sh' 'init-rip-cage.sh'; do
  if grep -qE -- "-- /bin/bash /usr/local/(lib/rip-cage|bin)/${_site}" "${SCRIPT_DIR}/../cli/up.sh"; then pass "rc up runs ${_site} through /bin/bash"
  else fail "rc up does not run ${_site} through /bin/bash"; fi
done
# rip-cage-sk79.16 (QA F3): a bare program name in an rc msb exec resolves
# through the agent-writable /.msb/scripts too, so a planted `test` could fake
# rc test's probe-present line. Every msb exec in cli/test.sh names its
# program by absolute path.
_bare=$(grep -nE -- '(_msb_exec|msb exec)[^#]* -- [^/"$ ]' "${SCRIPT_DIR}/../cli/test.sh" \
  | grep -v '^[0-9]*: *#' || true)
if [[ -z "$_bare" ]]; then pass "every msb exec in cli/test.sh names its program by absolute path"
else fail "cli/test.sh runs a bare program name through msb exec (a planted /.msb/scripts copy wins): $_bare"; fi
if grep -qF -- '-- /bin/bash "/usr/local/lib/rip-cage/${_suite}"' "${SCRIPT_DIR}/../cli/test.sh"; then pass "rc test runs each baked suite through /bin/bash"
else fail "rc test does not run baked suites through /bin/bash"; fi

# 6. hook audit: the shipped template's python interpreter runs isolated (-I:
#    no PYTHON* env, no user site, no script-dir imports)
SETTINGS="${SCRIPT_DIR}/../cage/agent/settings.json"
if jq -e '.mcpServers["meta-skill"] | .command == "python3" and .args[0] == "-I"' "$SETTINGS" >/dev/null 2>&1; then
  pass "meta-skill MCP shim starts as python3 -I"
else fail "meta-skill MCP shim does not start as python3 -I: $(jq -c '.mcpServers["meta-skill"]' "$SETTINGS")"; fi

echo "=== guest-cage-env: ${FAILURES} failure(s) ==="
[ "$FAILURES" -eq 0 ]

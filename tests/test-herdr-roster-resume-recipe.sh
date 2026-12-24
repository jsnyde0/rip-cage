#!/usr/bin/env bash
# tests/test-herdr-roster-resume-recipe.sh -- host-only composition tests for
# the herdr recipe's roster-resume pieces (rip-cage-46s5, ADR-029 D8).
#
# Reads the recipe as it ships today: examples/herdr/Dockerfile.snippet,
# boot-fragment.json, scripted-attach.py and README.md. Covers the herdr pin
# (read from the snippet, never hardcoded here), the durable state mount,
# socket relocation, the scripted-attach helper, the herdr-pi twin of the
# multiplexer entry, pi's extension dir in the start hook, and the
# CLAUDE_CODE_CHILD_SESSION scrub in the claude session wrapper, and the
# start hook's update-check config. No docker/msb needed. The live leg (a herdr boot on the pinned release) is
# tests/test-msb-lifecycle-cockpit-reregistration.sh.
#
# History (rip-cage-8jg5.1, 2026-09-29): T3-T8 used to read
# examples/herdr/manifest-fragment.yaml, deleted with the manifest (ADR-031
# D4); they now read the snippet and boot fragment. T2 (the two claude
# wrapper copies stay byte-identical) is retired: the cage/substrate copy is
# deleted (rip-cage-b8kd.4.2), so examples/claude holds the one wrapper.
#
# Positive-sentinel discipline: every failure increments FAILURES; script
# exits non-zero if FAILURES > 0.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
WRAPPER_EXAMPLES="${REPO_ROOT}/examples/claude/claude-session-wrapper.sh"
HERDR_SNIPPET="${REPO_ROOT}/examples/herdr/Dockerfile.snippet"
HERDR_BOOT="${REPO_ROOT}/examples/herdr/boot-fragment.json"
HERDR_README="${REPO_ROOT}/examples/herdr/README.md"
HERDR_ATTACH_SCRIPT="${REPO_ROOT}/examples/herdr/scripted-attach.py"
BAKED_ATTACH_PATH="/usr/local/bin/herdr-scripted-attach.py"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

TMPROOT=$(mktemp -d)
cleanup() { rm -rf "$TMPROOT"; }
trap cleanup EXIT

echo "=== test-herdr-roster-resume-recipe.sh (rip-cage-46s5) ==="
echo ""

# =============================================================================
# T1 -- CLAUDE_CODE_CHILD_SESSION scrub in claude-session-wrapper.sh
#
# S4 trap (docs/2026-07-27-msb-spike-roster-resume.md): an inherited
# CLAUDE_CODE_CHILD_SESSION marker silently disables transcript saving in
# interactive panes. The wrapper is the single PATH-shadowing chokepoint for
# every claude invocation (herdr resume, -p one-shots, direct calls) -- scrub
# it there so no spawn path needs its own special case.
#
# Both copies (examples/claude and cage/substrate) are checked.
# Method: copy the UNMODIFIED wrapper to a tmp file, patch ONLY
# REAL_CLAUDE to point at a stub that dumps its env to a file (same technique
# as tests/test-claude-json-seed-synthesis.sh V4/V5), run it with
# CLAUDE_CODE_CHILD_SESSION pre-set in the invoking env, and assert the stub
# never saw it.
# =============================================================================
echo "--- T1: CLAUDE_CODE_CHILD_SESSION scrub ---"

test_t1_scrub() {
  local label="$1" wrapper="$2"
  local work stub_out
  work="${TMPROOT}/t1-${label}"
  mkdir -p "$work"
  stub_out="${work}/env-seen.txt"

  # Stub REAL_CLAUDE: dumps its environment, never calls the network.
  cat > "${work}/stub-claude" <<STUB
#!/usr/bin/env bash
env > "${stub_out}"
STUB
  chmod +x "${work}/stub-claude"

  # Copy the canonical wrapper, patch only REAL_CLAUDE (source untouched).
  cp "$wrapper" "${work}/wrapper-under-test.sh"
  sed -i.bak "s#^REAL_CLAUDE=.*#REAL_CLAUDE=${work}/stub-claude#" "${work}/wrapper-under-test.sh"
  chmod +x "${work}/wrapper-under-test.sh"

  local fake_home
  fake_home="${work}/home"
  mkdir -p "$fake_home"

  CLAUDE_CODE_CHILD_SESSION=1 HOME="$fake_home" CLAUDE_CONFIG_DIR="${fake_home}/.claude-sessions/t1" \
    "${work}/wrapper-under-test.sh" --version >"${work}/run.out" 2>&1
  local rc=$?

  if [[ "$rc" -ne 0 ]]; then
    fail "T1 (${label}): patched wrapper invocation failed (exit $rc)" "$(cat "${work}/run.out")"
    return
  fi
  if [[ ! -f "$stub_out" ]]; then
    fail "T1 (${label}): stub-claude never ran (no env dump produced)" "$(cat "${work}/run.out")"
    return
  fi
  if grep -q '^CLAUDE_CODE_CHILD_SESSION=' "$stub_out"; then
    fail "T1 (${label}): CLAUDE_CODE_CHILD_SESSION reached the exec'd claude binary -- wrapper must scrub it" "$(cat "$stub_out")"
  else
    pass "T1 (${label}): CLAUDE_CODE_CHILD_SESSION is scrubbed before exec (absent from the exec'd env)"
  fi
}
test_t1_scrub examples "$WRAPPER_EXAMPLES"

# The herdr multiplexer's hooks, read from the boot fragment.
hook() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["multiplexers"][0][sys.argv[2]])' "$HERDR_BOOT" "$1" 2>/dev/null; }

# =============================================================================
# T3 -- durable state mount: the README tells the operator to mount a per-cage
# host directory at /home/agent/.config/herdr, read-write (herdr writes
# session.json continuously). The mount lives in the cage config, not the
# image, so the README line is the recipe's whole contract for it.
# =============================================================================
echo ""
echo "--- T3: durable state mount documented ---"

test_t3_durable_mount() {
  local line
  line=$(grep -E '^[[:space:]]*- "[^"]*:/home/agent/\.config/herdr"' "$HERDR_README" | head -1)
  if [[ -n "$line" ]]; then
    pass "T3a: README's mounts: line puts a host dir at /home/agent/.config/herdr"
  else
    fail "T3a: README has no mounts: line ending in :/home/agent/.config/herdr"
    return
  fi
  if grep -q ':ro"' <<<"$line"; then
    fail "T3b: the durable state mount is :ro -- herdr writes session.json continuously"
  else
    pass "T3b: the durable state mount is read-write (no :ro suffix)"
  fi
}
test_t3_durable_mount

# =============================================================================
# T4 -- the boot fragment parses and declares the herdr multiplexer with the
# two required hooks.
# =============================================================================
echo ""
echo "--- T4: boot fragment declares the herdr multiplexer ---"

test_t4_boot_fragment() {
  local name
  name=$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1]))["multiplexers"][0]; assert m["start"] and m["attach"]; print(m["name"])' "$HERDR_BOOT" 2>&1)
  if [[ "$name" == "herdr" ]]; then
    pass "T4: boot-fragment.json parses; multiplexers[0] is herdr with start + attach"
  else
    fail "T4: boot-fragment.json does not declare herdr with start + attach" "$name"
  fi
}
test_t4_boot_fragment

# =============================================================================
# T5 -- the pin, derived from the snippet rather than hardcoded here, so a
# bump edits only the snippet (rip-cage-8jg5.1 round 3). The download URL and
# the "Pinned release" comment name the same version, which is at least the
# 0.8.2 floor dotpi's seat needs; each architecture carries a 64-hex sha256,
# the two are distinct, and sha256sum -c runs before install. No stale 0.7.x
# reference left in the snippet.
# =============================================================================
echo ""
echo "--- T5: herdr pin read from the snippet, with two sha256 digests checked before install ---"

test_t5_pin() {
  local url_ver comment_ver
  url_ver=$(sed -n 's#.*releases/download/v\([0-9][0-9.]*\)/herdr-linux.*#\1#p' "$HERDR_SNIPPET" | head -1)
  comment_ver=$(sed -n 's#^\# Pinned release: .* v\([0-9][0-9.]*[0-9]\).*#\1#p' "$HERDR_SNIPPET" | head -1)
  if [[ -n "$url_ver" && "$url_ver" == "$comment_ver" ]]; then
    pass "T5a: download URL and 'Pinned release' comment both name v${url_ver}"
  else
    fail "T5a: pinned version unreadable or inconsistent" "url='${url_ver}' comment='${comment_ver}'"
  fi
  if [[ -n "$url_ver" ]] && [[ "$(printf '0.8.2\n%s\n' "$url_ver" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" == "0.8.2" ]]; then
    pass "T5b: v${url_ver} meets the 0.8.2 floor"
  else
    fail "T5b: pinned version '${url_ver}' is below the 0.8.2 floor dotpi's seat needs"
  fi
  local digests
  digests=$(grep -oE 'EXPECTED_SHA=[^;[:space:]]*' "$HERDR_SNIPPET" | cut -d= -f2)
  if [[ "$(echo "$digests" | grep -cE '^[0-9a-f]{64}$')" -eq 2 && "$(echo "$digests" | sort -u | wc -l | tr -d ' ')" -eq 2 ]]; then
    pass "T5c: two EXPECTED_SHA digests, each 64 hex, distinct"
  else
    fail "T5c: expected two distinct 64-hex EXPECTED_SHA digests" "$(echo "$digests" | tr '\n' ' ')"
  fi
  local check_pos install_pos
  check_pos=$(grep -n "sha256sum -c" "$HERDR_SNIPPET" | head -1 | cut -d: -f1)
  install_pos=$(grep -n "install -m 755 /tmp/herdr" "$HERDR_SNIPPET" | head -1 | cut -d: -f1)
  if [[ -n "$check_pos" && -n "$install_pos" && "$check_pos" -lt "$install_pos" ]]; then
    pass "T5d: sha256sum -c runs before the binary is installed"
  else
    fail "T5d: sha256sum -c missing or not ordered before 'install -m 755 /tmp/herdr'"
  fi
  if grep -qE 'v0\.7\.[0-9]' "$HERDR_SNIPPET"; then
    fail "T5e: snippet still references a v0.7.x release"
  else
    pass "T5e: snippet carries no stale v0.7.x reference"
  fi
}
test_t5_pin

# =============================================================================
# T6 -- HERDR_SOCKET_PATH relocation (rip-cage-46s5 decision 2 / S4 spike).
# The live sockets must NOT land on the durable host mount
# (/home/agent/.config/herdr). The start hook exports HERDR_SOCKET_PATH to a
# guest-local path BEFORE starting the herdr server.
# =============================================================================
echo ""
echo "--- T6: HERDR_SOCKET_PATH relocation in the start hook ---"

test_t6_socket_relocation() {
  local start_hook
  start_hook=$(hook start)
  if grep -q "HERDR_SOCKET_PATH" <<<"$start_hook"; then
    pass "T6a: start hook exports HERDR_SOCKET_PATH"
  else
    fail "T6a: start hook does not reference HERDR_SOCKET_PATH"
    return
  fi
  if grep -qE '\.config/herdr[^"'"'"']*herdr\.sock' <<<"$start_hook"; then
    fail "T6b: relocated socket path still lands under ~/.config/herdr (the durable mount) -- must be guest-local (e.g. /tmp)"
  else
    pass "T6b: relocated socket path is NOT under ~/.config/herdr"
  fi
  local sock_pos server_pos
  sock_pos=$(echo "$start_hook" | grep -bo "HERDR_SOCKET_PATH" | head -1 | cut -d: -f1)
  server_pos=$(echo "$start_hook" | grep -bo "herdr server" | head -1 | cut -d: -f1)
  if [[ -n "$sock_pos" && -n "$server_pos" && "$sock_pos" -lt "$server_pos" ]]; then
    pass "T6c: HERDR_SOCKET_PATH is set before 'herdr server' starts"
  else
    fail "T6c: HERDR_SOCKET_PATH is not ordered before 'herdr server' in the hook string"
  fi
}
test_t6_socket_relocation

# =============================================================================
# T7 -- scripted-attach.py is baked root-owned 0755 by the snippet and invoked
# from the start hook AFTER the integration-install loop (rip-cage-46s5
# decision 2).
# =============================================================================
echo ""
echo "--- T7: scripted-attach.py baked + invoked from the start hook ---"

test_t7_scripted_attach_wired() {
  if [[ ! -f "$HERDR_ATTACH_SCRIPT" ]]; then
    fail "T7: ${HERDR_ATTACH_SCRIPT} missing"
    return
  fi
  if grep -qE "^COPY scripted-attach\.py ${BAKED_ATTACH_PATH}\$" "$HERDR_SNIPPET"; then
    pass "T7a: snippet COPYs scripted-attach.py to ${BAKED_ATTACH_PATH}"
  else
    fail "T7a: snippet does not COPY scripted-attach.py to ${BAKED_ATTACH_PATH}"
  fi
  if grep -qF "chown root:root ${BAKED_ATTACH_PATH}" "$HERDR_SNIPPET" && grep -qF "chmod 0755 ${BAKED_ATTACH_PATH}" "$HERDR_SNIPPET"; then
    pass "T7b: baked scripted-attach.py is root-owned and 0755 (agent can run, not replace)"
  else
    fail "T7b: snippet does not chown root:root + chmod 0755 ${BAKED_ATTACH_PATH}"
  fi
  local start_hook loop_pos invoke_pos
  start_hook=$(hook start)
  if grep -qF "$BAKED_ATTACH_PATH" <<<"$start_hook"; then
    pass "T7c: start hook invokes the baked scripted-attach.py"
  else
    fail "T7c: start hook does not invoke ${BAKED_ATTACH_PATH}"
    return
  fi
  loop_pos=$(echo "$start_hook" | grep -bo "; done" | head -1 | cut -d: -f1)
  invoke_pos=$(echo "$start_hook" | grep -bo "$BAKED_ATTACH_PATH" | head -1 | cut -d: -f1)
  if [[ -n "$loop_pos" && -n "$invoke_pos" && "$invoke_pos" -gt "$loop_pos" ]]; then
    pass "T7d: scripted-attach invocation is ordered AFTER the integration-install loop"
  else
    fail "T7d: scripted-attach invocation is not ordered after the integration-install loop"
  fi
}
test_t7_scripted_attach_wired

# =============================================================================
# T8 -- the attach hook exports the SAME relocated HERDR_SOCKET_PATH as the
# start hook (rip-cage-vjuv): attach runs in a fresh `msb exec` that does not
# inherit start's env, and a bare `herdr` falls back to the default socket
# path and fails with 'Error: Os NotFound'.
# =============================================================================
echo ""
echo "--- T8: attach hook exports the same relocated HERDR_SOCKET_PATH ---"

test_t8_attach_hook_socket_relocation() {
  local start_hook attach_hook start_sock attach_sock
  start_hook=$(hook start)
  attach_hook=$(hook attach)
  if grep -q "HERDR_SOCKET_PATH" <<<"$attach_hook"; then
    pass "T8a: attach hook exports HERDR_SOCKET_PATH"
  else
    fail "T8a: attach hook does not reference HERDR_SOCKET_PATH"
    return
  fi
  start_sock=$(echo "$start_hook" | grep -oE '/tmp/[A-Za-z0-9._-]*herdr[A-Za-z0-9._-]*\.sock' | head -1)
  attach_sock=$(echo "$attach_hook" | grep -oE '/tmp/[A-Za-z0-9._-]*herdr[A-Za-z0-9._-]*\.sock' | head -1)
  if [[ -z "$start_sock" ]]; then
    fail "T8b: could not extract a relocated socket path from the start hook"
    return
  fi
  if [[ "$attach_sock" == "$start_sock" ]]; then
    pass "T8b: attach hook relocates to the SAME socket path as start (${start_sock})"
  else
    fail "T8b: attach hook socket path ('${attach_sock}') does not match start hook socket path ('${start_sock}')"
  fi
  if grep -qE '(^|[^A-Za-z0-9_-])herdr([^A-Za-z0-9_-]|$)' <<<"$attach_hook"; then
    pass "T8c: attach hook still invokes herdr"
  else
    fail "T8c: attach hook no longer invokes herdr"
  fi
}
test_t8_attach_hook_socket_relocation

# =============================================================================
# T9 -- examples/herdr-pi re-declares the herdr multiplexer, and its snippet
# tells the operator to DROP herdr's own merge, so the composed cage boots
# herdr-pi's copy. The two multiplexer entries must stay byte-identical, and
# each fragment says so in its _readme key (rip-cage-8jg5.1 round 3, I1).
# =============================================================================
echo ""
echo "--- T9: herdr and herdr-pi declare byte-identical herdr multiplexers ---"

HERDR_PI_BOOT="${REPO_ROOT}/examples/herdr-pi/boot-fragment.json"

test_t9_twins() {
  if python3 - "$HERDR_BOOT" "$HERDR_PI_BOOT" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))["multiplexers"][0]
b = json.load(open(sys.argv[2]))["multiplexers"][0]
sys.exit(0 if a == b and a["start"] == b["start"] and a["attach"] == b["attach"] else 1)
PY
  then
    pass "T9a: examples/herdr-pi's herdr multiplexer (start + attach) is byte-identical to examples/herdr's"
  else
    fail "T9a: examples/herdr-pi/boot-fragment.json's herdr multiplexer differs from examples/herdr's -- edit both"
  fi
  local f
  for f in "$HERDR_BOOT" "$HERDR_PI_BOOT"; do
    if python3 -c 'import json,sys; r=" ".join(json.load(open(sys.argv[1])).get("_readme", [])); sys.exit(0 if "twin" in r and "byte-identical" in r else 1)' "$f" 2>/dev/null; then
      pass "T9b: ${f#"${REPO_ROOT}"/} names its twin in _readme"
    else
      fail "T9b: ${f#"${REPO_ROOT}"/} has no _readme saying the herdr entry is a byte-identical twin"
    fi
  done
}
test_t9_twins

# =============================================================================
# T10 -- the start hook creates pi's extension dir before 'herdr integration
# install pi' (herdr refuses with 'extension directory not found' otherwise,
# rip-cage-fwp3), honouring PI_CODING_AGENT_DIR like examples/pi's init hook,
# and a failed mkdir is a visible WARNING, not a silent '|| true'.
# Method: run the UNMODIFIED start string under sh with stub herdr/pi/python3
# on PATH; only its /tmp/ paths are rewritten into this test's scratch dir.
# =============================================================================
echo ""
echo "--- T10: start hook creates pi's extension dir before the pi integration install ---"

test_t10_pi_ext_dir() {
  local work stubs start_hook out
  work="${TMPROOT}/t10"
  stubs="${work}/bin"
  mkdir -p "$stubs" "${work}/tmp" "${work}/home"
  cat > "${stubs}/herdr" <<'STUB'
#!/bin/sh
if [ "$1" = integration ] && [ "$2" = install ] && [ "$3" = pi ]; then
  [ -d "${PI_CODING_AGENT_DIR:-/home/agent/.pi/agent}/extensions" ] || { echo "extension directory not found"; exit 1; }
fi
exit 0
STUB
  printf '#!/bin/sh\nexit 0\n' > "${stubs}/pi"
  printf '#!/bin/sh\nexit 0\n' > "${stubs}/python3"
  chmod +x "${stubs}/herdr" "${stubs}/pi" "${stubs}/python3"
  start_hook=$(hook start)
  start_hook=${start_hook//\/tmp\//${work}/tmp/}

  out=$(env -i PATH="${stubs}:/usr/bin:/bin" HOME="${work}/home" PI_CODING_AGENT_DIR="${work}/pi-agent" sh -c "$start_hook" 2>&1)
  if [[ -d "${work}/pi-agent/extensions" ]] && grep -qF "herdr integration installed: pi" <<<"$out"; then
    pass "T10a: extension dir created under PI_CODING_AGENT_DIR; pi integration installed"
  else
    fail "T10a: expected ${work}/pi-agent/extensions and 'integration installed: pi'" "$out"
  fi

  mkdir -p "${work}/ro"
  chmod 0555 "${work}/ro"
  out=$(env -i PATH="${stubs}:/usr/bin:/bin" HOME="${work}/home" PI_CODING_AGENT_DIR="${work}/ro/pi-agent" sh -c "$start_hook" 2>&1)
  chmod 0755 "${work}/ro"
  if grep -qF "[rip-cage] WARNING: could not create ${work}/ro/pi-agent/extensions" <<<"$out"; then
    pass "T10b: an uncreatable extension dir prints a visible [rip-cage] WARNING naming it"
  else
    fail "T10b: expected '[rip-cage] WARNING: could not create ${work}/ro/pi-agent/extensions'" "$out"
  fi
}
test_t10_pi_ext_dir

# =============================================================================
# T11 -- the start hook hands 'herdr server' the agent user's login shell as
# SHELL (rip-cage-f0rl). herdr 0.9.0 picks a new pane's shell as
# terminal.default_shell, then $SHELL, then /bin/sh; init runs the hook with no
# SHELL, so without this every pane is /bin/sh and ~/.zshrc never runs.
# The expected shell is read from cage/Dockerfile's 'useradd ... -s <shell>
# agent' line (the base image's own fact), served by a stub getent.
# Method: run the UNMODIFIED start string under sh with stub herdr/getent/
# python3 on PATH; only its /tmp/ paths are rewritten into this test's scratch dir.
# SHELL is unset first: macOS /bin/sh is bash, which fills SHELL in from passwd;
# the cage's /bin/sh is dash, which does not.
# =============================================================================
echo ""
echo "--- T11: start hook exports the agent's login shell as SHELL before herdr server ---"

test_t11_login_shell() {
  local work stubs start_hook out login_shell got
  work="${TMPROOT}/t11"
  stubs="${work}/bin"
  mkdir -p "$stubs" "${work}/tmp" "${work}/home"
  login_shell=$(sed -n 's/.*useradd .* -s \([^ ]*\) agent.*/\1/p' "${REPO_ROOT}/cage/Dockerfile" | head -1)
  if [[ -z "$login_shell" ]]; then
    fail "T11: could not read the agent login shell from cage/Dockerfile's useradd line"
    return
  fi
  # perl, not sh: a bash-as-sh stub would fill SHELL in itself.
  cat > "${stubs}/herdr" <<STUB
#!/usr/bin/perl
if ((\$ARGV[0] // "") eq "server") { open(my \$f, ">", "${work}/server-shell") or die; print \$f (\$ENV{SHELL} // "<unset>"); }
exit 0;
STUB
  cat > "${stubs}/getent" <<STUB
#!/bin/sh
[ "\$1" = passwd ] && [ -n "\$2" ] && [ ! -f "${work}/no-entry" ] && echo "\$2:x:1000:1000::/home/agent:${login_shell}" && exit 0
exit 2
STUB
  printf '#!/bin/sh\nexit 0\n' > "${stubs}/python3"
  chmod +x "${stubs}/herdr" "${stubs}/getent" "${stubs}/python3"
  start_hook=$(hook start)
  start_hook=${start_hook//\/tmp\//${work}/tmp/}

  out=$(env -i PATH="${stubs}:/usr/bin:/bin" HOME="${work}/home" sh -c "unset SHELL; $start_hook" 2>&1)
  got=$(cat "${work}/server-shell" 2>/dev/null)
  if [[ "$got" == "$login_shell" ]]; then
    pass "T11a: herdr server starts with SHELL=${login_shell} (the agent's login shell) from an env with no SHELL"
  else
    fail "T11a: herdr server saw SHELL='${got}', want '${login_shell}'" "$out"
  fi

  rm -f "${work}/server-shell"
  touch "${work}/no-entry"
  out=$(env -i PATH="${stubs}:/usr/bin:/bin" HOME="${work}/home" sh -c "unset SHELL; $start_hook" 2>&1)
  got=$(cat "${work}/server-shell" 2>/dev/null)
  if [[ "$got" == "<unset>" ]]; then
    pass "T11b: no passwd entry leaves SHELL unset (herdr's own fallback) and herdr server still starts"
  else
    fail "T11b: with no passwd entry herdr server saw SHELL='${got}', want it unset" "$out"
  fi
}
test_t11_login_shell

# =============================================================================
# T12 -- the start hook turns herdr's two herdr.dev fetches off (rip-cage-1okf):
# it writes ~/.config/herdr/config.toml before 'herdr server', only when none
# exists (a dangling symlink counts as existing), and a failed write warns
# without stopping the server. Both fragments are run.
# Method: run the UNMODIFIED start string under sh with stub herdr/python3 on
# PATH; only its /tmp/ paths are rewritten into this test's scratch dir. The
# herdr stub copies the config.toml it sees when 'server' starts.
# =============================================================================
echo ""
echo "--- T12: start hook writes herdr's update-check config only when none exists ---"

test_t12_update_config() {
  local label="$1" fragment="$2"
  local work stubs start_hook out want case_name home cfg
  work="${TMPROOT}/t12-${label}"
  stubs="${work}/bin"
  mkdir -p "$stubs"
  cat > "${stubs}/herdr" <<'STUB'
#!/bin/sh
if [ "$1" = server ]; then
  : > "${HOME}/server-started"
  cat "${HOME}/.config/herdr/config.toml" > "${HOME}/config-at-server-start" 2>/dev/null
fi
exit 0
STUB
  printf '#!/bin/sh\nexit 0\n' > "${stubs}/python3"
  chmod +x "${stubs}/herdr" "${stubs}/python3"
  want=$'[update]\nversion_check = false\nmanifest_check = false'

  for case_name in absent existing dangling unwritable; do
    home="${work}/${case_name}"
    cfg="${home}/.config/herdr/config.toml"
    mkdir -p "${home}/tmp"
    case "$case_name" in
      absent) ;;
      existing)
        mkdir -p "${home}/.config/herdr"
        printf 'onboarding = false\n# operator file, no trailing newline' > "$cfg"
        cp "$cfg" "${home}/before" ;;
      dangling)
        mkdir -p "${home}/.config/herdr"
        ln -s "${home}/no-such-target" "$cfg" ;;
      unwritable)
        mkdir -p "${home}/.config/herdr"
        chmod 0555 "${home}/.config/herdr" ;;
    esac
    start_hook=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["multiplexers"][0]["start"])' "$fragment")
    start_hook=${start_hook//\/tmp\//${home}/tmp/}
    out=$(env -i PATH="${stubs}:/usr/bin:/bin" HOME="$home" PI_CODING_AGENT_DIR="${home}/pi-agent" sh -c "$start_hook" 2>&1)

    case "$case_name" in
      absent)
        if [[ -f "${home}/server-started" && "$(cat "${home}/config-at-server-start" 2>/dev/null)" == "$want" ]]; then
          pass "T12a (${label}): no config.toml -> both checks are off in it when herdr server starts"
        else
          fail "T12a (${label}): herdr server did not see the two-key [update] config" "$out"
        fi ;;
      existing)
        if [[ -f "${home}/server-started" ]] && cmp -s "$cfg" "${home}/before"; then
          pass "T12b (${label}): an existing config.toml is byte-identical afterwards; server started"
        else
          fail "T12b (${label}): existing config.toml changed, or server did not start" "$out"
        fi ;;
      dangling)
        if [[ -f "${home}/server-started" && -L "$cfg" && ! -e "${home}/no-such-target" ]]; then
          pass "T12c (${label}): a dangling config.toml symlink is left alone; server started"
        else
          fail "T12c (${label}): dangling symlink written through or replaced, or server did not start" "$out"
        fi ;;
      unwritable)
        chmod 0755 "${home}/.config/herdr"
        if [[ -f "${home}/server-started" && ! -e "$cfg" ]] && grep -qF "[rip-cage] WARNING: could not write ${cfg}" <<<"$out"; then
          pass "T12d (${label}): an unwritable dir prints a [rip-cage] WARNING and the server still starts"
        else
          fail "T12d (${label}): expected the WARNING naming ${cfg} and a started server" "$out"
        fi ;;
    esac
  done
}
test_t12_update_config herdr "$HERDR_BOOT"
test_t12_update_config herdr-pi "${REPO_ROOT}/examples/herdr-pi/boot-fragment.json"

echo ""
if (( FAILURES > 0 )); then
  echo "=== test-herdr-roster-resume-recipe.sh: ${FAILURES}/${TOTAL} failure(s) ==="
  exit 1
fi
echo "=== test-herdr-roster-resume-recipe.sh: all ${TOTAL} tests passed ==="

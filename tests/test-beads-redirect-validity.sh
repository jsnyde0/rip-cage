#!/usr/bin/env bash
set -uo pipefail

# tests/test-beads-redirect-validity.sh -- host-tier proof for rip-cage-p4ss.1.
#
# .beads/redirect is workspace content (ADR-024 prompt-injection scope) and
# its target is mounted READ-WRITE at /workspace/.beads. A steered agent that
# writes ../../.claude into it used to get host ~/.claude (settings.json hooks)
# writable at the next cage create -- host code execution. rc now mounts the
# target only when it is a .beads dir holding metadata.json, sits outside
# every $HOME dotdir, is no ancestor of an agent dotdir (agent-config-paths list), and its realpath
# carries no control characters. Any miss refuses the run, no mount.
#
#   L   redirect -> a sibling repo's real .beads           -> mounted rw
#   C   redirect -> fake $HOME/.claude (metadata planted)  -> refused
#   A   redirect -> fake $HOME/.pi/agent                   -> refused
#   D   redirect -> a .beads inside a $HOME dotdir         -> refused
#   P   redirect -> a sibling project ROOT (not a .beads)  -> refused
#   M   redirect -> a .beads dir without metadata.json     -> refused
#   K   redirect -> a .beads inside the project's .pi/     -> refused
#   V   redirect -> a .beads inside a sibling's .vscode/   -> refused
#   N   redirect -> a symlink whose realpath has a newline -> refused
#
# Each refused case fails exactly ONE rule and passes the others, so a refusal
# proves that rule: D is a real .beads with metadata.json (only the dotdir rule
# refuses it), N likewise outside every dotdir (only the control-char rule), M
# is named .beads without metadata.json. Every refusal must also print its
# "Error: .beads/redirect" line on dry-run (rip-cage-otj1: the dry-run branch
# used to drop mount-preparation stderr, so a refusal exited 1 with no reason),
# and the legitimate case L must print no Error line at all.
#
# Every `rc up` is --dry-run behind fake docker + msb PATH shims under a temp
# HOME and XDG_CONFIG_HOME; the call log is asserted free of mutating calls.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-beads-redir) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

CALL_LOG="${T}/calls.log"
BIN="${T}/bin"
mkdir -p "$BIN"
for _tool in docker msb; do
  cat > "${BIN}/${_tool}" <<FAKEEOF
#!/usr/bin/env bash
echo "${_tool} \$*" >> "${CALL_LOG}"
exit 0
FAKEEOF
  chmod +x "${BIN}/${_tool}"
done
# rip-cage-iq8m: the fake msb answers rc up's backend check (msb context .kind = local).
# shellcheck disable=SC2016  # single-quoted on purpose: the fake expands it at call time
{ head -n 1 "${BIN}/msb"; echo '[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }'; echo '[[ "${1:-}" == "context" ]] && { echo '"'"'{"kind":"local","source":"default"}'"'"'; exit 0; }'; tail -n +2 "${BIN}/msb"; } > "${BIN}/msb.new" && mv "${BIN}/msb.new" "${BIN}/msb" && chmod +x "${BIN}/msb"

H="${T}/home"
mkdir -p "$H/.config/rip-cage" "$H/.claude" "$H/.pi/agent" "$H/.local/share/x/.beads"
printf '{}\n' > "$H/.claude/metadata.json"
printf '{}\n' > "$H/.pi/agent/metadata.json"
printf '{}\n' > "$H/.local/share/x/.beads/metadata.json"

# Projects live under $H/code so ../ walks reach the fake dotdirs.
mkdir -p "$H/code/main/.beads" "$H/code/sibling" "$H/code/nometa/.beads"
printf '{"dolt_mode":"embedded"}\n' > "$H/code/main/.beads/metadata.json"
printf 'SECRET=1\n' > "$H/code/sibling/.env"
mkdir -p "$H/code/evil"$'\n'"dir/.beads"
printf '{}\n' > "$H/code/evil"$'\n'"dir/.beads/metadata.json"
ln -s "$H/code/evil"$'\n'"dir" "$H/code/nl-link"

# _dry_run LABEL REDIRECT-CONTENT -> OUT, RCODE, ARGV
_dry_run() {
  local _ws="${T}/ws-$1" _conf="${T}/conf-$1.yaml"
  mkdir -p "$_ws/.beads"
  printf '%s\n' "$2" > "$_ws/.beads/redirect"
  # The workspace sits at $H/code/ws-<label> so redirects are ../<x> relative.
  rm -rf "$H/code/ws-$1"; mv "$_ws" "$H/code/ws-$1"; _ws="$H/code/ws-$1"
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
  : > "$CALL_LOG"
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$_ws" 2>&1 </dev/null)
  RCODE=$?
  ARGV=$(grep '^Would run: msb create' <<<"$OUT")
}

_no_mutation() {
  if grep -Eq '^(docker (save|tag|pull|build|load)|msb (load|create|pull|start))' "$CALL_LOG"; then
    fail "$1: dry-run made a mutating runtime call"
  fi
}

# _expect_refuse LABEL
_expect_refuse() {
  local _l="$1"
  if [[ $RCODE -ne 0 ]]; then pass "${_l} rc up --dry-run refuses (exit ${RCODE})"; else fail "${_l} exit 0 — redirect was not refused"; fi
  if grep -q '^Error: \.beads/redirect' <<<"$OUT"; then
    pass "${_l} the refusal's Error line is printed"
  else
    fail "${_l} refused with no 'Error: .beads/redirect' line: $(tail -2 <<<"$OUT")"
  fi
  if ! grep -q ':/workspace/.beads' <<<"$OUT"; then
    pass "${_l} no /workspace/.beads mount emitted"
  else
    fail "${_l} still mounts /workspace/.beads: $(grep ':/workspace/.beads' <<<"$OUT" | head -2)"
  fi
  _no_mutation "$_l"
}

echo "=== L: legitimate redirect to a sibling repo's .beads ==="
_dry_run L "../main/.beads"
if [[ $RCODE -eq 0 ]]; then pass "L rc up --dry-run exits 0"; else fail "L exit ${RCODE}: $(tail -3 <<<"$OUT")"; fi
if grep -Eq -- "-v ${H}/code/main/\.beads:/workspace/\.beads( |$)" <<<"$ARGV"; then
  pass "L argv mounts the real .beads rw at /workspace/.beads"
else
  fail "L legitimate redirect lost its mount: ${ARGV:-<no argv line>}"
fi
if ! grep -q 'Error' <<<"$OUT"; then
  pass "L dry-run prints no Error line"
else
  fail "L clean dry-run printed: $(grep 'Error' <<<"$OUT" | head -2)"
fi
_no_mutation L

echo "=== C: redirect into fake ~/.claude ==="
_dry_run C "../../.claude"
_expect_refuse C

echo "=== A: redirect into fake ~/.pi/agent ==="
_dry_run A "../../.pi/agent"
_expect_refuse A

echo "=== D: a real .beads inside a home dotdir ==="
_dry_run D "../../.local/share/x/.beads"
_expect_refuse D

echo "=== P: redirect to a sibling project root ==="
_dry_run P "../sibling"
_expect_refuse P

echo "=== M: a .beads dir without metadata.json ==="
_dry_run M "../nometa/.beads"
_expect_refuse M

echo "=== K, V: a .beads inside a folder the shipped list locks whole (rip-cage-p4ss.20) ==="
mkdir -p "$H/code/locked/.vscode/x/.beads" "${T}/ws-K/.pi/.beads"
printf '{}\n' > "$H/code/locked/.vscode/x/.beads/metadata.json"
printf '{}\n' > "${T}/ws-K/.pi/.beads/metadata.json"
_dry_run K ".pi/.beads"
_expect_refuse K
if [[ "$OUT" == *"${H}/code/ws-K/.pi/.beads is "*"'.pi/'"* ]]; then
  pass "K the refusal names the target and the locked folder"
else
  fail "K message: $(tail -2 <<<"$OUT")"
fi
# rc test reports the reason rc up refused with.
K_REASON=$(sed -n 's/^Error: \.beads\/redirect (.*) is refused: \(.*\)\. Refusing to launch.*/\1/p' <<<"$OUT")
K_TEST=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" PATH="${BIN}:${PATH}" bash -c '
  source "$1"
  verify_rc_container() { :; }; resolve_name() { echo cage; }
  _msb_exec() { return 0; }
  _test_floor_probe_missing_line() { return 1; }
  _msb_label() { [[ "$2" != rc.source.path ]] || echo "$WS"; }
  WS="$2" cmd_test cage 2>/dev/null' _ "$RC" "$H/code/ws-K" | grep '^FAIL \[0\] beads-host-dolt')
if [[ -n "$K_REASON" && "$K_TEST" == *"$K_REASON"* ]]; then
  pass "K rc test fails with the same reason"
else
  fail "K rc test: reason='${K_REASON}' line='${K_TEST}'"
fi
_dry_run V "../locked/.vscode/x/.beads"
_expect_refuse V

echo "=== N: realpath carries a newline ==="
_dry_run N "../nl-link/.beads"
_expect_refuse N

echo "=== S: ~/.claude is a symlink into a dotfiles repo holding its own .beads (rip-cage-p4ss.12) ==="
# The target's realpath (T/dotfiles/cl/.beads) sits outside every literal home
# dotdir, so only comparing against the REALPATH of ~/.claude refuses it.
H_SAVE="$H"
H="${T}/home-s"
mkdir -p "$H/.config/rip-cage" "$H/code" "${T}/dotfiles/cl/.beads" "$H/.pi/agent"
printf '{}\n' > "${T}/dotfiles/cl/.beads/metadata.json"
ln -s "${T}/dotfiles/cl" "$H/.claude"
_dry_run S "../../.claude/.beads"
_expect_refuse S
H="$H_SAVE"

echo "=== G: a redirect target holding its own .git/hooks (rip-cage-wz81) ==="
# The target mounts read-write at /workspace/.beads; a .git inside it would
# hand the guest a repo's hooks the host's git runs, with no cover.
mkdir -p "$H/code/gitbeads/.beads/.git/hooks"
printf '{"dolt_mode":"embedded"}\n' > "$H/code/gitbeads/.beads/metadata.json"
printf '#!/bin/sh\n' > "$H/code/gitbeads/.beads/.git/hooks/pre-commit"
_dry_run G "../gitbeads/.beads"
_expect_refuse G

echo "=== B: bare-repo worktree -- cmd_test and cmd_up resolve the same .beads ==="
# A worktree of a bare repo (common dir <root>/foo.git): the main repo's .beads
# sits beside it at <root>/.beads, which is where cmd_up mounts it.
mkdir -p "$H/code/bare-src" "$H/code/bare-root/.beads"
git -C "$H/code/bare-src" init -q && git -C "$H/code/bare-src" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
git clone -q --bare "$H/code/bare-src" "$H/code/bare-root/foo.git"
git -C "$H/code/bare-root/foo.git" worktree add -q --detach "$H/code/bare-root/wt" 2>/dev/null
printf '{"dolt_mode":"embedded"}\n' > "$H/code/bare-root/.beads/metadata.json"
mkdir -p "$H/code/bare-root/wt/.beads"
_conf="${T}/conf-B.yaml"
printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\nnetwork:\n  policy: none\n' "$H/code/bare-root/wt" > "$_conf"
UP_OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
         bash "$RC" up --dry-run "$H/code/bare-root/wt" 2>&1 </dev/null)
UP_DIR=$(grep -Eo -- '-v [^ ]+:/workspace/\.beads( |$)' <<<"$UP_OUT" | sed -e 's/^-v //' -e 's/:.*//')
TEST_DIR=$(HOME="$H" PATH="${BIN}:${PATH}" bash -c '
  source "$1"
  verify_rc_container() { :; }; resolve_name() { echo cage; }
  _msb_exec() { return 0; }
  _test_floor_probe_missing_line() { return 1; }
  _bd_host_preflight() { echo "PASS [0] beads-dir=$1"; }
  _msb_label() { echo "$WS"; }
  WS="$2" cmd_test cage 2>/dev/null | sed -n "s/^PASS \[0\] beads-dir=//p"' _ "$RC" "$H/code/bare-root/wt")
if [[ -n "$UP_DIR" && "$UP_DIR" == "$TEST_DIR" ]]; then
  pass "B cmd_up and cmd_test both resolve ${UP_DIR}"
else
  fail "B resolvers diverge: cmd_up='${UP_DIR}' cmd_test='${TEST_DIR}'"
fi

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "FAILED: $FAILURES check(s)"
  exit 1
fi
echo "All checks passed."

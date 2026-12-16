#!/usr/bin/env bash
set -uo pipefail

# tests/test-rc-generated-mount-covers.sh -- host-tier proof for rip-cage-3w07
# (and rip-cage-csol, its worktree .git-main subset).
#
# The two rw mounts rc generates itself -- the .beads/redirect target at
# /workspace/.beads and a worktree's main .git at /workspace/.git-main -- used
# to get only the direct-match refusal, never leg (b)'s in-tree auto-cover. A
# listed file (.env) planted inside such a dir stayed readable in the cage.
#
#   B   redirect target .beads holds .env        -> --mount-file cover at /workspace/.beads/.env
#   W   worktree main .git holds .env            -> --mount-file cover at /workspace/.git-main/.env
#   C   control: neither holds a listed file     -> no cover, mounts unchanged
#
# Every `rc up` is --dry-run behind fake docker + msb PATH shims under a temp
# HOME and XDG_CONFIG_HOME.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v git >/dev/null 2>&1 || { echo "SKIP: git not on PATH"; exit 0; }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-gen-covers) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

BIN="${T}/bin"
mkdir -p "$BIN"
for _tool in docker msb; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "${BIN}/${_tool}"
  chmod +x "${BIN}/${_tool}"
done
# rip-cage-iq8m: the fake msb answers rc up's backend check (msb context .kind = local).
# shellcheck disable=SC2016  # single-quoted on purpose: the fake expands it at call time
{ head -n 1 "${BIN}/msb"; echo '[[ "${1:-}" == "context" ]] && { echo '"'"'{"kind":"local","source":"default"}'"'"'; exit 0; }'; tail -n +2 "${BIN}/msb"; } > "${BIN}/msb.new" && mv "${BIN}/msb.new" "${BIN}/msb" && chmod +x "${BIN}/msb"

H="${T}/home"
mkdir -p "$H/.config/rip-cage" "$H/code"
[[ -e "${HOME}/.docker" ]] && ln -sfn "${HOME}/.docker" "${H}/.docker"
_git() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@" >/dev/null 2>&1; }

# _dry_run WS -> OUT, RCODE, ARGV
_dry_run() {
  local _ws="$1" _conf
  _conf="${T}/conf-$(basename "$1").yaml"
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
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$_ws" 2>&1 </dev/null)
  RCODE=$?
  ARGV=$(grep '^Would run: msb create' <<<"$OUT")
}

# _has_cover GUEST -- argv carries a --mount-file cover over GUEST
_has_cover() { grep -Eq -- "--mount-file [^ ]+:${1}:ro( |$)" <<<"$ARGV"; }

# --- B: beads redirect target -------------------------------------------------
echo "=== B: redirect target .beads holding .env ==="
mkdir -p "$H/code/main/.beads" "$H/code/ws-B/.beads"
printf '{"dolt_mode":"embedded"}\n' > "$H/code/main/.beads/metadata.json"
printf 'SECRET=1\n' > "$H/code/main/.beads/.env"
printf '../main/.beads\n' > "$H/code/ws-B/.beads/redirect"
_dry_run "$H/code/ws-B"
if [[ $RCODE -eq 0 ]]; then pass "B exits 0"; else fail "B exit ${RCODE}: $(tail -3 <<<"$OUT")"; fi
if grep -Eq -- "-v ${H}/code/main/\.beads:/workspace/\.beads( |$)" <<<"$ARGV"; then pass "B still mounts the redirect target rw"; else fail "B lost the .beads mount: ${ARGV:-<none>}"; fi
if _has_cover /workspace/.beads/.env; then pass "B argv covers /workspace/.beads/.env"; else fail "B no cover for /workspace/.beads/.env: ${ARGV:-<none>}"; fi

# --- W: worktree main .git ----------------------------------------------------
echo "=== W: worktree main .git holding .env ==="
MAIN="${T}/main-repo"
mkdir -p "$MAIN"
_git -C "$MAIN" init
echo x > "$MAIN/f"; _git -C "$MAIN" add f; _git -C "$MAIN" commit -m init
WS_W="${T}/wt-w"
_git -C "$MAIN" worktree add "$WS_W" -b wt-w
if [[ -f "$WS_W/.git" ]]; then
  printf 'SECRET=1\n' > "$MAIN/.git/.env"
  _dry_run "$WS_W"
  if [[ $RCODE -eq 0 ]]; then pass "W exits 0"; else fail "W exit ${RCODE}: $(tail -3 <<<"$OUT")"; fi
  if grep -Eq -- "-v ${MAIN}/\.git:/workspace/\.git-main( |$)" <<<"$ARGV"; then pass "W still mounts main .git rw"; else fail "W lost the .git-main mount: ${ARGV:-<none>}"; fi
  if _has_cover /workspace/.git-main/.env; then pass "W argv covers /workspace/.git-main/.env"; else fail "W no cover for /workspace/.git-main/.env: ${ARGV:-<none>}"; fi
  rm -f "$MAIN/.git/.env"
  _dry_run "$WS_W"
  if ! _has_cover /workspace/.git-main/.env && grep -q ':/workspace/.git-main' <<<"$ARGV"; then pass "C genuine worktree without .env: mounted, no cover"; else fail "C control wrong: ${ARGV:-<none>}"; fi
else
  fail "W git worktree add produced no .git file"
fi

echo
if [[ $FAILURES -gt 0 ]]; then echo "FAILED: $FAILURES check(s)"; exit 1; fi
echo "All checks passed."

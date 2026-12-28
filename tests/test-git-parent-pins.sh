#!/usr/bin/env bash
set -uo pipefail
export BD_NO_HOOKS=1

# tests/test-git-parent-pins.sh -- host-tier proof for rip-cage-p4ss.17 (ADR-002
# D11): every folder between a read-write mount's root and a .git or .beads below
# it is pinned (mounted over itself), so a guest cannot move the folder away and
# build the same host path again. Fake docker+msb; the in-cage proof is
# tests/test-git-parent-pins-live.sh.
#
#   P1  a repo with its own line, seen through an outer mount
#   P2  a submodule: the folders above its .git file, and those above its gitdir
#       in .git/modules
#   P3  a .beads in a subfolder, with and without a database; a dangling .beads
#       link gets none
#   P4  a hidden repo: the folders above the hide, nothing at or under it
#   P5  a repo a deeper read-only line owns: pinned above that line, and nothing
#       writable at or under it; the same for a line from another host folder
#   P6  no pin at or under a folder rc locks read-only, except in a view the
#       operator opens below it
#   P7  a repo under a protected-name tmpfs: pinned above the tmpfs only
#   P8  a plain project with one repo at its root gets no pin
#   P9  a pin keeps the options of its config line, and is printed once
#   P10 the filter: no pin where another host folder is mounted
#   P11 linked worktrees' folders in .git/worktrees are not pinned (named in D11)
#   P12 the pins count toward the device ceiling
#   P13 when the pins cannot be worked out, the launch is refused

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH (rc's config reads need it)"; exit 0; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-parent-pins)
[[ -n "$T" ]] || { echo "FATAL: no scratch dir"; exit 1; }
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

BIN="${T}/bin"; H="${T}/home"
mkdir -p "$BIN" "$H/.config/rip-cage/secrets"
printf '#!/usr/bin/env bash\nexit 0\n' > "${BIN}/docker"
cat > "${BIN}/msb" <<'FAKE'
#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }
exit 0
FAKE
chmod +x "${BIN}/docker" "${BIN}/msb"

# _run WS [EXTRA_MOUNT...] -- dry-run WS; sets OUT, RCODE, ARGV
_run() {
  local _ws="$1" _m _conf="${T}/cage.yaml"; shift
  {
    printf 'image: "rip-cage:latest"\nmounts:\n  - "%s:/workspace"\n' "$_ws"
    for _m in "$@"; do printf '  - "%s"\n' "$_m"; done
    printf 'network:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_conf"
  OUT=$(env HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$_ws" 2>&1 </dev/null)
  RCODE=$?
  ARGV=" $(grep '^Would run: msb create' <<<"$OUT") "
}
_has() { grep -qF -- " -v $1 " <<<"$ARGV"; }
_rw_at() { grep -oE -- "-v [^ ]*:$1(/[^ ]*)? " <<<"$ARGV" | grep -v ':ro $'; }  # the writable mounts at or under GUEST
_check() { if eval "$2"; then pass "$1"; else fail "$1 (rc ${RCODE}: $(tail -2 <<<"$OUT" | cut -c1-600))"; fi; }
_git() { git -c user.email=t@t -c user.name=t -c protocol.file.allow=always "$@"; }
_repo() { mkdir -p "$1" && git -C "$1" init -q -b main; }

W="${T}/ws"; _repo "$W"

# --- P1 ----------------------------------------------------------------------
C="${T}/code"; _repo "$C/a/sub"
_run "$W" "${C}:/code" "${C}/a/sub:/sub"
_check "P1 every folder above the repo is pinned in the outer view" "[[ \$RCODE -eq 0 ]] && _has '${C}/a:/code/a' && _has '${C}/a/sub:/code/a/sub'"
_check "P1 its .git covers stay" "_has '${C}/a/sub/.git/config:/code/a/sub/.git/config:ro' && _has '${C}/a/sub/.git/config:/sub/.git/config:ro'"

# --- P2 ----------------------------------------------------------------------
_repo "${T}/lib"; _git -C "${T}/lib" commit -q --allow-empty -m i
W2="${T}/k2"; _repo "$W2"; _git -C "$W2" submodule --quiet add "${T}/lib" vendor/lib
_run "$W2"
_check "P2 the folders above a submodule's .git file are pinned" "[[ \$RCODE -eq 0 ]] && _has '${W2}/vendor:/workspace/vendor' && _has '${W2}/vendor/lib:/workspace/vendor/lib' && _has '${W2}/vendor/lib/.git:/workspace/vendor/lib/.git:ro'"
_check "P2 and those above its gitdir" "_has '${W2}/.git/modules:/workspace/.git/modules' && _has '${W2}/.git/modules/vendor:/workspace/.git/modules/vendor'"
export RC_PROTECTED_SCAN_DEPTH=1; _run "$W2"; unset RC_PROTECTED_SCAN_DEPTH
_check "P2 the same for one only .gitmodules names" "[[ \$RCODE -eq 0 ]] && _has '${W2}/vendor:/workspace/vendor' && _has '${W2}/vendor/lib:/workspace/vendor/lib'"

# --- P3 ----------------------------------------------------------------------
W3="${T}/k3"; mkdir -p "$W3/plain/x/.beads/embeddeddolt" "$W3/nodb/.beads" "$W3/dang"; ln -s /nowhere/b "$W3/dang/.beads"
_run "$W3"
_check "P3 the folders above a .beads with a database are pinned" "[[ \$RCODE -eq 0 ]] && _has '${W3}/plain:/workspace/plain' && _has '${W3}/plain/x:/workspace/plain/x' && _has '${W3}/plain/x/.beads/hooks:/workspace/plain/x/.beads/hooks:ro'"
_check "P3 and above one without" "_has '${W3}/nodb:/workspace/nodb' && _has '${W3}/nodb/.beads:/workspace/nodb/.beads:ro'"
_check "P3 not above a dangling link" "[[ \$RCODE -eq 0 ]] && ! _has '${W3}/dang:/workspace/dang'"

# --- P4 ----------------------------------------------------------------------
W4="${T}/k4"; _repo "$W4"; _repo "$W4/pkg/foo"; _repo "$W4/pkg/foo/in/ner"
_run "$W4"
_check "P4 the folder above a hidden repo is pinned" "[[ \$RCODE -eq 0 ]] && _has '${W4}/pkg:/workspace/pkg'"
_check "P4 nothing writable at or under the hide" "grep -q -- ':/workspace/pkg/foo:ro ' <<<\"\$ARGV\" && [[ -z \"\$(_rw_at /workspace/pkg/foo)\" ]]"

# --- P5 ----------------------------------------------------------------------
C5="${T}/k5"; _repo "$C5/x/r"; _repo "$C5/x/r/deep/er"; _repo "${T}/elsewhere/q"
_run "$W" "${C5}:/code" "${C5}/x/r:/code/x/r:ro"
_check "P5 pinned above a read-only line that owns the repo, nothing writable at or under it" "[[ \$RCODE -eq 0 ]] && _has '${C5}/x:/code/x' && [[ -z \"\$(_rw_at /code/x/r)\" ]]"
_run "$W" "${C5}:/code" "${T}/elsewhere:/code/x/r"
_check "P5 a line from another host folder keeps its place" "[[ \$RCODE -eq 0 ]] && _has '${C5}/x:/code/x' && ! grep -qF -- '${C5}/x/r' <<<\"\$ARGV\""
_run "$W" "${C5}:/code" "${T}/elsewhere:/code/x"
_check "P5 and no pin lands on it when it sits higher" "[[ \$RCODE -eq 0 ]] && ! grep -qF -- '${C5}/x' <<<\"\$ARGV\""

# --- P6 ----------------------------------------------------------------------
W6="${T}/k6"; _repo "$W6"; mkdir -p "$W6/.pi/ext/b/.beads"; echo '{}' > "$W6/.pi/s"; echo 'gitdir: /nowhere' > "$W6/.pi/ext/.git"
_run "$W6"
_check "P6 .pi stays read-only: no writable mount at or under it" "[[ \$RCODE -eq 0 ]] && _has '${W6}/.pi:/workspace/.pi:ro' && [[ -z \"\$(_rw_at /workspace/.pi)\" ]]"
mkdir -p "$W6/.pi/factory/x/y/.beads"
_run "$W6" "${W6}/.pi/factory:/workspace/.pi/factory"
_check "P6 below the operator's own line inside it, pins stay" "[[ \$RCODE -eq 0 ]] && _has '${W6}/.pi/factory/x:/workspace/.pi/factory/x' && _has '${W6}/.pi/factory/x/y:/workspace/.pi/factory/x/y' && ! _has '${W6}/.pi:/workspace/.pi'"

# --- P7 ----------------------------------------------------------------------
W7="${T}/k7"; _repo "$W7"; mkdir -p "$W7/keys/.ssh"; echo k > "$W7/keys/.ssh/id"; _repo "$W7/keys/.ssh/a/r"
_run "$W7"
_check "P7 pinned above the tmpfs, no mount under it" "[[ \$RCODE -eq 0 ]] && grep -q -- '--tmpfs /workspace/keys/.ssh' <<<\"\$ARGV\" && _has '${W7}/keys:/workspace/keys' && ! grep -qF -- ':/workspace/keys/.ssh' <<<\"\$ARGV\""

# --- P8, P9 ------------------------------------------------------------------
_run "$W"
_check "P8 one repo at the root: the only writable mount is its .git" "[[ \$RCODE -eq 0 && \"\$(_rw_at /workspace)\" == '-v ${W}/.git:/workspace/.git ' ]]"
_run "$W" "${C}:/code:nosuid,quota=9G" "${C}/a/sub:/sub"
_check "P9 a pin keeps its line's options" "[[ \$RCODE -eq 0 ]] && _has '${C}/a:/code/a:nosuid,quota=9G'"
mkdir -p "$C/a/two/.beads"; echo '{}' > "$C/a/sub/.mcp.json"
_run "$W" "${C}:/code" "${C}/a/sub:/sub"
_check "P9 a folder above two repos, also pinned for a config lock, is mounted once" "[[ \$RCODE -eq 0 && \$(grep -oF -- ' -v ${C}/a:/code/a ' <<<\"\$ARGV\" | wc -l) -eq 1 && \$(grep -oF -- ' -v ${C}/a/sub:/code/a/sub ' <<<\"\$ARGV\" | wc -l) -eq 1 ]]"

# --- P10 ---------------------------------------------------------------------
CANDS=$'/h/ws\t/workspace\t.beads/x/y/.git\n/h/ws\t/workspace\tq/r/.git'
OUT=$(
  # shellcheck source=/dev/null
  source "$RC" 2>/dev/null; set +e
  _up_parent_pins "$CANDS" "" -v /other:/workspace/.beads -v /h/ws/q:/workspace/q:nosuid
)
RCODE=$?
_check "P10 no pin where another host folder is mounted" "[[ \$RCODE -eq 0 && \"\$OUT\" == '/h/ws/q/r:/workspace/q/r' ]]"

# --- P11 ---------------------------------------------------------------------
W11="${T}/k11"; _repo "$W11"; _git -C "$W11" commit -q --allow-empty -m i; _git -C "$W11" worktree add -q "${T}/wt-out" -b wtb
_run "$W11"
_check "P11 .git/worktrees gets its read-only covers and no pin" "[[ \$RCODE -eq 0 ]] && _has '${W11}/.git/worktrees/wt-out/commondir:/workspace/.git/worktrees/wt-out/commondir:ro' && [[ -z \"\$(_rw_at /workspace/.git/worktrees)\" ]]"

# --- P12 ---------------------------------------------------------------------
W12="${T}/k12"; mkdir -p "$W12"
for ((i = 0; i < 55; i++)); do mkdir -p "$W12/d$i/.beads"; done
_run "$W12"
if [[ "$(uname -s) $(uname -m)" == "Linux x86_64" ]]; then
  _check "P12 55 folders with a .beads: 110 rc mounts, refused naming the count" "[[ \$RCODE -ne 0 ]] && grep -q 'would have 111 devices (1 from your config, 110 added by rc)' <<<\"\$OUT\""
else
  _check "P12 the count is printed" "grep -q 'this cage has 111 devices' <<<\"\$OUT\""
fi

# --- P13 ---------------------------------------------------------------------
cat > "${BIN}/awk" <<FAKE
#!/usr/bin/env bash
[[ "\$*" == *'under(p, top)'* ]] && exit 2
exec $(command -v awk) "\$@"
FAKE
chmod +x "${BIN}/awk"
_run "$W4"
_check "P13 the pin step fails: refused, naming it, no create line" "[[ \$RCODE -ne 0 && -z \"\${ARGV// /}\" ]] && grep -q '^Error: .*could not work out which folders to pin' <<<\"\$OUT\""
rm "${BIN}/awk"

echo ""
if [[ $FAILURES -eq 0 ]]; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "${FAILURES} CHECK(S) FAILED"
exit 1

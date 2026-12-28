#!/usr/bin/env bash
set -uo pipefail
export BD_NO_HOOKS=1

# tests/test-git-parent-pins.sh -- host-tier proof for rip-cage-p4ss.17 (ADR-002
# D11): the folders between a read-write mount's root and a place the host's git
# or bd reaches by itself are pinned (mounted over themselves), so a guest cannot
# move one away and build the same host path again. Those places: a repo with a
# config line of its own, a submodule of such a repo, a .beads with a database
# or a redirect. Fake docker+msb; the in-cage proof is
# tests/test-git-parent-pins-live.sh.
#
#   P1  a repo with its own line, seen through an outer mount
#   P2  a submodule, nested ones too: the folders above its .git file, and those
#       above its gitdir in .git/modules
#   P3  a .beads in a subfolder that holds a database or a non-empty redirect;
#       one with neither, or a dangling .beads link, gets none
#   P4  no pin above a hidden repo, a .beads in one, or any other .git file: uv
#       keeps an empty .git marker in its cache, and a pin there broke installs;
#       nor above a .beads that came in a package uv unpacked there
#   P5  a repo a deeper read-only line owns: pinned above that line, and nothing
#       writable at or under it; the same for a line from another host folder
#   P6  no pin at or under a folder rc locks read-only, except in a view the
#       operator opens below it
#   P7  a .beads under a protected-name tmpfs: pinned above the tmpfs only
#   P8  a plain project with one repo at its root gets no pin
#   P9  a pin keeps the options of its config line, and is printed once
#   P10 the filter: no pin where another host folder is mounted
#   P11 linked worktrees' folders in .git/worktrees are not pinned (named in D11)
#   P12 pins never refuse a launch by count: those past the device ceiling are
#       left out, submodules first, each named with its fix, once per view
#   P13 when the pins cannot be worked out, or a place is lost on the way, the
#       launch is refused
#   P14 a sed that knows no \t (macOS) changes nothing
#   P15 a tab in the path: no pin, and a warning says so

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
_bd() { mkdir -p "$1/.beads" && echo ../.beads > "$1/.beads/redirect"; }  # a .beads that gets pins; costs one device itself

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
_repo "${T}/mid"; _git -C "${T}/mid" submodule --quiet add "${T}/lib" in/lib; _git -C "${T}/mid" commit -q -m s
W2N="${T}/k2n"; _repo "$W2N"; _git -C "$W2N" submodule --quiet add "${T}/mid" ext/mid
_git -C "$W2N" submodule --quiet update --init --recursive
_run "$W2N"
_check "P2 a submodule in a submodule too" "[[ \$RCODE -eq 0 ]] && _has '${W2N}/ext/mid/in/lib:/workspace/ext/mid/in/lib' && _has '${W2N}/.git/modules/ext/mid/modules/in:/workspace/.git/modules/ext/mid/modules/in'"

# --- P3 ----------------------------------------------------------------------
W3="${T}/k3"; mkdir -p "$W3/plain/x/.beads/embeddeddolt" "$W3/none/x/.beads/hooks" "$W3/empty/.beads" "$W3/dang"; ln -s /nowhere/b "$W3/dang/.beads"
_bd "$W3/redir/x"; : > "$W3/empty/.beads/redirect"
_run "$W3"
_check "P3 the folders above a .beads with a database are pinned" "[[ \$RCODE -eq 0 ]] && _has '${W3}/plain:/workspace/plain' && _has '${W3}/plain/x:/workspace/plain/x' && _has '${W3}/plain/x/.beads/hooks:/workspace/plain/x/.beads/hooks:ro'"
_check "P3 and above one with only a redirect" "[[ \$RCODE -eq 0 ]] && _has '${W3}/redir:/workspace/redir' && _has '${W3}/redir/x:/workspace/redir/x' && _has '${W3}/redir/x/.beads:/workspace/redir/x/.beads:ro'"
_check "P3 not above one with neither, itself still read-only" "[[ \$RCODE -eq 0 && -z \"\$(_rw_at /workspace/none)\" ]] && _has '${W3}/none/x/.beads:/workspace/none/x/.beads:ro'"
_check "P3 nor above one with an empty redirect" "[[ \$RCODE -eq 0 && -z \"\$(_rw_at /workspace/empty)\" ]] && _has '${W3}/empty/.beads:/workspace/empty/.beads:ro'"
_check "P3 not above a dangling link" "[[ \$RCODE -eq 0 ]] && ! _has '${W3}/dang:/workspace/dang'"

# --- P4 ----------------------------------------------------------------------
W4="${T}/k4"; _repo "$W4"; _repo "$W4/pkg/foo"; _repo "$W4/pkg/foo/in/ner"; _bd "$W4/pkg/foo/x"
mkdir -p "$W4/.cache/uv/sdists-v9/pypi/x/1.0/r/src/.beads" "$W4/co/a"; : > "$W4/.cache/uv/sdists-v9/.git"
_git -C "${T}/lib" worktree add -q "$W4/co/wt" -b wtc
_git init -q --separate-git-dir "${T}/sepgit" "$W4/co/a/b"
_run "$W4"
_check "P4 the hide is there, and nothing writable above, at or under it" "[[ \$RCODE -eq 0 ]] && grep -q -- ':/workspace/pkg/foo:ro ' <<<\"\$ARGV\" && [[ -z \"\$(_rw_at /workspace/pkg)\" ]]"
_check "P4 no pin above uv's empty .git marker, nor a .beads in a package it unpacked" "[[ \$RCODE -eq 0 && -z \"\$(_rw_at /workspace/.cache)\" ]]"
_check "P4 nor above a linked worktree's or a --separate-git-dir pointer" "[[ \$RCODE -eq 0 && -z \"\$(_rw_at /workspace/co)\" ]]"

# --- P5 ----------------------------------------------------------------------
C5="${T}/k5"; _repo "$C5/x/r"; _repo "$C5/x/r/deep/er"; _repo "${T}/elsewhere/q"
_run "$W" "${C5}:/code" "${C5}/x/r:/code/x/r:ro"
_check "P5 pinned above a read-only line that owns the repo, nothing writable at or under it" "[[ \$RCODE -eq 0 ]] && _has '${C5}/x:/code/x' && [[ -z \"\$(_rw_at /code/x/r)\" ]]"
_bd "$C5/x/r"
_run "$W" "${C5}:/code" "${T}/elsewhere:/code/x/r"
_check "P5 a line from another host folder keeps its place" "[[ \$RCODE -eq 0 ]] && _has '${C5}/x:/code/x' && ! grep -qF -- '${C5}/x/r' <<<\"\$ARGV\""
_run "$W" "${C5}:/code" "${T}/elsewhere:/code/x"
_check "P5 and no pin lands on it when it sits higher" "[[ \$RCODE -eq 0 ]] && ! grep -qF -- '${C5}/x' <<<\"\$ARGV\""

# --- P6 ----------------------------------------------------------------------
W6="${T}/k6"; _repo "$W6"; _bd "$W6/.pi/ext/b"; echo '{}' > "$W6/.pi/s"; echo 'gitdir: /nowhere' > "$W6/.pi/ext/.git"
_run "$W6"
_check "P6 .pi stays read-only: no writable mount at or under it" "[[ \$RCODE -eq 0 ]] && _has '${W6}/.pi:/workspace/.pi:ro' && [[ -z \"\$(_rw_at /workspace/.pi)\" ]]"
_bd "$W6/.pi/factory/x/y"
_run "$W6" "${W6}/.pi/factory:/workspace/.pi/factory"
_check "P6 below the operator's own line inside it, pins stay" "[[ \$RCODE -eq 0 ]] && _has '${W6}/.pi/factory/x:/workspace/.pi/factory/x' && _has '${W6}/.pi/factory/x/y:/workspace/.pi/factory/x/y' && ! _has '${W6}/.pi:/workspace/.pi'"

# --- P7 ----------------------------------------------------------------------
W7="${T}/k7"; _repo "$W7"; mkdir -p "$W7/keys/.ssh"; echo k > "$W7/keys/.ssh/id"; _bd "$W7/keys/.ssh/a"
_run "$W7"
_check "P7 pinned above the tmpfs, no mount under it" "[[ \$RCODE -eq 0 ]] && grep -q -- '--tmpfs /workspace/keys/.ssh' <<<\"\$ARGV\" && _has '${W7}/keys:/workspace/keys' && ! grep -qF -- ':/workspace/keys/.ssh' <<<\"\$ARGV\""

# --- P8, P9 ------------------------------------------------------------------
_run "$W"
_check "P8 one repo at the root: the only writable mount is its .git" "[[ \$RCODE -eq 0 && \"\$(_rw_at /workspace)\" == '-v ${W}/.git:/workspace/.git ' ]]"
_run "$W" "${C}:/code:nosuid,quota=9G" "${C}/a/sub:/sub"
_check "P9 a pin keeps its line's options" "[[ \$RCODE -eq 0 ]] && _has '${C}/a:/code/a:nosuid,quota=9G'"
_bd "$C/a/two"; echo '{}' > "$C/a/sub/.mcp.json"
_run "$W" "${C}:/code" "${C}/a/sub:/sub"
_check "P9 a folder above two repos, also pinned for a config lock, is mounted once" "[[ \$RCODE -eq 0 && \$(grep -oF -- ' -v ${C}/a:/code/a ' <<<\"\$ARGV\" | wc -l) -eq 1 && \$(grep -oF -- ' -v ${C}/a/sub:/code/a/sub ' <<<\"\$ARGV\" | wc -l) -eq 1 ]]"

# --- P10 ---------------------------------------------------------------------
CANDS=$'1\t/h/ws\t/workspace\t.beads/x/y/.git\n1\t/h/ws\t/workspace\tq/r/.git'
OUT=$(
  # shellcheck source=/dev/null
  source "$RC" 2>/dev/null; set +e
  _up_parent_pins "$CANDS" "" "" -v /other:/workspace/.beads -v /h/ws/q:/workspace/q:nosuid
)
RCODE=$?
_check "P10 no pin where another host folder is mounted" "[[ \$RCODE -eq 0 && \"\$OUT\" == \$'pin\\t/h/ws/q/r:/workspace/q/r' ]]"

# --- P11 ---------------------------------------------------------------------
W11="${T}/k11"; _repo "$W11"; _git -C "$W11" commit -q --allow-empty -m i; _git -C "$W11" worktree add -q "${T}/wt-out" -b wtb
_run "$W11"
_check "P11 .git/worktrees gets its read-only covers and no pin" "[[ \$RCODE -eq 0 ]] && _has '${W11}/.git/worktrees/wt-out/commondir:/workspace/.git/worktrees/wt-out/commondir:ro' && [[ -z \"\$(_rw_at /workspace/.git/worktrees)\" ]]"

# --- P12 ---------------------------------------------------------------------
_devs() { grep -oE -- '(-v|--mount-file|--vsock) ' <<<"$ARGV" | wc -l; }
_warns() { grep -c 'cannot pin' <<<"$OUT"; }
W12="${T}/k12"; _repo "$W12"
for ((i = 0; i < 60; i++)); do mkdir -p "$W12/packages/g$i/app/.git"; done
_run "$W12"
_check "P12 60 hidden repos in folders of their own launch, with no pin and no warning" "[[ \$RCODE -eq 0 && -z \"\$(_rw_at /workspace/packages)\" && \$(_warns) -eq 0 ]]"
DEEP=$(printf 'd/%.0s' {1..110}); W12D="${T}/k12d"; _bd "$W12D/one"; mkdir -p "$W12D/${DEEP}r/.git"
_run "$W12D"
_check "P12 a hidden repo 110 folders deep launches" "[[ \$RCODE -eq 0 && -z \"\$(_rw_at /workspace/d)\" ]]"
if [[ "$(uname -s) $(uname -m)" == "Linux x86_64" ]]; then
  _bd "$W12D/${DEEP%/}"
  _run "$W12D"
  _check "P12 a .beads 110 deep: launches, the short one is pinned, the deep one is named with its fix" "[[ \$RCODE -eq 0 && \$(_warns) -eq 1 ]] && _has '${W12D}/one:/workspace/one' && ! _has '${W12D}/d:/workspace/d' && grep -qF '${W12D}/${DEEP}.beads' <<<\"\$OUT\" && grep -qF -- '- \"${W12D}/d:/workspace/d:ro\"' <<<\"\$OUT\""
  _run "$W12D" "${W12D}/d:/workspace/d:ro"
  _check "P12 with that line in the config the warning is gone" "[[ \$RCODE -eq 0 && \$(_warns) -eq 0 ]]"
  _run "$W" "${W12D}:/code" "${W12D}:/second"
  _check "P12 seen through two outer mounts: each is named with its own line" "[[ \$RCODE -eq 0 && \$(_warns) -eq 2 ]] && grep -qF -- '- \"${W12D}/d:/code/d:ro\"' <<<\"\$OUT\" && grep -qF -- '- \"${W12D}/d:/second/d:ro\"' <<<\"\$OUT\""
  _check "P12 and the warning says that line may need a free device" "[[ \$(grep 'cannot pin' <<<\"\$OUT\" | grep -c 'may itself need a free device') -eq 2 ]]"
  W12B="${T}/k12b"; _repo "$W12B"; _git -C "$W12B" submodule --quiet add "${T}/lib" aa/lib
  for ((i = 0; i < 47; i++)); do _bd "$W12B/d$i"; done
  _run "$W12B"
  _check "P12 near the ceiling: every .beads is pinned, the submodule is left out and named" "[[ \$RCODE -eq 0 && \$(_devs) -le 103 && \$(grep -oE -- '-v [^ ]*:/workspace/d[0-9]+ ' <<<\"\$ARGV\" | wc -l) -eq 47 ]] && ! _has '${W12B}/aa/lib:/workspace/aa/lib' && grep -qF '${W12B}/aa/lib/.git' <<<\"\$OUT\""
  _repo "$W12B/e/f/own"; _run "$W12B" "${W12B}/e/f/own:/own"
  _check "P12 a repo with its own line is pinned before any .beads" "[[ \$RCODE -eq 0 && \$(_devs) -le 102 && \$(_warns) -gt 1 ]] && _has '${W12B}/e/f:/workspace/e/f' && _has '${W12B}/e/f/own:/workspace/e/f/own'"
  for ((i = 47; i < 110; i++)); do _bd "$W12B/d$i"; done
  _run "$W12B"
  _check "P12 past the ceiling without any pin: refused as before, no pin counted or named" "[[ \$RCODE -ne 0 && \$(_warns) -eq 0 ]] && grep -q 'past the ceiling of 104' <<<\"\$OUT\""
fi

# --- P13 ---------------------------------------------------------------------
REAL_AWK=$(command -v awk)
_awk_shim() {  # _awk_shim STATUS -- an awk that prints nothing and exits STATUS, for the pin step only
  cat > "${BIN}/awk" <<FAKE
#!/usr/bin/env bash
[[ "\$*" == *'under(p, top)'* ]] && exit $1
exec ${REAL_AWK} "\$@"
FAKE
  chmod +x "${BIN}/awk"
}
_refused() { [[ $RCODE -ne 0 && -z "${ARGV// /}" ]] && grep -q '^Error: .*could not work out which folders to pin' <<<"$OUT"; }
_awk_shim 2; _run "$W3"
_check "P13 the pin step fails: refused, naming it, no create line" "_refused"
_awk_shim 0; _run "$W3"
_check "P13 the pin step loses its places without failing: refused too" "_refused"
rm "${BIN}/awk"

# --- P14 ---------------------------------------------------------------------
_run "$W3"
# shellcheck disable=SC2034  # read in the eval of _check
WANT="$ARGV"
REAL_SED=$(command -v sed)
cat > "${BIN}/sed" <<FAKE
#!/usr/bin/env bash
a=()
for x in "\$@"; do a+=("\${x//'\\t'/t}"); done
exec ${REAL_SED} "\${a[@]}"
FAKE
chmod +x "${BIN}/sed"
GOT=$(printf 'x\n' | "${BIN}/sed" 's/^/T\t/')
_run "$W3"; rm "${BIN}/sed"
_check "P14 with a sed that writes t for \\t the argv is the same" "[[ '${GOT}' == Ttx && \$RCODE -eq 0 && \"\$ARGV\" == \"\$WANT\" ]] && _has '${W3}/plain:/workspace/plain'"

# --- P15 ---------------------------------------------------------------------
W15="${T}/k15"; _bd "$W15/ok"; _bd "$W15/a"$'\t'"b/c"
_run "$W15"
_check "P15 a tab in a folder above a .beads: launches, and a warning names it" "[[ \$RCODE -eq 0 && \$(_warns) -eq 1 ]] && _has '${W15}/ok:/workspace/ok' && grep -q 'cannot pin.* tab ' <<<\"\$OUT\""

echo ""
if [[ $FAILURES -eq 0 ]]; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "${FAILURES} CHECK(S) FAILED"
exit 1

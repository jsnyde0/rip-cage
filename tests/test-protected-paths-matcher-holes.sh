#!/usr/bin/env bash
set -uo pipefail

# tests/test-protected-paths-matcher-holes.sh -- host-tier proof for rip-cage-rsh9.7
# (and the leg-(a) symlink case of rip-cage-xga3).
#
# Four matcher holes in cli/lib/protected_paths.sh:
#   H1  exact-name entries only: .env.production, .git-credentials, gh/hosts.yml,
#       .config/gcloud were uncovered. Entries may now be globs and path suffixes.
#   H2  a set RC_PROTECTED_SCAN_DEPTH cut the scan silently. Default is unbounded;
#       a cap that leaves directories unexplored now warns on stderr.
#   H3  leg (a) resolved only the mount source's dirname, so lnk -> ~/.ssh passed.
#   H4  case variants: main's rip-cage-p4ss.8 compares names case-insensitively
#       (tr-lowercase in leg (a), -iname/-ipath in leg (b)); pinned here for
#       ~/.SSH and an in-tree .ENV.
#
# Sources cli/lib/protected_paths.sh directly; no docker, no msb.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

T=$(mktemp -d /tmp/rc-pp-holes-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

export RC_PROTECTED_PATHS="${REPO_ROOT}/share/rip-cage/protected-paths"
unset RC_PROTECTED_SCAN_DEPTH
export HOME="${T}/home"
mkdir -p "$HOME"
# shellcheck source=cli/lib/protected_paths.sh
source "${REPO_ROOT}/cli/lib/protected_paths.sh"

conf() { printf 'image: rip-cage:latest\nmounts:\n%s\n' "$2" > "$1"; }
run() {  # as rc up: parse the rows once (a parse refusal stops there), then enforce
  local _r
  _out=""; _r=$(_protected_paths_conf_bind_mounts "$1" 2>"$T/err"); _rc=$?
  if [[ $_rc -eq 0 ]]; then _out=$(_protected_paths_enforce "$1" "$_r" "" 2>"$T/err"); _rc=$?; fi
  _err=$(cat "$T/err")
}
covers() { grep -qF -- "$1" <<<"$_out"; }

# --- H1: glob entries, depth 1 -----------------------------------------------
mkdir -p "$T/proj"
printf 'S\n' > "$T/proj/.env.production"
printf 'S\n' > "$T/proj/.git-credentials"
printf 'S\n' > "$T/proj/.vault-token"
printf 'ok\n' > "$T/proj/visible.txt"
printf 'T\n' > "$T/proj/.env.example"
printf 'T\n' > "$T/proj/.env.test"
printf 'S\n' > "$T/proj/.env.prod"
conf "$T/c1.yaml" "  - \"$T/proj:/w\""
run "$T/c1.yaml"
if [[ $_rc -eq 0 ]] && covers ":/w/.env.production:ro" && covers ":/w/.git-credentials:ro" \
   && covers ":/w/.vault-token:ro" && covers ":/w/.env.prod:ro" && ! covers "visible.txt" \
   && ! covers ".env.example" && ! covers ".env.test"; then
  pass "H1 .env.production/.env.prod/.git-credentials/.vault-token covered; .env.example, .env.test, visible.txt get NO cover"
else
  fail "H1 glob/new-name covers missing (rc $_rc, out: $_out, err: $_err)"
fi

# --- H1: path-suffix entries, depth 3 under a $HOME-shaped mount --------------
mkdir -p "$T/h/.config/gh" "$T/h/.config/gcloud/sub" "$T/h/other/gh"
printf 'S\n' > "$T/h/.config/gh/hosts.yml"
printf 'S\n' > "$T/h/other/gh/config.yml"
conf "$T/c2.yaml" "  - \"$T/h:/home/agent\""
run "$T/c2.yaml"
if [[ $_rc -eq 0 ]] && covers ":/home/agent/.config/gh/hosts.yml:ro" \
   && covers "--tmpfs" && covers "/home/agent/.config/gcloud" \
   && ! covers "other/gh"; then
  pass "H1 suffix entries cover gh/hosts.yml and .config/gcloud; a sibling gh/config.yml is untouched"
else
  fail "H1 suffix covers wrong (rc $_rc, out: $_out, err: $_err)"
fi

# --- H1: leg (a) honours globs and suffixes ----------------------------------
mkdir -p "$T/d"; printf 'S\n' > "$T/d/.env.staging"
conf "$T/c3.yaml" "  - \"$T/d/.env.staging:/x\""
run "$T/c3.yaml"
if [[ $_rc -ne 0 ]] && grep -q "protected path" <<< "$_err"; then
  pass "H1 direct mount of .env.staging refused (glob entry in leg (a))"
else
  fail "H1 direct glob mount not refused (rc $_rc, err: $_err)"
fi
conf "$T/c3b.yaml" "  - \"$T/h/.config/gcloud:/x\""
run "$T/c3b.yaml"
if [[ $_rc -ne 0 ]] && grep -q "protected path" <<< "$_err"; then
  pass "H1 direct mount of .config/gcloud refused (suffix entry in leg (a))"
else
  fail "H1 direct suffix mount not refused (rc $_rc, err: $_err)"
fi

# --- H2: deep .ssh is covered with no cap; warns when a cap hides it ---------
mkdir -p "$T/deep/apps/web/pkg/.ssh"
printf 'k\n' > "$T/deep/apps/web/pkg/.ssh/id_rsa"
conf "$T/c4.yaml" "  - \"$T/deep:/w\""
run "$T/c4.yaml"
if [[ $_rc -eq 0 ]] && covers "/w/apps/web/pkg/.ssh"; then
  pass "H2 .ssh at depth 4 is covered under the default (unbounded) scan"
else
  fail "H2 depth-4 .ssh not covered (rc $_rc, out: $_out, err: $_err)"
fi
RC_PROTECTED_SCAN_DEPTH=2 run "$T/c4.yaml"
if [[ $_rc -eq 0 ]] && ! covers "pkg/.ssh" && grep -q "RC_PROTECTED_SCAN_DEPTH" <<< "$_err" \
   && grep -qF "$T/deep" <<< "$_err"; then
  pass "H2 a depth cap that leaves .ssh uncovered warns on stderr, naming the mount"
else
  fail "H2 no depth warning (rc $_rc, out: $_out, err: $_err)"
fi
RC_PROTECTED_SCAN_DEPTH=9 run "$T/c4.yaml"
if [[ $_rc -eq 0 ]] && ! grep -q "RC_PROTECTED_SCAN_DEPTH" <<< "$_err"; then
  pass "H2 a cap deeper than the tree stays silent"
else
  fail "H2 spurious depth warning (err: $_err)"
fi

# --- H2: a prune: dir deeper than the cap neither errors nor warns -----------
mkdir -p "$T/pr/node_modules/a/b"
printf 'x\n' > "$T/pr/node_modules/a/b/f"
conf "$T/c4p.yaml" "  - \"$T/pr:/w\""
RC_PROTECTED_SCAN_DEPTH=1 run "$T/c4p.yaml"
if [[ $_rc -eq 0 ]] && ! grep -q "RC_PROTECTED_SCAN_DEPTH" <<< "$_err" && ! grep -qi "sed" <<< "$_err"; then
  pass "H2 a depth cut inside a prune: dir (node_modules) emits no warning and no sed error"
else
  fail "H2 prune-dir depth cut warned or errored (rc $_rc, err: $_err)"
fi

# --- H3: a source that is itself a symlink to a protected dir ---------------
mkdir -p "$T/home/.ssh" "$T/safe"
ln -s "$T/home/.ssh" "$T/lnk"
ln -s "$T/safe" "$T/oklnk"
conf "$T/c5.yaml" "  - \"$T/lnk:/x\""
run "$T/c5.yaml"
if [[ $_rc -ne 0 ]] && grep -q "protected path" <<< "$_err"; then
  pass "H3 mount of lnk -> ~/.ssh is refused"
else
  fail "H3 final-component symlink to .ssh not refused (rc $_rc, err: $_err)"
fi
conf "$T/c5b.yaml" "  - \"$T/oklnk:/x\""
run "$T/c5b.yaml"
if [[ $_rc -eq 0 ]]; then pass "H3 a symlink to an unprotected dir is not refused"
else fail "H3 false positive on a harmless symlink (err: $_err)"; fi

# --- H5 (rip-cage-mkj6): a mount source that is a symlink to a dir holding .env
mkdir -p "$T/real5"; printf 'S\n' > "$T/real5/.env"
ln -s "$T/real5" "$T/wsl5"
conf "$T/c8.yaml" "  - \"$T/wsl5:/w\""
run "$T/c8.yaml"
if { [[ $_rc -eq 0 ]] && covers ":/w/.env:ro"; } || [[ $_rc -ne 0 ]]; then
  pass "H5 a symlinked mount source holding .env is covered (or refused)"
else
  fail "H5 symlinked source .env uncovered (rc $_rc, out: $_out, err: $_err)"
fi

# --- H4: case variants (names compare case-insensitively on every host) -----
mkdir -p "$T/ci/.SSH"
conf "$T/c6.yaml" "  - \"$T/ci/.SSH:/x\""
run "$T/c6.yaml"
if [[ $_rc -ne 0 ]] && grep -q "protected path" <<< "$_err"; then
  pass "H4 a mount of .SSH is refused"
else
  fail "H4 .SSH not refused (rc $_rc, err: $_err)"
fi
# in-tree variant: .ENV is covered
mkdir -p "$T/ci2"; printf 'S\n' > "$T/ci2/.ENV"
conf "$T/c7.yaml" "  - \"$T/ci2:/w\""
run "$T/c7.yaml"
if [[ $_rc -eq 0 ]] && covers ":/w/.ENV:ro"; then pass "H4 in-tree .ENV covered"
else fail "H4 in-tree .ENV not covered (rc $_rc, out: $_out, err: $_err)"; fi

echo
echo "failures: ${FAILURES}"
[[ ${FAILURES} -eq 0 ]]

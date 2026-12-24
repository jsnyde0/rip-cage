#!/usr/bin/env bash
set -uo pipefail

# tests/test-conf-host-src-floor.sh -- host-tier proof for rip-cage-gt9j: the
# protected-paths floor reaches every msb --conf key that reads a host path,
# not only .mounts. Enumeration (msb 0.7.8, recorded on the bead): mounts[].disk,
# image (path / {bind} / {disk}), patches[].copy_file.src,
# patches[].copy_dir.src, and patch_files[] (a file of patches whose own
# copy srcs count). `scripts` carries inline bodies, never a host read.
#
# Runs the REAL rc behind the fake runtime (tests/_fake-runtime-lib.sh): every
# refusal is asserted for real and --dry-run, with NO msb call. Fixtures hold
# planted markers only -- never a real credential file.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

T=$(mktemp -d /tmp/rc-gt9j-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
LOG="${T}/calls.log"
: > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
trap 'rm -rf "$T" "$FAKE_BIN"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
export PATH="${FAKE_BIN}:${PATH}"
# rip-cage-n7kw.16.3: the stock image's descriptor, so rc knows its state dirs
# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="$T/default-boot.json"
rc_default_descriptor "$FAKE_DOCKER_BOOT_DESCRIPTOR_FILE" || exit 1
export FAKE_DOCKER_BOOT_DESCRIPTOR_FILE
unset RC_STATE_DIR RC_PYTHON3 RC_CAGE_CONF RC_PROTECTED_PATHS

mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$T/ws" "$T/conf/sub" "$T/cwd" "$T/tree" "$T/okdir"
printf '{"MARKER_gt9j":"x"}\n' > "$HOME/.claude.json"
printf 'MARKER_gt9j\n' > "$HOME/.netrc"
printf 'x\n' > "$HOME/.Claude.JSON"
printf '{"MARKER_gt9j":"x"}\n' > "$T/tree/.claude.json"
printf 'harmless\n' > "$T/ok.txt"
printf 'harmless\n' > "$T/okdir/a"
ln -s "$HOME/.claude.json" "$T/link-cj"
CJ="$HOME/.claude.json"

# mk_conf FILE [EXTRA_YAML] -- the minimal native config plus extra top-level YAML.
mk_conf() {
  local _f="$1" _extra="${2:-}" _k
  _k=$(printf '%s' "$T/ws" | tr '/.' '-')
  {
    printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$T/ws"
    printf "  - \"%s/.claude/projects/%s:/home/agent/.claude/projects/%s\"\n  - \"%s/.claude/sessions/t:/home/agent/.claude/sessions\"\n" "$HOME" "$_k" "$_k" "$HOME"
    printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
    if [[ -n "$_extra" ]]; then printf '%s\n' "$_extra"; fi
  } > "$_f"
}

OUT=''; EX=0
run_up() {
  : > "$LOG"
  OUT=$(cd "$T/cwd" && "$RC" "$@" 2>&1)
  EX=$?
}
msb_calls() { grep '^msb ' "$LOG" | grep -v '^msb --version$' | grep -v '^msb context --format json$' || true; }

# refused LABEL CONF NEEDLE... -- real and --dry-run: non-zero, one Error:
# line, needles present, no msb call.
refused() {
  local _label="$1" _conf="$2"; shift 2
  local _mode _n _needle _ok _calls
  for _mode in real dry; do
    if [[ "$_mode" == real ]]; then run_up up --conf "$_conf" "$T/ws"; else run_up up --dry-run --conf "$_conf" "$T/ws"; fi
    _ok=1
    _n=$(printf '%s\n' "$OUT" | grep -c '^Error:' || true)
    _calls=$(msb_calls)
    [[ "$EX" -ne 0 ]] || { _ok=0; echo "  exit was 0"; }
    [[ "$_n" == 1 ]] || { _ok=0; echo "  Error: lines = ${_n}, want 1"; }
    for _needle in "$@"; do
      [[ "$OUT" == *"${_needle}"* ]] || { _ok=0; echo "  missing substring: ${_needle}"; }
    done
    [[ -z "$_calls" ]] || { _ok=0; echo "  msb called: ${_calls}"; }
    if [[ "$_ok" == 1 ]]; then pass "${_label} (${_mode})"; else fail "${_label} (${_mode})"; echo "  output: ${OUT}"; fi
  done
}

allowed() { # LABEL CONF
  run_up up --dry-run --conf "$2" "$T/ws"
  if [[ "$OUT" != *"Error:"* && $EX -eq 0 ]]; then pass "$1"; else fail "$1"; echo "  exit ${EX}: ${OUT}"; fi
}

echo "=== patches copy_file / copy_dir ==="
mk_conf "$T/conf/cf.yaml" "patches:
  - copy_file:
      src: ${CJ}
      dst: /opt/cj.json"
refused "copy_file src = protected file" "$T/conf/cf.yaml" "patches[].copy_file.src" "$CJ"
mk_conf "$T/conf/cfl.yaml" "patches:
  - copy_file:
      src: ${T}/link-cj
      dst: /opt/cj.json"
refused "copy_file src = symlink to protected file" "$T/conf/cfl.yaml" "patches[].copy_file.src" ".claude.json"
mk_conf "$T/conf/cfc.yaml" "patches:
  - copy_file:
      src: ${HOME}/.Claude.JSON
      dst: /opt/cj.json"
refused "copy_file src = case variant" "$T/conf/cfc.yaml" "patches[].copy_file.src" ".claude.json"
mk_conf "$T/conf/cfr.yaml" "patches:
  - copy_file:
      src: ../home/.netrc
      dst: /opt/n"
refused "copy_file src relative to the conf dir" "$T/conf/cfr.yaml" "patches[].copy_file.src" ".netrc"
mk_conf "$T/conf/cd.yaml" "patches:
  - copy_dir:
      src: ${T}/tree
      dst: /opt/tree"
refused "copy_dir src holding a protected file" "$T/conf/cd.yaml" "patches[].copy_dir.src" ".claude.json"
mk_conf "$T/conf/cdh.yaml" "patches:
  - copy_dir:
      src: ${HOME}
      dst: /opt/home"
refused "copy_dir src = home (holds protected files)" "$T/conf/cdh.yaml" "patches[].copy_dir.src"

echo "=== patch_files (transitive) ==="
printf 'patches:\n  - copy_file:\n      src: %s\n      dst: /opt/cj.json\n' "$CJ" > "$T/conf/pf-abs.yaml"
mk_conf "$T/conf/pf1.yaml" "patch_files:
  - ${T}/conf/pf-abs.yaml"
refused "patch_files entry copying a protected file" "$T/conf/pf1.yaml" "patch_files" "$CJ"
printf 'patches:\n  - copy_file:\n      src: ../../home/.netrc\n      dst: /opt/n\n' > "$T/conf/sub/pf-rel.yaml"
mk_conf "$T/conf/pf2.yaml" "patch_files:
  - ./sub/pf-rel.yaml"
refused "patch_files relative src resolves against the patch file's dir" "$T/conf/pf2.yaml" "patch_files" ".netrc"
mk_conf "$T/conf/pf3.yaml" "patch_files:
  - ${T}/conf/does-not-exist.yaml"
refused "patch_files entry rc cannot read" "$T/conf/pf3.yaml" "patch_files" "does-not-exist.yaml"

echo "=== mounts[].disk and image ==="
mk_conf "$T/conf/dk.yaml"
yq -i ".mounts += [{\"disk\": \"${CJ}\", \"target\": \"/d\"}]" "$T/conf/dk.yaml"
refused "mounts[].disk = protected file" "$T/conf/dk.yaml" "mounts[].disk" "$CJ"
mk_conf "$T/conf/im1.yaml"
yq -i ".image = \"${T}/tree\"" "$T/conf/im1.yaml"
refused "image: host rootfs dir holding a protected file" "$T/conf/im1.yaml" "image" ".claude.json"
mk_conf "$T/conf/im2.yaml"
yq -i ".image = {\"bind\": \"${HOME}\"}" "$T/conf/im2.yaml"
refused "image.bind = home" "$T/conf/im2.yaml" "image.bind"
mk_conf "$T/conf/im3.yaml"
yq -i ".image = {\"disk\": \"${CJ}\"}" "$T/conf/im3.yaml"
refused "image.disk = protected file" "$T/conf/im3.yaml" "image.disk" "$CJ"

echo "=== F1: backslash / tab / newline in a src path (lossless extraction) ==="
# A directory whose NAME carries the character, symlinked or real, holding a
# protected file: the walk must target the real path, not a tsv-escaped one.
mkdir -p "$T/odd"
ln -s "$HOME" "$T/odd/bs\\k"
TABD="$T/odd/t"$'\t'"d"; NLD="$T/odd/n"$'\n'"d"
mkdir -p "$TABD" "$NLD"
printf '{"MARKER_gt9j":"x"}\n' > "$TABD/.claude.json"
printf '{"MARKER_gt9j":"x"}\n' > "$NLD/.claude.json"
printf 'harmless\n' > "$NLD/ok.txt"
i=0
for _d in "$T/odd/bs\\k" "$TABD" "$NLD"; do
  i=$((i + 1))
  mk_conf "$T/conf/odd${i}.yaml"
  P="$_d" yq -i '.patches = [{"copy_dir": {"src": strenv(P), "dst": "/opt/d"}}]' "$T/conf/odd${i}.yaml"
  refused "copy_dir src with backslash/tab/newline in its name (${i})" "$T/conf/odd${i}.yaml" "patches[].copy_dir.src" "contains the protected path"
done
mk_conf "$T/conf/oddm.yaml"
P="$T/odd/bs\\k" yq -i '.mounts += [strenv(P) + ":/m"]' "$T/conf/oddm.yaml"
refused "mount src with a backslash in its name refused, not walked as another path" "$T/conf/oddm.yaml" "backslash"

echo "=== F2: image '.' and '..' are host rootfs paths; bare names stay OCI refs ==="
printf '{"MARKER_gt9j":"x"}\n' > "$T/conf/.claude.json"
mk_conf "$T/conf/imd.yaml"
yq -i '.image = "."' "$T/conf/imd.yaml"
refused "image: . (the conf dir) holding a protected file" "$T/conf/imd.yaml" "image" ".claude.json"
mk_conf "$T/conf/sub/imdd.yaml"
yq -i '.image = ".."' "$T/conf/sub/imdd.yaml"
refused "image: .. holding a protected file" "$T/conf/sub/imdd.yaml" "image" ".claude.json"
mkdir -p "$T/conf/ubuntu"; printf '{"MARKER_gt9j":"x"}\n' > "$T/conf/ubuntu/.claude.json"
mk_conf "$T/conf/imb.yaml"
yq -i '.image = "ubuntu"' "$T/conf/imb.yaml"
allowed "image: bare name beside a same-named local dir stays an OCI ref (msb 0.7.8 pulls it)" "$T/conf/imb.yaml"
rm -f "$T/conf/.claude.json"

echo "=== controls: nothing protected -> allowed ==="
mk_conf "$T/conf/ok1.yaml" "patches:
  - copy_file:
      src: ${T}/ok.txt
      dst: /opt/ok
  - copy_dir:
      src: ${T}/okdir
      dst: /opt/okdir
  - text:
      path: /opt/t
      content: \"hello\"
scripts:
  hi: \"echo ${CJ}\""
allowed "ok copy_file/copy_dir, text patch, scripts body naming a protected path" "$T/conf/ok1.yaml"
printf 'patches:\n  - copy_file:\n      src: %s\n      dst: /opt/ok\n' "$T/ok.txt" > "$T/conf/pf-ok.yaml"
mk_conf "$T/conf/ok2.yaml" "patch_files:
  - ${T}/conf/pf-ok.yaml"
allowed "ok patch_files" "$T/conf/ok2.yaml"
mk_conf "$T/conf/ok3.yaml"
allowed "plain config (image: OCI ref)" "$T/conf/ok3.yaml"

echo "=== CCTOK secrets dir via copy_file; shipped template ==="
mkdir -p "$XDG_CONFIG_HOME/rip-cage/secrets"
printf 'MARKER_gt9j_token\n' > "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"
mk_conf "$T/conf/sec.yaml" "patches:
  - copy_file:
      src: ${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK
      dst: /opt/t"
refused "copy_file src = CCTOK secrets file" "$T/conf/sec.yaml" "patches[].copy_file.src" "secrets"
if (
  SCRIPT_DIR="$REPO_ROOT"
  # shellcheck source=cli/lib/protected_paths.sh
  source "${REPO_ROOT}/cli/lib/protected_paths.sh"
  _protected_paths_conf_host_src_refuse "${REPO_ROOT}/share/rip-cage/cage.yaml.template" 2>"$T/tpl.err"
); then pass "shipped template passes the host-src check"; else fail "shipped template refused"; cat "$T/tpl.err"; fi

echo "=== file: entries refuse a file so named, never a directory (rip-cage-r69f.14) ==="
# tree_conf NAME -- a config whose patches[].copy_dir.src is $T/ft/NAME.
tree_conf() {
  mkdir -p "$T/ft/$1"
  mk_conf "$T/conf/ft-$1.yaml" "patches:
  - copy_dir:
      src: ${T}/ft/$1
      dst: /opt/tree"
}
tree_conf dir; mkdir -p "$T/ft/dir/lib/credentials"; printf 'x\n' > "$T/ft/dir/lib/credentials/a.py"
allowed "copy_dir holding a directory lib/credentials/" "$T/conf/ft-dir.yaml"
tree_conf dircase; mkdir -p "$T/ft/dircase/lib/CreDentials"
allowed "copy_dir holding a mixed-case directory CreDentials/" "$T/conf/ft-dircase.yaml"
tree_conf dirlink; mkdir -p "$T/ft/dirlink/real"; ln -s real "$T/ft/dirlink/credentials"
refused "symlink credentials that ends at a directory" "$T/conf/ft-dirlink.yaml" "/ft/dirlink/credentials"

tree_conf file; printf 'MARKER\n' > "$T/ft/file/credentials"
refused "copy_dir holding a file credentials" "$T/conf/ft-file.yaml" "contains the protected path" "/ft/file/credentials"
tree_conf filecase; printf 'MARKER\n' > "$T/ft/filecase/CREDENTIALS"
refused "copy_dir holding a mixed-case file CREDENTIALS" "$T/conf/ft-filecase.yaml" "/ft/filecase/CREDENTIALS"
tree_conf nested; mkdir -p "$T/ft/nested/credentials/b"; printf 'MARKER\n' > "$T/ft/nested/credentials/b/credentials"
refused "file credentials under a directory credentials/" "$T/conf/ft-nested.yaml" "/ft/nested/credentials/b/credentials"
tree_conf inside; mkdir -p "$T/ft/inside/credentials"; printf 'MARKER\n' > "$T/ft/inside/credentials/.env"
refused "plain-entry file inside a directory credentials/" "$T/conf/ft-inside.yaml" "/ft/inside/credentials/.env"
tree_conf link; ln -s "$T/ok.txt" "$T/ft/link/credentials"
refused "symlink credentials that ends at a file" "$T/conf/ft-link.yaml" "/ft/link/credentials"
tree_conf dangle; ln -s "$T/nowhere" "$T/ft/dangle/credentials"
refused "dangling symlink credentials" "$T/conf/ft-dangle.yaml" "/ft/dangle/credentials"
tree_conf nl; _d="$T/ft/nl/n"$'\n'"d"; mkdir -p "$_d"; printf 'MARKER\n' > "$_d/credentials"
refused "file credentials below a directory with a newline in its name" "$T/conf/ft-nl.yaml" "contains the protected path"
tree_conf plaindir; mkdir -p "$T/ft/plaindir/lib/.aws"
refused "directory matched by a plain entry (.aws/)" "$T/conf/ft-plaindir.yaml" "/ft/plaindir/lib/.aws"

printf 'MARKER\n' > "$T/ft/credentials"
mk_conf "$T/conf/ft-src.yaml" "patches:
  - copy_file:
      src: ${T}/ft/credentials
      dst: /opt/c"
refused "src itself is a file credentials" "$T/conf/ft-src.yaml" "is a protected path ('file:credentials')"

echo "=== secrets directory: the shared predicate ==="
mk_conf "$T/conf/sec-eq.yaml" "patches:
  - copy_dir:
      src: ${XDG_CONFIG_HOME}/rip-cage/secrets
      dst: /opt/s"
refused "copy_dir src = the secrets directory" "$T/conf/sec-eq.yaml" "secrets directory"
mk_conf "$T/conf/sec-up.yaml" "patches:
  - copy_dir:
      src: ${XDG_CONFIG_HOME}/rip-cage
      dst: /opt/s"
refused "copy_dir src containing the secrets directory" "$T/conf/sec-up.yaml" "secrets directory"
if (
  SCRIPT_DIR="$REPO_ROOT"
  # shellcheck source=cli/lib/protected_paths.sh
  source "${REPO_ROOT}/cli/lib/protected_paths.sh"
  _mount_src_exposes_secrets_dir() { return 0; }
  _protected_paths_conf_host_src_refuse "$T/conf/ok1.yaml" 2>"$T/pred.err"
); then fail "host-src scan does not ask _mount_src_exposes_secrets_dir"; else
  if grep -q "secrets directory" "$T/pred.err"; then pass "host-src scan asks _mount_src_exposes_secrets_dir"; else fail "wrong refusal"; cat "$T/pred.err"; fi
fi

[[ $FAILURES -eq 0 ]] || { echo "$FAILURES failure(s)"; exit 1; }
echo "all passed"

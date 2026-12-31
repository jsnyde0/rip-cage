#!/usr/bin/env bash
set -uo pipefail

# tests/test-composition-inputs-outside-mounts.sh -- host-tier proof for
# rip-cage-rsh9.8 (ADR-031 D5(a): every composition input lives outside every
# cage mount, checked by FULL realpath, final symlink component included).
#
#   S   the config path is a symlink into a tree the config mounts   -> refused
#   L   the resolved protected-paths list is inside a mounted dir     -> refused
#   F   a mount whose source IS the list file                         -> refused
#   X   the operator list at $XDG_CONFIG_HOME/rip-cage/protected-paths
#       with $XDG_CONFIG_HOME mounted                                 -> refused
#   L/F/X-<list>  the same three shapes for the projection-rows and
#       agent-config-paths lists (rip-cage-3egg, 3egg.1)              -> refused
#   B1  rc build --file is a symlink into a mounted tree: absolute, relative,
#       and a chain whose middle link sits in the tree (rip-cage-r69f.12)
#                                                 -> refused before docker builds
#   B2  the same with $RC_CAGE_CONF naming another cage's config      -> refused
#   B3  rc build --file goes through a symlinked FOLDER that sits in a mounted
#       tree and points out of it: absolute, relative, and behind a safe link
#       (rip-cage-r69f.45)                                          -> refused
#   B4  link/../Dockerfile is judged where the kernel opens it      -> refused
#   B5  control: a symlinked folder outside every mount             -> built
#   K   the config path goes through a symlink that sits in a mounted tree and
#       points out of it: a folder link, a file link, a relative one, and one
#       behind a safe link (rip-cage-r69f.48)                       -> refused
#   K-<list>  the same for each of the three lists                  -> refused
#   K0  control: the same links with the tree not mounted           -> exit 0
#   C   control: every list sits outside every mount                  -> exit 0
#
#   R   write access to the folder rc runs from: the folder, its parent, a
#       folder inside it, a symlink to it (rip-cage-rsh9.8, ruled 2026-12-27)
#                                                 -> refused, naming the clone fix
#   R0  control: that folder read-only, and a second clone writable -> exit 0
#   R1  a git worktree of that folder                -> refused, same JSON code
#       control: a worktree of another clone                       -> exit 0
#
# Every `rc up` is --dry-run behind fake docker + msb PATH shims under a temp
# HOME and XDG_CONFIG_HOME.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-comp-inputs) || { echo "FAIL: cannot create a temp dir"; exit 1; }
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
{ head -n 1 "${BIN}/msb"; echo '[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }'; echo '[[ "${1:-}" == "context" ]] && { echo '"'"'{"kind":"local","source":"default"}'"'"'; exit 0; }'; tail -n +2 "${BIN}/msb"; } > "${BIN}/msb.new" && mv "${BIN}/msb.new" "${BIN}/msb" && chmod +x "${BIN}/msb"

H="${T}/home"
mkdir -p "$H/.config/rip-cage" "$H/ws" "$T/lists" "$T/proj" "$T/cfg" "$T/other"
cp "${REPO_ROOT}/share/rip-cage/protected-paths" "$T/lists/pp"

# _write_conf PATH EXTRA-MOUNT-LINE...  (the workspace mount is always there)
_write_conf() {
  local _p="$1"; shift
  {
    printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$H/ws"
    local _m; for _m in "$@"; do printf '  - "%s"\n' "$_m"; done
    printf 'network:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_p"
}

# _dry_run CONF [ENV=VAL...] -> OUT, RCODE
_dry_run() {
  local _conf="$1"; shift
  OUT=$(env HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" "$@" \
        bash "$RC" up --dry-run "$H/ws" 2>&1 </dev/null)
  RCODE=$?
}

_expect_refuse() {
  if [[ $RCODE -ne 0 ]] && grep -q '^Error:' <<<"$OUT"; then pass "$1 refused (exit ${RCODE}) with an Error line"; else fail "$1 not refused (exit ${RCODE}): $(tail -2 <<<"$OUT")"; fi
}

echo "=== S: config path is a symlink into a mounted tree ==="
printf 'placeholder\n' > "$T/proj/real.yaml"
_write_conf "$T/proj/real.yaml" "$T/proj:/proj"
ln -s "$T/proj/real.yaml" "$T/cfg/c.yaml"
_dry_run "$T/cfg/c.yaml" RC_PROTECTED_PATHS="$T/lists/pp"
_expect_refuse S

# S2's `!` also passes on a missing function, so first show it exists and accepts an outside config.
printf 'placeholder\n' > "$T/cfg/free.yaml"
# shellcheck disable=SC2016  # expanded by the inner bash
if SCRIPT_DIR="$REPO_ROOT" RC_PROTECTED_PATHS="$T/lists/pp" bash -c 'source "$SCRIPT_DIR/cli/lib/protected_paths.sh" && _protected_paths_conf_outside_mounts "$@"' _ \
    "$T/cfg/free.yaml" "$(printf '%s\t/proj\trw' "$T/proj")"; then
  pass "S2-pre _protected_paths_conf_outside_mounts accepts a config outside every mount"
else
  fail "S2-pre _protected_paths_conf_outside_mounts is missing or refused an outside config"
fi

echo "=== S2: the check itself follows a symlinked config (called directly) ==="
if (SCRIPT_DIR="$REPO_ROOT"; export RC_PROTECTED_PATHS="$T/lists/pp"; source "${REPO_ROOT}/cli/lib/protected_paths.sh"; \
    ! _protected_paths_conf_outside_mounts "$T/cfg/c.yaml" "$(printf '%s\t/proj\trw' "$T/proj")" 2>/dev/null); then
  pass "S2 _protected_paths_conf_outside_mounts refuses cfg/c.yaml -> proj/real.yaml with proj mounted"
else
  fail "S2 the check passed a config that is a symlink into a mounted tree"
fi

echo "=== L: resolved list inside a mounted dir ==="
_write_conf "$T/cfg/l.yaml" "$T/lists:/lists:ro"
_dry_run "$T/cfg/l.yaml" RC_PROTECTED_PATHS="$T/lists/pp"
_expect_refuse L

echo "=== F: a mount whose source is the list file ==="
_write_conf "$T/cfg/f.yaml" "$T/lists/pp:/pp:ro"
_dry_run "$T/cfg/f.yaml" RC_PROTECTED_PATHS="$T/lists/pp"
_expect_refuse F

echo "=== X: operator list under a mounted \$XDG_CONFIG_HOME ==="
cp "$T/lists/pp" "$H/.config/rip-cage/protected-paths"
_write_conf "$T/cfg/x.yaml" "$H/.config:/cfg"
_dry_run "$T/cfg/x.yaml"
_expect_refuse X
rm -f "$H/.config/rip-cage/protected-paths"

# rip-cage-3egg / 3egg.1: the projection-rows and agent-config-paths lists get
# the same refusal. Each case also checks the Error names the list, so a
# different refusal (an authority dir, say) cannot pass it.
cp "${REPO_ROOT}/share/rip-cage/projection-rows" "$T/lists/pr"
cp "${REPO_ROOT}/share/rip-cage/agent-config-paths" "$T/lists/acp"
_expect_refuse_naming() { # LABEL LISTNAME
  if [[ $RCODE -ne 0 ]] && grep -q "^Error:.*the $2 list this run read" <<<"$OUT"; then
    pass "$1 refused (exit ${RCODE}), naming the $2 list"
  else
    fail "$1 not refused for the $2 list (exit ${RCODE}): $(tail -2 <<<"$OUT")"
  fi
}
for _lc in "projection-rows:RC_PROJECTION_ROWS:pr" "agent-config-paths:RC_AGENT_CONFIG_PATHS:acp"; do
  IFS=: read -r _ln _lenv _lf <<<"$_lc"
  echo "=== L-${_ln}: list inside a mounted dir ==="
  _write_conf "$T/cfg/l-${_lf}.yaml" "$T/lists:/lists:ro"
  _dry_run "$T/cfg/l-${_lf}.yaml" "${_lenv}=$T/lists/${_lf}"
  _expect_refuse_naming "L-${_ln}" "$_ln"
  echo "=== F-${_ln}: a mount whose source is the list file ==="
  _write_conf "$T/cfg/f-${_lf}.yaml" "$T/lists/${_lf}:/${_lf}:ro"
  _dry_run "$T/cfg/f-${_lf}.yaml" "${_lenv}=$T/lists/${_lf}"
  _expect_refuse_naming "F-${_ln}" "$_ln"
  echo "=== X-${_ln}: the operator copy under \$XDG_CONFIG_HOME, mounted ==="
  cp "$T/lists/${_lf}" "$H/.config/rip-cage/${_ln}"
  _write_conf "$T/cfg/x-${_lf}.yaml" "$H/.config/rip-cage/${_ln}:/${_lf}:ro"
  _dry_run "$T/cfg/x-${_lf}.yaml"
  _expect_refuse_naming "X-${_ln}" "$_ln"
  rm -f "$H/.config/rip-cage/${_ln}"
done

# rip-cage-r69f.12: the Dockerfile is a composition input too. A docker that
# logs its calls. `docker info` is rc's is-docker-running check, which reads
# nothing from the Dockerfile; the refusal must come before every other call.
mkdir -p "$T/dbin" "$T/safe" "$H/.config/rip-cage/projects"
printf '#!/usr/bin/env bash\necho "docker $*" >> "%s"\n' "$T/docker.log" > "$T/dbin/docker"
chmod +x "$T/dbin/docker"
printf 'FROM scratch\n' > "$T/proj/Dockerfile"
printf 'FROM scratch\n' > "$T/safe/Real"
ln -s "$T/proj/Dockerfile" "$T/safe/abs"
ln -s ../proj/Dockerfile "$T/safe/rel"
ln -s "$T/safe/Real" "$T/proj/middle"
ln -s "$T/proj/middle" "$T/safe/chain"
_write_conf "$H/.config/rip-cage/projects/proj.yaml" "$T/proj:/proj"
_write_conf "$T/cfg/elsewhere.yaml" "$T/other:/other"
_expect_build_refuse() { # LABEL LINK [ENV=VAL...]
  local _l="$1" _f="$2"; shift 2
  : > "$T/docker.log"
  OUT=$(env -u RC_CAGE_CONF HOME="$H" XDG_CONFIG_HOME="${H}/.config" PATH="$T/dbin:${BIN}:${PATH}" "$@" \
        bash "$RC" build --file "$T/safe/$_f" 2>&1 </dev/null)
  RCODE=$?
  if [[ $RCODE -ne 0 ]] && ! grep -qvxF 'docker info' "$T/docker.log" && grep -q '^Error:.*mounts into a cage.*ADR-031 D5(a)' <<<"$OUT"; then
    pass "$_l ($_f) refused (exit ${RCODE}) before docker is asked to build"
  else
    fail "$_l ($_f) not refused (exit ${RCODE}); docker: $(tail -1 "$T/docker.log"); $(tail -1 <<<"$OUT")"
  fi
}
echo "=== B1: rc build --file is a symlink into a mounted tree ==="
for _link in abs rel chain; do _expect_build_refuse B1 "$_link"; done
echo "=== B2: the same, with RC_CAGE_CONF naming another cage's config ==="
_expect_build_refuse B2 abs RC_CAGE_CONF="$T/cfg/elsewhere.yaml"
_expect_build_refuse B2 ../proj/Dockerfile RC_CAGE_CONF="$T/cfg/elsewhere.yaml"

echo "=== B3: a symlinked folder inside a mounted tree that points out ==="
mkdir -p "$T/proj/sub"
ln -s "$T/safe" "$T/proj/dabs"
ln -s ../safe "$T/proj/drel"
ln -s "$T/proj/dabs" "$T/safe/hop"
for _link in ../proj/dabs/Real ../proj/drel/Real hop/Real; do _expect_build_refuse B3 "$_link"; done
echo "=== B4: link/.. is the target's parent, not the link's ==="
ln -s "$T/proj/sub" "$T/safe/up"
_expect_build_refuse B4 up/../Dockerfile
echo "=== B5: a symlinked folder outside every mount builds ==="
ln -s "$T/safe" "$T/other/dir"
: > "$T/docker.log"
OUT=$(env -u RC_CAGE_CONF HOME="$H" XDG_CONFIG_HOME="${H}/.config" PATH="$T/dbin:${BIN}:${PATH}" \
      bash "$RC" build --file "$T/other/dir/Real" 2>&1 </dev/null)
if grep -q "^docker build -f $T/safe/Real " "$T/docker.log"; then pass "B5 docker is asked to build the real file"; else fail "B5 not built; docker: $(tail -1 "$T/docker.log"); $(tail -1 <<<"$OUT")"; fi
rm -f "$H/.config/rip-cage/projects/proj.yaml"

echo "=== K: the config is reached through a symlink inside a mounted tree ==="
mkdir -p "$T/kreal" "$T/ktree" "$T/ksafe"
_write_conf "$T/kreal/c.yaml" "$T/ktree:/ktree"
_write_conf "$T/kreal/free.yaml" "$T/other:/other"
ln -s "$T/kreal" "$T/ktree/dir"
ln -s ../kreal "$T/ktree/drel"
ln -s "$T/kreal/c.yaml" "$T/ktree/file.yaml"
ln -s "$T/ktree/dir" "$T/ksafe/hop"
_klists=(RC_PROTECTED_PATHS="$T/lists/pp" RC_PROJECTION_ROWS="$T/lists/pr" RC_AGENT_CONFIG_PATHS="$T/lists/acp")
for _k in ktree/dir/c.yaml ktree/drel/c.yaml ktree/file.yaml ksafe/hop/c.yaml; do
  _dry_run "$T/$_k" "${_klists[@]}"
  if [[ $RCODE -ne 0 ]] && grep -q '^Error: the cage config .* is reached through the symlink .*ADR-031 D5(a)' <<<"$OUT"; then
    pass "K ($_k) refused (exit ${RCODE}), naming the link"
  else
    fail "K ($_k) not refused (exit ${RCODE}): $(tail -2 <<<"$OUT")"
  fi
done
echo "=== K-<list>: a list reached through a symlink inside a mounted tree ==="
cp "$T/lists/pp" "$T/lists/pr" "$T/lists/acp" "$T/kreal/"
for _lc in "protected-paths:RC_PROTECTED_PATHS:pp" "projection-rows:RC_PROJECTION_ROWS:pr" "agent-config-paths:RC_AGENT_CONFIG_PATHS:acp"; do
  IFS=: read -r _ln _lenv _lf <<<"$_lc"
  ln -s "$T/kreal/$_lf" "$T/ktree/$_lf"
  for _k in "ktree/dir/$_lf" "ktree/$_lf"; do
    _dry_run "$T/kreal/c.yaml" "${_klists[@]}" "${_lenv}=$T/$_k"
    _expect_refuse_naming "K-${_ln} ($_k)" "$_ln"
  done
done
echo "=== K0: the same links, with their tree not mounted ==="
_dry_run "$T/ktree/dir/free.yaml" RC_PROTECTED_PATHS="$T/ktree/pp" RC_PROJECTION_ROWS="$T/ktree/pr" RC_AGENT_CONFIG_PATHS="$T/ktree/dir/acp"
if [[ $RCODE -eq 0 ]] && ! grep -q '^Error:' <<<"$OUT"; then pass "K0 exits 0 with no Error line"; else fail "K0 wrongly refused (exit ${RCODE}): $(grep -m2 '^Error' <<<"$OUT")"; fi

echo "=== R: write access to the folder rc runs from ==="
# A copy of rc in its own folder, so its parent holds nothing else.
for _d in "$T/instparent/rip-cage" "$T/clone"; do
  mkdir -p "$_d"
  cp -R "${REPO_ROOT}/rc" "${REPO_ROOT}/cli" "${REPO_ROOT}/share" "${REPO_ROOT}/cage" "${REPO_ROOT}/VERSION" "$_d/"
done
ln -s "$T/instparent/rip-cage" "$T/other/rc-link"
_rc_save="$RC"; RC="$T/instparent/rip-cage/rc"
for _r in instparent/rip-cage instparent instparent/rip-cage/share other/rc-link; do
  _write_conf "$T/cfg/r.yaml" "$T/$_r:/src"
  _dry_run "$T/cfg/r.yaml"
  if [[ $RCODE -ne 0 ]] && grep -q '^Error:.*the folder this rc runs from.*second clone' <<<"$OUT"; then
    pass "R ($_r) refused (exit ${RCODE}), naming the second-clone fix"
  else
    fail "R ($_r) not refused (exit ${RCODE}): $(tail -2 <<<"$OUT")"
  fi
done
echo "=== R0: the same folder read-only, and a second clone writable ==="
for _r in "instparent/rip-cage:/src:ro" "clone:/src"; do
  _write_conf "$T/cfg/r.yaml" "$T/$_r"
  _dry_run "$T/cfg/r.yaml"
  if [[ $RCODE -eq 0 ]] && ! grep -q '^Error:' <<<"$OUT"; then pass "R0 ($_r) exits 0"; else fail "R0 ($_r) wrongly refused (exit ${RCODE}): $(grep -m2 '^Error' <<<"$OUT")"; fi
done
echo "=== R1: a git worktree of the folder rc runs from (rip-cage-rsh9.22) ==="
# rc mounts a worktree's main .git and .beads read-write itself.
for _r in instparent/rip-cage clone; do
  git -C "$T/$_r" init -q
  git -C "$T/$_r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
  git -C "$T/$_r" worktree add -q "$T/wt-${_r##*/}" 2>/dev/null
done
# _wt WORKTREE [FLAG...] -> OUT, RCODE
_wt() {
  local _w="$1"; shift
  printf 'image: rip-cage:latest\nmounts:\n  - "%s:/workspace"\nnetwork:\n  policy: none\n' "$_w" > "$T/cfg/w.yaml"
  OUT=$(env HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$T/cfg/w.yaml" PATH="${BIN}:${PATH}" bash "$RC" "$@" up --dry-run "$_w" 2>&1 </dev/null)
  RCODE=$?
}
_wt "$T/wt-rip-cage"
if [[ $RCODE -ne 0 ]] && grep -q '^Error:.*is a git worktree of .*the folder this rc runs from.*second clone' <<<"$OUT" && ! grep -q '^Would run' <<<"$OUT"; then
  pass "R1 refused (exit ${RCODE}), naming the second-clone fix"
else fail "R1 not refused (exit ${RCODE}): $(tail -2 <<<"$OUT")"; fi
_wt "$T/wt-rip-cage" --output json
_j=$(grep '^{' <<<"$OUT")
if [[ $RCODE -ne 0 ]] && jq -e '.code == "RC_DIR_INSIDE_MOUNT" and (.error | contains("runs from") and contains("Fix: "))' <<<"$_j" >/dev/null 2>&1; then
  pass "R1 the JSON refusal carries the code, the reason and the fix"
else fail "R1 json (exit ${RCODE}): ${_j:0:300}"; fi
_wt "$T/wt-clone"
if [[ $RCODE -eq 0 ]] && grep -qF -- ":/workspace/.git-main" <<<"$OUT"; then pass "R1 control: a worktree of another clone launches with its main .git"; else fail "R1 control (exit ${RCODE}): $(tail -2 <<<"$OUT")"; fi
RC="$_rc_save"

echo "=== C: list outside every mount ==="
_write_conf "$T/cfg/c2.yaml" "$T/other:/other"
_dry_run "$T/cfg/c2.yaml" RC_PROTECTED_PATHS="$T/lists/pp" RC_PROJECTION_ROWS="$T/lists/pr" RC_AGENT_CONFIG_PATHS="$T/lists/acp"
if [[ $RCODE -eq 0 ]] && ! grep -q '^Error:' <<<"$OUT"; then pass "C exits 0 with no Error line"; else fail "C wrongly refused (exit ${RCODE}): $(grep -m2 '^Error' <<<"$OUT")"; fi

echo
if [[ $FAILURES -gt 0 ]]; then echo "FAILED: $FAILURES check(s)"; exit 1; fi
echo "All checks passed."

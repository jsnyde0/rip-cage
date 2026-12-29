#!/usr/bin/env bash
set -uo pipefail
export BD_NO_HOOKS=1

# tests/test-config-locks.sh -- host-tier proof for rip-cage-p4ss.3 (ADR-002
# D11): the project config files that host tools run by themselves are read-only
# at the root of every read-write mount. Fake docker+msb; the in-cage proof is
# tests/test-config-locks-live.sh.
#
#   K1  every listed path that exists at the workspace root gets a ro mount, and
#       .claude is pinned over itself so it cannot be renamed away
#   K2  the same at the root of a second read-write mount; none under a ro one
#   K3  absent paths: no mount, nothing created on the host, one warning naming
#       them; a project with all of them gets no warning
#   K4  symlinks, resolving or dangling, and a folder where a file belongs: the
#       launch goes on, no mount for them, and the warning names them
#   K5  a config line of the operator's own at, or above, a listed path owns it
#   K6  .envrc keeps its one protected-paths cover; with .envrc off that list it
#       is locked instead
#   K7  a mount root that also lies inside another read-write mount is locked at
#       both guest paths, and every folder from the outer mount down to it is
#       pinned there; a listed file in a plain subfolder is not
#   K8  the list: a malformed lock line refuses; an operator copy with no lock
#       line launches unlocked and says so
#   K9  a stopped cage whose locked file is gone from the host is recreated, and
#       --no-reload refuses; one that lacks a lock the scan now wants resumes,
#       and rc up says to read it, then rc up --replace
#   K10 a second read-write line whose source is a locked path, or a folder
#       holding one, launches and is named in a warning; a line for a folder
#       inside a locked one is not
#   K11 no pin (a writable mount) lands at or under a folder locked read-only,
#       except below a line of the operator's own that opens part of it
#   K12 the same for the .git and .beads pins: a repo or a beads database inside
#       a locked folder gets no writable mount there, and nothing is created in it
#   K13 a read-only mount rc lays over part of a config line keeps that line's
#       nosuid, noexec and nodev, and never its quota

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH (rc's config reads need it)"; exit 0; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-config-locks)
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

LOCKED=(.claude/settings.json .claude/settings.local.json .mcp.json .pi .vscode .envrc .mise.toml)
_all() {  # _all DIR -- a project with every listed path
  mkdir -p "$1/.claude" "$1/.pi/extensions" "$1/.vscode"
  local _f
  for _f in .claude/settings.json .claude/settings.local.json .mcp.json .vscode/tasks.json; do echo '{}' > "$1/${_f}"; done
  echo 'export A=1' > "$1/.envrc"; echo '[tools]' > "$1/.mise.toml"
}

ENVS=()
# _run WS [EXTRA_MOUNT...] -- dry-run WS; sets OUT, RCODE, ARGV
_run() {
  local _ws="$1" _m _conf="${T}/cage.yaml"; shift
  {
    printf 'image: "rip-cage:latest"\nmounts:\n  - "%s:/workspace"\n' "$_ws"
    for _m in "$@"; do printf '  - "%s"\n' "$_m"; done
    printf 'network:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_conf"
  OUT=$(env HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" ${ENVS[@]+"${ENVS[@]}"} \
        bash "$RC" up --dry-run "$_ws" 2>&1 </dev/null)
  RCODE=$?
  ARGV=" $(grep '^Would run: msb create' <<<"$OUT") "
}
_tail() { tail -2 <<<"$OUT" | cut -c1-300; }
_has() { grep -qF -- " -v $1 " <<<"$ARGV"; }
_warned() { awk '/^Warning: this cage can write project/ {on=1; print; next} on && /^  / {print; next} {on=0}' <<<"$OUT"; }
_named() { _warned | grep -F -- "  $1: " | grep -cE -- " ${2//./\\.}( |\$)" >/dev/null; }  # _named PROJECT PATH
_check() { if eval "$2"; then pass "$1"; else fail "$1 (rc ${RCODE}: $(_tail))"; fi; }

# --- K1 ----------------------------------------------------------------------
W="${T}/k1"; _all "$W"
_run "$W"
for f in "${LOCKED[@]}"; do
  [[ "$f" == .envrc ]] && continue
  _check "K1 ${f} is read-only" "_has '${W}/${f}:/workspace/${f}:ro'"
done
_check "K1 .envrc is under its protected-paths cover" "grep -q -- '--mount-file [^ ]*:/workspace/.envrc:ro ' <<<\"\$ARGV\""
_check "K1 .claude is pinned" "_has '${W}/.claude:/workspace/.claude'"
_check "K1 nothing to warn about" "[[ \$RCODE -eq 0 && -z \"\$(_warned)\" ]]"

# --- K2 ----------------------------------------------------------------------
_all "${T}/k2rw"; _all "${T}/k2ro"
_run "$W" "${T}/k2rw:/other" "${T}/k2ro:/refs:ro"
_check "K2 a second read-write mount is locked" "_has '${T}/k2rw/.claude/settings.json:/other/.claude/settings.json:ro' && _has '${T}/k2rw/.pi:/other/.pi:ro' && _has '${T}/k2rw/.claude:/other/.claude'"
_check "K2 a read-only mount gets no lock" "[[ \$RCODE -eq 0 ]] && ! grep -qF -- ' -v ${T}/k2ro/' <<<\"\$ARGV\""
_run "$W" "${T}/k2rw:/other:nosuid,quota=9G"
_check "K2 a pin keeps the options of the config line it lies in" "[[ \$RCODE -eq 0 ]] && _has '${T}/k2rw/.claude:/other/.claude:nosuid,quota=9G' && _has '${T}/k2rw/.pi:/other/.pi:ro,nosuid'"

# --- K3 ----------------------------------------------------------------------
W3="${T}/k3"; mkdir -p "$W3/.claude"; echo '{}' > "$W3/.claude/settings.json"
# shellcheck disable=SC2034  # read inside the _check string below
BEFORE=$(find "$W3" | LC_ALL=C sort)
_run "$W3"
_check "K3 the present one is locked" "_has '${W3}/.claude/settings.json:/workspace/.claude/settings.json:ro'"
for f in .claude/settings.local.json .mcp.json .pi .vscode .envrc .mise.toml; do
  _check "K3 absent ${f}: no mount, and warned about" "! grep -qF -- ':/workspace/${f}:ro' <<<\"\$ARGV\" && _named '${W3}' '${f}'"
done
_check "K3 one warning, not naming the locked file" "[[ \$RCODE -eq 0 && \$(_warned | grep -c ^Warning) -eq 1 && \$(_warned | wc -l) -eq 2 ]] && ! _named '${W3}' .claude/settings.json"
_check "K3 nothing created on the host" "[[ \"\$(find '$W3' | LC_ALL=C sort)\" == \"\$BEFORE\" ]]"
W3B="${T}/k3b"; mkdir -p "$W3B"
_run "$W3B" "${W3}/.claude:/state"
_check "K3 a plain state mount is not warned about" "[[ \$(_warned | wc -l) -eq 2 ]] && _named '${W3B}' .mcp.json"

# --- K4 ----------------------------------------------------------------------
W4="${T}/k4"; mkdir -p "$W4/.vscode" "${T}/dot/.claude" "$W4/.mise.toml"
echo '{}' > "${T}/dot/.claude/settings.json"; echo '{}' > "${T}/dot/mcp.json"
ln -s "${T}/dot/.claude" "$W4/.claude"; ln -s ../dot/mcp.json "$W4/.mcp.json"; ln -s /nowhere/pi "$W4/.pi"
_run "$W4"
for f in .claude .mcp.json .pi .mise.toml; do
  _check "K4 ${f} (link or wrong type): launches, no mount, named" "[[ \$RCODE -eq 0 ]] && ! grep -qE -- ':/workspace/${f//./\\.}(/[^ ]*)?(:ro)? ' <<<\"\$ARGV\" && _named '${W4}' '${f}'"
done
_check "K4 the plain one beside them is still locked" "_has '${W4}/.vscode:/workspace/.vscode:ro'"

# --- K5 ----------------------------------------------------------------------
mkdir -p "${T}/mypi" "${T}/myclaude" "${T}/skills"; echo '{}' > "${T}/mymcp.json"
_run "$W" "${T}/mypi:/workspace/.pi" "${T}/mymcp.json:/workspace/.mcp.json:ro" "${T}/myclaude:/workspace/.claude"
_check "K5 the operator's own lines own .pi, .mcp.json and all of .claude" "[[ \$RCODE -eq 0 ]] && ! grep -qE -- ' ${W}/\\.(pi|mcp\\.json|claude)[:/]' <<<\"\$ARGV\" && _has '${W}/.vscode:/workspace/.vscode:ro'"
_run "$W" "${T}/skills:/workspace/.claude/skills:ro"
_check "K5 a line below .claude leaves the settings locked" "[[ \$RCODE -eq 0 ]] && _has '${W}/.claude/settings.json:/workspace/.claude/settings.json:ro'"

# --- K6 ----------------------------------------------------------------------
_run "$W"
_check "K6 .envrc is mounted once" "[[ \$(grep -oF -- ':/workspace/.envrc:ro' <<<\"\$ARGV\" | wc -l) -eq 1 ]]"
grep -vx '.envrc' "${REPO_ROOT}/share/rip-cage/protected-paths" > "${T}/pp"
ENVS=("RC_PROTECTED_PATHS=${T}/pp"); _run "$W"; ENVS=()
_check "K6 off the protected list, .envrc is locked" "_has '${W}/.envrc:/workspace/.envrc:ro'"

# --- K7 ----------------------------------------------------------------------
W7="${T}/k7"; _all "$W7/app"; mkdir -p "$W7/plain"; echo '{}' > "$W7/plain/.mcp.json"
_run "$W7" "${W7}/app:/app"
_check "K7 an inner mount root is locked at its own path and in the outer view" "_has '${W7}/app/.mcp.json:/app/.mcp.json:ro' && _has '${W7}/app/.mcp.json:/workspace/app/.mcp.json:ro' && _has '${W7}/app/.claude:/workspace/app/.claude'"
_check "K7 a plain subfolder's file is not" "[[ \$RCODE -eq 0 ]] && ! grep -qF -- '/plain/.mcp.json' <<<\"\$ARGV\""

W7D="${T}/k7deep"; _all "$W7D/a/b"
_run "$W7D" "${W7D}/a/b:/b"
_check "K7 every folder from the outer mount down to the inner root is pinned in the outer view" "[[ \$RCODE -eq 0 ]] && _has '${W7D}/a:/workspace/a' && _has '${W7D}/a/b:/workspace/a/b' && _has '${W7D}/a/b/.pi:/workspace/a/b/.pi:ro'"
W7E="${T}/k7env"; mkdir -p "$W7E/sub" "$W7E/bare"; echo 'export A=1' > "$W7E/sub/.envrc"
_run "$W7E" "${W7E}/sub:/sub" "${W7E}/bare:/bare"
_check "K7 an inner root with only a covered .envrc is pinned, one with nothing listed is not" "_has '${W7E}/sub:/workspace/sub' && ! _has '${W7E}/bare:/workspace/bare'"
mkdir -p "${T}/own"
_run "$W7D" "${W7D}/a/b:/b" "${T}/own:/workspace/a"
_check "K7 an operator line above the inner root keeps its place: no pin over it" "[[ \$RCODE -eq 0 ]] && _has '${W7D}/a/b/.pi:/b/.pi:ro' && ! grep -qF -- ':/workspace/a/b' <<<\"\$ARGV\" && ! _has '${W7D}/a:/workspace/a'"

# --- K8 ----------------------------------------------------------------------
SHIPPED="${REPO_ROOT}/share/rip-cage/agent-config-paths"
for bad in 'lock' 'lock a b' 'lock /abs' 'lock a/../b' 'lock ./a' 'lock a//b' 'lock a:b'; do
  { cat "$SHIPPED"; echo "$bad"; } > "${T}/acp"
  ENVS=("RC_AGENT_CONFIG_PATHS=${T}/acp"); _run "$W"; ENVS=()
  _check "K8 '${bad}' refuses" "[[ \$RCODE -ne 0 && -z \"\${ARGV// /}\" ]] && grep -q \"'lock'\" <<<\"\$OUT\""
done
grep -v '^lock ' "$SHIPPED" > "${T}/acp"
ENVS=("RC_AGENT_CONFIG_PATHS=${T}/acp"); _run "$W"; ENVS=()
_check "K8 a copy with no lock line launches and says so" "[[ \$RCODE -eq 0 ]] && ! _has '${W}/.mcp.json:/workspace/.mcp.json:ro' && grep -qF '${T}/acp has no lock lines' <<<\"\$OUT\""

# --- K9 ----------------------------------------------------------------------
# The drift helpers, driven on a stubbed inspect.
W9="${T}/k9"; _all "$W9"
_drift() {  # _drift FN INSPECT_JSON -- run FN with a config that mounts W9
  # shellcheck disable=SC2016  # expanded in the child
  env HOME="$H" INS="$2" FN="$1" W9="$W9" RCF="$RC" bash -c '
    source "$RCF" 2>/dev/null; set +e
    _msb_inspect_json() { printf "%s" "$INS"; }
    OUTPUT_FORMAT=""
    _UP_CONFIG_LOCKS="${W9}/.mcp.json:/workspace/.mcp.json:ro"
    "$FN" cage; echo "rc=$?"' 2>&1
}
_ins() { jq -nc --arg w "$W9" '{config:{mounts:[$ARGS.positional[] | {host:($w+"/"+.), guest:("/workspace/"+.)}]}}' --args "$@"; }
OUT=$(_drift _up_config_locks_gone "$(_ins .mcp.json .claude src/gone)"); RCODE=0
_check "K9 every locked source present: no recreate" "grep -qx rc=1 <<<\"\$OUT\""
rm "$W9/.mcp.json"
OUT=$(_drift _up_config_locks_gone "$(_ins .mcp.json .claude)")
_check "K9 a locked file gone from the host: recreate, naming it" "grep -qx rc=0 <<<\"\$OUT\" && grep -qF '${W9}/.mcp.json' <<<\"\$OUT\""
OUT=$(_drift _up_check_no_reload_locks "$(_ins .mcp.json .claude)")
_check "K9 --no-reload refuses that" "grep -qx rc=1 <<<\"\$OUT\" && grep -q '^Error: --no-reload' <<<\"\$OUT\""
OUT=$(_drift _up_report_config_locks "$(_ins .claude)")
_check "K9 a cage without a lock the scan wants: rc up --replace is named" "grep -qF '${W9}/.mcp.json' <<<\"\$OUT\" && grep -qF 'rc up --replace' <<<\"\$OUT\""
_check "K9 and it says to read them first, since the cage may have written them" "grep -qE 'the cage may have written them.*[Rr]ead them.*rc up --replace' <<<\"\$OUT\""
OUT=$(_drift _up_report_config_locks "$(_ins .mcp.json)")
_check "K9 a cage that has it: silent" "[[ \"\$OUT\" == rc=0 ]]"

# --- K10 ---------------------------------------------------------------------
_views() { awk '/^Warning: these lines of the cage config/ {on=1; print; next} on && /^  / {print; next} {on=0}' <<<"$OUT"; }
_run "$W" "${W}/.claude:/home/agent/pc" "${W}/.pi:/pi2" "${W}/.mcp.json:/tmp/m.json"
_check "K10 lines that show a locked path elsewhere launch, and are named" "[[ \$RCODE -eq 0 ]] && grep -qF '${W}/.claude at /home/agent/pc: .claude/settings.json .claude/settings.local.json' <<<\"\$(_views)\" && grep -qF '${W}/.pi at /pi2: .pi' <<<\"\$(_views)\" && grep -qF '${W}/.mcp.json at /tmp/m.json: .mcp.json' <<<\"\$(_views)\""
_check "K10 the project's own view stays locked" "_has '${W}/.pi:/workspace/.pi:ro' && _has '${W}/.claude/settings.json:/workspace/.claude/settings.json:ro'"
_run "$W" "${W}/.pi:/workspace/.pi"
_check "K10 a read-write line over the locked path itself is named" "[[ \$RCODE -eq 0 ]] && grep -qF '${W}/.pi at /workspace/.pi: .pi' <<<\"\$(_views)\""
mkdir -p "$W/.pi/factory" "$W/.claude/skills"
_run "$W" "${W}/.pi/factory:/workspace/.pi/factory" "${W}/.claude/skills:/skills" "${W}/.pi:/pi2:ro"
_check "K10 a line for a folder inside a locked one, a folder holding none, or a read-only line: silent, .pi still locked" "[[ \$RCODE -eq 0 && -z \"\$(_views)\" ]] && _has '${W}/.pi:/workspace/.pi:ro'"

# --- K11 ---------------------------------------------------------------------
W11="${T}/k11"
for d in .pi .vscode; do
  mkdir -p "$W11/$d/tool" "$W11/$d/env"
  echo '{}' > "$W11/$d/tool/.mcp.json"; echo 'export A=1' > "$W11/$d/env/.envrc"
done
_rw_at() { grep -oE -- "-v [^ ]*:$1(/[^ ]*)? " <<<"$ARGV" | grep -v ':ro $'; }  # _rw_at GUEST -- the writable mounts at or under it
for d in .pi .vscode; do
  for sub in tool env; do
    _run "$W11" "${W11}/$d/${sub}:/inner"
    _check "K11 an inner root ${d}/${sub}: ${d} stays read-only, no writable mount at or under it" "[[ \$RCODE -eq 0 ]] && _has '${W11}/$d:/workspace/$d:ro' && [[ -z \"\$(_rw_at /workspace/$d)\" ]]"
  done
done
W11B="${T}/k11b"; mkdir -p "$W11B/a/.pi/tool"; echo '{}' > "$W11B/a/.pi/tool/.mcp.json"
_run "$W11B" "${W11B}/a/.pi/tool:/tool" "${W11B}/a:/a"
_check "K11 the same when the locked folder belongs to an inner root listed later" "[[ \$RCODE -eq 0 ]] && _has '${W11B}/a/.pi:/workspace/a/.pi:ro' && _has '${W11B}/a:/workspace/a' && [[ -z \"\$(_rw_at /workspace/a/.pi)\$(_rw_at /a/.pi)\" ]]"
{ cat "$SHIPPED"; echo 'lock .pi/tool/.mcp.json'; } > "${T}/acp"
ENVS=("RC_AGENT_CONFIG_PATHS=${T}/acp"); _run "$W11"; ENVS=()
_check "K11 a listed file below a listed folder does not reopen the folder" "[[ \$RCODE -eq 0 ]] && _has '${W11}/.pi:/workspace/.pi:ro' && [[ -z \"\$(_rw_at /workspace/.pi)\" ]]"
mkdir -p "$W11/.pi/factory/x/.claude"; echo '{}' > "$W11/.pi/factory/x/.claude/settings.json"
_run "$W11" "${W11}/.pi/factory:/workspace/.pi/factory" "${W11}/.pi/factory/x:/x"
_check "K11 below the operator's own line inside a locked folder, pins stay" "[[ \$RCODE -eq 0 ]] && _has '${W11}/.pi:/workspace/.pi:ro' && ! _has '${W11}/.pi:/workspace/.pi' && _has '${W11}/.pi/factory/x:/workspace/.pi/factory/x' && _has '${W11}/.pi/factory/x/.claude:/workspace/.pi/factory/x/.claude'"

# --- K12 ---------------------------------------------------------------------
W12="${T}/k12"
for d in .pi .vscode; do
  mkdir -p "$W12/$d/tool/.beads/embeddeddolt" "$W12/$d/db/.beads/embeddeddolt"
  git -C "$W12/$d/tool" init -q
done
for d in .pi .vscode; do
  _run "$W12" "${W12}/$d/tool:/inner"
  _check "K12 a mounted repo in ${d}: no writable mount in the locked folder" "[[ \$RCODE -eq 0 ]] && _has '${W12}/$d:/workspace/$d:ro' && [[ -z \"\$(_rw_at /workspace/$d)\" ]]"
  _check "K12 a mounted repo in ${d}: its own mount keeps the .git and .beads pins" "_has '${W12}/$d/tool/.git:/inner/.git' && _has '${W12}/$d/tool/.git/config:/inner/.git/config:ro' && _has '${W12}/$d/tool/.beads:/inner/.beads'"
done
_check "K12 rc plans no new file in a locked .beads that only the locked view shows" "! grep -F 'Would create' <<<\"\$OUT\" | grep -qF '/db/.beads/'"
_run "$W12" "${W12}/.pi/tool:/workspace/.pi/tool"
_check "K12 a line of the operator's own inside the locked folder keeps the pins" "[[ \$RCODE -eq 0 ]] && _has '${W12}/.pi:/workspace/.pi:ro' && _has '${W12}/.pi/tool/.git:/workspace/.pi/tool/.git' && _has '${W12}/.pi/tool/.beads:/workspace/.pi/tool/.beads'"

# A symlink there leads out of the locked folder, to a place the cage can write.
W12b="${T}/k12b"; mkdir -p "$W12b/.pi/x" "$W12b/store/embeddeddolt" "$W12b/store/hooks"
ln -s ../../store "$W12b/.pi/x/.beads"
_run "$W12b"
_check "K12 a .beads symlink in a locked folder is refused" "[[ \$RCODE -ne 0 ]] && grep -qF '${W12b}/.pi/x/.beads is a symlink' <<<\"\$OUT\""
rm "$W12b/.pi/x/.beads"; mkdir -p "$W12b/.pi/x/.beads/embeddeddolt"
_run "$W12b"
_check "K12 a plain .beads in a locked folder launches with no mount of its own" "[[ \$RCODE -eq 0 ]] && ! _has '${W12b}/.pi/x/.beads/hooks:/workspace/.pi/x/.beads/hooks:ro' && [[ -z \"\$(_rw_at /workspace/.pi)\" ]]"
ln -s ../../../store/hooks "$W12b/.pi/x/.beads/hooks"
_run "$W12b"
_check "K12 a hooks symlink in a locked .beads is refused" "[[ \$RCODE -ne 0 ]] && grep -qF '${W12b}/.pi/x/.beads/hooks' <<<\"\$OUT\""

# --- K13 ---------------------------------------------------------------------
_run "$W" "${T}/k2rw:/other:nosuid,noexec,nodev,quota=9G"
_check "K13 a lock keeps nosuid, noexec and nodev of its config line, not its quota" "[[ \$RCODE -eq 0 ]] && _has '${T}/k2rw/.pi:/other/.pi:ro,nosuid,noexec,nodev' && _has '${T}/k2rw/.mcp.json:/other/.mcp.json:ro,nosuid,noexec,nodev'"
_check "K13 a lock on a line without them is unchanged" "_has '${W}/.pi:/workspace/.pi:ro'"

echo ""
if [[ $FAILURES -eq 0 ]]; then echo "ALL CHECKS PASSED"; exit 0; fi
echo "${FAILURES} CHECK(S) FAILED"
exit 1

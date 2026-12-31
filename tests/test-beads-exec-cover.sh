#!/usr/bin/env bash
set -uo pipefail
unset BD_NO_HOOKS

# tests/test-beads-exec-cover.sh -- host-tier proof for rip-cage-p4ss.14
# (ADR-002 D11): the files in a .beads directory that make the host's bd run a
# script are read-only in every read-write mount, present or absent. Fake
# docker+msb; the in-cage proof is tests/test-beads-exec-cover-live.sh.
#
#   E1  .beads holding only metadata.json: pin, five ro covers, and --dry-run
#       creates nothing and says "Would create"
#   E2  the pin precedes the covers inside it
#   E3  the five present (hooks with a script): covered, nothing to create
#   E4  a .env with content keeps its protected-paths cover (empty source), and
#       gets no second mount that would show the content
#   E5  a second mount's .beads is covered; one under a ro mount is not
#   E6  a nested .beads with no database is one ro mount; with one, pin+covers
#   E7  a .beads inside a hidden repo gets nothing
#   E8  the .beads rc mounts itself (redirect target) is covered, the
#       workspace's own underneath gets no line
#   E9  an empty redirect file is no redirect
#   E10 a config line mounting a .beads directly: covers, no pin
#   E11 refused: hooks as a symlink, .beads as a symlink that resolves on the
#       host; the JSON error carries the reason and the fix, not only the code
#   E12 the real path creates the missing ones empty, once, and keeps content;
#       building the argv alone creates nothing
#   E13 the BD_NO_HOOKS warning: said with the exact line when the switch is off
#       and a .beads is shared read-write (also by redirect, by worktree, and in
#       JSON mode, on stderr), or the project has none yet and is writable;
#       silent when it is on, or nothing is writable
#   E14 refused: a rw config line whose source lies inside a .beads, or spells
#       it .beads/. ; read-only is fine
#   E15 a .beads that became a symlink after the scan: nothing is created
#   E16 a launch the device ceiling refuses leaves no new file (fake msb, a
#       real rc up); the same launch below the ceiling does create them
#   E17 a .beads under a protected folder (.aws, a tmpfs) gets no mount
#   E18 a ':' in the path of a .beads refuses
#   E22 a config line below a protected folder's tmpfs keeps its covers
#   E23 a .beads symlink that dangles on the host (switch-desk's shape) is "no
#       .beads yet": launches, no cover, nothing created, and the warning; the
#       same link refuses once its target exists
#   E24 a .beads swapped for a symlink during a real launch: refused before msb
#       create, and the JSON error carries the reason and the fix
#   E19 a root .beads without a database: ro in a linked worktree, writable in
#       a --separate-git-dir repo (its .git is a file too)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH (rc's config reads need it)"; exit 0; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-beads-cover)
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

_beads() { mkdir -p "$1/.beads"; printf '{"dolt_mode":"embedded"}\n' > "$1/.beads/metadata.json"; }

GFLAGS=()
WSMODE=""  # ":ro" makes the workspace line read-only
# _run WS [EXTRA_MOUNT...] -- dry-run WS; sets OUT, RCODE, ARGV
_run() {
  local _ws="$1" _m _conf="${T}/cage.yaml"; shift
  {
    printf 'image: "rip-cage:latest"\nmounts:\n  - "%s:/workspace%s"\n' "$_ws" "$WSMODE"
    for _m in "$@"; do printf '  - "%s"\n' "$_m"; done
    printf 'network:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_conf"
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
        bash "$RC" ${GFLAGS[@]+"${GFLAGS[@]}"} up --dry-run "$_ws" 2>&1 </dev/null)
  RCODE=$?
  ARGV=" $(grep '^Would run: msb create' <<<"$OUT") "
}
_tail() { tail -2 <<<"$OUT" | cut -c1-300; }
_has() { grep -qF -- " -v $1 " <<<"$ARGV"; }
_pos() { tr ' ' '\n' <<<"$ARGV" | grep -nxF -- "$1" | head -1 | cut -d: -f1; }
_five() {  # <label> <host .beads> <guest .beads>
  local _n _miss=""
  for _n in hooks redirect .env config.yaml config.local.yaml; do
    _has "$2/${_n}:$3/${_n}:ro" || _miss+=" ${_n}"
  done
  if [[ -z "$_miss" ]]; then pass "$1"; else fail "$1 -- missing:${_miss} (rc ${RCODE}: $(_tail))"; fi
}

W="${T}/ws1"; _beads "$W"
_run "$W"
_five "E1 absent: the five are covered read-only" "$W/.beads" /workspace/.beads
if [[ "$(ls -A "$W/.beads")" == metadata.json ]] && grep -qF "Would create ${W}/.beads/hooks" <<<"$OUT"; then
  pass "E1 --dry-run created nothing and said Would create"
else
  # shellcheck disable=SC2012  # rc's own fixed file names
  fail "E1 dry-run side effects: $(ls -A "$W/.beads" | tr '\n' ' ')"
fi
P=$(_pos "$W/.beads:/workspace/.beads"); C=$(_pos "$W/.beads/hooks:/workspace/.beads/hooks:ro")
if [[ -n "$P" && -n "$C" && "$P" -lt "$C" ]]; then pass "E2 the pin precedes its covers"; else fail "E2 pin at '${P}', cover at '${C}'"; fi

W="${T}/ws3"; _beads "$W"; mkdir "$W/.beads/hooks"
echo x > "$W/.beads/hooks/on_create"
touch "$W/.beads/config.yaml" "$W/.beads/config.local.yaml" "$W/.beads/redirect" "$W/.beads/.env"
_run "$W"
if ! grep -qF "Would create ${W}/.beads" <<<"$OUT" && _has "$W/.beads/hooks:/workspace/.beads/hooks:ro"; then
  pass "E3 present: covered as they are, nothing to create"
else
  fail "E3: $(_tail)"
fi

W="${T}/ws4"; _beads "$W"; echo 'BEADS_DOLT_PASSWORD=x' > "$W/.beads/.env"
_run "$W"
_env_lines=$(grep -oE '[^ ]+:/workspace/\.beads/\.env:ro' <<<"$ARGV")
if [[ "$(grep -c . <<<"$_env_lines")" -eq 1 && "$_env_lines" != "$W/.beads/.env:"* ]]; then
  pass "E4 a .env with content keeps the one hiding cover"
else
  fail "E4 .env lines: ${_env_lines:-none}"
fi

W="${T}/ws5"; _beads "$W"; _beads "${T}/second"; _beads "${T}/third"
_run "$W" "${T}/second:/second" "${T}/third:/third:ro"
_five "E5 a second rw mount's .beads is covered" "${T}/second/.beads" /second/.beads
if grep -qF "${T}/third/.beads" <<<"$ARGV"; then fail "E5 a .beads under a ro mount got a line"; else pass "E5 a .beads under a ro mount gets none"; fi

W="${T}/ws6"; _beads "$W"; _beads "$W/sub"; _beads "$W/own"; mkdir "$W/own/.beads/embeddeddolt"
_run "$W"
if _has "$W/sub/.beads:/workspace/sub/.beads:ro" && [[ "$(tr ' ' '\n' <<<"$ARGV" | grep -cF ':/workspace/sub/.beads')" -eq 1 ]]; then
  pass "E6 nested, no database: one read-only mount"
else
  fail "E6 nested without a database: $(_tail)"
fi
_five "E6 nested with a database: covered" "$W/own/.beads" /workspace/own/.beads
if _has "$W/own/.beads:/workspace/own/.beads"; then pass "E6 nested with a database: pinned"; else fail "E6 no pin on the nested .beads with a database"; fi

W="${T}/ws7"; mkdir -p "$W/repo"; git -C "$W/repo" init -q; _beads "$W/repo"
_run "$W"
if [[ $RCODE -eq 0 ]] && grep -qF ":/workspace/repo:ro" <<<"$ARGV" && ! grep -qF "/workspace/repo/.beads" <<<"$ARGV"; then
  pass "E7 a .beads inside a hidden repo gets nothing"
else
  fail "E7 (rc ${RCODE}): $(_tail)"
fi

W="${H}/code/ws8"; mkdir -p "$W/.beads"; _beads "${H}/code/main"
printf '../main/.beads\n' > "$W/.beads/redirect"
_run "$W"
_five "E8 a redirect target rc mounts itself is covered" "${H}/code/main/.beads" /workspace/.beads
if grep -qF "$W/.beads" <<<"$ARGV"; then fail "E8 the workspace's own .beads got a line too"; else pass "E8 the workspace's own .beads gets no line"; fi

W="${T}/ws9"; _beads "$W"; touch "$W/.beads/redirect"
_run "$W"
if [[ $RCODE -eq 0 ]] && ! grep -qi 'is refused\|could not resolve' <<<"$OUT" \
    && _has "$W/.beads/redirect:/workspace/.beads/redirect:ro"; then
  pass "E9 an empty redirect is no redirect, and is covered"
else
  fail "E9 (rc ${RCODE}): $(_tail)"
fi

W="${T}/ws10"; mkdir -p "$W"; _beads "${T}/direct"
_run "$W" "${T}/direct/.beads:/data/beads"
_five "E10 a .beads mounted by its own config line is covered" "${T}/direct/.beads" /data/beads

W="${T}/ws11"; _beads "$W"; ln -s "$BIN" "$W/.beads/hooks"
_run "$W"
if [[ $RCODE -ne 0 ]] && grep -q "^Error: .*${W}/.beads/hooks" <<<"$OUT"; then
  pass "E11 a symlinked hooks refuses"
else
  fail "E11 symlinked hooks (rc ${RCODE}): $(_tail)"
fi
W="${T}/ws11b"; mkdir -p "$W"; _beads "${T}/elsewhere"; ln -s "${T}/elsewhere/.beads" "$W/.beads"
_run "$W"
if [[ $RCODE -ne 0 ]] && grep -qF "Error: ${W}/.beads is a symlink" <<<"$OUT"; then
  pass "E11 a symlinked .beads refuses"
else
  fail "E11 symlinked .beads (rc ${RCODE}): $(_tail)"
fi
# _json_refused LABEL WS TEXT... -- the one JSON object names the code, and its
# error holds every TEXT.
_json_refused() {
  local _l="$1" _j _x _miss=""; GFLAGS=(--output json); _run "$2"; GFLAGS=(); shift 2
  _j=$(grep '^{' <<<"$OUT")
  for _x in "$@"; do jq -e --arg x "$_x" '.error | contains($x)' <<<"$_j" >/dev/null 2>&1 || _miss+=" '${_x}'"; done
  if [[ $RCODE -ne 0 && -z "$_miss" && "$(jq -r .code <<<"$_j" 2>/dev/null)" == BEADS_COVER_REFUSED ]]; then
    pass "$_l"
  else
    fail "$_l (rc ${RCODE}) missing:${_miss} json: ${_j:0:300}"
  fi
}
_json_refused "E11 the JSON refusal of a symlinked .beads carries the reason and the fix" "$W" "$W/.beads is a symlink" "Fix: "
_json_refused "E11 the JSON refusal of a symlinked hooks does too" "${T}/ws11" "${T}/ws11/.beads/hooks" "Replace each with a plain one"

W="${T}/ws12"; _beads "$W"; echo 'issue-prefix: x' > "$W/.beads/config.yaml"
_real() {
  (
    unset DRY_RUN
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/cli/lib/protected_paths.sh"
    _l=$(_beads_exec_covers "$W/.beads" /g) || exit 1
    [[ -e "$W/.beads/redirect" || -n "${2:-}" ]] || : > "${T}/e12.untouched"
    _a=(); while IFS= read -r _x; do _a+=("$_x"); done <<< "$_l"
    _beads_create_missing "${_a[@]}" || exit 1
    printf '%s\n' "$_l"
  )
}
_o=$(_real 2>"${T}/e12.err"); _r=$?
if [[ $_r -eq 0 && -e "${T}/e12.untouched" && -d "$W/.beads/hooks" && -f "$W/.beads/redirect" && ! -s "$W/.beads/redirect" \
      && -f "$W/.beads/.env" && -f "$W/.beads/config.local.yaml" \
      && "$(cat "$W/.beads/config.yaml")" == 'issue-prefix: x' \
      && "$(grep -c ':ro$' <<<"$_o")" -eq 5 && "$(grep -c 'created these empty' "${T}/e12.err")" -eq 1 ]]; then
  pass "E12 the real launch creates the missing ones empty and keeps config.yaml"
else
  fail "E12 (rc ${_r}): ${_o} $(cat "${T}/e12.err")"
fi
_real >/dev/null 2>"${T}/e12b.err"
if [[ ! -s "${T}/e12b.err" ]]; then pass "E12 a second launch creates nothing"; else fail "E12 second launch: $(cat "${T}/e12b.err")"; fi

_refused() {  # <label> <text the Error line holds>
  if [[ $RCODE -ne 0 ]] && grep -qF -- "$2" <<<"$(grep '^Error: ' <<<"$OUT")"; then pass "$1"; else fail "$1 (rc ${RCODE}): $(_tail)"; fi
}
_fine() { if [[ $RCODE -eq 0 && "$ARGV" == *create* ]]; then pass "$1"; else fail "$1 (rc ${RCODE}): $(_tail)"; fi; }

_warns() { if grep -qF "could make a bd create" <<<"$OUT" && grep -qE '^ +export BD_NO_HOOKS=1$' <<<"$OUT" && grep -qF "your shell's startup file" <<<"$OUT"; then pass "$1"; else fail "$1 (rc ${RCODE}): $(_tail)"; fi; }
_quiet() { if [[ $RCODE -eq 0 ]] && ! grep -qF BD_NO_HOOKS <<<"$OUT"; then pass "$1"; else fail "$1 (rc ${RCODE}): $(_tail)"; fi; }
W="${T}/ws13"; _beads "$W"
_run "$W"; _warns "E13 switch off, .beads writable: warns with the line to add"
for _v in 0 false yes ""; do BD_NO_HOOKS="$_v" _run "$W"; _warns "E13 BD_NO_HOOKS='${_v}' is off for bd, so it warns"; done
for _v in 1 true; do BD_NO_HOOKS="$_v" _run "$W"; _quiet "E13 BD_NO_HOOKS=${_v}: silent"; done
GFLAGS=(--output json); _run "$W"; GFLAGS=()
_warns "E13 JSON mode warns too"
W="${T}/ws13n"; mkdir -p "$W"; _run "$W"; _warns "E13 a writable project with no .beads: warns"
if [[ $RCODE -eq 0 && ! -e "$W/.beads" && "$ARGV" != *.beads* ]]; then pass "E13 and it launches with nothing created or covered"; else fail "E13 no .beads (rc ${RCODE}): $(_tail)"; fi
BD_NO_HOOKS=1 _run "$W"; _quiet "E13 no .beads, switch on: silent"
WSMODE=:ro
_run "$W"; _quiet "E13 no .beads, project read-only: silent"
_run "$W" "${T}/third:/third:ro"; _quiet "E13 a .beads under a read-only mount: silent"
WSMODE=""
_run "$W" "${T}/second:/second"; _warns "E13 a second read-write mount's .beads: warns"
_run "${H}/code/ws8"; _warns "E13 a redirect: warns"
W="${H}/code/ws13m"; mkdir -p "$W"; git -C "$W" init -q; _beads "$W"; mkdir "$W/.beads/embeddeddolt"
git -C "$W" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i; git -C "$W" worktree add -q "${H}/code/ws13w" 2>/dev/null
_run "${H}/code/ws13w"; _warns "E13 a worktree of a repo with a .beads: warns"
if grep -qF "this cage can write in ${W}/.beads, " <<<"$OUT"; then pass "E13 and it names the main repo's .beads"; else fail "E13 worktree names another .beads: $(grep -F "could make a bd" <<<"$OUT" | cut -c1-300)"; fi
# rip-cage-rsh9.22: only a .beads the cage can really make, and every way it can.
_names() { if grep -qF "this cage can make its own $2, " <<<"$OUT"; then pass "$1"; else fail "$1 (rc ${RCODE}): $(grep -F 'could make a bd' <<<"$OUT" | cut -c1-300)"; fi; }
W="${T}/ws13f"; mkdir -p "$W"; : > "$W/.beads"
_run "$W"; _names "E13 .beads is a plain file, which a cage can replace: warns" "$W/.beads"
W="${T}/ws13s"; mkdir -p "$W/sub" "${T}/plain"
_sub() {  # MOUNT... -- rc up $W with these lines and no line for $W itself
  local _c="${T}/sub.yaml" _m
  { printf 'image: "rip-cage:latest"\nmounts:\n'; for _m in "$@"; do printf '  - "%s"\n' "$_m"; done
    printf 'network:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\n'; } > "$_c"
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_c" PATH="${BIN}:${PATH}" bash "$RC" up --dry-run "$W" 2>&1 </dev/null); RCODE=$?
}
_sub "$W/sub:/workspace"; _names "E13 only a subfolder is mounted: names a .beads there" "$W/sub/.beads"
_sub "$W/sub:/workspace:ro"; _quiet "E13 only a subfolder is mounted, read-only: silent"
_sub "$W:/workspace" "${T}/plain:/workspace/.beads:ro"; _quiet "E13 a read-only line over the place of the .beads: silent"
W="${T}/ws13o/in"; mkdir -p "$W"
_sub "${T}/ws13o:/workspace" "${W}:/workspace/in:ro"; _quiet "E13 the project under a deeper read-only line: silent"
mkdir -p "${T}/ws13l/.vscode"; W="${T}/ws13l/.vscode"
_sub "${T}/ws13l:/workspace"; _quiet "E13 the project is a folder rc locks: silent"

W="${T}/ws14"; _beads "$W"; mkdir "$W/.beads/hooks"
_run "$W" "$W/.beads/hooks:/hk"
_refused "E14 a rw line on .beads/hooks refuses" "mounts $W/.beads/hooks read-write"
_run "$W" "$W/.beads/.:/data"
_refused "E14 the .beads/. spelling refuses" "lies inside a .beads directory"
_run "$W" "$W/.beads/hooks:/hk:ro"
_fine "E14 the same line read-only is fine"

W="${T}/ws15"; mkdir -p "$W" "${T}/landing"; ln -s "${T}/landing" "$W/.beads"
if ( source "${REPO_ROOT}/cli/lib/protected_paths.sh"; _beads_create_missing -v "$W/.beads/hooks:/workspace/.beads/hooks:ro" ) 2>/dev/null; then
  fail "E15 a .beads swapped for a symlink was followed"
elif [[ -n "$(ls -A "${T}/landing")" ]]; then
  fail "E15 files landed behind the symlink"
else
  pass "E15 a .beads swapped for a symlink refuses and creates nothing"
fi

# _real_up WS [SWAP_WS]: rc up for real against the fake msb. It fails later (no cage
# ever runs); only what is on the host afterwards counts.
_real_up() {
  _run "$1"
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="${T}/cage.yaml" PATH="${BIN}:${PATH}" \
        SWAP_WS="${2:-}" timeout 60 bash "$RC" ${GFLAGS[@]+"${GFLAGS[@]}"} up "$1" 2>&1 </dev/null); RCODE=$?
}
cat > "${BIN}/msb" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "msb 0.8.5" ;;
  context) echo '{"kind":"local","source":"default"}' ;;
  inspect)
    # E24: runs after the mount scan; swaps the .beads of SWAP_WS for a symlink.
    if [[ -n "${SWAP_WS:-}" && ! -L "$SWAP_WS/.beads" ]]; then
      mv "$SWAP_WS/.beads" "$SWAP_WS/was"; mkdir "$SWAP_WS/landing"; ln -s landing "$SWAP_WS/.beads"
    fi
    echo "error: sandbox not found" >&2; exit 1 ;;
  create) echo "created" >> "$(dirname "$0")/create.log"; exit 1 ;;
esac
exit 0
FAKE
W="${T}/ws16"; mkdir -p "$W"; for _i in $(seq 1 25); do _beads "$W/p${_i}"; mkdir "$W/p${_i}/.beads/embeddeddolt"; done
if [[ "$(uname -sm)" == "Linux x86_64" ]]; then
  _real_up "$W"
  if [[ $RCODE -ne 0 ]] && grep -q 'past the ceiling' <<<"$OUT" && [[ -z "$(find "$W" -name redirect)" ]]; then
    pass "E16 a launch past the device ceiling leaves no new file"
  else
    fail "E16 past the ceiling (rc ${RCODE}, $(find "$W" -name redirect | wc -l) redirect files): $(_tail)"
  fi
else
  echo "SKIP: E16 past the ceiling (the ceiling is measured on Linux x86_64 only)"
fi
W="${T}/ws16b"; _beads "$W"
_real_up "$W"
if [[ -f "${BIN}/create.log" && -f "$W/.beads/redirect" && -d "$W/.beads/hooks" ]] && grep -q 'rc created these empty' <<<"$OUT"; then
  pass "E16 a launch that reaches msb create has made them"
else
  fail "E16 below the ceiling (rc ${RCODE}): $(_tail)"
fi

W="${T}/ws24"; _beads "$W"; rm -f "${BIN}/create.log"
GFLAGS=(--output json); _real_up "$W" "$W"; GFLAGS=()
if [[ $RCODE -ne 0 && ! -f "${BIN}/create.log" && -L "$W/.beads" && -z "$(ls -A "$W/landing")" ]] \
    && grep '^{' <<<"$OUT" | jq -e --arg p "$W/.beads/" '.code == "BEADS_COVER_REFUSED" and (.error | contains($p) and contains("is a symlink now") and contains("Fix: "))' >/dev/null 2>&1; then
  pass "E24 a .beads swapped during the launch refuses, and the JSON error carries the reason and the fix"
else
  fail "E24 (rc ${RCODE}): $(_tail)"
fi

W="${T}/ws17"; mkdir -p "$W"; _beads "$W/.aws"; mkdir "$W/.aws/.beads/embeddeddolt"
_run "$W"
if [[ $RCODE -eq 0 && "$ARGV" == *"--tmpfs /workspace/.aws "* && "$ARGV" != */workspace/.aws/.beads* ]]; then
  pass "E17 a .beads under a protected folder's tmpfs gets no mount"
else
  fail "E17 (rc ${RCODE}): $(_tail)"
fi

W="${T}/ws18"; mkdir -p "$W"; _beads "$W/x:y"
_run "$W"
_refused "E18 a ':' in the path refuses" "$W/x:y/.beads has ':' in its path"

W="${T}/ws19"; mkdir -p "$W"; git init -q --separate-git-dir "${T}/ws19.git" "$W"; _beads "$W"
_run "$W"
if _has "$W/.beads:/workspace/.beads" && ! _has "$W/.beads:/workspace/.beads:ro"; then pass "E19 --separate-git-dir: writable"; else fail "E19 --separate-git-dir (rc ${RCODE}): $(_tail)"; fi
if ( source "${REPO_ROOT}/cli/lib/protected_paths.sh"
     git -C "$W" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i && git -C "$W" worktree add -q "${T}/ws19wt" 2>/dev/null
     _git_is_linked_worktree "${T}/ws19wt" && ! _git_is_linked_worktree "$W" ); then
  pass "E19 a linked worktree is told apart"
else
  fail "E19 linked worktree not told apart"
fi

W="${T}/ws22"; mkdir -p "$W/.aws"; _beads "${T}/awsproj"; mkdir "${T}/awsproj/.beads/embeddeddolt"
_run "$W" "${T}/awsproj:/workspace/.aws/proj"
_five "E22 a config line below a protected folder keeps its covers" "${T}/awsproj/.beads" /workspace/.aws/proj/.beads

# E23: switch-desk's link, which resolves only inside its sandbox.
W="${T}/desk/sd1"; mkdir -p "$W"; ln -s ../home/agent/.desk-beads/.beads "$W/.beads"
_run "$W"
_fine "E23 a dangling .beads link launches"
if [[ "$ARGV" != *.beads* && "$OUT" != *" empty: the host"* ]]; then pass "E23 it gets no cover and nothing is named for creation"; else fail "E23 cover or creation: $(_tail)"; fi
_warns "E23 a dangling link: warns"
BD_NO_HOOKS=1 _run "$W"; _quiet "E23 a dangling link, switch on: silent"
rm -f "${BIN}/create.log"; _real_up "$W"
if [[ -s "${BIN}/create.log" ]] && [[ -L "$W/.beads" && ! -e "$W/.beads" && ! -e "${T}/desk/home" ]] && ! grep -q 'created these empty' <<<"$OUT"; then
  pass "E23 the real launch reaches msb create and makes nothing through the link"
else
  fail "E23 real launch (rc ${RCODE}): $(_tail)"
fi
mkdir -p "${T}/desk/home/agent/.desk-beads/.beads"
_run "$W"; _refused "E23 the same link refuses once it resolves on the host" "$W/.beads is a symlink"

echo
if [[ $FAILURES -gt 0 ]]; then echo "FAILED: $FAILURES check(s)"; exit 1; fi
echo "All checks passed."

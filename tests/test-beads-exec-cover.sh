#!/usr/bin/env bash
set -uo pipefail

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
#   E11 refused: hooks as a symlink, .beads as a symlink (JSON code too)
#   E12 the real path creates the missing ones empty, once, and keeps content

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
# _run WS [EXTRA_MOUNT...] -- dry-run WS; sets OUT, RCODE, ARGV
_run() {
  local _ws="$1" _m _conf="${T}/cage.yaml"; shift
  {
    printf 'image: "rip-cage:latest"\nmounts:\n  - "%s:/workspace"\n' "$_ws"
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
GFLAGS=(--output json)
_run "$W"
GFLAGS=()
if [[ $RCODE -ne 0 ]] && grep -q BEADS_COVER_REFUSED <<<"$OUT"; then
  pass "E11 the JSON refusal carries BEADS_COVER_REFUSED"
else
  fail "E11 JSON (rc ${RCODE}): $(_tail)"
fi

W="${T}/ws12"; _beads "$W"; echo 'issue-prefix: x' > "$W/.beads/config.yaml"
_real() {
  (
    unset DRY_RUN
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/cli/lib/protected_paths.sh"
    _beads_exec_covers "$W/.beads" /g
  )
}
_o=$(_real 2>"${T}/e12.err"); _r=$?
if [[ $_r -eq 0 && -d "$W/.beads/hooks" && -f "$W/.beads/redirect" && ! -s "$W/.beads/redirect" \
      && -f "$W/.beads/.env" && -f "$W/.beads/config.local.yaml" \
      && "$(cat "$W/.beads/config.yaml")" == 'issue-prefix: x' \
      && "$(grep -c ':ro$' <<<"$_o")" -eq 5 && "$(grep -c 'created these empty' "${T}/e12.err")" -eq 1 ]]; then
  pass "E12 the real launch creates the missing ones empty and keeps config.yaml"
else
  fail "E12 (rc ${_r}): ${_o} $(cat "${T}/e12.err")"
fi
_real >/dev/null 2>"${T}/e12b.err"
if [[ ! -s "${T}/e12b.err" ]]; then pass "E12 a second launch creates nothing"; else fail "E12 second launch: $(cat "${T}/e12b.err")"; fi

echo
if [[ $FAILURES -gt 0 ]]; then echo "FAILED: $FAILURES check(s)"; exit 1; fi
echo "All checks passed."

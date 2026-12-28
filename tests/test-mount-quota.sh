#!/usr/bin/env bash
set -uo pipefail

# tests/test-mount-quota.sh -- host-tier proof for rip-cage-p4ss.6 and
# rip-cage-u105: the shipped template bounds what a cage can add to the project,
# and the read-write mounts rc lays inside a config mount carry that line's quota
# and its nosuid, noexec and nodev (msb treats each mount on its own).
# Fake docker+msb; the in-cage proof is tests/test-mount-quota-live.sh.
#
#   Q1  the template's project row carries quota=20G
#   Q2  .git and .beads get the project's quota; the ro covers get none
#   Q3  a config without quota= gives rc's mounts none
#   Q4  a mount rc adds inside a second row follows that row, not the project's
#   Q5  a .beads inside a row with no quota gets none, though the project has one
#   Q6  nosuid beside a quota: both are passed on
#   Q8  a map-form row owns its subtree (no quota), and an odd spelling of a
#       guest path (//second/./) still matches
#   Q9  a map-form row's nosuid, noexec and nodev are passed on, false ones not,
#       and the ro covers get the same three after their ro (rip-cage-p4ss.19)
#   Q10 a string row's noexec and nodev are accepted and passed on (rip-cage-l17j)
#   Q7  a path that only shares a prefix (/workspace2) is not the project

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH (rc's config reads need it)"; exit 0; }

# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-quota)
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

# _run OPTS [EXTRA_MOUNT...] -- dry-run $W, its row ending in OPTS; sets OUT, RCODE, ARGV
_run() {
  local _opts="$1" _m _conf="${T}/cage.yaml"; shift
  {
    printf 'image: "rip-cage:latest"\nmounts:\n  - "%s:/workspace%s"\n' "$W" "$_opts"
    for _m in "$@"; do
      if [[ "$_m" == "{"* ]]; then printf '  - %s\n' "$_m"; else printf '  - "%s"\n' "$_m"; fi
    done
    printf 'network:\n  policy: none\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_conf"
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_conf" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$W" 2>&1 </dev/null)
  RCODE=$?
  ARGV=" $(grep '^Would run: msb create' <<<"$OUT") "
}
_want() {  # <label> <-v value>...: rc ran and every value is in the argv
  local _l="$1" _v _miss=""; shift
  for _v in "$@"; do grep -qF -- " -v ${_v} " <<<"$ARGV" || _miss+=" ${_v}"; done
  if [[ "$RCODE" -eq 0 && -z "$_miss" ]]; then
    pass "$_l"
  else
    fail "$_l -- missing:${_miss:- none} (rc ${RCODE}: $(tail -2 <<<"$OUT" | cut -c1-300))"
  fi
}

if grep -qF '"<ABSOLUTE_PATH_TO_YOUR_PROJECT>:/workspace:quota=20G"' "${REPO_ROOT}/share/rip-cage/cage.yaml.template"; then
  pass "Q1 the template's project row carries quota=20G"
else
  fail "Q1 no quota=20G on the template's project row"
fi

S="${T}/second"; _beads "$S"
W="${T}/ws"; _beads "$W"; git -C "$W" init -q

_run ":quota=20G"
_want "Q2 .git and .beads get the project's quota" \
  "$W/.git:/workspace/.git:quota=20G" "$W/.beads:/workspace/.beads:quota=20G" "$W/.beads/hooks:/workspace/.beads/hooks:ro"
if grep -qE ':ro[:,]quota' <<<"$ARGV"; then fail "Q2 a read-only cover got a quota"; else pass "Q2 no read-only cover got a quota"; fi

_run ""
_want "Q3 no quota in the config, none on rc's mounts" "$W/.git:/workspace/.git" "$W/.beads:/workspace/.beads"

_run ":quota=20G" "$S:/second:quota=3G" "$S:/workspace2:quota=7G"
_want "Q4 a mount inside a second row follows that row" "$S/.beads:/second/.beads:quota=3G" "$W/.beads:/workspace/.beads:quota=20G"
_want "Q7 /workspace2 is not /workspace" "$S/.beads:/workspace2/.beads:quota=7G"

_run ":quota=20G" "$S:/workspace/sub"
_want "Q5 a row with no quota inside the project keeps none" "$S/.beads:/workspace/sub/.beads" "$W/.beads:/workspace/.beads:quota=20G"

_run ":quota=20G" "{bind: $S, target: /workspace/sub}" "$S://second/./:quota=3G"
_want "Q8 a map-form row keeps none, an odd spelling matches" "$S/.beads:/workspace/sub/.beads" "$S/.beads:/second/.beads:quota=3G"

_run ":nosuid,quota=5G"
_want "Q6 nosuid beside a quota: both passed on" "$W/.git:/workspace/.git:nosuid,quota=5G"

_run "" "{bind: $S, target: /second, nosuid: true, noexec: true, nodev: true}" "{bind: $S, target: /third, nosuid: true, noexec: false}"
_want "Q9 a map-form row's restrictions reach the .beads inside it" \
  "$S/.beads:/second/.beads:nosuid,noexec,nodev" "$S/.beads/hooks:/second/.beads/hooks:ro,nosuid,noexec,nodev" \
  "$S/.beads:/third/.beads:nosuid" "$W/.beads:/workspace/.beads"

_run ":noexec,nodev" "$S:/second:rw,nodev,quota=3G"
_want "Q10 a string row's noexec and nodev are accepted and passed on" \
  "$W/.git:/workspace/.git:noexec,nodev" "$W/.beads:/workspace/.beads:noexec,nodev" "$S/.beads:/second/.beads:nodev,quota=3G"

echo
if [[ "$FAILURES" -gt 0 ]]; then echo "${FAILURES} CHECK(S) FAILED"; exit 1; fi
echo "ALL CHECKS PASSED"

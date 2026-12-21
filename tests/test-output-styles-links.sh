#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && pass || fail is the file idiom
set -uo pipefail

# tests/test-output-styles-links.sh -- rip-cage-n0ey: a symlink inside
# ~/.claude/output-styles is a broken link in the cage unless a row mounts its
# target. output-styles is an opt-in taste row, not a projection-rows piece, so
# rc up's uncovered-link scan covers it only when the config carries its row.
# Real rc behind the fake runtime (tests/_fake-runtime-lib.sh): no cage, no daemon.
#
#   O1  a config with the output-styles row: rc up names the target row for a
#       relative link (the .rc-context resolution path) and an absolute one (same path)
#   O2  a config without the row (the template's commented line): no output-styles
#       link warning and no missing-piece warning for it (it stays opt-in)
#   O3  the cage-config skill's preferences steps on a fixture HOME write the
#       target row, and rc up --dry-run then names no output-styles link

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
SKILL="${REPO_ROOT}/.claude/skills/cage-config/SKILL.md"
TEMPLATE="${REPO_ROOT}/share/rip-cage/cage.yaml.template"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

T=$(mktemp -d /tmp/rc-ostyles-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P)
LOG="${T}/calls.log"
: > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
trap '[[ -n "${KEEP:-}" ]] || rm -rf "$T" "$FAKE_BIN"' EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/home/.config"
export XDG_STATE_HOME="${T}/home/.local/state"
export PATH="${FAKE_BIN}:${PATH}"
# shellcheck source=tests/_default-descriptor.sh
source "${SCRIPT_DIR}/_default-descriptor.sh"
export FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="$T/default-boot.json"
rc_default_descriptor "$FAKE_DOCKER_BOOT_DESCRIPTOR_FILE" || exit 1
unset RC_STATE_DIR RC_CAGE_CONF RC_IMAGE RC_PROJECTION_ROWS

mkdir -p "$HOME/.claude/output-styles" "$HOME/code/dotpi/output-styles" "$HOME/code/abs-styles" "$T/ws" "$T/conf" "$T/cwd"
mkdir -p "$XDG_CONFIG_HOME/rip-cage/secrets"
printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 100))" > "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"
chmod 600 "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"
H=$(cd "$HOME" && pwd -P)

# dotpi's shape: relative links into a dotfiles repo, plus one absolute link and a plain file
echo 'cold' > "$H/code/dotpi/output-styles/cold.md"
echo 'abs' > "$H/code/abs-styles/abs.md"
echo 'plain' > "$H/.claude/output-styles/plain.md"
ln -s ../../code/dotpi/output-styles/cold.md "$H/.claude/output-styles/cold.md"
ln -s "$H/code/abs-styles/abs.md" "$H/.claude/output-styles/abs.md"

REL_ROW="  - \"$H/code/dotpi/output-styles:/home/agent/code/dotpi/output-styles:ro\""
ABS_ROW="  - \"$H/code/abs-styles:$H/code/abs-styles:ro\""

# mk_conf FILE [EXTRA_ROW...] -- a minimal native config for $T/ws.
mk_conf() {
  local _f="$1"; shift
  local _k _r
  _k=$(printf '%s' "$T/ws" | tr -c 'A-Za-z0-9' '-')
  mkdir -p "$H/.claude/projects/$_k" "$H/.claude/sessions/t"
  {
    printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$T/ws"
    printf '  - "%s/.claude/projects/%s:/home/agent/.claude/projects/%s"\n  - "%s/.claude/sessions/t:/home/agent/.claude/sessions"\n' "$H" "$_k" "$_k" "$H"
    for _r in "$@"; do printf '  - "%s"\n' "$_r"; done
    printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_f"
}

ERR=''; EX=0
# run_up ARGS... -> ERR (stderr), EX; stdout is not needed here.
run_up() {
  : > "$LOG"
  local _e
  _e=$(mktemp "$T/e.XXXXXX")
  (cd "$T/cwd" && "$RC" "$@" >/dev/null 2>"$_e")
  EX=$?
  ERR=$(cat "$_e")
  rm -f "$_e"
}

echo "=== O1: a config with the output-styles row names each link's target row ==="
mk_conf "$T/conf/o1.yaml" "$H/.claude/output-styles:/home/agent/.rc-context/output-styles:ro"
run_up up --dry-run --conf "$T/conf/o1.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" == *"${REL_ROW}  # symlink output-styles/cold.md"* ]]; then
  pass "O1a: relative link -> its .rc-context resolution path row"
else
  fail "O1a: exit=${EX} err=${ERR}"
fi
[[ "$ERR" == *"${ABS_ROW}  # symlink output-styles/abs.md"* ]] \
  && pass "O1b: absolute link -> its same-path row" || fail "O1b: err=${ERR}"
[[ "$ERR" != *"plain.md"* ]] && pass "O1c: a plain file is not named" || fail "O1c: err=${ERR}"
mk_conf "$T/conf/o1b.yaml" "$H/.claude/output-styles:/home/agent/.rc-context/output-styles:ro" \
  "${REL_ROW#  - \"}" "${ABS_ROW#  - \"}"
sed -i.bak -e 's/:ro""$/:ro"/' "$T/conf/o1b.yaml" && rm -f "$T/conf/o1b.yaml.bak"
run_up up --dry-run --conf "$T/conf/o1b.yaml" "$T/ws"
[[ "$EX" -eq 0 && "$ERR" != *"symlink output-styles/"* ]] \
  && pass "O1d: with both target rows present, no output-styles link is named" || fail "O1d: exit=${EX} err=${ERR}"

echo "=== O2: a config without the row keeps output-styles opt-in ==="
mk_conf "$T/conf/o2.yaml"
printf '%s\n' '# - "/x/.claude/output-styles:/home/agent/.rc-context/output-styles:ro"' >> "$T/conf/o2.yaml"
run_up up --dry-run --conf "$T/conf/o2.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" != *"output-styles"* ]]; then
  pass "O2: no output-styles link or missing-piece warning without the row"
else
  fail "O2: exit=${EX} err=${ERR}"
fi

echo "=== O3: the cage-config skill's preferences steps write the target rows ==="
extract_block() {
  awk -v m="<!-- skill-step:$1 -->" '$0==m{f=1;next} f&&/^```bash/{g=1;next} f&&g&&/^```/{exit} f&&g{print}' "$SKILL"
}
PREFS_STEP="$(extract_block preferences)"
LINKS_STEP="$(extract_block preferences-links)"
if [[ -z "$PREFS_STEP" || -z "$LINKS_STEP" ]]; then
  fail "O3: skill steps missing (preferences: ${#PREFS_STEP} bytes, preferences-links: ${#LINKS_STEP} bytes)"
else
  printf '{"outputStyle":"cold"}' > "$H/.claude/settings.json"
  printf 'outputStyle\n' > "$T/keys"
  mk_conf "$T/conf/o3.yaml"
  # the template's two commented taste lines, placed inside mounts: (before network:)
  grep -E '^  # - "<ABSOLUTE_PATH_TO_YOUR_HOME>/(\.claude/output-styles|\.config/rip-cage/claude-preferences\.json):' "$TEMPLATE" > "$T/taste"
  [[ "$(wc -l < "$T/taste")" -eq 2 ]] || fail "O3: the template's two taste lines not found"
  awk -v f="$T/taste" '/^network:/{while ((getline l < f) > 0) print l} {print}' "$T/conf/o3.yaml" > "$T/conf/o3.tmp" \
    && mv "$T/conf/o3.tmp" "$T/conf/o3.yaml"
  CONF="$T/conf/o3.yaml" KEYS="$T/keys" bash -c "set -euo pipefail; $PREFS_STEP" >"$T/s1.out" 2>&1; _s1=$?
  CONF="$T/conf/o3.yaml" RC="$RC" PROJECT="$T/ws" bash -c "set -euo pipefail; $LINKS_STEP" >"$T/s2.out" 2>&1; _s2=$?
  [[ "$_s1" == 0 && "$_s2" == 0 ]] && pass "O3a: both steps run clean" \
    || fail "O3a: preferences exit ${_s1}: $(cat "$T/s1.out"); links exit ${_s2}: $(cat "$T/s2.out")"
  grep -qF -- "${REL_ROW}  # symlink output-styles/cold.md" "$T/conf/o3.yaml" \
    && grep -qF -- "${ABS_ROW}  # symlink output-styles/abs.md" "$T/conf/o3.yaml" \
    && pass "O3b: the target rows are in the config" || fail "O3b: rows missing: $(grep -n 'styles' "$T/conf/o3.yaml")"
  run_up up --dry-run --conf "$T/conf/o3.yaml" "$T/ws"
  [[ "$EX" -eq 0 && "$ERR" != *"symlink output-styles/"* ]] \
    && pass "O3c: rc up --dry-run then names no output-styles link" || fail "O3c: exit=${EX} err=${ERR}"
fi

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

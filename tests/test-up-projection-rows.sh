#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && pass || fail is the file idiom; single quotes hold literal \$HOME text
set -uo pipefail

# tests/test-up-projection-rows.sh -- rip-cage-1spv: rc stops adding the
# HOME-keyed projections (skills, commands, agents, both CLAUDE.md, the pi text
# pieces) and the symlink-parent mounts; the shipped template carries them as
# config rows; rc up checks the config's rows before any msb call. Real rc
# behind the fake runtime (tests/_fake-runtime-lib.sh): no cage, no daemon.
#
#   A  a mount row whose host source is absent is REFUSED before any msb call
#      (text and --output json), naming the source and the row;
#      rows under the state dirs the image declares (tools[].state) are exempt
#   B  a host piece with no row in the config is WARNED, with the exact line
#      (resolved path); a row or a commented row silences it
#   C  a host skill/agent/commands symlink no row reaches is WARNED, with the
#      exact parent row (absolute: same path; relative: the .rc-context
#      resolution path; a HOME-wide parent narrows to the target itself)
#   D  the real create argv holds no rc-generated .rc-context or symlink-parent
#      -v row under a populated HOME, whatever the config says
#   E  the cage-config skill's two steps fill the template for this HOME, and
#      the filled config passes rc up --dry-run with no warning left
#   F  the two contradicting guards are gone; the projection functions name no agent
#   N  rip-cage-n7kw.16.2: the rows come from share/rip-cage/projection-rows (or the
#      operator copy): a data-only piece is offered; a missing or malformed list refuses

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

T=$(mktemp -d /tmp/rc-projrows-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P)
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
export FAKE_DOCKER_BOOT_DESCRIPTOR_FILE="$T/default-boot.json"
rc_default_descriptor "$FAKE_DOCKER_BOOT_DESCRIPTOR_FILE" || exit 1
unset RC_STATE_DIR RC_CAGE_CONF RC_IMAGE

mkdir -p "$HOME/.claude" "$T/ws" "$T/conf" "$T/cwd"
# the shipped template declares the CCTOK secret, so rc up wants a well-shaped token file
mkdir -p "$XDG_CONFIG_HOME/rip-cage/secrets"
printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 100))" > "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"
chmod 600 "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"

# mk_conf FILE [EXTRA_ROW...] -- a minimal native config for $T/ws.
mk_conf() {
  local _f="$1"; shift
  local _k
  _k=$(printf '%s' "$T/ws" | tr -c 'A-Za-z0-9' '-')
  {
    printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s:/workspace"\n' "$T/ws"
    printf '  - "%s/.claude/projects/%s:/home/agent/.claude/projects/%s"\n  - "%s/.claude/sessions/t:/home/agent/.claude/sessions"\n' "$HOME" "$_k" "$_k" "$HOME"
    local _r
    for _r in "$@"; do printf '  - "%s"\n' "$_r"; done
    printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$_f"
}

OUT=''; ERR=''; EX=0
# run_up ARGS... -> OUT (stdout), ERR (stderr), EX; the call log holds this run only.
run_up() {
  : > "$LOG"
  local _o _e
  _o=$(mktemp "$T/o.XXXXXX"); _e=$(mktemp "$T/e.XXXXXX")
  (cd "$T/cwd" && "$RC" "$@" >"$_o" 2>"$_e")
  EX=$?
  OUT=$(cat "$_o"); ERR=$(cat "$_e")
  rm -f "$_o" "$_e"
}
# the read-only cage-state probe is not a launch call: `msb inspect`, then
# `msb list` when inspect finds no cage (rip-cage-6s5a)
msb_calls() { grep '^msb ' "$LOG" | grep -v '^msb --version$' | grep -v '^msb context --format json$' | grep -v '^msb inspect ' | grep -v '^msb list --format json$' || true; }

# ---------------------------------------------------------------------------
echo "=== A: a mount row whose host source is absent is refused before any msb call ==="
mk_conf "$T/conf/a.yaml" "$T/nope/skills:/home/agent/.rc-context/skills:ro"
for _mode in real dry; do
  if [[ "$_mode" == dry ]]; then run_up up --dry-run --conf "$T/conf/a.yaml" "$T/ws"; else run_up up --conf "$T/conf/a.yaml" "$T/ws"; fi
  _n=$(printf '%s\n' "$ERR" | grep -c '^Error:' || true)
  if [[ "$EX" -ne 0 && "$_n" == 1 && "$ERR" == *"$T/nope/skills"* && "$ERR" == *"/home/agent/.rc-context/skills"* && -z "$(msb_calls)" ]]; then
    pass "A1 ($_mode): refused, one Error: line, names the source and the row, no msb call"
  else
    fail "A1 ($_mode): exit=${EX} errors=${_n} msb=$(msb_calls) err=${ERR}"
  fi
done
run_up --output json up --dry-run --conf "$T/conf/a.yaml" "$T/ws"
if [[ "$EX" -ne 0 && "$(printf '%s' "$OUT" | jq -r '.code' 2>/dev/null)" == "MOUNT_SOURCE_ABSENT" && "$OUT" == *"$T/nope/skills"* ]]; then
  pass "A2: --output json carries code MOUNT_SOURCE_ABSENT and the source"
else
  fail "A2: json refusal: exit=${EX} out=${OUT}"
fi
mk_conf "$T/conf/a2.yaml"
run_up up --dry-run --conf "$T/conf/a2.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" != *"Error:"* ]]; then
  pass "A3: rows under the image's declared state dirs are exempt (a minimal config passes)"
else
  fail "A3: minimal config refused: exit=${EX} err=${ERR}"
fi

# ---------------------------------------------------------------------------
# Populated HOME: one source for every piece, one absolute and one relative
# skill symlink, one agent symlink, one symlink whose parent is HOME itself, and
# pi pieces including a relative symlink (dotpi's idiom).
echo "=== populate HOME ==="
mkdir -p "$HOME/.claude/rel-src/rel-skill" "$HOME/.claude/skills/real-skill" "$HOME/.claude/commands" "$HOME/.claude/agents" \
  "$HOME/code/skill-src/abs-skill" "$HOME/code/agent-src" "$HOME/loose-skill" \
  "$HOME/.pi/agent/prompts" "$HOME/.pi/agent/roles" "$HOME/code/dotpi/skills"
echo s > "$HOME/.claude/skills/real-skill/SKILL.md"
echo s > "$HOME/code/skill-src/abs-skill/SKILL.md"
echo s > "$HOME/.claude/rel-src/rel-skill/SKILL.md"
echo s > "$HOME/loose-skill/SKILL.md"
echo s > "$HOME/code/dotpi/skills/s.md"
echo a > "$HOME/code/agent-src/linked.md"
echo c > "$HOME/.claude/commands/cmd.md"
echo a > "$HOME/.claude/agents/plain.md"
echo g > "$HOME/.claude/CLAUDE.md"
echo h > "$HOME/CLAUDE.md"
echo p > "$HOME/.pi/agent/prompts/p.md"
echo p > "$HOME/.pi/agent/roles/r.md"
echo p > "$HOME/.pi/agent/AGENTS.md"
echo p > "$HOME/.pi/agent/SYSTEM.md"
echo p > "$HOME/.pi/agent/APPEND_SYSTEM.md"
ln -s ../../code/dotpi/skills "$HOME/.pi/agent/skills"          # a relative symlink piece
echo '{}' > "$T/pi-settings.json"; ln -s "$T/pi-settings.json" "$HOME/.pi/agent/settings.json"   # a leaf rc never projects
ln -s "$HOME/code/skill-src/abs-skill" "$HOME/.claude/skills/abs-link"
ln -s ../rel-src/rel-skill "$HOME/.claude/skills/rel-link"   # resolves against the guest's .rc-context/skills/..
ln -s "$HOME/loose-skill" "$HOME/.claude/skills/loose-link"       # parent is HOME itself
ln -s "$HOME/code/agent-src/linked.md" "$HOME/.claude/agents/linked.md"
mkdir -p "$HOME/code/skill-src/abs-skill2" "$T/outside-skill"
echo s > "$HOME/code/skill-src/abs-skill2/SKILL.md"
ln -s "$HOME/code/skill-src/abs-skill2" "$HOME/.claude/skills/abs-link2"   # shares abs-link's parent
ln -s "$T/outside-skill" "$HOME/.claude/skills/outside-link"               # target outside HOME
H=$(cd "$HOME" && pwd -P)

# ---------------------------------------------------------------------------
echo "=== B: a host piece with no row is warned, with the exact line ==="
mk_conf "$T/conf/b.yaml"
run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
_b_ok=1
for _line in \
  "  - \"$H/.claude/skills:/home/agent/.rc-context/skills:ro\"" \
  "  - \"$H/.claude/commands:/home/agent/.rc-context/commands:ro\"" \
  "  - \"$H/.claude/agents:/home/agent/.rc-context/agents:ro\"" \
  "  - \"$H/.claude/CLAUDE.md:/home/agent/.rc-context/global-claude.md:ro\"" \
  "  - \"$H/CLAUDE.md:/home/agent/.rc-context/home-claude.md:ro\"" \
  "  - \"$H/code/dotpi/skills:/home/agent/.rc-context/pi-skills:ro\"" \
  "  - \"$H/.pi/agent/prompts:/home/agent/.rc-context/pi-prompts:ro\"" \
  "  - \"$H/.pi/agent/roles:/home/agent/.rc-context/pi-roles:ro\"" \
  "  - \"$H/.pi/agent/AGENTS.md:/home/agent/.rc-context/pi-AGENTS.md:ro\"" \
  "  - \"$H/.pi/agent/SYSTEM.md:/home/agent/.rc-context/pi-SYSTEM.md:ro\"" \
  "  - \"$H/.pi/agent/APPEND_SYSTEM.md:/home/agent/.rc-context/pi-APPEND_SYSTEM.md:ro\""; do
  grep -qxF -- "$_line" <<<"$ERR" || { _b_ok=0; echo "  missing line: $_line"; }
done
if [[ "$EX" -eq 0 && "$_b_ok" == 1 && "$ERR" == *"no longer adds"* && "$ERR" == *"rip-cage-1spv"* ]]; then
  pass "B1: a config with no rows is warned (exit 0), every piece named with its exact line, the change named"
else
  fail "B1: exit=${EX} ok=${_b_ok} err=${ERR}"
fi
# B2 and B3 count only in a run that listed the other pieces (B1's exit and lines).
# B2 reads offered rows and pi's own path: the config-lock warning names the
# project's .claude/settings.json, which is another file.
if [[ "$EX" -eq 0 && "$_b_ok" == 1 ]] && ! grep -qE '^  - .*settings\.json|\.pi/agent/settings\.json' <<<"$ERR"; then
  pass "B2: pi's cage-config leaf settings.json is never offered"
else
  fail "B2: pi's cage-config leaf settings.json is named, or the run listed no pieces: exit=${EX} ok=${_b_ok}"
fi
if [[ "$EX" -eq 0 && "$_b_ok" == 1 ]] && ! grep -q "auth.json" <<<"$ERR"; then
  pass "B3: auth.json is never offered"
else
  fail "B3: auth.json is named, or the run listed no pieces: exit=${EX} ok=${_b_ok}"
fi
# a row (any source that exists) at a piece's guest path silences exactly that piece
mk_conf "$T/conf/b2.yaml" "$H/.claude/skills:/home/agent/.rc-context/skills:ro"
run_up up --dry-run --conf "$T/conf/b2.yaml" "$T/ws"
if ! grep -qF ".rc-context/skills:ro\"" <<<"$ERR" && grep -qF ".rc-context/commands:ro\"" <<<"$ERR"; then
  pass "B4: a skills row silences skills only; commands is still named"
else
  fail "B4: err=${ERR}"
fi
# a COMMENTED row is a decision: the piece is off on purpose, no nag
mk_conf "$T/conf/b3.yaml"
printf '  # - "%s/.claude/commands:/home/agent/.rc-context/commands:ro"\n' "$H" >> "$T/conf/b3.yaml"
run_up up --dry-run --conf "$T/conf/b3.yaml" "$T/ws"
if [[ "$EX" -eq 0 ]] && grep -qF ".rc-context/skills:ro\"" <<<"$ERR" && ! grep -qF ".rc-context/commands:ro\"" <<<"$ERR"; then
  pass "B5: a commented-out row counts as a decision, commands is not named"
else
  fail "B5: exit=${EX} err=${ERR}"
fi
# a row that sources a SYMLINKED piece (pi's skills) is named with the resolved-path line
mk_conf "$T/conf/b4.yaml" "$H/.pi/agent/skills:/home/agent/.rc-context/pi-skills:ro"
run_up up --dry-run --conf "$T/conf/b4.yaml" "$T/ws"
if [[ "$ERR" == *"does not follow a host symlink"* ]] \
   && grep -qF "  - \"$H/code/dotpi/skills:/home/agent/.rc-context/pi-skills:ro\"  # replaces the row sourcing the symlink $H/.pi/agent/skills" <<<"$ERR"; then
  pass "B7: a row sourcing a symlinked pi piece is named with the line at its resolved path"
else
  fail "B7: err=${ERR}"
fi
# the resolved-path row is accepted silently
mk_conf "$T/conf/b5.yaml" "$H/code/dotpi/skills:/home/agent/.rc-context/pi-skills:ro"
run_up up --dry-run --conf "$T/conf/b5.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" == *"no longer adds"* && "$ERR" != *"does not follow a host symlink"* ]]; then pass "B8: the resolved-path row draws no symlink warning"; else fail "B8: exit=${EX} err=${ERR}"; fi
# an empty HOME has nothing to project and nothing to say
_h0="$T/home0"; mkdir -p "$_h0/.claude"
HOME="$_h0" XDG_CONFIG_HOME="$_h0/.config" run_up up --dry-run --conf "$T/conf/a2.yaml" "$T/ws" 2>/dev/null
if [[ "$EX" -eq 0 && "$OUT" == *"Would mount $T/ws -> /workspace"* && "$ERR" != *"no longer adds"* ]]; then pass "B6: no host piece, no warning"; else fail "B6: exit=${EX} out=${OUT} err=${ERR}"; fi

# ---------------------------------------------------------------------------
echo "=== C: a host symlink no row reaches is warned, with the exact parent row ==="
mk_conf "$T/conf/c.yaml" \
  "$H/.claude/skills:/home/agent/.rc-context/skills:ro" \
  "$H/.claude/agents:/home/agent/.rc-context/agents:ro"
run_up up --dry-run --conf "$T/conf/c.yaml" "$T/ws"
_abs="  - \"$H/code/skill-src:$H/code/skill-src:ro\"  # symlink skills/abs-link -> $H/code/skill-src/abs-skill"
_rel="  - \"$H/.claude/rel-src/rel-skill:/home/agent/.rc-context/rel-src/rel-skill:ro\"  # symlink skills/rel-link -> ../rel-src/rel-skill"
_loose="  - \"$H/loose-skill:$H/loose-skill:ro\"  # symlink skills/loose-link -> $H/loose-skill"
_agent="  - \"$H/code/agent-src:$H/code/agent-src:ro\"  # symlink agents/linked.md -> $H/code/agent-src/linked.md"
_c_ok=1
for _line in "$_abs" "$_rel" "$_loose" "$_agent"; do
  grep -qxF -- "$_line" <<<"$ERR" || { _c_ok=0; echo "  missing line: $_line"; }
done
if [[ "$EX" -eq 0 && "$_c_ok" == 1 ]]; then
  pass "C1: absolute (same-path parent), relative (.rc-context resolution path), HOME-wide (target itself) and agent links each get the exact line; exit 0"
else
  fail "C1: exit=${EX} ok=${_c_ok} err=${ERR}"
fi
if [[ "$EX" -eq 0 && "$_c_ok" == 1 ]] && ! grep -qE "^  - \"$H:" <<<"$ERR"; then
  pass "C2: no suggested row mounts HOME itself"
else
  fail "C2: a row mounts HOME wholesale, or the run suggested no rows: exit=${EX} ok=${_c_ok}"
fi
run_up --output json up --dry-run --conf "$T/conf/c.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" == *"$_rel"* ]] && printf '%s' "$OUT" | jq -e '.dry_run == true' >/dev/null 2>&1; then
  pass "C3: --output json: stdout stays one valid JSON document, the lines are on stderr, exit 0"
else
  fail "C3: json mode: exit=${EX} out=${OUT} err=${ERR}"
fi
# two links sharing a parent print ONE row; an outside-HOME target is flagged
if [[ "$(printf '%s\n' "$ERR" | grep -cF "  - \"$H/code/skill-src:$H/code/skill-src:ro\"")" == 1 ]]; then
  pass "C7: two links sharing a parent produce exactly one row (dedup)"
else
  fail "C7: err=${ERR}"
fi
if grep -qF "symlink skills/outside-link -> $T/outside-skill (outside \$HOME: add it only if you mean to)" <<<"$ERR"; then
  pass "C8: a target outside HOME is named and flagged, never silently dropped"
else
  fail "C8: err=${ERR}"
fi
# adding the printed rows silences the warning
mk_conf "$T/conf/c2.yaml" \
  "$H/.claude/skills:/home/agent/.rc-context/skills:ro" \
  "$H/.claude/agents:/home/agent/.rc-context/agents:ro" \
  "$H/code/skill-src:$H/code/skill-src:ro" \
  "$H/.claude/rel-src/rel-skill:/home/agent/.rc-context/rel-src/rel-skill:ro" \
  "$H/loose-skill:$H/loose-skill:ro" \
  "$H/code/agent-src:$H/code/agent-src:ro"
run_up up --dry-run --conf "$T/conf/c2.yaml" "$T/ws"
_err_inside=$(printf '%s\n' "$ERR" | grep -vF 'outside $HOME')
if [[ "$EX" -eq 0 && "$ERR" == *"symlink skills/outside-link"* && "$_err_inside" != *"symlink skills/"* && "$_err_inside" != *"symlink agents/"* ]]; then pass "C4: with the printed rows added, no symlink is reported"; else fail "C4: exit=${EX} err=${ERR}"; fi
# a relative link covered by a row at the WRONG guest path is still reported
mk_conf "$T/conf/c3.yaml" \
  "$H/.claude/skills:/home/agent/.rc-context/skills:ro" \
  "$H/.claude/rel-src/rel-skill:$H/.claude/rel-src/rel-skill:ro"
run_up up --dry-run --conf "$T/conf/c3.yaml" "$T/ws"
if [[ "$ERR" == *"symlink skills/rel-link"* ]]; then pass "C5: a same-path row does not cover a relative link (the guest resolves it under .rc-context)"; else fail "C5: err=${ERR}"; fi
# a broken symlink is named, no line suggested for it
ln -s "$T/does-not-exist" "$HOME/.claude/skills/broken-link"
run_up up --dry-run --conf "$T/conf/c2.yaml" "$T/ws"
if [[ "$ERR" == *"broken-link"* && "$ERR" == *"broken"* ]]; then pass "C6: a broken symlink is named as broken"; else fail "C6: err=${ERR}"; fi
rm -f "$HOME/.claude/skills/broken-link"

# ---------------------------------------------------------------------------
echo "=== D: the real create argv holds no rc-generated projection or symlink-parent -v row ==="
mk_conf "$T/conf/d.yaml"
: > "$LOG"
(cd "$T/cwd" && "$RC" --output json up --conf "$T/conf/d.yaml" "$T/ws" >/dev/null 2>&1)
# the fake runtime records calls; the create argv is in the log
if grep -q '^msb create' "$LOG"; then
  _create=$(grep '^msb create' "$LOG")
  if [[ "$_create" != *".rc-context"* && "$_create" != *"$H/code/skill-src"* && "$_create" != *"$H/code/agent-src"* && "$_create" != *"$H/.claude/skills"* && "$_create" != *"$H/.pi/agent"* && "$_create" != *"$H/CLAUDE.md"* ]]; then
    pass "D1: msb create's argv carries no .rc-context row, no symlink parent, no host skills/pi/CLAUDE.md path"
  else
    fail "D1: rc still adds a projection: ${_create}"
  fi
else
  fail "D1: no msb create recorded: $(cat "$LOG")"
fi

# ---------------------------------------------------------------------------
echo "=== E: the cage-config skill's steps fill the template for this HOME ==="
extract_block() {
  awk -v m="<!-- skill-step:$1 -->" '$0==m{f=1;next} f&&/^```bash/{g=1;next} f&&g&&/^```/{exit} f&&g{print}' "$SKILL"
}
STEP1="$(extract_block projections)"
STEP2="$(extract_block symlink-parents)"
if [[ -z "$STEP1" || -z "$STEP2" ]]; then
  fail "E0: skill steps missing (projections: ${#STEP1} bytes, symlink-parents: ${#STEP2} bytes)"
else
  cp "$TEMPLATE" "$T/conf/e.yaml"
  # fill the template's own placeholders the way the skill's earlier sections do
  _key=$(printf '%s' "$T/ws" | tr -c 'A-Za-z0-9' '-')
  sed -i.bak -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#$T/ws#" -e "s#<HOST_PROJECT_KEY>#${_key}#g" -e "s#<PI_PROJECT_KEY>#--pi-key--#g" -e "s#<CAGE-NAME>#t#g" "$T/conf/e.yaml"
  # the three env-prefixed lines (home placeholder) that are live in the template
  sed -i.bak -e "/^  - \"<ABSOLUTE_PATH_TO_YOUR_HOME>/s#<ABSOLUTE_PATH_TO_YOUR_HOME>#$H#" "$T/conf/e.yaml"
  rm -f "$T/conf/e.yaml.bak"
  mkdir -p "$H/.claude/projects/${_key}" "$H/.claude/sessions/t" "$H/.pi/agent/sessions/--pi-key--"
  CONF="$T/conf/e.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" >"$T/step1.out" 2>&1; _s1=$?
  if [[ "$_s1" == 0 ]]; then pass "E1: step 1 (projections) runs clean on the fixture HOME"; else fail "E1: step 1 exit ${_s1}: $(cat "$T/step1.out")"; fi
  _e_ok=1
  for _row in \
    "$H/.claude/skills:/home/agent/.rc-context/skills:ro" \
    "$H/.claude/commands:/home/agent/.rc-context/commands:ro" \
    "$H/.claude/agents:/home/agent/.rc-context/agents:ro" \
    "$H/.claude/CLAUDE.md:/home/agent/.rc-context/global-claude.md:ro" \
    "$H/CLAUDE.md:/home/agent/.rc-context/home-claude.md:ro" \
    "$H/code/dotpi/skills:/home/agent/.rc-context/pi-skills:ro" \
    "$H/.pi/agent/prompts:/home/agent/.rc-context/pi-prompts:ro" \
    "$H/.pi/agent/roles:/home/agent/.rc-context/pi-roles:ro" \
    "$H/.pi/agent/AGENTS.md:/home/agent/.rc-context/pi-AGENTS.md:ro" \
    "$H/.pi/agent/SYSTEM.md:/home/agent/.rc-context/pi-SYSTEM.md:ro" \
    "$H/.pi/agent/APPEND_SYSTEM.md:/home/agent/.rc-context/pi-APPEND_SYSTEM.md:ro"; do
    grep -qxF -- "  - \"$_row\"" "$T/conf/e.yaml" || { _e_ok=0; echo "  missing live row: $_row"; }
  done
  [[ "$_e_ok" == 1 ]] && pass "E2: every piece with a host source is a live row (the symlinked pi skills piece at its resolved path)" || fail "E2: rows missing"
  # a piece with no host source stays commented
  _h1="$T/home-bare"; mkdir -p "$_h1/.claude/skills"
  cp "$TEMPLATE" "$T/conf/e2.yaml"
  HOME="$_h1" CONF="$T/conf/e2.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" >"$T/step1b.out" 2>&1
  if grep -qE '^  - ".*/\.claude/skills:/home/agent/\.rc-context/skills:ro"' "$T/conf/e2.yaml" \
     && ! grep -qE '^  - ".*\.rc-context/(commands|agents|global-claude\.md|home-claude\.md|pi-[A-Za-z_.]+):ro"' "$T/conf/e2.yaml" \
     && grep -qE '^  # - ".*\.rc-context/commands:ro"' "$T/conf/e2.yaml"; then
    pass "E3: only the piece whose host source exists is uncommented"
  else
    fail "E3: bare HOME rows wrong: $(grep -n 'rc-context' "$T/conf/e2.yaml")"
  fi
  # step 1 alone leaves the symlink parents; step 2 adds them from rc up's own output
  run_up up --dry-run --conf "$T/conf/e.yaml" "$T/ws"
  if [[ "$ERR" == *"symlink skills/rel-link"* && "$ERR" != *"no longer adds"* ]]; then
    pass "E4: after step 1 no piece is missing, the symlink parents are still named"
  else
    fail "E4: exit=${EX} err=${ERR}"
  fi
  CONF="$T/conf/e.yaml" RC="$RC" PROJECT="$T/ws" bash -c "set -euo pipefail; $STEP2" >"$T/step2.out" 2>&1; _s2=$?
  if [[ "$_s2" == 0 ]]; then pass "E5: step 2 (symlink-parents) runs clean"; else fail "E5: step 2 exit ${_s2}: $(cat "$T/step2.out")"; fi
  grep -qF "  - \"$H/.claude/rel-src/rel-skill:/home/agent/.rc-context/rel-src/rel-skill:ro\"" "$T/conf/e.yaml" \
    && grep -qF "  - \"$H/code/skill-src:$H/code/skill-src:ro\"" "$T/conf/e.yaml" \
    && pass "E6: the parent rows were written (absolute: same path; relative: the .rc-context resolution path)" \
    || fail "E6: parent rows missing: $(grep -n 'rc-src\|skill-src' "$T/conf/e.yaml")"
  run_up up --dry-run --conf "$T/conf/e.yaml" "$T/ws"
  _err_inside=$(printf '%s\n' "$ERR" | grep -vF 'outside $HOME')
  if [[ "$EX" -eq 0 && "$ERR" != *"no longer adds"* && "$_err_inside" != *"symlink skills/"* && "$_err_inside" != *"symlink agents/"* && "$ERR" != *"Error:"* ]]; then
    pass "E7: the filled config passes rc up --dry-run with no projection or symlink warning"
  else
    fail "E7: exit=${EX} err=${ERR}"
  fi
  # the outside-HOME link was named, not appended
  if grep -qF "outside-skill" "$T/conf/e.yaml"; then fail "E7b: step 2 appended an outside-HOME target"; else pass "E7b: step 2 never appends a target outside HOME"; fi
  # a HOME with no piece at all leaves the config byte-identical (an empty map must not empty the file)
  _h2="$T/home-none"; mkdir -p "$_h2"; cp "$TEMPLATE" "$T/conf/e3.yaml"; cp "$T/conf/e3.yaml" "$T/conf/e3.before"
  _o3=$(HOME="$_h2" CONF="$T/conf/e3.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" 2>&1); _s3=$?
  if [[ "$_s3" == 0 && "$_o3" == *"pieces uncommented (0)"* ]] && cmp -s "$T/conf/e3.yaml" "$T/conf/e3.before"; then pass "E3b: step 1 on a HOME with no piece leaves the config byte-identical"; else fail "E3b: exit=${_s3} out=${_o3}, or config changed or emptied ($(wc -l < "$T/conf/e3.yaml") lines)"; fi
  # running step 2 again adds nothing
  cp "$T/conf/e.yaml" "$T/conf/e.before"; _before=$(wc -l < "$T/conf/e.yaml")
  _o8=$(CONF="$T/conf/e.yaml" RC="$RC" PROJECT="$T/ws" bash -c "set -euo pipefail; $STEP2" 2>&1); _s8=$?
  [[ "$_s8" == 0 && "$_o8" == *"symlink rows appended: 0"* && "$(wc -l < "$T/conf/e.yaml")" == "$_before" ]] && pass "E8: step 2 is idempotent" || fail "E8: second step 2 run: exit=${_s8} out=${_o8} diff=$(diff "$T/conf/e.before" "$T/conf/e.yaml")"
fi

# ---------------------------------------------------------------------------
# QA fold-in (rip-cage-1spv): a second, adversarial HOME. Each case below is a
# finding of the non-author break-it pass.
HOME_SAVE="$HOME"; XDG_SAVE="$XDG_CONFIG_HOME"
Q="$T/qhome"; mkdir -p "$Q"; Q=$(cd "$Q" && pwd -P)
export HOME="$Q" XDG_CONFIG_HOME="$Q/.config"
mkdir -p "$XDG_CONFIG_HOME/rip-cage/secrets" "$Q/.claude/skills" "$Q/.claude/commands" "$Q/.claude/agents" \
  "$Q/.claude/myskill" "$Q/.claude/projects/otherkey" "$Q/.pi/agent/pisk" "$Q/.pi/agent/skills" "$Q/.pi/agent/prompts" "$Q/.pi/agent/roles" \
  "$Q/code/p" "$Q/.config/x" "$Q/code/pi-src" "$Q/ext/chain2" "$Q/ext/co:lon/s" "$T/ws/nested/skills/hs" "$Q/ext/ok-skill"
echo s > "$Q/.claude/myskill/SKILL.md"; echo s > "$Q/code/p/SKILL.md"; echo s > "$Q/.config/x/SKILL.md"; echo s > "$Q/.pi/agent/pisk/SKILL.md"
echo s > "$Q/ext/co:lon/s/SKILL.md"; echo s > "$Q/ext/chain2/final"; echo s > "$T/ws/nested/skills/hs/SKILL.md"; echo s > "$Q/ext/ok-skill/SKILL.md"
echo '{"fake":"cred"}' > "$Q/.pi/agent/auth.json"; echo s > "$Q/code/pi-src/pp.md"; mkdir -p "$Q/code/pi-src/psk"; echo s > "$Q/code/pi-src/psk/SKILL.md"
printf 'sk-ant-oat01-%s' "$(printf 'x%.0s' $(seq 1 100))" > "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"; chmod 600 "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK"
git init -q "$T/ws/nested" 2>/dev/null
ln -s "$Q/.pi/agent/pisk" "$Q/.claude/skills/l-pisk"
ln -s "$Q/.claude/myskill" "$Q/.claude/skills/l-cl"
ln -s "$Q/code/p" "$Q/.claude/skills/l-code"
ln -s "$Q/.config/x" "$Q/.claude/skills/l-cfg"
ln -s "$Q/.pi/agent/auth.json" "$Q/.claude/skills/l-auth"
ln -s "$Q/.claude/projects/otherkey" "$Q/.claude/skills/l-proj"
ln -s "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK" "$Q/.claude/skills/l-tok"
ln -s "$Q/ext/chain2/final" "$Q/ext/hop1"; ln -s "$Q/ext/hop1" "$Q/.claude/skills/l-chain"
ln -s "$Q/ext/co:lon/s" "$Q/.claude/skills/l-colon"
ln -s "$T/ws/nested/skills/hs" "$Q/.claude/skills/l-hid"
ln -s "$Q/code/pi-src/psk" "$Q/.pi/agent/skills/pi-inner"
ln -s "$Q/code/pi-src/pp.md" "$Q/.pi/agent/prompts/pi-pp.md"
echo a > "$Q/.pi/agent/AGENTS.md"
mk_conf "$T/conf/g.yaml" \
  "$Q/.claude/skills:/home/agent/.rc-context/skills:ro" \
  "$Q/.pi/agent/skills:/home/agent/.rc-context/pi-skills:ro" \
  "$Q/.pi/agent/prompts:/home/agent/.rc-context/pi-prompts:ro" \
  "$Q/.pi/agent/roles:/home/agent/.rc-context/pi-roles:ro" \
  "$Q/.pi/agent/AGENTS.md:/home/agent/.rc-context/pi-AGENTS.md:ro" \
  "$Q/.claude/commands:/home/agent/.rc-context/commands:ro" \
  "$Q/.claude/agents:/home/agent/.rc-context/agents:ro"
echo "=== G: QA fold-in -- a suggested row never exposes more than the piece ==="
run_up up --dry-run --conf "$T/conf/g.yaml" "$T/ws"
_g_ok=1
for _t in "$Q/.pi/agent/pisk" "$Q/.claude/myskill" "$Q/code/p" "$Q/.config/x"; do
  grep -qF "  - \"${_t}:${_t}:ro\"  # symlink skills/" <<<"$ERR" || { _g_ok=0; echo "  missing narrowed row for $_t"; }
done
for _w in "$Q/.pi/agent" "$Q/.claude" "$Q/code" "$Q/.config"; do
  grep -qE "^  - \"${_w}:" <<<"$ERR" && { _g_ok=0; echo "  a row mounts the whole $_w"; }
done
[[ "$_g_ok" == 1 ]] && pass "G1: a link under HOME's direct child, ~/.pi/agent, ~/.claude or ~/.config gets the target-only row" || fail "G1: err=${ERR}"
_g_ok=1
for _w in auth.json "projects/otherkey" "secrets/CCTOK"; do
  grep -qE "^  - \".*${_w}[:\"]" <<<"$ERR" && { _g_ok=0; echo "  a row suggests $_w"; }
done
if [[ "$_g_ok" == 1 && "$ERR" == *"l-auth"* && "$ERR" == *"l-proj"* && "$ERR" == *"l-tok"* ]]; then
  pass "G2: pi auth.json, another project's transcripts and the CCTOK file are named with a reason and get no row"
else
  fail "G2: ok=${_g_ok} err=${ERR}"
fi
# step 2 appends none of those, and the narrowed ones land in the config
if [[ -n "${STEP2:-}" ]]; then
  cp "$T/conf/g.yaml" "$T/conf/g2.yaml"
  CONF="$T/conf/g2.yaml" RC="$RC" PROJECT="$T/ws" bash -c "set -euo pipefail; $STEP2" >"$T/g2.out" 2>&1
  if grep -qF "\"$Q/code/p:$Q/code/p:ro\"" "$T/conf/g2.yaml" && ! grep -qE 'auth\.json|projects/otherkey|secrets|"'"$Q"'/\.pi/agent:|"'"$Q"'/\.claude:|"'"$Q"'/code:' "$T/conf/g2.yaml"; then
    pass "G3: step 2 appends the narrowed rows and none of the held-back ones"
  else
    fail "G3: $(diff "$T/conf/g.yaml" "$T/conf/g2.yaml"; cat "$T/g2.out")"
  fi
fi
echo "=== H: a symlink chain, an unmountable path, a hidden-repo source ==="
if grep -qiE "chain|itself a symlink" <<<"$(printf '%s\n' "$ERR" | grep -F "l-chain")" \
   && grep -qF "$Q/ext/chain2/final" <<<"$(printf '%s\n' "$ERR" | grep -F "l-chain")" \
   && ! grep -qE '^  - ".*ext/(chain2|hop1)' <<<"$ERR"; then
  pass "H1: a link to a link is named unsupported, the fix names the final target, no row printed"
else
  fail "H1: err=${ERR}"
fi
if grep -qi "unmountable" <<<"$(printf '%s\n' "$ERR" | grep -F "l-colon")" && ! grep -qE '^  - ".*co:lon' <<<"$ERR"; then
  pass "H2: a target with ':' is named unmountable, no row"
else
  fail "H2: err=${ERR}"
fi
if grep -qi "hidden repo" <<<"$(printf '%s\n' "$ERR" | grep -F "l-hid")" && ! grep -qE '^  - ".*ws/nested' <<<"$ERR"; then
  pass "H3: a target inside a hidden repo is named, no row, though its guest path lands outside /workspace"
else
  fail "H3: err=${ERR}"
fi
echo "=== I: pi inner links, --replace hints ==="
if grep -qF "  - \"$Q/code/pi-src:$Q/code/pi-src:ro\"  # symlink pi-skills/pi-inner" <<<"$ERR" \
   || { grep -qF "symlink pi-skills/pi-inner" <<<"$ERR" && grep -qF "symlink pi-prompts/pi-pp.md" <<<"$ERR"; }; then
  pass "I1: a link inside the pi skills and prompts dirs is named with its row"
else
  fail "I1: err=${ERR}"
fi
if grep -qF "rc up --replace" <<<"$ERR"; then pass "I2: the symlink warning says a running cage needs rc up --replace"; else fail "I2: err=${ERR}"; fi
mk_conf "$T/conf/g3.yaml"
run_up up --dry-run --conf "$T/conf/g3.yaml" "$T/ws"
if [[ "$ERR" == *"declares no row for"* && "$ERR" == *"rc up --replace"* ]]; then pass "I3: the missing-row warning says a running cage needs rc up --replace"; else fail "I3: err=${ERR}"; fi

echo "=== J: rc up refuses a row whose source is inside the secrets dir ==="
mk_conf "$T/conf/j.yaml" "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK:/home/agent/.rc-context/home-claude.md:ro"
run_up up --dry-run --conf "$T/conf/j.yaml" "$T/ws"
if [[ "$EX" -ne 0 && "$ERR" == *"Error:"* && "$ERR" == *"secrets"* && -z "$(msb_calls)" ]]; then pass "J1: a row sourcing the token file is refused, no msb call"; else fail "J1: exit=${EX} err=${ERR}"; fi
run_up --output json up --dry-run --conf "$T/conf/j.yaml" "$T/ws"
[[ "$(printf '%s' "$OUT" | jq -r '.code' 2>/dev/null)" == "SECRETS_DIR_INSIDE_MOUNT" ]] && pass "J2: json code SECRETS_DIR_INSIDE_MOUNT" || fail "J2: out=${OUT}"
mk_conf "$T/conf/j2.yaml" "$Q/.claude/skills/l-tok:/home/agent/.rc-context/home-claude.md:ro"
run_up up --dry-run --conf "$T/conf/j2.yaml" "$T/ws"
[[ "$EX" -ne 0 && "$ERR" == *"secrets"* ]] && pass "J3: a row sourcing a symlink that resolves into the secrets dir is refused" || fail "J3: exit=${EX} err=${ERR}"
mk_conf "$T/conf/j3.yaml"
printf 'patches:\n  - copy_file:\n      src: "%s"\n      dst: /etc/tok\n' "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK" >> "$T/conf/j3.yaml"
run_up up --dry-run --conf "$T/conf/j3.yaml" "$T/ws"
[[ "$EX" -ne 0 && "$ERR" == *"secrets"* ]] && pass "J4: a patches copy_file src inside the secrets dir is refused" || fail "J4: exit=${EX} err=${ERR}"

echo "=== K: skill step 1 ==="
if [[ -n "$STEP1" ]]; then
  # a symlinked ~/CLAUDE.md that resolves into the secrets dir is skipped
  ln -s "$XDG_CONFIG_HOME/rip-cage/secrets/CCTOK" "$Q/CLAUDE.md"
  cp "$TEMPLATE" "$T/conf/k.yaml"
  CONF="$T/conf/k.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" >"$T/k1.out" 2>&1
  if ! grep -qE '^  - ".*home-claude\.md' "$T/conf/k.yaml" && grep -qi "secrets" "$T/k1.out"; then
    pass "K1: step 1 skips a piece whose resolved source lands inside the secrets dir, and says so"
  else
    fail "K1: $(grep -n home-claude "$T/conf/k.yaml"; cat "$T/k1.out")"
  fi
  rm -f "$Q/CLAUDE.md"
  # pre-filled HOME placeholder: the rows still go live and the count is real
  cp "$TEMPLATE" "$T/conf/k2.yaml"
  sed -i.bak -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#$Q#g" "$T/conf/k2.yaml"; rm -f "$T/conf/k2.yaml.bak"
  CONF="$T/conf/k2.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" >"$T/k2.out" 2>&1
  _live=$(grep -cE '^  - ".*:/home/agent/\.rc-context/(skills|commands|agents|pi-skills|pi-prompts|pi-roles|pi-AGENTS\.md):ro"' "$T/conf/k2.yaml")
  if [[ "$_live" == 7 ]] && grep -qE '^pieces uncommented \(7\)' "$T/k2.out"; then
    pass "K2: pre-filled HOME placeholders: 7 rows go live and the report says 7"
  else
    fail "K2: live=${_live} out=$(cat "$T/k2.out")"
  fi
  CONF="$T/conf/k2.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" >"$T/k2b.out" 2>&1
  grep -qE '^pieces uncommented \(0\)' "$T/k2b.out" && pass "K3: a second run reports 0 changed rows" || fail "K3: $(cat "$T/k2b.out")"
else
  fail "K0: skill step 1 not extracted"
fi

echo "=== L: the pristine template draws one note ==="
cp "$TEMPLATE" "$T/conf/l.yaml"
_key=$(printf '%s' "$T/ws" | tr -c 'A-Za-z0-9' '-')
sed -i.bak -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#$T/ws#" -e "s#<HOST_PROJECT_KEY>#${_key}#g" -e "s#<PI_PROJECT_KEY>#--pi-key--#g" -e "s#<CAGE-NAME>#t#g" -e "/^  - \"<ABSOLUTE_PATH_TO_YOUR_HOME>/s#<ABSOLUTE_PATH_TO_YOUR_HOME>#$Q#" "$T/conf/l.yaml"; rm -f "$T/conf/l.yaml.bak"
mkdir -p "$Q/.claude/projects/${_key}" "$Q/.claude/sessions/t" "$Q/.pi/agent/sessions/--pi-key--"
run_up up --dry-run --conf "$T/conf/l.yaml" "$T/ws"
_n=$(printf '%s\n' "$ERR" | grep -c "cage-config skill")
if [[ "$EX" -eq 0 && "$_n" == 1 && "$ERR" == *"no skills"* ]]; then pass "L1: pristine template: exactly one note, says no skills/commands/agents/CLAUDE.md/pi, names the skill (exit 0)"; else fail "L1: exit=${EX} n=${_n} err=${ERR}"; fi
run_up --output json up --dry-run --conf "$T/conf/l.yaml" "$T/ws"
if [[ "$ERR" == *"no skills"* ]] && printf '%s' "$OUT" | jq -e . >/dev/null 2>&1 && [[ "$OUT" != *"no skills"* ]]; then pass "L2: --output json: the note is on stderr, stdout stays one JSON document"; else fail "L2: out=${OUT} err=${ERR}"; fi
run_up up --dry-run --conf "$T/conf/g.yaml" "$T/ws"
[[ "$EX" -eq 0 && "$ERR" == *"symlink skills/l-code"* && "$ERR" != *"no skills"* ]] && pass "L3: a config with live rows draws no note" || fail "L3: exit=${EX} err=${ERR}"

echo "=== M: an absent source on a running cage warns, on a new or stopped cage refuses ==="
mk_conf "$T/conf/m.yaml" "$T/nope/skills:/home/agent/.rc-context/skills:ro"
printf '{"status":"Running","config":{"labels":{"rc.source.path":"%s"}}}\n' "$T/ws" > "$T/inspect-running.json"
printf '{"status":"Stopped","config":{"labels":{"rc.source.path":"%s"}}}\n' "$T/ws" > "$T/inspect-stopped.json"
FAKE_MSB_INSPECT_FILE="$T/inspect-running.json" run_up up --dry-run --conf "$T/conf/m.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" == *"Warning:"* && "$ERR" == *"$T/nope/skills"* && "$ERR" != *"Error:"* ]]; then pass "M1: attaching to a RUNNING cage with an absent source warns (exit 0)"; else fail "M1: exit=${EX} err=${ERR}"; fi
FAKE_MSB_INSPECT_FILE="$T/inspect-stopped.json" run_up up --dry-run --conf "$T/conf/m.yaml" "$T/ws"
[[ "$EX" -ne 0 && "$ERR" == *"Error:"* ]] && pass "M2: a STOPPED cage (rc up starts a VM) refuses" || fail "M2: exit=${EX} err=${ERR}"
FAKE_MSB_INSPECT_FILE="$T/inspect-running.json" run_up up --dry-run --replace --conf "$T/conf/m.yaml" "$T/ws"
[[ "$EX" -ne 0 && "$ERR" == *"Error:"* ]] && pass "M3: --replace on a running cage (recreates) refuses" || fail "M3: exit=${EX} err=${ERR}"
export HOME="$HOME_SAVE" XDG_CONFIG_HOME="$XDG_SAVE"

# ---------------------------------------------------------------------------
# rip-cage-n7kw.16.2: the offered and never-offered rows are data in
# share/rip-cage/projection-rows (operator copy, then shipped), not code.
echo "=== N: the projection rows come from a data file ==="
SHIPPED_ROWS="${REPO_ROOT}/share/rip-cage/projection-rows"
mkdir -p "$HOME/.mytool/notes/real" "$HOME/code/mytool-src/linked" "$HOME/.mytool/vault/k"
echo n > "$HOME/.mytool/notes/real/n.md"; echo n > "$HOME/code/mytool-src/linked/n.md"; echo k > "$HOME/.mytool/vault/k/key"
ln -sfn "$HOME/code/mytool-src/linked" "$HOME/.mytool/notes/linked"
ln -sfn "$HOME/.mytool/vault/k" "$HOME/.claude/skills/l-vault"
{ cat "$SHIPPED_ROWS"; printf 'offer mytool-notes dir ~/.mytool/notes\nnever ~/.mytool/vault  mytool keeps its keys here\n'; } > "$T/rows-plus"
RC_PROJECTION_ROWS="$T/rows-plus" run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
if [[ "$EX" -eq 0 ]] && grep -qxF "  - \"$H/.mytool/notes:/home/agent/.rc-context/mytool-notes:ro\"" <<<"$ERR" \
   && grep -qxF "  - \"$H/.claude/skills:/home/agent/.rc-context/skills:ro\"" <<<"$ERR"; then
  pass "N1: a made-up tool's offer line in the data file is offered with no code edit, beside the shipped pieces"
else
  fail "N1: exit=${EX} err=${ERR}"
fi
mk_conf "$T/conf/n.yaml" "$H/.mytool/notes:/home/agent/.rc-context/mytool-notes:ro" "$H/.claude/skills:/home/agent/.rc-context/skills:ro"
RC_PROJECTION_ROWS="$T/rows-plus" run_up up --dry-run --conf "$T/conf/n.yaml" "$T/ws"
if grep -qF "  - \"$H/code/mytool-src:$H/code/mytool-src:ro\"  # symlink mytool-notes/linked -> $H/code/mytool-src/linked" <<<"$ERR"; then
  pass "N2: a symlink inside the made-up tool's dir is checked like any offered dir"
else
  fail "N2: err=${ERR}"
fi
if grep -qF "mytool keeps its keys here" <<<"$(printf '%s\n' "$ERR" | grep -F "l-vault")" && ! grep -qE '^  - ".*mytool/vault' <<<"$ERR"; then
  pass "N3: a never line in the data file withholds the row, printing its reason"
else
  fail "N3: err=${ERR}"
fi
rm -f "$HOME/.claude/skills/l-vault"
# the operator copy wins over the shipped one; the two are never merged
mkdir -p "$XDG_CONFIG_HOME/rip-cage"
printf '# mine\noffer mytool-notes dir ~/.mytool/notes\n' > "$XDG_CONFIG_HOME/rip-cage/projection-rows"
run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
if [[ "$EX" -eq 0 ]] && grep -qF ".rc-context/mytool-notes:ro\"" <<<"$ERR" && ! grep -qF ".rc-context/skills:ro\"" <<<"$ERR"; then
  pass "N4: ~/.config/rip-cage/projection-rows replaces the shipped list (no merge)"
else
  fail "N4: exit=${EX} err=${ERR}"
fi
# an empty list is valid: nothing offered, nothing withheld, no refusal
printf '# nothing\n\n' > "$XDG_CONFIG_HOME/rip-cage/projection-rows"
run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
if [[ "$EX" -eq 0 && "$ERR" != *"declares no row for"* && "$ERR" != *"Error:"* ]]; then
  pass "N5: a list with no entries offers nothing and launches"
else
  fail "N5: exit=${EX} err=${ERR}"
fi
rm -f "$XDG_CONFIG_HOME/rip-cage/projection-rows"
# fail closed: a named override that does not exist
RC_PROJECTION_ROWS="$T/no-such-rows" run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
if [[ "$EX" -ne 0 && "$ERR" == *"Error:"* && "$ERR" == *"$T/no-such-rows"* && -z "$(msb_calls)" ]]; then
  pass "N6: RC_PROJECTION_ROWS naming a missing file refuses before any msb call, naming it"
else
  fail "N6: exit=${EX} msb=$(msb_calls) err=${ERR}"
fi
RC_PROJECTION_ROWS="$T/no-such-rows" run_up --output json up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
[[ "$EX" -ne 0 && "$(printf '%s' "$OUT" | jq -r '.code' 2>/dev/null)" == "PROJECTION_ROWS_INVALID" ]] \
  && pass "N7: --output json carries code PROJECTION_ROWS_INVALID" || fail "N7: exit=${EX} out=${OUT}"
# fail closed: each malformed line is refused, named by file and line number
_n_ok=1
for _bad in "offer skills dir" "offer sk/ills dir ~/.claude/skills" "offer skills folder ~/.claude/skills" \
            "offer skills dir .claude/skills" "never ~/.claude/projects" "narrow" "narrow ~/a ~/b" "mount skills dir ~/x" \
            "offer skills dir ~/.claude/skills extra" \
            $'offer skills dir ~/.claude/skills\r' $'never ~/.claude/projects why\r' $'narrow ~/a\r' \
            "offer skills dir ~/../etc" "never ~/a/../.ssh why" "narrow /x/../y" "narrow ~/.."; do
  printf '# header\n%s\n' "$_bad" > "$T/rows-bad"
  RC_PROJECTION_ROWS="$T/rows-bad" run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
  if [[ "$EX" -eq 0 || "$ERR" != *"$T/rows-bad"* || "$ERR" != *"line 2"* || -n "$(msb_calls)" ]]; then
    _n_ok=0; echo "  not refused: '$_bad' exit=${EX} err=${ERR}"
  fi
done
[[ "$_n_ok" == 1 ]] && pass "N8: every malformed line refuses before any msb call, naming the file and line" || fail "N8"
# '#' starts a comment only at line start or after whitespace: a '#' inside a path is kept
printf 'offer x dir ~/a#b\nnever ~/c#d why # trailing\nnarrow ~/e#f # note\n' > "$T/rows-hash"
_hash=$(RC_PROJECTION_ROWS="$T/rows-hash" bash -c 'source "$1/rc"; _up_projection_rows_load' _ "$REPO_ROOT" 2>&1)
_want=$(printf 'offer\tx\tdir\t%s/a#b\nnever\t%s/c#d\twhy\nnarrow\t%s/e#f' "$HOME" "$HOME" "$HOME")
[[ "$_hash" == "$_want" ]] && pass "N8b: '#' inside a path is kept; a comment after whitespace is stripped" || fail "N8b: got ${_hash}"
# an unreadable list refuses (skipped as root: root reads anything)
if [[ "$(id -u)" -eq 0 ]]; then
  echo "SKIP: N8c (root reads a chmod 000 file)"
else
  printf 'narrow ~/a\n' > "$T/rows-000"; chmod 000 "$T/rows-000"
  RC_PROJECTION_ROWS="$T/rows-000" run_up up --dry-run --conf "$T/conf/b.yaml" "$T/ws"
  chmod 600 "$T/rows-000"
  if [[ "$EX" -ne 0 && "$ERR" == *"not a readable file"* && "$ERR" == *"$T/rows-000"* && -z "$(msb_calls)" ]]; then
    pass "N8c: an unreadable list refuses before any msb call, naming the file"
  else
    fail "N8c: exit=${EX} err=${ERR}"
  fi
fi
# the predicates fail closed when the list cannot load and no table is preloaded
printf 'narrow\n' > "$T/rows-malformed"
_r=$(RC_PROJECTION_ROWS="$T/rows-malformed" bash -c 'source "$1/rc"; unset _UP_PROJECTION_ROWS
  _up_agent_state_forbidden "$HOME/anything" && echo forbidden-closed || echo forbidden-OPEN
  _up_row_narrow_p "$HOME/code/x/y" /home/agent/x && echo narrow-closed || echo narrow-OPEN' _ "$REPO_ROOT" 2>/dev/null)
[[ "$_r" == $'forbidden-closed\nnarrow-closed' ]] && pass "N8d: with the list unloadable and no preloaded table, forbidden/narrow answer yes (fail closed)" || fail "N8d: ${_r}"
# the cage-config skill's step 1 reads the same list: a data-only piece is filled too
if [[ -n "${STEP1:-}" ]]; then
  mk_conf "$T/conf/n11.yaml"
  printf '  # - "<ABSOLUTE_PATH_TO_YOUR_HOME>/.mytool/notes:/home/agent/.rc-context/mytool-notes:ro"\n' >> "$T/conf/n11.yaml"
  RC_PROJECTION_ROWS="$T/rows-plus" CONF="$T/conf/n11.yaml" RC="$RC" bash -c "set -euo pipefail; $STEP1" >"$T/n11.out" 2>&1
  if grep -qxF "  - \"$H/.mytool/notes:/home/agent/.rc-context/mytool-notes:ro\"" "$T/conf/n11.yaml"; then
    pass "N11: skill step 1 uncomments a made-up tool's row from the data file"
  else
    fail "N11: $(cat "$T/n11.out"; grep -n mytool "$T/conf/n11.yaml")"
  fi
  # rc off PATH, RC unset, no operator list: the step says what to set, not a relative-path error
  _x=0; env -u RC -u RC_PROJECTION_ROWS PATH="/usr/bin:/bin" CONF="$T/conf/n11.yaml" bash -c "set -euo pipefail; $STEP1" >"$T/n12.out" 2>&1 || _x=$?
  if [[ "$_x" -ne 0 ]] && grep -qF "rc not on PATH: set RC=/path/to/rc" "$T/n12.out"; then
    pass "N12: skill step 1 with rc off PATH prints the RC hint"
  else
    fail "N12: exit=${_x} out=$(cat "$T/n12.out")"
  fi
fi
# fail closed: no list anywhere (an install missing its shipped copy)
_inst="$T/inst"; mkdir -p "$_inst/share"
cp "${REPO_ROOT}/rc" "$_inst/rc"; cp -R "${REPO_ROOT}/cli" "$_inst/cli"; cp -R "${REPO_ROOT}/share/rip-cage" "$_inst/share/rip-cage"
rm -f "$_inst/share/rip-cage/projection-rows"
: > "$LOG"
_e=$(cd "$T/cwd" && "$_inst/rc" up --dry-run --conf "$T/conf/b.yaml" "$T/ws" 2>&1 >/dev/null); _x=$?
if [[ "$_x" -ne 0 && "$_e" == *"Error:"* && "$_e" == *"projection-rows"* && -z "$(msb_calls)" ]]; then
  pass "N9: no list anywhere refuses, naming where it looked"
else
  fail "N9: exit=${_x} err=${_e}"
fi
# the shipped list reproduces the rows the code used to hard-wire
if grep -qE '^offer[[:space:]]+skills[[:space:]]+dir[[:space:]]+~/\.claude/skills$' "$SHIPPED_ROWS" \
   && [[ "$(grep -cE '^offer ' "$SHIPPED_ROWS")" == 11 && "$(grep -cE '^never ' "$SHIPPED_ROWS")" == 6 ]]; then
  pass "N10: the shipped list carries the 11 offered pieces and 6 never-offered stores"
else
  fail "N10: $(grep -E '^(offer|never) ' "$SHIPPED_ROWS")"
fi

# ---------------------------------------------------------------------------
echo "=== F: the contradicting guards are gone ==="
if ! grep -q "skills" <<<"$(grep -n "_up_warn_claude_home_mounts" "${REPO_ROOT}/cli/up.sh")" \
   && ! grep -n "mounts ~/.claude/skills itself" "${REPO_ROOT}/cli/up.sh"; then
  pass "F1: cli/up.sh carries no skills guard in _up_warn_claude_home_mounts"
else
  fail "F1: the skills guard is still in cli/up.sh"
fi
if ! grep -n "Do not mount ~/.claude/skills" "$TEMPLATE"; then pass "F2: the template no longer says 'Do not mount ~/.claude/skills'"; else fail "F2: template guard present"; fi
if ! grep -n "_collect_symlink_parents\|_collect_dangling_symlinks\|_symlink_follow_fingerprint" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh; then
  pass "F3: rc computes no symlink-parent or symlink-follow mount (the functions are gone)"
else
  fail "F3: a symlink-parent/follow function remains"
fi
# rip-cage-n7kw.16.2: the projection functions name no agent; the rows are data.
# rip-cage-qc2n: the resolver lives in cli/lib/protected_paths.sh, the rest in
# cli/up.sh; each is read from its own home, so a move is seen, not missed.
_f4=""
for _ent in lib:_up_projection_rows_resolve up:_up_projection_rows_load up:_up_projection_table \
            up:_up_projection_pieces up:_up_warn_missing_projection_rows up:_up_agent_state_forbidden \
            up:_up_row_narrow_p up:_up_warn_uncovered_symlinks; do
  _fn="${_ent#*:}"
  case "${_ent%%:*}" in
    lib) _home="${REPO_ROOT}/cli/lib/protected_paths.sh" ;;
    *)   _home="${REPO_ROOT}/cli/up.sh" ;;
  esac
  _body=$(awk -v f="${_fn}()" 'index($0, f " {") == 1 {p=1} p {print} p && /^}/ {exit}' "${_home}")
  [[ -n "$_body" ]] || { _f4+=" ${_fn}:missing-from-${_home#"${REPO_ROOT}"/}"; continue; }
  printf '%s\n' "$_body" | grep -inE 'claude|\.pi\b|pi-|\bpi\b' >/dev/null && _f4+=" ${_fn}"
done
[[ -z "$_f4" ]] && pass "F4: the projection functions (resolver in the library, the rest in cli/up.sh) name no agent" || fail "F4: agent named in:${_f4}"

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
exit "$FAILURES"

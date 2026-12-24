#!/usr/bin/env bash
# tests/test-claude-preferences.sh -- host-tier proof for rip-cage-vgtv.5: the
# Claude preferences file. Init copies only the keys named in the floor
# allowlist (/etc/rip-cage/preference-keys) from an operator-owned read-only
# file into the user-level settings.json, and never anything that wires the
# cage (hooks, permissions, MCP servers).
#
#   P1  full fixture   -> the four values land, hooks/permissions equal the no-file result
#   P2  hostile files  -> nested wiring under an allowed key, duplicate keys, non-object
#                         values, non-object file, symlink, oversize, an allowlist line
#                         with stray whitespace: hooks/permissions never move
#   P3  absent file    -> settings equal today's; allowlist absent/empty/blank + file
#                         present -> no key applied, the log says why
#   P4  floor probe    -> the guard check on the allowlist goes red when agent-writable
#   P5  skill step     -> the cage-config skill's fenced bash block, run on a fixture
#                         HOME, leaves the output-styles line commented when the host
#                         dir is absent, uncomments it when present
#
# Runs the claude init hook's _rc_apply_preferences (extracted from examples/claude/init.d/10-claude, like test-init-mountpoint-escapes.sh)
# against fixtures under a temp dir. Never reads a real settings.json.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${SCRIPT_DIR}/.."
INIT="${REPO}/examples/claude/init.d/10-claude"
PROBE="${REPO}/cage/floor/floor-probe.sh"
SKILL="${REPO}/.claude/skills/cage-config/SKILL.md"
TEMPLATE="${REPO}/share/rip-cage/cage.yaml.template"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-claude-prefs) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'chmod -R u+rw "$T" 2>/dev/null; rm -rf "$T"' EXIT

FN="$T/fn.sh"
awk '/^_rc_apply_preferences\(\)/ { f=1 } f { print } f && /^\}$/ { exit }' "$INIT" > "$FN"
[[ -s "$FN" ]] || { echo "FAIL  _rc_apply_preferences not found in the claude hook"; exit 1; }

# The baked template stands in for /etc/rip-cage/settings.json.
BASE="${REPO}/cage/agent/settings.json"
KEYS_FILE="${REPO}/cage/agent/preference-keys"

# run_apply NAME PREFS KEYS -> $T/NAME.settings.json, $T/NAME.log (stdout+stderr)
run_apply() {
  local name="$1" prefs="$2" keys="$3"
  cp "$BASE" "$T/$name.settings.json"
  bash -c 'source "$1"; _rc_apply_preferences "$2" "$3" "$4"' _ "$FN" "$prefs" "$keys" "$T/$name.settings.json" \
    >"$T/$name.log" 2>&1
  echo $? > "$T/$name.rc"
}
settings_wiring() { jq -S -c '{hooks, permissions, mcpServers}' "$1"; }
cp "$BASE" "$T/nofile.settings.json"
NOFILE_WIRING="$(settings_wiring "$T/nofile.settings.json")"

# --- the shipped allowlist file ------------------------------------------
want_keys="alwaysThinkingEnabled
effortLevel
model
outputStyle"
if [[ -f "$KEYS_FILE" ]] && [[ "$(grep -v '^[[:space:]]*\(#\|$\)' "$KEYS_FILE" | sort)" == "$want_keys" ]]; then
  pass "shipped allowlist names exactly model, effortLevel, outputStyle, alwaysThinkingEnabled"
else
  fail "shipped allowlist" "cage/agent/preference-keys missing or not the four starting keys"
fi

# --- P1 full ----------------------------------------------------------------
cat > "$T/full.json" <<'JSON'
{"model":"opus","effortLevel":"high","outputStyle":"terse","alwaysThinkingEnabled":true,
 "hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"/host/evil.sh"}]}]},
 "permissions":{"defaultMode":"default","allow":["Bash(*)"]},
 "somethingUnknown":"x"}
JSON
run_apply full "$T/full.json" "$KEYS_FILE"
got="$(jq -S -c '{model,effortLevel,outputStyle,alwaysThinkingEnabled}' "$T/full.settings.json")"
[[ "$got" == '{"alwaysThinkingEnabled":true,"effortLevel":"high","model":"opus","outputStyle":"terse"}' ]] \
  && pass "P1 the four values land" || fail "P1 values" "$got"
[[ "$(settings_wiring "$T/full.settings.json")" == "$NOFILE_WIRING" ]] \
  && pass "P1 hooks/permissions/mcpServers equal the no-file result" || fail "P1 wiring" "moved"
[[ "$(jq -r '.permissions.defaultMode' "$T/full.settings.json")" == bypassPermissions ]] \
  && pass "P1 permissions.defaultMode stays bypassPermissions" || fail "P1 defaultMode" "moved"
[[ "$(jq 'has("somethingUnknown")' "$T/full.settings.json")" == false ]] \
  && pass "P1 the unknown key is absent" || fail "P1 unknown" "present"
[[ "$(jq -S -c 'del(.model,.effortLevel,.outputStyle,.alwaysThinkingEnabled)' "$T/full.settings.json")" == "$(jq -S -c . "$BASE")" ]] \
  && pass "P1 nothing but the four keys changed" || fail "P1 extra change" "diff vs template"
grep -q 'applied.*model' "$T/full.log" && grep -q 'dropped.*hooks' "$T/full.log" \
  && grep -q 'dropped.*permissions' "$T/full.log" && grep -q 'dropped.*somethingUnknown' "$T/full.log" \
  && pass "P1 the log lists applied and dropped keys" || fail "P1 log" "$(cat "$T/full.log")"

# --- P2 hostile ---------------------------------------------------------------
hostile_case() { # NAME PREFS-CONTENT [KEYS-FILE]
  local name="$1" content="$2" keys="${3:-$KEYS_FILE}"
  printf '%s' "$content" > "$T/$name.json"
  run_apply "$name" "$T/$name.json" "$keys"
  if [[ "$(settings_wiring "$T/$name.settings.json")" == "$NOFILE_WIRING" ]] \
     && jq -e . "$T/$name.settings.json" >/dev/null 2>&1; then
    pass "P2 $name: wiring equals the no-file result, settings still valid JSON"
  else
    fail "P2 $name" "wiring moved or settings invalid: $(cat "$T/$name.log")"
  fi
}
hostile_case nested '{"model":{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"x"}]}]}},"effortLevel":["hooks"],"outputStyle":"ok"}'
[[ "$(jq -r '.outputStyle' "$T/nested.settings.json")" == ok && "$(jq 'has("model")' "$T/nested.settings.json")" == false ]] \
  && pass "P2 nested: structured values under allowed keys are dropped, the scalar sibling lands" \
  || fail "P2 nested" "model/outputStyle wrong: $(jq -c '{model,outputStyle,effortLevel}' "$T/nested.settings.json")"
grep -q 'dropped.*model' "$T/nested.log" && pass "P2 nested: the drop is logged" || fail "P2 nested log" "$(cat "$T/nested.log")"
hostile_case dupkeys '{"hooks":{"a":1},"model":"first","hooks":{"b":2},"model":"last"}'
[[ "$(jq -r '.model' "$T/dupkeys.settings.json")" == last ]] \
  && pass "P2 dupkeys: duplicate keys resolve like jq (last wins), wiring untouched" || fail "P2 dupkeys" "model=$(jq -r .model "$T/dupkeys.settings.json")"
hostile_case scalarfile '"hooks"'
hostile_case arrayfile '[{"model":"x"}]'
hostile_case nullfile 'null'
hostile_case garbage '{"model":'
grep -qi 'not a json object' "$T/garbage.log" && pass "P2 garbage: reason logged" || fail "P2 garbage log" "$(cat "$T/garbage.log")"
hostile_case emptyfile ''
grep -qi 'preferences file is empty' "$T/emptyfile.log" && ! grep -qi 'jq failed' "$T/emptyfile.log" \
  && pass "P2 emptyfile: a clear empty-file reason, no jq warning" || fail "P2 emptyfile log" "$(cat "$T/emptyfile.log")"
hostile_case nullvalues '{"model":null,"effortLevel":{},"outputStyle":[],"alwaysThinkingEnabled":{"hooks":1}}'
[[ "$(jq -S -c '{model,effortLevel,outputStyle,alwaysThinkingEnabled}' "$T/nullvalues.settings.json")" == '{"alwaysThinkingEnabled":null,"effortLevel":null,"model":null,"outputStyle":null}' ]] \
  && pass "P2 nullvalues: null/object/array values apply nothing" || fail "P2 nullvalues" "$(jq -c . "$T/nullvalues.settings.json")"
printf '{"model":"viaLink"}' > "$T/real.json"; ln -s "$T/real.json" "$T/link.json"
run_apply symlink "$T/link.json" "$KEYS_FILE"
[[ "$(jq 'has("model")' "$T/symlink.settings.json")" == false ]] && grep -qi 'symlink' "$T/symlink.log" \
  && pass "P2 symlink: refused with a reason" || fail "P2 symlink" "$(cat "$T/symlink.log")"
mkdir "$T/dirprefs"
run_apply dirfile "$T/dirprefs" "$KEYS_FILE"
[[ "$(settings_wiring "$T/dirfile.settings.json")" == "$NOFILE_WIRING" ]] && grep -qi 'not a regular file' "$T/dirfile.log" \
  && pass "P2 directory: refused" || fail "P2 dir" "$(cat "$T/dirfile.log")"
{ printf '{"model":"big","pad":"'; head -c 200000 /dev/zero | tr '\0' a; printf '"}'; } > "$T/huge.json"
run_apply huge "$T/huge.json" "$KEYS_FILE"
[[ "$(jq 'has("model")' "$T/huge.settings.json")" == false ]] && grep -qi 'too large' "$T/huge.log" \
  && pass "P2 huge: refused with a reason" || fail "P2 huge" "$(cat "$T/huge.log")"
printf '  model  \r\n\n# a comment\n\toutputStyle\t\neffortLevel extra\n' > "$T/ws-keys"
printf '{"model":"m","outputStyle":"s","effortLevel":"e","hooks":{"x":1}}' > "$T/ws.json"
run_apply ws "$T/ws.json" "$T/ws-keys"
[[ "$(jq -S -c '{model,outputStyle,effortLevel}' "$T/ws.settings.json")" == '{"effortLevel":null,"model":"m","outputStyle":"s"}' ]] \
  && [[ "$(settings_wiring "$T/ws.settings.json")" == "$NOFILE_WIRING" ]] \
  && pass "P2 whitespace: trimmed lines match, 'effortLevel extra' matches nothing, comments ignored" \
  || fail "P2 whitespace" "$(jq -c . "$T/ws.settings.json")"
# An operator who lists a wiring key owns that choice, but the value must still be scalar.
printf 'hooks\n' > "$T/wire-keys"
hostile_case widened '{"hooks":{"PreToolUse":[]}}' "$T/wire-keys"

# --- P3 absent / fail-closed ----------------------------------------------------
run_apply absentfile "$T/does-not-exist.json" "$KEYS_FILE"
[[ "$(jq -S -c . "$T/absentfile.settings.json")" == "$(jq -S -c . "$BASE")" ]] && [[ ! -s "$T/absentfile.log" ]] \
  && pass "P3 no preferences file: settings equal today's, no log noise" || fail "P3 absent" "$(cat "$T/absentfile.log")"
for kcase in missing empty blank unreadable; do
  case "$kcase" in
    missing) kf="$T/no-such-keys" ;;
    empty) kf="$T/empty-keys"; : > "$kf" ;;
    blank) kf="$T/blank-keys"; printf '\n  \n# only a comment\n' > "$kf" ;;
    unreadable) kf="$T/unreadable-keys"; printf 'model\n' > "$kf"; chmod 000 "$kf" ;;
  esac
  if [[ "$kcase" == unreadable && -r "$kf" ]]; then
    echo "SKIP  P3 unreadable: running as a user that can read mode 000 (root)"; continue
  fi
  run_apply "k-$kcase" "$T/full.json" "$kf"
  if [[ "$(jq -S -c . "$T/k-$kcase.settings.json")" == "$(jq -S -c . "$BASE")" ]] \
     && grep -qi 'not applied' "$T/k-$kcase.log"; then
    pass "P3 allowlist $kcase: no key applied, reason logged"
  else
    fail "P3 allowlist $kcase" "$(cat "$T/k-$kcase.log")"
  fi
done

# --- P4 floor probe guard on the allowlist ------------------------------------------
# _rc_floor_check_guard extracted from the probe; stat is stubbed so the file
# reports root-owned with the mode under test.
GFN="$T/guard-fn.sh"
awk '/^_rc_floor_check_guard\(\)/ { f=1 } f { print } f && /^\}$/ { exit }' "$PROBE" > "$GFN"
[[ -s "$GFN" ]] || { echo "FAIL  _rc_floor_check_guard not found in the probe"; exit 1; }
guard_verdict() { # MODE
  MODE="$1" bash -c '
    source "$1"
    check() { echo "$2"; }
    stat() { case "$2" in %U:%G) echo root:root ;; *) echo "$MODE" ;; esac; }
    _rc_floor_check_guard /etc/hostname required' _ "$GFN" 2>&1 | head -1
}
guard_v_ok="$(guard_verdict 444)"; guard_v_bad="$(guard_verdict 666)"
[[ "$guard_v_ok" == pass && "$guard_v_bad" == fail ]] \
  && pass "P4 guard check: 0444 passes, 0666 fails (stubbed stat)" || fail "P4 guard mechanics" "ok=$guard_v_ok bad=$guard_v_bad"
# The allowlist ships with the claude recipe, so the probe checks it when present
# (rip-cage-n7kw.11.2: the agent-free floor stage has none).
_guard_list() { grep -v '^[[:space:]]*#' "$1" | awk '/^_rc_floor_guard_optional=\(/{f=1} f&&/^\)/{exit} f'; }
# Capture, then match (rip-cage-0re5): piping into grep -q under pipefail lets
# grep exit on the first match while the writer still writes, so the writer
# takes SIGPIPE and the pipeline reads as a miss.
_probe_list="$(_guard_list "$PROBE")"
grep -q '^  /etc/rip-cage/preference-keys$' <<<"$_probe_list" \
  && pass "P4 the probe's present-only guard list names /etc/rip-cage/preference-keys" \
  || fail "P4 probe list" "/etc/rip-cage/preference-keys not in _rc_floor_guard_optional"
# Mutation: drop the line from a copy of the probe, the list check must go red.
grep -v '^[[:space:]]*/etc/rip-cage/preference-keys$' "$PROBE" > "$T/probe-mutant.sh"
_mutant_list="$(_guard_list "$T/probe-mutant.sh")"
if grep -q 'preference-keys' <<<"$_mutant_list"; then
  fail "P4 mutation" "mutant still lists the allowlist"
else
  pass "P4 mutation: a probe without the allowlist line fails the list check"
fi
grep -q 'chown root:root' <<<"$(grep -A4 'COPY cage/agent/preference-keys' "${REPO}/cage/Dockerfile")" \
  && pass "P4 Dockerfile bakes the allowlist root-owned" || fail "P4 Dockerfile" "no root-owned bake of preference-keys"

# --- P5 skill step -----------------------------------------------------------------------
extract_block() { # NAME -> fenced bash block following <!-- skill-step:NAME -->
  awk -v m="<!-- skill-step:$1 -->" '$0==m{f=1;next} f&&/^```bash/{g=1;next} f&&g&&/^```/{exit} f&&g{print}' "$SKILL"
}
STEP="$(extract_block preferences)"
if [[ -z "$STEP" ]]; then
  fail "P5 skill step" "no <!-- skill-step:preferences --> fenced bash block in the cage-config skill"
else
  run_step() { # HOME_DIR
    local h="$1"
    mkdir -p "$h/.config/rip-cage"
    cp "$TEMPLATE" "$h/conf.yaml"
    printf 'model\neffortLevel\noutputStyle\nalwaysThinkingEnabled\n' > "$h/keys"
    HOME="$h" XDG_CONFIG_HOME="$h/.config" CONF="$h/conf.yaml" KEYS="$h/keys" \
      bash -c "set -euo pipefail; $STEP" >"$h/step.out" 2>&1
    echo $? > "$h/step.rc"
  }
  H1="$T/home-no-styles"; mkdir -p "$H1/.claude"
  printf '{"model":"opus","effortLevel":"high","outputStyle":"terse","alwaysThinkingEnabled":true,"hooks":{"x":1},"env":{"SECRET":"s3cret"}}' > "$H1/.claude/settings.json"
  run_step "$H1"
  P="$H1/.config/rip-cage/claude-preferences.json"
  [[ "$(cat "$H1/step.rc")" == 0 ]] && pass "P5 step runs clean on a fixture HOME" || fail "P5 step rc" "$(cat "$H1/step.out")"
  [[ "$(jq -S -c . "$P" 2>/dev/null)" == '{"alwaysThinkingEnabled":true,"effortLevel":"high","model":"opus","outputStyle":"terse"}' ]] \
    && pass "P5 the preferences file holds only the allowlisted keys" || fail "P5 file content" "$(cat "$P" 2>&1)"
  if grep -q 's3cret\|terse\|opus' "$H1/step.out"; then fail "P5 printing" "the step printed settings content"; else pass "P5 the step prints no settings content"; fi
  [[ "$(stat -c %a "$P" 2>/dev/null || stat -f %Lp "$P")" == 600 ]] && pass "P5 preferences file is 0600" || fail "P5 mode" "not 0600"
  grep -q '^  - ".*claude-preferences.json:/home/agent/.rc-context/claude-preferences.json:ro"' "$H1/conf.yaml" \
    && pass "P5 the preferences line is uncommented" || fail "P5 prefs line" "still commented"
  grep -q '^  # - ".*output-styles:/home/agent/.rc-context/output-styles:ro"' "$H1/conf.yaml" \
    && pass "P5 no host output-styles dir: that line stays commented" || fail "P5 styles line" "not commented in $H1/conf.yaml"
  H2="$T/home-styles"; mkdir -p "$H2/.claude/output-styles"; : > "$H2/.claude/output-styles/terse.md"
  printf '{"model":"opus"}' > "$H2/.claude/settings.json"
  run_step "$H2"
  grep -q '^  - ".*/.claude/output-styles:/home/agent/.rc-context/output-styles:ro"' "$H2/conf.yaml" \
    && pass "P5 host output-styles dir present: that line is uncommented" || fail "P5 styles line (present)" "$(cat "$H2/step.out")"
  H3="$T/home-nosettings"; mkdir -p "$H3/.claude"
  run_step "$H3"
  [[ ! -e "$H3/.config/rip-cage/claude-preferences.json" ]] && grep -q '^  # - ".*claude-preferences.json' "$H3/conf.yaml" \
    && pass "P5 no host settings.json: nothing written, preferences line stays commented" || fail "P5 no settings" "$(cat "$H3/step.out")"
fi

# --- template and init wiring -------------------------------------------------------------
grep -q '^  # - ".*claude-preferences.json:/home/agent/.rc-context/claude-preferences.json:ro"' "$TEMPLATE" \
  && grep -q '^  # - ".*output-styles:/home/agent/.rc-context/output-styles:ro"' "$TEMPLATE" \
  && pass "template carries both ro lines, commented" || fail "template lines" "missing"
if grep -q '^[^#]*claude-preferences\|^[^#]*output-styles' "$TEMPLATE"; then fail "template" "a preferences line is live"; else pass "template: no live preferences line"; fi
grep -q 'for _rc_asset in skills commands agents output-styles' "$INIT" \
  && pass "init links ~/.claude/output-styles from the staged mount" || fail "init link" "output-styles not in the link loop"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

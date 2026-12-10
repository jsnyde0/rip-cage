#!/usr/bin/env bash
set -uo pipefail

# tests/test-claude-home-mounts.sh -- host-tier proof for rip-cage-mxr8: the
# Claude-home mounts are all the cage config's: rc declares none of them.
#
#   projects / sessions -- the CONFIG owns them; rc appends neither.
#   skills              -- the CONFIG owns it too since rip-cage-1spv: a row at
#                          /home/agent/.rc-context/skills (the template carries
#                          it commented) that init links into ~/.claude; rc adds
#                          no row and carries no skills guard.
#
# msb refuses two mounts on one guest path, so the union of the config's
# mounts and rc's generated -v flags must name each guest path at most once.
# That union is what this file checks, on the shipped template verbatim with
# its placeholders filled.
#
# Every `rc up` here is --dry-run AND runs behind fake docker + msb PATH shims
# that log every call (same idiom as tests/test-auth-secret.sh), under a temp
# HOME and XDG_CONFIG_HOME. The call log is asserted to hold no
# save/tag/pull/load/create line, so this file cannot touch a real image.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
TEMPLATE="${REPO_ROOT}/share/rip-cage/cage.yaml.template"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH (rc's config reads need it)"; exit 0; }

# Same dummy setup-token shape as tests/test-auth-secret.sh; never a real one.
DUMMY_TOKEN="sk-ant-oatodJFCrnl2edlBDdz1C5Jau2RJtBRnlWmTSHf6pWkLUyifDLkDmWJ6UuVTAIjvFu7WICPhDeOZIiBOB-Y6sHrFH2ZUCr-lgotu2iX"

# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-claude-home-mounts) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

CALL_LOG="${T}/calls.log"
BIN="${T}/bin"
mkdir -p "$BIN"
for _tool in docker msb; do
  cat > "${BIN}/${_tool}" <<FAKEEOF
#!/usr/bin/env bash
echo "${_tool} \$*" >> "${CALL_LOG}"
exit 0
FAKEEOF
  chmod +x "${BIN}/${_tool}"
done

H="${T}/home"
WS="${T}/ws"
mkdir -p "$H/.claude/skills/demo" "$WS" "$H/.config/rip-cage/secrets"
# The project key rc computes (RC_HOST_PROJECT_KEY): every non-alphanumeric as -.
KEY=$(printf '%s' "$WS" | tr -c 'A-Za-z0-9' '-')
echo '{}' > "$H/.claude.json"
printf '%s' "$DUMMY_TOKEN" > "$H/.config/rip-cage/secrets/CCTOK"
chmod 600 "$H/.config/rip-cage/secrets/CCTOK"
[[ -e "${HOME}/.docker" ]] && ln -sfn "${HOME}/.docker" "${H}/.docker"

# _conf_from_template OUT [extra sed args...] -- the template with its
# placeholders filled, then any extra sed edits.
_conf_from_template() {
  local _out="$1"; shift
  sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
      -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${H}#g" \
      -e "s#<CAGE-NAME>#mxr8-test#g" \
      -e "s#<HOST_PROJECT_KEY>#${KEY}#g" \
      "$@" "$TEMPLATE" > "$_out"
}

# _dry_run CONF -> sets OUT (stdout+stderr) and RCODE.
_dry_run() {
  : > "$CALL_LOG"
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$1" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$WS" 2>&1 </dev/null)
  RCODE=$?
}

# _guest_paths CONF -- every guest path msb would see: the config's string
# mounts, its map-form targets, and each -v target on the "Would run:" argv.
_guest_paths() {
  local _conf="$1"
  yq -r '.mounts // [] | .[] | select(tag == "!!str")' "$_conf" | awk -F: '{print $2}'
  yq -r '.mounts // [] | .[] | select(tag == "!!map") | .target // ""' "$_conf"
  grep '^Would run: msb create' <<<"$OUT" | tr ' ' '\n' \
    | awk 'prev == "-v" { split($0, a, ":"); print a[2] } { prev = $0 }'
}

_no_side_effects() {
  if grep -Eq '^(docker (save|tag|pull|build|image load)|msb (load|create|pull|image load))' "$CALL_LOG"; then
    fail "$1: dry-run reached a mutating runtime call: $(grep -E '^(docker (save|tag|pull|build)|msb (load|create|pull))' "$CALL_LOG" | head -3 | tr '\n' ';')"
  else
    pass "$1: call log holds no save/tag/pull/load/create"
  fi
}

# =============================================================================
# (a) the shipped template, placeholders filled, verbatim
# =============================================================================
echo "=== (a) template verbatim ==="
if grep -q '^[^#]*/.claude/skills:/home/agent/.claude/skills' "$TEMPLATE"; then
  fail "(a) template mounts ~/.claude/skills at its destination (the staging path is .rc-context/skills)"
else
  pass "(a) template carries no live ~/.claude/skills destination mount"
fi
if grep -qE '^  # - ".*/\.claude/skills:/home/agent/\.rc-context/skills:ro"$' "$TEMPLATE"; then
  pass "(a) template carries the skills row, commented, at the .rc-context staging path"
else
  fail "(a) template lacks the commented skills row at /home/agent/.rc-context/skills"
fi
CONF_A="${T}/a.yaml"
_conf_from_template "$CONF_A"
_dry_run "$CONF_A"
if [[ $RCODE -eq 0 ]]; then pass "(a) rc up --dry-run exits 0"; else fail "(a) rc up --dry-run exit ${RCODE}: $(tail -5 <<<"$OUT")"; fi
if grep -q '^Would run: msb create' <<<"$OUT"; then
  pass "(a) dry-run printed the exact msb create argv"
else
  fail "(a) no 'Would run: msb create' argv line: $(tail -5 <<<"$OUT")"
fi
dups=$(_guest_paths "$CONF_A" | grep -v '^$' | sort | uniq -d)
if [[ -z "$dups" ]]; then
  pass "(a) config + argv name each guest path at most once"
else
  fail "(a) duplicate guest paths (msb refuses these): ${dups//$'\n'/ }"
fi
# rip-cage-p4ss.7: the template mounts this cage's own project key and a
# per-cage sessions dir, never the whole dirs (ADR-027 D5).
for _p in "/home/agent/.claude/projects/${KEY}" /home/agent/.claude/sessions; do
  n=$(_guest_paths "$CONF_A" | grep -cxF "$_p")
  if [[ "$n" -eq 1 ]]; then pass "(a) ${_p} mounted exactly once"; else fail "(a) ${_p} mounted ${n} times"; fi
done
if grep -qE '/\.claude/projects:/|/\.claude/sessions:/' "$CONF_A"; then
  fail "(a) template mounts a whole ~/.claude/projects or sessions dir: $(grep -E '/\.claude/(projects|sessions):/' "$CONF_A")"
else
  pass "(a) template mounts no whole projects/sessions dir"
fi
if [[ -d "${H}/.claude/sessions/mxr8-test" && -d "${H}/.claude/projects/${KEY}" ]]; then
  pass "(a) rc seeded the per-cage sessions dir and the project-key dir the config mounts"
else
  fail "(a) host mount sources missing: $(find "${H}/.claude/sessions" "${H}/.claude/projects" -maxdepth 1 2>&1 | tr '\n' ' ')"
fi
if grep -q '/home/agent/.rc-context' <<<"$(grep '^Would run: msb create' <<<"$OUT")"; then
  fail "(a) rc added an .rc-context mount of its own to the argv"
else
  pass "(a) rc adds no .rc-context mount to the argv (rip-cage-1spv)"
fi
# the skills row filled (host skills dir exists in this HOME): boots, and the
# union of config + argv still names each guest path once
CONF_A2="${T}/a2.yaml"
_conf_from_template "$CONF_A2" -e "s#^  \# - \"${H}/.claude/skills:/home/agent/.rc-context/skills:ro\"#  - \"${H}/.claude/skills:/home/agent/.rc-context/skills:ro\"#"
if grep -qE '^  - ".*/\.claude/skills:/home/agent/\.rc-context/skills:ro"$' "$CONF_A2"; then
  _dry_run "$CONF_A2"
  dups=$(_guest_paths "$CONF_A2" | grep -v '^$' | sort | uniq -d)
  n=$(_guest_paths "$CONF_A2" | grep -cxF "/home/agent/.rc-context/skills")
  if [[ $RCODE -eq 0 && -z "$dups" && "$n" -eq 1 ]]; then
    pass "(a) the skills row uncommented: exit 0 and /home/agent/.rc-context/skills named exactly once (no rc duplicate)"
  else
    fail "(a) filled skills row: exit ${RCODE}, dups='${dups}', named ${n}x: $(tail -3 <<<"$OUT")"
  fi
else
  fail "(a) fixture: the skills row was not uncommented"
fi
if grep -q 'does not mount ~/.claude\|mounts ~/.claude/skills itself' <<<"$OUT"; then
  fail "(a) a Claude-home mount warning fired on the template: $(grep 'Warning: cage config' <<<"$OUT" | head -2)"
else
  pass "(a) no Claude-home mount warning on the template"
fi
_no_side_effects "(a)"

# rip-cage-p4ss.7: the narrowed projects mount sits one level below
# ~/.claude/projects, so msb would create that parent root-owned and init's
# -workspace link would fail with Permission denied (seen live). The image
# pre-creates it as agent so the parent exists before the mount.
if grep -qE '^RUN mkdir -p .*/home/agent/\.claude/projects' "${REPO_ROOT}/cage/Dockerfile"; then
  pass "(a) image pre-creates ~/.claude/projects (agent-owned parent of the narrowed mount)"
else
  fail "(a) cage/Dockerfile does not pre-create /home/agent/.claude/projects"
fi

# =============================================================================
# (b) a config WITHOUT the two session lines: boots (dry-run 0) and warns,
#     naming each line to add
# =============================================================================
echo ""
echo "=== (b) config missing the session lines ==="
CONF_B="${T}/b.yaml"
_conf_from_template "$CONF_B" \
  -e '\#/.claude/projects/.*:/home/agent/.claude/projects/.*"#d' \
  -e '\#/.claude/sessions/.*:/home/agent/.claude/sessions[":]#d'
_dry_run "$CONF_B"
if [[ $RCODE -eq 0 ]]; then pass "(b) rc up --dry-run still exits 0 (warn, never refuse)"; else fail "(b) exit ${RCODE}"; fi
for _sub in projects sessions; do
  if [[ "$_sub" == projects ]]; then _want="\"${H}/.claude/projects/${KEY}:/home/agent/.claude/projects/${KEY}:nosuid\""
  else _want="\"${H}/.claude/sessions/[^/:\"]+:/home/agent/.claude/sessions:nosuid\""; fi
  if grep -qF "does not mount ~/.claude/${_sub}" <<<"$OUT" \
      && grep -qE -- "$_want" <<<"$OUT"; then
    pass "(b) warning names the missing ~/.claude/${_sub} line"
  else
    fail "(b) no warning naming ~/.claude/${_sub}: $(grep -i warning <<<"$OUT" | head -3)"
  fi
done
n=$(_guest_paths "$CONF_B" | grep -cxF "/home/agent/.claude/projects/${KEY}")
if [[ "$n" -eq 0 ]]; then pass "(b) rc added no projects mount of its own"; else fail "(b) rc still appends a projects mount (${n})"; fi
_no_side_effects "(b)"

# =============================================================================
# (c) a PRE-mxr8 config still carrying the old skills line (a mount AT the
#     destination): rc has no skills guard now (rip-cage-1spv); init leaves the
#     mount in place and says so
# =============================================================================
echo ""
echo "=== (c) config carrying the legacy skills line ==="
CONF_C="${T}/c.yaml"
_conf_from_template "$CONF_C" \
  -e "s#^  - \"${WS}:/workspace[^\"]*\"#&\\
  - \"${H}/.claude/skills:/home/agent/.claude/skills:ro\"#"
if ! grep -qF "${H}/.claude/skills:/home/agent/.claude/skills:ro" "$CONF_C"; then
  fail "(c) fixture: legacy skills line was not inserted"
fi
_dry_run "$CONF_C"
if [[ $RCODE -eq 0 ]]; then pass "(c) rc up --dry-run exits 0"; else fail "(c) exit ${RCODE}"; fi
if grep -qF "mounts ~/.claude/skills itself" <<<"$OUT"; then
  fail "(c) rc still carries a guard against a skills mount"
else
  pass "(c) no rc guard against the config's skills mount (init handles it)"
fi
_no_side_effects "(c)"

# =============================================================================
# (d) a config mounting ~/.claude/projects/<X> with X != the computed key: warned
#     (rip-cage-p4ss.7 QA fold-in) -- host persistence is silently lost otherwise
# =============================================================================
echo ""
echo "=== (d) config mounting the wrong project key ==="
CONF_D="${T}/d.yaml"
_conf_from_template "$CONF_D" -e "s#projects/${KEY}#projects/-wrong-key#g"
_dry_run "$CONF_D"
if [[ $RCODE -eq 0 ]]; then pass "(d) rc up --dry-run exits 0 (warn, never refuse)"; else fail "(d) exit ${RCODE}"; fi
if grep -qF "${H}/.claude/projects/${KEY}:/home/agent/.claude/projects/${KEY}" <<<"$OUT" \
    && grep -qF "does not mount ~/.claude/projects/${KEY}" <<<"$OUT"; then
  pass "(d) warning names the expected key and the line to write"
else
  fail "(d) no wrong-key warning naming ${KEY}: $(grep -i warning <<<"$OUT" | head -3)"
fi

# =============================================================================
# (e) a legacy config mounting the WHOLE projects and sessions dirs: stays bound
#     (no missing-mount warning) but one warning names the cross-project
#     exposure and the two narrowed lines
# =============================================================================
echo ""
echo "=== (e) legacy whole-dir lines ==="
CONF_E="${T}/e.yaml"
_conf_from_template "$CONF_E" \
  -e "s#projects/${KEY}:/home/agent/.claude/projects/${KEY}#projects:/home/agent/.claude/projects#" \
  -e "s#sessions/mxr8-test:#sessions:#"
_dry_run "$CONF_E"
if [[ $RCODE -eq 0 ]]; then pass "(e) rc up --dry-run exits 0"; else fail "(e) exit ${RCODE}"; fi
if grep -qF 'does not mount ~/.claude' <<<"$OUT"; then
  fail "(e) a legacy whole-dir config was reported as unbound"
else
  pass "(e) legacy whole-dir config still counts as bound"
fi
if [[ $(grep -c 'mounts the whole ~/.claude' <<<"$OUT") -eq 1 ]] \
    && grep -qF "${H}/.claude/projects/${KEY}:/home/agent/.claude/projects/${KEY}" <<<"$OUT" \
    && grep -qF "${H}/.claude/sessions/" <<<"$OUT"; then
  pass "(e) one warning names the exposure and both narrowed lines"
else
  fail "(e) no (single) legacy whole-dir warning: $(grep -i warning <<<"$OUT" | head -3)"
fi

# =============================================================================
# (g) rip-cage-2slc: a config mounting the WHOLE ~/.claude (rw) is UNSUPPORTED
#     (ADR-027 D5). rc up warns exactly once, names the template's two narrowed
#     lines, says nothing false about persistence, and does nothing else. Text
#     and --output json; the template fixture prints neither warning.
# =============================================================================
echo ""
echo "=== (g) whole ~/.claude mount (unsupported posture) ==="
CONF_G="${T}/g.yaml"
_conf_from_template "$CONF_G" \
  -e '\#/.claude/projects/.*:/home/agent/.claude/projects/.*"#d' \
  -e "s#^  - \"[^\"]*/.claude/sessions/[^\"]*:/home/agent/.claude/sessions[^\"]*\"#  - \"${H}/.claude:/home/agent/.claude\"#"
if ! grep -qF "\"${H}/.claude:/home/agent/.claude\"" "$CONF_G"; then fail "(g) fixture: whole-~/.claude line was not inserted"; fi
CONF_G2="${T}/g2.yaml"   # whole mount PLUS the narrowed lines: still one warning
_conf_from_template "$CONF_G2" \
  -e "s#^  - \"${WS}:/workspace[^\"]*\"#&\\
  - \"${H}/.claude:/home/agent/.claude\"#"
for _fx in "$CONF_G" "$CONF_G2"; do
  _tag="(g:$(basename "$_fx" .yaml))"
  for _fmt in text json; do
    : > "$CALL_LOG"
    if [[ "$_fmt" == json ]]; then _extra=(--output json); else _extra=(); fi
    OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_fx" PATH="${BIN}:${PATH}" \
          bash "$RC" up --dry-run "${_extra[@]}" "$WS" 2>&1 </dev/null)
    RCODE=$?
    if [[ $RCODE -eq 0 ]]; then pass "${_tag} ${_fmt}: rc up --dry-run exits 0 (warn, never refuse)"; else fail "${_tag} ${_fmt}: exit ${RCODE}: $(tail -3 <<<"$OUT")"; fi
    if grep -qF "rc up --replace" <<<"$OUT"; then pass "${_tag} ${_fmt}: warning says to apply with rc up --replace"; else fail "${_tag} ${_fmt}: no rc up --replace in the warning"; fi
    if grep -qE "bypassPermissions|CAGE_HOST_ADDR" <<<"$(grep -A9 "^Warning: cage config" <<<"$OUT")"; then fail "${_tag} ${_fmt}: warning uses insider terms"; else pass "${_tag} ${_fmt}: warning in plain words"; fi
    nw=$(grep -c '^Warning: cage config' <<<"$OUT")
    if [[ "$nw" -eq 1 ]] && grep -q '^Warning: cage config .*UNSUPPORTED' <<<"$OUT"; then
      pass "${_tag} ${_fmt}: exactly one warning, naming the posture UNSUPPORTED"
    else
      fail "${_tag} ${_fmt}: want exactly one UNSUPPORTED warning, got ${nw}: $(grep '^Warning: cage config' <<<"$OUT" | cut -c1-120)"
    fi
    if grep -qF "\"${H}/.claude/projects/${KEY}:/home/agent/.claude/projects/${KEY}:nosuid\"" <<<"$OUT" \
        && grep -qE -- "\"${H}/.claude/sessions/[^/:\"]+:/home/agent/.claude/sessions:nosuid\"" <<<"$OUT"; then
      pass "${_tag} ${_fmt}: warning names both narrowed template lines"
    else
      fail "${_tag} ${_fmt}: narrowed lines not named: $(grep '^Warning: cage config' <<<"$OUT" | cut -c1-200)"
    fi
    if grep -qE 'will not survive|does not mount ~/.claude|mounts the whole ~/.claude/|will not persist' <<<"$OUT"; then
      fail "${_tag} ${_fmt}: a contradicting persistence/legacy-exposure warning fired: $(grep -E 'will not survive|does not mount|mounts the whole' <<<"$OUT" | cut -c1-120)"
    else
      pass "${_tag} ${_fmt}: no false persistence / legacy-exposure warning"
    fi
    _no_side_effects "${_tag} ${_fmt}"
  done
done
# the shipped template prints neither the posture warning nor a persistence one
for _fmt in text json; do
  if [[ "$_fmt" == json ]]; then _extra=(--output json); else _extra=(); fi
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$CONF_A" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "${_extra[@]}" "$WS" 2>&1 </dev/null)
  if grep -qE 'UNSUPPORTED|will not survive|will not persist' <<<"$OUT"; then
    fail "(g:template) ${_fmt}: warning fired on the shipped template"
  else
    pass "(g:template) ${_fmt}: neither warning on the shipped template"
  fi
done

# =============================================================================
# (f) key encoding matches host Claude: every non-alphanumeric byte -> '-'
# =============================================================================
echo ""
echo "=== (f) key encoding ==="
WSF="${T}/proj C.d_x"
mkdir -p "$WSF"
_want_key=$(printf '%s' "$WSF" | sed 's#[^A-Za-z0-9]#-#g')
OUTF=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$CONF_A" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$WSF" 2>&1 </dev/null)
if grep -qF "Would set RC_HOST_PROJECT_KEY=${_want_key} " <<<"$OUTF" && [[ "$_want_key" == *proj-C-d-x ]]; then
  pass "(f) 'proj C.d_x' -> '...proj-C-d-x' (space and underscore encoded)"
else
  fail "(f) key not ${_want_key}: $(grep RC_HOST_PROJECT_KEY <<<"$OUTF")"
fi

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

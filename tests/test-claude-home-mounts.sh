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
# Every `rc up` here but (a)'s one _real_run is --dry-run, and all run behind fake docker + msb PATH shims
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

# The stock default image's descriptor: floor boot.json + claude and pi fragments
# (the floor file names no tool, rip-cage-n7kw.11.6).
# shellcheck source=tests/_default-descriptor.sh
source "${REPO_ROOT}/tests/_default-descriptor.sh"
rc_default_descriptor "${T}/default-boot.json" || exit 1

CALL_LOG="${T}/calls.log"
BIN="${T}/bin"
mkdir -p "$BIN"
for _tool in docker msb; do
  cat > "${BIN}/${_tool}" <<FAKEEOF
#!/usr/bin/env bash
echo "${_tool} \$*" >> "${CALL_LOG}"
# rip-cage-n7kw.16.3: the stock image's boot descriptor (its tools[].state)
[[ "\${1:-}" == run && "\${!#}" == "cat /etc/rip-cage/boot.json" ]] && { cat "${T}/default-boot.json"; exit 0; }
exit 0
FAKEEOF
  chmod +x "${BIN}/${_tool}"
done
# rip-cage-iq8m: the fake msb answers rc up's backend check (msb context .kind = local).
# shellcheck disable=SC2016  # single-quoted on purpose: the fake expands it at call time
{ head -n 1 "${BIN}/msb"; echo '[[ "${1:-}" == "context" ]] && { echo '"'"'{"kind":"local","source":"default"}'"'"'; exit 0; }'; tail -n +2 "${BIN}/msb"; } > "${BIN}/msb.new" && mv "${BIN}/msb.new" "${BIN}/msb" && chmod +x "${BIN}/msb"

H="${T}/home"
WS="${T}/ws"
mkdir -p "$H/.claude/skills/demo" "$WS" "$H/.config/rip-cage/secrets"
# Claude's project key (the claude hook derives it from RC_HOST_WORKSPACE): every non-alphanumeric as -.
KEY=$(printf '%s' "$WS" | tr -c 'A-Za-z0-9' '-')
# pi's session-dir name for the project (rip-cage-78m3): -- + the path without
# its leading /, each / as -, + --.
PI_KEY="--$(printf '%s' "${WS#/}" | tr '/' '-')--"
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
      -e "s#<PI_PROJECT_KEY>#${PI_KEY}#g" \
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

# _real_run CONF -> OUT, RCODE: rc up without --dry-run, same fakes.
_real_run() {
  OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$1" PATH="${BIN}:${PATH}" \
        bash "$RC" up "$WS" 2>&1 </dev/null)
  RCODE=$?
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
if [[ ! -e "${H}/.claude/sessions/mxr8-test" && ! -e "${H}/.claude/projects/${KEY}" && ! -e "${H}/.pi/agent/sessions/${PI_KEY}" ]] \
  && grep -qF "Would create host directory ${H}/.claude/sessions/mxr8-test " <<<"$OUT"; then
  pass "(a) the dry run names the session dirs it would create and makes none (rip-cage-b8kd.6)"
else
  fail "(a) dry run: $(find "${H}/.claude" "${H}/.pi" -type d 2>&1 | tr '\n' ' ') / $(grep 'Would create' <<<"$OUT")"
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
# rip-cage-78m3: pi's conversations survive a recreate the same way, from one
# narrow row per project (pi declares ~/.pi/agent/sessions as state).
n=$(_guest_paths "$CONF_A" | grep -cxF "/home/agent/.pi/agent/sessions/--workspace--")
if [[ "$n" -eq 1 ]]; then pass "(a) pi's /workspace session dir mounted exactly once"; else fail "(a) pi's /workspace session dir mounted ${n} times"; fi
if grep -qE '/\.pi/agent/sessions:/' "$CONF_A"; then
  fail "(a) template mounts the whole ~/.pi/agent/sessions dir"
else
  pass "(a) template mounts no whole pi sessions dir"
fi
if grep -q 'keeps state at\|mounts ~/.claude/skills itself' <<<"$OUT"; then
  fail "(a) a Claude-home mount warning fired on the template: $(grep 'Warning: cage config' <<<"$OUT" | head -2)"
else
  pass "(a) no Claude-home or unpersisted-state warning on the template"
fi
_no_side_effects "(a)"
# The real create path, behind the same fakes, does make them.
_real_run "$CONF_A"
if [[ -d "${H}/.claude/sessions/mxr8-test" && -d "${H}/.claude/projects/${KEY}" ]]; then
  pass "(a) rc seeded the per-cage sessions dir and the project-key dir the config mounts"
else
  fail "(a) host mount sources missing: $(find "${H}/.claude/sessions" "${H}/.claude/projects" -maxdepth 1 2>&1 | tr '\n' ' ')"
fi
if [[ -d "${H}/.pi/agent/sessions/${PI_KEY}" ]]; then
  pass "(a) rc seeded pi's project session dir the config mounts"
else
  fail "(a) host pi session dir ${H}/.pi/agent/sessions/${PI_KEY} missing"
fi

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
#     naming the tool and each declared dir it does not persist. Since
#     rip-cage-n7kw.16.3 the warning is generic (rc names no agent): it names
#     what the image declares (tools[].state), not a filled-in line.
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
  if grep -qF "claude keeps state at /home/agent/.claude/${_sub}, but cage config ${CONF_B} mounts nothing there" <<<"$OUT"; then
    pass "(b) warning names claude and /home/agent/.claude/${_sub}"
  else
    fail "(b) no warning naming /home/agent/.claude/${_sub}: $(grep -i warning <<<"$OUT" | head -3)"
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
# (d)(e)(g) Claude-specific shapes -- a projects/<other key> row, the legacy
#     whole projects/sessions rows, a whole ~/.claude row -- all persist SOME
#     host dir at, above or below the declared one, so rc prints no state
#     warning and boots them (exit 0). Naming the shape is the claude recipe's
#     hook's job at boot since rip-cage-n7kw.16.3 (stamped): tests/
#     test-claude-hook-state-shapes.sh W2-W4. rc prints none of its retired
#     Claude-shape lines here.
# =============================================================================
echo ""
echo "=== (d)(e)(g) Claude-specific shapes: rc boots them silently ==="
CONF_D="${T}/d.yaml"
_conf_from_template "$CONF_D" -e "s#projects/${KEY}#projects/-wrong-key#g"
CONF_E="${T}/e.yaml"
_conf_from_template "$CONF_E" \
  -e "s#projects/${KEY}:/home/agent/.claude/projects/${KEY}#projects:/home/agent/.claude/projects#" \
  -e "s#sessions/mxr8-test:#sessions:#"
CONF_G="${T}/g.yaml"
_conf_from_template "$CONF_G" \
  -e '\#/.claude/projects/.*:/home/agent/.claude/projects/.*"#d' \
  -e "s#^  - \"[^\"]*/.claude/sessions/[^\"]*:/home/agent/.claude/sessions[^\"]*\"#  - \"${H}/.claude:/home/agent/.claude\"#"
if ! grep -qF "\"${H}/.claude:/home/agent/.claude\"" "$CONF_G"; then fail "(g) fixture: whole-~/.claude line was not inserted"; fi
for _fx in "$CONF_D" "$CONF_E" "$CONF_G"; do
  _tag="($(basename "$_fx" .yaml))"
  for _fmt in text json; do
    : > "$CALL_LOG"
    if [[ "$_fmt" == json ]]; then _extra=(--output json); else _extra=(); fi
    OUT=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$_fx" PATH="${BIN}:${PATH}" \
          bash "$RC" up --dry-run "${_extra[@]}" "$WS" 2>&1 </dev/null)
    RCODE=$?
    if [[ $RCODE -eq 0 ]]; then pass "${_tag} ${_fmt}: rc up --dry-run exits 0"; else fail "${_tag} ${_fmt}: exit ${RCODE}: $(tail -3 <<<"$OUT")"; fi
    if grep -qE 'keeps state at|UNSUPPORTED|does not mount ~/.claude|mounts the whole ~/.claude' <<<"$OUT"; then
      fail "${_tag} ${_fmt}: rc printed a state or Claude-shape warning: $(grep -E 'keeps state|UNSUPPORTED|does not mount|mounts the whole' <<<"$OUT" | cut -c1-160)"
    else
      pass "${_tag} ${_fmt}: no rc state or Claude-shape warning (persisted; the hook names the shape)"
    fi
    _no_side_effects "${_tag} ${_fmt}"
  done
done

# =============================================================================
# (f) the hook gets the host project path, which it encodes into the key itself
#     (encoding: tests/test-claude-hook-state-shapes.sh K1)
# =============================================================================
echo ""
echo "=== (f) RC_HOST_WORKSPACE ==="
WSF="${T}/proj C.d_x"
mkdir -p "$WSF"
OUTF=$(HOME="$H" XDG_CONFIG_HOME="${H}/.config" RC_CAGE_CONF="$CONF_A" PATH="${BIN}:${PATH}" \
        bash "$RC" up --dry-run "$WSF" 2>&1 </dev/null)
if grep -qF "Would set RC_HOST_WORKSPACE=${WSF} (" <<<"$OUTF" && ! grep -q RC_HOST_PROJECT_KEY <<<"$OUTF"; then
  pass "(f) dry-run names RC_HOST_WORKSPACE=<host path> and no RC_HOST_PROJECT_KEY"
else
  fail "(f) $(grep RC_HOST_ <<<"$OUTF")"
fi

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

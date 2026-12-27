#!/usr/bin/env bash
# test-rc-decomposition-structure.sh — post-split structural harness for the
# rc monolith -> cli/*.sh + cli/lib/*.sh decomposition (rip-cage-gto1).
#
# These are the DEFERRED structural tests the decomposition harness
# (docs/2026-07-08-rc-decomposition-harness.md rev.2, sections 3(ii)/3(v)/5/6)
# could not be built until the modules existed. They assert the split's
# structural invariants; the golden-master (tests/golden-master/) + the
# existing seam tests (test-up-run-args-*.sh, test-up-validate-warning-seam.sh,
# test-reload-exit-trap-seam.sh) cover BEHAVIOR. This file covers STRUCTURE.
#
# Run from repo root: bash tests/test-rc-decomposition-structure.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
FAILURES=0

pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2 -- $3"; FAILURES=$((FAILURES + 1)); }

echo "=== test-rc-decomposition-structure.sh — post-split structural invariants ==="
echo ""

# ---------------------------------------------------------------------------
# (a) Per-module strict-mode: no cli/*.sh or cli/lib/*.sh module may set
#     `set -euo pipefail` itself -- the shim (rc) owns strict mode exactly
#     once (map hazard 2 / harness 3iv). A module that added it would flip
#     strict mode ON the moment ANY test sources that module directly.
# ---------------------------------------------------------------------------
echo "=== (a) Per-module strict-mode: cli/*.sh and cli/lib/*.sh must NOT set -euo pipefail ==="

_offenders=$(grep -lE '^[[:space:]]*set[[:space:]]+-[a-zA-Z]*e[a-zA-Z]*([[:space:]]|$)' "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh 2>/dev/null || true)
if [[ -z "$_offenders" ]]; then
  pass "(a)" "no cli/*.sh or cli/lib/*.sh module sets strict/errexit mode"
else
  fail "(a)" "module(s) set strict mode -- shim must own it exactly once" "offenders: ${_offenders}"
fi

echo ""

# Shared by (b2), (c), (c2) and (f): the function names defined in rc + cli/*.sh
# + cli/lib/*.sh, read from the files themselves, and a comment stripper.
_code_files=("$RC" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh)
_defined=$(grep -hoE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "${_code_files[@]}" | sed 's/()$//' | sort)
_strip_comments() { sed -E 's/^[[:space:]]*#.*//; s/[[:space:]]#[[:space:]].*//' "$@"; }

# ---------------------------------------------------------------------------
# (b2) No function name is defined twice across the split. A second definition
#     silently shadows the first, whichever file is sourced last.
# ---------------------------------------------------------------------------
echo "=== (b2) No function is defined twice ==="

_dup_names=$(uniq -d <<<"$_defined")
if [[ -z "$_dup_names" ]]; then
  pass "(b2)" "no function name is defined in more than one file"
else
  fail "(b2)" "function name(s) defined more than once across the split" "dup: ${_dup_names}"
fi

echo ""

# ---------------------------------------------------------------------------
# (c) declare -F reachability: after sourcing the shim (exposing functions only
#     -- no dispatch, since rc is sourced not executed here), every function
#     defined on disk must be reachable. A module dropped from rc's source list
#     still has its definitions on disk, so each of them is named here.
# (c2) Every helper that is CALLED is defined. This is what notices a rename
#     that missed a caller, which a list derived from the definitions cannot.
#     The two together replace a hand-kept count and name list (rip-cage-r69f.27).
#
#     Each line is cut into commands at ; & | ( ) { } ! and `. Leading keywords
#     and VAR=value prefixes are dropped; the first word and any bare words right
#     after it are the names called, so `_wrapper _fn` counts for both. A helper
#     name starts with `_` and a lower-case letter, or with a word in
#     _public_words (cmd_, check_, json_ ...), or is `log` or `usage`, so jq words
#     and external commands are not mistaken for one. That word list is written
#     out, not derived: derived, deleting the only json_ function would also stop
#     the search for its callers. A new first word fails until added. A quoted
#     string that is exactly a `_` name counts too: a table in
#     cli/lib/protected_paths.sh calls by such names.
#     (c2) also fails on a function seen called nowhere.
#
#     It reads text, not bash, so it has limits. NOT seen, for example: a name
#     after a non-word argument (`_run_with_timeout 5 _fn`), after a redirect, or
#     inside a longer string. A miss stays quiet when the same function is also
#     called in a readable way. A helper-like word that is no call (a case label
#     `_x)`) is a false alarm.
# ---------------------------------------------------------------------------
echo "=== (c) every function defined in rc + cli/*.sh + cli/lib/*.sh is reachable after sourcing rc; every helper called is defined ==="

_missing=""
# shellcheck disable=SC1090
source "$RC"
for _fn in $_defined; do
  declare -F "$_fn" >/dev/null 2>&1 || _missing="${_missing} ${_fn}"
done
_defined_count=$(grep -c . <<<"$_defined")

# cmd_up on the list: an empty or broken derivation must not pass as "none missing".
if [[ " ${_defined//$'\n'/ } " != *" cmd_up "* ]]; then
  fail "(c)" "could not derive the function list from the files" "cmd_up is not among ${_defined_count} name(s)"
elif [[ -z "$_missing" ]]; then
  pass "(c)" "all ${_defined_count} functions defined in rc + cli/*.sh + cli/lib/*.sh are declare -F reachable after sourcing rc"
else
  fail "(c)" "function(s) defined on disk but NOT reachable after sourcing rc" "missing:${_missing}"
fi

_public_words='check|cmd|container|json|resolve|validate|verify'
_unlisted_words=$(grep -vE "^(_|(${_public_words})_|(log|usage)\$)" <<<"$_defined" | paste -sd' ' -)
# shellcheck disable=SC2016  # the backtick is a character to split on
_called=$(_strip_comments "${_code_files[@]}" | sed -E 's/\(\([^()]*\)\)/@@/g; s/\(\(/@@/g; s/\$\{[^{}()]*\}/@/g; s/\$\{[#!]?[A-Za-z0-9_]+/@/g; /^[A-Za-z_][A-Za-z0-9_]*\(\)/s/^[^{]*//; /^[[:space:]]*local /s/("[[:space:]]+_[A-Za-z0-9_]+)+$//' \
  | tr ';&|(){}!`' '\n' \
  | sed -E -e ':a' -e 's/^("?[[:space:]]+|(if|elif|then|else|while|until|do|time|exec)[[:space:]]+|[A-Za-z_][A-Za-z0-9_]*=("[^"]*"|[^[:space:]"]*)[[:space:]]+)//' -e 'ta' \
  | grep -vE '^(local|declare|readonly|unset|export|for|read|case)[[:space:]]' \
  | grep -oE '^[A-Za-z_][A-Za-z0-9_]*([[:space:]]+[A-Za-z_][A-Za-z0-9_]*)*([[:space:]]|$)' \
  | tr -s '[:space:]' '\n' | grep -E "^(_[a-z]|(${_public_words})_|(log|usage)\$)" | sort -u)
_called=$(sort -u <(printf '%s\n' "$_called") <(_strip_comments "${_code_files[@]}" | grep -oE '"_[a-z][A-Za-z0-9_]*"' | tr -d '"'))
_undefined=$(comm -23 <(printf '%s\n' "$_called") <(uniq <<<"$_defined") | paste -sd' ' -)
# The three _msb_flags_* have no caller in rc or cli/ (retirement: rip-cage-eovq).
_uncalled=$(comm -13 <(printf '%s\n' "$_called") <(uniq <<<"$_defined") \
  | grep -vxE '_msb_flags_(generate|prepare_secret_env|preflight_secret_env)' | paste -sd' ' -)
if [[ " ${_called//$'\n'/ } " != *" cmd_up "* || " ${_called//$'\n'/ } " != *" _msb_exec "* ]]; then
  fail "(c2)" "could not derive the called names from the files" "cmd_up or _msb_exec is not among them"
elif [[ -n "$_unlisted_words" ]]; then
  fail "(c2)" "function name(s) whose first word is not in _public_words, so their callers would go unseen: add the word" "names: ${_unlisted_words}"
elif [[ -n "$_uncalled" ]]; then
  fail "(c2)" "function(s) defined but seen called nowhere: dead, or called in a shape this check cannot read" "uncalled: ${_uncalled}${_undefined:+; undefined: ${_undefined}}"
elif [[ -z "$_undefined" ]]; then
  pass "(c2)" "every helper called in rc + cli/*.sh + cli/lib/*.sh is defined ($(grep -c . <<<"$_called") names)"
else
  fail "(c2)" "helper(s) called but defined nowhere (a rename that missed a caller?)" "undefined: ${_undefined}"
fi

echo ""

# ---------------------------------------------------------------------------
# (d) RETIRED: the up<->reload coupling canary (rip-cage-ely4.10 / ADR-031 D3).
#
#     It watched for up.sh-defined functions creeping into cli/reload.sh, which
#     was allowed exactly two: `cmd_up` (reload's cold-recreate re-entered the
#     one create pipeline instead of hand-rolling a second one) and
#     `_up_converge_needed` (both sides asked "has this config changed?" of the
#     same predicate).
#
#     `rc reload` folded into `rc up --replace` and cli/reload.sh is deleted, so
#     there is no second module left to couple: the property this canary
#     defended -- one create pipeline, one has-it-changed predicate -- now holds
#     by construction rather than by assertion. A resurrected reload helper
#     that rc sources and calls would pass: check (c) derives its list.
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# (e) Source-order + top-level globals (harness 3v): after sourcing the shim,
#     all top-level globals interspersed among the original function defs
#     (map found 5; a 6th -- WS_CONFIG_HOSTILE_KEY/VAL -- surfaced during
#     implementation) must be set BEFORE dispatch, proving the shim sources
#     every module (running its top-level init code) ahead of flag-parse.
#
#     (rip-cage-3vj2 / S4, ADR-029 D2: _EGRESS_BASELINE_HOSTS and
#     _UP_EGRESS_MODE were deleted with the in-cage egress engine -- 4
#     globals remain, down from 6.)
#
#     Dropped 4 -> 3 by rip-cage-ely4.9 (ADR-031 D2): RC_CONFIG_SUPPORTED_VERSION_MAX
#     was cli/lib/config.sh's schema-version ceiling, deleted with the rest of
#     the layered config schema. No replacement global was introduced --
#     cli/lib/protected_paths.sh and cli/up.sh's --conf machinery carry no
#     top-level state of their own.
# ---------------------------------------------------------------------------
# rip-cage-ely4.9 shrank this check from three globals to one. _UP_DCG_CONFIG_PATH
# and _RC_RELOAD_ELIGIBLE_PATHS both retired with the config layer that fed them
# (ADR-031 D2). The check still earns its place on the one that remains: what it
# proves is the SOURCING ORDER — that `rc` defines module-level state before the
# dispatch table runs — and one uninitialized global under `set -u` breaks that
# just as loudly as three did.
echo "=== (e) Top-level globals initialized before dispatch ==="

_globals_result=$(bash -c '
  # shellcheck disable=SC1090
  source "'"$RC"'"
  _fail=0
  [[ -v WS_CONFIG_HOSTILE_KEY ]] || { echo "MISSING:WS_CONFIG_HOSTILE_KEY"; _fail=1; }
  [[ "$_fail" -eq 0 ]] && echo "OK"
')
if [[ "$_globals_result" == "OK" ]]; then
  pass "(e)" "the top-level global is set before dispatch (sourcing order correct)"
else
  fail "(e)" "one or more top-level globals not set before dispatch" "${_globals_result}"
fi

echo ""

# ---------------------------------------------------------------------------
# (f) Boundary validation (harness 5): every function defined in cli/lib/
#     must be called from >=2 distinct cli/*.sh module files, OR be reachable
#     from another cli/lib/ member (the F7 closure) -- otherwise it has no
#     business being lib/ instead of living with its single caller module.
# ---------------------------------------------------------------------------
echo "=== (f) Boundary validation: every lib/ function is a genuine cross-module or closure member ==="

# Functions that already broke rule (f) when it stopped counting a function's
# own comments as a caller (rip-cage-r69f.27). FROZEN: this list only shrinks. A
# new offender fails, and so does an entry that no longer offends (delete it).
# The three _msb_flags_* have no caller in rc or cli/ at all: a test-only
# library whose retirement is rip-cage-eovq.
_LIB_RULE_KNOWN="resolve_name_for_destroy _container_multiplexer _rc_uptime_from_state \
_rc_source_path_missing_hint check_docker _git_classify_repos _git_exec_covers _beads_exec_covers _beads_create_missing _beads_stray_store \
_rc_socket_path_check _rc_python3_check _host_tools_gatekeeper_start \
_host_tools_gatekeeper_restart _host_tools_state_dir_remove _host_tools_presence_drift \
_host_tools_doctor_state _msb_flags_generate _msb_flags_prepare_secret_env \
_msb_flags_preflight_secret_env check_msb check_msb_floor _msb_image_is_current \
_msb_image_drift_status _msb_exec_interactive _msb_start _msb_stop_graceful \
_msb_denied_domains_from_trace_log _msb_secret_violations_from_trace_log _rc_state_decls \
_rc_state_undeclared _rc_state_unpersisted _msb_volume_remove check_jq usage \
_protected_paths_conf_outside_mounts _protected_paths_conf_rc_dir_mount _protected_paths_conf_secrets_dir_mount \
_protected_paths_conf_authority_dir_mount _protected_paths_conf_host_src_refuse \
_mount_src_authority_warn"

_f_tmp=$(mktemp -d) || { echo "FAIL (f): mktemp failed"; exit 1; }
mkdir "${_f_tmp}/mod"
for _f_file in "${REPO_ROOT}"/cli/*.sh; do
  _strip_comments "$_f_file" >"${_f_tmp}/mod/$(basename "$_f_file")"
done
_strip_comments "${REPO_ROOT}"/cli/lib/*.sh >"${_f_tmp}/lib"

_boundary_violations=""
_f_seen_known=" "
for _libfile in "${REPO_ROOT}"/cli/lib/*.sh; do
  while IFS= read -r _fn; do
    [[ -z "$_fn" ]] && continue
    # distinct cli/*.sh MODULE files (not lib/) whose code names it
    _module_files=$(grep -lw -- "$_fn" "${_f_tmp}"/mod/*.sh)
    _module_hits=$(grep -c . <<<"$_module_files")
    [[ "$_module_hits" -ge 2 ]] && continue  # genuine cross-module helper
    # occurrences in lib/ code, minus the definition line: a remainder means
    # other lib code reaches it (F7 closure member)
    _lib_occurrences=$(grep -ow -- "$_fn" "${_f_tmp}/lib" | wc -l | tr -d ' ')
    [[ $((_lib_occurrences - 1)) -ge 1 ]] && continue
    if [[ " $_LIB_RULE_KNOWN " == *" ${_fn} "* ]]; then
      _f_seen_known="${_f_seen_known}${_fn} "
      continue
    fi
    # One calling module and no lib-internal caller: the function belongs with
    # that module, not in lib/. None: it is dead.
    if [[ "$_module_hits" -eq 1 ]]; then
      _boundary_violations="${_boundary_violations} ${_fn}(in $(basename "$_libfile"), single caller module: $(basename "$_module_files"))"
    else
      _boundary_violations="${_boundary_violations} ${_fn}(in $(basename "$_libfile"))"
    fi
  done < <(grep -oE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$_libfile" | sed 's/()$//')
done
rm -rf "${_f_tmp}"

if [[ -z "$_boundary_violations" ]]; then
  pass "(f)" "every cli/lib/ function is a >=2-module helper, lib-closure-reachable, or on the frozen list"
else
  fail "(f)" "lib function(s) with no cross-module caller and no lib-internal caller (dead lib code?)" "${_boundary_violations}"
fi
_f_stale=""
for _fn in $_LIB_RULE_KNOWN; do
  [[ "$_f_seen_known" == *" ${_fn} "* ]] || _f_stale="${_f_stale} ${_fn}"
done
if [[ -z "$_f_stale" ]]; then
  pass "(f2)" "every entry on (f)'s frozen list still offends"
else
  fail "(f2)" "entries on (f)'s frozen list that no longer offend; delete them" "stale:${_f_stale}"
fi

echo ""

# ---------------------------------------------------------------------------
# (g) cwd-independent + Homebrew libexec-style symlink sourcing (harness
#     7.6): _resolve_script_dir is proven for the flat single-file rc but NOT
#     for the new multi-file sourcing. Symlink rc + cli/ into a scratch bin
#     dir (mimicking /opt/homebrew/bin/rc -> .../libexec/rc) and invoke via
#     the symlink from an unrelated cwd; dispatch must still resolve cli/lib
#     + cli/*.sh correctly regardless of invocation cwd or path.
# ---------------------------------------------------------------------------
echo "=== (g) cwd-independent sourcing incl. Homebrew libexec symlink case ==="

_scratch_bin=$(mktemp -d)
_scratch_libexec="${_scratch_bin}/libexec"
mkdir -p "$_scratch_libexec"
cp "$RC" "${_scratch_libexec}/rc"
cp -R "${REPO_ROOT}/cli" "${_scratch_libexec}/cli"
cp "${REPO_ROOT}/VERSION" "${_scratch_libexec}/VERSION"
ln -s "${_scratch_libexec}/rc" "${_scratch_bin}/rc"
chmod +x "${_scratch_libexec}/rc"

# shellcheck source=tests/_host-sandbox-lib.sh
source "${REPO_ROOT}/tests/_host-sandbox-lib.sh"
_unrelated_cwd=$(_host_scratch_mktemp_d rc-unrelated-cwd)
_symlink_result=$(cd "$_unrelated_cwd" && "${_scratch_bin}/rc" --version 2>&1)
_symlink_exit=$?

if [[ $_symlink_exit -eq 0 && "$_symlink_result" == rc\ version* ]]; then
  pass "(g1)" "rc invoked via a libexec-style symlink from an unrelated cwd dispatches correctly (${_symlink_result})"
else
  fail "(g1)" "symlink-invoked rc failed to dispatch from an unrelated cwd" "exit=${_symlink_exit} output=${_symlink_result}"
fi

# A verb that reads DATA relative to SCRIPT_DIR also needs to resolve
# correctly -- g1 only proves the cli/ sourcing works. `rc schema` was the
# original container-free smoke here; it retired with the config schema
# (rip-cage-ely4.9 / ADR-031 D2), `rc generate-dockerfile` replaced it, and
# that verb retired too (rip-cage-ely4.10 / ADR-031 D3).
#
# The successor is `rc up --dry-run`, which is the RIGHT subject rather than
# merely the remaining one: the protected-paths list it reads
# (share/rip-cage/protected-paths) is a composition input resolved from rc's
# OWN install directory (ADR-031 D5(a)), so a symlinked install that resolved
# it wrong would silently launch cages with no mount-side floor at all. That
# failure is worse than anything the two retired verbs could have shown.
#
# msb is faked (a PATH shim answering only --version) so nothing here reaches a
# real runtime; --dry-run stops before any create anyway.
cp -R "${REPO_ROOT}/manifest" "${_scratch_libexec}/manifest"
cp -R "${REPO_ROOT}/examples" "${_scratch_libexec}/examples"
cp -R "${REPO_ROOT}/cage" "${_scratch_libexec}/cage"
cp -R "${REPO_ROOT}/share" "${_scratch_libexec}/share"

_g2_proj="${_unrelated_cwd}/proj"
mkdir -p "$_g2_proj" "${_unrelated_cwd}/bin"
cat > "${_unrelated_cwd}/bin/msb" <<'G2_SHIM'
#!/usr/bin/env bash
case "${1:-}" in --version) echo "msb 0.8.5-test-shim"; exit 0 ;; list) echo '[]'; exit 0 ;; esac  # list: rip-cage-6s5a, no cages
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }  # rip-cage-iq8m
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
exit 1
G2_SHIM
chmod +x "${_unrelated_cwd}/bin/msb"
cat > "${_unrelated_cwd}/cage.yaml" <<G2_CONF
image: rip-cage:latest
workdir: /workspace
mounts:
  - "${_g2_proj}:/workspace"
network:
  policy: none
  allow:
    - "api.anthropic.com:tcp:443"
G2_CONF

_symlink_up_out=$(cd "$_unrelated_cwd" \
  && PATH="${_unrelated_cwd}/bin:${PATH}" \
     XDG_CONFIG_HOME="${_unrelated_cwd}/.config" \
     RC_CAGE_CONF="${_unrelated_cwd}/cage.yaml" \
     "${_scratch_bin}/rc" up --dry-run "$_g2_proj" 2>&1)
if grep -q '^Would run: msb create' <<<"$_symlink_up_out"; then
  pass "(g2)" "rc up --dry-run (reads share/rip-cage/protected-paths + cage/ + manifest/ via SCRIPT_DIR) works through a libexec symlink from an unrelated cwd"
else
  fail "(g2)" "rc up --dry-run failed through the libexec symlink from an unrelated cwd" "output=${_symlink_up_out}"
fi

rm -rf "$_scratch_bin" "$_unrelated_cwd"

echo ""

# ---------------------------------------------------------------------------
# (h) rip-cage-q4t6: no real `rc build` invocation in the manifest-daemon /
#     agent-mail / cm / security e2e test files builds straight to
#     rip-cage:latest (no -t/--tag, no RC_IMAGE). A bare `rc build` overwrites
#     the operator's working image -- every cage on the host boots from it --
#     so an e2e arm that forgets to scratch-tag its build silently mutates it
#     mid-run. Sibling defect: rip-cage-or84 (consumers trusting :latest
#     mid-run).
#
#     Detection is line-continuation-joined + filtered, not a bare grep, so it
#     is robust against comments, `echo`/`pass`/`fail` prose strings, and the
#     many non-invocation mentions of "rc build" elsewhere in tests/ (see
#     tests/run-host.sh for the noise this
#     guards against). A build counts as SAFE if the joined invocation line
#     carries -t/--tag OR sets RC_IMAGE= (the `IMAGE` default near the top of `rc` -- both set the same $IMAGE
#     cmd_build acts on; RC_IMAGE is the env-var spelling of the same escape).
#
#     SCOPE: originally the four e2e files named in rip-cage-q4t6's producer
#     inventory; rip-cage-d2bo widened this ratchet, per-site, onto 7 more (two since deleted, rip-cage-b8kd.16)
#     files with GENUINE bare-build defects (test-manifest-cross.sh,
#     test-manifest-herdr.sh, test-manifest-source.sh,
#     test-multiplexer-composable.sh,
#     test-multiplexer-config-dynamic.sh --
#     each now builds to a pinned per-run scratch tag via -t/RC_IMAGE, reaped
#     by exact name, never rip-cage:latest). rip-cage-d2bo also read every
#     OTHER out-of-scope site repo-wide and classified each: harmless
#     (fake-docker-shim on PATH, or a manifest that fails cmd_build's
#     pre-Docker validation, so no real `docker build` ever runs) or opt-in
#     (gated behind an explicit RC_E2E_REBUILD=1 operator flag, where
#     rebuilding :latest is exactly what was asked for) -- each such site now
#     carries an inline justification comment at the site itself (never in a
#     lookup table here). Two sites remain unclassified/untouched by design:
#     test-rc-commands.sh's T19/T20 stage-and-restore-the-live-cache sites are
#     carved out to child bead rip-cage-d2bo.2 (different mechanism: it stages
#     msb's actual image cache, not a bare untagged build).
#     A single exemption inside the in-scope set is real and intentional:
#     test-manifest-security.sh's BE2/BE5 hostile arms deliberately build to
#     :latest (no -t) to prove cmd_build's own untag-on-violation safety net
#     against the DEFAULT $IMAGE -- marked inline with `rip-cage-q4t6-exempt`.
# ---------------------------------------------------------------------------
echo "=== (h) rc build invocations in tests/ always pass -t/--tag/RC_IMAGE (rip-cage-q4t6) ==="

# shellcheck disable=SC2016  # awk program
_h_join_awk='
BEGIN { buf=""; startno=0 }
{
  if (buf == "") startno = NR
  cur = $0
  if (buf != "") { cur = buf " " cur }
  if (cur ~ /\\[ \t]*$/) {
    sub(/\\[ \t]*$/, "", cur)
    buf = cur
    next
  }
  print startno ":" cur
  buf = ""
}
'
# shellcheck disable=SC2016  # literal $ in the regex
_h_invoke_re='(\$\{REPO_ROOT\}/rc|\$\{RC\}|\$RC)"?[[:space:]]+build([[:space:]]|$)|\./rc[[:space:]]+build([[:space:]]|$)'
_h_exclude_re='echo|printf|pass[[:space:]]*"|fail[[:space:]]*"|check[[:space:]]*"'
_h_safe_re='(--tag|[[:space:]]-t[[:space:]]|RC_IMAGE=)'
_h_in_scope_files="test-multiplexer-composable.sh"

_h_justify_re='(rip-cage-[a-z0-9.]+ kind-[12] \(|build-ok\()'

_h_in_scope_hits=""
_h_out_of_scope_hits=""
_h_justified_count=0

for _h_file in "${REPO_ROOT}"/tests/*.sh; do
  _h_base=$(basename "$_h_file")
  [[ "$_h_base" == "test-rc-decomposition-structure.sh" ]] && continue
  while IFS=: read -r _h_lineno _h_content; do
    _h_trimmed="${_h_content#"${_h_content%%[![:space:]]*}"}"
    [[ "$_h_trimmed" == \#* ]] && continue
    [[ "$_h_content" =~ $_h_invoke_re ]] || continue
    [[ "$_h_content" =~ $_h_exclude_re ]] && continue
    [[ "$_h_content" =~ $_h_safe_re ]] && continue
    # Exemption: a `rip-cage-q4t6-exempt` marker within the 6 raw lines above
    # the match (BE2/BE5's deliberate :latest-targeting builds).
    if grep -q "rip-cage-q4t6-exempt" <<<"$(sed -n "$(( _h_lineno > 6 ? _h_lineno - 6 : 1 )),${_h_lineno}p" "$_h_file")"; then
      continue
    fi
    # JUSTIFIED-IN-CODE (rip-cage-d2bo): a site the audit read and cleared as
    # kind 1 (fake-shim on PATH, or a manifest that fails cmd_build's
    # pre-Docker validation, so no real `docker build` runs) or kind 2 (gated
    # behind an explicit operator flag, where rebuilding :latest is the point)
    # carries its reasoning as a comment AT THE SITE. Recognising the marker is
    # what makes that reasoning load-bearing instead of decorative: without it
    # every cleared site stayed in the NOTE forever, so the NOTE said nothing
    # about whether a site had been thought about, and a NEW untagged site
    # arriving tomorrow would have been indistinguishable from the 16 already
    # cleared. Deliberately NOT a filename list here -- rip-cage-4cuh's
    # standing constraint is that exemptions live in the code, never in a
    # lookup table the guard carries.
    #
    # Window is 8 raw lines because these justifications are prose blocks and
    # the marker is their FIRST line. Both spellings are accepted: the
    # `<bead-id> kind-N (` form the audit wrote, and a shorter `build-ok(<bead-id>)`
    # for new sites, matching the `swallow-ok(<bead-id>)` convention the
    # scratch-cage teardown guard already uses.
    if grep -qE "$_h_justify_re" \
         <<<"$(sed -n "$(( _h_lineno > 8 ? _h_lineno - 8 : 1 )),${_h_lineno}p" "$_h_file")"; then
      _h_justified_count=$((_h_justified_count + 1))
      continue
    fi
    if [[ " ${_h_in_scope_files} " == *" ${_h_base} "* ]]; then
      _h_in_scope_hits="${_h_in_scope_hits}${_h_base}:${_h_lineno}: ${_h_content}"$'\n'
    else
      _h_out_of_scope_hits="${_h_out_of_scope_hits}${_h_base}:${_h_lineno}: ${_h_content}"$'\n'
    fi
  done < <(awk "$_h_join_awk" "$_h_file")
done

echo "    (h): ${_h_justified_count} out-of-scope site(s) cleared by an inline kind-1/kind-2 justification at the site."

if [[ -n "$_h_out_of_scope_hits" ]]; then
  echo "NOTE (h): bare rc build found OUTSIDE this bead's scoped files, with NO inline justification (follow-up, not a failure here):"
  echo "$_h_out_of_scope_hits" | sed '/^$/d' | sed 's/^/    /'
  echo "    fix: tag the build (-t/--tag/RC_IMAGE, reaped by exact name), or justify it at the site with a '<bead-id> kind-1 (harmless)' / 'build-ok(<bead-id>)' comment in the 8 lines above."
fi

if [[ -z "$_h_in_scope_hits" ]]; then
  pass "(h)" "no bare (untagged, no RC_IMAGE) rc build invocation in the rip-cage-q4t6 scoped e2e files"
else
  fail "(h)" "bare rc build invocation(s) in rip-cage-q4t6 scoped files -- would overwrite rip-cage:latest" "$(echo "$_h_in_scope_hits" | sed '/^$/d' | tr '\n' '; ')"
fi

echo ""

# ---------------------------------------------------------------------------
# (i) rip-cage-043d: mktemp templates whose trailing X-run is followed by a
#     literal suffix are NOT substituted on macOS/BSD mktemp -- the file is
#     created with the literal Xs still in the name, so the "temp" path is
#     actually CONSTANT across runs (collision-prone under shared-host
#     concurrency, see .claude/verification.md's shared-host concurrency
#     row). GNU coreutils mktemp takes a suffix via its own flag and
#     substitutes correctly there, which is why this reads as fine to anyone
#     who learned it on Linux -- this repo runs on macOS/BSD mktemp, so that
#     GNU-only suffix flag must never be reached for here either.
#
#     Detection: any `mktemp` invocation (outside comments) whose trailing
#     X-run (3+ X's) is immediately followed by a literal character -- not
#     the closing quote/paren/backtick or whitespace that legitimately ends
#     a suffix-free template, and not another X. This catches the
#     historically-seen `.ext` form AND any future no-separator suffix like
#     `-XXXXXXbak` -- the match is purely "is there a literal character
#     right after the X-run", not a filename-based extension list.
#
#     SCOPE: ratcheted file by file as each site converts (rip-cage-043d),
#     same enforced-scope shape as case (h) above -- an in-scope hit fails,
#     an out-of-scope hit is a NOTE only (follow-up, not a failure here). A
#     site that genuinely needs a fixed path (not convertible to a temp dir
#     + fixed-named child) can opt out with an inline `mktemp-ok(<bead-id>)`
#     justification comment on the line itself or the 3 lines above it.
#     Deliberately NOT a filename-based EXEMPTION list -- only the inline
#     marker excuses a site; the enforced-scope list below only widens which
#     files are checked at all (mirroring case (h)'s ratchet, not a bypass).
# ---------------------------------------------------------------------------
echo "=== (i) mktemp templates substitute correctly on macOS/BSD (rip-cage-043d) ==="

_i_suffix_re='mktemp[^|;&]*X{3,}[^X"'"'"')`[:space:]]'
_i_justify_re='mktemp-ok\([a-zA-Z0-9.-]+\)'
_i_in_scope_files="test-skills.sh test-manifest-agent-mail.sh test-manifest-mount-mode.sh test-rc-commands.sh test-manifest-payload-audit.sh test-manifest-security.sh test-doctor-runnability.sh test-prerequisites.sh"

_i_in_scope_hits=""
_i_out_of_scope_hits=""
_i_justified_count=0

for _i_file in "${REPO_ROOT}"/tests/*.sh "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh "${REPO_ROOT}"/rc; do
  [[ -f "$_i_file" ]] || continue
  _i_base=$(basename "$_i_file")
  while IFS=: read -r _i_lineno _i_content; do
    _i_trimmed="${_i_content#"${_i_content%%[![:space:]]*}"}"
    [[ "$_i_trimmed" == \#* ]] && continue
    if grep -qE "$_i_justify_re" <<<"$(sed -n "$(( _i_lineno > 3 ? _i_lineno - 3 : 1 )),${_i_lineno}p" "$_i_file")"; then
      _i_justified_count=$((_i_justified_count + 1))
      continue
    fi
    if [[ " ${_i_in_scope_files} " == *" ${_i_base} "* ]]; then
      _i_in_scope_hits="${_i_in_scope_hits}${_i_base}:${_i_lineno}: ${_i_content}"$'\n'
    else
      _i_out_of_scope_hits="${_i_out_of_scope_hits}${_i_base}:${_i_lineno}: ${_i_content}"$'\n'
    fi
  done < <(grep -nE "$_i_suffix_re" "$_i_file" 2>/dev/null)
done

echo "    (i): ${_i_justified_count} site(s) cleared by an inline mktemp-ok(<bead-id>) justification."

if [[ -n "$_i_out_of_scope_hits" ]]; then
  echo "NOTE (i): mktemp template(s) with a literal suffix found OUTSIDE this bead's scoped files, with NO inline justification (follow-up, not a failure here):"
  echo "$_i_out_of_scope_hits" | sed '/^$/d' | sed 's/^/    /'
  echo "    fix: drop the suffix (X-run at the end), or mktemp -d then a fixed-named child file, or justify it at the site with an 'mktemp-ok(<bead-id>)' comment in the 3 lines above."
fi

if [[ -z "$_i_in_scope_hits" ]]; then
  pass "(i)" "no mktemp template with a literal suffix after the X-run in the rip-cage-043d scoped files"
else
  fail "(i)" "mktemp template(s) with a literal suffix after the X-run -- not substituted on macOS/BSD, path is constant across runs" "$(echo "$_i_in_scope_hits" | sed '/^$/d' | tr '\n' '; ')"
fi

echo ""

# ---------------------------------------------------------------------------
# (j) rip-cage-t0j0: tests/run-host.sh must never be invoked by a file that
#     run-host.sh itself runs. Two suite runs sharing one msb daemon
#     contaminate each other -- they share the mutable `rip-cage:latest` tag
#     and the `T-tmp.*` scratch-cage namespace, so probes go red for reasons
#     that are not defects (.claude/verification.md, "Shared-host
#     concurrency"). A nested invocation makes that contamination structural
#     rather than accidental, and it muddies the ledger besides (the child
#     prints its own TOTALS block into the parent's output). RULED
#     2026-09-05: probes whose subject IS the driver stay MANUAL-ONLY.
#
#     Detection is FILE-level, not line-level, and that is what makes it
#     complete: a file cannot invoke the driver without naming its path
#     somewhere, either directly at the call site or in a variable the call
#     site expands (both existing probes use the variable form, so a grep for
#     `bash .*run-host` alone would miss every real call site). So any
#     path-position reference anywhere in the file flags the whole file.
#     Comment lines and output statements (echo/printf/pass/fail/warn/skip)
#     are stripped first -- ~40 test files mention the driver in prose, which
#     is not an invocation.
#
#     EXEMPTION is the inline marker `manual-only-probe(<driver>)` anywhere in
#     the file, and nothing else. Deliberately NOT a filename list (same
#     standing constraint as cases (h)/(i) above, rip-cage-4cuh): a new file
#     that drives the driver reds until someone writes the marker and thereby
#     states, in the file, that it is manual-only and why. Unlike (h)/(i)
#     there is no scope ratchet -- every scanned file is in scope from day
#     one, because the rule is absolute rather than progressively converted.
#
#     SCOPE is "every file the driver executes", not "every file named
#     test-*.sh". Those differ: the driver's run_test/run_pytest list also
#     registers tests/golden-master/capture.sh and tests/test_skill_server.py,
#     which the test-*.sh glob misses. Keying the scan on a NAMING CONVENTION
#     rather than on what the driver actually runs would leave exactly the
#     hole this case exists to close, so both are scanned explicitly. Neither
#     references the driver today; the scan is what keeps that true. If a
#     future registration adds another non-test-*.sh entry, add it here --
#     `grep -E '^[[:space:]]*(run_test|run_pytest) ' tests/run-host.sh` is the
#     authoritative list.
#
#     The driver's path is assembled from parts below rather than written as
#     one literal. That is not obfuscation: it is this guard obeying its own
#     rule. Spelling the path literally in a path position here would make
#     THIS file a hit, and the only ways out would be a filename exemption
#     (forbidden) or a marker claiming this file is a manual-only probe
#     (false).
# ---------------------------------------------------------------------------
_j_driver="run-host"
echo "=== (j) ${_j_driver}.sh probes are manual-only -- no file the driver runs may invoke the driver (rip-cage-t0j0) ==="

_j_path_re="${_j_driver}\\.sh"
_j_marker="manual-only-probe(${_j_driver}.sh)"
# SECOND EXEMPTION, narrower than the first (rip-cage-ely4.7.9). The hazard
# this case guards is a NESTED DRIVER RUN: two drivers on one host share the
# msb daemon, the mutable production tag and the scratch-cage namespace, so
# each contaminates the other. A file that only READS the driver -- lifting a
# function out of it to drive with synthetic values, say -- creates none of
# that. It also must not claim the manual-only marker, because it is not
# manual-only: it is meant to run in the driver, every time.
#
# The claim is VERIFIED, not taken on trust: a file carrying this marker is
# checked below for any shape that would execute the driver, and fails louder
# than a plain hit if it has one.
_j_read_marker="reads-only-probe(${_j_driver}.sh)"
_j_hits=""
_j_exempt_count=0
_j_read_exempt_count=0
_j_liar_hits=""

for _j_file in "${REPO_ROOT}"/tests/test-*.sh \
                "${REPO_ROOT}"/tests/golden-master/capture.sh \
                "${REPO_ROOT}"/tests/test_skill_server.py; do
  [[ -f "$_j_file" ]] || continue
  _j_base=${_j_file#"${REPO_ROOT}"/}
  _j_file_hits=$(grep -nE "$_j_path_re" "$_j_file" 2>/dev/null \
    | grep -vE '^[0-9]+:[[:space:]]*#' \
    | grep -vE '^[0-9]+:[[:space:]]*(echo|printf|pass|fail|warn|skip)[[:space:]]' || true)
  [[ -z "$_j_file_hits" ]] && continue
  if grep -qF "$_j_read_marker" "$_j_file"; then
    # Verify the read-only claim: nothing may put the driver in command
    # position, directly or through an interpreter.
    _j_exec_hits=$(grep -nE "(^|[;&|[:space:]])(bash|sh|zsh|source|\\.|exec)[[:space:]]+[^;|&]*${_j_path_re}" "$_j_file" 2>/dev/null \
      | grep -vE '^[0-9]+:[[:space:]]*#' || true)
    if [[ -n "$_j_exec_hits" ]]; then
      _j_liar_hits="${_j_liar_hits}${_j_base}: claims ${_j_read_marker} but executes the driver:"$'\n'"${_j_exec_hits}"$'\n'
    else
      _j_read_exempt_count=$((_j_read_exempt_count + 1))
    fi
    continue
  fi
  if grep -qF "$_j_marker" "$_j_file"; then
    _j_exempt_count=$((_j_exempt_count + 1))
    continue
  fi
  while IFS=: read -r _j_lineno _j_content; do
    [[ -n "$_j_lineno" ]] || continue
    _j_hits="${_j_hits}${_j_base}:${_j_lineno}: ${_j_content}"$'\n'
  done <<< "$_j_file_hits"
done

echo "    (j): ${_j_exempt_count} file(s) exempt via an inline ${_j_marker} marker."
echo "    (j): ${_j_read_exempt_count} file(s) exempt via an inline ${_j_read_marker} marker (read-only, verified)."
if [[ -n "$_j_liar_hits" ]]; then
  fail "(j)" "file(s) claim ${_j_read_marker} but EXECUTE the driver -- a nested driver run contaminates the shared msb daemon" $'\n'"${_j_liar_hits}"
fi

if [[ -z "$_j_hits" ]]; then
  pass "(j)" "no file the ${_j_driver}.sh driver runs references its path outside comments/output without declaring itself a manual-only probe"
else
  echo "    fix: do not drive the ${_j_driver}.sh driver from a file the driver runs. If the file is a probe whose subject IS the driver, keep it out of every automated path and declare that at the top of the file with a ${_j_marker} header block stating why (see tests/test-run-host-driver.sh)."
  fail "(j)" "file(s) the driver runs reference the ${_j_driver}.sh path with no manual-only-probe marker -- a nested driver run contaminates the shared msb daemon" "$(echo "$_j_hits" | sed '/^$/d' | tr '\n' '; ')"
fi

echo ""

# ---------------------------------------------------------------------------
# (k) rip-cage-kdni: no LIVE surface may carry a shim-line citation of the
#     form <shim>:NNNN whose NNNN is past the end of the shim. The rc
#     monolith was split into cli/*.sh + cli/lib/*.sh at cbfdfb4 and rc is
#     now a thin entrypoint shim, so a citation written against the monolith
#     points past the end of a file that no longer holds that code -- the
#     reader lands on nothing, or worse, on unrelated shim text.
#
#     The repointing form is the owning module plus a function name or a
#     grep-able anchor string (cli/up.sh:_collect_symlink_parents), and NEVER
#     a fresh line number: the line number IS the defect, not the file name.
#     Live proof, 2026-09-04 -- citations into the host driver written with
#     exact line numbers were off by one within 24 hours because an unrelated
#     wave inserted two rows above them.
#
#     The dead set is RECOMPUTED on every run against the shim's current
#     length, never read from a list. A frozen list of line numbers inside a
#     guard about stale line numbers would rot the way its subject did.
#
#     SCOPE is every scanned surface EXCEPT the frozen ones: history/ and the
#     dated docs/20NN-* + docs/design/20NN-* design docs are frozen records
#     of the tree as it stood, so "fixing" them falsifies history -- a red,
#     not an overdelivery. docs/decisions/ADR-* is explicitly IN scope (RULED
#     2026-09-05, brain:rip-cage): ADRs evolve by in-place edit and are still
#     in force, so a dead pointer there is ordinary maintenance, and decision
#     substrate is the highest-cost place to leave one.
#
#     The frozen tally is printed below rather than silently dropped, because
#     the failure mode this guard is most likely to be lied to by is a sweep
#     that ALSO rewrote history: that shows up as zero dead citations
#     repo-wide, which is indistinguishable from success unless the frozen
#     rows are counted separately and seen to still be there.
#
#     The citation prefix is assembled from a variable below rather than
#     written as one literal, for the same reason case (j) assembles the
#     driver path: this file carries citations of its own, and a guard that
#     flagged itself would need either a filename exemption (forbidden) or a
#     marker falsely claiming it is exempt.
# ---------------------------------------------------------------------------
_k_shim="rc"
echo "=== (k) no dead ${_k_shim}:NNNN line citation on a live surface (rip-cage-kdni) ==="

_k_max="$(wc -l < "$RC")"
_k_max="${_k_max//[[:space:]]/}"
_k_sep=":${_k_shim}:"
_k_cite_re="\\b${_k_shim}:[0-9]+"
_k_frozen_re="^(history/|docs/20[0-9][0-9]-|docs/design/20[0-9][0-9]-)"
_k_hits=""
_k_frozen_count=0

while IFS= read -r _k_row; do
  [[ -n "$_k_row" ]] || continue
  _k_num="${_k_row##*"$_k_sep"}"
  [[ "$_k_num" =~ ^[0-9]+$ ]] || continue
  (( _k_num > _k_max )) || continue
  _k_loc="${_k_row%"$_k_sep"*}"
  _k_loc="${_k_loc#./}"
  if [[ "$_k_loc" =~ $_k_frozen_re ]]; then
    _k_frozen_count=$((_k_frozen_count + 1))
    continue
  fi
  _k_hits="${_k_hits}${_k_loc} cites ${_k_shim} line ${_k_num}"$'\n'
done < <(cd "$REPO_ROOT" && grep -rnoE "$_k_cite_re" \
  --exclude-dir=.git --exclude-dir=.beads --exclude-dir=.pi \
  --exclude-dir=worktrees . 2>/dev/null || true)

echo "    (k): ${_k_frozen_count} dead citation(s) under the frozen history/ + dated design docs, EXCLUDED by design -- a run reporting zero dead citations repo-wide means the sweep rewrote history instead of repointing live surfaces."

if [[ -z "$_k_hits" ]]; then
  pass "(k)" "no live surface cites a ${_k_shim} line past the end of the ${_k_max}-line shim"
else
  echo "    fix: cite the owning cli/*.sh or cli/lib/*.sh module plus a function name or a grep-able anchor string (cli/up.sh:_collect_symlink_parents), and drop the line number entirely -- resolve the old number with the decomposition map doc and the pre-split blob."
  fail "(k)" "live surface(s) cite a ${_k_shim} line past the end of the ${_k_max}-line shim -- that code moved to cli/ at cbfdfb4" "$(echo "$_k_hits" | sed '/^$/d' | tr '\n' '; ')"
fi

echo ""

# ---------------------------------------------------------------------------
# (l) No TTY-guarded read anywhere under rc + cli/ (rip-cage-ely4.10 /
#     ADR-031 D3, ADR-009 D7).
#
#     THE SHAPE THIS CATCHES, and only this shape: a `read` sitting inside a
#     block guarded by `-t 0` or `-t 1`. That is the one pattern that can stop
#     an agent dead -- rc waits at a terminal for an answer nobody is there to
#     give. The deleted first-run prompt was exactly it.
#
#     NOT every `read -r`: the repo has dozens of `while IFS= read -r` pipe
#     loops, which consume a pipe and block nothing. Matching those would make
#     this case noise and it would be turned off, which is how a guard dies.
#
#     NO EXEMPTIONS (brain:rip-cage ruling, 2026-09-16). An earlier draft let a
#     guarded block carry an `rc-allow-tty-read:` marker naming why its read
#     could not block an agent, and `rc destroy`'s confirm-before-you-delete
#     prompt claimed it. The ruling deleted the prompt instead: ADR-031 D3 says
#     agent-first means no prompts, `rc destroy` already takes an exact cage
#     name, and the TTY branch was exactly the interactive shape that decision
#     retires. With nothing left to exempt, the exemption machinery went too --
#     a facility with no user is a door held open for the next prompt.
#
#     If a genuinely non-blocking TTY read ever appears (the bead's own
#     invalidation clause names a secret piped in interactively), it takes an
#     ADR-031 D3 ruling first, and the exemption that lands is an inline
#     marker -- never a filename list, which goes stale silently and exempts
#     whatever later moves into the named file.
# ---------------------------------------------------------------------------
echo "=== (l) no TTY-guarded read under rc + cli/ (the one shape that can block an agent) ==="

# ONE definition of the bare-`read` matcher: the live detector below and both
# negative controls all use it, so breaking it turns the controls red.
_L_READ_RE='(^|;|\bthen\b|&&|\|\|)[[:space:]]*(local[[:space:]]+[A-Za-z_]+[[:space:]]*;[[:space:]]*)?read([[:space:]]|$)'
_l_files=("$RC" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh)
_l_window=10
_l_offenders=""

for _l_file in "${_l_files[@]}"; do
  [[ -f "$_l_file" ]] || continue
  while IFS=: read -r _l_lineno _l_text; do
    [[ -n "$_l_lineno" ]] || continue
    _l_body=$(sed -n "${_l_lineno},$(( _l_lineno + _l_window ))p" "$_l_file")
    # A bare `read` call, not a `... | read` pipe-loop header.
    if grep -qE "$_L_READ_RE" <<<"$_l_body"; then
      _l_offenders="${_l_offenders} $(basename "$_l_file"):${_l_lineno}"
    fi
  done < <(grep -nE '\[\[[^]]*-t[[:space:]]+[01]' "$_l_file" || true)
done

_l_offenders="${_l_offenders# }"

if [[ -z "$_l_offenders" ]]; then
  pass "(l)" "no TTY-guarded read anywhere under rc + cli/"
else
  echo "    fix: delete the prompt. If you believe this read genuinely cannot block an agent, that is an ADR-031 D3 ruling, not a code comment."
  fail "(l)" "TTY-guarded read(s) under rc + cli/ -- an agent hitting one waits forever" "${_l_offenders}"
fi

# NEGATIVE CONTROL: the detector must actually fire. Plant the forbidden shape
# in a scratch file and confirm it is reported; without this, (l) would pass
# just as happily against a broken matcher.
_l_canary_dir=$(mktemp -d)
cat > "${_l_canary_dir}/canary.sh" <<'L_CANARY'
#!/usr/bin/env bash
if [[ -t 0 ]]; then
  printf "Pick one: "
  read -r reply
fi
L_CANARY
_l_canary_hit=0
while IFS=: read -r _l_lineno _l_text; do
  [[ -n "$_l_lineno" ]] || continue
  _l_body=$(sed -n "${_l_lineno},$(( _l_lineno + _l_window ))p" "${_l_canary_dir}/canary.sh")
  if grep -qE "$_L_READ_RE" <<<"$_l_body"; then
    _l_canary_hit=1
  fi
done < <(grep -nE '\[\[[^]]*-t[[:space:]]+[01]' "${_l_canary_dir}/canary.sh" || true)
rm -f "${_l_canary_dir}/canary.sh"
rmdir "${_l_canary_dir}"

if [[ "$_l_canary_hit" -eq 1 ]]; then
  pass "(l2)" "the detector fires on a planted TTY-guarded read -- (l) is not vacuous"
else
  fail "(l2)" "the detector did NOT fire on a planted TTY-guarded read -- (l) proves nothing" "canary missed"
fi

# NEGATIVE CONTROL 2: a plain pipe-loop `while IFS= read -r` inside a -t guard
# is NOT the blocking shape and must not be reported, or the case becomes noise.
_l_pipe_dir=$(mktemp -d)
cat > "${_l_pipe_dir}/pipe.sh" <<'L_PIPE'
#!/usr/bin/env bash
if [[ -t 0 && -t 1 ]]; then
  while IFS= read -r line; do
    echo "$line"
  done < /dev/null
fi
L_PIPE
_l_pipe_hit=0
while IFS=: read -r _l_lineno _l_text; do
  [[ -n "$_l_lineno" ]] || continue
  _l_body=$(sed -n "${_l_lineno},$(( _l_lineno + _l_window ))p" "${_l_pipe_dir}/pipe.sh")
  if grep -qE "$_L_READ_RE" <<<"$_l_body"; then
    _l_pipe_hit=1
  fi
done < <(grep -nE '\[\[[^]]*-t[[:space:]]+[01]' "${_l_pipe_dir}/pipe.sh" || true)
rm -f "${_l_pipe_dir}/pipe.sh"
rmdir "${_l_pipe_dir}"

if [[ "$_l_pipe_hit" -eq 0 ]]; then
  pass "(l3)" "a pipe-loop read inside a -t guard is not reported -- the matcher is narrow enough to survive"
else
  fail "(l3)" "the detector fired on a harmless pipe-loop read -- too broad to keep" "false positive"
fi

echo ""

# ---------------------------------------------------------------------------
# (m) rip-cage-0sit: no mktemp template under /private/. /private/tmp exists
#     only on macOS; on Linux (CI) mktemp fails, the var is empty, and every
#     fixture path collapses to /proj, /bin/msb, ... A follow-on
#     `T=$(cd "$T" && pwd -P)` then yields the CURRENT dir, and the EXIT trap's
#     `rm -rf "$T"` deleted the CI checkout. Template under /tmp and resolve
#     with pwd -P instead -- same physical path on macOS, valid on Linux.
# ---------------------------------------------------------------------------
echo "=== (m) no mktemp template under /private/ (macOS-only; rip-cage-0sit) ==="

_M_RE='mktemp[^#]*/private/'
_m_offenders=""
# Match only the code before the first `#`, so prose naming the shape is not a hit.
while IFS=: read -r _m_file _m_lineno _m_text; do
  [[ -n "$_m_lineno" ]] || continue
  [[ "$(basename "$_m_file")" == test-rc-decomposition-structure.sh ]] && continue
  if grep -qE "$_M_RE" <<<"${_m_text%%#*}"; then
    _m_offenders="${_m_offenders}$(basename "$_m_file"):${_m_lineno} "
  fi
done < <(grep -nE "$_M_RE" "$RC" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh \
  "${REPO_ROOT}"/tests/*.sh "${REPO_ROOT}"/tests/*/*.sh "${REPO_ROOT}"/tests/*/*/*.sh 2>/dev/null || true)
if [[ -z "$_m_offenders" ]]; then
  pass "(m)" "no mktemp template under /private/ in rc, cli/ or tests/"
else
  echo "    fix: T=\$(mktemp -d /tmp/<name>-XXXXXX) && T=\$(cd \"\$T\" && pwd -P) || { echo \"FAIL: cannot create a temp dir\"; exit 1; }"
  fail "(m)" "mktemp template(s) under /private/ -- fails on Linux" "${_m_offenders% }"
fi

# NEGATIVE CONTROL: the matcher must fire on the shape that broke CI.
# shellcheck disable=SC2016 # literal fixture text: the single quotes must not expand
if grep -qE "$_M_RE" <<<'T=$(mktemp -d /private/tmp/rc-x-XXXXXX)'; then
  pass "(m2)" "the matcher fires on a planted /private/tmp template -- (m) is not vacuous"
else
  fail "(m2)" "the matcher did NOT fire on a planted /private/tmp template -- (m) proves nothing" "canary missed"
fi

echo ""

# ---------------------------------------------------------------------------
# Results
# ---------------------------------------------------------------------------
echo "=== Results ==="
if [[ $FAILURES -eq 0 ]]; then
  echo "All tests passed!"
  exit 0
else
  echo "$FAILURES test(s) failed"
  exit "$FAILURES"
fi

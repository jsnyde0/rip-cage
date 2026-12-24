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

# ---------------------------------------------------------------------------
# (b) Function-count invariant: total top-level function definitions across
#     the shim (rc) + every cli/*.sh + cli/lib/*.sh module must equal the
#     count measured from the pre-split monolith at decomposition time.
#     MEASURED (not copied from the design docs, which disagreed: map said
#     193, a later count said 194) via:
#       grep -noE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' rc | wc -l   =>  193
#     at the commit immediately preceding this split.
#
#     This count is a canary against SILENT redefinition/shadow/drop, not a
#     permanent ceiling -- an intentional new function (with its own tests)
#     legitimately bumps it, and an intentional deletion (with its own
#     removal rationale) legitimately drops it. Bumped 193 -> 194 by
#     rip-cage-7dkq (S1, msb migration): `_build_msb_load` (cli/build.sh),
#     wiring verified by tests/test-build-msb-load.sh T4. Further drifted
#     194 -> 200 by later msb-migration siblings (S2/S3/S11 -- notably
#     cli/lib/msb_flags.sh's new functions) without a matching counter bump
#     here -- a pre-existing canary-hygiene gap, NOT attributable to
#     rip-cage-3vj2 (S4), discovered while updating this counter for S4's own
#     change. Dropped 200 -> 187 by rip-cage-3vj2 (S4, msb migration, ADR-029
#     D2 engine-deletion sweep): 13 functions deleted with the in-cage
#     egress/firewall/mediator engine -- _config_mediator_derive_allowed_set,
#     _generate_egress_rules_file, _load_mediator_env_file,
#     _manifest_generate_mediator_label,
#     _manifest_generate_mediator_registry_steps, _up_init_firewall,
#     _up_init_mediator, _up_reload_egress_proxy, _up_reload_tcp22_allowlist,
#     _up_resolve_egress_rules, _up_resolve_mediator_env_file,
#     _up_resolve_resume_egress, _up_resolve_resume_mediator_ca_env.
#     Dropped 187 -> 156 by rip-cage-f1qo (S5, msb migration, ADR-029 D3
#     ssh-cluster retirement): 31 functions deleted with the entire ssh
#     cluster (agent-forwarding default ADR-017, socket discovery ADR-018,
#     identity routing ADR-020, host+key allowlist + hook + filtered
#     known_hosts + ssh-agent-filter ADR-022, and the `rc config init` ssh
#     detection wizard whose schema fields retired alongside it) --
#     _resolve_host_ssh_sock, _up_resolve_resume_forward_ssh,
#     _up_resolve_resume_ssh_key_filter, _tsc_process_file,
#     _translate_ssh_config, _derive_pubkey_allowlist,
#     _assert_pubkey_exists_or_die, _filter_known_hosts,
#     _up_resolve_ssh_allowlists, _build_ssh_mount_args,
#     _build_ssh_mount_args_with_posture, _resolve_ssh_config_posture,
#     _ssh_config_label_args, _up_resolve_resume_ssh_config,
#     _parse_identity_rules, _resolve_github_identity,
#     _host_config_has_github, _resolve_github_identity_source,
#     _up_resolve_resume_github_identity, _up_ssh_preflight,
#     _up_github_identity_preflight, _identity_cache_file,
#     _identity_cache_read, _identity_cache_write, _identity_cache_touch_all,
#     _config_init_detect_ssh_hosts, _config_init_detect_keys,
#     _config_init_keys_by_comment_match, _config_init_build_yaml,
#     cmd_config_init, _config_init_emit_tip. This pass also closes a
#     pre-existing canary-hygiene gap flagged above (the 194 -> 200 drift
#     was never reflected in the enumerated name list below) -- the list
#     (check (c) below) was, at that point, a complete, accurate enumeration
#     of the 151 functions actually declare -F-reachable after sourcing rc
#     (156 total definitions on disk minus the 5 cli/lib/msb_flags.sh
#     functions that were, at that point, a pre-existing, not-sourced-by-rc
#     gap -- msb_flags.sh was not yet in rc's `for _rc_lib in ...` source
#     list).
#
#     Bumped 156 -> 175 by rip-cage-rj68 (S6, msb migration, ADR-029 D1
#     hard cutover): the create/resume/reload/doctor lifecycle-verb rewrite
#     onto msb. 19 functions ADDED, 0 removed:
#       cli/lib/msb_runtime.sh (NEW FILE, 14 functions -- the msb-side
#       runtime primitives, docker.sh's counterpart for the in-scope
#       verbs): check_msb, _msb_call, _msb_inspect_json,
#       _msb_sandbox_state, _msb_label, _msb_exists, _msb_exec,
#       _msb_exec_interactive, _msb_start, _msb_stop_graceful, _msb_remove,
#       _msb_sandbox_image_digest, _msb_current_image_digest,
#       _msb_denied_domains_from_trace_log.
#       cli/lib/msb_flags.sh (S6 addition, Fold b): _msb_flags_preflight_secret_env.
#       ALSO: cli/lib/msb_flags.sh is now in rc's `for _rc_lib in ...`
#       source list (it was not before) -- closing the "5-function gap"
#       named above; every on-disk function is now declare -F-reachable
#       after sourcing rc, so checks (b) and (c) use the SAME count (175)
#       from here on, and check (c)'s enumeration below includes
#       msb_flags.sh's pre-existing 5 functions for the first time too.
#       cli/up.sh (3 new): _up_build_egress_config_json (S2's generator ->
#       real-config translator), _up_translate_docker_args_to_msb (the
#       docker-argv -> msb-argv translator), _up_prepare_resume_secrets
#       (Fold b's preflight, re-run on every resume since msb re-resolves
#       --secret bindings from the host env at every start, not just
#       create -- live-discovered during this bead's implementation).
#       cli/doctor.sh (1 new): _doctor_format_posture_probe (replaces the
#       retired in-cage engine-process probe; bead criteria 4 + 5).
#
#     Bumped 175 -> 178 by rip-cage-tsf2.1 (msb migration, ADR-029 D1 hard
#     cutover): the attach/exec/down/destroy verb rewrite onto msb, plus
#     the build/ls/test live-probe rewrites. 3 functions ADDED, 0 removed
#     (cli/attach_exec.sh, cli/down_destroy.sh, cli/test.sh rewrote
#     existing function BODIES onto msb -- no new top-level names there):
#       cli/lib/msb_runtime.sh (1 new): _msb_volume_remove (`msb remove`
#       has NO volume-deletion flag -- a distinct primitive for `rc
#       destroy`'s named-volume cleanup, bead criterion 2).
#       cli/lib/container.sh (1 new): _rc_uptime_from_state (humanized
#       uptime string from msb's `updated_at`, extracted from
#       cli/doctor.sh's S6-era inline logic so cli/ls.sh's rewritten
#       cmd_ls can share it -- a genuine >=2-module cross-cutting helper,
#       not a single-caller convenience; doctor.sh refactored to call it
#       too, behavior-preserving).
#       cli/ls.sh (1 new): _rc_ls_enumerate (msb-side enumeration helper
#       -- was inline `docker ps -a --filter label=rc.source.path`, now
#       `msb list` + per-sandbox `_msb_inspect_json`/label reads; shared
#       by cmd_ls's JSON and human branches).
# ---------------------------------------------------------------------------
# Dropped 155 -> 143 by rip-cage-ely4.10 (ADR-031 D3, the six-verb thinning).
# Dropped 143 -> 111 by rip-cage-ely4.11 (ADR-031 D4, the manifest retirement).
# Raised 111 -> 112 by rip-cage-ely4.12 (ADR-031 D5b, the floor probe).
#     cli/test.sh (1 new): _test_floor_probe_missing_line (says, in one legible
#       line, that a cage's image predates the floor probe -- otherwise `rc test`
#       reports msb's ENOENT against the program name, which reads as a tooling
#       failure rather than the real finding).
# Raised 112 -> 113 by rip-cage-ely4.7.7 (ADR-029 D2, the egress floor).
#     cli/up.sh (1 new): _up_check_network_policy -- rc stopped generating the
#       `--net-default deny` flag (it REPLACED the --conf file's own allow list,
#       so every cage reached nothing), which moves the default-deny into the
#       cage config's `network.policy: none`. A FIRM property living in an
#       operator-edited file needs a refusal for the file that omits it; this is
#       that refusal, in cmd_up's before-any-msb-call block.
# 35 functions REMOVED -- the whole cli/lib/manifest_checks.sh validator and
# codegen surface, cli/manifest.sh's hook resolver, rc up's manifest mount and
# egress collectors, and the three mount-dest helpers in cli/lib/path.sh that
# had nothing left to police. 3 ADDED, all in the seam that replaced it:
# _build_cage_config_paths and _build_dockerfile_outside_cage_mounts (rc build's
# fail-closed host-side Dockerfile rule, ADR-031 D5(a)) and
# _container_mux_hook_cmd (the hook resolver, re-homed onto the boot descriptor).
# Net -32.
# 14 functions deleted with their verbs -- cmd_ls, _rc_ls_enumerate,
# _rc_ls_mode_from_source_path (cli/ls.sh, whole file); cmd_attach, cmd_exec
# (cli/attach_exec.sh, whole file); cmd_reload, _reload_enforce_transcript_guard,
# _reload_report_transcript_guard (cli/reload.sh, whole file); cmd_setup
# (cli/setup.sh, whole file); cmd_down (from cli/down_destroy.sh, whose
# cmd_destroy survives); cmd_manifest, _manifest_reconcile,
# _manifest_reconcile_usage (from cli/manifest.sh, whose
# _rc_mux_resolve_hook_path survives because `rc up` still calls it);
# cmd_generate_dockerfile (from cli/build.sh). 2 functions ADDED, both in
# cli/up.sh, both carrying a deleted verb's surviving behaviour:
# _up_warn_transcript_loss (the WARN half of `rc reload`'s transcript-loss
# guard, now on every recreate path) and _up_check_multiplexer_available
# (rip-cage-ely4.7.2's pre-create refusal). Net -12.
echo "=== (b) Function-count invariant (measured pre-split count: 193, current: 116) ==="

# Bumped 178 -> 179 by Fable ruling 6 (msb cutover merge window): cli/lib/config.sh
# gained _config_retired_fields (the retired-config-field loud-reject table).
# Bumped 179 -> 181 by rip-cage-tsf2.9 (converge-on-up): cli/up.sh gained
# _up_eligible_drift_paths (the pure converge-decision comparator) and
# _up_announce_converge (the loud stopped-cage converge announcement).
# Bumped 181 -> 182 by rip-cage-tsf2.10.3 (config loader v2): cli/lib/config.sh
# gained _config_tag_map + _config_replace_paths (the !replace tag-map pass) and
# dropped _config_schema_selection_list_keys (selection_list type retired); net +1.
# Bumped 182 -> 192 by rip-cage-tsf2.10.4 (config write verbs, ADR-021 D8): the
# host-side surgical write engine + verbs. 10 functions ADDED, 0 removed:
#   cli/config.sh (4): _config_write_verb (shared arg-parse/dispatch),
#     cmd_config_set, cmd_config_add, cmd_config_remove.
#   cli/lib/config_edit.sh (NEW FILE, 6): _config_edit_apply (public write-path
#     entrypoint, called by cli/config.sh verbs AND cli/allowlist.sh's
#     delegation), _config_edit_structural_key, _config_edit_create,
#     _config_edit_set, _config_edit_add, _config_edit_remove (the shape-
#     specific splicers, lib-closure-reachable from _config_edit_apply).
# Bumped 192 -> 194 by the same bead's REVISE round (fresh-context review
# folded in-tree, F-GATE hardening): cli/lib/config_edit.sh gained
# _config_edit_verify (the post-splice parse+readback+loader verification
# gate, F2/F3's structural backstop) and _config_edit_file_mode (portable
# BSD-stat/GNU-stat mode-read helper for the atomic-commit mode-preserve
# fix, F5); net +2, 0 removed.
# Bumped 194 -> 201 by rip-cage-tsf2.10.5 (manifest_egress loader-contract split,
# ADR-021 D4): 7 functions ADDED, 0 removed.
#   cli/lib/config.sh (5): _config_manifest_egress_map (per-tool egress map from
#     the host manifest — the pending source), _config_manifest_egress_applied_path
#     / _config_write_manifest_egress_applied / _config_read_manifest_egress_applied
#     (the sibling applied-state record that keeps config-applied.json byte-stable
#     so the reload/converge diff stays .config-only), _config_format_manifest_egress
#     (the provenance-section renderer for config show / allowlist show --effective).
#   cli/reload.sh (1): _reload_report_manifest_egress_delta (the informational
#     requires-rebuild manifest-vs-applied delta report — never reload-eligibility).
#   cli/doctor.sh (1): _doctor_classify_denied_domain (routes a trace-mined denied
#     domain through the loader contract: reachable / requires-rebuild / add).
# Bumped 201 -> 202 by rip-cage-jlu4 (denial-visibility disambiguation):
#   cli/lib/msb_runtime.sh (1 new): _msb_secret_violations_from_trace_log
#     (sibling miner to _msb_denied_domains_from_trace_log — mines msb's
#     SEPARATE secret-violation guard log line, kept distinct so
#     cli/doctor.sh + cli/reload.sh never present a caught credential-
#     misdirection host as an allowlist candidate).
# Bumped 202 -> 206 by rip-cage-aa4t (pre-reload transcript-persistence
# guard): 4 functions ADDED, 0 removed.
#   cli/lib/msb_runtime.sh (1): _cage_claude_projects_host_bound (the
#     host-bind predicate for ~/.claude/projects, read via `msb inspect`'s
#     `.config.mounts[]`).
#   cli/doctor.sh (1): _doctor_format_transcript_persistence_probe (the
#     doctor probe display string built on the predicate above).
#   cli/reload.sh (2): _reload_enforce_transcript_guard (real-run refuse/
#     warn/proceed enforcement) and _reload_report_transcript_guard
#     (--dry-run's report-only sibling).
# Bumped 206 -> 208 by rip-cage-e25p (rc allowlist add --cage resolves the
# cage workspace, not CWD): 2 functions ADDED, 0 removed.
#   cli/allowlist.sh (2): _allowlist_resolve_cage_workspace (resolves a cage
#     NAME to its recorded rc.source.path workspace, the same source rc
#     reload diffs) and _allowlist_canon_path (canonicalizes a path whose
#     parent dir exists, used to detect a divergent --config-file vs the
#     cage's resolved workspace before writing).
# Bumped 208 -> 209 by rip-cage-zqjz.2 (rc build's docker-flag seam inverted
# to a fail-closed allowlist -- closes the -o/--output false-green): 1
# function ADDED, 0 removed.
#   cli/build.sh (1): _build_reject_arg (shared fail-loud emitter for every
#     allowlist rejection site -- -o/--output, --build-arg RC_VERSION,
#     unrecognized flags, a stray build-context positional -- factored out
#     to avoid duplicating the json_error/echo/return-1 shape at each of the
#     new reject sites).
# Bumped 209 -> 211 by rip-cage-7bs3 (msb image cache can silently drift
# from docker rip-cage:latest -- detect+warn via the layer diff_id list,
# since the two stores' own image digests are never equal even from the
# same build): 2 functions ADDED, 0 removed.
#   cli/lib/msb_runtime.sh (2): _msb_image_layer_drift_status (the diff_id-
#     list comparator, sibling to _msb_image_drift_status) and
#     _msb_warn_image_layer_drift (the shared advisory warn-emitter over
#     it, called from both `rc build`, AFTER _build_msb_load at both call
#     sites, and `rc up`'s image-present branch).
# Bumped 211 -> 212 by rip-cage-uod6 (charted from rip-cage-54q3's root
# cause: a deleted host workspace leaves /workspace a dead virtiofs mount,
# and msb reports the resulting ENOENT against the *program* name instead
# of the missing cwd): 1 function ADDED, 0 removed.
#   cli/lib/container.sh (1): _rc_source_path_missing_hint (host-side check
#     + shared fix-hint renderer for a cage's rc.source.path label pointing
#     at a now-missing host dir; called from cli/doctor.sh's cmd_doctor and
#     cli/attach_exec.sh's cmd_exec).
# Bumped 212 -> 213 by rip-cage-xrcr (`rc manifest reconcile` ran the real
# merge for ANY trailing token, including --help, and its temp-file mv
# replaced a symlinked host manifest with a regular file): 1 function
# ADDED, 0 removed.
#   cli/manifest.sh (1): _manifest_reconcile_usage (the usage block shared
#     by the --help arm, which exits 0, and the unknown-flag arm, which
#     exits 2; both now return BEFORE any filesystem or yq/jq work).
# Bumped 213 -> 214 by rip-cage-6v34.7 (msb >= 0.6.16 refuses any bind mount
# whose HOST source path traverses a symlink, killing guest boot with `mount
# <tag>: Not a directory (os error 20)` -- a message that names the GUEST
# mount point, so it never points at the host path at fault): 1 function
# ADDED, 0 removed.
#   cli/up.sh (1): _up_resolve_mount_source_path (resolves the source half of
#     a `SRC:DST[:OPTIONS]` spec to its physical path inside
#     _up_translate_docker_args_to_msb, skipping named volumes and the
#     SRC==DST host-absolute projection mounts; covered by
#     tests/test-up-msb-args-translate.sh T15-T20, T15 being the negative
#     control for the whole group). NOTE: this addition was NEVER reflected
#     in the ALL_FN_NAMES enumeration below (check (c)) -- a pre-existing
#     canary-hygiene gap, closed by the rip-cage-ely4.9 pass immediately
#     below (the full-rebuild made it visible).
#
# Dropped 214 -> 153 by rip-cage-ely4.9 (ADR-031 D2: one native msb --conf
# file per project replaces rip-cage's own layered config schema; a shipped
# protected-paths list replaces the secret-path mount denylist). 72 functions
# genuinely REMOVED from disk, 11 genuinely ADDED to disk (net -61). The
# ALL_FN_NAMES enumeration below also gains a 12th "new" name,
# _up_resolve_mount_source_path -- not new work, just the 6v34.7 gap noted
# above finally closed (213 old names - 72 removed + 11 added + 1 gap-close
# = 153, matching the disk-measured EXPECTED_FN_COUNT below).
#   REMOVED -- the deleted cli/config.sh + cli/lib/config.sh +
#   cli/lib/config_edit.sh + cli/allowlist.sh + cli/install_schema.sh modules
#   (the `rc config`/`rc allowlist`/`rc schema`/`rc install` verbs and their
#   full write/merge/provenance/schema machinery), plus the config-dependent
#   helpers they left behind in cli/up.sh, cli/doctor.sh, and cli/reload.sh:
#     cmd_config cmd_config_add cmd_config_get cmd_config_remove
#     cmd_config_set cmd_config_show cmd_allowlist cmd_install cmd_schema
#     _allowlist_add _allowlist_add_host_to_yaml _allowlist_canon_path
#     _allowlist_is_in_cage _allowlist_promote _allowlist_read_observed_hosts
#     _allowlist_refuse_in_cage _allowlist_resolve_cage_workspace
#     _allowlist_resolve_config_file _allowlist_show
#     _config_applied_path _config_check_version _config_check_yq
#     _config_default_global_yaml _config_diff_paths _config_edit_add
#     _config_edit_apply _config_edit_create _config_edit_file_mode
#     _config_edit_remove _config_edit_set _config_edit_structural_key
#     _config_edit_verify _config_emit_hint _config_ensure_global_seeded
#     _config_format_manifest_egress _config_format_yaml _config_global_path
#     _config_label_value _config_load_layer
#     _config_manifest_egress_applied_path _config_manifest_egress_map
#     _config_merge _config_mux_derive_allowed_set
#     _config_paths_all_reload_eligible _config_project_path
#     _config_provenance _config_read_applied
#     _config_read_manifest_egress_applied _config_replace_paths
#     _config_resolve_workspace_arg _config_retired_fields
#     _config_schema_defaults_json _config_schema_field_type
#     _config_schema_lines _config_tag_map _config_unknown_version_classify
#     _config_validate_or_abort _config_write_applied
#     _config_write_manifest_egress_applied _config_write_verb
#     _doctor_classify_denied_domain _load_effective_config
#     _path_under_allowed_roots _reload_report_manifest_egress_delta
#     _secret_path_denylist_matched_pattern _check_secret_path_denylist
#     _up_announce_converge _up_eligible_drift_paths _up_resolve_dcg_config
#     _up_resolve_resume_config_mode _up_resolve_resume_credential_mounts
#     _up_validate_dcg_config
#   ADDED:
#     cli/lib/protected_paths.sh (NEW FILE, 8): _protected_paths_check_deps,
#       _protected_paths_resolve, _protected_paths_load,
#       _protected_paths_path_match, _protected_paths_conf_bind_mounts,
#       _protected_paths_conf_outside_mounts, _protected_paths_breadcrumb,
#       _protected_paths_enforce -- the shipped protected-paths floor that
#       replaces the deleted secret-path mount denylist.
#     cli/up.sh (3): _up_resolve_conf (resolves the per-project native msb
#       --conf file path), _up_build_msb_create_argv (assembles the exact
#       `msb create` argv printed by `rc up --dry-run`),
#       _up_prepare_conf_secret_env (the --conf-driven secret-env preflight,
#       config.sh's `_up_prepare_resume_secrets` counterpart for the new
#       config surface).
# Bumped 113 -> 116 by rip-cage-ely4.7.13 (rc destroy stops guessing which cage
# it is about to delete): 3 functions ADDED, 0 removed, all in
# cli/lib/container.sh.
#   resolve_name_for_destroy (the destructive-verb resolver: typed name or
#     CWD-matched cage, never singleton auto-select), _rc_destroy_refuse (the
#     shared refusal that lists the cages left untouched), and
#     _rc_managed_cage_names (the rc.source.path-labelled sandbox listing that
#     both refusals and resolve_name's own auto-select now share, replacing the
#     loop that was inline in resolve_name).
# Bumped 116 -> 119 by rip-cage-ely4.7.17 (the keychain -> mounted
# ~/.claude/.credentials.json possession path is retired, no fallback --
# ADR-031 D1/D5(a) non-possession is the only mechanism now): 3 REMOVED, 6
# ADDED, net +3.
#   REMOVED (cli/auth.sh): _extract_credentials (the keychain extraction
#     itself), _extract_credentials_has_usable_existing (its
#     usable-existing-file fallback check). REMOVED (cli/auth.sh):
#     cmd_auth_refresh (the possession-era `rc auth refresh` verb body --
#     the short-lived keychain token it refreshed no longer exists, and the
#     long-lived claude-setup-token value `rc auth` now checks does not need
#     hot-swapping).
#   ADDED (cli/auth.sh, 4): _auth_cctok_file (resolves the host-side
#     secrets/CCTOK path), _auth_file_mode (portable BSD/GNU stat mode
#     read), _auth_cctok_check (the existence/mode/shape verdict, never
#     printing the token value), _auth_cctok_fail_message (the one shared
#     remediation text `rc auth` and the `rc up` pre-check both print).
#   ADDED (cli/up.sh, 1): _up_check_conf_secrets (the `rc up` before-any-
#     msb-call refusal when a config declares CCTOK and no valid token is
#     available -- reuses _auth_cctok_check/_auth_cctok_fail_message).
#   ADDED (cli/doctor.sh, 1): _doctor_format_host_auth_probe (the host-side
#     `rc auth` verdict `rc doctor` now reports alongside the in-cage probe).
# Bumped 119 -> 122 by rip-cage-ely4.7.17 fix round 4 (one predicate for
# "mount exposes the secrets dir", cli/lib/protected_paths.sh): 3 ADDED, 0
# removed.
#   ADDED (cli/lib/protected_paths.sh, 3): _protected_paths_secrets_dir (the
#     single $XDG_CONFIG_HOME/rip-cage/secrets expression every refusal/
#     warning message and the predicate below share), _mount_src_exposes_secrets_dir
#     (the predicate itself -- exists-and-ancestor-or-equal, called at every
#     mount site that can expose the secrets dir), and
#     _protected_paths_conf_secrets_dir_mount (the config-mount refusal,
#     split OUT of _protected_paths_conf_outside_mounts so the two refusals
#     -- config-inside-its-own-mount vs. mount-exposes-secrets-dir -- carry
#     distinct JSON error codes, CAGE_CONFIG_INSIDE_MOUNT vs.
#     SECRETS_DIR_INSIDE_MOUNT).
# Bumped 122 -> 123 by rip-cage-mxr8: 1 ADDED, 0 removed.
#   ADDED (cli/up.sh, 1): _up_warn_claude_home_mounts (warn-only, before any
#     msb call, when a config lacks the ~/.claude/projects|sessions lines it
#     now owns, or still mounts ~/.claude/skills, which rc projects itself).
# Bumped 123 -> 125 by rip-cage-mssj: 2 ADDED, 0 removed.
#   ADDED (cli/lib/msb_runtime.sh, 2): _msb_version_verdict and
#     check_msb_floor (rc up's msb version floor, RC_MSB_MIN_VERSION).
# Bumped 125 -> 127 by rip-cage-i3wv: 2 ADDED, 0 removed.
#   ADDED (cli/up.sh, 2): _up_sandbox_image_ref and _up_drift_describe (the
#     image-drift messages name the cage's stored tag and the tag compared).
# Bumped 127 -> 130 by rip-cage-sfo3: 3 ADDED, 0 removed.
#   ADDED (cli/up.sh, 3): _up_conf_image and _up_read_boot_descriptor (split
#     out of _up_check_multiplexer_available so both readers share them) and
#     _up_default_multiplexer (a new cage's default: the sole declared one).
# Bumped 130 -> 131 by rip-cage-80c8: 1 ADDED, 0 removed.
#   ADDED (cli/up.sh, 1): _up_expected_image (the resume image check's
#     expected tag: RC_IMAGE, else the config's image:, else rip-cage:latest).
# Bumped 131 -> 133 by rip-cage-rsh9.2: 2 ADDED, 0 removed.
#   ADDED (cli/lib/protected_paths.sh, 2): _git_exec_covers and
#     _git_exec_covers_one (ADR-002 D11: .git pin + config/info/hooks ro for
#     every repo in a rw config mount).
# Bumped 133 -> 135 by rip-cage-rsh9.2 revise: 2 ADDED, 0 removed.
#   ADDED (cli/lib/protected_paths.sh, 2): _git_exec_ro_covers (the ro covers
#     of one gitdir, shared with worktree mode) and _git_under_ro_target.
# Lowered 135 -> 133 by rip-cage-b8kd.24.4: 0 ADDED, 2 removed.
#   REMOVED (cli/lib/docker.sh, 1): _docker_call (no caller since the msb
#     migration). REMOVED (cli/lib/msb_runtime.sh, 1): _msb_call (never had
#     a caller).
# Bumped 133 -> 134 by rip-cage-b8kd.9.4: 1 ADDED, 0 removed.
#   ADDED (cli/lib/protected_paths.sh, 1): _beads_redirect_refusal (the one
#     home of the .beads/redirect refusal rule, called by rc up and rc test).
# Bumped 136 -> 137 by rip-cage-vw7c: 1 ADDED, 0 removed.
#   ADDED (cli/up.sh, 1): _up_sha256 (the one SHA-256 helper: shasum, else
#     sha256sum, else a clear error -- Arch keeps shasum off the default PATH).
# Bumped 137 -> 138 by rip-cage-849o: 1 ADDED, 0 removed.
#   ADDED (cli/up.sh, 1): _up_apply_guest_file_covers (covers protected files
#     inside read-only mounts as guest root, before init).
# Dropped 138 -> 137 by rip-cage-3w82: 0 added, 1 REMOVED.
#   REMOVED (cli/up.sh, 1): (the host pi auth.json mount
#     it seeded is retired; pi credentials ride msb secrets).
# Bumped 137 -> 138 by rip-cage-kaqr.1: 1 ADDED, 0 removed.
#   ADDED (cli/lib/protected_paths.sh, 1): _protected_paths_conf_rows (the
#     one row fetch for the four config-mount readers: given rows, else parse).
# Lowered 138 -> 137 by rip-cage-15uv: 0 added, 1 REMOVED.
#   REMOVED (cli/up.sh, 1): _up_resolve_effective_credential_mounts_for_tool
#     (defined, never called).
# Lowered 137 -> 136 by rip-cage-wla6: 0 added, 1 REMOVED.
#   REMOVED (cli/up.sh, 1): _up_build_egress_config_json (returned a constant;
#     the cage config's own network.allow carries egress, ADR-031 D2).
# Lowered 136 -> 135 by rip-cage-r2th: 0 added, 1 REMOVED.
#   REMOVED (cli/up.sh, 1): _up_resolve_placeholder_env_file (read only
#     RC_PLACEHOLDER_ENV_FILE, which nothing set or documented).
# Bumped 135 -> 148 by rip-cage-jdl2.1: 13 ADDED, 0 removed.
#   ADDED (cli/lib/host_tools.sh, 9): _host_tools_load, _host_tools_file,
#     _host_tools_present, _host_tools_mounts_from_inspect,
#     _host_tools_load_mounts, _host_tools_mount_hit,
#     _host_tools_scan_literal, _host_tools_fail (ADR-032 D2/D3 loader).
#   ADDED (cli/lib/protected_paths.sh, 4): _protected_paths_walk_path,
#     _protected_paths_walk_inner,
#     _protected_paths_authority_dirs, _mount_src_overlaps_authority_dir.
# Bumped 148 -> 157 by rip-cage-jdl2.3.1: 9 ADDED, 0 removed.
#   ADDED (cli/lib/host_tools.sh, 7): _rc_state_root, _rc_state_dir,
#     _rc_sun_path_max, _rc_socket_path_check, _host_tools_path_outside_mounts,
#     _rc_python3, _rc_python3_check (ADR-032 D2/D6 rc up site 1).
#   ADDED (cli/lib/protected_paths.sh, 2): _protected_paths_conf_authority_dir_mount,
#     _mount_src_authority_warn.
# Bumped 157 -> 165 by rip-cage-jdl2.3.2: 8 ADDED, 0 removed.
#   ADDED (cli/up.sh, 8): _up_host_tools_label_value, _up_host_tools_presence_differs,
#     _up_check_no_reload_presence, _up_add_host_tools_labels,
#     _up_msb_argv_mount_sources, _up_drop_run_arg_source, _up_host_tools_site2,
#     _up_host_tools_site3_ok (ADR-032 D2/D6 rc up route label, check sites 2 and 3).
# Bumped 165 -> 179 by rip-cage-jdl2.3.3: 14 ADDED, 0 removed.
#   ADDED (cli/lib/host_tools.sh, 10): _host_tools_state_dir_create,
#     _host_tools_gatekeeper_pid, _host_tools_pid_is_gatekeeper,
#     _host_tools_gatekeeper_alive, _host_tools_sock_probe,
#     _host_tools_lock_take, _host_tools_lock_release,
#     _host_tools_gatekeeper_start, _host_tools_gatekeeper_stop,
#     _host_tools_state_dir_remove (ADR-032 D6 gatekeeper start/stop section).
#   ADDED (cli/up.sh, 4): _up_host_tools_cage_state_dir, _up_host_tools_stop,
#     _up_host_tools_gatekeeper_fresh, _up_host_tools_running_branch.
# Bumped 179 -> 184 by rip-cage-jdl2.3.3 round 2: 5 ADDED, 0 removed.
#   ADDED (cli/lib/host_tools.sh, 5): _host_tools_dir_ok,
#     _host_tools_pidfile_check, _host_tools_gatekeeper_stop_unlocked,
#     _host_tools_gatekeeper_start_unlocked, _host_tools_gatekeeper_restart
#     (symlink/ownership guard, unreadable pid file, one-section restart under the lock).
# Bumped 184 -> 185 by rip-cage-jdl2.3.3 round 3: 1 ADDED (cli/up.sh):
#   _up_host_tools_stop_precheck (stop preconditions before the cage is stopped).
# Bumped 185 -> 193 by rip-cage-jdl2.6: 8 ADDED, 0 removed.
#   ADDED (cli/lib/host_tools.sh, 4): _host_tools_drift_kind,
#     _host_tools_drift_text, _host_tools_presence_drift,
#     _host_tools_doctor_state (ADR-032 D7 doctor/test visibility).
#   ADDED (cli/doctor.sh, 1): _doctor_format_host_tools.
#   ADDED (cli/test.sh, 3): _test_suite_exec, _test_host_tools_host_half, _test_ht_counts.
# Bumped 193 -> 198 by rip-cage-rsh9.17.3.1: 5 ADDED, 0 removed.
#   ADDED (cli/lib/protected_paths.sh, 5): _git_classify_repos (the once-per-rc-up
#     nested-repo classifier, hidden and skip sets), _git_class_guests (the
#     guest paths of one kind in its result), _git_set_has (exact membership),
#     _protected_paths_hidden_repo_dir and _protected_paths_hidden_repo_ensure
#     (the rc-owned README mount source; ADR-002 D11 hide).
# Bumped 198 -> 201 by rip-cage-rsh9.17.3.1 fix round: 3 ADDED, 0 removed.
#   ADDED (cli/lib/protected_paths.sh, 1): _protected_paths_conf_targets (every
#     config mount target, any kind). ADDED (cli/up.sh, 2): _up_hidden_repo_at,
#     _up_drop_hidden_run_args (rc-generated mounts inside a hide are dropped).
# Bumped 201 -> 204 by rip-cage-rsh9.17.3.2: 3 ADDED, 0 removed (cli/up.sh):
#   _up_device_count (devices of the config file + the final msb create argv),
#   _up_device_ceiling_check (the refusal / unmeasured-platform note, ADR-002 D11
#   device ceiling) and _up_dry_run_argv (the dry-run argv assembly, lifted out
#   of cmd_up so the JSON dry-run runs it too).
# Bumped 204 -> 212 by rip-cage-rsh9.17.3.3: 8 ADDED, 0 removed (cli/up.sh), the
#   hidden-repo converge, print and report (ADR-002 D11): _up_hidden_set_sha,
#   _up_add_hidden_repos_label (the label's one producer), _up_hidden_set_change_kind
#   (changed / unrecorded / agree), _up_hidden_set_reason, _up_check_no_reload_hidden,
#   _up_hidden_repos_json (the dry-run JSON key), _up_print_hidden_repos (Hiding /
#   Would hide lines) and _up_report_hidden_repos (the resume / attach report).
# Bumped 213 -> 214 by rip-cage-p4ss.7: 1 ADDED (_seed_claude_session_sources, cli/up.sh), 0 removed.
# Bumped +1 by rip-cage-p4ss.7 QA fold-in: 1 ADDED (_rc_host_project_key, cli/lib/msb_runtime.sh), 0 removed.
# Bumped 212 -> 213 by rip-cage-1hbw: 1 ADDED, 0 removed (cli/up.sh),
#   _pi_sfl_leaf_mode (the one skip/ro/default classifier the symlink-follow
#   mount loop and _symlink_follow_fingerprint share; ADR-019 D1, ADR-027 D5).
# Bumped 218 -> 220 by rip-cage-1spv (cli/up.sh): 7 ADDED, 5 removed.
#   ADDED: _up_lexical_normpath, _up_projection_pieces, _up_guest_path_reaches,
#   _up_check_mount_sources (the absent-source refusal), _up_row_suggestable,
#   _up_warn_missing_projection_rows and _up_warn_uncovered_symlinks (the two
#   pre-launch warnings). REMOVED with rc's HOME-keyed projection and the pi
#   symlink-follow pass (the config's rows carry them now): _collect_symlink_parents,
#   _collect_dangling_symlinks, _pi_sfl_leaf_mode, _symlink_follow_fingerprint,
#   _up_resolve_resume_symlink_fingerprint.
# Bumped 220 -> 226 by the rip-cage-1spv QA fold-in (cli/up.sh): _up_in_or_under,
#   _up_hidden_repo_src, _up_home_forms, _up_agent_state_forbidden, _up_row_narrow_p,
#   _up_symlink_row (the narrowing, the forbidden-state and hidden-source checks).
# Bumped 226 -> 230 by wave 1 (driver:rip-cage-rsh9.5, 2026-11-27): rip-cage-14j4/ey7b
#   (cli/build.sh) _build_msb_load_failed_json, _build_print_digests; rip-cage-apgq
#   (cli/lib/docker.sh) _docker_is_rootless, _docker_start_hint.
# Bumped 230 -> 233 by rip-cage-rsh9.7 (2026-11-27, cli/lib/protected_paths.sh): 3 ADDED,
#   0 removed: _protected_paths_entry_hit (glob/suffix entry matcher),
#   _protected_paths_plain_hit, _protected_paths_depth_cut (the cap-truncation warning).
# Bumped 237 -> 236 by rip-cage-x2p1.14: 1 removed, the one-line forwarder in cli/lib/host_tools.sh.
# Bumped 236 -> 237 by rip-cage-x2p1.5: 1 added, _msb_image_present in cli/lib/msb_runtime.sh.
# Bumped 237 -> 243 by rip-cage-x2p1.6: 6 added in cli/doctor.sh, _doctor_format_{beads_server,skills_mount,cwd,workspace_resolution,bd_version_skew}_probe and _doctor_status_leg.
# Bumped 243 -> 245 by rip-cage-x2p1.1 child 1: 2 added in cli/up.sh, stage functions moved out of cmd_up (_up_preflight_config, _up_preflight_workspace).
# Bumped 245 -> 249 by rip-cage-x2p1.1 child 2: 4 added in cli/up.sh, stage functions moved out of cmd_up (_up_image_sync, _up_resolve_cage, _up_replace_existing, _up_check_existing_cage).
# Bumped 249 -> 252 by rip-cage-x2p1.1 child 3: 3 added in cli/up.sh, stage functions moved out of cmd_up (_up_dry_run_plan_stopped, _up_dry_run_report, _up_attach_running).
# Bumped 252 -> 254 by rip-cage-x2p1.1 child 4: 2 added in cli/up.sh, stage functions moved out of cmd_up (_up_resume_stopped, _up_provision_image).
# Bumped 254 -> 255 by rip-cage-x2p1.1 child 5: 1 added in cli/up.sh, stage functions moved out of cmd_up (_up_create_cage).
# Bumped 255 -> 257 by rip-cage-sygz.4: 2 added, _docker_usable (cli/lib/docker.sh) and _msb_image_is_current (cli/lib/msb_runtime.sh).
# Bumped 257 -> 259 by rip-cage-dgwm: 2 added in cli/up.sh, _up_image_sync_config and _up_provision_config_image.
# Bumped 259 -> 261 by rip-cage-jafw: 2 added in cli/up.sh, _up_dry_run_json_plan and _up_dry_run_report_human (the JSON dry-run adds its devices object to the plan).
# Bumped 261 -> 263 by rip-cage-n7kw.12.2: the generic secret gate replaces the four CCTOK-named auth helpers and _up_check_cctok_secret with _auth_secret_file,, _auth_secret_check, _auth_secret_fail_message, _auth_check_conf_secrets and _up_check_conf_secrets (net +2).
# Bumped 263 -> 265 by the rip-cage-n7kw.12.2 revision: _auth_secrets_dir_problem and _auth_conf_unreadable_message added.
# Bumped 265 -> 264 by the CCTOK shape-check retirement (2026-12-15): removed.
# Bumped 264 -> 267 by rip-cage-n7kw.16.2 (cli/up.sh): _up_projection_rows_resolve, _up_projection_rows_load,
#   _up_projection_table (the projection-rows list loader; the rows are data now).
# Bumped 267 -> 272 by rip-cage-n7kw.16.3: 10 ADDED, 5 removed. ADDED (the generic
#   agent-state seam): _up_state_decls_load, _up_state_row_declared, _up_image_local,
#   _up_precreate_state_sources, _up_precreate_one, _up_warn_unpersisted_state,
#   _cage_state_host_bound (cli/up.sh); _rc_state_decls, _rc_state_dir_persisted,
#   _rc_state_unpersisted (cli/lib/msb_runtime.sh). REMOVED (rc names no agent):
#   _seed_claude_home_dirs, _seed_claude_session_sources, _up_warn_claude_home_mounts,
#   _cage_claude_projects_host_bound, _rc_host_project_key.
# Bumped 272 -> 274 by rip-cage-n7kw.16.3 review R1: _up_state_undeclared_msg (cli/up.sh),
#   _rc_state_undeclared (cli/lib/msb_runtime.sh): an image listing tools but no state.
# Bumped 274 -> 278 by rip-cage-n7kw.16.1: _doctor_secret_env_targets (cli/doctor.sh, the generic
#   auth probe), _agent_config_paths_resolve, _agent_config_paths_load and
#   _beads_redirect_dotdir_hit (cli/lib/protected_paths.sh, agent names as data).
# Bumped 278 -> 280 by rip-cage-sk79: _msb_exec_root (cli/lib/msb_runtime.sh, rip-cage-byfh: the
#   PATH-proof guest-root exec) and _up_apply_owned_dirs (cli/up.sh, rip-cage-sk79.3: own-dir).
# Bumped 280 -> 283 by rip-cage-iq8m: _msb_backend_verdict, _msb_backend_refusal and
#   _check_msb_backend_local (cli/lib/msb_runtime.sh: rc up refuses a non-local msb backend).
# Bumped 283 -> 284 by rip-cage-34nz: _up_dry_prep_refusal_json (the JSON error for
# a refusal inside the held-back mount preparation).
# Bumped 284 -> 288 by rip-cage-r69f.17: 4 ADDED (cli/up.sh), 0 removed: _up_refuse_host_tools_decl,
#   _up_refuse_failed_msb_load, _up_refuse_unrecognized_state, _up_stop_after_failed_init
#   (cmd_up's repeated refusal and cleanup blocks, one home each).
# Bumped 288 -> 291 by rip-cage-r69f.20: 3 ADDED (cli/lib/protected_paths.sh), 0 removed:
#   _rc_list_resolve, _protected_paths_depth_args, _rc_state_root_spelled (one home each for a
#   repeated routine). RENAMED: _up_host_tools_label_value -> _host_tools_label_value, moved
#   from cli/up.sh to cli/lib/host_tools.sh.
# Bumped 291 -> 294 by rip-cage-r69f.21: 3 ADDED, 0 removed: _flag_needs_value and _one_cage_name
#   (cli/lib/output.sh, argument refusals in both formats), _up_warn_create_only_flags (cli/up.sh).
EXPECTED_FN_COUNT=294
_actual_fn_count=$(grep -hoE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$RC" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh 2>/dev/null | wc -l | tr -d ' ')

if [[ "$_actual_fn_count" -eq "$EXPECTED_FN_COUNT" ]]; then
  pass "(b)" "total top-level function defs across rc+cli/+cli/lib/ == ${EXPECTED_FN_COUNT}"
else
  fail "(b)" "function count mismatch (silent redefinition/shadow or dropped function)" \
    "expected ${EXPECTED_FN_COUNT}, got ${_actual_fn_count}"
fi

# No name should be defined more than once across the split (collision-safe,
# per map hazard 3's "193 unique names, no redefinition" claim -- re-verify
# post-split since files can silently duplicate a helper).
_dup_names=$(grep -hoE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$RC" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh 2>/dev/null | sort | uniq -d)
if [[ -z "$_dup_names" ]]; then
  pass "(b2)" "no function name is defined in more than one file"
else
  fail "(b2)" "function name(s) defined more than once across the split" "dup: ${_dup_names}"
fi

echo ""

# ---------------------------------------------------------------------------
# (c) declare -F reachability: after sourcing the shim (exposing functions
#     only -- no dispatch, since rc is sourced not executed here), every one
#     of the functions defined in rc + cli/*.sh + cli/lib/*.sh (EXPECTED_FN_COUNT) must be `declare -F`-
#     reachable. rip-cage-rj68 (S6): cli/lib/msb_flags.sh is now in rc's
#     source list (previously it was not -- see (b)'s comment), so the
#     stale "151 reachable out of 156 on disk" gap is closed; on-disk count
#     and reachable count are the SAME number (113, since rip-cage-ely4.11's
#     drop) from here on. A loud, per-name failure (not just a count) so a
#     reviewer can see exactly which module dropped/misfiled a function.
# ---------------------------------------------------------------------------
echo "=== (c) declare -F reachability: every function defined in rc + cli/*.sh + cli/lib/*.sh is defined after sourcing rc ==="

ALL_FN_NAMES="_flag_needs_value _one_cage_name _up_warn_create_only_flags _rc_list_resolve _protected_paths_depth_args _rc_state_root_spelled _up_refuse_host_tools_decl _up_refuse_failed_msb_load _up_refuse_unrecognized_state _up_stop_after_failed_init _up_dry_prep_refusal_json _msb_backend_verdict _msb_backend_refusal _check_msb_backend_local _msb_exec_root _up_apply_owned_dirs _doctor_secret_env_targets _agent_config_paths_resolve _agent_config_paths_load _beads_redirect_dotdir_hit _auth_check_conf_secrets _auth_conf_unreadable_message _auth_secrets_dir_problem _auth_file_mode _auth_secret_check _auth_secret_fail_message _auth_secret_file _bd_dolt_port_inject_arg _bd_host_preflight _beads_redirect_refusal _build_cage_config_paths _build_dockerfile_outside_cage_mounts _build_msb_load _build_reject_arg _build_warn_stale_containers _check_lfs_stubs _workspace_config_base_url_is_hostile _container_multiplexer _container_mux_hook_cmd _doctor_bd_version_compare _doctor_dead_file_mounts _doctor_format_auth_probe _doctor_format_dead_mounts _doctor_format_host_auth_probe _doctor_format_posture_probe _doctor_format_transcript_persistence_probe _doctor_host _emit_denylist_denial _emit_workspace_config_base_url_error _emit_workspace_config_base_url_warning _git_exec_covers _git_exec_covers_one _git_exec_ro_covers _git_under_ro_target _git_classify_repos _git_class_guests _git_set_has _protected_paths_hidden_repo_dir _protected_paths_hidden_repo_ensure _protected_paths_conf_targets _up_hidden_repo_at _up_drop_hidden_run_args _up_device_count _up_device_ceiling_check _up_dry_run_argv _up_hidden_set_sha _up_add_hidden_repos_label _up_hidden_set_change_kind _up_hidden_set_reason _up_check_no_reload_hidden _up_hidden_repos_json _up_print_hidden_repos _up_report_hidden_repos _image_is_current _mount_src_exposes_secrets_dir _msb_current_image_digest _msb_denied_domains_from_trace_log _msb_exec _msb_exec_interactive _msb_exists _msb_flags_emit_dind_volume _msb_flags_emit_mount _msb_flags_generate _msb_flags_preflight_secret_env _msb_flags_prepare_secret_env _msb_flags_synth_secret_env_name _msb_image_drift_status _msb_image_layer_drift_status _msb_image_present _msb_inspect_json _msb_label _msb_remove _msb_sandbox_image_digest _msb_sandbox_state _msb_secret_violations_from_trace_log _msb_short_image_id _msb_start _msb_stop_graceful _msb_version_verdict _msb_volume_remove _msb_warn_image_layer_drift _prereq_error _probe_tcp _protected_paths_breadcrumb _protected_paths_check_deps _protected_paths_conf_bind_mounts _protected_paths_conf_rows _protected_paths_conf_outside_mounts _protected_paths_conf_secrets_dir_mount _protected_paths_enforce _protected_paths_load _protected_paths_path_match _protected_paths_resolve _protected_paths_secrets_dir _pull_or_build _pull_or_build_local _rc_destroy_refuse _rc_managed_cage_names _rc_source_path_missing_hint _rc_uptime_from_state _resolve_script_dir _run_with_timeout _test_floor_probe_missing_line _up_build_msb_create_argv _up_cage_conf_sha _up_sha256 _up_check_conf_secrets _up_check_multiplexer_available _up_check_network_policy _up_conf_image _up_converge_needed _up_default_multiplexer _up_detect_worktree _up_drift_describe _up_expected_image _up_init_container _up_apply_guest_file_covers _up_json_output _up_prepare_conf_secret_env _up_prepare_docker_mounts _up_prepare_environment _up_prepare_secret_env _up_read_boot_descriptor _up_resolve_conf _up_resolve_mount_source_path _up_resolve_resume_image_drift_running _up_resolve_resume_image_drift_stopped _up_sandbox_image_ref _up_start_container _up_translate_docker_args_to_msb _up_warn_transcript_loss _up_state_decls_load _up_image_local _up_state_row_declared _up_precreate_state_sources _up_precreate_one _up_warn_unpersisted_state _cage_state_host_bound _rc_state_decls _rc_state_dir_persisted _rc_state_unpersisted _rc_state_undeclared _up_state_undeclared_msg check_docker check_jq check_msb check_msb_floor cmd_auth cmd_build cmd_destroy cmd_doctor cmd_test cmd_up container_name json_error log resolve_name resolve_name_for_destroy usage validate_path verify_rc_container _build_docker_image _up_attach_multiplexer _host_tools_fail _host_tools_file _host_tools_load_mounts _host_tools_mount_hit _host_tools_mounts_from_inspect _host_tools_present _host_tools_scan_literal _mount_src_overlaps_authority_dir _protected_paths_authority_dirs _protected_paths_walk_path _host_tools_load _protected_paths_walk_inner _rc_state_root _rc_state_dir _rc_sun_path_max _rc_socket_path_check _host_tools_path_outside_mounts _rc_python3 _rc_python3_check _protected_paths_conf_authority_dir_mount _protected_paths_conf_host_srcs _protected_paths_conf_host_src_refuse _protected_paths_conf_host_src_scan _mount_src_authority_warn _host_tools_label_value _up_host_tools_presence_differs _up_check_no_reload_presence _up_add_host_tools_labels _up_msb_argv_mount_sources _up_drop_run_arg_source _up_host_tools_site2 _up_host_tools_site3_ok _host_tools_state_dir_create _host_tools_gatekeeper_pid _host_tools_pid_is_gatekeeper _host_tools_gatekeeper_alive _host_tools_sock_probe _host_tools_lock_take _host_tools_lock_release _host_tools_gatekeeper_start _host_tools_gatekeeper_stop _host_tools_state_dir_remove _up_host_tools_cage_state_dir _up_host_tools_stop _up_host_tools_gatekeeper_fresh _up_host_tools_running_branch _host_tools_dir_ok _host_tools_pidfile_check _host_tools_gatekeeper_stop_unlocked _host_tools_gatekeeper_start_unlocked _host_tools_gatekeeper_restart _up_host_tools_stop_precheck _host_tools_drift_kind _host_tools_drift_text _host_tools_presence_drift _host_tools_doctor_state _doctor_format_host_tools _test_suite_exec _test_host_tools_host_half _test_ht_counts _up_lexical_normpath _up_projection_rows_resolve _up_projection_rows_load _up_projection_table _up_projection_pieces _up_guest_path_reaches _up_check_mount_sources _up_warn_missing_projection_rows _up_warn_uncovered_symlinks _up_row_suggestable _up_in_or_under _up_hidden_repo_src _up_home_forms _up_agent_state_forbidden _up_row_narrow_p _up_symlink_row _build_msb_load_failed_json _build_print_digests _docker_is_rootless _docker_start_hint _protected_paths_entry_hit _protected_paths_plain_hit _protected_paths_depth_cut _up_warn_resume_version_skew _rc_sanitize _rc_sanitize_stream _rc_exec_sanitized _doctor_format_beads_server_probe _doctor_format_skills_mount_probe _doctor_format_cwd_probe _doctor_format_workspace_resolution_probe _doctor_format_bd_version_skew_probe _doctor_status_leg _up_preflight_config _up_preflight_workspace _up_image_sync _up_resolve_cage _up_replace_existing _up_check_existing_cage _up_dry_run_plan_stopped _up_dry_run_report _up_dry_run_json_plan _up_dry_run_report_human _up_attach_running _up_resume_stopped _up_provision_image _up_create_cage _docker_usable _msb_image_is_current _up_image_sync_config _up_provision_config_image"

# The list is hand-maintained ON PURPOSE: deriving it from the same files'
# definitions would follow a rename and never notice it. Its size must equal
# EXPECTED_FN_COUNT, the independent count from (b), so a function added or
# dropped without updating this list fails here instead of going unchecked.
read -ra _listed_arr <<<"$ALL_FN_NAMES"; _listed_count=${#_listed_arr[@]}
if [[ "$_listed_count" -ne "$EXPECTED_FN_COUNT" ]]; then
  fail "(c0)" "(c)'s name list does not cover every defined function" "list has ${_listed_count} names, EXPECTED_FN_COUNT=${EXPECTED_FN_COUNT}"
fi
# Every name defined on disk must be on the list (names the list lacks are skipped by declare -F).
_unlisted=""
while IFS= read -r _defd; do
  [[ " $ALL_FN_NAMES " == *" ${_defd} "* ]] || _unlisted="${_unlisted} ${_defd}"
done < <(grep -hoE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$RC" "${REPO_ROOT}"/cli/*.sh "${REPO_ROOT}"/cli/lib/*.sh | sed 's/()$//')
if [[ -n "$_unlisted" ]]; then
  fail "(c0)" "function(s) defined on disk but absent from (c)'s name list" "unlisted:${_unlisted}"
fi

_missing=""
_missing_count=0
# shellcheck disable=SC1090
source "$RC"
for _fn in $ALL_FN_NAMES; do
  if ! declare -F "$_fn" >/dev/null 2>&1; then
    _missing="${_missing} ${_fn}"
    _missing_count=$((_missing_count + 1))
  fi
done

if [[ "$_missing_count" -eq 0 ]]; then
  pass "(c)" "all ${EXPECTED_FN_COUNT} functions defined in rc + cli/*.sh + cli/lib/*.sh are declare -F reachable after sourcing rc"
else
  fail "(c)" "${_missing_count} function(s) NOT reachable after sourcing rc" "missing:${_missing}"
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
#     by construction rather than by assertion. Check (c)'s reachability
#     enumeration is what would catch a resurrected reload helper.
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

# No known-dead lib/ functions currently. _config_schema_field_type USED to be
# carved out here (verified unreferenced in the pre-split monolith -- `grep -c
# _config_schema_field_type rc` at the pre-split HEAD found only its own def
# line), but review of rip-cage-tsf2.10.4 caught that the carve-out had gone
# STALE: the function is genuinely referenced from within cli/lib/ itself --
# cli/lib/config.sh:396 (the tag-map type lookup, added by the tsf2.10.3
# loader-v2 work) and cli/lib/config_edit.sh:175 (the write engine's
# schema-type gate, added by this bead) -- so it already satisfies check (f)'s
# "reachable from within lib/ itself" closure rule on its own merits. Leaving
# a stale entry here would mask a REAL future dead-code case behind this
# allowlist (exactly the failure mode this variable exists to prevent), so
# it's removed rather than left in place.
_KNOWN_DEAD_LIB_FNS=" "

_boundary_violations=""
for _libfile in "${REPO_ROOT}"/cli/lib/*.sh; do
  while IFS= read -r _fn; do
    [[ -z "$_fn" ]] && continue
    if [[ "$_KNOWN_DEAD_LIB_FNS" == *" ${_fn} "* ]]; then
      continue
    fi
    # distinct cli/*.sh MODULE files (not lib/) that reference this name
    _module_hits=$(grep -l "\b${_fn}\b" "${REPO_ROOT}"/cli/*.sh 2>/dev/null | wc -l | tr -d ' ')
    # total occurrences across ALL cli/lib/ files, minus 1 for the function's
    # own def line -- a remainder > 0 means some OTHER lib code (its own
    # body calling a sibling helper, or a different lib file) references it,
    # i.e. it's reachable from within lib/ itself (F7 closure member). Using
    # occurrence COUNT (not file-level grep -l) so the function's own
    # single-line definition doesn't trivially satisfy this check.
    _lib_occurrences=$(grep -ohE "\b${_fn}\b" "${REPO_ROOT}"/cli/lib/*.sh 2>/dev/null | wc -l | tr -d ' ')
    _lib_extra=$((_lib_occurrences - 1))
    if [[ "$_module_hits" -ge 2 ]]; then
      continue  # genuine >=2-module cross-cutting helper
    fi
    if [[ "$_lib_extra" -ge 1 ]]; then
      continue  # reachable from within lib/ itself (closure member)
    fi
    # Rule (f): exactly one calling module and no lib-internal caller means the
    # function belongs with that module, not in lib/. Record it; the header
    # forbids it. (A grep -\b substring artifact is fixed by renaming, not by
    # waiving the rule.)
    if [[ "$_module_hits" -eq 1 ]]; then
      _boundary_violations="${_boundary_violations} ${_fn}(in $(basename "$_libfile"), single caller module: $(basename "$(grep -l "\b${_fn}\b" "${REPO_ROOT}"/cli/*.sh | head -1)"))"
      continue
    fi
    _boundary_violations="${_boundary_violations} ${_fn}(in $(basename "$_libfile"))"
  done < <(grep -oE '^[a-zA-Z_][a-zA-Z0-9_]*\(\)' "$_libfile" | sed 's/()$//')
done

if [[ -z "$_boundary_violations" ]]; then
  pass "(f)" "every cli/lib/ function is either a >=2-module cross-cutting helper or lib-closure-reachable"
else
  fail "(f)" "lib function(s) with no cross-module caller and no lib-internal caller (dead lib code?)" "${_boundary_violations}"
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
case "${1:-}" in --version) echo "msb 0.8.5-test-shim"; exit 0 ;; esac
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }  # rip-cage-iq8m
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
_h_in_scope_files="test-manifest-daemon.sh test-manifest-agent-mail.sh test-manifest-cm.sh test-manifest-security.sh test-manifest-cross.sh test-manifest-herdr.sh test-manifest-source.sh test-multiplexer-composable.sh test-multiplexer-config-dynamic.sh"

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

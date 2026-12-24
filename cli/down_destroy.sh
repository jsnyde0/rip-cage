#!/usr/bin/env bash
# cli/down_destroy.sh -- extracted from rc (behavior-preserving decomposition, rip-cage-gto1).
# NOTE: sourced by the rc shim; must NOT set -euo pipefail (shim owns strict mode once).
#
# rip-cage-tsf2.1 (msb migration epic rip-cage-tsf2): REWRITTEN onto msb --
# was docker inspect/stop/rm/volume rm. down/destroy drive a cage created
# by the msb-backed `rc up` (S6, rip-cage-rj68).
#
# THE `down` VERB IS GONE (ADR-031 D3). Stopping a cage is one msb command —
# `msb stop <cage>` — so the wrapper earned nothing. The file keeps its name
# because `destroy` still lives here.
#
# ADR-029 D4 lifecycle corollary (FIRM): any cage-stop path that must
# preserve state uses graceful stop only (`_msb_stop_graceful`, msb_runtime.sh's
# ONLY stop primitive — see that module's own comment for why there is
# deliberately no forced-stop sibling to misuse here).
#
# msb behavioral fact (migration spike): `msb remove` has NO volume-
# deletion flag -- a cage's named volumes (rc-state-<name>,
# rc-history-<name>, rc-mise-cache-<name>) SURVIVE `msb remove` alone.
# `cmd_destroy`'s destroy policy (mirroring the pre-migration docker
# behavior it replaces, which explicitly ran `docker volume rm` per volume)
# therefore ALSO calls the distinct `_msb_volume_remove` primitive per
# volume -- never assumes removing the sandbox cleans its volumes.


# THE CONFIRM PROMPT AND `--force` ARE BOTH GONE (ADR-031 D3, ruled
# 2026-09-16). `rc destroy` used to stop at a TTY and ask "Destroy? [y/N]"
# unless --force was passed. Agent-first means no prompts: the verb already
# takes an exact cage name, so the prompt guarded nothing an operator had not
# already typed, and --force existed only to switch it off. With the prompt
# deleted --force reads nothing, so it is deleted too rather than left as an
# accepted no-op that silently means less than it says.
#
# An unknown flag now fails loud instead of being taken as a cage name: the
# parser's old catch-all would have read `--force` as the name to destroy.
cmd_destroy() {
  local name=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -*)
        [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "rc destroy takes a cage name, not the flag '$1'" "DESTROY_FLAG_UNKNOWN"
        echo "Error: rc destroy takes a cage name, not '$1'." >&2
        echo "       It accepts no flags. (-f/--force retired with the confirmation prompt: ADR-031 D3, agent-first means no prompts.)" >&2
        exit 1
        ;;
      *)
        # One cage per call: a second name used to replace the first in silence.
        if [[ -n "$name" ]]; then
          [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "rc destroy takes one cage name; got '${name}' and '$1'. Nothing was touched." "DESTROY_ONE_NAME"
          echo "Error: rc destroy takes one cage name; got '${name}' and '$1'. Nothing was touched. Run it once per cage." >&2
          exit 2
        fi
        name="$1"; shift ;;
    esac
  done
  # NOT resolve_name: that one ends in singleton auto-select, which on an empty
  # name destroys whatever single cage exists — how the human's daily cage went
  # on 2026-09-17 (rip-cage-ely4.7.13). resolve_name_for_destroy takes the
  # typed name or the cage this directory names, and refuses otherwise.
  # Exit 2 is the plain-mode refusal code; a JSON caller reads .code, which
  # json_error emits with its own exit 1.
  if ! name=$(resolve_name_for_destroy "$name"); then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "rc destroy needs a cage name; it never picks one for you" "DESTROY_NAME_REQUIRED"
    exit 2
  fi

  # The name builds host paths below (the state directory): only the charset a
  # cage name is derived into, and never "." or "..", gets that far.
  if [[ ! "$name" =~ ^[A-Za-z0-9._-]+$ || "$name" == "." || "$name" == ".." ]]; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Not a cage name: $name" "DESTROY_NAME_INVALID"
    echo "Error: '${name}' is not a cage name (letters, digits, '-', '_' and '.' only, never '.' or '..'). Nothing was touched." >&2
    exit 2
  fi

  # rip-cage-o5ie: a sandbox that has ALREADY been removed (e.g. a prior
  # `msb remove`, or a test's own EXIT-trap teardown racing a host-side
  # destroy) must not short-circuit destroy here -- its rc-state-<name>/
  # rc-history-<name> volumes (msb `remove` never deletes volumes, see this
  # file's header comment) would otherwise leak forever. Only verify the
  # rc.source.path label (verify_rc_container) when a sandbox actually
  # exists to check; there is nothing to verify once it's already gone.
  # Either way the two volume names below are derived STRICTLY from the
  # resolved $name -- NEVER an enumerate/wildcard sweep over existing
  # volumes (tests/test-cleanup-failsafe.sh is the incident repro for that
  # class of mistake).
  local sandbox_exists=0
  # The host-tool state directory (ADR-032 D6): read from the rc.state-dir
  # label BEFORE the sandbox is removed (the label goes with it); a cage with
  # no label gets its default directory under the current state root.
  local ht_state_dir=""
  if _msb_exists "$name"; then
    sandbox_exists=1
    verify_rc_container "$name"
    ht_state_dir=$(_msb_label "$name" "rc.state-dir" 2>/dev/null || true)
  else
    # No sandbox AND no leftover volume under this exact name -- genuinely
    # nothing to destroy. Fail loud here (before any confirmation/dry-run
    # prompt), same as the original "container not found" short-circuit.
    if ! msb volume inspect "rc-state-${name}" >/dev/null 2>&1 \
        && ! msb volume inspect "rc-history-${name}" >/dev/null 2>&1 \
        && ! msb volume inspect "rc-mise-cache-${name}" >/dev/null 2>&1; then
      # A gone cage can still have left its gatekeeper and state directory
      # behind: stop and remove them under the name's default directory, say
      # so, then refuse as before.
      if [[ "$DRY_RUN" != "true" ]]; then
        local ht_orphan_dir
        ht_orphan_dir=$(_rc_state_dir "$name")
        if [[ -e "$ht_orphan_dir" || -L "$ht_orphan_dir" ]]; then
          if _host_tools_gatekeeper_stop "$name" "$ht_orphan_dir" \
              && _host_tools_state_dir_remove "$name" "$ht_orphan_dir"; then
            echo "Stopped the orphaned host-tool gatekeeper (if any) and removed its state directory ${ht_orphan_dir}." >&2
          else
            [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Orphaned host-tool state directory ${ht_orphan_dir} not removed" "HOST_TOOLS_STATE_DIR_KEPT"
            echo "rc destroy: the orphaned host-tool state directory ${ht_orphan_dir} was NOT removed (see above)." >&2
            exit 1
          fi
        fi
      fi
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Container not found: $name" "CONTAINER_NOT_FOUND"
      # Same refusal shape as an unresolvable name (rip-cage-ely4.7.13): say
      # which cages are still standing, so a typo reads as a typo rather than
      # as "that cage is already gone".
      _rc_destroy_refuse "container $name not found." \
        "Nothing was removed."
      exit 2
    fi
  fi

  # (the interactive confirmation lived here -- see this function's header for
  # why it and --force were deleted. `rc destroy --dry-run` is what shows you
  # what would go, and it is not a prompt.)

  # Named volumes the cage's config declares outlive it by design (docs/
  # reference/config.md, Named volumes). Read them while the record still
  # exists, so the dry run and the closing message can both name them.
  local vol msb_err="" volumes_kept=()
  if [[ "$sandbox_exists" -eq 1 ]]; then
    while IFS= read -r vol; do
      case "$vol" in
        ""|"rc-state-${name}"|"rc-history-${name}"|"rc-mise-cache-${name}") ;;
        *) volumes_kept+=("$vol") ;;
      esac
    done < <(_msb_inspect_json "$name" | jq -r '[.config.mounts[]? | select(.type == "Named") | .name // empty] | unique | .[]' 2>/dev/null || true)
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    if [[ "$OUTPUT_FORMAT" == "json" ]]; then
      jq -nc --arg name "$name" --arg action "would_destroy" --argjson dry_run true \
        --arg vol1 "rc-state-$name" --arg vol2 "rc-history-$name" --arg vol3 "rc-mise-cache-$name" \
        --arg kept "$(printf '%s\n' ${volumes_kept[@]+"${volumes_kept[@]}"})" \
        '{dry_run: $dry_run, name: $name, action: $action, volumes_removed: [$vol1, $vol2, $vol3],
          volumes_kept: ($kept | split("\n") | map(select(length > 0)))}'
    else
      echo "Would remove container $name"
      echo "Would remove volumes: rc-state-$name, rc-history-$name, rc-mise-cache-$name"
      if [[ ${#volumes_kept[@]} -gt 0 ]]; then
        echo "Would keep volumes, because the cage's config names them: ${volumes_kept[*]}"
      fi
    fi
    return 0
  fi

  # msb remove --force stops (if running) then removes the sandbox. Only
  # attempted when a sandbox actually exists (rip-cage-o5ie): when it's
  # already absent, skip straight to the volume-removal loop below instead
  # of erroring out before reaching it.
  [[ -n "$ht_state_dir" ]] || ht_state_dir=$(_rc_state_dir "$name")
  if ! _host_tools_gatekeeper_stop "$name" "$ht_state_dir"; then
    [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "Host-tool gatekeeper for $name could not be stopped safely; nothing was removed" "HOST_TOOLS_STOP_REFUSED"
    echo "rc destroy: refusing; the host-tool gatekeeper could not be stopped safely (see above). The cage, its volumes and its state directory are untouched. To recover: stop the gatekeeper by hand (pid in ${ht_state_dir}/gatekeeper.pid), remove ${ht_state_dir} yourself, then rerun rc destroy." >&2
    exit 1
  fi
  if [[ "$sandbox_exists" -eq 1 ]]; then
    # The sandbox was found above, so a failure here is msb's to explain.
    if ! msb_err=$(_msb_remove "$name" 2>&1 >/dev/null); then
      [[ "$OUTPUT_FORMAT" == "json" ]] && json_error "msb could not remove $name: ${msb_err:-no message from msb}. Its volumes were not touched." "MSB_ERROR"
      echo "Error: msb could not remove $name: ${msb_err:-no message from msb}" >&2
      echo "       Its volumes were not touched. Fix the cause, then rerun: rc destroy $name" >&2
      exit 1
    fi
    # Clean up worktree gitfile if it exists
    rm -f "${HOME}/.cache/rc/${name}.gitfile"
  fi
  # The whole state directory goes after the sandbox removal (tools.json and
  # the log outlive the gatekeeper until here).
  local ht_dir_kept=0
  _host_tools_state_dir_remove "$name" "$ht_state_dir" || ht_dir_kept=1
  # `msb remove` (above) does NOT delete named volumes (no volume-deletion
  # flag on that command — a separate finding from the migration spike, see
  # this file's own header comment). Explicitly delete this cage's three
  # named volumes via the distinct `msb volume remove` primitive, mirroring
  # the pre-migration docker destroy policy this replaces. A cage whose config
  # names no mise volume (the row belongs to examples/mise), or still names the old
  # shared rc-mise-cache, gets a note that rc-mise-cache-<name> was not found; the
  # shared volume is never touched.
  local volumes_removed=() volumes_failed=()
  for vol in "rc-state-${name}" "rc-history-${name}" "rc-mise-cache-${name}"; do
    if msb_err=$(_msb_volume_remove "$vol" 2>&1 >/dev/null); then
      volumes_removed+=("$vol")
    elif [[ "$msb_err" == *"volume not found"* ]]; then
      [[ "$OUTPUT_FORMAT" == "json" ]] || echo "Note: volume $vol not found, nothing to remove"
    else
      volumes_failed+=("$vol")
      echo "Error: volume $vol was NOT removed: ${msb_err:-no message from msb}" >&2
    fi
  done
  if [[ "$OUTPUT_FORMAT" == "json" ]]; then
    # Each list is one newline-joined string; jq splits it and drops blanks.
    # A volume msb refused, or a host-tool state directory that stayed, also
    # adds error and code: the exit is 1. With both, error names both and code
    # is the volume's.
    local ht_kept_dir=""
    [[ "$ht_dir_kept" -eq 0 ]] || ht_kept_dir="$ht_state_dir"
    jq -nc --arg name "$name" --arg action "destroyed" \
      --arg removed "$(printf '%s\n' ${volumes_removed[@]+"${volumes_removed[@]}"})" \
      --arg kept "$(printf '%s\n' ${volumes_kept[@]+"${volumes_kept[@]}"})" \
      --arg failed "$(printf '%s\n' ${volumes_failed[@]+"${volumes_failed[@]}"})" \
      --arg dir "$ht_kept_dir" \
      'def names: split("\n") | map(select(length > 0));
       {name: $name, action: $action, volumes_removed: ($removed | names),
        volumes_kept: ($kept | names), volumes_failed: ($failed | names)}
       | (.volumes_failed | length > 0) as $vol
       | if $vol or $dir != "" then . + {
           error: ([if $vol then "msb could not remove: \(.volumes_failed | join(", "))." else empty end,
                    if $dir != "" then "The host-tool state directory \($dir) was not removed." else empty end,
                    "See stderr for the reason."] | join(" ")),
           code: (if $vol then "VOLUME_REMOVE_FAILED" else "HOST_TOOLS_STATE_DIR_KEPT" end)}
         else . end'
  else
    local gone_msg="Container $name destroyed."
    [[ "$sandbox_exists" -eq 1 ]] || gone_msg="Container $name was already gone."
    echo "${gone_msg} Volumes removed: ${volumes_removed[*]:-none}."
    if [[ ${#volumes_kept[@]} -gt 0 ]]; then
      echo "Volumes kept, because the cage's config names them: ${volumes_kept[*]}. To delete one: msb volume remove <name>"
    fi
  fi
  # Everything rc could remove is gone; a volume msb refused is still there.
  local rc_status=0
  [[ ${#volumes_failed[@]} -eq 0 ]] || rc_status=1
  if [[ "$ht_dir_kept" -eq 1 ]]; then
    echo "rc destroy: the host-tool state directory ${ht_state_dir} was NOT removed (see above)." >&2
    return 1
  fi
  return "$rc_status"
}


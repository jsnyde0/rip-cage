#!/usr/bin/env bash
# cli/lib/msb_runtime.sh -- msb-backed runtime primitives (rip-cage-rj68, S6
# of the msb migration epic rip-cage-tsf2). NOTE: sourced by the rc shim;
# must NOT set -euo pipefail (shim owns strict mode once).
#
# This module is the msb-side counterpart to cli/lib/docker.sh, providing the
# same class of primitive (state read, label read, exec, stop/start, remove)
# for the lifecycle-verb code paths (cli/up.sh's create/resume, cli/doctor.sh,
# and the shared resolve_name/verify_rc_container/_container_multiplexer
# helpers in cli/lib/container.sh) -- ADR-029 D1 is a hard cutover, not a dual
# backend, so these replace their docker-backed equivalents at every call site
# those modules touch; they do not coexist with them there.
#
# `docker.sh` stays live because the image is still built and inspected with
# docker: the rc dispatcher runs check_docker for `rc build` only (cli/up.sh reads
# the local image through docker when its daemon answers, _docker_usable), and its
# _run_with_timeout wraps check_msb below and cli/doctor.sh's runtime probes.


# check_msb -- verifies the msb CLI is installed and responsive (msb-side
# counterpart to docker.sh's check_docker). `rc doctor` skips this the same
# way `rc doctor --host` skips check_docker, for the same reason: doctor's
# job on that path IS to diagnose an unreachable runtime.
check_msb() {
  if ! command -v msb &>/dev/null; then
    if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
      json_error "msb is required but not installed. Install: https://github.com/microsandbox/microsandbox" "MSB_NOT_INSTALLED"
    fi
    echo "Error: 'msb' is required but not installed." >&2
    echo "  Install: https://github.com/microsandbox/microsandbox" >&2
    exit 1
  fi
  local _preflight_timeout="${RC_MSB_PREFLIGHT_TIMEOUT:-5}"
  local _rc=0
  _RC_MSB_VERSION_RAW=$(_run_with_timeout "$_preflight_timeout" msb --version 2>/dev/null) || _rc=$?
  if [[ "$_rc" -eq 0 ]]; then
    return 0
  fi
  local _msg
  if [[ "$_rc" -eq 124 ]]; then
    _msg="msb is unresponsive (no reply within ${_preflight_timeout}s)."
  else
    _msg="msb is not reachable (msb --version exited $_rc)."
  fi
  if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
    json_error "$_msg" "MSB_UNREACHABLE"
  fi
  echo "Error: $_msg" >&2
  exit 1
}


# RC_MSB_MIN_VERSION -- the one msb version floor (rip-cage-mssj). Read by
# check_msb_floor (the `rc up` preflight) and by `rc doctor --host`. Before
# 0.8.4, msb forwards non-HTTP bytes inside an intercepted TLS connection to a
# name-allowed host and runs secret substitution on them
# (superradcompany/microsandbox#2186, fixed by #2192). The shipped template
# runs exactly that shape: strict on, a secret bound, so msb intercepts. 0.8.2
# also stopped hostname-allowed UDP (QUIC) slipping past strict (#2164).
# Before 0.8.5 (0.7.16 onward), a program built in the guest onto a shared
# mount (bind or named volume) fails exec with EACCES (#2121, fixed by #2125):
# mise toolchains on rc-mise-cache and anything compiled into /workspace.
# Raised from 0.7.8 by rip-cage-i66t, to 0.8.5 by rip-cage-t4d9; 0.7.8 was the
# header_fields floor (#1639, rip-cage-2a7t), which 0.8.5 keeps.
RC_MSB_MIN_VERSION="0.8.5"
RC_MSB_FLOOR_ISSUE="superradcompany/microsandbox#2186, #2121"


# _msb_version_verdict RAW -- compares the x.y.z in a `msb --version` string
# against RC_MSB_MIN_VERSION. Echoes "ok <ver>", "below <ver>", or "unknown"
# when RAW carries no x.y.z. The first x.y.z wins and any suffix is ignored,
# so a "0.7.4-rc1" pre-release reads as 0.7.4.
_msb_version_verdict() {
  local _ver
  _ver=$(printf '%s\n' "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1) || true
  if [[ -z "$_ver" ]]; then
    echo "unknown"
    return 0
  fi
  local _a _b _i
  IFS=. read -r -a _a <<<"$_ver"
  IFS=. read -r -a _b <<<"$RC_MSB_MIN_VERSION"
  for _i in 0 1 2; do
    if (( 10#${_a[$_i]} > 10#${_b[$_i]} )); then echo "ok $_ver"; return 0; fi
    if (( 10#${_a[$_i]} < 10#${_b[$_i]} )); then echo "below $_ver"; return 0; fi
  done
  echo "ok $_ver"
}


# _msb_backend_verdict -- which backend msb's active context selects
# (rip-cage-iq8m). msb 0.7.9 added saved backend profiles ('msb context use'),
# and rc passes no backend flag, so a remote context would take a cage's host
# mounts, host-tool vsock link and secrets to a backend that cannot honour
# them. Reads `msb context --format json` .kind once. Echoes "local",
# "remote <kind>" for any other kind, or "unreadable <why>" when the read
# fails, times out or is not JSON with a string .kind -- the caller treats
# both of the last two as a refusal (fail closed). The one home of the rule: a
# future remote mode (the hosted-cages fog, rip-cage-38k1) lifts it here.
_msb_backend_verdict() {
  local _t="${RC_MSB_PREFLIGHT_TIMEOUT:-5}" _raw _rc=0 _kind
  _raw=$(_run_with_timeout "$_t" msb context --format json 2>/dev/null) || _rc=$?
  if [[ "$_rc" -eq 124 ]]; then
    echo "unreadable 'msb context --format json' gave no reply within ${_t}s"; return 0
  elif [[ "$_rc" -ne 0 ]]; then
    echo "unreadable 'msb context --format json' exited ${_rc}"; return 0
  fi
  if ! _kind=$(printf '%s' "$_raw" | jq -er '.kind | strings' 2>/dev/null) || [[ -z "$_kind" ]]; then
    echo "unreadable 'msb context --format json' printed no JSON .kind"; return 0
  fi
  if [[ "$_kind" == "local" ]]; then
    echo "local"
  else
    echo "remote ${_kind}"
  fi
}

# _msb_backend_refusal VERDICT -- the refusal text for a non-local verdict.
_msb_backend_refusal() {
  local _what
  case "$1" in
    remote\ *) _what="msb's active backend is '${1#remote }', not local" ;;
    *) _what="rc could not confirm msb's active backend is local (${1#unreadable })" ;;
  esac
  echo "${_what}. rip-cage runs cages on the local msb backend only; remote backends are not supported yet (they cannot honour host mounts, the host-tool link or secrets). Switch back with 'msb context reset', or 'msb context use <local profile>'."
}


# check_msb_floor -- `rc up`'s version floor; runs after check_msb, reading
# the version string check_msb captured. Below the floor it refuses: the
# shipped template runs strict with a secret bound, where such an msb passes
# non-HTTP bytes and substitutes secrets into them, and a program built in
# the cage onto a mount does not run (see RC_MSB_MIN_VERSION).
# At or above the floor it also refuses a non-local msb backend
# (_check_msb_backend_local).
# One `msb update` clears it. A version string rc cannot parse is refused too
# (rip-cage-rsh9.13, ruled 2026-12-27): the floor guards a secret leak, so a
# floor rc cannot check is not met. The refusal quotes what msb printed. Only
# `rc up` checks the floor: destroy, test and doctor stay usable on any msb.
check_msb_floor() {
  local _verdict _ver
  _verdict=$(_msb_version_verdict "${_RC_MSB_VERSION_RAW:-}")
  _ver="${_verdict#* }"
  case "$_verdict" in
    ok\ *) _check_msb_backend_local; return 0 ;;
    unknown)
      local _raw _umsg
      _raw=$(_rc_sanitize "${_RC_MSB_VERSION_RAW:-}")
      _umsg="could not read an x.y.z version from 'msb --version', which printed: '${_raw:0:200}'. rip-cage needs msb ${RC_MSB_MIN_VERSION} or newer, because an older msb can leak a bound secret (${RC_MSB_FLOOR_ISSUE}), and it refuses when it cannot tell. Reinstall or update msb ('msb update')."
      if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
        json_error "$_umsg" "MSB_VERSION_UNREADABLE"
      fi
      echo "Error: $_umsg" >&2
      exit 1
      ;;
  esac
  local _msg="msb ${_ver} is below rip-cage's floor ${RC_MSB_MIN_VERSION}: below 0.8.4, inside an intercepted TLS connection it forwards non-HTTP bytes to an allowed host and substitutes bound secrets into them (superradcompany/microsandbox#2186), the exact shape the shipped config template runs (strict on, a secret bound); below 0.8.5, a program built in the cage onto a mount fails with Permission denied (#2121). Upgrade with 'msb update' (it restarts running cages)."
  if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
    json_error "$_msg" "MSB_BELOW_FLOOR"
  fi
  echo "Error: $_msg" >&2
  exit 1
}

# _check_msb_backend_local -- `rc up` refuses unless msb's active backend is
# local (_msb_backend_verdict, fail closed). Part of check_msb_floor, so it
# runs wherever the version floor does.
_check_msb_backend_local() {
  local _verdict _msg
  _verdict=$(_msb_backend_verdict)
  [[ "$_verdict" == "local" ]] && return 0
  _msg=$(_msb_backend_refusal "$_verdict")
  if [[ "${OUTPUT_FORMAT:-human}" == "json" ]]; then
    json_error "$_msg" "MSB_BACKEND_NOT_LOCAL"
  fi
  echo "Error: $_msg" >&2
  exit 1
}


# _msb_inspect_json NAME -- raw `msb inspect NAME --format json` output on
# stdout. Returns non-zero (no output) when the sandbox does not exist —
# every reader below (_msb_sandbox_state, _msb_label, _msb_exists) composes
# on this single call shape, matching docker.sh's `docker inspect` idiom.
# A caller that must judge several labels of one cage from ONE read sets
# `local _MSB_INSPECT_SNAPSHOT=<json>`; every read below it answers from that.
_msb_inspect_json() {
  local name="$1"
  if [[ -n "${_MSB_INSPECT_SNAPSHOT:-}" ]]; then printf '%s\n' "$_MSB_INSPECT_SNAPSHOT"; return 0; fi
  msb inspect "$name" --format json 2>/dev/null
}


# _msb_sandbox_state NAME -- echoes "running" or "exited" for a real sandbox
# (msb's Running/Stopped, translated onto the docker.State.Status vocabulary
# cli/up.sh's existing state-branch logic already reads, so that logic keeps
# working unchanged). msb's Crashed (the VM died without a stop) also reads
# "exited" (rip-cage-4ev0): every resume is a fresh kernel boot, and `msb start`
# resumes a Crashed sandbox exactly like a Stopped one (measured live on msb
# 0.7.8), so plain rc up resumes it and --replace recreates it. Any other
# reported status prints "unknown" (defensive — e.g. msb's user Paused, or a
# status a future release adds, must not silently be misread as
# running/exited).
#
# With no status to read it echoes "" and returns 1 when the sandbox is absent,
# 2 when that could not be established (rip-cage-6s5a). `msb inspect` fails the
# same way for a missing sandbox and for a transient error, so absence needs a
# second witness: `msb list` succeeds and does not name it. A caller that
# creates on "absent" must refuse on 2.
_msb_sandbox_state() {
  local name="$1"
  local raw status="" listed
  if raw=$(_msb_inspect_json "$name"); then
    status=$(jq -r '.status // empty' <<<"$raw" 2>/dev/null) || status=""
  fi
  case "$status" in
    Running) echo "running" ;;
    Stopped|Crashed) echo "exited" ;;
    "")
      echo ""
      # An answer without a status is still an answer: the cage exists.
      [[ -z "$raw" ]] || return 2
      listed=$(msb list --format json 2>/dev/null) || return 2
      listed=$(jq -r '.[].name' <<<"$listed" 2>/dev/null) || return 2
      if grep -qxF -- "$name" <<<"$listed"; then return 2; fi
      return 1
      ;;
    *) echo "unknown" ;;
  esac
}


# _msb_label NAME KEY -- echoes the real label value from `msb inspect`
# (`.config.labels[KEY]`), or empty (never an error string) when the
# sandbox or the key is absent. Returns non-zero only when the sandbox
# itself does not exist (mirrors docker.sh's `docker inspect --format`
# idiom, which callers rely on for the "container absent" branch).
_msb_label() {
  local name="$1" key="$2"
  local raw
  raw=$(_msb_inspect_json "$name") || return 1
  jq -r --arg k "$key" '.config.labels[$k] // empty' <<<"$raw" 2>/dev/null
}


# _msb_exists NAME -- true (0) if a real sandbox by this name exists
# (running or stopped), false (1) otherwise.
_msb_exists() {
  local name="$1"
  _msb_inspect_json "$name" >/dev/null
}


# _msb_sandbox_image_digest NAME -- echoes the sha256:... digest of the
# image a real sandbox was created from (`.config.manifest_digest`).
# Returns non-zero with empty output when the sandbox is absent. Feeds
# this module's own _msb_image_drift_status (msb-side counterpart to
# comparing `docker inspect --format '{{.Image}}'` against `docker image
# inspect --format '{{.Id}}'`).
_msb_sandbox_image_digest() {
  local name="$1"
  local raw
  raw=$(_msb_inspect_json "$name") || return 1
  jq -r '.config.manifest_digest // empty' <<<"$raw" 2>/dev/null
}


# _msb_current_image_digest IMAGE -- echoes the sha256:... digest of the
# named image in msb's LOCAL image cache (`msb image list`), or empty with
# non-zero return when the image is not present locally.
_msb_current_image_digest() {
  local image="$1"
  local raw
  raw=$(msb image list --format json 2>/dev/null) || return 1
  local digest
  digest=$(jq -r --arg img "$image" '.[] | select(.reference == $img) | .digest' <<<"$raw" 2>/dev/null | head -1)
  [[ -n "$digest" ]] || return 1
  echo "$digest"
}


# _msb_image_present IMAGE -- exit 0 iff msb's local image cache lists IMAGE
# by reference. Silent; any failure (msb down, empty or non-array output) is
# "not present" (non-zero), never an error.
_msb_image_present() {
  msb image list --format json 2>/dev/null | jq -e --arg img "$1" \
    'any(.[]?; .reference == $img)' >/dev/null 2>&1
}


# _msb_image_is_current IMAGE -- exit 0 iff msb's cached IMAGE carries an
# org.opencontainers.image.version label equal to RC_VERSION: _image_is_current
# (cli/build.sh), read from msb's store instead of docker's, so `rc up` can
# judge a cached image on a host with no docker (rip-cage-sygz.4). RC_VERSION
# "unknown" reads as current, as there. Any failure reads as not current.
_msb_image_is_current() {
  [[ "${RC_VERSION:-unknown}" == "unknown" ]] && return 0
  local _label
  _label=$(msb image inspect "$1" --format json 2>/dev/null \
    | jq -r '.config.labels["org.opencontainers.image.version"] // ""' 2>/dev/null) || return 1
  [[ -n "$_label" && "$_label" == "$RC_VERSION" ]]
}


# _msb_short_image_id -- strip the sha256: prefix and truncate to 12 hex
# chars, matching docker's own short-ID convention (what `docker images`
# displays). Used only for human/JSON message formatting — comparisons
# always use the full sha256:... IDs (_msb_image_drift_status below).
_msb_short_image_id() {
  local _id="${1#sha256:}"
  echo "${_id:0:12}"
}


# _msb_image_drift_status (rip-cage-jnvb / D-a) — compare the image ID a sandbox is pinned
# to (msb inspect, _msb_sandbox_image_digest) against the currently resolved
# $IMAGE (honors $IMAGE/RC_IMAGE, rc:'RC_IMAGE:-rip-cage:latest' — never hardcode rip-cage:latest).
# Both formats always return a sha256:... ID (reviewer-confirmed: no "<no
# value>" shape risk), so comparing by ID is robust to the old image
# becoming untagged/dangling after a rebuild.
#
# ROOT CAUSE this guards against: `rc build` creates a new image, but an
# already-existing stopped container stays pinned to the OLD image ID.
# Blind-resuming ran the NEW image's resume logic (e.g. init execs a script
# baked into the image via msb exec, cli/up.sh:'/usr/local/bin/init-rip-cage.sh') against the OLD container's
# filesystem -> raw OCI "stat ... no such file" crash + self-stop.
#
# SCOPE BOUND (design D-a): this only catches image/container ID drift. It
# does NOT catch "rc script updated without rebuild" (same image ID,
# different resume logic) — that adjacent class is rip-cage-h2hl.
#
# Single-sourced comparator behind TWO thin per-caller wrappers (mirrors
# the mode-arg-or-thin-wrappers guidance in the design):
#   cli/up.sh _up_resolve_resume_image_drift_stopped — abort loud, before msb start
#   cli/up.sh _up_resolve_resume_image_drift_running — warn-only, proceed
# The comparator itself has no opinion on what a status means to a caller.
#
# This comparator NEVER calls exit/json_error itself (post-review M2
# hardening) — the abort-vs-warn-vs-recreate decision belongs entirely to
# the caller. A transient msb-inspect failure on the CONTAINER (e.g. a
# TOCTOU race — the container was removed between the caller's state-check
# and this guard) must hard-abort on cli/up.sh's stopped branch (unchanged,
# matches every sibling resolver's fail-loud idiom) but must NOT abort on
# the running branch (D-c: never interrupt a live agent session over an
# unverifiable-but-not-necessarily-broken drift check). Forking the compare
# logic per caller would violate the single-sourced-comparator design intent
# — instead, the failure is reported via a distinct status code and each
# caller decides what to do with it.
#
# Sets _RC_IMAGE_DRIFT_STORED / _RC_IMAGE_DRIFT_CURRENT (short IDs, for
# message reuse by the callers above; empty on status 3; renamed from
# _UP_IMAGE_DRIFT_STORED/_CURRENT by rip-cage-syzk's move).
# Returns: 0 = match, 1 = mismatch, 2 = current image ($IMAGE) not found,
#          3 = msb inspect failed for the CONTAINER itself.
# Parameters: $1 name, $2 expected image tag (optional, default $IMAGE;
#   rip-cage-80c8: cli/up.sh passes RC_IMAGE, else the cage config's image:,
#   else rip-cage:latest -- see _up_expected_image)
_msb_image_drift_status() {
  local _name="$1" _expected="${2:-}"
  local _stored_image
  if ! _stored_image=$(_msb_sandbox_image_digest "$_name"); then
    _RC_IMAGE_DRIFT_STORED=""
    _RC_IMAGE_DRIFT_CURRENT=""
    return 3
  fi
  _RC_IMAGE_DRIFT_STORED=$(_msb_short_image_id "$_stored_image")
  local _current_image
  # IMAGE (the global set by the IMAGE= assignment in rc, IMAGE="${RC_IMAGE:-rip-cage:latest}") is
  # intentional here, not a typo for _msb_current_image_digest's own
  # lowercase `image` PARAMETER (a different function's local, now in the
  # same file post-move) -- this file-local coincidence is exactly what
  # SC2153's heuristic false-positives on below; the pre-move code (cli/up.sh,
  # no local `image` var in that file) never triggered it.
  # shellcheck disable=SC2153
  [[ -n "$_expected" ]] || _expected="$IMAGE"
  if ! _current_image=$(_msb_current_image_digest "$_expected"); then
    _RC_IMAGE_DRIFT_CURRENT=""
    return 2
  fi
  _RC_IMAGE_DRIFT_CURRENT=$(_msb_short_image_id "$_current_image")
  [[ "$_stored_image" == "$_current_image" ]] && return 0
  return 1
}


# _msb_image_layer_drift_status (rip-cage-7bs3) — detects msb's local image
# cache for $IMAGE holding DIFFERENT layer content than docker's local image
# store for the SAME $IMAGE, so a cage boot from msb's cache can't silently
# run stale bits `rc build`/`docker build` already replaced. Sibling
# comparator to _msb_image_drift_status above (that one compares a SANDBOX's
# pinned image against the current $IMAGE; this one compares the two
# STORES' notion of $IMAGE itself), copying its no-opinion contract exactly
# (see that function's header): this NEVER calls exit/json_error — the
# abort-vs-warn decision belongs entirely to the caller (here, always warn;
# see _msb_warn_image_layer_drift below).
#
# MECHANISM CORRECTION (rip-cage-7bs3 bead notes, probed live 2026-09-04):
# the acceptance text says "digest", but docker's and msb's own image
# digests (OCI manifest digest vs. docker's config-blob .Id) are computed
# over DIFFERENT encodings of the same image and are NEVER equal, even for
# the image in both stores from the SAME `rc build` (verified live: 0/1
# pairs equal). A literal digest compare would fire on every build — as
# useless as never firing. What IS byte-identical across both stores is the
# UNCOMPRESSED LAYER DIFF_ID LIST (content-addressed on the raw layer tars,
# verified live 35/35 layers equal): `docker image inspect $IMAGE --format
# '{{json .RootFS.Layers}}'` vs. `msb image inspect $IMAGE --format json |
# jq -c '[.layers[].diff_id]'`. This function implements the acceptance's
# INTENT (detect a stale msb-cached $IMAGE) via that comparator, not the
# literal digest wording — do not "fix" this back to a digest compare.
#
# Returns: 0 = both stores hold $IMAGE and the diff_id lists match, 1 = both
#          hold it and the lists differ (the divergence this bead exists to
#          catch), 2 = docker does not have $IMAGE, 3 = msb does not have
#          $IMAGE, 4 = `msb image inspect` is unusable (rip-cage-12f2 —
#          verb/`--format json` unsupported, or a successful inspect whose
#          output carries no `layers[].diff_id`).
#
# DECISION (rip-cage-12f2, driver:rip-cage-54q3.6, 2026-09-04): status 3 used
# to collapse THREE distinct mechanisms — msb genuinely lacking $IMAGE, `msb
# image inspect` exiting non-zero because the verb/flag is unsupported, and a
# zero-exit inspect whose JSON shape lacks `layers[].diff_id`. `msb image
# inspect` exiting non-zero is ITSELF ambiguous between "msb does not hold
# the image" and "the verb/flag is unsupported on this msb build" — a more
# basic verb (`msb image list --format json`, already used by cli/up.sh's
# image-absent probe) discriminates the two: $IMAGE listed there but inspect
# still failed means inspect itself is unusable (4); not listed means msb
# genuinely doesn't have it (3). No msb version floor is declared — nothing
# in this repo or verified on this host establishes which msb release
# introduced `image inspect --format json`, so a floor number would be an
# invented fact (see the bead's DESIGN and its binding comment for the full
# reasoning). Do not re-collapse 3 and 4 back together.
# Parameters: none (uses global $IMAGE, same as _msb_image_drift_status).
_msb_image_layer_drift_status() {
  local _docker_layers
  # IMAGE is the global set by the IMAGE= assignment in rc (IMAGE="${RC_IMAGE:-rip-cage:latest}")
  # -- see _msb_image_drift_status's own SC2153 note above for why this
  # file-local `image` coincidence needs the disable.
  # shellcheck disable=SC2153
  if ! _docker_layers=$(docker image inspect "$IMAGE" --format '{{json .RootFS.Layers}}' 2>/dev/null); then
    return 2
  fi
  _docker_layers=$(jq -c '.' <<<"$_docker_layers" 2>/dev/null)
  [[ -z "$_docker_layers" || "$_docker_layers" == "null" ]] && return 2

  local _msb_raw _msb_layers
  if ! _msb_raw=$(msb image inspect "$IMAGE" --format json 2>/dev/null); then
    # Non-zero exit is ambiguous by itself (msb exits non-zero both when it
    # lacks $IMAGE and when the verb/flag is unsupported) — fall back to a
    # more basic verb to tell the two apart.
    if _msb_image_present "$IMAGE"; then
      return 4
    fi
    return 3
  fi
  _msb_layers=$(jq -c '[.layers[].diff_id]' <<<"$_msb_raw" 2>/dev/null)
  [[ -z "$_msb_layers" || "$_msb_layers" == "null" ]] && return 4

  [[ "$_docker_layers" == "$_msb_layers" ]] && return 0
  return 1
}


# _msb_warn_image_layer_drift (rip-cage-7bs3) — shared warn-emitter over
# _msb_image_layer_drift_status, called from both `rc build` (AFTER
# _build_msb_load, both the JSON and human-output call sites — cli/build.sh)
# and `rc up` (BOTH branches — cli/up.sh: the image-present branch, and,
# since rip-cage-0v47, the image-absent/new-container branch too, called
# there AFTER the new _build_msb_load call site it added). Single-sourced so
# the message is never written twice.
#
# CORRECTION (rip-cage-528o fix round, adversarial finding F1) — HISTORY,
# kept for the record: this header used to justify the `rc up` image-ABSENT
# path with "_pull_or_build already re-provisions and ends in
# _build_msb_load, so there is nothing to warn about there". That claim was
# FALSE at the time: _build_msb_load was invoked from exactly two places —
# cmd_build's two `_build_msb_load || true` call sites. On the image-absent path
# _pull_or_build delegated to _pull_or_build_local, which ran `docker
# build`, ran the two root-owned validators, and returned — it never
# converted the result into msb's cache. So `rc up`'s auto-provisioning
# genuinely never loaded the image into msb, and this emitter was
# unreachable from that path by construction (`_RC_MSB_LOAD_SUCCEEDED` was
# never set there, so the status-3 branch below was permanently inert on
# `rc up`). That gap was filed separately as rip-cage-0v47 (which also owned
# the same false claim mirrored in cli/up.sh's rc up image-absent block).
#
# CLOSED (rip-cage-0v47): `rc up`'s new-container provisioning block
# (cli/up.sh, immediately after a successful `_pull_or_build`) now calls
# _build_msb_load itself, then calls this emitter — the same
# after-the-load ordering `rc build` already used. None of the three
# statements above are true anymore: `rc up` now runs _build_msb_load on
# its image-absent path, sets _RC_MSB_LOAD_SUCCEEDED there like `rc build`
# does, and the status-3 branch below is reachable — and thus meaningful —
# from `rc up` too, not just `rc build`.
#
# POSTURE (brain:rip-cage ruling 2026-09-03, binding on this bead too):
# advisory, fail-LOUD, never fail-closed — this function never changes an
# exit code, gates a build, or refuses a boot; it only ever prints to
# stderr (so stdout JSON stays parseable, the same idiom
# _build_warn_stale_containers / _build_msb_load already use) and returns 0.
#
# NOTHING TO CHECK (silent, matching _build_msb_load's own precedent at
# cli/build.sh and rip-cage-5jrt's msb-absent carve-out): docker or msb is
# not installed at all, so there is no pair of stores to compare.
#
# NOTHING TO CHECK: status 2 (docker does not have $IMAGE) stays silent --
# there is no just-built image to compare against, and at the `rc up` call
# site _image_absent's own re-provisioning already covers it.
#
# CANNOT CHECK (rip-cage-528o -- this branch REPLACES 7bs3's original
# "status 2/3 are ALSO silent" posture, which was only ever right for
# status 2): status 3 means msb does not hold $IMAGE, or `msb image
# inspect` failed. Read cold that is ambiguous, which is why 7bs3 left it
# silent: on a Docker-only host, or after any of _build_msb_load's
# never-attempted-load paths (msb absent, mktemp failure, docker save
# failure, sub-threshold "not a real build" archive), status 3 is expected
# and saying anything would make every fake-docker PATH-shim fixture in
# this repo newly emit -- breaking the suites that assert clean/scoped
# `rc build` stderr. The disambiguator is _RC_MSB_LOAD_SUCCEEDED
# (cli/build.sh): it is 1 ONLY when a real-sized archive was handed to a
# real `msb load` that reported success. In THAT state, status 3 means the
# load reported success but did not land -- the image cache is unverified
# and a cage could boot from a stale image -- so it must be loud. `rc up`'s
# image-PRESENT call site runs _build_msb_load only when its resync fires
# (drift status 1, rip-cage-7yvy); with no resync the flag is whatever a
# prior call left it at (unset/0 in a fresh shell) and this branch stays
# inert there. `rc up`'s image-ABSENT call site (rip-cage-0v47) always runs
# _build_msb_load first, in the same process, so this branch IS live there:
# a load that reports success but doesn't land is loud on `rc up` too, not
# just `rc build`. Default 0 via ${...:-0} keeps this safe under
# `set -u` when _build_msb_load never ran at all.
#
# POSTURE REMINDER for the status-3 branch: still advisory. It prints to
# stderr and this function still returns 0 -- `rc build`'s exit code is
# unchanged (rip-cage-528o acceptance criterion 1).
_msb_warn_image_layer_drift() {
  command -v docker >/dev/null 2>&1 || return 0
  command -v msb >/dev/null 2>&1 || return 0
  local _status=0
  _msb_image_layer_drift_status || _status=$?
  if [[ "$_status" -eq 3 && "${_RC_MSB_LOAD_SUCCEEDED:-0}" -eq 1 ]]; then
    echo "Warning: msb's image cache for '${IMAGE}' could not be verified after 'msb load' reported success — msb does not report holding that image, so a cage booted from msb's cache would run a STALE image or fail to start. Run 'docker save ${IMAGE} | msb load --tag ${IMAGE}' (or re-run 'rc build') to resync msb's cache." >&2
    return 0
  fi
  if [[ "$_status" -eq 4 && "${_RC_MSB_LOAD_SUCCEEDED:-0}" -eq 1 ]]; then
    # rip-cage-12f2: msb DOES hold $IMAGE (or a successful inspect returned
    # unusable JSON) — this is a portability gap in `msb image inspect`
    # itself, not evidence the load didn't land, so it must not print the
    # status-3 "could not be verified" / resync wording (that would send an
    # operator chasing a non-existent stale-cache problem).
    echo "Warning: 'msb image inspect ${IMAGE} --format json' is unusable on this msb build (unsupported verb/flag, or its output carries no layers[].diff_id) — rip-cage cannot verify whether msb's cached '${IMAGE}' matches docker's local image. This is a msb version/feature gap, not a sign the load failed; upgrade msb if you want this check to run." >&2
    return 0
  fi
  # rip-cage-jblx B1: skip when _build_msb_load already warned in this
  # process. Its failure left msb's cache on the previous build, so the drift
  # is that same failure, and "re-run rc build" would fail the same way.
  # A load that succeeded or stayed silent leaves the flag 0 (it resets on
  # each _build_msb_load entry), so drift that persists after it still warns.
  if [[ "$_status" -eq 1 && "${_RC_MSB_LOAD_WARNED:-0}" -ne 1 ]]; then
    echo "Warning: msb's cached '${IMAGE}' image has different layer content than docker's local '${IMAGE}' image — a cage booted from msb's cache would run a STALE image. Run 'docker save ${IMAGE} | msb load --tag ${IMAGE}' (or re-run 'rc build') to resync msb's cache." >&2
  fi
  return 0
}


# _msb_exec [-w DIR] NAME ARGS... -- run a real command in a running sandbox
# non-interactively (msb-side counterpart to `docker exec NAME ARGS...`).
# stdout/stderr pass through; exit code propagates. stdin is closed: no
# caller feeds one, and msb exec does not return until its stdin hits EOF
# when that stdin is a pipe or socket, even after the guest command exits
# (measured on msb 0.7.3, rip-cage-q146; a tty is unaffected) -- so an
# agent's shell or a test harness running rc doctor/test/up hung forever.
_msb_exec() {
  if [[ "${1:-}" == "-w" ]]; then
    local _dir="$2" _n="$3"; shift 3
    msb exec -w "$_dir" "$_n" "$@" </dev/null
    return
  fi
  local name="$1"; shift
  msb exec "$name" "$@" </dev/null
}

# _msb_exec_root NAME [--keep-env] -- ABS_PROG ARGS... (rip-cage-byfh) -- run
# one command as guest root, PATH-proof. msb puts the agent-writable,
# host-backed /.msb/scripts first on every exec's PATH, and a file agent
# planted there ran as root when called by bare name (measured 2026-12-15,
# rip-cage-sk79 round 2). So every root exec rc runs names its first program
# by absolute path (refused otherwise), runs with cwd / (no cwd imports), and
# sets PATH to the fixed root-owned list below through /usr/bin/env, itself
# named absolutely. Default is `env -i` (empty environment); --keep-env keeps
# msb's sandbox environment, which comes from the host, not from agent, for a
# step that reads a sandbox value (cage-env's CAGE_HOST_ADDR), and overrides
# only PATH.
_RC_ROOT_PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
_msb_exec_root() {
  local _n="$1"; shift
  local -a _envargs=(-i)
  if [[ "${1:-}" == "--keep-env" ]]; then _envargs=(); shift; fi
  if [[ "${1:-}" != "--" || "${2:-}" != /* ]]; then
    echo "Error: _msb_exec_root needs '-- /absolute/program ...' (rip-cage-byfh: no bare name runs as guest root)." >&2
    return 2
  fi
  shift
  _msb_exec "$_n" -u root -w / -- /usr/bin/env ${_envargs[@]+"${_envargs[@]}"} "PATH=${_RC_ROOT_PATH}" "$@"
}


# _msb_exec_interactive NAME ARGS... -- run a command in a running sandbox
# with a pty (msb-side counterpart to `docker exec -it NAME ARGS...`).
_msb_exec_interactive() {
  local name="$1"; shift
  msb exec -t "$name" "$@"
}


# _msb_start NAME -- resume a stopped sandbox (msb-side counterpart to
# `docker start NAME`).
_msb_start() {
  local name="$1"
  msb start "$name"
}


# _msb_stop_graceful NAME -- stop a sandbox WITHOUT --force (ADR-029 D4's
# lifecycle corollary: any cage-stop path that must preserve state uses
# graceful stop only — --force hard-kills and silently discards guest
# writes that already reported success, rip-cage-9iab Q4). This is the ONLY
# stop primitive this module exposes on purpose — there is no
# `_msb_stop_forced` sibling here; a caller that genuinely needs a forced
# kill must call `msb stop --force` directly and carry its own justification
# inline, so a forced stop is never one accidental flag away on a
# state-bearing cage (bead rip-cage-rj68 acceptance criterion 2 regression
# guard).
_msb_stop_graceful() {
  local name="$1"
  msb stop "$name"
}


# _msb_denied_domains_from_trace_log NAME
#
# rip-cage-rj68 (S6, ADR-029 D2's re-homed deny-visibility): mines a real
# sandbox's trace-level system log for DNS-stage egress denials
# (`microsandbox_network::dns::forwarder: DNS query denied by network
# policy domain=<X>`, confirmed live in
# docs/2026-07-09-msb-spike-egress-observability.md Q3 -- only present at
# `--log-level trace`, which _up_start_container always passes at create
# time for exactly this reason) and turns them into a human-readable
# fix-hint, one denied domain per line, deduplicated, in first-seen order.
#
# This is the "readable fix-hint" the bead's criterion 5 asks for -- NOT
# merely "the domain string is present somewhere in a raw `msb logs`
# dump" (the raw JSONL line is a Rust-debug-formatted log record embedded
# in a `"d":"..."` field; a caller consuming it wants a domain name, not a
# log line to re-parse itself). Consumed by cli/doctor.sh's posture probe
# (the retired `rc reload` repair-loop guidance also consumed it).
#
# Only TCP/DNS-stage domain denials are covered (the sole channel the
# 2026-07-09 spike found actually logged at any verbosity — the
# TCP-connect-stage case, e.g. right-domain-wrong-port, logs nothing at
# any tested level, a documented msb-side gap this bead does not attempt
# to work around).
#
# Echoes empty and returns 0 when no denials occurred. Returns non-zero when
# `msb logs` itself fails (rip-cage-xnoq), so an unreadable log is not read as
# "no denial"; whatever was mined before the failure is still echoed. A caller
# under errexit guards the call. A search-domain retry (`<name>.<cage>`) is dropped when
# the bare `<name>` is also present (rip-cage-wdl6).
#
# rip-cage-5iti (S10 finding): `grep -o` exits 1 on zero matches -- the
# common/default case for a healthy cage with no denials. Callers'
# real dispatch context (rc's shim) runs under `set -euo pipefail`; without
# the `|| true` guard below, pipefail propagates that non-zero through the
# whole pipe, and an unguarded `x=$(_msb_denied_domains_from_trace_log
# ...)` assignment then aborts the CALLER under errexit on a healthy cage
# (proven live by tests/test-msb-runtime.sh R7 against a real sandbox with zero
# denials). The guard absorbs only the expected zero-match case; the subshell's
# own pipefail carries a failing `msb logs` out whatever mode the caller runs in.
_msb_denied_domains_from_trace_log() {
  local name="$1"
  (
  set -o pipefail
  msb logs "$name" --source system --json 2>/dev/null \
    | { grep -o 'DNS query denied by network policy domain=[^\\"]*' || true; } \
    | sed 's/^DNS query denied by network policy domain=//' \
    | awk -v sfx=".$name" '
        !seen[$0]++ { n++; list[n] = $0 }
        END {
          # rip-cage-wdl6: the guest resolver retries a denied name with its
          # search domain (msb 0.7.x: the cage name), logging
          # `example.com.<cage>`. Drop it only when the bare name is also
          # denied in this log; a lone suffixed name is kept (conservative).
          for (i = 1; i <= n; i++) {
            d = list[i]
            if (length(d) > length(sfx) && substr(d, length(d) - length(sfx) + 1) == sfx \
                && (substr(d, 1, length(d) - length(sfx)) in seen)) continue
            print d
          }
        }'
  )
}


# _msb_secret_violations_from_trace_log NAME
#
# rip-cage-jlu4 (denial-visibility disambiguation): a SEPARATE, sibling
# miner to _msb_denied_domains_from_trace_log above, for msb's DISTINCT
# secret-violation guard (`--on-secret-violation block-and-log`). That
# guard fires a WARN log line (`microsandbox_network::secrets::handler:
# secret violation: placeholder detected for disallowed host
# action=block-and-log ... host=<X> ...`) whenever a substituted
# credential's placeholder is sent toward a DISALLOWED host -- shape
# confirmed live in docs/2026-07-09-msb-spike-egress-observability.md §3
# and history/2026-07-26-secret-posture-spikes.md S3. This is NOT a plain
# egress denial: it is the secret-violation guard actively catching a
# credential-misdirection / exfil attempt.
#
# msb 0.8.4 rewords the line (`microsandbox_network::engine::secrets::handler:
# secret violation: placeholder detected where substitution or passthrough is
# not permitted action=block-and-log ...`, measured live, rip-cage-i66t), so
# the match takes any "placeholder detected ..." wording before the action. A
# host-less DEBUG `error=secret violation: request blocked ...`
# line is not mined. Since msb 0.7.9 the guest also sees the block, as a JSON
# 403 with code "secret_policy_denied", no longer a bare dropped connection.
#
# Kept as a SEPARATE, distinctly-named list -- NEVER merged into
# _msb_denied_domains_from_trace_log's output -- precisely so a consumer
# can't conflate the two. Before msb 0.7.9 the two failures looked the
# same in the guest (spike S3's nuance); a caller that naively added a mined
# secret-violation host to network.allow would CONVERT A CAUGHT EXFIL ATTEMPT INTO AN
# ALLOWED ONE. Consumer (cli/doctor.sh's posture probe) MUST present this list as a
# WARNING and MUST NEVER emit an allowlist suggestion for any host it contains.
#
# Echoes "<host><TAB><secret_env_var>" (the line's `host=` field and the secret
# it carried), one per distinct pair, in first-seen order. Same return contract as
# the DNS miner above: empty and 0 when no violations occurred (the `|| true` guard
# absorbs grep's exit-1-on-zero-matches, rip-cage-5iti R7's regression class),
# non-zero when `msb logs` itself fails (rip-cage-xnoq).
#
# The secret's name is there (rip-cage-l176) because the doctor checks
# the host against that secret's own allow list: a block
# toward the secret's own host is msb's DNS-tie lapse (microsandbox#2311), not
# a misdirection. A line with no secret_env_var= field gives an empty name.
_msb_secret_violations_from_trace_log() {
  local name="$1"
  (
  set -o pipefail
  msb logs "$name" --source system --json 2>/dev/null \
    | { grep -oE 'secret violation: placeholder detected [^\\"]*action=block-and-log[^\\"]*' || true; } \
    | awk '{
        host = ""; sec = ""
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^host=/) host = substr($i, 6)
          else if ($i ~ /^secret_env_var=/) sec = substr($i, 16)
        }
        out = host "\t" sec
        if (!seen[out]++) print out
      }'
  )
}


# _rc_state_decls DESC_JSON -- print "TOOL<TAB>DIR" for each tools[].state
# entry of a boot descriptor (rip-cage-n7kw.16.3): the guest dirs a recipe
# declares its tool keeps state in that must outlive a recreate. Only absolute
# paths without a `..` component are printed (rc-boot-merge refuses the others
# at build time; this read skips them rather than trusting the build). Returns 1
# when DESC_JSON is not a JSON object: a malformed descriptor is "cannot tell",
# never "declares nothing" (review R3).
_rc_state_decls() {
  jq -e 'type == "object"' <<<"$1" >/dev/null 2>&1 || return 1
  jq -r '(.tools // [])[] | select((.name // "") != "") | .name as $n
         | (.state // []) | if type == "array" then .[] else empty end
         | select(type == "string") | sub("/+$"; "") | select(. != "")
         | [$n, .] | @tsv' <<<"$1" 2>/dev/null \
    | awk -F'\t' '$2 ~ /^\// && $2 !~ /(^|\/)\.\.(\/|$)/'
}

# _rc_state_undeclared DESC_JSON -- 0 when the descriptor lists tools but no
# tool carries a state key: an image built before tools[].state existed
# (rip-cage-n7kw.16.3 review R1). Its boot steps may keep agent state on the
# overlay where rc cannot see it (an old recipe boot step read a variable rc no
# longer sets), so callers say they cannot check and name rc build. A tool that
# keeps no state declares "state": [] to say so.
_rc_state_undeclared() {
  jq -e '((.tools // []) | length > 0) and ([(.tools // [])[] | select(has("state"))] | length == 0)' \
    <<<"$1" >/dev/null 2>&1
}

# _rc_state_dir_persisted DIR GUESTS -- 0 when a host bind's guest path in
# GUESTS (one per line) equals DIR, is an ancestor of it, or lies under it.
# Below counts because a narrowed row (a template's per-project subdir)
# persists the part of the dir that matters; whether the tool writes there is
# the recipe's to check at boot. Named volumes are not in GUESTS. debt: msb
# volumes survive a recreate too; widen if a recipe wants one.
_rc_state_dir_persisted() {
  local _d="$1" _g
  while IFS= read -r _g; do
    [[ -n "$_g" ]] || continue
    _g="${_g%/}"
    [[ -z "$_g" ]] && return 0
    [[ "$_g" == "$_d" || "$_d" == "$_g"/* || "$_g" == "$_d"/* ]] && return 0
  done <<<"$2"
  return 1
}

# _rc_state_unpersisted DECLS GUESTS -- print each "TOOL<TAB>DIR" line of
# DECLS whose dir no guest path in GUESTS persists.
_rc_state_unpersisted() {
  local _t _d
  while IFS=$'\t' read -r _t _d; do
    [[ -n "$_d" ]] || continue
    _rc_state_dir_persisted "$_d" "$2" || printf '%s\t%s\n' "$_t" "$_d"
  done <<<"$1"
}


# _msb_remove NAME -- remove a sandbox entirely (msb-side counterpart to
# `docker rm -f NAME`).
_msb_remove() {
  local name="$1"
  msb remove --force "$name"
}


# _msb_volume_remove NAME -- delete one msb named volume (msb-side
# counterpart to `docker volume rm NAME`). rip-cage-tsf2.1: `msb remove`
# (above) has NO volume-deletion flag -- named volumes SURVIVE a sandbox
# remove+recreate by design (migration spike finding). `rc destroy`'s own
# destroy policy (mirroring the pre-migration docker behavior it replaces)
# explicitly deletes the cage's own rc-state-<name>/rc-history-<name>
# volumes via this primitive, a DISTINCT command (`msb volume remove`, not
# `msb remove`) — never assume `_msb_remove` alone cleans volumes.
_msb_volume_remove() {
  local name="$1"
  msb volume remove "$name"
}

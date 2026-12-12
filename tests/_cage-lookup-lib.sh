#!/usr/bin/env bash
# tests/_cage-lookup-lib.sh -- find a cage by name, by state, or by the host
# directory it was created from.
#
# WHY THIS EXISTS (rip-cage-ely4.7.3). `rc ls` retired with the six-verb
# thinning (ADR-031 D3). Container-tier suites used it three ways:
#
#   does cage NAME exist            .[] | select(.name==$n)
#   is cage NAME running            .[] | select(.name==$n and .status=="running")
#   which cage came from DIR        .[] | select(.source_path==$ws) | .name
#
# `msb list --format json` is the successor listing, but NOT a drop-in: it
# emits {created_at, image, name, status} and nothing else. Two consequences a
# mechanical swap would get silently wrong:
#
#   * status is Capitalized ("Running" / "Stopped"), so a filter carried over
#     from rc's lowercase vocabulary matches nothing and the assertion passes
#     vacuously -- it reads "no such cage" as "cage not running".
#   * there is NO source_path field. The host directory a cage was created
#     from lives in the `rc.source.path` LABEL, reachable only through a
#     second call, `msb inspect <name> --format json`.
#
# tests/run-host.sh and tests/run-one.sh each already hand-rolled that
# list-then-inspect walk, with a comment on each copy warning about the other.
# This library is the single home for it, so the next suite that needs the
# lookup does not become the third copy.
#
# Usage, from any test:
#   source "${SCRIPT_DIR}/_cage-lookup-lib.sh"
#   name=$(cage_name_for_source "$TEST_WS")   # "" when no cage matches
#   cage_exists "$name"                        # exit 0 / 1
#   cage_is_running "$name"                    # exit 0 / 1

# cage_exists <name>
#
# Exit 0 iff msb knows a sandbox by that exact name, whatever its state.
cage_exists() {
  local _n="${1:-}"
  [[ -n "$_n" ]] || return 1
  msb list --format json 2>/dev/null \
    | jq -e --arg n "$_n" '.[] | select(.name == $n)' >/dev/null 2>&1
}

# cage_is_running <name>
#
# Exit 0 iff msb reports that sandbox in a running state. The comparison is
# case-folded on purpose: the state vocabulary is msb's to name, and a suite
# asserting liveness should not go quietly red the day it capitalizes
# differently. Matching the WRONG case fails open here -- it would report a
# live cage as stopped -- so folding is the fail-loud direction.
cage_is_running() {
  local _n="${1:-}"
  [[ -n "$_n" ]] || return 1
  msb list --format json 2>/dev/null \
    | jq -e --arg n "$_n" \
        '.[] | select(.name == $n and (.status | ascii_downcase) == "running")' \
    >/dev/null 2>&1
}

# cage_is_rip_cage <name>
#
# Exit 0 iff the sandbox is unmistakably a rip-cage cage: its image is a
# rip-cage image (repository basename starts with `rip-cage`: rip-cage:latest,
# rip-cage-release:live, ghcr.io/x/rip-cage:1.2) AND it carries the
# `rc.source.path` label (rip-cage-n7kw.14).
#
# WHY THESE TWO, not `rc.managed` or the label alone. Every `rc up` stamps
# `rc.source.path`, but so does any tool that drives `rc up` over its own image:
# switch-desk's `desk-*` sandboxes carry every rc.* label, `rc.managed`
# included (rc itself never writes `rc.managed`, so it is no marker rc
# controls). The IMAGE tells a rip-cage cage from a foreign one; the label
# proves rc created it rather than a bare `msb create` on a rip-cage image.
# Live tests exec and `rm -rf` inside the cage they resolve, so this fails
# closed: no image, no label or an unanswering msb is "not ours".
cage_is_rip_cage() {
  local _n="${1:-}" _img _label
  [[ -n "$_n" ]] || return 1
  _img=$(msb list --format json 2>/dev/null \
    | jq -r --arg n "$_n" '.[] | select(.name == $n) | .image // empty' 2>/dev/null | head -1)
  [[ "$_img" =~ ^([^/:@]+/)*rip-cage[^/:@]*([:@].*)?$ ]] || return 1
  _label=$(msb inspect "$_n" --format json 2>/dev/null \
    | jq -r '.config.labels["rc.source.path"] // empty' 2>/dev/null || true)
  [[ -n "$_label" ]]
}

# cage_require_pinned <name>
#
# For an operator-pinned name (RC_TEST_CONTAINER and kin): exit 0 iff it is a
# rip-cage cage; otherwise say why on stderr and exit 1. A pin is not trusted:
# naming a desk-* sandbox must not make a suite exec into it.
cage_require_pinned() {
  local _n="${1:-}"
  if cage_is_rip_cage "$_n"; then return 0; fi
  echo "REFUSED: '${_n}' is not a rip-cage cage (needs a rip-cage* image and an rc.source.path label); live tests exec and delete inside their cage, so a foreign sandbox is never used." >&2
  return 1
}

# cage_name_for_source <host-dir>
#
# Print the name of the cage created from HOST-DIR, or nothing when none
# matches. First match wins, mirroring the `| head -1` every call site used.
#
# The path is RESOLVED before comparison, the same way rc resolves it when it
# writes the label: on macOS $TMPDIR lives under /var, itself a symlink to
# /private/var, so an unresolved fixture path never equals the stored label.
cage_name_for_source() {
  local _want="${1:-}"
  [[ -n "$_want" ]] || return 0
  _want=$(cd "$_want" 2>/dev/null && pwd -P) || _want="${1}"

  local _n _label
  for _n in $(msb list --format json 2>/dev/null | jq -r '.[].name' 2>/dev/null || true); do
    _label=$(msb inspect "$_n" --format json 2>/dev/null \
      | jq -r '.config.labels["rc.source.path"] // empty' 2>/dev/null || true)
    [[ -z "$_label" ]] && continue
    if [[ "$_label" == "$_want" ]]; then
      printf '%s\n' "$_n"
      return 0
    fi
  done
  return 0
}

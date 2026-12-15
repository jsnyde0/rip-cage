#!/usr/bin/env bash
# tests/test-release-yml-floor-tags.sh -- release.yml publishes two images per tag on one
# ghcr package (rip-cage-n7kw.11.3, ADR-008 D6): the default image as :<VERSION> + :latest
# and the floor stage as :<VERSION>-floor + :floor, and floor-probes each per-arch digest
# before the merge job tags it. Invalidation the bead names: a floor tag that was never probed.
#
# Host-only, static: a publish cannot run outside a real tag push, so this reads the
# workflow text. R-cases prove the checker goes red on a broken copy.
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
# shellcheck disable=SC2016  # the single-quoted ${...} are literal workflow text, matched as written
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

# _steps FILE -> one record per workflow step, NUL-separated, each the step's lines.
_steps() {
  awk '/^      - (name|uses):/ { if (buf != "") printf "%s%c", buf, 0; buf = "" } { buf = buf $0 "\n" }
       END { printf "%s%c", buf, 0 }' "$1"
}

# _problems FILE -> one line per broken property; empty when the workflow is right.
_problems() {
  local f="$1" step i=0 probed_default=-1 probed_floor=-1 export_at=-1 built_default=-1 built_floor=-1
  local default_tags="" floor_tags=""
  while IFS= read -r -d '' step; do
    i=$((i + 1))
    if grep -q 'uses: docker/build-push-action' <<<"$step"; then
      if grep -q '^ *target: floor$' <<<"$step"; then
        grep -q '^ *id: build-floor$' <<<"$step" || echo "floor build step is not id: build-floor"
        built_floor=$i
      elif grep -q '^ *target:' <<<"$step"; then
        echo "a build step targets a stage other than floor"
      else
        grep -q '^ *id: build$' <<<"$step" || echo "default build step is not id: build"
        built_default=$i
      fi
    fi
    if grep -q 'floor-probe.sh' <<<"$step"; then
      grep -q 'steps\.build\.outputs\.digest' <<<"$step" && probed_default=$i
      grep -q 'steps\.build-floor\.outputs\.digest' <<<"$step" && probed_floor=$i
    fi
    grep -q 'name: Export digests' <<<"$step" && export_at=$i
    if grep -q 'docker buildx imagetools create' <<<"$step"; then
      if grep -q 'working-directory: .*digests/floor$' <<<"$step"; then
        floor_tags=$(grep -oE 'IMAGE_NAME\}:[^"]+' <<<"$step" | sort | tr '\n' ' ')
      elif grep -q 'working-directory: .*digests/default$' <<<"$step"; then
        default_tags=$(grep -oE 'IMAGE_NAME\}:[^"]+' <<<"$step" | sort | tr '\n' ' ')
      else
        echo "an imagetools create step reads neither digests/default nor digests/floor"
      fi
    fi
  done < <(_steps "$f")

  ((built_default > 0)) || echo "no default build step"
  ((built_floor > 0)) || echo "no floor build step (target: floor)"
  ((probed_default > built_default && probed_default < export_at)) \
    || echo "default digest is not floor-probed between its build and the digest export"
  ((probed_floor > built_floor && probed_floor < export_at)) \
    || echo "floor digest is not floor-probed between its build and the digest export"
  [[ "$default_tags" == 'IMAGE_NAME}:${version} IMAGE_NAME}:latest ' ]] \
    || echo "default manifest tags are '${default_tags}', want :\${version} and :latest"
  [[ "$floor_tags" == 'IMAGE_NAME}:${version}-floor IMAGE_NAME}:floor ' ]] \
    || echo "floor manifest tags are '${floor_tags}', want :\${version}-floor and :floor"
  grep -q 'touch "${RUNNER_TEMP}/digests/floor/${digest#sha256:}"' "$f" \
    || echo "floor digest is not exported to digests/floor"
  grep -qE '^ *pattern: digest-floor-\*$' "$f" || echo "merge does not download digest-floor-* artifacts"
  grep -qE '^ *pattern: digest-default-\*$' "$f" || echo "merge does not download digest-default-* artifacts"
  return 0
}

WF="${REPO}/.github/workflows/release.yml"

# D1: the shipped workflow builds, probes and tags both images.
out=$(_problems "$WF")
[[ -z "$out" ]] && pass "D1 release.yml builds, probes and tags default + floor" \
  || fail "D1 release.yml" "$(tr '\n' ';' <<<"$out")"

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# R1: a floor tag that was never probed (the floor probe step deleted) goes red.
awk '/name: Floor probe on the pushed floor digest/ { skip = 1; next }
     skip && /^      - name:/ { skip = 0 } !skip' "$WF" > "$tmp/r1.yml"
out=$(_problems "$tmp/r1.yml")
grep -q 'floor digest is not floor-probed' <<<"$out" && pass "R1 unprobed floor digest is caught" \
  || fail "R1" "checker stayed green with the floor probe removed"

# R2: a renamed default tag goes red.
sed 's/IMAGE_NAME}:latest"/IMAGE_NAME}:default"/' "$WF" > "$tmp/r2.yml"
out=$(_problems "$tmp/r2.yml")
grep -q 'default manifest tags' <<<"$out" && pass "R2 renamed default tag is caught" \
  || fail "R2" "checker stayed green with :latest renamed"

# R3: the floor manifest fed from the default digests goes red.
sed 's#digests/floor$#digests/default#' "$WF" > "$tmp/r3.yml"
out=$(_problems "$tmp/r3.yml")
[[ -n "$out" ]] && pass "R3 floor manifest fed default digests is caught" \
  || fail "R3" "checker stayed green with the floor manifest reading digests/default"

echo "---"
((FAILURES == 0)) && { echo "ALL PASS"; exit 0; }
echo "${FAILURES} FAILED"; exit 1

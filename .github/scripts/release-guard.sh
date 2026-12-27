#!/usr/bin/env bash
# release-guard.sh -- refuse a release that would rewrite or misplace a published version
# (rip-cage-jnxo.6, ADR-008 D4).
#
# Usage: release-guard.sh <version> <commit>
#   Run from a full clone (fetch-depth: 0): it reads origin/main and the v* tags.
#   Env: IMAGE_NAME   owner/repo of the ghcr package (required)
#        GHCR_USER, GHCR_TOKEN   optional registry login; anonymous without them
#
# Refuses (exit 1, naming the case) unless:
#   1. <commit> is on origin/main;
#   2. neither <version> nor <version>-floor exists in the registry yet. Only a 404 counts as
#      "does not exist": any other answer refuses, because the guard could not tell.
# Then prints move_latest=true|false, also to $GITHUB_OUTPUT when set: true only when <version> is
# a plain X.Y.Z and no v* tag is higher, so :latest and :floor never move back.
set -euo pipefail

die() { echo "::error::release-guard: $*" >&2; exit 1; }

[[ $# -eq 2 ]] || die "usage: release-guard.sh <version> <commit>"
version="$1" commit="$2"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || die "'$version' is not a version (X.Y.Z)"
[[ -n "${IMAGE_NAME:-}" ]] || die "IMAGE_NAME is not set"

git rev-parse --verify --quiet "origin/main^{commit}" >/dev/null || die "origin/main is not in this clone; check out with fetch-depth: 0"
git merge-base --is-ancestor "$commit" origin/main || die "commit $commit is not on origin/main; release only what main carries"

# The login goes to curl through a config on stdin, so the token is never in argv.
_login() { [[ -z "${GHCR_TOKEN:-}" ]] || printf 'user = "%s:%s"\n' "${GHCR_USER:-token}" "$GHCR_TOKEN"; }
bearer=$(_login | curl -fsS --retry 3 -K - "https://ghcr.io/token?service=ghcr.io&scope=repository:${IMAGE_NAME}:pull" | jq -r '.token // empty') \
  || die "could not get a registry token for ${IMAGE_NAME}"
[[ -n "$bearer" ]] || die "the registry returned no token for ${IMAGE_NAME}"

for tag in "$version" "${version}-floor"; do
  status=$(printf 'header = "Authorization: Bearer %s"\n' "$bearer" | curl -sS --retry 3 -K - -I -o /dev/null -w '%{http_code}' \
    -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "https://ghcr.io/v2/${IMAGE_NAME}/manifests/${tag}") || die "could not ask the registry about ${IMAGE_NAME}:${tag}"
  case "$status" in
    404) ;;
    200) die "${IMAGE_NAME}:${tag} is already published; a version is never overwritten -- cut a new patch version" ;;
    *) die "the registry answered ${status} for ${IMAGE_NAME}:${tag}; cannot tell whether it is published" ;;
  esac
done

move_latest=false
if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  highest=$({ git tag -l 'v*' | sed -n -E 's/^v([0-9]+\.[0-9]+\.[0-9]+)$/\1/p'; echo "$version"; } | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
  if [[ "$highest" == "$version" ]]; then move_latest=true
  else echo "::warning::release-guard: :latest and :floor stay where they are, because tag v${highest} is higher than v${version}. If v${highest} was a mistake, move them by hand (release ceremony, step 9)"; fi
fi
echo "release-guard: ${version} at ${commit} is on main and unpublished; move_latest=${move_latest}"
[[ -z "${GITHUB_OUTPUT:-}" ]] || echo "move_latest=${move_latest}" >> "$GITHUB_OUTPUT"

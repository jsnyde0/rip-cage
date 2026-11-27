#!/usr/bin/env bash
# update-formula-sha.sh — compute sha256 of the current VERSION's source
# tarball from GitHub and patch packaging/Formula/rip-cage.rb. Idempotent;
# safe to run multiple times.
#
# Run this AFTER pushing a vX.Y.Z tag (so GitHub's archive endpoint serves the
# tarball). Retries up to ~2 min for tag-to-tarball propagation.
#
# The script does NOT pin whatever GitHub serves (rip-cage-jnxo.4): it refuses
# unless (1) the local tag v<VERSION> points at the reviewed commit and (2) the
# gunzipped GitHub tarball is byte-identical to the local
# `git archive --format=tar --prefix=rip-cage-<VERSION>/ v<VERSION>`. The pinned
# value is still the sha256 of the GITHUB .tar.gz (what brew verifies); the
# gzip layer differs between GitHub and a local gzip, the tar layer does not.
#
# Reviewed commit: $RC_RELEASE_COMMIT if set (any rev git can resolve), else
# origin/main. Neither resolvable -> refuse (fail loud, ADR-001).
# Test seams: RC_TARBALL_URL overrides the download URL (a file:// URL works);
# RC_RETRY_SLEEP overrides the 20 s retry delay.
#
# Release ceremony: see docs/decisions/ADR-008-open-source-publication.md D6/D8.
set -euo pipefail

_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi
}

# verify_tarball_matches_tag TARBALL_GZ VERSION [REPO]
# Returns 0 only when the tag's commit is the reviewed commit AND the tar
# content of TARBALL_GZ equals the local git archive of the tag. Prints a named
# mismatch to stderr otherwise.
verify_tarball_matches_tag() {
  local tgz="$1" ver="$2" repo="${3:-$REPO_ROOT}" tag_commit want want_rev
  tag_commit=$(git -C "$repo" rev-parse --verify --quiet "v${ver}^{commit}") || {
    echo "Error: local tag v${ver} not found in ${repo}; cannot verify the GitHub tarball against it." >&2
    return 1
  }
  want_rev="${RC_RELEASE_COMMIT:-origin/main}"
  want=$(git -C "$repo" rev-parse --verify --quiet "${want_rev}^{commit}") || {
    echo "Error: cannot resolve the reviewed commit '${want_rev}'; set RC_RELEASE_COMMIT=<sha> to the commit you reviewed." >&2
    return 1
  }
  if [[ "$tag_commit" != "$want" ]]; then
    echo "Error: tag v${ver} points at ${tag_commit}, not the reviewed commit ${want} (${want_rev}) -- moved tag? Refusing to pin." >&2
    return 1
  fi
  local gh_tar_sha local_tar_sha
  gh_tar_sha=$(gzip -dc "$tgz" 2>/dev/null | _sha256) || gh_tar_sha=""
  local_tar_sha=$(git -C "$repo" archive --format=tar --prefix="rip-cage-${ver}/" "v${ver}" | _sha256)
  if [[ -z "$gh_tar_sha" || "$gh_tar_sha" != "$local_tar_sha" ]]; then
    echo "Error: GitHub's v${ver} tarball content (sha256 of the gunzipped tar: ${gh_tar_sha:-unreadable}) differs from the local tag's git archive (${local_tar_sha}). Refusing to pin; the tag or GitHub's archive is not what you reviewed." >&2
    return 1
  fi
  return 0
}

# Sourced only for the function above (tests): stop here.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FORMULA="${REPO_ROOT}/packaging/Formula/rip-cage.rb"
VERSION_FILE="${REPO_ROOT}/VERSION"

if [[ ! -f "$VERSION_FILE" ]]; then
  echo "Error: VERSION file not found at $VERSION_FILE" >&2
  exit 1
fi
if [[ ! -f "$FORMULA" ]]; then
  echo "Error: Formula not found at $FORMULA" >&2
  exit 1
fi

version=$(cat "$VERSION_FILE")
tarball_url="${RC_TARBALL_URL:-https://github.com/jsnyde0/rip-cage/archive/refs/tags/v${version}.tar.gz}"

echo "Computing sha256 for ${tarball_url}..."

tmp_tgz=$(mktemp "${TMPDIR:-/tmp}/rc-formula-tarball-XXXXXX")
trap 'rm -f "$tmp_tgz"' EXIT

sha256=""
for attempt in 1 2 3 4 5 6; do
  if curl -sfL "$tarball_url" -o "$tmp_tgz" && [[ -s "$tmp_tgz" ]]; then
    sha256=$(_sha256 < "$tmp_tgz")
    [[ -n "$sha256" ]] && break
  fi
  sha256=""
  echo "  attempt ${attempt} failed (tag not yet propagated?); retrying in ${RC_RETRY_SLEEP:-20}s..."
  sleep "${RC_RETRY_SLEEP:-20}"
done

zero_sha="0000000000000000000000000000000000000000000000000000000000000000"
if [[ -z "$sha256" || "$sha256" == "$zero_sha" ]]; then
  echo "Error: failed to compute sha256 for v${version} after 6 attempts." >&2
  echo "  Has the v${version} tag been pushed to GitHub? Try:" >&2
  echo "    curl -fL ${tarball_url} | sha256sum" >&2
  exit 1
fi

# Do not trust the download: refuse to pin unless it is the reviewed tag's content.
verify_tarball_matches_tag "$tmp_tgz" "$version" || exit 1
echo "Verified: GitHub tarball content == local git archive of v${version} at the reviewed commit."

# Patch the formula: bump BOTH the url tag and the sha256 to the current VERSION.
# They must move together — patching sha256 only against a stale url ships a
# formula whose tarball fails checksum verification, breaking `brew install`
# every release (rip-cage-ndz; cost a manual two-repo url fix on v0.5.0 + v0.5.1).
sed -i.bak -E "s|(/archive/refs/tags/)v[0-9]+\.[0-9]+\.[0-9]+(\.tar\.gz)|\1v${version}\2|" "$FORMULA"
sed -i.bak -E "s|sha256 \"[a-f0-9]{64}\"|sha256 \"${sha256}\"|" "$FORMULA"
rm -f "${FORMULA}.bak"

echo "Updated ${FORMULA#"${REPO_ROOT}"/}"
echo "  version: ${version}"
echo "  sha256:  ${sha256}"

# Sync to the homebrew tap repo if it exists as a sibling directory.
TAP_FORMULA="${REPO_ROOT}/../homebrew-rip-cage/Formula/rip-cage.rb"
if [[ -f "$TAP_FORMULA" ]]; then
  cp "$FORMULA" "$TAP_FORMULA"
  echo "Synced to homebrew-rip-cage tap repo"
  echo ""
  echo "Next: review and commit both repos:"
  echo "  git diff packaging/Formula/rip-cage.rb"
  echo "  git add packaging/Formula/rip-cage.rb"
  echo "  git commit -m 'release: pin v${version} sha256'"
  echo "  git push"
  echo ""
  echo "  cd ../homebrew-rip-cage"
  echo "  git add Formula/rip-cage.rb"
  echo "  git commit -m 'rip-cage ${version}'"
  echo "  git push"
else
  echo ""
  echo "Next: review the diff and commit:"
  echo "  git diff packaging/Formula/rip-cage.rb"
  echo "  git add packaging/Formula/rip-cage.rb"
  echo "  git commit -m 'release: pin v${version} sha256'"
  echo "  git push"
  echo ""
  echo "Then sync to the tap repo (homebrew-rip-cage):"
  echo "  cp packaging/Formula/rip-cage.rb ../homebrew-rip-cage/Formula/rip-cage.rb"
  echo "  cd ../homebrew-rip-cage && git add -A && git commit -m 'rip-cage ${version}' && git push"
fi

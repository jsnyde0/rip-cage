#!/usr/bin/env bash
# test-update-formula-sha.sh — rip-cage-jnxo.4: update-formula-sha.sh must not
# pin the sha256 of whatever GitHub serves. It refuses unless the gunzipped
# tarball equals the local tag's `git archive` and the tag is at the reviewed
# commit. Local fixtures only: a throwaway git repo, file:// "GitHub", no
# network, no real release.
#
#   F1 verify function: matching tarball (gzip layer differs) -> 0
#   F2 verify function: tampered content -> non-zero, names the mismatch
#   F3 verify function: tag not at the reviewed commit -> non-zero
#   F4 whole script, matching tarball -> pins the gzip sha256 in the formula
#   F5 whole script, tampered tarball -> exit 1, formula untouched
#   F7 no tap clone -> refuses and names the clone command
#   F8 RC_TAP_DIR points the script at another tap clone
#   F6 real repo's local v<VERSION> tag (when present) verifies against its own
#      git archive (the "real tag passes" leg without touching GitHub)
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="${SCRIPT_DIR}/.."
SCRIPT_SRC="${UFS_SCRIPT:-${REPO}/packaging/scripts/update-formula-sha.sh}"  # UFS_SCRIPT: red-run against an older copy

FAILURES=0
pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2 -- $3"; FAILURES=$((FAILURES + 1)); }

W=$(mktemp -d "${TMPDIR:-/tmp}/rc-ufs-XXXXXX")
# shellcheck disable=SC2329
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

FX="$W/repo"
TAP_FORMULA="$W/homebrew-rip-cage/Formula/rip-cage.rb"  # the tap clone, a sibling of the repo
mkdir -p "$FX/packaging/scripts" "$(dirname "$TAP_FORMULA")"
cp "$SCRIPT_SRC" "$FX/packaging/scripts/update-formula-sha.sh"
echo "1.2.3" > "$FX/VERSION"
echo "hello" > "$FX/file.txt"
OLD_SHA=$(printf '0%.0s' $(seq 1 64) | tr 0 a)
cat > "$TAP_FORMULA" <<EOF
class RipCage < Formula
  url "https://github.com/jsnyde0/rip-cage/archive/refs/tags/v1.2.2.tar.gz"
  sha256 "${OLD_SHA}"
end
EOF
G=(git -C "$FX" -c user.email=t@t -c user.name=t)
"${G[@]}" init -q . && "${G[@]}" add -A && "${G[@]}" commit -q -m one && "${G[@]}" tag v1.2.3
REVIEWED=$("${G[@]}" rev-parse HEAD)

# "GitHub's" tarball: same tar content, different gzip layer (no -n, so mtime in header).
git -C "$FX" archive --format=tar --prefix=rip-cage-1.2.3/ v1.2.3 | gzip -1 > "$W/good.tgz"
# Tampered: same tree plus an extra file, repacked under the same prefix.
mkdir -p "$W/x"
tar -xzf "$W/good.tgz" -C "$W/x"
echo "evil" > "$W/x/rip-cage-1.2.3/evil.sh"
tar -czf "$W/bad.tgz" -C "$W/x" rip-cage-1.2.3

# shellcheck source=/dev/null
source "$FX/packaging/scripts/update-formula-sha.sh"
set +e

RC_RELEASE_COMMIT="$REVIEWED" verify_tarball_matches_tag "$W/good.tgz" 1.2.3 "$FX" 2>"$W/e1"; vrc=$?
if [[ $vrc -eq 0 ]]; then pass F1 "matching content (different gzip layer) verifies"; else fail F1 "matching" "$(cat "$W/e1")"; fi

RC_RELEASE_COMMIT="$REVIEWED" verify_tarball_matches_tag "$W/bad.tgz" 1.2.3 "$FX" 2>"$W/e2"; vrc=$?
if [[ $vrc -ne 0 ]] && grep -q "differs from the local tag's git archive" "$W/e2"; then
  pass F2 "tampered tarball refused with a named mismatch"
else fail F2 "tampered" "$(cat "$W/e2")"; fi

"${G[@]}" commit -q --allow-empty -m two
RC_RELEASE_COMMIT="$("${G[@]}" rev-parse HEAD)" verify_tarball_matches_tag "$W/good.tgz" 1.2.3 "$FX" 2>"$W/e3"; vrc=$?
if [[ $vrc -ne 0 ]] && grep -q "not the reviewed commit" "$W/e3"; then
  pass F3 "tag not at the reviewed commit refused"
else fail F3 "moved tag" "$(cat "$W/e3")"; fi

run_script() { # $1 tarball
  ( cd "$W" && RC_TARBALL_URL="file://$1" RC_RETRY_SLEEP=0 RC_RELEASE_COMMIT="$REVIEWED" \
      bash "$FX/packaging/scripts/update-formula-sha.sh" ) >"$W/out" 2>"$W/err"
}
GOOD_GZ_SHA=$(sha256sum < "$W/good.tgz" | awk '{print $1}')
run_script "$W/good.tgz"; rc=$?
if [[ $rc -eq 0 ]] && grep -q "sha256 \"${GOOD_GZ_SHA}\"" "$TAP_FORMULA" \
   && grep -q "v1.2.3.tar.gz" "$TAP_FORMULA"; then
  pass F4 "matching tarball pins the .tar.gz sha256 and url"
else fail F4 "whole-script good leg" "rc=$rc out=$(cat "$W/out") err=$(cat "$W/err")"; fi

cp "$TAP_FORMULA" "$W/formula.before"
sed -i.bak "s/${GOOD_GZ_SHA}/${OLD_SHA}/" "$TAP_FORMULA"; rm -f "${TAP_FORMULA}.bak"
cp "$TAP_FORMULA" "$W/formula.before"
run_script "$W/bad.tgz"; rc=$?
if [[ $rc -ne 0 ]] && cmp -s "$W/formula.before" "$TAP_FORMULA" \
   && grep -q "Refusing to pin" "$W/err"; then
  pass F5 "tampered tarball: exit $rc, formula untouched"
else fail F5 "whole-script bad leg" "rc=$rc err=$(cat "$W/err")"; fi

mv "$W/homebrew-rip-cage" "$W/elsewhere"
run_script "$W/good.tgz"; rc=$?
if [[ $rc -ne 0 ]] && grep -q "git clone https://github.com/jsnyde0/homebrew-rip-cage" "$W/err"; then
  pass F7 "no tap clone: refuses, names the clone command"
else fail F7 "no tap clone" "rc=$rc err=$(cat "$W/err")"; fi
RC_TAP_DIR="$W/elsewhere" run_script "$W/good.tgz"; rc=$?
if [[ $rc -eq 0 ]] && grep -q "sha256 \"${GOOD_GZ_SHA}\"" "$W/elsewhere/Formula/rip-cage.rb"; then
  pass F8 "RC_TAP_DIR names the tap clone"
else fail F8 "RC_TAP_DIR" "rc=$rc err=$(cat "$W/err")"; fi

real_ver=$(cat "$REPO/VERSION")
if git -C "$REPO" rev-parse --verify --quiet "v${real_ver}^{commit}" >/dev/null; then
  git -C "$REPO" archive --format=tar --prefix="rip-cage-${real_ver}/" "v${real_ver}" | gzip -1 > "$W/real.tgz"
  RC_RELEASE_COMMIT="v${real_ver}" verify_tarball_matches_tag "$W/real.tgz" "$real_ver" "$REPO" 2>"$W/e6"; vrc=$?
  if [[ $vrc -eq 0 ]]; then pass F6 "real local tag v${real_ver} verifies against its own archive"; else fail F6 "real tag" "$(cat "$W/e6")"; fi
else
  echo "SKIP F6: no local tag v${real_ver}"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed!"; else echo "$FAILURES failure(s)"; exit 1; fi

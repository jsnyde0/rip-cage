#!/usr/bin/env bash
# tests/test-release-archive.sh -- the release tarball (what Homebrew installs whole on a user's
# host) leaves out the test suite and project history, and still builds the image (rip-cage-jnxo.7).
# GitHub's source archive is `git archive` of the tag, so .gitattributes export-ignore decides.
# Host-only.
#
#   A1  no history/, .beads/ or .github/, and no tests/ file the image build does not copy
#   A2  every file cage/Dockerfile copies from the repo is in the archive
#   A3  rc runs from the unpacked archive, and rc test's suite verbs say the suite is not shipped
#   A4  the formula has one home, the tap: no copy in this repo
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

W=$(mktemp -d "${TMPDIR:-/tmp}/rc-relarchive-XXXXXX")
trap 'rm -rf "$W"' EXIT

# --worktree-attributes: judge the .gitattributes being edited, not only the committed one.
git -C "$REPO" archive --worktree-attributes --format=tar HEAD | tar -xf - -C "$W" \
  || { fail "A0 archive" "git archive failed"; exit 1; }
[[ -x "$W/rc" ]] || { fail "A0 archive" "no rc in the archive"; exit 1; }

# Sources of every COPY from the build context (not --from=<stage>), whole-line comments ignored.
sources=$(grep -E '^COPY ' "$REPO/cage/Dockerfile" | grep -v -- '--from=' \
  | awk '{ n = 0; for (i = 2; i <= NF; i++) if ($i !~ /^--/) a[++n] = $i; for (i = 1; i < n; i++) print a[i] }')
[[ "$(wc -l <<<"$sources")" -gt 10 ]] || fail "A0 COPY sources" "found only: $sources"

extra=$(cd "$W" && find history .beads .github tests -type f 2>/dev/null | sort | grep -vxF -- "$sources" || true)
[[ -z "$extra" ]] && pass "A1 no test suite, history or project-only folder shipped" \
  || fail "A1 shipped but not needed" "$(head -5 <<<"$extra" | paste -sd' ')"

missing=""
while IFS= read -r src; do [[ -e "$W/$src" ]] || missing+=" $src"; done <<<"$sources"
[[ -z "$missing" ]] && pass "A2 every file cage/Dockerfile copies is shipped" \
  || fail "A2 the image cannot be built from the archive" "missing:$missing (add a -export-ignore line)"

[[ "$("$W/rc" --version 2>/dev/null)" == *"$(git -C "$REPO" show HEAD:VERSION)"* ]] \
  && pass "A3 rc --version runs from the archive" || fail "A3 rc --version" "$("$W/rc" --version 2>&1 | head -2)"
# The archive holds HEAD's cli/; judge the working tree's.
cp "$REPO/cli/test.sh" "$W/cli/test.sh"
for verb in --host --e2e --e2e-security; do
  # A suite that did ship (A1 is red then) would really start here, cages and all.
  [[ -z "$extra" ]] || { fail "A3 rc test $verb" "not run: the archive ships suite files"; continue; }
  out=$("$W/rc" test "$verb" 2>&1 </dev/null); rc=$?
  [[ $rc -eq 1 && "$out" == *"full rip-cage checkout"* ]] && pass "A3 rc test $verb names the missing checkout" \
    || fail "A3 rc test $verb" "exit $rc: $(head -2 <<<"$out")"
done

[[ -z "$(git -C "$REPO" ls-files '*rip-cage.rb')" ]] && pass "A4 no formula copy in this repo" \
  || fail "A4 second formula home" "$(git -C "$REPO" ls-files '*rip-cage.rb')"

echo "---"
((FAILURES == 0)) && { echo "ALL PASS"; exit 0; }
echo "${FAILURES} FAILED"; exit 1

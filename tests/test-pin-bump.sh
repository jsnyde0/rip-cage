#!/usr/bin/env bash
# tests/test-pin-bump.sh -- .github/scripts/bump-pins.py against a copy of the real
# pinned files, with every upstream lookup stubbed (rip-cage-u39o). Host-only, no network.
#
# Version-agnostic on purpose: the bump PR itself runs this file, so no case names the
# tree's current versions. A first run moves the copy to known stub values.
#   B  every pin is bumped in every file that carries it; herdr gets one hash per arch
#   C  a current tree reports no bump and nothing is written
#   O  a planted older pin is reported old -> new
#   N  an npm pin is looked up under the package its install line names
#   H  a held pin is listed and left alone, and cannot fail the run
#   F  an unknown pin, a failed or empty lookup, a hostile or prerelease value, a
#      vanished pin and a failed download each exit non-zero by name, writing nothing
# SC2015: the `A && pass || fail` idiom, pass never fails. SC2016: literal Dockerfile text.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO}/.github/scripts/bump-pins.py"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-pin-bump-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# The one seam: the script's fetch() is replaced. STUB is JSON; "v" is the newest version
# everywhere, "match" picks the URLs that instead raise ("raise") or answer "body".
cat > "${WORK}/stub.py" <<'PY'
import importlib.util, json, os, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("bump_pins", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
stub = json.loads(os.environ.get("STUB", "{}"))
# Nothing is held unless a case asks, so B covers every pin. "real" keeps the shipped table.
if stub.get("held") != "real":
    mod.HELD = stub.get("held", {})
version = stub.get("v", "999999.0.1")

def fetch(url, headers=None, method="GET"):
    if stub.get("match") and stub["match"] in url:
        if "raise" in stub:
            raise OSError(stub["raise"])
        return stub.get("body", "").encode(), stub.get("headers", {})
    if url.startswith("https://go.dev/dl/"):
        # Newest is not first, and an unstable one is newer still.
        return json.dumps([{"version": "go1.0.1", "stable": True}, {"version": "go" + version, "stable": True},
                           {"version": "go999999.9rc1", "stable": False}]).encode(), {}
    if "auth.docker.io" in url:
        return b'{"token": "t"}', {}
    if "registry-1.docker.io" in url:
        return b"", {"content-type": "application/vnd.oci.image.index.v1+json",
                     "docker-content-digest": "sha256:" + stub.get("d", "a") * 64}
    if "registry.npmjs.org" in url:
        return json.dumps({"version": version}).encode(), {}
    if "api.github.com" in url:
        if stub.get("auth") and (headers or {}).get("Authorization") != stub["auth"]:
            raise OSError("no token on " + url)
        return json.dumps({"tag_name": "v" + version}).encode(), {}
    if "/releases/download/" in url:
        return ("artifact " + url).encode(), {}
    raise OSError("unstubbed URL " + url)

mod.fetch = fetch
sys.exit(mod.main(sys.argv[2:]))
PY

# _tree DIR -> a copy of the pinned files, and of the two tests a bump must keep green.
_tree() {
  mkdir -p "$1/tests"
  cp -R "${REPO}/cage" "${REPO}/examples" "$1/"
  cp "${REPO}/tests/test-default-stage-recipe-drift.sh" "${REPO}/tests/test-herdr-owner-recipe.sh" "$1/tests/"
}
# _run DIR [args] -> OUT, ERR, RC
_run() {
  local d="$1"; shift
  OUT=$(python3 "${WORK}/stub.py" "$SCRIPT" --root "$d" "$@" 2>"${WORK}/err"); RC=$?
  ERR=$(cat "${WORK}/err")
}
_files() { printf '%s\n' "$1/cage/Dockerfile" "$1"/examples/*/Dockerfile.snippet; }
# _args DIR -> "NAME=value" for every ARG version pin, one line per copy.
_args() {
  local f
  while read -r f; do grep -ohE '^ARG [A-Z0-9_]+_VERSION=[^ ]+' "$f"; done < <(_files "$1") \
    | sed 's/^ARG //' | grep -v '^RC_VERSION=""$'
}
# _images DIR -> "NAME=value" for every ARG image pin.
_images() {
  local f
  while read -r f; do grep -ohE '^ARG [A-Z0-9_]+_IMAGE=[^ ]+' "$f"; done < <(_files "$1") | sed 's/^ARG //'
}
_same() { diff -r "$1" "$2" >/dev/null; }

# --- B: everything is stale -------------------------------------------------------------
_tree "${WORK}/orig"
_tree "${WORK}/cur"
NAMES=$({ _args "${WORK}/orig" | cut -d= -f1; _images "${WORK}/orig" | cut -d= -f1; echo herdr; } | sort -u)

_run "${WORK}/cur" --dry-run
_listed=$(awk 'NR > 1 { print $1 }' <<<"$OUT" | sort)
[[ "$RC" == 0 && "$_listed" == "$NAMES" ]] && pass "B1 --dry-run lists exactly the pins a grep of the tree finds" \
  || fail "B1 pin names" "rc=$RC listed=$(tr '\n' ' ' <<<"$_listed") grep=$(tr '\n' ' ' <<<"$NAMES") $ERR"
_same "${WORK}/orig" "${WORK}/cur" && pass "B2 --dry-run writes nothing" || fail "B2 --dry-run" "the tree changed"

_run "${WORK}/cur"
[[ "$RC" == 0 ]] && pass "B3 the bump exits 0" || fail "B3 bump" "rc=$RC $ERR"
grep -qE '^- `BEADS_VERSION`: v[0-9.]+ -> v999999\.0\.1' <<<"$OUT" \
  && pass "B11 a v-prefixed pin's new value is listed with its v" || fail "B11 v in list" "$OUT"
[[ "$(grep -c 'major: check before merge' <<<"$OUT")" == "$(grep -vc '_IMAGE`' <<<"$OUT")" ]] \
  && pass "B12 a major-version jump is marked, an image is not" || fail "B12 major" "$OUT"
_missing=""
while read -r n; do grep -qE "^- \`${n}\`: .+ -> .+" <<<"$OUT" || _missing+=" $n"; done <<<"$NAMES"
[[ -z "$_missing" ]] && pass "B4 the markdown lists every pin old -> new" || fail "B4 markdown" "missing:$_missing"
_stale=$(_args "${WORK}/cur" | grep -vE '=v?999999\.0\.1$')
[[ -z "$_stale" && "$(_args "${WORK}/cur" | wc -l)" == "$(_args "${WORK}/orig" | wc -l)" ]] \
  && pass "B5 every copy of every ARG pin is rewritten" || fail "B5 stale copies" "$_stale"
_v_before=$(_args "${WORK}/orig" | sed -E 's/=(v?).*/=\1/' | sort)
_v_after=$(_args "${WORK}/cur" | sed -E 's/=(v?).*/=\1/' | sort)
[[ "$_v_before" == "$_v_after" ]] && pass "B6 each value keeps or omits its leading v as before" || fail "B6 v prefix" "$_v_after"
grep -qxF "ARG DEBIAN_IMAGE=debian:trixie@sha256:$(printf 'a%.0s' {1..64})" "${WORK}/cur/cage/Dockerfile" \
  && pass "B7 the base image digest is rewritten" || fail "B7 digest" "$(grep DEBIAN_IMAGE= "${WORK}/cur/cage/Dockerfile")"
grep -qxF "ARG GOLANG_IMAGE=golang:999999.0.1-trixie@sha256:$(printf 'a%.0s' {1..64})" "${WORK}/cur/cage/Dockerfile" \
  && pass "B13 the Go image gets the newest stable Go, its suffix kept, and that tag's digest" \
  || fail "B13 golang" "$(grep GOLANG_IMAGE= "${WORK}/cur/cage/Dockerfile")"

_url=https://github.com/ogulcancelik/herdr/releases/download/v999999.0.1/herdr-linux
_bad=""
for r in herdr herdr-owner; do
  s="${WORK}/cur/examples/${r}/Dockerfile.snippet"
  grep -qF 'releases/download/v999999.0.1/' "$s" || _bad+=" ${r}:url"
  for a in aarch64 x86_64; do
    h=$(printf 'artifact %s-%s' "$_url" "$a" | sha256sum | cut -d' ' -f1)
    grep -qF "TARGET=${a}; EXPECTED_SHA=${h};" "$s" || _bad+=" ${r}:${a}"
  done
done
[[ -z "$_bad" ]] && pass "B8 both herdr snippets get the new URL and each arch its artifact's hash" || fail "B8 herdr" "$_bad"
grep -qF 'github.com/ogulcancelik/herdr v999999.0.1' "${WORK}/cur/examples/herdr/Dockerfile.snippet" \
  && grep -qF '**herdr v999999.0.1**' "${WORK}/cur/examples/herdr/README.md" \
  && pass "B9 the herdr snippet comment and README name the new version" || fail "B9 herdr prose" "old version left"
for t in default-stage-recipe-drift herdr-owner-recipe; do
  _log=$(bash "${WORK}/cur/tests/test-${t}.sh" 2>&1) && pass "B10 test-${t}.sh is green on the bumped tree" \
    || fail "B10 test-${t}.sh" "$(grep FAIL <<<"$_log")"
done

# --- C: everything is current -----------------------------------------------------------
cp -R "${WORK}/cur" "${WORK}/again"
_run "${WORK}/again"
NOTHING='Nothing to bump: every pin is current or held.'
[[ "$RC" == 0 && "$OUT" == "$NOTHING" ]] && _same "${WORK}/cur" "${WORK}/again" \
  && pass "C1 a current tree: exit 0, no bumps, nothing written" || fail "C1 current" "rc=$RC out=$OUT $ERR"
_run "${WORK}/again" --dry-run
[[ "$RC" == 0 && -z "$(awk 'NR > 1 && $NF != "no"' <<<"$OUT")" ]] \
  && pass "C2 --dry-run marks every current pin 'no'" || fail "C2 dry-run" "rc=$RC $OUT $ERR"
STUB='{"v": "1.0.0"}' _run "${WORK}/again"
[[ "$RC" == 0 && "$OUT" == "$NOTHING" ]] && _same "${WORK}/cur" "${WORK}/again" \
  && pass "C3 an older upstream is never a downgrade" || fail "C3 downgrade" "rc=$RC out=$OUT $ERR"

# --- O: one planted older pin -----------------------------------------------------------
# _plant NAME DIR SED-EXPRESSION -> a fresh copy of the current tree with one edit.
_plant() {
  rm -rf "${WORK:?}/$1"; cp -R "${WORK}/cur" "${WORK}/$1"
  sed -i.bak "$3" "${WORK}/$1/$2" && rm "${WORK}/$1/$2.bak"
  ! _same "${WORK}/cur" "${WORK}/$1" || fail "plant $1" "the edit changed nothing"
}
_plant older examples/claude/Dockerfile.snippet 's/^ARG CLAUDE_CODE_VERSION=.*/ARG CLAUDE_CODE_VERSION=999999.0.0/'
_run "${WORK}/older" --dry-run
grep -qE '^CLAUDE_CODE_VERSION .*999999\.0\.0.*999999\.0\.1 +yes$' <<<"$OUT" \
  && pass "O1 --dry-run reports the planted pin as a bump" || fail "O1 dry-run" "$OUT $ERR"
_run "${WORK}/older"
[[ "$RC" == 0 && "$OUT" == '- `CLAUDE_CODE_VERSION`: 999999.0.0, 999999.0.1 -> 999999.0.1' ]] \
  && _same "${WORK}/cur" "${WORK}/older" \
  && pass "O2 only that pin is listed and it is rewritten" || fail "O2 bump" "rc=$RC out=$OUT $ERR"

# --- F: fail by name, write nothing -----------------------------------------------------
# _refuses LABEL NAME DIR -> the last _run must have exited non-zero naming NAME and left
# DIR as it was in DIR.was.
_refuses() {
  [[ "$RC" != 0 && "$ERR" == *"$2"* && -z "$OUT" ]] && _same "$3" "$3.was" && pass "$1" \
    || fail "$1" "rc=$RC out=$OUT err=$ERR"
}
# Every pin is stale here, so a partial write would show.
_tree "${WORK}/f"; cp -R "${WORK}/f" "${WORK}/f.was"
# _lookup LABEL NAME STUB-JSON
_lookup() { STUB="$3" _run "${WORK}/f"; _refuses "$1" "$2" "${WORK}/f"; }
_lookup "F1 a failed npm lookup names the pin" PI_VERSION '{"match": "pi-coding-agent", "raise": "boom"}'
_lookup "F2 an empty npm reply fails" CODEX_VERSION '{"match": "codex", "body": ""}'
_lookup "F3 an npm reply with no version fails" BUN_VERSION '{"match": "npmjs.org/bun/", "body": "{}"}'
_lookup "F4 an empty release tag fails" DOLT_VERSION '{"match": "dolthub/dolt", "body": "{\"tag_name\": \"\"}"}'
_lookup "F5 a registry reply with no digest fails" DEBIAN_IMAGE '{"match": "registry-1", "body": ""}'
_lookup "F6 a version carrying shell text is refused" MISE_VERSION '{"match": "jdx/mise", "body": "{\"tag_name\": \"v9999999.1.1; rm -rf /\"}"}'
_lookup "F7 a trailing newline is refused" MISE_VERSION '{"match": "jdx/mise", "body": "{\"tag_name\": \"v3000.1.1\\n\"}"}'
_lookup "F8 a prerelease is refused" BEADS_VERSION '{"match": "gastownhall/beads", "body": "{\"tag_name\": \"v999999.1.0-rc.1\"}"}'
_lookup "F24 a package npm calls deprecated is not reported as fresh" PI_VERSION '{"match": "pi-coding-agent", "body": "{\"version\": \"0.0.1\", \"deprecated\": \"moved\"}"}'
_lookup "F25 a held name that is no pin" NO_SUCH_VERSION '{"held": {"NO_SUCH_VERSION": "typo"}}'
_lookup "F26 a failed go.dev lookup" GOLANG_IMAGE '{"match": "go.dev", "raise": "boom"}'
_lookup "F27 go.dev lists no stable release" GOLANG_IMAGE '{"match": "go.dev", "body": "[]"}'
_lookup "F28 a Go version carrying other text" GOLANG_IMAGE '{"match": "go.dev", "body": "[{\"version\": \"go1.99;x\", \"stable\": true}]"}'
_lookup "F29 the new Go tag is not on the registry yet" GOLANG_IMAGE '{"match": "golang/manifests/999999.0.1-trixie", "raise": "404"}'
_lookup "F9 a failed artifact download names herdr" herdr '{"match": "releases/download", "raise": "boom"}'
_lookup "F10 an empty artifact is not hashed" herdr '{"match": "releases/download", "body": ""}'

# _broken LABEL NAME DIR SED-EXPRESSION -> the script refuses a current tree so edited.
_broken() {
  _plant broken "$3" "$4"; rm -rf "${WORK}/broken.was"; cp -R "${WORK}/broken" "${WORK}/broken.was"
  _run "${WORK}/broken"; _refuses "$1" "$2" "${WORK}/broken"
}
_broken "F11 an ARG *_VERSION pin with no known upstream" FOO_VERSION examples/bun/Dockerfile.snippet \
  $'s/^ARG BUN_VERSION=.*/&\\\nARG FOO_VERSION=1.2.3/'
_broken "F12 a known pin that left the tree" CODEX_VERSION examples/codex/Dockerfile.snippet '/^ARG CODEX_VERSION=/d'
_broken "F13 an npm pin with no install line" CODEX_VERSION examples/codex/Dockerfile.snippet \
  's/npm install -g @openai.codex@/npm ci @openai\/codex@/'
_broken "F19 two files naming different packages for one pin" PI_VERSION examples/pi/Dockerfile.snippet \
  's#npm install -g [^ ]*@${PI_VERSION}#npm install -g @other/pi@${PI_VERSION}#'
_broken "F23 one of two copies without its install line" CLAUDE_CODE_VERSION examples/claude/Dockerfile.snippet \
  's/npm install -g [^ ]*@${CLAUDE_CODE_VERSION}/npm ci/'
_broken "F20 a package name the registry URL cannot take" CODEX_VERSION examples/codex/Dockerfile.snippet \
  's#npm install -g [^ ]*@${CODEX_VERSION}#npm install -g ../../x@${CODEX_VERSION}#'
_broken "F14 a current value that is not a version" BUN_VERSION examples/bun/Dockerfile.snippet \
  's/^ARG BUN_VERSION=.*/ARG BUN_VERSION=latest/'
_broken "F15 an empty pin other than RC_VERSION" BUN_VERSION examples/bun/Dockerfile.snippet \
  's/^ARG BUN_VERSION=.*/ARG BUN_VERSION=""/'
_broken "F16 an unpinned base image" DEBIAN_IMAGE cage/Dockerfile 's/^ARG DEBIAN_IMAGE=.*/ARG DEBIAN_IMAGE=debian:trixie/'
_broken "F30 a Go image with no version in its tag" GOLANG_IMAGE cage/Dockerfile \
  's/^ARG GOLANG_IMAGE=golang:[^@]*@/ARG GOLANG_IMAGE=golang:trixie@/'
_broken "F31 an ARG *_IMAGE pin with no known upstream" FOO_IMAGE cage/Dockerfile \
  $'s/^ARG GOLANG_IMAGE=.*/&\\\nARG FOO_IMAGE=foo:1@sha256:0/'
_broken "F32 an unknown pin on a continued, lowercase ARG line" FOO_VERSION examples/bun/Dockerfile.snippet \
  's/^ARG BUN_VERSION=.*/&\narg A=1 \\\n  FOO_VERSION=1.2.3/'
_broken "F33 two different tags under one image pin" DEBIAN_IMAGE cage/Dockerfile \
  's/^ARG DEBIAN_IMAGE=debian:trixie@\(.*\)/&\nARG DEBIAN_IMAGE=debian:bookworm@\1/'
_broken "F17 a herdr checksum line the script cannot find" herdr examples/herdr-owner/Dockerfile.snippet \
  's/TARGET=x86_64; EXPECTED_SHA=/TARGET=x86_64; SHA=/; s#/v999999.0.1/#/v999999.0.0/#'
# One copy older and one newer than upstream: neither direction is safe.
_plant broken examples/claude/Dockerfile.snippet 's/^ARG CLAUDE_CODE_VERSION=.*/ARG CLAUDE_CODE_VERSION=999999.0.0/'
sed -i.bak 's/^ARG CLAUDE_CODE_VERSION=.*/ARG CLAUDE_CODE_VERSION=999999.0.2/' "${WORK}/broken/cage/Dockerfile"
rm "${WORK}/broken/cage/Dockerfile.bak"
rm -rf "${WORK}/broken.was"; cp -R "${WORK}/broken" "${WORK}/broken.was"
_run "${WORK}/broken"; _refuses "F18 copies on both sides of upstream" CLAUDE_CODE_VERSION "${WORK}/broken"
_lookup "F21 a malformed digest is refused" DEBIAN_IMAGE '{"match": "registry-1", "headers": {"content-type": "application/vnd.oci.image.index.v1+json", "docker-content-digest": "sha256:abc"}}'
_lookup "F22 a single-arch manifest digest is refused" DEBIAN_IMAGE "{\"match\": \"registry-1\", \"headers\": {\"content-type\": \"application/vnd.oci.image.manifest.v1+json\", \"docker-content-digest\": \"sha256:$(printf 'b%.0s' {1..64})\"}}"

# --- N: a renamed npm package -----------------------------------------------------------
_plant renamed examples/pi/Dockerfile.snippet 's#npm install -g [^ ]*@${PI_VERSION}#npm install -g @new-scope/pi-renamed@${PI_VERSION}#'
sed -i.bak 's#npm install -g [^ ]*@${PI_VERSION}#npm install -g @new-scope/pi-renamed@${PI_VERSION}#' "${WORK}/renamed/cage/Dockerfile"
rm "${WORK}/renamed/cage/Dockerfile.bak"
# Only the new name answers 999999.0.2; every other lookup says the tree is current.
STUB='{"match": "@new-scope/pi-renamed", "body": "{\"version\": \"999999.0.2\"}"}' _run "${WORK}/renamed"
[[ "$RC" == 0 && "$OUT" == '- `PI_VERSION`: 999999.0.1 -> 999999.0.2' ]] \
  && pass "N1 a renamed package is looked up under its new name" || fail "N1 rename" "rc=$RC out=$OUT $ERR"

# --- H: held pins -----------------------------------------------------------------------
_tree "${WORK}/held"
STUB='{"held": "real"}' _run "${WORK}/held"
# Read from the shipped table: the ceremony has a maintainer add to it on the bump PR itself.
_names=$(sed -n '/^HELD = {$/,/^}$/s/^ *"\([A-Za-z0-9_]*\)": .*/\1/p' "$SCRIPT")
_unlisted=""; _moved=""
for n in $_names; do
  grep -qE "^- \`${n}\`: .+, held: .+ \(newest " <<<"$OUT" || _unlisted+=" $n"
  [[ "$({ _args "${WORK}/held"; _images "${WORK}/held"; } | grep "^${n}=")" \
    == "$({ _args "${WORK}/orig"; _images "${WORK}/orig"; } | grep "^${n}=")" ]] || _moved+=" $n"
done
_left=$({ _args "${WORK}/held"; _images "${WORK}/held"; } | grep -vE '=v?999999\.0\.1$|@sha256:a{64}$' | cut -d= -f1 | sort -u)
_extra=$(grep -vxF -- "$_names" <<<"$_left")
[[ "$RC" == 0 && "$_names" == *BEADS_VERSION*DOLT_VERSION* && -z "$_unlisted$_moved$_extra" ]] \
  && pass "H1 every held pin, beads and Dolt among them, is listed and not rewritten; the rest are bumped" \
  || fail "H1 held" "rc=$RC unlisted=$_unlisted moved=$_moved not bumped=$_extra out=$OUT $ERR"
_plant heldonly examples/bun/Dockerfile.snippet 's/^ARG BUN_VERSION=.*/ARG BUN_VERSION=1.0.0/'
rm -rf "${WORK}/heldonly.was"; cp -R "${WORK}/heldonly" "${WORK}/heldonly.was"
STUB='{"held": {"BUN_VERSION": "why"}}' _run "${WORK}/heldonly"
[[ "$RC" == 0 && "$OUT" == "$NOTHING"$'\n''- `BUN_VERSION`: 1.0.0, held: why (newest 999999.0.1)' ]] \
  && _same "${WORK}/heldonly" "${WORK}/heldonly.was" \
  && pass "H2 a stale held pin alone changes no file, and the list still names it" || fail "H2 held only" "rc=$RC out=$OUT $ERR"
STUB='{"held": {"BUN_VERSION": "why"}, "match": "npmjs.org/bun/", "raise": "boom"}' _run "${WORK}/heldonly" --dry-run
[[ "$RC" == 0 && "$ERR" == *BUN_VERSION* ]] && grep -qE '^BUN_VERSION +1\.0\.0 +unknown +held$' <<<"$OUT" \
  && pass "H3 a held pin's failed lookup is said, and does not stop the rest" || fail "H3 held lookup" "rc=$RC out=$OUT $ERR"

# --- T: the token -----------------------------------------------------------------------
GITHUB_TOKEN=dummy STUB='{"auth": "Bearer dummy"}' _run "${WORK}/again" --dry-run
[[ "$RC" == 0 ]] && pass "T1 every GitHub lookup carries GITHUB_TOKEN" || fail "T1 token" "rc=$RC $ERR"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

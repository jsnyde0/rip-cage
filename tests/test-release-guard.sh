#!/usr/bin/env bash
# tests/test-release-guard.sh -- a release never overwrites a published version, never publishes a
# commit main does not carry, and never moves :latest or :floor back (rip-cage-jnxo.6).
# Host-only: a throwaway git repo, a fake curl standing in for ghcr.io, a fake docker.
#
#   G*  .github/scripts/release-guard.sh: allows a fresh highest version, refuses the rest
#   Y*  release.yml: the guard runs before anything builds and again before anything is tagged,
#       and the two tagging steps, run as written, tag :latest / :floor only on move_latest=true
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${SCRIPT_DIR}/.." && pwd)"
GUARD="${RELEASE_GUARD:-${REPO}/.github/scripts/release-guard.sh}"  # RELEASE_GUARD: red-run against a mutant
WF="${REPO}/.github/workflows/release.yml"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }

W=$(mktemp -d "${TMPDIR:-/tmp}/rc-relguard-XXXXXX")
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/work" "$W/d"

# Fake ghcr.io: STATUS_<tag with . and - as _> overrides the 404 a manifest request answers.
# CURL_FAIL=token|manifest makes that request fail the way curl does when it cannot connect.
cat > "$W/bin/curl" <<'FAKE'
#!/usr/bin/env bash
cat >/dev/null
url="${!#}"
case "$url" in
  https://ghcr.io/token*)
    [[ "${CURL_FAIL:-}" != token ]] || exit 7
    echo "${TOKEN_REPLY-{\"token\":\"t\"\}}" ;;
  https://ghcr.io/v2/o/r/manifests/*)
    [[ "${CURL_FAIL:-}" != manifest ]] || { printf 000; exit 7; }
    tag="${url##*/}"; var="STATUS_$(printf '%s' "$tag" | tr '.-' '__')"
    echo "$tag" >> "$ASKED"; printf '%s' "${!var:-404}" ;;
  *) echo "unexpected url: $url" >&2; exit 2 ;;
esac
FAKE
cat > "$W/bin/docker" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$DOCKER_ARGV"
FAKE
chmod +x "$W/bin/curl" "$W/bin/docker"

G=(git -C "$W/work" -c user.email=t@t -c user.name=t)
"${G[@]}" init -q . && "${G[@]}" commit -q --allow-empty -m one
"${G[@]}" tag v1.2.0 && "${G[@]}" tag v1.10.0
"${G[@]}" commit -q --allow-empty -m two
"${G[@]}" update-ref refs/remotes/origin/main HEAD
MAIN=$("${G[@]}" rev-parse HEAD)
"${G[@]}" commit -q --allow-empty -m "not on main"
OFF_MAIN=$("${G[@]}" rev-parse HEAD)

guard() { # VERSION COMMIT [ENV=VAL...] -- sets rc; output in $W/out, step output in $W/ghout
  local v="$1" c="$2"; shift 2
  : > "$W/ghout"; : > "$W/asked"; rc=0
  (cd "$W/work" && env PATH="$W/bin:$PATH" IMAGE_NAME=o/r GITHUB_OUTPUT="$W/ghout" ASKED="$W/asked" "$@" \
    bash "$GUARD" "$v" "$c") > "$W/out" 2>&1 || rc=$?
}
allows() { # NAME WANT_MOVE
  [[ $rc -eq 0 && "$(cat "$W/ghout")" == "move_latest=$2" ]] && pass "$1" || fail "$1" "rc=$rc $(cat "$W/ghout" "$W/out")"
}
refuses() { # NAME MESSAGE
  [[ $rc -ne 0 && ! -s "$W/ghout" ]] && grep -qF -- "$2" "$W/out" && pass "$1" || fail "$1" "rc=$rc $(cat "$W/out")"
}

guard 1.11.0 "$MAIN"; allows "G1 fresh highest version on main: allowed, moves latest" true
[[ "$(paste -sd' ' "$W/asked")" == "1.11.0 1.11.0-floor" ]] && pass "G1 both image tags were asked about" || fail "G1 tags asked" "$(cat "$W/asked")"
guard 1.10.0 "$MAIN"; allows "G2 its own tag already in the clone (the real case): moves latest" true
guard 1.9.0 "$MAIN"; allows "G3 lower than v1.10.0 (numeric, not text order): allowed, latest stays" false
grep -q '^::warning::.*v1\.10\.0 is higher than v1\.9\.0' "$W/out" && pass "G3 warns, naming the higher tag" || fail "G3 warning" "$(cat "$W/out")"
guard 1.11.0-rc1 "$MAIN"; allows "G4 pre-release: allowed, latest stays" false
grep -q '::warning::' "$W/out" && fail "G4 no warning for a pre-release" "$(cat "$W/out")" || pass "G4 no warning for a pre-release"
guard 1.11.0 "$OFF_MAIN"; refuses "G5 commit not on main" "not on origin/main"
guard 1.11.0 "$MAIN" STATUS_1_11_0=200; refuses "G6 version image exists" "o/r:1.11.0 is already published"
guard 1.11.0 "$MAIN" STATUS_1_11_0_floor=200; refuses "G7 floor image exists" "o/r:1.11.0-floor is already published"
for _s in 401 403 503; do
  guard 1.11.0 "$MAIN" STATUS_1_11_0=$_s; refuses "G8 answer $_s is not 'unpublished'" "answered $_s"
done
guard 1.11.0 "$MAIN" CURL_FAIL=manifest; refuses "G8 manifest request fails" "could not ask the registry"
guard 1.11.0 "$MAIN" CURL_FAIL=token; refuses "G8 token request fails" "could not get a registry token"
guard 1.11.0 "$MAIN" TOKEN_REPLY='{}'; refuses "G8 reply without a token" "returned no token"
guard 1.11 "$MAIN"; refuses "G9 malformed version" "is not a version"
"${G[@]}" update-ref -d refs/remotes/origin/main
guard 1.11.0 "$MAIN"; refuses "G10 no origin/main in the clone" "fetch-depth: 0"

# --- release.yml ---
yq -e '.jobs.prepare.steps[] | select(.run // "" | test("release-guard.sh"))' "$WF" >/dev/null 2>&1 \
  && [[ "$(yq '.jobs.build.needs' "$WF")" == prepare ]] \
  && pass "Y1 the guard gates the build" || fail "Y1" "prepare does not run the guard, or build does not need prepare"
order=$(yq '.jobs.merge.steps[] | [.id // "", .run // ""] | join(" ")' "$WF" | grep -oE 'release-guard\.sh|imagetools create' | paste -sd' ')
[[ "$order" == "release-guard.sh imagetools create imagetools create" ]] \
  && pass "Y2 the guard runs before both tagging steps" || fail "Y2 merge order" "$order"
for job in prepare merge; do
  [[ "$(yq ".jobs.${job}.steps[] | select(.uses // \"\" | test(\"actions/checkout\")) | .with.\"fetch-depth\"" "$WF")" == 0 ]] \
    && pass "Y3 ${job} checks out full history" || fail "Y3 ${job}" "checkout has no fetch-depth: 0"
done

touch "$W/d/aaa" "$W/d/bbb"
tag_step() { # default|floor MOVE_LATEST -> the -t values the step passes to docker
  yq ".jobs.merge.steps[] | select(.name == \"Create and push $1 manifest list\") | .run" "$WF" \
    | sed 's/\${{ needs\.prepare\.outputs\.version }}/1.11.0/' > "$W/step.sh"
  : > "$W/argv"
  (cd "$W/d" && env PATH="$W/bin:$PATH" DOCKER_ARGV="$W/argv" REGISTRY=r.io IMAGE_NAME=o/r MOVE_LATEST="$2" bash -e "$W/step.sh") >/dev/null 2>&1
  [[ "$(grep -c '^r.io/o/r@sha256:' "$W/argv")" -eq 2 ]] || echo "digests missing"
  grep -A1 '^-t$' "$W/argv" | grep '^r.io' | paste -sd' '
}
expect_tags() { # NAME IMAGE MOVE_LATEST WANT
  local got; got=$(tag_step "$2" "$3")
  [[ "$got" == "$4" ]] && pass "$1" || fail "$1" "wanted '$4', got '$got'"
}
expect_tags "Y4 default, move" default true "r.io/o/r:1.11.0 r.io/o/r:latest"
expect_tags "Y5 default, hold latest" default false "r.io/o/r:1.11.0"
expect_tags "Y6 floor, move" floor true "r.io/o/r:1.11.0-floor r.io/o/r:floor"
expect_tags "Y7 floor, hold :floor" floor false "r.io/o/r:1.11.0-floor"
expect_tags "Y8 no guard output holds latest" default "" "r.io/o/r:1.11.0"
for img in default floor; do
  [[ "$(yq ".jobs.merge.steps[] | select(.name == \"Create and push ${img} manifest list\") | .env.MOVE_LATEST" "$WF")" == *steps.guard.outputs.move_latest* ]] \
    && pass "Y9 ${img} reads the guard's output" || fail "Y9 ${img}" "MOVE_LATEST is not steps.guard.outputs.move_latest"
done

echo "---"
((FAILURES == 0)) && { echo "ALL PASS"; exit 0; }
echo "${FAILURES} FAILED"; exit 1

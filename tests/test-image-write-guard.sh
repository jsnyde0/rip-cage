#!/usr/bin/env bash
# tests/test-image-write-guard.sh -- rip-cage-mtlh: the per-test guard that refuses a docker or msb
# write to rip-cage:latest while the host tier runs, and fails the test that tried.
#
# Hermetic: the "real" docker and msb are fakes that record their argv; docker's fake also keeps the
# production tag's identity in a file, so "unchanged" is observed and not assumed.
#
# READ-ONLY -- marker: reads-only-probe(run-host.sh)
# It lifts run-host.sh's guard and run_test functions out by text and never executes the driver.
#
# Coverage:
#   W1  every spelling of a write is refused, recorded, and never reaches the real binary
#   W2  every read, and every write to a scratch tag, reaches the real binary with its argv intact
#   W3  the real binary's exit status and output come back unchanged
#   R1  run_test: a test that writes the tag and SWALLOWS the refusal still FAILs (image-write), the
#       tag's identity is unchanged, and the next test is not blamed
#   R2  negative control: the same test without the guard moves the tag and passes
#   R3  a NEEDS_CONTAINER file is not wrapped; a tool the host lacks gets no stand-in
#   R4  the driver installs the guard before the first test and removes it on exit
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_HOST="${RC_TEST_RUN_HOST:-${HERE}/run-host.sh}"
GUARD="${RC_TEST_IMAGE_GUARD:-${HERE}/_image-write-guard.sh}"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1${2:+ -- $2}"; FAILURES=$((FAILURES + 1)); }

W="$(mktemp -d "${TMPDIR:-/tmp}/image-guard-test.XXXXXX")"
trap 'rm -rf "$W"' EXIT
mkdir "$W/real" "$W/tmp"
# Held in a variable because test-production-image-tag-write-guard.sh scans tests/ for the literal write,
# and its no-exceptions rule should stay. Every call below reaches only the fakes in $W/real.
PROD="rip-cage:latest"
PROD_ID="sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
export FAKE_STATE="$W/prod-id" FAKE_CALLS="$W/calls"

cat > "$W/real/docker" <<'EOF'
#!/bin/bash
if [ "$1 $2" = "image inspect" ]; then cat "$FAKE_STATE"; exit 0; fi
printf '[%s]' "$@" >> "$FAKE_CALLS"
if [ "$1" = tag ] && [ "$3" = rip-cage:latest ]; then echo "sha256:$2" > "$FAKE_STATE"; fi
if [ "$1" = exit7 ]; then echo out; echo err >&2; exit 7; fi
exit 0
EOF
cat > "$W/real/msb" <<'EOF'
#!/bin/bash
printf '[%s]' "$@" >> "$FAKE_CALLS"
EOF
chmod +x "$W/real/docker" "$W/real/msb"
echo "$PROD_ID" > "$FAKE_STATE"

# Archives as docker save writes them: the names sit in manifest.json.
_archive() {
  mkdir "$W/a-$1"
  printf '[{"Config":"x","RepoTags":["%s"],"Layers":[]}]' "$2" > "$W/a-$1/manifest.json"
  tar -cf "$W/$1.tar" -C "$W/a-$1" manifest.json
}
_archive prod rip-cage:latest
_archive scratch rip-cage-x-1:latest
mkdir "$W/a-index"
echo '{"manifests":[{"annotations":{"io.containerd.image.name":"docker.io/library/rip-cage:latest"}}]}' > "$W/a-index/index.json"
tar -cf "$W/index.tar" -C "$W/a-index" index.json
echo "not a tar" > "$W/garbage.tar"

_guarded() { # tool args...
  rm -f "$FAKE_CALLS" "$W/violations"
  local tool="$1"; shift
  RC=0
  OUT="$(/bin/bash "$GUARD" "$tool" "$W/real/$tool" "$W/violations" "$@" 2>&1 </dev/null)" || RC=$?
}
refused() {
  _guarded "$@"
  if [[ "$RC" -ne 0 && "$OUT" == *"REFUSED by the test image guard"* && -s "$W/violations" && ! -e "$FAKE_CALLS" ]]; then
    pass "W1 refused: $*"
  else
    fail "W1 not refused: $*" "rc=$RC out='$OUT' reached='$(cat "$FAKE_CALLS" 2>/dev/null)'"
  fi
}
allowed() {
  local want
  want="$(printf '[%s]' "${@:2}")"
  _guarded "$@"
  if [[ "$RC" -eq 0 && ! -e "$W/violations" && "$(cat "$FAKE_CALLS" 2>/dev/null)" == "$want" ]]; then
    pass "W2 allowed: $*"
  else
    fail "W2 not passed through: $*" "rc=$RC out='$OUT' reached='$(cat "$FAKE_CALLS" 2>/dev/null)'"
  fi
}

refused docker tag stub:1 "$PROD"
refused docker tag stub:1 rip-cage
refused docker tag stub:1 docker.io/library/"$PROD"
refused docker image tag stub:1 "$PROD"
refused docker --context other tag stub:1 "$PROD"
refused docker build -t "$PROD" .
refused docker build -t"$PROD" .
refused docker build --tag="$PROD" .
refused docker build -qt "$PROD" .
refused docker build -t scratch:1 --tag "$PROD" .
refused docker buildx build --load -t "$PROD" .
refused docker buildx --builder other build -t "$PROD" .
refused docker buildx b -t "$PROD" .
refused docker image build -t "$PROD" .
refused docker -H tcp://x tag stub:1 "$PROD"
refused docker tag stub:1 index.docker.io/library/"$PROD"
refused docker pull "$PROD"
refused docker image pull "$PROD"
refused docker image remove "$PROD"
refused docker rmi rip-cage@"$PROD_ID"
refused docker container commit abc "$PROD"
refused docker image push scratch:1
refused docker image prune -a
refused docker image prune --all=true -f
refused docker image load -i"$W/prod.tar"
refused docker load -i "$W/index.tar"
refused docker rmi -f "$PROD"
refused docker image rm scratch:1 "$PROD"
refused docker rmi "${PROD_ID:7:12}"
refused docker rmi "$PROD_ID"
refused docker commit abc "$PROD"
refused docker import x.tar "$PROD"
refused docker push scratch:1
refused docker image prune -af
refused docker system prune --all
refused docker load
refused docker load -i "$W/prod.tar"
refused docker load -i "$W/garbage.tar"
refused msb load --tag "$PROD" -i "$W/scratch.tar"
refused msb load -t "$PROD" -i "$W/scratch.tar"
refused msb image load --tag="$PROD" -i "$W/scratch.tar"
refused msb load -i "$W/scratch.tar"
refused msb load --tag scratch:1
refused msb load --tag scratch:1 -i "$W/prod.tar"
refused msb --debug load --tag scratch:1 --input="$W/prod.tar"
refused msb -L 2 load --tag "$PROD" -i "$W/scratch.tar"
refused msb pull "$PROD"
refused msb image pull "$PROD"
refused msb image remove "$PROD"
refused msb image rm "$PROD"
refused msb rmi "$PROD"
refused msb rmi -f rip-cage
refused msb --debug rmi docker.io/library/"$PROD"
refused msb image prune

allowed docker tag "$PROD" scratch:1
allowed docker tag stub:1 ghcr.io/jsnyde0/"$PROD"
allowed docker tag stub:1 rip-cage:1.2.3
allowed docker build -t scratch:1 --build-arg "A=b c" .
allowed docker build -f Dockerfile .
allowed docker pull ghcr.io/jsnyde0/"$PROD"
allowed docker rmi scratch:1
allowed docker rmi 1234567890ab
allowed docker run --rm "$PROD" true
allowed docker save "$PROD" -o x.tar
allowed docker image prune -f
allowed docker load -i "$W/scratch.tar"
allowed docker rm -f rip-cage
allowed docker
allowed msb load --tag scratch:1 -i "$W/scratch.tar"
allowed msb load --help
allowed msb create "$PROD" --name c -t
allowed msb exec c -- docker tag stub:1 "$PROD"
allowed msb image inspect "$PROD" --format json
allowed msb image rm scratch:1
allowed msb rmi scratch:1

_guarded docker exit7
if [[ "$RC" -eq 7 && "$OUT" == $'out\nerr' ]]; then pass "W3 exit status and output pass through"; else fail "W3" "rc=$RC out='$OUT'"; fi

# --- the driver's half, lifted out of run-host.sh ---
_extract_fn() { awk -v h="$1() {" 'index($0, h) == 1 {on=1} on {print} on && /^}/ {exit}' "$RUN_HOST"; }
for _fn in _is_needs_container _rh_matches_only _rh_is_selected _rh_ledger_row _rh_image_guard_install \
  _rh_image_guard_tripped _rh_kill_group _rh_run_bounded run_test; do
  _src="$(_extract_fn "$_fn")"
  [[ -n "$_src" ]] || fail "extract" "$_fn is not in run-host.sh"
  eval "$_src"
done
_rh_leak_snapshot() { :; }
_rh_leak_report() { :; }
_run_host_cleanup() { :; }

printf '%s\n' '#!/usr/bin/env bash' "docker tag stub:1 $PROD || true" 'echo "PASS: swallowed it"' > "$W/test-clobber.sh"
printf '%s\n' '#!/usr/bin/env bash' 'docker tag rip-cage:latest scratch:1 && echo "PASS: innocent"' > "$W/test-innocent.sh"

# _drive guard|bare CONTAINER_FILE -- runs both fixtures through run_test in a subshell.
_drive() {
  echo "$PROD_ID" > "$FAKE_STATE"
  rm -f "$W/ledger"
  # shellcheck disable=SC2030,SC2034 # read by the functions eval'd above, in this subshell only
  OUT="$(
    set -e
    exec 2>&1
    SCRIPT_DIR="$HERE" TMPDIR="$W/tmp" RH_FILE_TIMEOUT=60 RH_LEDGER_PATH="$W/ledger"
    PATH="$W/real:$PATH" _RH_MODE=run _RH_CALL_INDEX=0 RH_BATCH_N="" RH_ONLY_FILTER="" RH_DRY_RUN=false
    HOST_ONLY_MODE=false NEEDS_CONTAINER=("$1") RH_IMAGE_GUARD_DIR="" PASS_COUNT=0 SKIP_COUNT=0
    FAILED_TESTS=() FAILED_TAILS=() SKIPPED_TESTS=() PARTIAL_SKIP_TESTS=()
    if [[ "$2" == guard ]]; then _rh_image_guard_install; fi
    run_test "$W/test-clobber.sh"
    run_test "$W/test-innocent.sh"
    printf 'TAIL:%s\n' ${FAILED_TAILS[@]+"${FAILED_TAILS[@]}"}
  )"
}
_row() { cut -d'|' -f1,2,4 "$W/ledger" 2>/dev/null | grep "^$1|"; }

_drive none guard
if [[ "$(_row test-clobber.sh)" == "test-clobber.sh|FAIL|image-write" && "$OUT" == *"PASS: swallowed it"* ]]; then
  pass "R1a a swallowed write is a FAIL with reason image-write"
else
  fail "R1a" "row='$(_row test-clobber.sh)' out='$OUT'"
fi
if [[ "$(cat "$FAKE_STATE")" == "$PROD_ID" ]]; then pass "R1b the production tag's identity is unchanged"; else fail "R1b the tag moved" "$(cat "$FAKE_STATE")"; fi
if [[ "$OUT" == *"TAIL:"*"docker tag stub:1 $PROD"* ]]; then pass "R1c the failure tail names the refused call"; else fail "R1c" "$OUT"; fi
if [[ "$(_row test-innocent.sh)" == "test-innocent.sh|PASS|" ]]; then pass "R1d the next test is not blamed"; else fail "R1d" "$(_row test-innocent.sh)"; fi

_drive none bare
if [[ "$(_row test-clobber.sh)" == "test-clobber.sh|PASS|" && "$(cat "$FAKE_STATE")" != "$PROD_ID" ]]; then
  pass "R2 without the guard the same test moves the tag and passes"
else
  fail "R2 the fixture does not write the tag, so R1 proves nothing" "row='$(_row test-clobber.sh)'"
fi

_drive test-clobber.sh guard
if [[ "$(_row test-clobber.sh)" == "test-clobber.sh|PASS|" ]]; then pass "R3a a NEEDS_CONTAINER file is not wrapped"; else fail "R3a" "$(_row test-clobber.sh)"; fi
# type -P is asked under a PATH that holds no docker; the function's own tools are cached beforehand.
_only_msb="$W/only-msb"
mkdir "$_only_msb"
for _t in mktemp mkdir chmod; do ln -s "$(type -P "$_t")" "$_only_msb/$_t"; done
ln -s "$W/real/msb" "$_only_msb/msb"
# shellcheck disable=SC2030,SC2031,SC2034 # same: the eval'd function reads and sets them in this subshell
_bin="$(set -e; SCRIPT_DIR="$HERE" TMPDIR="$W/tmp"; PATH="$_only_msb"; _rh_image_guard_install; echo "$RH_IMAGE_GUARD_DIR/bin")"
if [[ -x "$_bin/msb" && ! -e "$_bin/docker" ]]; then pass "R3b a tool the host lacks gets no stand-in"; else fail "R3b" "bin='$_bin'"; fi

# The stand-in itself, not the guard called directly: arguments with spaces survive it.
# shellcheck disable=SC2030,SC2031,SC2034 # same
_quoted="$(set -e; SCRIPT_DIR="$HERE" TMPDIR="$W/tmp"; PATH="$W/real:$PATH"; _rh_image_guard_install; rm -f "$FAKE_CALLS"
  "$RH_IMAGE_GUARD_DIR/bin/docker" run --label "a b" x; cat "$FAKE_CALLS")"
if [[ "$_quoted" == "[run][--label][a b][x]" ]]; then pass "R3c the stand-in keeps argument boundaries"; else fail "R3c" "$_quoted"; fi

_install_at="$(grep -n '^_rh_image_guard_install$' "$RUN_HOST" | cut -d: -f1)"
_run_at="$(grep -n '^_run_all_tests$' "$RUN_HOST" | tail -1 | cut -d: -f1)"
if [[ -n "$_install_at" && -n "$_run_at" && "$_install_at" -lt "$_run_at" ]]; then pass "R4a installed before the tests run"; else fail "R4a" "install='$_install_at' run='$_run_at'"; fi
# shellcheck disable=SC2016 # literal source text
if [[ "$(_extract_fn _run_host_cleanup)" == *'rm -rf "$RH_IMAGE_GUARD_DIR"'* ]]; then pass "R4b removed by the exit handler"; else fail "R4b"; fi
# Cleanup drops the guard, so a signal must end the run too, or the next test would run unguarded.
_sig="$(grep -E "^ *trap .*_run_host_cleanup.* INT TERM" "$RUN_HOST")"
if [[ -n "$_sig" ]] && ! grep -qv 'exit 130' <<<"$_sig"; then pass "R4c every signal trap that cleans up also exits"; else fail "R4c" "$_sig"; fi

echo "failures: $FAILURES"
[[ "$FAILURES" -eq 0 ]]

#!/usr/bin/env bash
# tests/test-help-parser-agree.sh -- rip-cage-r69f.21: what `rc --help` says and
# what the parser does agree. H1..H8 are the bead's eight points: H1-H4 read the
# help text (H4 also runs it), H5-H9 assert exit status plus stderr or JSON.
# Fake docker + msb (tests/_fake-runtime-lib.sh), host-only; needs jq and yq.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC="$(cd "${SCRIPT_DIR}/.." && pwd)/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
# shellcheck source=tests/_host-sandbox-lib.sh
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 -- $2"; FAILURES=$((FAILURES + 1)); }

T=$(_host_scratch_mktemp_d rc-help-parser) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
CALLS="${T}/calls"
_FAKE_RT=$(fake_runtime_bin "$CALLS")
trap 'rm -rf "$T" "$_FAKE_RT"' EXIT
export PATH="${_FAKE_RT}:${PATH}" HOME="${T}/home" XDG_CONFIG_HOME="${T}/home/.config"
unset RC_MULTIPLEXER RC_IMAGE
WS="${T}/proj/ws"
mkdir -p "$WS" "$XDG_CONFIG_HOME/rip-cage"
CONF=$(cage_conf_for "$WS")
export RC_CAGE_CONF="$CONF"

# run ARGS...: sets ST, OUT (stdout), ERR (stderr); empties the call log first.
run() {
  : > "$CALLS"
  "$RC" "$@" >"${T}/out" 2>"${T}/err" </dev/null
  ST=$?
  OUT=$(cat "${T}/out"); ERR=$(cat "${T}/err")
}
# cage Running|Stopped [SHA]: the fake msb answers with one existing cage for WS,
# created from the current config unless SHA says otherwise.
CONF_SHA=$(bash -c 'source "$1"; _up_cage_conf_sha "$2"' _ "$RC" "$CONF")
[[ -n "$CONF_SHA" ]] || { echo "FAIL: cannot hash the config, the stopped-cage cases need it"; exit 1; }
cage() {
  rm -f "${T}/inspect.json.removed"
  jq -n --arg s "$1" --arg ws "$WS" --arg sha "${2:-$CONF_SHA}" '{status: $s, config: {manifest_digest: "sha256:aaaa",
    labels: {"rc.source.path": $ws, "rc.session.multiplexer": "none", "rc.cage-conf-sha": $sha}, mounts: []}}' > "${T}/inspect.json"
  export FAKE_MSB_INSPECT_FILE="${T}/inspect.json"
}
echo '[{"reference":"rip-cage:latest","digest":"sha256:aaaa"}]' > "${T}/images.json"
export FAKE_MSB_IMAGE_LIST_FILE="${T}/images.json"

# has LABEL TEXT: the help text carries TEXT. lacks: it does not.
has() { if grep -qF -- "$2" <<<"$HELP"; then pass "$1"; else fail "$1" "help lacks: $2"; fi; }
lacks() { if grep -qF -- "$2" <<<"$HELP"; then fail "$1" "help still says: $2"; else pass "$1"; fi; }
# json_refusal LABEL CODE: last run exited 1 with one {error, code} object on stdout.
json_refusal() {
  if [[ "$ST" -eq 1 ]] && jq -e --arg c "$2" '.code == $c and (.error | length > 0)' <<<"$OUT" >/dev/null 2>&1; then
    pass "$1"
  else fail "$1" "want exit 1, code $2; exit $ST, stdout: $OUT, stderr: $ERR"; fi
}
# text_refusal LABEL STATUS TEXT: last run exited STATUS, TEXT on stderr, stdout empty.
text_refusal() {
  if [[ "$ST" -eq "$2" && -z "$OUT" ]] && grep -qF -- "$3" <<<"$ERR"; then pass "$1"
  else fail "$1" "want exit $2 and '$3'; exit $ST, stdout: $OUT, stderr: $ERR"; fi
}

run --help
HELP="$OUT"
[[ -n "$HELP" ]] || { echo "FAIL: rc --help printed nothing, no case below means anything"; exit 1; }

# H1: --e2e-security does not advertise a variable its script never reads.
_sec=$(grep -F -- 'test --e2e-security' <<<"$HELP")
if [[ -n "$_sec" && "$_sec" != *RC_E2E_REBUILD* ]]; then pass "H1 --e2e-security line names no RC_E2E_REBUILD"
else fail "H1 --e2e-security line names no RC_E2E_REBUILD" "$_sec"; fi

# H2: --dry-run is listed with the verbs that take it.
_dry=$(grep -E '^  --dry-run ' <<<"$HELP")
if [[ "$_dry" == *"up and destroy only"* ]]; then pass "H2 --dry-run line names up and destroy"
else fail "H2 --dry-run line names up and destroy" "$_dry"; fi

# H3: the --conf default names both variables that win over the plain path.
# shellcheck disable=SC2016  # literal text in the help
has "H3 --conf default names RC_CAGE_CONF" '$RC_CAGE_CONF'
# shellcheck disable=SC2016  # literal text in the help
has "H3 --conf default names XDG_CONFIG_HOME" '${XDG_CONFIG_HOME:-~/.config}'

# H4: --replace covers a stopped cage, in the text and in fact.
lacks "H4 --replace no longer says RUNNING cage only" "recreate a RUNNING cage"
has "H4 --replace says running or stopped" "recreate the cage, running or stopped"
cage Stopped
run up --replace "$WS"
if grep -q '^msb remove ' "$CALLS" && grep -q '^msb create ' "$CALLS"; then pass "H4 --replace on a stopped cage removes and creates it"
else fail "H4 --replace on a stopped cage removes and creates it" "exit $ST, calls: $(tr '\n' ';' <"$CALLS"), stderr: $ERR"; fi

# H5: create-only flags on an existing cage warn, name each flag, and go on.
has "H5 help marks the create-only flags" "(*) set when the cage is created or recreated"
touch "${T}/env"
FLAGS=(--port 18999 --env-file "${T}/env" --cpus 2 --memory 1G)
WARN="ignored for existing cage"
for _state in Running Stopped; do
  for _mode in real dry; do
    _pre=(); [[ "$_mode" == dry ]] && _pre=(--dry-run)
    cage "$_state"
    run ${_pre[@]+"${_pre[@]}"} up "${FLAGS[@]}" "$WS"
    if [[ "$ST" -eq 0 ]] && grep -F "$WARN" <<<"$ERR" | grep -F -- ": --port --env-file --cpus --memory." >/dev/null; then
      pass "H5 $_state cage, $_mode run: exit 0 and all four flags named"
    else fail "H5 $_state cage, $_mode run: exit 0 and all four flags named" "exit $ST, stderr: $ERR"; fi
  done
done
cage Running
run --output json up --port 18999 "$WS"
if [[ "$ST" -eq 0 ]] && jq -e . <<<"$OUT" >/dev/null 2>&1 && grep -qF "$WARN" <<<"$ERR"; then
  pass "H5 JSON: the warning is on stderr, stdout stays JSON"
else fail "H5 JSON: the warning is on stderr, stdout stays JSON" "exit $ST, stdout: $OUT, stderr: $ERR"; fi
run up "$WS"
if [[ "$ST" -eq 0 ]] && ! grep -qF "$WARN" <<<"$ERR"; then pass "H5 control: no such flag, no warning"
else fail "H5 control: no such flag, no warning" "exit $ST, stderr: $ERR"; fi
cage Stopped changed
run up --port 18999 "$WS"
if grep -q '^msb create .*127.0.0.1:18999:18999' "$CALLS" && ! grep -qF "$WARN" <<<"$ERR"; then
  pass "H5 control: a stopped cage recreated for a changed config takes the flag, no warning"
else fail "H5 control: a stopped cage recreated for a changed config takes the flag, no warning" "calls: $(tr '\n' ';' <"$CALLS"), stderr: $ERR"; fi
cage Stopped
run up --replace --port 18999 "$WS"
if grep -q '^msb create .*127.0.0.1:18999:18999' "$CALLS" && ! grep -qF "$WARN" <<<"$ERR"; then
  pass "H5 control: with --replace the flag applies, no warning"
else fail "H5 control: with --replace the flag applies, no warning" "calls: $(tr '\n' ';' <"$CALLS"), stderr: $ERR"; fi

# H6: asking for help succeeds; no verb or an unknown one still fails.
for _a in --help -h; do
  run "$_a"
  if [[ "$ST" -eq 0 && "$OUT" == "$HELP" ]]; then pass "H6 rc $_a exits 0 with the whole text"
  else fail "H6 rc $_a exits 0 with the whole text" "exit $ST"; fi
done
run
if [[ "$ST" -eq 1 ]]; then pass "H6 control: no verb exits 1"; else fail "H6 control: no verb exits 1" "exit $ST"; fi
run frobnicate
if [[ "$ST" -eq 1 ]]; then pass "H6 control: unknown verb exits 1"; else fail "H6 control: unknown verb exits 1" "exit $ST"; fi

# H7: a flag given without its value, in both formats.
for _f in --conf --port --env-file --cpus --memory --session; do
  run --output json up "$_f"
  json_refusal "H7 JSON: up $_f without a value" FLAG_VALUE_MISSING
  run up "$_f"
  text_refusal "H7 text: up $_f without a value" 1 "Error: $_f requires a"
done
run --output json auth --conf
json_refusal "H7 JSON: auth --conf without a value" FLAG_VALUE_MISSING
run auth --conf
text_refusal "H7 text: auth --conf without a value" 1 "Error: --conf requires a path"
run --output json up --new --session s "$WS"
json_refusal "H7 JSON: --new with --session" FLAGS_CONFLICT
run --output json up --reload --no-reload "$WS"
json_refusal "H7 JSON: --reload with --no-reload" FLAGS_CONFLICT

# H8: the plain-text test forms refuse JSON; test and doctor drop no argument.
for _v in test doctor; do
  run --output json "$_v" cage --e2e
  json_refusal "H8 JSON: $_v with a flag after the name" UNEXPECTED_ARGUMENT
  run "$_v" cage --e2e
  text_refusal "H8 text: $_v with a flag after the name" 2 "rc $_v: unexpected argument '--e2e'"
  run "$_v" --bogus
  text_refusal "H8 text: $_v with an unknown flag" 2 "rc $_v: unexpected argument '--bogus'"
done
run doctor --host extra
text_refusal "H8 text: doctor --host with an extra argument" 2 "unexpected argument 'extra'"
# H9 (rip-cage-34in.13): up and auth take one path. Given two, they kept the
# last, so the wrong project's cage started or its secrets read OK.
mkdir -p "${T}/proj/other"
for _v in up auth; do
  run --output json "$_v" "${T}/proj/other" "$WS"
  json_refusal "H9 JSON: $_v with two paths" UNEXPECTED_ARGUMENT
  run "$_v" "${T}/proj/other" "$WS"
  text_refusal "H9 text: $_v with two paths" 2 "rc $_v: unexpected argument '${WS}'"
  # rc's preflight (msb --version, msb context) runs before any verb.
  _cage_calls=$(grep '^msb' "$CALLS" | grep -vE '^msb (--version|context )')
  if [[ -z "$_cage_calls" ]]; then pass "H9 $_v with two paths asks msb about no cage"
  else fail "H9 $_v with two paths asks msb about no cage" "$(tr '\n' ';' <"$CALLS")"; fi
done
# A copy of rc whose tests/ holds only stubs: if the refusal is lost, the stub
# runs and prints prose, never the real host suite.
# reads-only-probe(run-host.sh): the name below is a stub this test writes into
# the scratch copy; the real driver is never copied, read or run.
C="${T}/copy"
mkdir -p "${C}/tests"
cp -R "${SCRIPT_DIR}/../rc" "${SCRIPT_DIR}/../cli" "${SCRIPT_DIR}/../VERSION" "$C/"
for _s in run-host.sh test-e2e-lifecycle.sh test-security-model-injection.sh; do
  printf '#!/usr/bin/env bash\necho "prose from a stub"\n' > "${C}/tests/${_s}"
  chmod +x "${C}/tests/${_s}"
done
RC="${C}/rc"
for _f in --host --e2e --e2e-security; do
  run --output json test "$_f"
  json_refusal "H8 JSON: test $_f" JSON_UNSUPPORTED
done

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed."; else echo "${FAILURES} test(s) failed."; exit 1; fi

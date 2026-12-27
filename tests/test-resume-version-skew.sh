#!/usr/bin/env bash
# test-resume-version-skew.sh — rip-cage-h2hl: `rc up` on an EXISTING cage warns
# (warn-only) when the cage's image version label differs from RC_VERSION —
# the "rc script updated (brew upgrade), image never rebuilt" class that the
# digest comparator (jnvb) cannot see because the digests match.
#
#   S1 running / stopped cage, label != RC_VERSION -> warning naming both
#      versions + `rc build`, exit 0
#   S3 label == RC_VERSION                -> NO skew line (negative control)
#   S4 RC_VERSION=unknown                 -> loud distinct line, not silent
#   S5 never pulls/builds/loads on resume (msb/docker verbs logged)
#   S6 label absent                       -> silent (cannot compare)
#
# Isolation: msb and docker are both shadowed by PATH shims; the host's real
# image stores are never reached. Runs `rc up --dry-run`, which walks the same
# existing-container branch the real resume does.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0
pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2 -- $3"; FAILURES=$((FAILURES + 1)); }

STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-skew-stub-XXXXXX")
TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/rc-skew-home-XXXXXX")
UNK_TREE=""
# shellcheck disable=SC2329
cleanup() { rm -rf "$STUB_DIR" "$TEST_HOME"; [[ -n "$UNK_TREE" ]] && rm -rf "$UNK_TREE"; return 0; }
trap cleanup EXIT

REAL_VERSION=$(cat "${SCRIPT_DIR}/../VERSION")
IMG="sha256:$(printf 'a%.0s' $(seq 1 64))"

cat > "${STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }  # rip-cage-iq8m: rc up's backend check
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
printf 'msb %s %s\n' "${1:-}" "${2:-}" >> "${SKEW_LOG}"
case "${1:-}" in
  --version) echo "microsandbox 0.8.5 (fake)"; exit 0 ;;
  inspect)
    _status=Stopped; [[ "${SKEW_STATE}" == running ]] && _status=Running
    jq -nc --arg s "$_status" --arg d "$SKEW_IMG" --arg ws "$SKEW_WS" --arg sha "$SKEW_CONF_SHA" \
      '{status:$s, config:{manifest_digest:$d, labels:{"rc.source.path":$ws,"rc.cage-conf-sha":$sha}, image:{Oci:{reference:"rip-cage:latest"}}}}'
    exit 0 ;;
  image)
    if [[ "${2:-}" == list ]]; then
      jq -nc --arg d "$SKEW_IMG" '[{reference:"rip-cage:latest",digest:$d}]'; exit 0
    fi
    if [[ "${2:-}" == inspect ]]; then
      if [[ -n "${SKEW_LABEL:-}" ]]; then
        jq -nc --arg v "$SKEW_LABEL" '{config:{labels:{"org.opencontainers.image.version":$v}},layers:[]}'
      else
        echo '{"config":{"labels":{}},"layers":[]}'
      fi
      exit 0
    fi
    exit 0 ;;
esac
exit 0
STUB
cat > "${STUB_DIR}/docker" <<STUB
#!/usr/bin/env bash
printf 'docker %s %s\n' "\${1:-}" "\${2:-}" >> "\${SKEW_LOG}"
case "\${1:-}" in
  info) exit 0 ;;
  image) case "\${2:-}" in inspect) echo "${REAL_VERSION}"; exit 0 ;; esac ;;
esac
exit 0
STUB
chmod +x "${STUB_DIR}/msb" "${STUB_DIR}/docker"

mkdir -p "${TEST_HOME}/.config/rip-cage"
TEST_WS="${TEST_HOME}/workspace"; mkdir -p "$TEST_WS"

RC_OUT="" RC_ERR="" RC_EXIT=0 RC_LOG=""
run_up() { # $1 state  $2 image label  [$3 = "unknown" to run a VERSION-less rc tree]
  RC_LOG=$(mktemp "${TEST_HOME}/rc-skew-log-XXXXXX")
  local _conf _sha _errfile _rc="$RC"
  _errfile=$(mktemp)
  _conf=$(HOME="$TEST_HOME" cage_conf_for "$TEST_WS")
  _sha=$(bash -c 'source "$1" >/dev/null 2>&1; _up_sha256 "$2"' _ "$RC" "$_conf")
  if [[ "${3:-}" == unknown ]]; then
    # rc derives RC_VERSION from the VERSION file; a copy with none models "unknown".
    if [[ -z "$UNK_TREE" ]]; then
      UNK_TREE=$(mktemp -d "${TMPDIR:-/tmp}/rc-skew-tree-XXXXXX")
      rsync -a --exclude='.beads' "${SCRIPT_DIR}/../" "$UNK_TREE/tree/" 2>/dev/null
      rm -f "$UNK_TREE/tree/VERSION"
    fi
    _rc="$UNK_TREE/tree/rc"
  fi
  PATH="${STUB_DIR}:${PATH}" HOME="$TEST_HOME" XDG_CONFIG_HOME="${TEST_HOME}/.config" \
    RC_CAGE_CONF="$_conf" SKEW_LOG="$RC_LOG" SKEW_STATE="$1" SKEW_LABEL="$2" SKEW_IMG="$IMG" \
    SKEW_WS="$TEST_WS" SKEW_CONF_SHA="$_sha" \
    "$_rc" up --dry-run "$TEST_WS" >"${_errfile}.out" 2>"$_errfile" </dev/null
  RC_EXIT=$?
  RC_OUT=$(cat "${_errfile}.out"); RC_ERR=$(cat "$_errfile"); rm -f "$_errfile" "${_errfile}.out"
}

NEWER="9.9.9"
for st in running exited; do
  run_up "$st" "$NEWER"
  if [[ "$RC_EXIT" -eq 0 ]] && grep -qF "$NEWER" <<<"$RC_ERR" && grep -qF "$REAL_VERSION" <<<"$RC_ERR" \
     && grep -q "rc build" <<<"$RC_ERR" && grep -qi "version skew" <<<"$RC_ERR"; then
    pass "S1/$st" "mismatched label warns naming both versions + rc build, exit 0"
  else
    fail "S1/$st" "mismatch warning" "exit=$RC_EXIT stderr=$RC_ERR"
  fi
  if grep -qE '^(msb (build|pull|load)|docker (build|pull|load))' "$RC_LOG"; then
    fail "S5/$st" "no pull/build/load on resume" "$(cat "$RC_LOG")"
  else
    pass "S5/$st" "no pull/build/load verb on the resume path"
  fi
done

run_up running "$REAL_VERSION"
if [[ "$RC_EXIT" -eq 0 ]] && ! grep -qi "version skew" <<<"$RC_ERR"; then
  pass S3 "matching version label is silent (negative control)"
else
  fail S3 "negative control" "exit=$RC_EXIT stderr=$RC_ERR"
fi

run_up running ""
if [[ "$RC_EXIT" -eq 0 ]] && grep -q "^Would attach container " <<<"$RC_OUT" && ! grep -qi "version skew" <<<"$RC_ERR"; then pass S6 "absent label is silent"; else fail S6 "absent label" "exit=$RC_EXIT stdout=$RC_OUT stderr=$RC_ERR"; fi

run_up running "$NEWER" unknown
if grep -qi "version skew" <<<"$RC_ERR" && grep -qi "unknown" <<<"$RC_ERR" && grep -qF "$NEWER" <<<"$RC_ERR"; then
  pass S4 "RC_VERSION=unknown is loud (names the image version, says the check cannot run)"
else
  fail S4 "unknown RC_VERSION" "exit=$RC_EXIT stderr=$RC_ERR"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed!"; else echo "$FAILURES failure(s)"; exit 1; fi

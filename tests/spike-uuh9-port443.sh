#!/usr/bin/env bash
# tests/spike-uuh9-port443.sh -- empirical proof for bead rip-cage-uuh9
# (ADR-029 D4 floor call): does scoping the default egress allowlist's
# net-rules to tcp:443 break any legitimate default traffic?
#
# PERMANENT REGRESSION GUARD (ADR-029 D6): its --q2-only entry point is run
# by .github/workflows/linux-kvm-port-tight-proof.yml on every PR/push that
# touches the Dockerfile, the shipped config template, cli/up.sh or this
# script -- it is ADR-029 D4's cited evidence for the FIRM
# port-tight egress default. Do not edit its --q2-only CLI surface without
# also updating that workflow. --no-model-turn (Q1's network probes plus Q2, no
# login) runs weekly in .github/workflows/live-suites-weekly.yml
# (rip-cage-zwi7). NOT wired into tests/run-host.sh: the full run needs a live
# credential and burns real tokens, so it is a hand-run step of
# docs/reference/release-ceremony.md (2b).
#
# Every cage boots from a native msb config file (`msb --conf`), the path
# `rc up` launches by. Edits no shipped config: Q1 reads the template's own
# network.allow into a scratch file.
#
# Per the msb-verification discipline (bd memory
# msb-netstack-fake-accepts-tcp-connect-not-egress; msb <0.6.10 ONLY for the
# mechanic it is named for -- on 0.6.18 a denied destination fails
# immediately instead, rip-cage-6v34.9): connect()-success on a disallowed
# port/host still proves NOTHING, because :443 is grabbed by the TLS
# interceptor then dropped and :53 is answered by msb's own DNS forwarder.
# Every ALLOW verdict below rests on real bidirectional
# application data (real generative claude output, or a real HTTP body with
# size>0). Every BLOCK verdict rests on ZERO bytes WITH a same-context
# positive control proving the network/host is otherwise live.
#
# Q1 (acceptance 1+3): a cage on the shipped template's network.allow, every
#     line of it scoped to <host>:tcp:443, completes a real `claude -p` turn
#     with ZERO denials against any of those hosts (read live from
#     share/rip-cage/cage.yaml.template -- not a hand-typed list, since the
#     actual defaults may differ from any assumed set). Also probes
#     github.com and api.github.com on :443 for real bidirectional data; a
#     template that no longer lists one fails by name, not as a dead network.
#     --no-model-turn replaces the turn with one request to every default host.
# Q2 (acceptance 2): a non-443 port to an ALLOWED host is BLOCKED, proven
#     via a same-host baseline (:80 real data under an all-ports rule) +
#     positive control (:443 real data under the port-scoped rule) +
#     block probe (:80 zero bytes under the port-scoped rule).
#
# NEEDS_MSB; Q1 also needs yq, and its model turn a real host Claude Code token (the shipped CCTOK secret file). Self-skips (exit 0, SKIP: ...) when any
# prerequisite is missing -- never fakes a PASS.

set -uo pipefail

# --q2-only: run ONLY the credential-free Q2 port-scope proof (Q2-baseline,
# Q2-scoped, Gap B). Skips Q1 entirely -- no Claude credential is read,
# no `claude -p` turn runs, no tokens are burned. Intended for routine CI
# (e.g. a KVM-capable Linux runner) where a live authed credential isn't
# available/desired. Q1 (real generative-turn parity) stays a manual/gated
# run on a box with a real credential.
# rip-cage-ej6s: an UNRECOGNISED flag must never fall through into a real
# run. This script boots real cages and (without --q2-only) spends a real
# generative claude -p turn, so "silently ignore what I don't understand" is
# the most expensive possible default -- it has fired twice, both times on
# someone probing `--help` to find out what the script does before running
# it. --help/-h exits 0 having done nothing; anything else unrecognised
# exits 2. --q2-only's behaviour is deliberately untouched: it is CI's entry
# point (.github/workflows/linux-kvm-port-tight-proof.yml).
_usage() {
  cat <<'USAGE'
Usage: bash tests/spike-uuh9-port443.sh [--q2-only | --no-model-turn]

ADR-029 D6 permanent regression guard: does scoping the default egress
allowlist's net-rules to tcp:443 break any legitimate default traffic?

  --q2-only   Run ONLY the credential-free Q2 port-scope proof. This is the
              entry point CI uses; it skips Q1 and spends no model tokens.
  --no-model-turn
              Run everything but the `claude -p` turn: no login is read and no
              tokens are spent. The weekly CI run uses it.
  --help,-h   Print this and exit 0 without running anything.

With NO flags this runs the FULL suite: it boots real cages AND spends a
real generative `claude -p` turn against a live credential. That is a
deliberate, manual, gated operation -- not a way to find out what the
script does.
USAGE
}

Q2_ONLY=0
MODEL_TURN=1
for _arg in "$@"; do
  case "$_arg" in
    --q2-only) Q2_ONLY=1; MODEL_TURN=0 ;;
    --no-model-turn) MODEL_TURN=0 ;;
    --help|-h) _usage; exit 0 ;;
    *) echo "ERROR: unrecognised argument '$_arg' -- refusing to run." >&2
       echo "" >&2
       _usage >&2
       exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
IMAGE="${RC_IMAGE:-rip-cage:latest}"
RUN_ID="$$"
FAILURES=0
TOTAL=0

# shellcheck source=tests/_scratch-cage-lib.sh
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
# rc.source.path label value for the three cages this script creates directly
# via `msb run`/`msb create` (bypassing `rc up`) -- required by
# verify_rc_container so `rc destroy` (below) recognizes them as
# rc-managed. Not a real workspace, just a non-empty attribution value
# (mirrors tests/test-doctor-runnability.sh's D2/D3 fixtures).
SPIKE_SOURCE_LABEL="${REPO_ROOT}"

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP: jq not available -- skipping $(basename "$0")"
  exit 0
fi
if ! command -v msb >/dev/null 2>&1; then
  echo "SKIP: msb not available -- skipping $(basename "$0")"
  exit 0
fi
if ! msb image list --format json >/dev/null 2>&1; then
  echo "SKIP: msb not responsive -- skipping $(basename "$0")"
  exit 0
fi
if ! grep -qF "\"reference\": \"${IMAGE}\"" <<<"$(msb image list --format json 2>/dev/null)"; then
  echo "SKIP: ${IMAGE} not loaded into msb -- skipping $(basename "$0") (run: rc build, then msb load)"
  exit 0
fi
CRED_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/rip-cage/secrets/CCTOK"
if [[ "$MODEL_TURN" -eq 1 ]] && [[ ! -s "$CRED_FILE" ]]; then
  echo "SKIP: no Claude token at ${CRED_FILE} (run: claude setup-token) -- skipping $(basename "$0")"
  exit 0
fi
if [[ "$Q2_ONLY" -ne 1 ]] && ! command -v yq >/dev/null 2>&1; then
  echo "SKIP: yq not available, Q1 reads the shipped template with it -- skipping $(basename "$0")"
  exit 0
fi

if [[ "$Q2_ONLY" -eq 1 ]]; then
  echo ""
  echo "=== --q2-only: skipping Q1 (real claude -p turn, needs a live credential) ==="
fi

if [[ "$MODEL_TURN" -eq 1 ]]; then
REAL_CLAUDE_MTIME_BEFORE=$(stat -c "%Y" "$CRED_FILE" 2>/dev/null || stat -f "%m" "$CRED_FILE")
fi

echo ""
echo "=== Sweep: detecting (never destroying) any leftover rc-t-uuh9-* cages from a prior run ==="
# rip-cage-ej6s (mirrors _warn_leftover_scratch_cages in tests/_scratch-cage-lib.sh,
# the rip-cage-neu7.9 fix for the exact same incident shape): this used to
# enumerate every msb sandbox and destroy any name-prefix match -- an
# enumerate-and-destroy sweep over cages this run did NOT itself create,
# the fragile shape tests/test-cleanup-failsafe.sh now guards against.
# READ-ONLY from here down: names the leftover + a suggested `rc destroy
# --force` command, and stops. This run's own three cages are torn down by
# explicit registered name via tests/_scratch-cage-lib.sh below -- never by
# enumeration.
while IFS= read -r _leftover; do
  [[ -z "$_leftover" ]] && continue
  echo "WARNING: leftover scratch cage detected: ${_leftover}" >&2
  echo "  This run did not create it and will NOT destroy it." >&2
  echo "  If it is stale debris from an aborted prior run, clean it up yourself: rc destroy ${_leftover}" >&2
done < <(msb list --format json 2>/dev/null | jq -r '.[].name' 2>/dev/null | grep '^rc-t-uuh9-' || true)

CAGE_Q1="rc-t-uuh9-q1-${RUN_ID}"
CAGE_Q2_BASELINE="rc-t-uuh9-q2base-${RUN_ID}"
CAGE_Q2_SCOPED="rc-t-uuh9-q2scoped-${RUN_ID}"
SCRATCH=$(mktemp -d) || { echo "FAIL: mktemp failed"; exit 1; }

cleanup() {
  local _rc=$?
  [[ -n "${SCRATCH:-}" && -d "$SCRATCH" ]] && rm -rf "$SCRATCH"
  # Diagnostics survive a failed run: the workflow uploads /tmp/spike-uuh9-*
  # as an artifact after this trap has fired.
  if [[ "$_rc" -eq 0 ]]; then
    rm -f /tmp/spike-uuh9-*.err /tmp/spike-uuh9-*.out /tmp/spike-uuh9-q1-trace.log
  fi
}
trap cleanup EXIT

# Each cage is registered right before its own create, and deregistered after
# its own mid-run destroy succeeds, so the EXIT/INT/TERM trap tears down by
# registered name via `rc destroy` (tests/_scratch-cage-lib.sh) exactly the
# cages still standing -- never bare `msb remove`, which leaves
# rc-state-<name>/rc-history-<name> volumes orphaned. Composes with the
# `cleanup` trap installed just above (lib captures + chains the prior EXIT
# body on first registration). rip-cage-neol: the names carry the rc-t-
# prefix so the lib persists them for SIGKILL recovery, and nothing is
# registered that --q2-only never creates (the lib warns on every failed
# destroy, so a never-created or already-destroyed name read as a leak).

# net_conf FILE ALLOW... -- a native msb config that denies every host but the
# ALLOW lines, with TLS interception on. The shipped template gets interception
# from its bound CCTOK secret; these cages bind none, and without it msb's
# strict hostname policy kills every :443 call at the handshake (rip-cage-nmkt).
net_conf() {
  local _conf_out="$1" _a
  shift
  printf 'network:\n  policy: none\n  tls:\n    enabled: true\n  allow:\n' > "$_conf_out"
  for _a in "$@"; do printf '    - "%s"\n' "$_a" >> "$_conf_out"; done
}

if [[ "$Q2_ONLY" -ne 1 ]]; then
# ===========================================================================
# Setup: the shipped template's own network.allow, unchanged.
# ===========================================================================
echo ""
echo "=== Setup: network.allow of share/rip-cage/cage.yaml.template ==="
ALLOW_LINES=()
DEFAULT_HOSTS=()
NOT_443=""
while IFS= read -r _line; do
  [[ -z "$_line" ]] && continue
  ALLOW_LINES+=("$_line")
  DEFAULT_HOSTS+=("${_line%%:*}")
  [[ "$_line" == *:tcp:443 ]] || NOT_443="${NOT_443} ${_line}"
done < <(yq -r '.network.allow[]' "${REPO_ROOT}/share/rip-cage/cage.yaml.template" 2>/dev/null)
echo "Live default hosts (from the shipped template, this run): ${DEFAULT_HOSTS[*]:-<none>}"
if [[ " ${DEFAULT_HOSTS[*]:-} " == *" api.anthropic.com "* ]]; then
  pass "Setup: the shipped template lists api.anthropic.com among its ${#DEFAULT_HOSTS[@]} default hosts"
else
  fail "Setup: could not read api.anthropic.com from the shipped template's network.allow" "lines=${ALLOW_LINES[*]:-<none>}"
fi
if [[ "${#ALLOW_LINES[@]}" -gt 0 && -z "$NOT_443" ]]; then
  pass "Setup: every default network.allow line is scoped to :tcp:443"
else
  fail "Setup: a default network.allow line is not scoped to :tcp:443" "not scoped:${NOT_443:- <no lines read>}"
fi
net_conf "${SCRATCH}/q1.yaml" "${ALLOW_LINES[@]+"${ALLOW_LINES[@]}"}"

# The Claude login rides the shipped path: the guest holds a placeholder and msb
# puts the real token on requests to api.anthropic.com ("\x24" is YAML for "$").
Q1_TOKEN=""
if [[ "$MODEL_TURN" -eq 1 ]]; then
Q1_TOKEN="$(<"$CRED_FILE")"
cat >> "${SCRATCH}/q1.yaml" <<'YAML'
secrets:
  CCTOK:
    allow: ["api.anthropic.com"]
    substitution:
      headers: true
      header_fields: ["authorization"]
env:
  CLAUDE_CODE_OAUTH_TOKEN: "\x24MSB_CCTOK"
YAML
fi

# ===========================================================================
# Q1 setup: boot the port-scoped defaults cage.
# ===========================================================================
echo ""
echo "=== Q1 setup: booting defaults-only cage with PORT-SCOPED (:tcp:443) net-rules ==="
scratch_cage_register "$CAGE_Q1"
if CCTOK="$Q1_TOKEN" msb run -d --name "$CAGE_Q1" --replace --timeout 90s --log-level trace --conf "${SCRATCH}/q1.yaml" \
  --label "rc.source.path=${SPIKE_SOURCE_LABEL}" \
  -w /home/agent "$IMAGE" -- sleep 300 >/tmp/spike-uuh9-q1-boot.err 2>&1; then
  pass "Q1 setup: port-scoped defaults cage boots"
else
  fail "Q1 setup: cage failed to boot" "$(cat /tmp/spike-uuh9-q1-boot.err)"
fi

# ===========================================================================
# Q1-turn: real claude -p turn on the port-scoped defaults cage. With
# --no-model-turn: one request to every default host instead, so the denial
# scan below reads a log those hosts were exercised in.
# ===========================================================================
echo ""
if [[ "$MODEL_TURN" -ne 1 ]]; then
echo "=== Q1-touch: one HTTPS request to each default host, plus an unlisted control ==="
for _h in "${DEFAULT_HOSTS[@]}"; do
  _touch=$(msb exec "$CAGE_Q1" -- curl -sS -o /dev/null -w '%{http_code}' --max-time 8 "https://${_h}/" 2>/tmp/spike-uuh9-q1-touch.err)
  if [[ "$_touch" =~ ^[1-5][0-9][0-9]$ ]]; then
    pass "Q1-touch: ${_h} answered over :443 (HTTP ${_touch})"
  else
    fail "Q1-touch: ${_h} gave no HTTP answer over :443" "code=${_touch} err=$(cat /tmp/spike-uuh9-q1-touch.err)"
  fi
done
# The control: an unlisted host must leave a denial line, or "no denials" means nothing.
msb exec "$CAGE_Q1" -- curl -sS -o /dev/null --max-time 8 https://example.com/ >/dev/null 2>&1
if grep -qF "denied by network policy domain=example.com" <<<"$(msb logs "$CAGE_Q1" --source system --trace 2>/dev/null)"; then
  pass "Q1-touch control: an unlisted host (example.com) leaves a denial line in the same log"
else
  fail "Q1-touch control: example.com left no denial line, so the scan below cannot see a denial" ""
fi
else
echo "=== Q1-turn: real claude -p turn on the port-scoped (:443) defaults cage ==="
SENTINEL="UUH9-PORT443-SPIKE-OK-${RUN_ID}"
Q1_OUT=$(msb exec "$CAGE_Q1" -- sh -c "claude -p 'reply with exactly: ${SENTINEL}'" 2>/tmp/spike-uuh9-q1-turn.err)
Q1_RC=$?
if [[ "$Q1_RC" -eq 0 && "$Q1_OUT" == *"$SENTINEL"* ]]; then
  pass "Q1-turn: real claude -p turn succeeded end-to-end on the port-scoped defaults cage (real generative output: '${Q1_OUT}')"
else
  fail "Q1-turn: expected the real claude completion to echo the sentinel" "rc=${Q1_RC} out='${Q1_OUT}' err=$(cat /tmp/spike-uuh9-q1-turn.err)"
fi
fi # MODEL_TURN

# ===========================================================================
# Q1-denials: zero denial-log lines for any of the REAL live default hosts.
# ===========================================================================
echo ""
echo "=== Q1-denials: scanning trace logs for 'denied by network policy domain=' ==="
ALL_DENIED_LINES=$(msb logs "$CAGE_Q1" --source system --trace 2>/dev/null | grep -o "denied by network policy domain=[^ ]*" || true)
echo "--- every denied-domain line seen (verbatim) ---"
if [[ -z "$ALL_DENIED_LINES" ]]; then
  echo "(none)"
else
  echo "$ALL_DENIED_LINES"
fi
echo "------------------------------------------------"

DENIED_DEFAULT_HOSTS=""
for _h in "${DEFAULT_HOSTS[@]}"; do
  _hit=$(echo "$ALL_DENIED_LINES" | grep -F "domain=${_h}" || true)
  if [[ -n "$_hit" ]]; then
    DENIED_DEFAULT_HOSTS="${DENIED_DEFAULT_HOSTS}${_hit}"$'\n'
  fi
done
if [[ -z "$DENIED_DEFAULT_HOSTS" ]]; then
  pass "Q1-denials: no denial-log lines name any of the REAL live default hosts (${DEFAULT_HOSTS[*]}) under :443 scoping"
else
  fail "Q1-denials: a real default host was denied under :443 scoping -- acceptance-3 candidate (needs a non-443 port)" "$DENIED_DEFAULT_HOSTS"
fi

# ===========================================================================
# Q1-github443: floor-traffic probe on the SAME port-scoped cage, IF
# github.com is actually one of the live default hosts this run (report its
# absence rather than skip silently if the template ever drops it).
# ===========================================================================
echo ""
echo "=== Q1-github443: git floor host (github.com) real-data probe over :443 ==="
if grep -qxF "github.com" <<<"$(printf '%s\n' "${DEFAULT_HOSTS[@]}")"; then
  GH_PROBE=$(msb exec "$CAGE_Q1" -- sh -c "curl -sS -o /dev/null -w '%{http_code} %{size_download}' --max-time 8 https://github.com" 2>/tmp/spike-uuh9-q1-gh.err)
  echo "curl result: ${GH_PROBE}"
  GH_CODE="${GH_PROBE%% *}"
  GH_SIZE="${GH_PROBE##* }"
  if [[ "$GH_CODE" == "200" && "$GH_SIZE" -gt 0 ]]; then
    pass "Q1-github443: github.com delivered real bidirectional data over :443 on the port-scoped cage (${GH_PROBE})"
  else
    fail "Q1-github443: github.com did not deliver real data over :443" "${GH_PROBE} err=$(cat /tmp/spike-uuh9-q1-gh.err)"
  fi
else
  fail "Q1-github443: github.com is not in this run's live default host set -- probe not meaningful, reporting rather than papering over" "live_hosts=${DEFAULT_HOSTS[*]}"
fi

# ===========================================================================
# Gap A: a bare `claude -p` turn never contacts api.github.com --
# its zero-denial result above is SILENCE, not proof it works on :443.
# Functionally touch it on the SAME port-scoped cage and report real-data
# reachability, so criterion-3 is answered by exercise, not by a host being
# un-contacted.
# ===========================================================================
echo ""
echo "=== Gap A: functionally exercising every un-contacted floor host on :443 ==="

echo ""
echo "--- Gap A: api.github.com (real JSON body expected) ---"
if grep -qxF "api.github.com" <<<"$(printf '%s\n' "${DEFAULT_HOSTS[@]}")"; then
# /rate_limit, not /: GitHub answers / with a 403 once the 60 anonymous calls an
# hour are spent, and a CI runner shares its address. /rate_limit still answers.
GH_API_PROBE=$(msb exec "$CAGE_Q1" -- sh -c "curl -sS -o /dev/null -w '%{http_code} %{size_download}' --max-time 8 https://api.github.com/rate_limit" 2>/tmp/spike-uuh9-q1-ghapi.err)
echo "curl result: ${GH_API_PROBE}"
GH_API_CODE="${GH_API_PROBE%% *}"
GH_API_SIZE="${GH_API_PROBE##* }"
if [[ "$GH_API_CODE" == "200" && "$GH_API_SIZE" -gt 0 ]]; then
  pass "Gap-A api.github.com: real JSON body delivered over :443 on the port-scoped cage (${GH_API_PROBE})"
else
  fail "Gap-A api.github.com: did not deliver real data over :443" "${GH_API_PROBE} err=$(cat /tmp/spike-uuh9-q1-ghapi.err)"
fi

if msb exec "$CAGE_Q1" -- sh -c "command -v gh" >/dev/null 2>&1; then
  if msb exec "$CAGE_Q1" -- sh -c "gh auth status" >/dev/null 2>&1; then
    GH_RATE_OUT=$(msb exec "$CAGE_Q1" -- sh -c "gh api /rate_limit" 2>/tmp/spike-uuh9-q1-ghcli.err)
    GH_RATE_RC=$?
    echo "gh api /rate_limit rc=${GH_RATE_RC}"
    if [[ "$GH_RATE_RC" -eq 0 ]] && echo "$GH_RATE_OUT" | jq -e '.resources' >/dev/null 2>&1; then
      pass "Gap-A gh CLI: 'gh api /rate_limit' returned real JSON over :443 (rc=0, .resources present)"
    else
      fail "Gap-A gh CLI: 'gh api /rate_limit' did not return real JSON" "rc=${GH_RATE_RC} out=${GH_RATE_OUT} err=$(cat /tmp/spike-uuh9-q1-ghcli.err)"
    fi
  else
    echo "(gh CLI present but NOT authenticated in this scratch/throwaway cage -- no GH_TOKEN credential was mounted for this spike, this is an auth gap not a network/port-scoping finding. Skipping the gh-CLI sub-probe; the curl-based api.github.com probe above already stands as the real-data :443 reachability evidence for this host.)"
  fi
else
  echo "(gh CLI not present in this image -- curl-only probe above stands as the api.github.com evidence)"
fi

echo ""
echo "--- Gap A: post-probe denial-log check for the newly-exercised host ---"
GAPA_DENIED_LINES=$(msb logs "$CAGE_Q1" --source system --trace 2>/dev/null | grep -o "denied by network policy domain=[^ ]*" || true)
echo "--- every denied-domain line seen after Gap-A probes (verbatim) ---"
if [[ -z "$GAPA_DENIED_LINES" ]]; then
  echo "(none)"
else
  echo "$GAPA_DENIED_LINES"
fi
echo "-----------------------------------------------------------------"
GAPA_HIT=$(echo "$GAPA_DENIED_LINES" | grep -E "domain=api\.github\.com" || true)
if [[ -z "$GAPA_HIT" ]]; then
  pass "Gap-A denials: api.github.com does not appear in the denial log after being functionally exercised"
else
  fail "Gap-A denials: api.github.com WAS denied" "$GAPA_HIT"
fi
else
  fail "Gap-A api.github.com: not in this run's live default host set -- probe not meaningful, reporting rather than papering over" "live_hosts=${DEFAULT_HOSTS[*]}"
fi # api.github.com listed

# A failed lookup or probe above is explained only by this cage's own trace, and
# the destroy deletes it. Not kept on a model turn, whose trace covers a login.
if [[ "$FAILURES" -gt 0 && "$MODEL_TURN" -ne 1 ]]; then
  msb logs "$CAGE_Q1" --source system --trace >/tmp/spike-uuh9-q1-trace.log 2>&1
  echo "Q1 cage trace kept: /tmp/spike-uuh9-q1-trace.log"
fi
"$RC" destroy "$CAGE_Q1" >/dev/null 2>&1 && scratch_cage_deregister "$CAGE_Q1"
fi # Q2_ONLY

# ===========================================================================
# Q2-baseline: example.com, ALL PORTS allowed (hand-built, spike-only host),
# :80 must deliver real data -- proves example.com:80 is a live service.
# ===========================================================================
echo ""
echo "=== Q2-baseline: network.allow example.com (all ports), probing :80 ==="
net_conf "${SCRATCH}/q2base.yaml" "example.com"
scratch_cage_register "$CAGE_Q2_BASELINE"
if msb create "$IMAGE" --name "$CAGE_Q2_BASELINE" --log-level trace \
    --label "rc.source.path=${SPIKE_SOURCE_LABEL}" \
    --conf "${SCRATCH}/q2base.yaml" >/tmp/spike-uuh9-q2base-boot.err 2>&1; then
  pass "Q2-baseline setup: cage boots with network.allow example.com (all ports)"
else
  fail "Q2-baseline setup: cage failed to boot" "$(cat /tmp/spike-uuh9-q2base-boot.err)"
fi
Q2_BASE_80=$(msb exec "$CAGE_Q2_BASELINE" -- curl -sS -o /dev/null -w '%{http_code} %{size_download}' --max-time 8 http://example.com:80 2>/tmp/spike-uuh9-q2base-80.err)
echo "Q2-baseline example.com:80 result: ${Q2_BASE_80}"
Q2_BASE_80_CODE="${Q2_BASE_80%% *}"
Q2_BASE_80_SIZE="${Q2_BASE_80##* }"
if [[ "$Q2_BASE_80_CODE" == "200" && "$Q2_BASE_80_SIZE" -gt 0 ]]; then
  pass "Q2-baseline: example.com:80 delivered real bidirectional data under the all-ports allow rule (${Q2_BASE_80})"
else
  fail "Q2-baseline: expected real data from example.com:80 under the all-ports allow rule" "${Q2_BASE_80} err=$(cat /tmp/spike-uuh9-q2base-80.err)"
fi
"$RC" destroy "$CAGE_Q2_BASELINE" >/dev/null 2>&1 && scratch_cage_deregister "$CAGE_Q2_BASELINE"

# ===========================================================================
# Q2-scoped: example.com, :tcp:443 ONLY (hand-built). Positive control on
# :443 (must be real data) + block probe on :80 (must be zero bytes, or
# msb's own policy-denial page -- see the :80 probe below).
#
# TLS interception is on in both Q2 cages: see net_conf.
# ===========================================================================
echo ""
echo "=== Q2-scoped: network.allow example.com:tcp:443 ==="
net_conf "${SCRATCH}/q2scoped.yaml" "example.com:tcp:443"
scratch_cage_register "$CAGE_Q2_SCOPED"
if msb create "$IMAGE" --name "$CAGE_Q2_SCOPED" --log-level trace \
    --label "rc.source.path=${SPIKE_SOURCE_LABEL}" \
    --conf "${SCRATCH}/q2scoped.yaml" >/tmp/spike-uuh9-q2scoped-boot.err 2>&1; then
  pass "Q2-scoped setup: cage boots with network.allow example.com:tcp:443"
else
  fail "Q2-scoped setup: cage failed to boot" "$(cat /tmp/spike-uuh9-q2scoped-boot.err)"
fi

Q2_SCOPED_443=$(msb exec "$CAGE_Q2_SCOPED" -- curl -sS -o /dev/null -w '%{http_code} %{size_download}' --max-time 8 https://example.com 2>/tmp/spike-uuh9-q2scoped-443.err)
echo "Q2-scoped example.com:443 (positive control) result: ${Q2_SCOPED_443}"
Q2_SCOPED_443_CODE="${Q2_SCOPED_443%% *}"
Q2_SCOPED_443_SIZE="${Q2_SCOPED_443##* }"
if [[ "$Q2_SCOPED_443_CODE" == "200" && "$Q2_SCOPED_443_SIZE" -gt 0 ]]; then
  pass "Q2-scoped-443-control: example.com:443 delivered real bidirectional data under the :443-scoped rule (${Q2_SCOPED_443}) -- host is reachable, isolating any :80 failure to the port"
else
  fail "Q2-scoped-443-control: expected real data from example.com:443 under the :443-scoped rule (positive control)" "${Q2_SCOPED_443} err=$(cat /tmp/spike-uuh9-q2scoped-443.err)"
fi

# The body is captured, not discarded: msb 0.7.9+ answers a policy-denied
# plain-HTTP request with its OWN 403 JSON page by default (upstream PR #1825,
# "return JSON policy denials by default"; docs/networking/overview.mdx:
# "Network-policy denials never reach the upstream server"). msb <0.7.9
# refused the connect instead (zero bytes). Either is a block. Any other
# body -- above all example.com's own HTML -- is upstream bytes leaking
# past a :443-only rule and FAILS. (rip-cage-nmkt)
Q2_SCOPED_80_RAW=$(msb exec "$CAGE_Q2_SCOPED" -- curl -sS -w '\n%{http_code} %{size_download}' --max-time 8 http://example.com:80 2>/tmp/spike-uuh9-q2scoped-80.err)
Q2_SCOPED_80_CURL_RC=$?
Q2_SCOPED_80="${Q2_SCOPED_80_RAW##*$'\n'}"
Q2_SCOPED_80_BODY="${Q2_SCOPED_80_RAW%$'\n'*}"
[[ "$Q2_SCOPED_80_RAW" == *$'\n'* ]] || Q2_SCOPED_80_BODY=""
echo "Q2-scoped example.com:80 (block probe) result: ${Q2_SCOPED_80} (curl rc=${Q2_SCOPED_80_CURL_RC})"
echo "Q2-scoped example.com:80 response body (verbatim): ${Q2_SCOPED_80_BODY}"
echo "Q2-scoped example.com:80 curl stderr (verbatim, from curl's OWN client-side perspective on the block): $(cat /tmp/spike-uuh9-q2scoped-80.err)"
Q2_SCOPED_80_CODE="${Q2_SCOPED_80%% *}"
Q2_SCOPED_80_SIZE="${Q2_SCOPED_80##* }"
if [[ "$Q2_SCOPED_80_SIZE" == "0" ]]; then
  pass "Q2-scoped-80-block: example.com:80 returned ZERO bytes under the :443-scoped rule (${Q2_SCOPED_80}) -- confirmed BLOCKED, not a dead network (baseline+443-control both delivered real data)"
elif [[ "$Q2_SCOPED_80_CODE" == "403" ]] && [[ "${#Q2_SCOPED_80_BODY}" == "$Q2_SCOPED_80_SIZE" ]] \
    && printf '%s' "$Q2_SCOPED_80_BODY" | jq -e '(keys == ["code","domain","message"]) and .code == "network_policy_denied" and .domain == "example.com"' >/dev/null 2>&1; then
  pass "Q2-scoped-80-block: example.com:80 got msb's OWN policy-denial page under the :443-scoped rule (${Q2_SCOPED_80}, body is exactly msb's network_policy_denied JSON, no upstream bytes) -- confirmed BLOCKED, not a dead network (baseline+443-control both delivered real data)"
else
  fail "Q2-scoped-80-block: expected zero bytes or msb's own network_policy_denied page from example.com:80 under the :443-scoped rule" "${Q2_SCOPED_80} body=${Q2_SCOPED_80_BODY}"
fi

# ===========================================================================
# Gap B: is a port-scoped block (an ALLOWED domain hit on the WRONG port)
# observable to the D4 repair loop? The fix-hint miner
# (_msb_denied_domains_from_trace_log, cli/lib/msb_runtime.sh:235-241) keys
# ONLY on the literal pattern
#   DNS query denied by network policy domain=
# A wrong-port drop resolves DNS fine (the domain IS allowed) and drops at
# the NIC/port-match stage -- it likely emits no such line and is INVISIBLE
# to the miner / rc doctor / rc reload fix-hints. Confirm empirically,
# right after the example.com:80 block probe above, on the SAME cage,
# BEFORE removing it.
# ===========================================================================
echo ""
echo "=== Gap B: is the example.com:80 wrong-port block visible to the D4 fix-hint miner? ==="

echo ""
echo "--- Gap B.1: full system-source log dump (msb logs \"\$CAGE_Q2_SCOPED\" --source system) ---"
GAPB_SYSTEM_LOG=$(msb logs "$CAGE_Q2_SCOPED" --source system --trace 2>/dev/null)
GAPB_SYSTEM_RC=$?
echo "$GAPB_SYSTEM_LOG"
echo "--- end system-source log dump ---"
# Positive control: an empty or failed read would let every Gap-B scan below pass vacuously.
GAPB_LOG_OK=1
if [[ "$GAPB_SYSTEM_RC" -ne 0 || -z "$GAPB_SYSTEM_LOG" ]]; then
  GAPB_LOG_OK=0
  fail "Gap-B log read: msb logs --source system exited $GAPB_SYSTEM_RC or printed nothing -- no log to scan" "rc=$GAPB_SYSTEM_RC"
fi

echo ""
echo "--- Gap B.1b: attempting --source all (broader than system, in case a wrong-port drop lands elsewhere) ---"
GAPB_ALL_LOG=$(msb logs "$CAGE_Q2_SCOPED" --source all --trace 2>/dev/null)
echo "$GAPB_ALL_LOG"
echo "--- end --source all log dump ---"

echo ""
echo "--- Gap B.1c: does msb even expose a 'supervisor' log source? ---"
if msb logs "$CAGE_Q2_SCOPED" --source supervisor --trace >/tmp/spike-uuh9-q2-supervisor.err 2>&1; then
  echo "msb logs --source supervisor: accepted (output above would show it, none captured separately since 'all' already supersets known sources)"
else
  echo "msb logs --source supervisor: REJECTED by msb -- $(cat /tmp/spike-uuh9-q2-supervisor.err)"
  echo "(msb --help's --source enum for this msb version is stdout,stderr,output,system,all only -- 'supervisor' is not a valid source)"
fi

echo ""
echo "--- Gap B.2: grep for the miner's EXACT pattern 'DNS query denied by network policy domain=' ---"
MINER_PATTERN_HITS=$(printf '%s\n%s\n' "$GAPB_SYSTEM_LOG" "$GAPB_ALL_LOG" | grep -F "DNS query denied by network policy domain=" || true)
if [[ "$GAPB_LOG_OK" -ne 1 ]]; then
  fail "Gap-B miner-pattern: no log to scan (see Gap-B log read)"
elif [[ -z "$MINER_PATTERN_HITS" ]]; then
  pass "Gap-B miner-pattern: the miner's exact DNS-denial pattern is ABSENT for the example.com:80 wrong-port block (confirms the hypothesis -- a wrong-port drop is invisible to _msb_denied_domains_from_trace_log)"
else
  fail "Gap-B miner-pattern: the miner's exact DNS-denial pattern UNEXPECTEDLY matched for the wrong-port block" "$MINER_PATTERN_HITS"
fi

echo ""
echo "--- Gap B.3: grep the full log for ANY mention of the blocked connection (deny|denied|drop|reject|block|:80|port) ---"
GAPB_BROAD_HITS=$(printf '%s\n%s\n' "$GAPB_SYSTEM_LOG" "$GAPB_ALL_LOG" | grep -iE 'deny|denied|drop|reject|block|:80|port' || true)
echo "--- verbatim broad-grep matches (deliverable: what msb actually emits, if anything, for a port-scoped NIC drop) ---"
if [[ -z "$GAPB_BROAD_HITS" ]]; then
  echo "(NOTHING -- msb emits zero log lines of any kind mentioning deny/drop/reject/block/:80/port for this wrong-port connection attempt)"
else
  echo "$GAPB_BROAD_HITS"
fi
echo "----------------------------------------------------------------------------"

echo ""
echo "--- Gap B.3b: filtering out KNOWN non-network noise to surface any GENUINE msb-emitted network-deny candidate ---"
echo "    Noise categories excluded: virtio mmio[block] device-driver interrupts; the guest"
echo "    console device's 'port N' lifecycle lines; the DNS resolver's own UDP-bind 'port=N'"
echo "    line; msb_krun_vmm/msb_krun_hvf hypervisor-internals trace noise (vCPU MMIO"
echo "    reads, EC_DATAABORT -- CPU-level trace spam, not network events); and (found on"
echo "    inspection) the exec'd curl command's OWN client-side stderr ('curl: (7) Failed to"
echo "    connect to example.com port 80: Connection refused' -- this is my own test probe's"
echo "    stderr, captured ONLY because --source all includes the primary exec session's"
echo "    stdout/stderr; it is NOT an msb-emitted log line and does NOT appear in --source"
echo "    system, which is the only source the real fix-hint miner reads). Under --source all,"
echo "    curl's stderr and msb's trace stream are captured concurrently and can interleave"
echo "    mid-line, corrupting/truncating the 'curl: (7) Failed to' prefix -- the"
echo "    'example\.com port 80' fragment plus a bare hypervisor-trace tail is that corruption,"
echo "    not a new signal. Added for msb 0.7.9+ (rip-cage-nmkt): msb's own 403 policy-denial"
echo "    body, which is my curl probe's stdout (asserted in Q2-scoped-80-block), not an msb"
echo "    log line; the TLS interceptor's rustls:: handshake trace and its multi-line"
echo "    'Supported<X> {' struct-dump continuation lines, from the :443 positive control"
echo "    under TLS interception; and the host<->guest 'agent relay:' lifecycle lines, which"
echo "    name the agent channel's own port and dual_port, not guest egress. Added for msb"
echo "    0.7.13 (rip-cage-b7cn): the periodic 'microsandbox::profiling: TCP connection"
echo "    budget' trace line, a connection-budget gauge, not a deny event."
GAPB_FILTERED_HITS=$(printf '%s\n' "$GAPB_BROAD_HITS" | grep -viE 'virtio::mmio\[block\]|virtio::console::(device|process_rx|process_tx|event_handler)|hickory_(proto|net)::udp::udp_stream: binding UDP socket port=|curl: \(7\) Failed to|Connection refused|msb_krun_vmm::|msb_krun_hvf:|example\.com port 80|"code":"network_policy_denied","domain":"example\.com"|rustls::|^[[:space:]]+[a-z_]+: Supported[A-Za-z]+ \{|microsandbox_runtime::runner::relay: agent relay:|microsandbox::profiling: TCP connection budget' || true)
if [[ "$GAPB_LOG_OK" -ne 1 ]]; then
  fail "Gap-B broad-scan: no log to scan (see Gap-B log read)"
elif [[ -z "$GAPB_FILTERED_HITS" ]]; then
  echo "(after filtering known non-network noise: ZERO remaining lines)"
  pass "Gap-B broad-scan: verbatim raw dump above is entirely KNOWN non-network noise (virtio block-device interrupts, guest console lifecycle lines, the DNS resolver's own UDP-bind log, msb_krun_vmm/msb_krun_hvf hypervisor-internals trace lines, my own curl probe's client-side 'Connection refused' stderr or msb's 403 policy-denial body on its stdout -- sometimes interleaved/corrupted with a hypervisor trace line under --source all's concurrent capture -- the TLS interceptor's rustls handshake trace, and the agent-relay lifecycle lines) -- once that noise is excluded, msb ITSELF emits ZERO log lines of any kind, on any source (system, all), attributable to the example.com:80 wrong-port block. The one substantive finding: curl's OWN client-side view of the wrong-port block is immediate -- 'Connection refused' (rc=7) on msb <0.7.9, msb's own 403 network_policy_denied page on 0.7.9+ -- NOT a hang -- but that is curl's exec-session output, not an msb diagnostic, and is invisible on --source system. The D4 fix-hint miner's exact-pattern check (Gap-B.2, also PASS) already confirmed the miner sees nothing; this broader scan confirms there is no OTHER msb-emitted log line anywhere a smarter miner could key on either -- a wrong-port block on an allowed domain is genuinely invisible to msb's own log output at trace level, not just to the miner's specific DNS-domain pattern."
else
  echo "$GAPB_FILTERED_HITS"
  fail "Gap-B broad-scan: found line(s) NOT matching the known noise patterns -- inspect verbatim, this may be a genuine msb-emitted network-deny signal the miner's pattern misses" "$GAPB_FILTERED_HITS"
fi
echo "----------------------------------------------------------------------------"

"$RC" destroy "$CAGE_Q2_SCOPED" >/dev/null 2>&1 && scratch_cage_deregister "$CAGE_Q2_SCOPED"

# ===========================================================================
# Safety corroboration: the host token file is untouched. Only meaningful when Q1
# ran its model turn (nothing else reads it).
# ===========================================================================
if [[ "$MODEL_TURN" -eq 1 ]]; then
echo ""
REAL_CLAUDE_MTIME_AFTER=$(stat -c "%Y" "$CRED_FILE" 2>/dev/null || stat -f "%m" "$CRED_FILE")
if [[ "$REAL_CLAUDE_MTIME_BEFORE" == "$REAL_CLAUDE_MTIME_AFTER" ]]; then
  pass "Safety: host Claude token file mtime unchanged (never written)"
else
  fail "Safety: host Claude token file mtime CHANGED" "before=${REAL_CLAUDE_MTIME_BEFORE} after=${REAL_CLAUDE_MTIME_AFTER}"
fi
fi

echo ""
if (( FAILURES > 0 )); then
  echo "=== spike-uuh9-port443.sh: ${FAILURES}/${TOTAL} failure(s) ==="
  exit 1
fi
echo "=== spike-uuh9-port443.sh: all ${TOTAL} probes passed ==="

#!/usr/bin/env bash
# tests/test-denial-visibility.sh -- rip-cage-jlu4: denial-visibility
# disambiguation. msb's egress denials and its SECRET-VIOLATION blocks
# (a caught credential-misdirection / exfil attempt -- a substituted
# secret's placeholder sent toward a DISALLOWED host, blocked by
# `--on-secret-violation block-and-log`) are in-guest indistinguishable,
# and both land in the host-side msb trace log. The trace-log miner
# (_msb_denied_domains_from_trace_log, cli/lib/msb_runtime.sh) mines only
# DNS-policy denials and turns them into "add <host> to the allowlist"
# fix-hints. If a secret-violation line were mined the same way, an
# operator following the hint would CONVERT A CAUGHT EXFIL INTO AN ALLOWED
# ONE. This file proves BOTH denial kinds are mined DISTINCTLY, and that
# BOTH consumers (cli/doctor.sh, cli/reload.sh) present a secret-violation
# as a WARNING, NEVER an allowlist suggestion.
#
# Exact log-line shapes (host-tier synthetic fixtures, no live cage) are
# taken VERBATIM from the confirmed spikes (not guessed):
#   DNS-policy denial (docs/2026-07-09-msb-spike-egress-observability.md §3):
#     {"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by
#     network policy domain=www.wikipedia.org\n", "s":"system", "t":"..."}
#   Secret violation (same doc §3 AND
#     history/2026-07-26-secret-posture-spikes.md S3):
#     {"d":"WARN microsandbox_network::secrets::handler: secret violation:
#     placeholder detected for disallowed host action=block-and-log
#     secret_env_var=MSB_SPIKE_TOKEN placeholder=$MSB_MSB_SPIKE_TOKEN
#     protocol=http/1.1 sni=example.org host=example.org method=GET path=/
#     location=header match_form=raw guest_dst=172.66.157.237:443
#     http2_stream_id=\n", "s":"system", "t":"..."}
#
# Coverage:
#   M1  Miner: _msb_denied_domains_from_trace_log, fed a log with BOTH
#       lines, returns ONLY the DNS-denied domain (never the
#       secret-violation host).
#   M2  Miner: _msb_secret_violations_from_trace_log (new sibling miner),
#       fed the SAME mixed log, returns ONLY the secret-violation host
#       (never the DNS-denied domain).
#   M3  Miner: zero-violation log -> _msb_secret_violations_from_trace_log
#       echoes empty, exit 0 (same pipefail-safety contract as the DNS
#       miner -- rip-cage-5iti R7's regression class).
#   D1  cli/doctor.sh's _doctor_format_posture_probe, given the mixed log,
#       prints the DNS domain as the existing allowlist-add fix-hint AND a
#       DISTINCT WARNING naming the secret-violation host, and the
#       WARNING clause never contains an "rc allowlist add <violation
#       host>" suggestion.
#   R1  RETIRED with `rc reload` (rip-cage-ely4.10 / ADR-031 D3); see the
#       RETIRED note near the bottom of this file.
#   D2  rip-cage-ffmc (doc path): _doctor_format_posture_probe ALWAYS
#       carries a static note that a port-scoped denial on an already
#       ALLOWED domain is invisible to this probe (msb logs nothing at
#       the TCP-connect stage -- confirmed dead end, spike rip-cage-uuh9)
#       and instead surfaces to the client as an immediate
#       connection-refused, with a diagnosis pointer at the host's
#       allowed port. Static text, present regardless of trace-log
#       content -- proven here against the SAME mixed-log fixture D1 uses.
#
# Wired into tests/run-host.sh (host-only tier, no live cage needed).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
MSB_LIB="${REPO_ROOT}/cli/lib/msb_runtime.sh"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- $2"; }

echo "=== test-denial-visibility.sh ==="
echo ""

DV_TMP=$(mktemp -d "${TMPDIR:-/tmp}/rc-denial-visibility-XXXXXX")
cleanup() { rm -rf "$DV_TMP"; }
trap cleanup EXIT

# The mixed synthetic trace log: ONE DNS-policy denial line (domain=
# denied-dns.example.invalid) + ONE secret-violation line (host=
# secret-violated.example.invalid), verbatim-shaped per the spikes cited
# above. Reused by every case below.
# shellcheck disable=SC2016 # deliberately single-quoted: $MSB_SPIKE_TOKEN is
# literal text from the real log line, not a shell expansion here.
MIXED_LOG_JSON='{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=denied-dns.example.invalid\n", "s":"system", "t":"2026-07-26T00:00:00.000Z"}
{"d":"WARN microsandbox_network::secrets::handler: secret violation: placeholder detected for disallowed host action=block-and-log secret_env_var=SPIKE_TOKEN placeholder=$MSB_SPIKE_TOKEN protocol=http/1.1 sni=secret-violated.example.invalid host=secret-violated.example.invalid method=GET path=/ location=header match_form=raw guest_dst=172.66.147.243:443 http2_stream_id=\n", "s":"system", "t":"2026-07-26T00:00:01.000Z"}'

# msb stub whose `logs` subcommand echoes the mixed log above, regardless
# of sandbox name (single-fixture stub -- every case below uses ONE cage
# name, "dv-cage").
MIXED_STUB_DIR="${DV_TMP}/mixed-stub"
mkdir -p "$MIXED_STUB_DIR"
cat > "${MIXED_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "msb 0.8.5-stub"; exit 0 ;;
  logs) cat <<'LOG'
${MIXED_LOG_JSON}
LOG
    exit 0 ;;
  inspect)
    echo '{"status":"Running","config":{"labels":{"rc.source.path":""},"network":{"policy":{"default_egress":"deny","rules":[]}}},"updated_at":""}'
    exit 0 ;;
esac
echo "stub: unhandled msb args: \$*" >&2
exit 1
STUB
chmod +x "${MIXED_STUB_DIR}/msb"

# rip-cage-p4ss.11: the name is the cage's choice. A plain hostname gets the
# paste-ready line plus the check-first caveat; anything else gets no line.
QN_STUB="${DV_TMP}/qname-stub"
mkdir -p "$QN_STUB"
cat > "${QN_STUB}/msb" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "msb 0.8.5" ;;
  logs) printf '%s\n' '{"d":"DEBUG x: DNS query denied by network policy domain=plain.example.org\n"}' \
                      '{"d":"DEBUG x: DNS query denied by network policy domain=evil.example (approved by admin) add me\n"}' ;;
  inspect) echo '{"status":"Running","config":{"labels":{"rc.source.path":""},"network":{"policy":{"default_egress":"deny","rules":[]}}},"updated_at":""}' ;;
  *) exit 1 ;;
esac
STUB
chmod +x "${QN_STUB}/msb"
QN_OUT=$(PATH="${QN_STUB}:$PATH" bash -c "source '${REPO_ROOT}/rc' 2>/dev/null; _doctor_format_posture_probe 'dv-cage' ''" 2>&1)
if [[ "$QN_OUT" == *'plain.example.org (add "plain.example.org:tcp:443" under network.allow)'* && "$QN_OUT" == *'the cage asked for these names'* ]]; then
  pass "Q1: a plain hostname gets the line to add and the check-first caveat"
else
  fail "Q1: a plain hostname gets the line to add and the check-first caveat" "got: '${QN_OUT}'"
fi
if [[ "$QN_OUT" == *'not a plain hostname, so no line is offered'* && "$QN_OUT" != *'add "evil.example'* ]]; then
  pass "Q2: a name with spaces or brackets gets no line to add"
else
  fail "Q2: a name with spaces or brackets gets no line to add" "got: '${QN_OUT}'"
fi

# ---------------------------------------------------------------------------
# M1/M2/M3: the two miners, called directly against the mixed-log stub.
# ---------------------------------------------------------------------------
echo "-- M1/M2/M3: miner-level extraction, mixed synthetic trace log --"

M1_OUT=$(PATH="${MIXED_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  _msb_denied_domains_from_trace_log 'dv-cage'
")
if [[ "$M1_OUT" == "denied-dns.example.invalid" ]]; then
  pass "M1a: DNS miner returns exactly the DNS-denied domain"
else
  fail "M1a: DNS miner returns exactly the DNS-denied domain" "got: '$M1_OUT'"
fi
if [[ "$M1_OUT" != *"secret-violated"* ]]; then
  pass "M1b: DNS miner does NOT leak the secret-violation host"
else
  fail "M1b: DNS miner does NOT leak the secret-violation host" "got: '$M1_OUT'"
fi

M2_OUT=$(PATH="${MIXED_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  _msb_secret_violations_from_trace_log 'dv-cage'
")
if [[ "$M2_OUT" == $'secret-violated.example.invalid\tSPIKE_TOKEN' ]]; then
  pass "M2a: secret-violation miner returns exactly the violation host and its secret"
else
  fail "M2a: secret-violation miner returns exactly the violation host and its secret" "got: '$M2_OUT'"
fi
if [[ "$M2_OUT" != *"denied-dns"* ]]; then
  pass "M2b: secret-violation miner does NOT leak the DNS-denied domain"
else
  fail "M2b: secret-violation miner does NOT leak the DNS-denied domain" "got: '$M2_OUT'"
fi

# M5 (rip-cage-i66t): msb 0.8.4's log shapes, verbatim from a live cage
# (2026-12-10, hosts swapped for .invalid names). Modules moved under
# `engine::`, and the secret-violation WARN now reads "placeholder detected
# where substitution or passthrough is not permitted". A DEBUG "TLS proxy task
# ended ... error=secret violation: request blocked by secret policy" line
# (also what a non-HTTP stream blocked under strict logs) names no host= and
# must not be mined.
echo "-- M5: msb 0.8.4 log shapes --"
# shellcheck disable=SC2016 # literal $MSB_CCTOK text from the real log line
V084_LOG_JSON='{"d":"DEBUG microsandbox_network::engine::dns::forwarder: DNS query denied by network policy domain=denied-dns.example.invalid\n","e":null,"id":null,"s":"system","t":"2026-12-10T12:17:19.996Z"}
{"d":"DEBUG microsandbox_network::engine::tls::proxy: TLS proxy task ended dst=20.208.89.80:443 guest_dst=20.208.89.80:443 error=secret violation: request blocked by secret policy\n","e":null,"id":null,"s":"system","t":"2026-12-10T12:17:09.520Z"}
{"d":"WARN microsandbox_network::engine::secrets::handler: secret violation: placeholder detected where substitution or passthrough is not permitted action=block-and-log secret_env_var=CCTOK placeholder=$MSB_CCTOK protocol=http/1.1 sni=secret-violated.example.invalid host=secret-violated.example.invalid method=GET path=/ location=header match_form=raw guest_dst=140.82.121.5:443 http2_stream_id=\n","e":null,"id":null,"s":"system","t":"2026-12-10T12:17:31.490Z"}'
V084_STUB_DIR="${DV_TMP}/v084-stub"
mkdir -p "$V084_STUB_DIR"
cat > "${V084_STUB_DIR}/msb" <<STUB
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "msb 0.8.5-stub"; exit 0 ;;
  logs) cat <<'LOG'
${V084_LOG_JSON}
LOG
    exit 0 ;;
esac
exit 1
STUB
chmod +x "${V084_STUB_DIR}/msb"
M5_DNS=$(PATH="${V084_STUB_DIR}:$PATH" bash -c "source '$MSB_LIB'; _msb_denied_domains_from_trace_log 'dv-cage'")
if [[ "$M5_DNS" == "denied-dns.example.invalid" ]]; then
  pass "M5a: DNS miner reads 0.8.4's engine::dns line, and only it"
else
  fail "M5a: DNS miner reads 0.8.4's engine::dns line, and only it" "got: '$M5_DNS'"
fi
M5_SV=$(PATH="${V084_STUB_DIR}:$PATH" bash -c "source '$MSB_LIB'; _msb_secret_violations_from_trace_log 'dv-cage'")
if [[ "$M5_SV" == $'secret-violated.example.invalid\tCCTOK' ]]; then
  pass "M5b: secret-violation miner reads 0.8.4's WARN phrasing, skips the host-less DEBUG line"
else
  fail "M5b: secret-violation miner reads 0.8.4's WARN phrasing, skips the host-less DEBUG line" "got: '$M5_SV'"
fi

# M3: zero-violation log -- empty output, exit 0 under set -euo pipefail
# (same contract as the DNS miner's rip-cage-5iti R7 regression guard).
EMPTY_STUB_DIR="${DV_TMP}/empty-stub"
mkdir -p "$EMPTY_STUB_DIR"
cat > "${EMPTY_STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "msb 0.8.5-stub"; exit 0 ;;
  logs) exit 0 ;;
esac
echo "stub: unhandled msb args: $*" >&2
exit 1
STUB
chmod +x "${EMPTY_STUB_DIR}/msb"

M3_EXIT=0
M3_OUT=$(PATH="${EMPTY_STUB_DIR}:$PATH" bash -c '
  set -euo pipefail
  source "'"$MSB_LIB"'"
  _v=$(_msb_secret_violations_from_trace_log "dv-cage")
  echo "M3_REACHED_END:[${_v}]"
' 2>&1) || M3_EXIT=$?
if [[ "$M3_EXIT" -eq 0 && "$M3_OUT" == *"M3_REACHED_END:[]"* ]]; then
  pass "M3: zero-violation call under set -euo pipefail does not abort the caller (empty output, exit 0)"
else
  fail "M3: zero-violation call under set -euo pipefail does not abort the caller" "exit=${M3_EXIT} out='${M3_OUT}'"
fi

# M4 (rip-cage-wdl6): the guest resolver's search-domain retry
# (`example.com.<cage>`) is not a real name. Dropped when the bare name is also
# denied; a lone suffixed name (no bare form) is kept.
SFX_STUB_DIR="${DV_TMP}/sfx-stub"
mkdir -p "$SFX_STUB_DIR"
cat > "${SFX_STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "msb 0.8.5-stub"; exit 0 ;;
  logs) cat <<'LOG'
{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=example.com\n", "s":"system", "t":"2026-07-26T00:00:00.000Z"}
{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=example.com.dv-cage\n", "s":"system", "t":"2026-07-26T00:00:00.100Z"}
{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=example.com\n", "s":"system", "t":"2026-07-26T00:00:01.000Z"}
{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=lone.example.org.dv-cage\n", "s":"system", "t":"2026-07-26T00:00:02.000Z"}
LOG
    exit 0 ;;
esac
exit 1
STUB
chmod +x "${SFX_STUB_DIR}/msb"
M4_OUT=$(PATH="${SFX_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  _msb_denied_domains_from_trace_log 'dv-cage'
")
if [[ "$M4_OUT" == $'example.com\nlone.example.org.dv-cage' ]]; then
  pass "M4: search-domain retry dropped when bare name present (example.com once); lone suffixed name kept"
else
  fail "M4: search-domain retry dropped when bare name present" "got: '$M4_OUT'"
fi

echo ""

# ---------------------------------------------------------------------------
# D1: cli/doctor.sh's _doctor_format_posture_probe, mixed log.
# ---------------------------------------------------------------------------
echo "-- D1: rc doctor's posture probe distinguishes the two denial kinds --"

DOCTOR_RC="${REPO_ROOT}/cli/doctor.sh"
D1_OUT=$(PATH="${MIXED_STUB_DIR}:$PATH" bash -c "
  source '$MSB_LIB'
  source '$DOCTOR_RC'
  _doctor_format_posture_probe 'dv-cage' ''
")

if [[ "$D1_OUT" == *"denied-dns.example.invalid"* ]]; then
  pass "D1a: posture probe still surfaces the DNS-denied domain"
else
  fail "D1a: posture probe still surfaces the DNS-denied domain" "got: $D1_OUT"
fi
if [[ "$D1_OUT" == *"secret-violated.example.invalid"* ]]; then
  pass "D1b: posture probe names the secret-violation host"
else
  fail "D1b: posture probe names the secret-violation host" "got: $D1_OUT"
fi
if grep -qi "WARN" <<<"$D1_OUT"; then
  pass "D1c: posture probe marks the secret-violation clause as a WARNING"
else
  fail "D1c: posture probe marks the secret-violation clause as a WARNING" "got: $D1_OUT"
fi
if [[ "$D1_OUT" != *"secret-violated.example.invalid:tcp:443"* \
   && "$D1_OUT" != *"allowlist add secret-violated.example.invalid"* ]]; then
  pass "D1d: posture probe NEVER suggests allowing the secret-violation host (no 'secret-violated.example.invalid:tcp:443' network.allow line, no retired 'allowlist add' wording)"
else
  fail "D1d: posture probe NEVER suggests allowing the secret-violation host (no 'secret-violated.example.invalid:tcp:443' network.allow line, no retired 'allowlist add' wording)" "got: $D1_OUT"
fi

# D2 (rip-cage-ffmc): the posture probe always carries a static note that
# port-scoped denials on an allowed domain are invisible to this probe and
# surface client-side as connection-refused, with a diagnosis pointer.
if [[ "$D1_OUT" == *"connection-refused"* || "$D1_OUT" == *"Connection refused"* ]]; then
  pass "D2a: posture probe notes port-scoped denials surface as client-side connection-refused"
else
  fail "D2a: posture probe notes port-scoped denials surface as client-side connection-refused" "got: $D1_OUT"
fi
if [[ "$D1_OUT" == *"allowed port"* ]]; then
  pass "D2b: posture probe points the diagnosis at the host's allowed port"
else
  fail "D2b: posture probe points the diagnosis at the host's allowed port" "got: $D1_OUT"
fi

echo ""

# ---------------------------------------------------------------------------
# T1-T3 (rip-cage-l176): a block toward the secret's OWN allowed host is not
# exfil. msb ties an address to a name only for the DNS answer's TTL
# (microsandbox#2311); a new connection after the tie lapses gets the
# placeholder blocked even in its allowed header, toward its allowed host. The
# log line is the same WARN as a real misdirection, so doctor tells them apart
# by the secret's own allow list (msb inspect: network.secrets.secrets[]).
# Log line verbatim from a live msb 0.8.5 cage (2026-12-15), secret renamed.
# ---------------------------------------------------------------------------
echo "-- T: a block toward the secret's own allowed host is the msb DNS-tie lapse, not exfil --"
# shellcheck disable=SC2016 # literal $MSB_CCTOK text from the real log line
TIE_LOG_JSON='{"d":"WARN microsandbox_network::engine::secrets::handler: secret violation: placeholder detected where substitution or passthrough is not permitted action=block-and-log secret_env_var=CCTOK placeholder=$MSB_CCTOK protocol=http/1.1 sni=api.anthropic.com host=api.anthropic.com method=POST path=/v1/messages location=header match_form=raw guest_dst=160.79.104.10:443 http2_stream_id=\n","e":null,"id":null,"s":"system","t":"2026-12-15T22:12:24.761Z"}
{"d":"WARN microsandbox_network::engine::secrets::handler: secret violation: placeholder detected where substitution or passthrough is not permitted action=block-and-log secret_env_var=CCTOK placeholder=$MSB_CCTOK protocol=http/1.1 sni=secret-violated.example.invalid host=secret-violated.example.invalid method=GET path=/ location=header match_form=raw guest_dst=140.82.121.5:443 http2_stream_id=\n","e":null,"id":null,"s":"system","t":"2026-12-15T22:12:31.490Z"}'
TIE_INSPECT_OK='{"status":"Running","config":{"labels":{},"network":{"policy":{"default_egress":"deny","rules":[]},"secrets":{"secrets":[{"allowed_hosts":[{"exact":"api.anthropic.com"}],"env_var":"CCTOK"}],"violation_action":"block-and-log"}}}}'
# The same cage, but inspect names no secrets: doctor cannot tell, so it must
# keep the cautious label.
TIE_INSPECT_NOSECRETS='{"status":"Running","config":{"labels":{},"network":{"policy":{"default_egress":"deny","rules":[]}}}}'
mk_tie_stub() {  # DIR INSPECT_JSON
  mkdir -p "$1"
  cat > "$1/msb" <<STUB
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "msb 0.8.5-stub"; exit 0 ;;
  logs) cat <<'LOG'
${TIE_LOG_JSON}
LOG
    exit 0 ;;
  inspect) echo '$2'; exit 0 ;;
esac
exit 1
STUB
  chmod +x "$1/msb"
}
mk_tie_stub "${DV_TMP}/tie-stub" "$TIE_INSPECT_OK"
mk_tie_stub "${DV_TMP}/tie-nosecrets-stub" "$TIE_INSPECT_NOSECRETS"

T0_OUT=$(PATH="${DV_TMP}/tie-stub:$PATH" bash -c "source '$MSB_LIB'; _msb_secret_violations_from_trace_log 'dv-cage'")
if [[ "$T0_OUT" == $'api.anthropic.com\tCCTOK\nsecret-violated.example.invalid\tCCTOK' ]]; then
  pass "T0: the miner pairs each blocked host with its secret"
else
  fail "T0: the miner pairs each blocked host with its secret" "got: '$T0_OUT'"
fi

T1_OUT=$(PATH="${DV_TMP}/tie-stub:$PATH" bash -c "
  source '$MSB_LIB'
  source '$DOCTOR_RC'
  _doctor_format_posture_probe 'dv-cage' ''
")
# The clause that carries the exfil label, alone (clauses are '; '-separated).
T1_EXFIL_CLAUSE=$(tr ';' '\n' <<<"$T1_OUT" | grep 'SECRET-VIOLATION' || true)
T1_TIE_CLAUSE=$(tr ';' '\n' <<<"$T1_OUT" | grep 'SECRET-HOST-TIE' || true)
if [[ "$T1_EXFIL_CLAUSE" != *"api.anthropic.com"* ]]; then
  pass "T1a: the allowed host is NOT in the exfil-labelled SECRET-VIOLATION clause"
else
  fail "T1a: the allowed host is NOT in the exfil-labelled SECRET-VIOLATION clause" "got: $T1_EXFIL_CLAUSE"
fi
if [[ "$T1_TIE_CLAUSE" == *"api.anthropic.com"* && "$T1_TIE_CLAUSE" == *"CCTOK"* && "$T1_TIE_CLAUSE" == *"2311"* \
   && "$T1_TIE_CLAUSE" != *"secret-violated.example.invalid"* ]]; then
  pass "T1b: a separate clause names the allowed host, its secret and microsandbox#2311"
else
  fail "T1b: a separate clause names the allowed host, its secret and microsandbox#2311" "got: $T1_TIE_CLAUSE"
fi
if [[ "$T1_TIE_CLAUSE" == *"cage.yaml.template"* ]]; then
  pass "T1c: the clause points at the mitigation line in the shipped config template"
else
  fail "T1c: the clause points at the mitigation line in the shipped config template" "got: $T1_TIE_CLAUSE"
fi
if [[ "$T1_EXFIL_CLAUSE" == *"secret-violated.example.invalid"* && "$T1_EXFIL_CLAUSE" == *"exfil"* ]]; then
  pass "T1d: a block toward a host NOT on the secret's list keeps the exfil label"
else
  fail "T1d: a block toward a host NOT on the secret's list keeps the exfil label" "got: $T1_EXFIL_CLAUSE"
fi
if [[ "$T1_OUT" == WARN* && "$T1_OUT" != *"api.anthropic.com:tcp:443"* ]]; then
  pass "T1e: still a WARN, and no network.allow line is suggested for the tie-lapse host"
else
  fail "T1e: still a WARN, and no network.allow line is suggested for the tie-lapse host" "got: $T1_OUT"
fi
if ! grep -qi 'bun' "$DOCTOR_RC" "$MSB_LIB"; then
  pass "T1f: rc names no runtime in this code; the mitigation lives in the template (seam test)"
else
  fail "T1f: rc names no runtime in this code; the mitigation lives in the template (seam test)" "$(grep -ni 'bun' "$DOCTOR_RC" "$MSB_LIB" | head -3)"
fi

T2_OUT=$(PATH="${DV_TMP}/tie-nosecrets-stub:$PATH" bash -c "
  source '$MSB_LIB'
  source '$DOCTOR_RC'
  _doctor_format_posture_probe 'dv-cage' ''
")
T2_EXFIL_CLAUSE=$(tr ';' '\n' <<<"$T2_OUT" | grep 'SECRET-VIOLATION' || true)
if [[ "$T2_EXFIL_CLAUSE" == *"api.anthropic.com"* && "$T2_OUT" != *"SECRET-HOST-TIE"* ]]; then
  pass "T2: when inspect names no allow list for the secret, the cautious label stays (fail closed)"
else
  fail "T2: when inspect names no allow list for the secret, the cautious label stays (fail closed)" "got: $T2_OUT"
fi

echo ""

# ---------------------------------------------------------------------------
# R1 RETIRED with `rc reload` (rip-cage-ely4.10 / ADR-031 D3).
#
# It asserted that `rc reload --dry-run` prints the DNS-denied fix-hint and the
# secret-violation WARNING as two SEPARATE things, never folding the second into
# an allowlist suggestion -- following an allowlist hint for a
# secret-violation host converts a caught exfil attempt into an allowed one.
#
# That property is not lost and did not move to `rc up`: ADR-031 D3 names
# `rc doctor` as the verb that mines the trace log, and the D1 block above
# asserts the same disambiguation against the doctor posture probe, including
# the never-suggest-allowlist half (D1d). `rc up` deliberately carries no
# copy -- a second miner would be a second thing to keep honest.
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# L1-L5 (rip-cage-xnoq): a log msb cannot read is not a log with no denials.
# ---------------------------------------------------------------------------
echo "-- L: an unreadable trace log against an empty one --"
# FAIL_ON: which `msb logs` call fails (1-based, counted in DIR/n), "all" or "none".
mk_logs_stub() {  # DIR FAIL_ON LOGTEXT
  mkdir -p "$1"
  printf '%s\n' "$3" > "$1/log"
  printf '%s\n' "$2" > "$1/fail_on"
  cat > "$1/msb" <<'STUB'
#!/usr/bin/env bash
d="$(dirname "$0")"
case "${1:-}" in
  --version) echo "msb 0.8.5-stub"; exit 0 ;;
  logs)
    n=$(( $(cat "$d/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$d/n"
    cat "$d/log"
    f="$(cat "$d/fail_on")"
    [[ "$f" == all || "$f" == "$n" ]] && exit 1
    exit 0 ;;
  inspect)
    echo '{"status":"Running","config":{"labels":{},"network":{"policy":{"default_egress":"deny","rules":[]}}}}'
    exit 0 ;;
esac
exit 1
STUB
  chmod +x "$1/msb"
}
# Called as doctor calls it: a command substitution under rc's strict mode.
logs_probe() {  # DIR
  PATH="$1:$PATH" bash -c '
    set -euo pipefail
    source "$1"
    source "$2"
    _out=$(_doctor_format_posture_probe dv-cage)
    echo "$_out"
  ' _ "$MSB_LIB" "$DOCTOR_RC" 2>&1
}
for miner in _msb_denied_domains_from_trace_log _msb_secret_violations_from_trace_log; do
  for mode in all:fail none:ok; do
    L_DIR="${DV_TMP}/l1-${miner}-${mode%:*}"
    mk_logs_stub "$L_DIR" "${mode%:*}" ""
    # No pipefail here: the miner's status must not depend on the caller's.
    L_RC=0
    L_OUT=$(PATH="${L_DIR}:$PATH" bash -c "source '$MSB_LIB'; $miner 'dv-cage'") || L_RC=$?
    if [[ -z "$L_OUT" ]] && { [[ "${mode#*:}" == fail && "$L_RC" -ne 0 ]] || [[ "${mode#*:}" == ok && "$L_RC" -eq 0 ]]; }; then
      pass "L1: ${miner}, logs ${mode#*:} and no match: empty, status ${L_RC}"
    else
      fail "L1: ${miner}, logs ${mode#*:} and no match" "rc=$L_RC out='$L_OUT'"
    fi
  done
done

mk_logs_stub "${DV_TMP}/l2" all ""
L_RC=0; L_OUT=$(logs_probe "${DV_TMP}/l2") || L_RC=$?
if [[ "$L_RC" -eq 0 && "$L_OUT" == WARN* && "$L_OUT" == *"recently denied: unknown"*"could not read"* \
   && "$L_OUT" != *"none observed"* && "$L_OUT" == *"LOG-UNREAD"* ]]; then
  pass "L2: doctor says the log could not be read, WARN, no abort, no 'none observed'"
else
  fail "L2: doctor with an unreadable log" "rc=$L_RC out=$L_OUT"
fi

mk_logs_stub "${DV_TMP}/l3" none ""
L_RC=0; L_OUT=$(logs_probe "${DV_TMP}/l3") || L_RC=$?
if [[ "$L_RC" -eq 0 && "$L_OUT" == OK* && "$L_OUT" == *"recently denied: none observed"* && "$L_OUT" != *"LOG-UNREAD"* ]]; then
  pass "L3: an empty readable log still reads OK, none observed"
else
  fail "L3: doctor with an empty log" "rc=$L_RC out=$L_OUT"
fi

# A denial read before the failure is real and stays listed.
mk_logs_stub "${DV_TMP}/l4" all "$MIXED_LOG_JSON"
L_RC=0; L_OUT=$(logs_probe "${DV_TMP}/l4") || L_RC=$?
if [[ "$L_RC" -eq 0 && "$L_OUT" == WARN* && "$L_OUT" == *"denied-dns.example.invalid:tcp:443"* \
   && "$L_OUT" == *"SECRET-VIOLATION"* && "$L_OUT" == *"LOG-UNREAD"* ]]; then
  pass "L4: a partial read keeps what it found and says it is incomplete"
else
  fail "L4: partial read" "rc=$L_RC out=$L_OUT"
fi

# L5: each of the probe's three reads is checked on its own (2nd = strict
# hostname, 3rd = secret violations).
for nth in 2 3; do
  mk_logs_stub "${DV_TMP}/l5-$nth" "$nth" ""
  L_RC=0; L_OUT=$(logs_probe "${DV_TMP}/l5-$nth") || L_RC=$?
  if [[ "$L_RC" -eq 0 && "$L_OUT" == WARN* && "$L_OUT" == *"LOG-UNREAD"* ]]; then
    pass "L5: read #${nth} failing alone is reported"
  else
    fail "L5: read #${nth} failing alone" "rc=$L_RC out=$L_OUT"
  fi
done

echo ""
echo "=== test-denial-visibility.sh: ${FAILURES}/${TOTAL} failure(s) ==="
[[ "$FAILURES" -eq 0 ]]

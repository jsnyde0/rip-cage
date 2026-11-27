#!/usr/bin/env bash
# tests/test-doctor-strict-denial.sh -- rip-cage-vuhm: rc doctor's posture probe
# mines msb 0.7.3+'s `TCP egress denied by strict hostname policy` debug line
# into the `strict: false` hint. Host-tier: a fake msb serves a fixture trace log.
#   S1  a log with the strict-denial line: the probe names the SNI host(s) once
#       each and prints the strict: false fix line; it does not suggest a
#       network.allow entry for them
#   S2  a log without it: no such clause
#   S3  the DNS-denial hint still prints beside it (the two stay distinct)
# RC_UNDER_TEST = another rc tree (red-check against the pre-change miner).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${RC_UNDER_TEST:-${SCRIPT_DIR}/..}"
FAILURES=0; TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# Verbatim shape from the bead: the debug line, JSON-embedded (quotes escaped).
STRICT_LOG='{"d":"DEBUG microsandbox_network::engine::tcp::proxy: TCP egress denied by strict hostname policy sni=\"github.com\" dst=140.82.121.3:443\n", "s":"system", "t":"2026-09-28T00:00:00.000Z"}
{"d":"DEBUG microsandbox_network::engine::tcp::proxy: TCP egress denied by strict hostname policy sni=\"api.example.org\" dst=1.2.3.4:443\n", "s":"system", "t":"2026-09-28T00:00:01.000Z"}
{"d":"DEBUG microsandbox_network::engine::tcp::proxy: TCP egress denied by strict hostname policy sni=\"github.com\" dst=140.82.121.3:443\n", "s":"system", "t":"2026-09-28T00:00:02.000Z"}
{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=denied-dns.example.invalid\n", "s":"system", "t":"2026-09-28T00:00:03.000Z"}'
PLAIN_LOG='{"d":"DEBUG microsandbox_network::dns::forwarder: DNS query denied by network policy domain=denied-dns.example.invalid\n", "s":"system", "t":"2026-09-28T00:00:03.000Z"}'

mkstub() { # DIR LOGTEXT
  mkdir -p "$1"
  cat > "$1/msb" <<STUB
#!/usr/bin/env bash
case "\${1:-}" in
  --version) echo "msb 0.7.4-stub"; exit 0 ;;
  logs) cat <<'LOG'
$2
LOG
    exit 0 ;;
  inspect)
    echo '{"status":"Running","config":{"labels":{"rc.source.path":""},"network":{"policy":{"default_egress":"deny","rules":[]}}},"updated_at":""}'
    exit 0 ;;
esac
exit 1
STUB
  chmod +x "$1/msb"
}
probe() { # STUBDIR
  PATH="$1:$PATH" bash -c "
    source '${ROOT}/cli/lib/msb_runtime.sh'
    source '${ROOT}/cli/doctor.sh'
    _doctor_format_posture_probe 'sd-cage' ''
  " 2>&1
}

mkstub "${T}/strict" "$STRICT_LOG"
mkstub "${T}/plain" "$PLAIN_LOG"

OUT=$(probe "${T}/strict")
if grep -qF 'github.com' <<<"$OUT" && grep -qF 'api.example.org' <<<"$OUT" \
    && [[ "$(grep -o 'github\.com' <<<"$OUT" | wc -l | tr -d ' ')" -eq 1 ]] \
    && grep -qF 'strict: false' <<<"$OUT" && grep -qF 'network:' <<<"$OUT"; then
  pass "S1 names each strict-denied host once and prints the strict: false line"
else
  fail "S1" "$OUT"
fi
if ! grep -qE 'github\.com:tcp:443|api\.example\.org:tcp:443' <<<"$OUT"; then
  pass "S1b no network.allow suggestion for the strict-denied hosts"
else
  fail "S1b" "$OUT"
fi
if grep -qF 'denied-dns.example.invalid' <<<"$OUT" && grep -qF 'denied-dns.example.invalid:tcp:443' <<<"$OUT"; then
  pass "S3 the DNS-denial allow hint still prints beside it"
else
  fail "S3" "$OUT"
fi

OUT=$(probe "${T}/plain")
if ! grep -qiE 'strict' <<<"$OUT"; then
  pass "S2 no strict clause when the log has no strict denial"
else
  fail "S2" "$OUT"
fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All ${TOTAL} checks passed"; exit 0; fi
echo "${FAILURES} of ${TOTAL} checks FAILED"; exit 1

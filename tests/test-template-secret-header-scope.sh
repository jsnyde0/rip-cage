#!/usr/bin/env bash
set -uo pipefail

# tests/test-template-secret-header-scope.sh -- host-tier pin for rip-cage-2a7t.
# msb substitutes a secret into EVERY header sent to an allowed host unless the
# binding names its header(s) in substitution.header_fields (upstream
# docs/sandboxes/secrets.mdx: "an empty list permits every header"). A host
# that echoes a header value then hands the real token to the guest
# (switch-desk sd-0h17, GitHub error text). Every secrets entry the shipped
# template carries -- live or commented -- must scope substitution to the
# header its tool sends.
#
#   (a) the live secrets map, parsed: every entry has headers: true, a
#       non-empty header_fields, and query/body not on
#   (b) every entry in the secrets block, commented ones included, carries a
#       non-empty header_fields line before the next entry starts
#   (c) self-check: (b)'s scanner fails on a template copy with one
#       header_fields line removed

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE="${SCRIPT_DIR}/../share/rip-cage/cage.yaml.template"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# (b)'s scanner. Reads a template on stdin; prints one line per secrets entry
# (live "  NAME:" or commented "  # NAME:") that lacks a non-empty
# header_fields line before the next entry or the end of the secrets block.
_unscoped_entries() {
  awk '
    function close_entry() { if (name != "" && !scoped) print name; name = ""; scoped = 0 }
    /^secrets:/ { inblock = 1; next }
    inblock && /^[a-z]/ { close_entry(); inblock = 0 }
    !inblock { next }
    /^  (# )?[A-Z][A-Z0-9_]*:[[:space:]]*$/ {
      close_entry(); name = $0; sub(/^  (# )?/, "", name); sub(/:.*/, "", name); next
    }
    /header_fields:[[:space:]]*\[[[:space:]]*"[^"]+"/ { if (name != "") scoped = 1 }
    END { close_entry() }
  '
}

# (a) live entries, parsed.
if command -v yq >/dev/null 2>&1; then
  names=$(yq -r '.secrets | keys | .[]' "$TEMPLATE")
  [[ -n "$names" ]] || fail "(a) the template's secrets map is empty"
  for n in $names; do
    h=$(yq -r ".secrets.${n}.substitution.headers" "$TEMPLATE")
    nf=$(yq -r ".secrets.${n}.substitution.header_fields // [] | length" "$TEMPLATE")
    q=$(yq -r ".secrets.${n}.substitution.query" "$TEMPLATE")
    b=$(yq -r ".secrets.${n}.substitution.body" "$TEMPLATE")
    if [[ "$h" == "true" && "$nf" -gt 0 && "$q" != "true" && "$b" != "true" ]]; then
      pass "(a) live secret ${n}: headers on, ${nf} header field(s), query/body off"
    else
      fail "(a) live secret ${n}: headers=${h} header_fields=${nf} query=${q} body=${b} (want true, >0, not true, not true)"
    fi
  done
else
  echo "SKIP: (a) yq not on PATH"
fi

# (b) every entry, commented ones included.
entries=$(awk '/^secrets:/{i=1;next} i&&/^[a-z]/{i=0} i&&/^  (# )?[A-Z][A-Z0-9_]*:[[:space:]]*$/' "$TEMPLATE" | wc -l)
unscoped=$(_unscoped_entries < "$TEMPLATE")
if [[ "$entries" -ge 3 && -z "$unscoped" ]]; then
  pass "(b) all ${entries} secrets entries (live and commented) carry a header_fields scope"
else
  fail "(b) entries=${entries} (want >=3); unscoped: ${unscoped:-none}"
fi

# (d) the violation mode is pinned (rip-cage-rsh9.11), (e) the metrics host that
# accepts posts under anyone's key is off the list and Claude Code is told not
# to try it (rip-cage-rsh9.6). Whole-line matches: a commented line is no pin.
if grep -qx 'secret_violation_action: block-and-log' "$TEMPLATE"; then
  pass "(d) template pins secret_violation_action: block-and-log"
else
  fail "(d) template does not pin secret_violation_action: block-and-log"
fi
if grep -qE '^[^#]*datadoghq' "$TEMPLATE"; then
  fail "(e) template allows a datadoghq host"
elif ! grep -qx '  DISABLE_TELEMETRY: "1"' "$TEMPLATE"; then
  fail "(e) template does not set DISABLE_TELEMETRY"
else
  pass "(e) no datadoghq host, and DISABLE_TELEMETRY is set"
fi

# (c) the scanner is red-capable.
first_hf=$(grep -n 'header_fields:' "$TEMPLATE" | head -1 | cut -d: -f1)
if [[ -n "$first_hf" ]] && [[ -n "$(sed "${first_hf}d" "$TEMPLATE" | _unscoped_entries)" ]]; then
  pass "(c) scanner flags an entry once its header_fields line is removed"
else
  fail "(c) scanner did not flag a template copy with a header_fields line removed"
fi

if [[ "$FAILURES" -gt 0 ]]; then
  echo "${FAILURES} failure(s)"
  exit 1
fi
echo "all passed"

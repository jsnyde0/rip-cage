#!/usr/bin/env bash
# tests/test-base-image-tool-allowlist.sh -- the base image installs, and the
# floor's scripts run, only tools on the reviewed list tests/base-image-tool-allowlist
# (rip-cage-0xm8.3, ADR-005 D12).
#
# tests/test-floor-names-no-agent.sh catches five known agent and multiplexer
# names; this one catches a tool nobody thought of. tests/base-image-tool-names.py
# reads the names out of cage/Dockerfile, the shell scripts in cage/init,
# cage/floor and cage/boot, and cage/agent/settings.json.
#
#   F1 every name found is on the list, in a tier that allows it there.
#   F2 every list line is well formed: tier, names, reason; no name twice.
#   F3 every listed name is still found.
#   S* self-checks: a tool planted in a copy of the tree is reported by name.
#
# Host-only: python3 and awk; no docker, no msb.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ALLOW="${SCRIPT_DIR}/base-image-tool-allowlist"
FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; }

echo "=== test-base-image-tool-allowlist.sh ==="

T=$(mktemp -d /tmp/rc-tool-allow-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

_names() { python3 "${SCRIPT_DIR}/base-image-tool-names.py" "$1"; }

# _unlisted NAMES -> one "<name> (<where>)" per found name the list does not allow
# there. A floor tool may be used anywhere; default and run tools only as such.
_unlisted() {
  awk -F'\t' '
    FILENAME == ARGV[1] { ok[$1 "\t" $2] = 1; next }
    !(("floor\t" $2) in ok) && !(($1 "\t" $2) in ok) {
      what = $1 == "run" ? "run by" : "installed at"
      print "    " $2 " -- " what " " $3
    }' "$T/entries" "$1" | sort -u
}

# The list as "<tier><TAB><name>" lines; malformed lines go to $T/bad.
: > "$T/bad"
awk -v bad="$T/bad" '
  /^[[:space:]]*(#|$)/ { next }
  {
    at = index($0, " :: ")
    n = split(substr($0, 1, at ? at - 1 : 0), w, /[[:space:]]+/)
    if (!at || n < 2 || w[1] !~ /^(floor|default|run)$/ || substr($0, at + 4) !~ /[^[:space:]]/) {
      print "    line " NR ": " $0 > bad; next
    }
    for (i = 2; i <= n; i++) {
      if (seen[w[i]]++) print "    line " NR ": " w[i] " is listed twice" > bad
      print w[1] "\t" w[i]
    }
  }' "$ALLOW" > "$T/entries"

if ! _names "$REPO_ROOT" > "$T/names" || ! grep -q '^floor' "$T/names" \
   || ! grep -q '^default' "$T/names" || ! grep -q '^run' "$T/names"; then
  fail "the tool names can be read" "see the error above; a kind with no names means the reader is broken"
  echo "--- Results: ${FAILURES} failure(s) ---"; exit 1
fi

# F1
_out=$(_unlisted "$T/names")
if [[ -z "$_out" ]]; then
  pass "F1 every tool the base image installs or runs is on the reviewed list ($(cut -f2 "$T/names" | sort -u | wc -l | tr -d ' ') names)"
else
  fail "F1 tools not on the reviewed list" "put each in a recipe under examples/, or review it into tests/base-image-tool-allowlist:"$'\n'"$_out"
fi

# F2
if [[ ! -s "$T/bad" ]]; then
  pass "F2 every list line has a tier, names and a reason, and no name twice"
else
  fail "F2 malformed lines in tests/base-image-tool-allowlist" $'\n'"$(cat "$T/bad")"
fi

# F3: found under its own tier; a floor tool also counts when only a script runs it.
_stale=$(awk -F'\t' '
  FILENAME == ARGV[1] { hit[$1 "\t" $2] = 1; next }
  !($0 in hit) { print "    " $1 " " $2 }' "$T/names" "$T/entries")
if [[ -z "$_stale" ]]; then
  pass "F3 every listed tool is still used where the list says"
else
  fail "F3 stale names in tests/base-image-tool-allowlist (delete them)" $'\n'"$_stale"
fi

# _plant LABEL WANT FILE AWK -- rewrite FILE in a copy of cage/ with the awk
# program AWK; the check must then report WANT.
_plant() {
  local label="$1" want="$2" file="$3" prog="$4" got
  rm -rf "$T/tree"
  mkdir "$T/tree"
  cp -R "${REPO_ROOT}/cage" "$T/tree/cage"
  awk "$prog" "${REPO_ROOT}/${file}" > "$T/tree/${file}"
  if cmp -s "${REPO_ROOT}/${file}" "$T/tree/${file}"; then
    fail "$label" "the plant changed nothing in ${file}"; return
  fi
  if ! _names "$T/tree" > "$T/planted"; then
    fail "$label" "the planted tree could not be read"; return
  fi
  got=$(_unlisted "$T/planted")
  if grep -qF "    ${want} -- " <<<"$got"; then
    pass "$label"
  else
    fail "$label" "wanted '${want}' reported, got: ${got:-nothing}"
  fi
}

DF=cage/Dockerfile
_plant "S1 an apt package added at the end of the Dockerfile is caught" jq-extra "$DF" \
  '{ print } END { print "RUN apt-get install -y jq-extra" }'
_plant "S2 an apt package added to the floor's own install list is caught" ripgrep "$DF" \
  '{ print } /^    curl git openssh-client/ { print "    ripgrep \\" }'
_plant "S3 a default-image tool installed in the floor stage is caught" wget "$DF" \
  '/^FROM floor-base AS floor$/ { print "RUN apt-get update && apt-get install -y wget" } { print }'
_plant "S4 a release download in the floor stage is caught" github.com/gastownhall/beads "$DF" \
  '/^FROM floor-base AS floor$/ { print "RUN curl -fsSL https://github.com/gastownhall/beads/releases/download/v1/bd.tgz | tar xz" } { print }'
_plant "S5 a global npm package is caught" @openai/codex "$DF" \
  '{ print } END { print "RUN npm install -g @openai/codex@1.2.3" }'
_plant "S6 a binary copied from another image is caught" ghcr.io/x/tool "$DF" \
  '{ print } END { print "COPY --from=ghcr.io/x/tool /tool /usr/local/bin/tool" }'
# shellcheck disable=SC2016  # planted text, not for this shell to expand
_plant "S7a command init runs inside \$(...) is caught" dolt cage/init/init-rip-cage.sh \
  '{ print } END { print "if true; then x=\"$(dolt version 2>/dev/null)\"; fi" }'
_plant "S8 a tool init only looks for is caught" mise cage/init/init-rip-cage.sh \
  '{ print } END { print "command -v mise >/dev/null 2>&1 && echo found" }'
_plant "S9 a tool the floor probe names by path is caught" bun cage/floor/floor-probe.sh \
  '{ print } END { print "[ -x /usr/local/bin/bun ]" }'
_plant "S10 a server command in the settings template is caught" bunx cage/agent/settings.json \
  '{ sub(/"command": "python3"/, "\"command\": \"bunx\"") } { print }'

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

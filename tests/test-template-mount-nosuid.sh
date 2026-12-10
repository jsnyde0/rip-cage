#!/usr/bin/env bash
set -uo pipefail

# tests/test-template-mount-nosuid.sh -- host-tier pin for rip-cage-azco.
# On msb 0.7.16..0.8.4 a program built in the guest onto a shared mount (bind
# or named volume) fails exec with EACCES, exit 126 (upstream
# superradcompany/microsandbox#2121, fixed by #2125, not yet released). A mount
# with nosuid makes the guest kernel skip the failing security.capability
# read, so the program runs (measured on msb 0.8.4: string row
# "SRC:DEST:nosuid" and map row `nosuid: true` both exit 0, a bare row 126).
# Every WRITABLE mount row the shipped template carries -- live or commented --
# must carry nosuid until rip-cage-t4d9 removes the workaround.
#
#   (a) the live mounts list, parsed: every string row without ro in its
#       options has nosuid there; every map row without readonly has
#       nosuid: true
#   (b) every commented string mount row: ro, or nosuid
#   (c) every line carrying nosuid names #2121 and rip-cage-t4d9, so a reader
#       knows it is temporary
#   (d) self-check: (a) fails on a template copy with nosuid stripped from
#       the /workspace row, and on one with it stripped from a named volume

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE="${SCRIPT_DIR}/../share/rip-cage/cage.yaml.template"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# (a)'s check. Prints one line per writable live mount row lacking nosuid,
# then "count=<writable rows>" last. Non-zero when the file does not parse.
_writable_without_nosuid() {
  local _json
  _json=$(yq -o=json '.mounts // []' "$1") || return 1
  printf '%s\n' "$_json" | jq -r '
    [ .[] | if type == "string" then
        (split(":") as $f | ($f[2] // "" | split(","))) as $o
        | select(($o | index("ro")) == null)
        | {row: ., ok: (($o | index("nosuid")) != null)}
      else
        select((.readonly // false) == false)
        | {row: ((.named // .bind // "?") + " -> " + (.target // "?")), ok: (.nosuid == true)}
      end ] as $w
    | ($w[] | select(.ok | not) | .row), "count=\($w | length)"
  '
}

# (a) live rows.
out=$(_writable_without_nosuid "$TEMPLATE") || { fail "(a) the template does not parse"; out="count=0"; }
count=${out##*count=}
missing=$(printf '%s\n' "$out" | grep -v '^count=')
if [[ "$count" -ge 6 && -z "$missing" ]]; then
  pass "(a) all ${count} writable live mount rows carry nosuid"
else
  fail "(a) writable rows=${count} (want >=6); without nosuid: ${missing:-none}"
fi

# (b) commented string mount rows.
bad_commented=$(grep -E '^[[:space:]]*#[[:space:]]*- "[^"]*:/[^"]*"' "$TEMPLATE" \
  | grep -vE ':(ro|nosuid)(,[^"]*)?"|:[^":]*,(ro|nosuid)[,"]' || true)
if [[ -z "$bad_commented" ]]; then
  pass "(b) every commented mount row is ro or carries nosuid"
else
  fail "(b) commented writable rows without nosuid: ${bad_commented}"
fi

# (c) the pointer on every nosuid line.
nosuid_lines=$(grep -cE 'nosuid' <(grep -vE '^[[:space:]]*#' "$TEMPLATE"))
unpointed=$(grep -vE '^[[:space:]]*#' "$TEMPLATE" | grep -E 'nosuid' | grep -vE '#2121.*rip-cage-t4d9|rip-cage-t4d9.*#2121' || true)
if [[ "$nosuid_lines" -ge 6 && -z "$unpointed" ]]; then
  pass "(c) all ${nosuid_lines} live nosuid lines name #2121 and rip-cage-t4d9"
else
  fail "(c) live nosuid lines=${nosuid_lines} (want >=6); without the pointer: ${unpointed:-none}"
fi

# (d) self-check on mutated copies.
T=$(mktemp -d) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT
sed -E 's#(:/workspace):nosuid"#\1"#' "$TEMPLATE" > "$T/ws.yaml"
sed -E '0,/^    nosuid: true/{/^    nosuid: true/d}' "$TEMPLATE" > "$T/vol.yaml"
for _m in ws vol; do
  if cmp -s "$TEMPLATE" "$T/${_m}.yaml"; then
    fail "(d) mutation ${_m} changed nothing -- the template row shape moved"
    continue
  fi
  o=$(_writable_without_nosuid "$T/${_m}.yaml")
  if printf '%s\n' "$o" | grep -qv '^count='; then
    pass "(d) (a) catches nosuid stripped (${_m}): $(printf '%s\n' "$o" | grep -v '^count=' | head -1)"
  else
    fail "(d) (a) missed nosuid stripped (${_m})"
  fi
done

echo ""
if [[ $FAILURES -eq 0 ]]; then echo "All checks passed."; exit 0; fi
echo "${FAILURES} check(s) failed."; exit 1

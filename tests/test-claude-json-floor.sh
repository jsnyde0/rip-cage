#!/usr/bin/env bash
set -uo pipefail

# tests/test-claude-json-floor.sh -- host-tier proof for rip-cage-p4ss.8
# (ADR-027 D5 floor row: the guest never sees the host ~/.claude.json).
#
#   F1  the shipped protected-paths list carries a .claude.json entry
#   F2  a config mounting <home>/.claude.json directly is refused, naming it
#   F3  a mount of a tree holding .claude.json covers it
#   F4  an operator list copy lacking a shipped entry gets a notice naming it
#   F5  an operator copy equal to the shipped list gets no notice
#   F6  the shipped template carries no .claude.json mount line
#
# Sources cli/lib/protected_paths.sh directly; no docker, no msb. The fixture
# .claude.json holds a planted marker only -- never the host's real file.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

T=$(mktemp -d /tmp/rc-cj-floor-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$T"' EXIT

SHIPPED="${REPO_ROOT}/share/rip-cage/protected-paths"
SCRIPT_DIR="$REPO_ROOT"   # _protected_paths_resolve locates the shipped list from here
export RC_PROTECTED_PATHS="$SHIPPED"
export RC_PROTECTED_SCAN_DEPTH=3
export HOME="${T}/home"
mkdir -p "$HOME/.cache" "$HOME/tree"
printf '{"MARKER_KEY_p4ss8":"x"}\n' > "$HOME/.claude.json"
printf '{"MARKER_KEY_p4ss8":"x"}\n' > "$HOME/tree/.claude.json"
# shellcheck source=cli/lib/protected_paths.sh
source "${REPO_ROOT}/cli/lib/protected_paths.sh"

conf() { printf 'image: rip-cage:latest\nmounts:\n%s\n' "$2" > "$1"; }
run() {  # as rc up: parse the rows once (a parse refusal stops there), then enforce
  local _r
  _out=""; _r=$(_protected_paths_conf_bind_mounts "$1" 2>"$T/err"); _rc=$?
  if [[ $_rc -eq 0 ]]; then _out=$(_protected_paths_enforce "$1" "$_r" "" 2>"$T/err"); _rc=$?; fi
  _err=$(cat "$T/err")
}

# F1
if grep -qxF '.claude.json' "$SHIPPED"; then pass "F1 shipped list has .claude.json"
else fail "F1 shipped list lacks .claude.json"; fi

# F2
_cj="$HOME/.claude.json"; _mode=ro   # joined below, so no literal mount-line text sits in this file
conf "$T/direct.yaml" "  - \"${_cj}:/home/agent/.claude.json:${_mode}\""
run "$T/direct.yaml"
if [[ $_rc -ne 0 && "$_err" == *".claude.json"* ]]; then pass "F2 direct mount refused, names .claude.json"
else fail "F2 direct mount not refused (rc $_rc, err: $_err)"; fi

# F3
conf "$T/tree.yaml" "  - \"$HOME/tree:/w:ro\""
run "$T/tree.yaml"
if [[ $_rc -eq 0 && "$_out" == *"/w/.claude.json"* ]]; then pass "F3 in-tree .claude.json covered"
else fail "F3 in-tree .claude.json not covered (rc $_rc, out: $_out, err: $_err)"; fi

# F4
grep -vxF '.claude.json' "$SHIPPED" > "$T/old-list"
export RC_PROTECTED_PATHS="$T/old-list"
conf "$T/ok.yaml" "  - \"$HOME/tree:/w:ro\""
run "$T/ok.yaml"
if [[ "$_err" == *".claude.json"* && "$_err" == *"lacks"* ]]; then pass "F4 missing-entry notice names .claude.json"
else fail "F4 no notice for operator copy lacking .claude.json (err: $_err)"; fi

# F5
export RC_PROTECTED_PATHS="$T/same-list"
cp "$SHIPPED" "$T/same-list"
run "$T/ok.yaml"
if [[ "$_err" != *"lacks"* ]]; then pass "F5 no notice for a complete operator copy"
else fail "F5 notice for a complete copy (err: $_err)"; fi

# F6
if ! grep -q '\.claude\.json' <<<"$(grep -v '^[[:space:]]*#' "${REPO_ROOT}/share/rip-cage/cage.yaml.template")"; then
  pass "F6 template has no .claude.json mount"
else fail "F6 template still mounts .claude.json"; fi


# F7: a single-file source that is a SYMLINK to the protected file (QA F1)
export RC_PROTECTED_PATHS="$SHIPPED"
ln -s "$HOME/.claude.json" "$T/link-file"
conf "$T/symfile.yaml" "  - \"$T/link-file:/opt/cj.json:ro\""
run "$T/symfile.yaml"
if [[ $_rc -ne 0 && "$_err" == *".claude.json"* ]]; then pass "F7 symlinked file source refused"
else fail "F7 symlinked file source not refused (rc $_rc, err: $_err)"; fi

# F8: an alias-named link (~/.CLAUDE.JSON -> .claude.json), relative target
ln -s ".claude.json" "$HOME/.ALIAS-LINK"
conf "$T/alias.yaml" "  - \"$HOME/.ALIAS-LINK:/opt/cj.json:ro\""
run "$T/alias.yaml"
if [[ $_rc -ne 0 && "$_err" == *".claude.json"* ]]; then pass "F8 alias-named link refused"
else fail "F8 alias-named link not refused (rc $_rc, err: $_err)"; fi

# F9: a case variant names the same file on a case-insensitive volume (QA F6)
printf 'x\n' > "$HOME/.Claude.JSON"
conf "$T/case.yaml" "  - \"$HOME/.Claude.JSON:/opt/cj.json:ro\""
run "$T/case.yaml"
if [[ $_rc -ne 0 && "$_err" == *".claude.json"* ]]; then pass "F9 case-variant direct source refused"
else fail "F9 case-variant direct source not refused (rc $_rc, err: $_err)"; fi
mkdir -p "$T/ctree"; printf 'x\n' > "$T/ctree/.CLAUDE.json"
conf "$T/ctree.yaml" "  - \"$T/ctree:/w:ro\""
run "$T/ctree.yaml"
if [[ $_rc -eq 0 && "$_out" == *"/w/.CLAUDE.json"* ]]; then pass "F9b case-variant in-tree covered"
else fail "F9b case-variant in-tree not covered (rc $_rc, out: $_out, err: $_err)"; fi

[[ $FAILURES -eq 0 ]] || { echo "$FAILURES failure(s)"; exit 1; }

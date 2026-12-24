#!/usr/bin/env bash
# tests/test-dcg-recipe-packs.sh -- rip-cage-rsh9.10: the dcg recipe config
# (examples/dcg/config.toml) denies the destructive shapes core alone lets
# through, and keeps routine git work allowed.
#
#   S1-S4 structural (always run): packs enabled, branch -D policy rule,
#         custom_paths names the path the Dockerfile.snippet COPYs the rule
#         file to, the rule file exists in the recipe
#   B1    control: a core-only config allows git branch -D, find -delete and
#         rsync --delete (the gap the bead measured)
#   B2    the recipe config denies those three
#   B3    the recipe config allows rebase, commit --amend, cherry-pick,
#         branch -d, plain rsync, find without -delete
#
# B* need a dcg binary at the recipe's pin (read from Dockerfile.snippet):
# RC_DCG_BIN, else `dcg` on PATH. Otherwise they SKIP with a visible line (CI
# has no dcg; newer dcg such as 0.15.3 ships different core rules, so its
# verdicts do not measure this config).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECIPE="${SCRIPT_DIR}/../examples/dcg"
CFG="${RECIPE}/config.toml"
FAILURES=0
TOTAL=0

pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

# S1
for p in core remote.rsync system.disk system.permissions; do
  if grep -q "\"$p\"" <<<"$(grep -E '^enabled *=' "$CFG")"; then
    pass "S1 config enables pack $p"
  else
    fail "S1 config does not enable pack $p" "$(grep -E '^enabled' "$CFG")"
  fi
done
if grep -q '"strict_git"' <<<"$(grep -E '^enabled *=' "$CFG")"; then
  fail "S1b strict_git is enabled" "it denies rebase/amend/cherry-pick"
else
  pass "S1b strict_git stays off"
fi

# S2
if grep -qE '^"core\.git:branch-force-delete" *= *"deny"' "$CFG"; then
  pass "S2 policy denies core.git:branch-force-delete"
else
  fail "S2 branch-force-delete deny rule missing"
fi

# S3
custom="$(sed -n 's/^custom_paths *= *\["\([^"]*\)"\]/\1/p' "$CFG")"
if [ -n "$custom" ] && grep -q "^COPY rip-cage-extra-rules.yaml ${custom}\$" "${RECIPE}/Dockerfile.snippet"; then
  pass "S3 custom_paths ($custom) is where Dockerfile.snippet COPYs the rule file"
else
  fail "S3 custom_paths and the snippet COPY disagree" "custom=$custom"
fi

# S4
if [ -f "${RECIPE}/rip-cage-extra-rules.yaml" ]; then
  pass "S4 rule file is in the recipe"
else
  fail "S4 examples/dcg/rip-cage-extra-rules.yaml missing"
fi

DCG="${RC_DCG_BIN:-$(command -v dcg 2>/dev/null || true)}"
PIN="$(sed -n 's/.*pinned to v\([0-9.]*\).*/\1/p' "${RECIPE}/Dockerfile.snippet" | head -1)"
DCG_VER=""
[ -n "$DCG" ] && [ -x "$DCG" ] && DCG_VER="$("$DCG" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
if [ -z "$DCG_VER" ]; then
  echo "SKIP (no dcg binary): B1-B3 need RC_DCG_BIN or dcg on PATH at the recipe pin v${PIN}"
elif [ "$DCG_VER" != "$PIN" ]; then
  echo "SKIP (dcg ${DCG_VER} is not the recipe pin v${PIN}; rules differ across versions): B1-B3"
else
  T="$(mktemp -d)"
  trap 'rm -rf "$T"' EXIT
  sed "s#^custom_paths *=.*#custom_paths = [\"${RECIPE}/rip-cage-extra-rules.yaml\"]#" "$CFG" >"$T/recipe.toml"
  printf '[packs]\nenabled = ["core"]\n' >"$T/core.toml"

  decide() { # <config> <command> -> deny|allow|ask
    local d
    d="$(cd "$T" && jq -nc --arg c "$2" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | DCG_CONFIG="$1" "$DCG" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)"
    echo "${d:-allow}"
  }

  gap=("git branch -D main" "find build -delete" "rsync -a --delete src/ dst/")
  for c in "${gap[@]}"; do
    d="$(decide "$T/core.toml" "$c")"
    if [ "$d" = allow ]; then pass "B1 control: core-only allows '$c'"; else fail "B1 control: core-only already ${d}s '$c'"; fi
    d="$(decide "$T/recipe.toml" "$c")"
    if [ "$d" = deny ]; then pass "B2 recipe denies '$c'"; else fail "B2 recipe does not deny '$c'" "$d"; fi
  done

  for c in "git rebase main" "git commit --amend -m x" "git cherry-pick abc123" \
           "git branch -d merged" "rsync -a src/ dst/" "find . -name '*.log'" "git push origin feat"; do
    d="$(decide "$T/recipe.toml" "$c")"
    if [ "$d" = allow ]; then pass "B3 recipe allows '$c'"; else fail "B3 recipe ${d}s routine '$c'"; fi
  done
fi

echo ""
echo "$((TOTAL - FAILURES))/$TOTAL passed"
[ "$FAILURES" -eq 0 ]

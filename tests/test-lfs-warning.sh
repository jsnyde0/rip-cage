#!/usr/bin/env bash
# Tests for the LFS pointer-stub detection/warning path in `rc`.
# Pure host-side check — exercised via `rc up --dry-run` behind fake docker +
# msb (the rc dispatcher's docker/msb preflights run before the LFS check).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"
FAILURES=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# rip-cage-47gy: every `rc up` in this file runs behind fake docker + msb
# (tests/_fake-runtime-lib.sh), never the host's real binaries.
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"
_FAKE_RT=$(fake_runtime_bin)
export PATH="${_FAKE_RT}:${PATH}"
trap 'rm -rf "$_FAKE_RT"' EXIT

# LFS pointer file content (standard v1 pointer — matches real git-lfs stubs)
LFS_POINTER_CONTENT="version https://git-lfs.github.com/spec/v1
oid sha256:deadbeefcafebabe0123456789abcdef0123456789abcdef0123456789abcdef
size 42"

make_lfs_repo() {
  local dir="$1"
  mkdir -p "$dir"
  cat > "$dir/.gitattributes" <<'EOF'
*.parquet filter=lfs diff=lfs merge=lfs -text
EOF
  printf '%s\n' "$LFS_POINTER_CONTENT" > "$dir/fixture.parquet"
}

run_rc_up_dry_split() {
  # Run `rc up --dry-run` with its streams left apart, return rc's status. The
  # scratch project needs a native cage config or rc refuses before it ever
  # reaches the LFS check (ADR-031 D2).
  local dir="$1"
  local conf
  conf=$(cage_conf_for "$dir")
  RC_CAGE_CONF="$conf" "$RC" --dry-run up "$dir"
}

run_rc_up_dry() { run_rc_up_dry_split "$1" 2>&1; }

# An absent warning counts only if the same run got through the dry run.
assert_no_lfs_warning() { # DIR PASS-TEXT FAIL-TEXT
  local out status
  out=$(run_rc_up_dry "$1"); status=$?
  if [[ $status -eq 0 ]] && grep -q '^Would mount .* -> /workspace$' <<<"$out" && ! grep -q "LFS pointer stubs detected" <<<"$out"; then
    pass "$2"
  else
    fail "$3, or dry run did not complete (exit $status); output: $out"
  fi
}

# --- Test 1: LFS repo with stub file → warning fires ---
echo "=== Test 1: LFS repo with pointer stub warns ==="
TEST_DIR=$(mktemp -d)
make_lfs_repo "$TEST_DIR"
# stderr only: on stdout the warning would corrupt `--output json`.
out=$({ run_rc_up_dry_split "$TEST_DIR" >/dev/null; } 2>&1)
if grep -q "LFS pointer stubs detected" <<<"$out"; then
  pass "warning header present"
else
  fail "warning header missing; output was: $out"
fi
if grep -Eq 'git -C .* lfs pull' <<<"$out"; then
  pass "warning includes host-side command hint"
else
  fail "warning missing host-side command hint"
fi
if grep -q "fixture.parquet" <<<"$out"; then
  pass "warning lists stub path"
else
  fail "warning does not list stub path"
fi
rm -rf "$TEST_DIR"

# --- Test 2: LFS repo with materialized (large, non-stub) file → no warning ---
echo ""
echo "=== Test 2: LFS repo with materialized blob emits no warning ==="
TEST_DIR=$(mktemp -d)
mkdir -p "$TEST_DIR"
cat > "$TEST_DIR/.gitattributes" <<'EOF'
*.parquet filter=lfs diff=lfs merge=lfs -text
EOF
# Non-stub file: >200 bytes and no LFS pointer header
head -c 1024 /dev/urandom > "$TEST_DIR/fixture.parquet"
assert_no_lfs_warning "$TEST_DIR" "no warning for materialized blob" "warning fired for materialized repo"
rm -rf "$TEST_DIR"

# --- Test 3: non-LFS repo (no .gitattributes filter=lfs) → no warning ---
echo ""
echo "=== Test 3: non-LFS repo emits no warning ==="
TEST_DIR=$(mktemp -d)
mkdir -p "$TEST_DIR"
echo "hello" > "$TEST_DIR/readme.md"
assert_no_lfs_warning "$TEST_DIR" "no warning for non-LFS repo" "warning fired for non-LFS repo"
rm -rf "$TEST_DIR"

# --- Test 4: small non-LFS files in repo without filter=lfs → no false positive ---
echo ""
echo "=== Test 4: repo with small non-LFS files emits no warning ==="
TEST_DIR=$(mktemp -d)
mkdir -p "$TEST_DIR"
echo "not-an-lfs-pointer" > "$TEST_DIR/small1.txt"
echo "also-not-lfs" > "$TEST_DIR/small2.txt"
assert_no_lfs_warning "$TEST_DIR" "no false positive on small non-LFS files" "false positive on small non-LFS files"
rm -rf "$TEST_DIR"

# --- Test 5: regression — LFS gitattributes + no stubs must NOT kill rc up ---
# Regression for the silent-exit-1 bug where `find -exec grep -l` returning 1
# (no match) propagated through `pipefail` and killed `rc up` under `set -e`
# before the container was created. Symptom: `rc up` exits 1 with no output
# in any repo that declares filter=lfs but has no pointer stubs.
echo ""
echo "=== Test 5: rc up --dry-run exits 0 on LFS repo with no stubs ==="
TEST_DIR=$(mktemp -d)
mkdir -p "$TEST_DIR"
cat > "$TEST_DIR/.gitattributes" <<'EOF'
*.parquet filter=lfs diff=lfs merge=lfs -text
EOF
# Small non-stub files: must exercise the find/grep-l inner branch.
echo "not-an-lfs-pointer" > "$TEST_DIR/small1.txt"
echo "also-not-lfs" > "$TEST_DIR/small2.txt"
RC_CAGE_CONF="$(cage_conf_for "$TEST_DIR")" "$RC" --dry-run up "$TEST_DIR" >/dev/null 2>&1
rc=$?
if [[ $rc -eq 0 ]]; then
  pass "rc up --dry-run exited 0"
else
  fail "rc up --dry-run exited $rc (expected 0) — silent-exit regression"
fi
rm -rf "$TEST_DIR"

echo ""
if [[ $FAILURES -eq 0 ]]; then
  echo "All LFS warning tests passed."
  exit 0
else
  echo "FAILED: $FAILURES test(s) failed."
  exit 1
fi

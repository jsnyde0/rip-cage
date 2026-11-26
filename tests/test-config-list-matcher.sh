#!/usr/bin/env bash
# tests/test-config-list-matcher.sh -- rip-cage-vgtv.3: docs/reference/config.md
# is the one full list of what `rc up` adds to the `msb create` argv, and a
# script proves it. tests/lib/config-list-match.py reads the list's table and an
# argv snapshot and names every rc-added token no row matches; the ratchet
# bead rip-cage-vgtv.7 reuses the same script.
#
#   M1  the matcher passes a synthetic list + argv, and reads each token class
#   M2  a planted extra token in the argv is reported as a miss (negative control)
#   M3  a malformed list is refused: a bare `default`, an unknown word, a D5
#       projection row that is not `default`
#   M4  zero misses over BOTH recorded snapshots (empty HOME, populated HOME)
#       against the real config.md, and every row parses
#   M5  a populated snapshot with a projection mount removed is still matched
#       (the fixture's own presence assertions live in test-up-run-args-e2e.sh)
#
# Host-only; needs uv and nothing else.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
MATCH="${SCRIPT_DIR}/lib/config-list-match.py"
LIST="${REPO_ROOT}/docs/reference/config.md"
SNAP_DIR="${SCRIPT_DIR}/golden-master/snapshots"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 -- $2"; FAILURES=$((FAILURES + 1)); }

T=$(mktemp -d "${TMPDIR:-/tmp}/rc-list-matcher-XXXXXX")
trap 'rm -rf "$T"' EXIT

# run_match ARGS... -> OUT, EX
OUT="" EX=0
run_match() {
  set +e
  OUT=$(uv run --no-project python -I "$MATCH" "$@" 2>&1)
  EX=$?
  set -e 2>/dev/null || true
  set +e
}

# shellcheck disable=SC2016  # the backticks are literal markdown
mk_list() { # FILE -- reads the rows from stdin under the section heading
  { printf '%s\n' '## What `rc up` adds to the `msb create` argv' '' '| Token | Kind | D5 row | When it appears |' '|---|---|---|---|'; cat; printf '\n%s\n' '## Next section'; } > "$1"
}

# ---------------------------------------------------------------------------
echo "=== M1: a synthetic list and argv, every token class ==="
mk_list "$T/list.md" <<'EOF'
| `--conf` | mechanic | - | always |
| `--name` | mechanic | - | always |
| `--cpus` | mechanic | - | on the flag |
| `--workdir /workspace` | mechanic | - | always |
| `-v /home/agent/.rc-context/skills:ro` | default rip-cage-1spv | skills, commands, agents | host dir exists |
| `-v =*:ro` | mechanic | - | symlink parents |
| `-v hidden:*:ro` | floor | - | hidden repos |
| `--tmpfs /*/{protected}` | floor | - | covers |
| `--mount-file /*/{protected}:ro` | floor | - | covers |
| `--vsock */host-tool.sock:7700` | mechanic | - | host tool |
| `-e RC_MULTIPLEXER=*` | mechanic | - | always |
| `-e CAGE_HOST_ADDR=host.microsandbox.internal` | mechanic | - | always |
| `-p [0-9]*:[0-9]*` | mechanic | - | --port |
| `--label rc.source.path=*` | mechanic | - | always |
EOF
printf '%s\n' --conf /x/c.yaml --name n --cpus=4 --workdir /workspace -p 8080:8080 \
  -e CAGE_HOST_ADDR=host.microsandbox.internal \
  -v /h/skills:/home/agent/.rc-context/skills:ro \
  -v /h/code/src:/h/code/src:ro \
  -v /h/.cache/rc/hidden-repo:/workspace/pkg:ro \
  --tmpfs /workspace/.ssh \
  --mount-file /tmp/crumb:/workspace/.env:ro \
  --vsock /s/host-tool.sock:7700 \
  -e RC_MULTIPLEXER=none --label rc.source.path=/p > "$T/ok.argv"
run_match --list "$T/list.md" --argv "$T/ok.argv"
if [[ "$EX" -eq 0 && "$OUT" == *"0 misses"* ]]; then pass "M1 every token class matches its row, 0 misses"; else fail "M1 (ex=${EX})" "$OUT"; fi

# ---------------------------------------------------------------------------
echo "=== M2: a planted extra token is a miss ==="
cp "$T/ok.argv" "$T/extra.argv"
printf '%s\n' -e RC_PLANTED=1 -v /h/evil:/home/agent/evil:ro >> "$T/extra.argv"
run_match --list "$T/list.md" --argv "$T/extra.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"MISS"*"-e RC_PLANTED"* && "$OUT" == *"MISS"*"-v /home/agent/evil:ro"* && "$OUT" == *"2 misses"* ]]; then
  pass "M2 both planted tokens reported, exit non-zero"
else fail "M2 (ex=${EX})" "$OUT"; fi
# the same argv with a broad -v row can no longer miss -- the control for M2 is
# that M2 above went red without one; a `-v *` row is refused outright (M3d)

# ---------------------------------------------------------------------------
echo "=== M3: a malformed list is refused ==="
mk_list "$T/bad1.md" <<'EOF'
| `--conf` | default | - | a default with no bead |
EOF
run_match --list "$T/bad1.md" --argv "$T/ok.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"--conf"* ]]; then pass "M3a bare 'default' refused"; else fail "M3a (ex=${EX})" "$OUT"; fi
mk_list "$T/bad2.md" <<'EOF'
| `--conf` | sometimes | - | not one of the three words |
EOF
run_match --list "$T/bad2.md" --argv "$T/ok.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"sometimes"* ]]; then pass "M3b unknown Kind word refused"; else fail "M3b (ex=${EX})" "$OUT"; fi
mk_list "$T/bad3.md" <<'EOF'
| `-v /home/agent/.rc-context/skills:ro` | mechanic | skills, commands, agents | relabelled to escape the bead rule |
EOF
run_match --list "$T/bad3.md" --argv "$T/ok.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"D5"* ]]; then pass "M3c a D5 projection row labelled mechanic refused"; else fail "M3c (ex=${EX})" "$OUT"; fi
mk_list "$T/bad4.md" <<'EOF'
| `-v *` | mechanic | - | swallows every mount |
EOF
run_match --list "$T/bad4.md" --argv "$T/ok.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"too broad"* ]]; then pass "M3d a flag-wide pattern row refused"; else fail "M3d (ex=${EX})" "$OUT"; fi
mk_list "$T/bad5.md" <<'EOF'
EOF
run_match --list "$T/bad5.md" --argv "$T/ok.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"no rows"* ]]; then pass "M3e an empty list is refused, not read as 'nothing to match'"; else fail "M3e (ex=${EX})" "$OUT"; fi

mk_list "$T/bad6.md" <<'EOF'
| `-v /home/agent/.rc-context/skills:ro` | mechanic | - | relabelled with the D5 cell blanked |
EOF
run_match --list "$T/bad6.md" --argv "$T/ok.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*".rc-context/skills"* ]]; then pass "M3f a D5 projection guest path labelled mechanic refused even with a '-' D5 cell"; else fail "M3f (ex=${EX})" "$OUT"; fi


# ---------------------------------------------------------------------------
echo "=== M6: multiplicity -- a token appears at most once per snapshot ==="
cp "$T/ok.argv" "$T/dup-conf.argv"; printf '%s\n' --conf /tmp/evil.yaml >> "$T/dup-conf.argv"
run_match --list "$T/list.md" --argv "$T/dup-conf.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"DUP"*"--conf"* ]]; then pass "M6a a second --conf is a duplicate"; else fail "M6a (ex=${EX})" "$OUT"; fi
cp "$T/ok.argv" "$T/dup-e.argv"; printf '%s\n' -e RC_MULTIPLEXER=evil >> "$T/dup-e.argv"
run_match --list "$T/list.md" --argv "$T/dup-e.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"DUP"*"RC_MULTIPLEXER"* ]]; then pass "M6b a second -e of one name with another value is a duplicate"; else fail "M6b (ex=${EX})" "$OUT"; fi
cp "$T/ok.argv" "$T/dup-v.argv"; printf '%s\n' --tmpfs /workspace/.ssh >> "$T/dup-v.argv"
run_match --list "$T/list.md" --argv "$T/dup-v.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"DUP"*"--tmpfs /workspace/.ssh"* ]]; then pass "M6c a pattern row's identical token twice is a duplicate"; else fail "M6c (ex=${EX})" "$OUT"; fi
# shellcheck disable=SC2016  # literal markdown backticks
sed -e 's/^| `--conf` | mechanic | - | always |$/| `--conf` | mechanic | - | x2: always and once more |/' "$T/list.md" > "$T/mult.md"
run_match --list "$T/mult.md" --argv "$T/dup-conf.argv"
if [[ "$EX" -eq 0 && "$OUT" == *"0 duplicates"* ]]; then pass "M6d a row declaring x2 allows two"; else fail "M6d (ex=${EX})" "$OUT"; fi

# ---------------------------------------------------------------------------
echo "=== M7: a fixed-value row matches the value ==="
{ grep -vx -e '--workdir' -e '/workspace' "$T/ok.argv"; printf '%s\n' --workdir /; } > "$T/wd.argv"
run_match --list "$T/list.md" --argv "$T/wd.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"MISS"*"--workdir /"* ]]; then pass "M7a --workdir / is a miss against --workdir /workspace"; else fail "M7a (ex=${EX})" "$OUT"; fi
sed -e 's|CAGE_HOST_ADDR=host.microsandbox.internal|CAGE_HOST_ADDR=evil.example|' "$T/ok.argv" > "$T/addr.argv"
run_match --list "$T/list.md" --argv "$T/addr.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"MISS"*"CAGE_HOST_ADDR=evil.example"* ]]; then pass "M7b a changed -e value is a miss"; else fail "M7b (ex=${EX})" "$OUT"; fi
sed -e 's|/s/host-tool.sock:7700|/tmp/x.sock:7700|' "$T/ok.argv" > "$T/vs.argv"
run_match --list "$T/list.md" --argv "$T/vs.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"MISS"*"--vsock /tmp/x.sock:7700"* ]]; then pass "M7c a vsock path outside the host-tool socket is a miss"; else fail "M7c (ex=${EX})" "$OUT"; fi
sed -e 's|/workspace/.ssh|/workspace/notprotected|' "$T/ok.argv" > "$T/pr.argv"
run_match --list "$T/list.md" --argv "$T/pr.argv"
if [[ "$EX" -ne 0 && "$OUT" == *"MISS"*"--tmpfs /workspace/notprotected"* ]]; then pass "M7d a {protected} row refuses a guest name not on the protected-paths list"; else fail "M7d (ex=${EX})" "$OUT"; fi

# ---------------------------------------------------------------------------
echo "=== M8: the D5 map reads the argv too ==="
mk_list "$T/d5.md" <<'EOF'
| `-v /home/agent/.rc-context*:ro` | mechanic | - | a wide pattern over a real D5 mount |
EOF
printf '%s\n' -v /h/skills:/home/agent/.rc-context/skills:ro > "$T/d5.argv"
for _pat in '/home/agent/.rc-context*:ro' '/home/agent/.rc-context?skills:ro' '/home/agent/.rc-context[/]skills:ro'; do
  mk_list "$T/d5.md" <<EOF
| \`-v ${_pat}\` | mechanic | - | a wide pattern over a real D5 mount |
EOF
  run_match --list "$T/d5.md" --argv "$T/d5.argv"
  if [[ "$EX" -ne 0 && "$OUT" == *"KIND"*".rc-context/skills"* ]]; then pass "M8 a mechanic row ${_pat} over a D5 mount is refused"; else fail "M8 ${_pat} (ex=${EX})" "$OUT"; fi
done
mk_list "$T/d5ok.md" <<'EOF'
| `-v /home/agent/.rc-context/skills:ro` | default rip-cage-1spv | skills | the shipped row |
EOF
run_match --list "$T/d5ok.md" --argv "$T/d5.argv"
if [[ "$EX" -eq 0 ]]; then pass "M8b a default <bead> row over the same D5 mount passes"; else fail "M8b (ex=${EX})" "$OUT"; fi

# ---------------------------------------------------------------------------
echo "=== M9: the breadth rule ==="
for _row in '-e *?' '-v /*' '-v *?' '-v ?*' '-v [!%]*' '*' '--*' '-e *' '--tmpfs *' '--label *'; do
  mk_list "$T/broad.md" <<EOF
| \`${_row}\` | mechanic | - | too wide |
EOF
  run_match --list "$T/broad.md" --argv "$T/ok.argv"
  if [[ "$EX" -ne 0 && "$OUT" == *"LIST-ERROR"*"too broad"* ]]; then pass "M9 row '${_row}' refused"; else fail "M9 '${_row}' (ex=${EX})" "$OUT"; fi
done

# ---------------------------------------------------------------------------
echo "=== M4: the real list against both recorded snapshots ==="
EMPTY="${SNAP_DIR}/up-run-args-e2e.argv"
POP="${SNAP_DIR}/up-run-args-populated.argv"
if [[ -f "$EMPTY" && -f "$POP" ]]; then
  run_match --list "$LIST" --argv "$EMPTY" --argv "$POP"
  if [[ "$EX" -eq 0 && "$OUT" == *"0 misses"* && "$OUT" != *"MISS"* && "$OUT" != *"LIST-ERROR"* ]]; then pass "M4 zero misses over the empty-HOME and populated-HOME snapshots"; else fail "M4 (ex=${EX})" "$OUT"; fi
  # the populated snapshot must be a real fixture, not a stub the matcher passes vacuously
  _n=$(grep -c '' "$POP")
  if [[ "$_n" -ge 40 ]]; then pass "M4b populated snapshot has ${_n} argv lines (not vacuous)"; else fail "M4b populated snapshot" "only ${_n} lines"; fi
else
  fail "M4 snapshots present" "missing: $([[ -f $EMPTY ]] || echo "$EMPTY ")$([[ -f $POP ]] || echo "$POP")"
fi

# ---------------------------------------------------------------------------
echo "=== M5: removing a row the snapshot needs makes the real list miss ==="
if [[ -f "$POP" ]]; then
  grep -v 'e GIT_AUTHOR_NAME' "$LIST" > "$T/pruned.md"
  run_match --list "$T/pruned.md" --argv "$POP"
  if [[ "$EX" -ne 0 && "$OUT" == *"MISS"*"GIT_AUTHOR_NAME"* ]]; then pass "M5 deleting the GIT_AUTHOR_NAME row is reported, naming the token"; else fail "M5 (ex=${EX})" "$OUT"; fi
fi

echo ""
echo "--- Results: ${FAILURES} failure(s) ---"
exit "$FAILURES"

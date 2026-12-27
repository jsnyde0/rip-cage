#!/usr/bin/env bash
# The dev-tools recipe's own check, run in-cage by `rc test` (run-recipe-smokes.sh):
# each tool answers, the C compiler builds a program that runs, and python3 makes a
# virtual environment. Deleted a tool from the snippet? Delete it here too.
set -uo pipefail
FAILURES=0
n=0
check() { # NAME CMD...
  local name="$1" out
  shift
  n=$((n + 1))
  if out=$("$@" 2>&1 </dev/null); then
    echo "PASS  [$n] $name — $(head -1 <<<"$out")"
  else
    FAILURES=$((FAILURES + 1))
    echo "FAIL  [$n] $name — $(head -1 <<<"$out")"
  fi
}

for tool in uv uvx gh gcc g++ make pkg-config wget gpg; do
  check "$tool answers" "$tool" --version
done
check "xxd answers" xxd -l 1 /etc/passwd

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
printf 'int main(void) { return 0; }\n' > "$work/t.c"
check "gcc compiles a program" gcc -o "$work/t" "$work/t.c"
check "the compiled program runs" "$work/t"
check "python3 makes a virtual environment" python3 -m venv "$work/venv"

echo "=== dev-tools recipe: $((n - FAILURES)) passed, ${FAILURES} failed (of ${n}) ==="
[[ "$FAILURES" -eq 0 ]]

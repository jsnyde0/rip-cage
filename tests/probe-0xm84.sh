#!/usr/bin/env bash
# THROWAWAY probe for rip-cage-0xm8.4 (never merged). BASE is the stock image, built by the job.
#   1 bare  the stock image boots with an old config's mise volume row; rc test holds
#   2 bun   the bun recipe image builds and answers
#   3 node  rc test holds in a mise recipe cage, the recipe's smoke included
# "holds" = no FAIL line beyond test-e2e-lifecycle.sh's documented fixture exceptions.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$REPO/tests"; RC="$REPO/rc"
BASE="${1:?base image}"; MISE=rip-cage-x-probe-mise:1; BUN=rip-cage-x-probe-bun:1
source "$SCRIPT_DIR/_scratch-cage-lib.sh"
source "$SCRIPT_DIR/_cage-conf-lib.sh"
source "$SCRIPT_DIR/_mise-recipe-image-lib.sh"
eval "$(sed -n '/^_RC_TEST_KNOWN_EXCEPTIONS=/,/^CLEANUP()/p' "$SCRIPT_DIR/test-e2e-lifecycle.sh" | sed '$d')"
declare -F _rc_test_only_known_exceptions_failed >/dev/null || { echo "FAIL probe: exceptions not loaded"; exit 1; }
W=$(mktemp -d /tmp/itlive-XXXXXX)
BAD=0
ok() { if [[ "$2" == "$3" ]]; then echo "PASS $1 ($2)"; else BAD=$((BAD + 1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
up() { # NAME IMAGE HOST... ; sets C
  local n="$1" img="$2" conf rc=0; shift 2
  C=$(bash -c "source '$RC' 2>/dev/null; container_name '$W/$n'")
  scratch_cage_register "$C"
  conf=$(cage_conf_for "$W/$n" "$img" "$@")
  # The row every config written before this change carries.
  sed -i "/:\/workspace\"\$/a\\  - named: \"rc-mise-cache-$C\"\n    target: /home/agent/.local/share/mise\n    create: ensure-exists" "$conf"
  echo "--- config $n"; cat "$conf"
  RC_IMAGE="$img" RC_CAGE_CONF="$conf" "$RC" up "$W/$n" </dev/null >"$W/up.log" 2>&1 || rc=$?
  echo "--- rc up $n"; cat "$W/up.log"
  ok "$n: rc up exit" "$rc" 0
}
g() { msb exec "$C" -- zsh -lic "$1" </dev/null 2>/dev/null | tail -1 | tr -d '\r'; }
rctest() {
  local rc=0 v=no
  "$RC" test "$C" </dev/null >"$W/rctest.log" 2>&1 || rc=$?
  _rc_test_only_known_exceptions_failed "$W/rctest.log" "$rc" && v=yes
  echo "--- rc test $1: exit $rc"; grep -E '^(FAIL|SKIP)|^=== |mise:|^host-tool' "$W/rctest.log"
  ok "$1: rc test, only the documented fixture exceptions fail" "$v" yes
}

echo "##### 1 bare"
mkdir "$W/bare" && git -C "$W/bare" init -q && echo 20.18.0 >"$W/bare/.nvmrc"
up bare "$BASE"
ok "bare: the old mise volume is mounted" "$(g 'mountpoint -q ~/.local/share/mise && echo mounted')" mounted
ok "bare: agent owns ~/.local and ~/.local/share" "$(g 'stat -c %U ~/.local ~/.local/share | tr "\n" " "')" "agent agent "
ok "bare: no mise or bun" "$(g 'command -v mise bun; echo none')$(g 'command -v mise bun | wc -l')" none0
rctest bare
"$RC" destroy "$C" 2>&1 | tail -4 && scratch_cage_deregister "$C"

echo "##### 2 bun"
mkdir "$W/bimg" && { echo "FROM $BASE"; cat "$REPO/examples/bun/Dockerfile.snippet"; } >"$W/bimg/Dockerfile"
rc=0; docker build -t "$BUN" "$W/bimg" >"$W/bun.log" 2>&1 || { rc=$?; tail -20 "$W/bun.log"; }
ok "bun: image build exit" "$rc" 0
ok "bun: version and user" "$(docker run --rm --entrypoint sh "$BUN" -c 'bun --version; id -un' | tr '\n' ' ')" "1.3.14 agent "

echo "##### 3 node"
rc=0; mise_recipe_image "$BASE" "$MISE" "$W/mimg" || rc=$?
ok "node: mise recipe image build" "$rc" 0
mkdir "$W/node" && git -C "$W/node" init -q && echo 20.18.0 >"$W/node/.nvmrc"
up node "$MISE" nodejs.org mise-versions.jdx.dev
ok "node: version from .nvmrc" "$(g 'cd /workspace; node --version')" v20.18.0
rctest node
ok "node: the mise smoke ran, five checks" "$(grep -cE '^PASS +\[[0-9]+\] mise:' "$W/rctest.log")" 5
"$RC" destroy "$C" 2>&1 | tail -4 && scratch_cage_deregister "$C"

echo "=== probe: $BAD failure(s) ==="
rm -rf "$W"
[[ "$BAD" -eq 0 ]]

#!/usr/bin/env bash
# tests/test-zshrc-history-volume.sh -- HOST-ONLY test that the base image's
# ~/.zshrc (cage/agent/zshrc) writes shell history to the rc-history volume
# (rip-cage-r69f.16). The shipped config mounts that volume at /commandhistory,
# but the zshrc wrote ~/.zsh_history, which a recreate wipes.
#
# Method: source a copy of the real zshrc in an interactive `zsh -f` under a temp HOME, with
# /commandhistory rewritten to a temp path (H0 checks the rewrite happened).
#   H0  the zshrc names /commandhistory, and the copy names the temp path only
#   H1  volume mounted and writable   -> history file on the volume, and a write lands there
#   H2  no volume (the row deleted)   -> ~/.zsh_history, as before
#   H3  volume mounted, not writable  -> ~/.zsh_history, so history still works
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZSHRC="${RC_ZSHRC_UNDER_TEST:-${SCRIPT_DIR}/../cage/agent/zshrc}"

command -v zsh >/dev/null 2>&1 || { echo "SKIP: zsh not on PATH"; exit 0; }
[[ -f "$ZSHRC" ]] || { echo "FAIL: ${ZSHRC} missing"; exit 1; }

FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ -- $2}"; FAILS=$((FAILS + 1)); }

T=$(mktemp -d)
trap 'chmod -R u+w "$T"; rm -rf "$T"' EXIT
mkdir -p "$T/home"
VOL="$T/vol"
sed "s#/commandhistory#${VOL}#g" "$ZSHRC" > "$T/zshrc"

# histfile: the HISTFILE the zshrc picks, after writing one history line to it.
histfile() {
  env -i HOME="$T/home" PATH=/usr/bin:/bin TERM=xterm-256color \
    zsh -f -i -c "source '$T/zshrc' >/dev/null 2>&1; print -s -- 'echo marker-line'; fc -W; print -r -- \"\$HISTFILE\"" 2>/dev/null
}

if grep -q "^[^#]*/commandhistory" "$ZSHRC" && ! grep -q '/commandhistory' "$T/zshrc"; then
  pass "H0 the zshrc uses /commandhistory and the copy was re-pointed"
else fail "H0 no live line in the zshrc uses /commandhistory"; fi

got=$(histfile)
[[ "$got" == "$T/home/.zsh_history" ]] && pass "H2 no volume: ~/.zsh_history" || fail "H2 no volume" "got '${got}'"

mkdir "$VOL"
got=$(histfile)
if [[ "$got" == "$VOL/.zsh_history" ]] && grep -q 'marker-line' "$VOL/.zsh_history" 2>/dev/null; then
  pass "H1 volume mounted: history is written to the volume"
else fail "H1 volume mounted" "got '${got}'"; fi

if [[ "$(id -u)" -eq 0 ]]; then
  echo "NOTE H3 not run: root can write to any folder"
else
  chmod 0555 "$VOL"
  got=$(histfile)
  [[ "$got" == "$T/home/.zsh_history" ]] && pass "H3 volume not writable: falls back to ~/.zsh_history" || fail "H3 volume not writable" "got '${got}'"
fi

echo "=== test-zshrc-history-volume.sh: ${FAILS} failure(s) ==="
[[ "$FAILS" -eq 0 ]]

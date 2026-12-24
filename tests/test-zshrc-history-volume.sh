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
#
# And that init repairs a history file holding NUL bytes (rip-cage-swl8). The R cases run the
# repair call line of cage/init/init-rip-cage.sh, re-pointed to temp paths, with the function
# sourced from that file under its own `set -euo pipefail`.
#   R0  one call names both paths, after the floor probe and sysctl step, before hooks,
#       multiplexer and daemons
#   R1  NUL in the middle / at the tail -> no NUL left, every entry kept, 0600, one line said
#   R2  clean multi-line files -> same bytes, inode and mtime; nothing said
#   R3  missing file, symlink, directory -> left alone
#   R4  repair fails -> file moved to .corrupt, boot goes on
#   R5  directory not writable -> one warning, file untouched, boot goes on
#   R6  over a pty: a damaged file loses the first typed line; after the repair it runs
# shellcheck disable=SC2015  # the `A && pass || fail` idiom: pass never fails
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ZSHRC="${RC_ZSHRC_UNDER_TEST:-${SCRIPT_DIR}/../cage/agent/zshrc}"
INIT="${RC_INIT_UNDER_TEST:-${SCRIPT_DIR}/../cage/init/init-rip-cage.sh}"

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

# --- init repairs a damaged history (rip-cage-swl8) -------------------------
R="$T/repair"
RH="$R/home/.zsh_history" # stands for /home/agent/.zsh_history
RV="$R/vol/.zsh_history"  # stands for /commandhistory/.zsh_history
CALL=$(grep -E '^_rc_repair_history ' "$INIT" | sed -e "s#/home/agent#${R}/home#g" -e "s#/commandhistory#${R}/vol#g")

# line_of: the line number of the first line of init matching $1
line_of() { grep -n -m1 -E "$1" "$INIT" | cut -d: -f1; }
call_at=$(line_of '^_rc_repair_history ')
# shellcheck disable=SC2016  # the patterns match a literal "$_rc..." in init
if [[ "$CALL" == "_rc_repair_history $RH $RV" ]] \
  && ((call_at > $(line_of '^if ! /usr/local/lib/rip-cage/floor-probe.sh'))) \
  && ((call_at > $(line_of 'sysctl -w dev.tty.legacy_tiocsti'))) \
  && ((call_at < $(line_of '^_rc_run_init_hooks /'))) \
  && ((call_at < $(line_of '_rc_start_multiplexer "\$_rc'))) \
  && ((call_at < $(line_of '_rc_start_daemons "\$_rc'))); then
  pass "R0 init repairs both history paths before anything opens a shell"
else fail "R0 the repair call in init" "got '${CALL}' at line '${call_at}'"; fi

# repair [setup]: run init's repair call. OUT holds what it said; "booted" is printed only
# if `set -e` did not abort.
repair() {
  OUT=$(RC_INIT_LIB_ONLY=1 bash -c '. "$1"; eval "$2"; eval "$3"; echo booted' _ "$INIT" "${1:-:}" "${CALL:-:}" 2>&1)
}
reset_repair() {
  [[ -d "$R" ]] && chmod -R u+w "$R"
  rm -rf "$R"
  mkdir -p "$R/home" "$R/vol"
}
entries() { local i; for ((i = $1; i < $2; i++)); do printf ': %d:0;echo line %d\n' $((1766000000 + i)) "$i"; done; }
# one history entry over three lines, as zsh writes it
multiline() {
  cat <<'HIST'
: 1766000999:0;for i in 1\
do echo hi\
done
HIST
}
damage_mid() { { entries 0 20; head -c 4096 /dev/zero; entries 20 40; multiline; } >"$1"; chmod 600 "$1"; }
damage_tail() { { entries 0 40; multiline; head -c 4096 /dev/zero; } >"$1"; chmod 600 "$1"; }
nuls() { LC_ALL=C tr -cd '\000' <"$1" | wc -c | tr -d ' '; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
stamp() { stat -c '%i %y' "$1" 2>/dev/null || stat -f '%i %Fm' "$1"; }
{ entries 0 40; multiline; } >"$T/all-entries"

for kind in mid tail; do
  reset_repair
  "damage_$kind" "$RH"
  "damage_$kind" "$RV"
  repair
  for f in "$RH" "$RV"; do
    n="R1 NUL ${kind}, ${f#"$R"/}"
    # a NUL run becomes one newline, so compare without blank lines
    if [[ "$(nuls "$f")" == 0 && "$(mode "$f")" == 600 && "$(grep -v '^$' "$f")" == "$(cat "$T/all-entries")" ]] \
      && [[ "$(grep -cF "repaired NUL bytes in $f" <<<"$OUT")" == 1 && "$OUT" == *booted ]]; then
      pass "$n: repaired"
    else fail "$n" "said '${OUT}'"; fi
  done
  [[ -z "$(find "$R" -name '*.repair.*')" ]] || fail "R1 NUL ${kind}: a temporary file was left"
done

reset_repair
{ entries 0 40; multiline; } >"$RH"
{ multiline; entries 0 5; } >"$RV"
touch -t 202001010000 "$RH" "$RV"
cp "$RH" "$T/h.bak"
cp "$RV" "$T/v.bak"
before="$(stamp "$RH") $(stamp "$RV")"
repair
if [[ "$OUT" == booted && "$before" == "$(stamp "$RH") $(stamp "$RV")" ]] && cmp -s "$RH" "$T/h.bak" && cmp -s "$RV" "$T/v.bak"; then
  pass "R2 clean multi-line files: not rewritten"
else fail "R2 clean files" "said '${OUT}'"; fi

reset_repair
repair
[[ "$OUT" == booted && ! -e "$RH" && ! -e "$RV" ]] && pass "R3 missing files: nothing created" || fail "R3 missing" "said '${OUT}'"

damage_mid "$T/target"
cp "$T/target" "$T/target.bak"
ln -s "$T/target" "$RH"
mkdir "$RV"
repair
if [[ "$OUT" == booted && -L "$RH" && -d "$RV" ]] && cmp -s "$T/target" "$T/target.bak"; then
  pass "R3 a symlink and a directory: left alone"
else fail "R3 symlink or directory" "said '${OUT}'"; fi

reset_repair
damage_mid "$RH"
damage_tail "$RV"
cp "$RH" "$T/h.bak"
repair 'mktemp() { return 1; }'
if [[ "$OUT" == *booted && ! -e "$RH" && ! -e "$RV" && -f "$RV.corrupt" ]] && cmp -s "$RH.corrupt" "$T/h.bak" \
  && [[ "$(grep -c 'WARNING: could not repair .* moved it to' <<<"$OUT")" == 2 ]]; then
  pass "R4 repair fails: moved aside"
else fail "R4 repair fails" "said '${OUT}'"; fi

if [[ "$(id -u)" -eq 0 ]]; then
  echo "NOTE R5 not run: root can write to any folder"
else
  # the second path is the unwritable one; the first is still repaired
  reset_repair
  damage_mid "$RH"
  damage_mid "$RV"
  cp "$RV" "$T/v.bak"
  chmod 0555 "$R/vol"
  repair
  if [[ "$OUT" == *booted && "$(nuls "$RH")" == 0 ]] && cmp -s "$RV" "$T/v.bak" \
    && [[ "$(grep -cF "WARNING: could not repair or move $RV " <<<"$OUT")" == 1 && "$(wc -l <<<"$OUT" | tr -d ' ')" == 3 ]]; then
    pass "R5 directory not writable: warns once and goes on"
  else fail "R5 directory not writable" "said '${OUT}'"; fi
fi

# R6: what the damage does to a shell, with the real zshrc, over a pty.
cat >"$T/pty.py" <<'PY'
import os, pty, select, signal, sys, time

pid, fd = pty.fork()
if pid == 0:
    d = sys.argv[1]
    os.execvpe("zsh", ["zsh", "-d", "-i"], {"ZDOTDIR": d, "HOME": d, "TERM": "xterm", "PATH": "/usr/bin:/bin"})
out = b""


def read_until(done, limit):
    global out
    end = time.time() + limit
    while not done() and time.time() < end:
        if select.select([fd], [], [], 0.1)[0]:
            try:
                out += os.read(fd, 65536)
            except OSError:
                return


read_until(lambda: b"READY> " in out, 20)
prompts = out.count(b"READY> ")
os.write(fd, b"echo FIRST$((40+2))\r")
read_until(lambda: out.count(b"READY> ") > prompts, 5)
os.write(fd, b"echo SECOND$((40+2))\r")
read_until(lambda: b"SECOND42" in out, 20)
os.kill(pid, signal.SIGKILL)
os.waitpid(pid, 0)
print(f"first={int(b'FIRST42' in out)} second={int(b'SECOND42' in out)}")
PY

reset_repair
rmdir "$R/vol" # no rc-history row: the zshrc picks ~/.zsh_history
# -u: a host's group-writable completion dirs must not turn compinit into a question
sed -e "s#/commandhistory#${R}/vol#g" -e 's/&& compinit$/\&\& compinit -u/' "$ZSHRC" >"$R/home/.zshrc"
echo "PS1='READY> '" >>"$R/home/.zshrc"
damage_mid "$RH"
cp "$RH" "$T/h.bak"
got=$(python3 -I "$T/pty.py" "$R/home")
[[ "$got" == "first=0 second=1" ]] && pass "R6 damaged history: the first typed line is lost" || fail "R6 damaged history" "got '${got}'"
cp "$T/h.bak" "$RH" # the shell above appended to it
repair
got=$(python3 -I "$T/pty.py" "$R/home")
[[ "$got" == "first=1 second=1" ]] && pass "R6 after the repair: the first typed line runs" || fail "R6 after the repair" "got '${got}'"

echo "=== test-zshrc-history-volume.sh: ${FAILS} failure(s) ==="
[[ "$FAILS" -eq 0 ]]

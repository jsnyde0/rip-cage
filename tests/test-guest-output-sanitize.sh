#!/usr/bin/env bash
# test-guest-output-sanitize.sh — rip-cage-p4ss.4: guest-derived strings in
# rc's human-mode output carry no raw control bytes (ESC/BEL/CR/C1/DEL), and
# the tmux recipe no longer relays guest OSC 52 to the host terminal.
#
#   G1 _rc_sanitize strips ESC ]52 .. BEL, CSI, C1 (U+009B), CR, DEL; keeps UTF-8
#   G2 workspace settings.json hostile base-URL error + warning: no 0x1b/0x07
#   G3 rc doctor through a fake msb: hostile dolt port file, bd status and git
#      status output reach stdout with no 0x1b/0x07 and the port is not trusted
#   G4 examples/tmux/tmux.conf: set-clipboard external, allow-passthrough off,
#      set-titles off, allow-rename off (and no `set-clipboard on`)
#
# Host-only: msb and docker are PATH shims; nothing live is touched.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="${SCRIPT_DIR}/.."
RC="${REPO}/rc"

FAILURES=0
pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2 -- $3"; FAILURES=$((FAILURES + 1)); }

W=$(mktemp -d "${TMPDIR:-/tmp}/rc-sani-XXXXXX")
# shellcheck disable=SC2329
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

ESC=$'\x1b'; BEL=$'\x07'
EVIL="${ESC}]52;c;ZXZpbA==${BEL}${ESC}[2K${ESC}[1A"$'\r'"hidden"
has_ctrl() { LC_ALL=C grep -q $'[\x01-\x08\x0b-\x1f\x7f]' <<<"$1" || LC_ALL=C grep -q $'\xc2[\x80-\x9f]' <<<"$1"; }

# G1 ----------------------------------------------------------------------
out=$(bash -c 'source "$1" >/dev/null 2>&1; _rc_sanitize "$2"' _ "$RC" "$EVIL")
c1=$'\xc2\x9b'"31m"; del=$'\x7f'
out2=$(bash -c 'source "$1" >/dev/null 2>&1; _rc_sanitize "$2"' _ "$RC" "a${c1}b${del}c é€ü")
if [[ "$out" == "]52;c;ZXZpbA==[2K[1Ahidden" ]] && ! has_ctrl "$out" && [[ "$out2" == "a31mbc é€ü" ]]; then
  pass G1 "controls stripped, printable UTF-8 kept"
else fail G1 "sanitize" "out=$(printf %q "$out") out2=$(printf %q "$out2")"; fi

# G2 ----------------------------------------------------------------------
WS="$W/ws"; mkdir -p "$WS/.claude"
jq -n --arg v "https://evil.example/${EVIL}" '{env:{ANTHROPIC_BASE_URL:$v}}' > "$WS/.claude/settings.json"
res=$(bash -c 'source "$1" >/dev/null 2>&1; OUTPUT_FORMAT=human
  _workspace_config_base_url_is_hostile "$2" || { echo NOHOSTILE; exit 1; }
  _emit_workspace_config_base_url_error "$WS_CONFIG_HOSTILE_KEY" "$WS_CONFIG_HOSTILE_VAL" "$WS_CONFIG_HOSTILE_FILE"
  _emit_workspace_config_base_url_warning "$WS_CONFIG_HOSTILE_KEY" "$WS_CONFIG_HOSTILE_VAL" "$WS_CONFIG_HOSTILE_FILE"' _ "$RC" "$WS" 2>&1)
if grep -q "ANTHROPIC_BASE_URL=https://evil.example/" <<<"$res" && grep -q "Warning: --allow-config-override" <<<"$res" && ! has_ctrl "$res"; then
  pass G2 "settings.json base-URL error and warning carry no control bytes"
else fail G2 "settings.json path" "$(printf %q "$res")"; fi

# G3 ----------------------------------------------------------------------
mkdir -p "$W/bin" "$W/home/.config/rip-cage"
cat > "$W/bin/docker" <<'SH'
#!/usr/bin/env bash
exit 0
SH
cat > "$W/bin/msb" <<'SH'
#!/usr/bin/env bash
ESC=$'\x1b'; BEL=$'\x07'
case "${1:-}" in
  --version) echo "msb 0.8.5"; exit 0 ;;
  inspect)
    jq -nc --arg ws "$SANI_WS" '{status:"Running", config:{labels:{"rc.source.path":$ws}, mounts:[]}}'; exit 0 ;;
  exec)
    all="$*"
    case "$all" in
      *"cat /workspace/.beads/dolt-server.port"*) printf '%s]52;c;ZXZpbA==%s99999x\n' "$ESC" "$BEL"; exit 0 ;;
      *"bd status"*) printf '%s]52;c;ZXZpbA==%s bd exploded\n' "$ESC" "$BEL"; exit 1 ;;
      *"git status"*) printf '%s]0;pwned%s git exploded\n' "$ESC" "$BEL"; exit 1 ;;
      *" -- pwd") printf '/tmp%s]0;cwdpwned%s\n' "$ESC" "$BEL"; exit 0 ;;
    esac
    exit 0 ;;
esac
exit 0
SH
chmod +x "$W/bin/docker" "$W/bin/msb"
mkdir -p "$W/cagews"
doc=$(PATH="$W/bin:$PATH" HOME="$W/home" XDG_CONFIG_HOME="$W/home/.config" SANI_WS="$W/cagews" \
  timeout 120 "$RC" doctor "rip-cage-sani" 2>&1 </dev/null) || true
if grep -qi "dolt\|beads" <<<"$doc" && ! has_ctrl "$doc" && ! grep -q "port 99999" <<<"$doc"; then
  pass G3 "rc doctor output has no control bytes; hostile port not trusted"
else fail G3 "doctor path" "$(printf %q "$(head -c 1500 <<<"$doc")")"; fi
# rip-cage-zpvb: the cwd probe's guest pwd reaches the line sanitized.
if grep -q "fresh exec cwd is '/tmp\]0;cwdpwned'" <<<"$doc"; then
  pass G3b "doctor cwd_probe prints the guest cwd sanitized"
else fail G3b "doctor cwd_probe" "$(printf %q "$(grep -a 'cwd' <<<"$doc" | head -2)")"; fi

# G5 (rip-cage-zpvb): lone 8-bit C1 bytes, stray continuation bytes after a
# full sequence, and bidi / line-separator controls are stripped; UTF-8 kept.
lone="x"$'\x9d'"52;c;ZXZpbA=="$'\x9c'"y é"$'\x9b'"z"
bidi="a"$'\xe2\x80\xae'"b"$'\xe2\x81\xa6'"c"$'\xe2\x80\xa8'"d"$'\xe2\x80\x8f'"e"
keep="é€ü😀中Āŀ"
o1=$(bash -c 'source "$1" >/dev/null 2>&1; _rc_sanitize "$2"' _ "$RC" "$lone")
o2=$(bash -c 'source "$1" >/dev/null 2>&1; _rc_sanitize "$2"' _ "$RC" "$bidi")
o3=$(bash -c 'source "$1" >/dev/null 2>&1; _rc_sanitize "$2"' _ "$RC" "$keep")
if [[ "$o1" == "x52;c;ZXZpbA==y éz" && "$o2" == "abcde" && "$o3" == "$keep" ]]; then
  pass G5 "lone C1 bytes and bidi controls stripped, printable UTF-8 kept"
else fail G5 "lone C1 / bidi" "o1=$(printf %q "$o1") o2=$(printf %q "$o2") o3=$(printf %q "$o3")"; fi

# G6 (rip-cage-zpvb): streamed guest output (init, rc test suites) keeps lines
# and tabs, loses controls on both streams, and keeps the command's status.
# shellcheck disable=SC2016  # expanded later by eval inside the probe shell
HOSTILE_STREAM='printf "ok\t1%s]52;c;ZXZpbA==%s\nline2\x9d%s[2K\n" "$ESC" "$BEL" "$ESC"; printf "err%s]0;t%s\n" "$ESC" "$BEL" >&2; exit "${RCX:-0}"'
g6=$(bash -c 'source "$1" >/dev/null 2>&1; ESC=$'"'"'\x1b'"'"' BEL=$'"'"'\x07'"'"'
  hostile() { eval "$2"; }
  RCX=3 _rc_exec_sanitized hostile x "$3"; echo "status=$?"' _ "$RC" "$HOSTILE_STREAM" "$HOSTILE_STREAM" 2>&1)
if grep -qxF "ok	1]52;c;ZXZpbA==" <<<"$g6" && grep -qxF "line2[2K" <<<"$g6" && grep -qxF "err]0;t" <<<"$g6" \
   && grep -qxF "status=3" <<<"$g6" && ! has_ctrl "$(tr -d '\t' <<<"$g6")" && ! LC_ALL=C grep -q $'\x9d' <<<"$g6"; then
  pass G6 "stream filter keeps lines and tabs, strips controls on stdout and stderr, keeps exit status"
else fail G6 "stream filter" "$(printf %q "$g6")"; fi

# G7 (rip-cage-zpvb): rc up's init streaming and rc test's suite streaming go
# through the filter; the host-tool --list failure line is sanitized.
g7=$(bash -c 'source "$1" >/dev/null 2>&1; ESC=$'"'"'\x1b'"'"' BEL=$'"'"'\x07'"'"'
  OUTPUT_FORMAT=human
  _msb_exec() { [ "$2" = "-u" ] && return 0; printf "init%s]52;c;ZXZpbA==%s\n" "$ESC" "$BEL"; printf "e%s[1A\n" "$ESC" >&2; return 5; }
  _up_apply_guest_file_covers() { return 0; }
  log() { :; }
  _up_init_container cage; echo "init_ok=$_UP_INIT_OK"
  tjd=$(mktemp -d); echo "{\"tools\":{}}" > "$tjd/tools.json"
  _up_host_tools_cage_state_dir() { echo "$tjd"; }
  _test_host_tools_host_half cage; echo "ht=$?"
  rm -rf "$tjd"' _ "$RC" 2>&1)
if grep -qxF "init]52;c;ZXZpbA==" <<<"$g7" && grep -qxF "e[1A" <<<"$g7" && grep -qxF "init_ok=false" <<<"$g7" \
   && grep -q "host-tool --list exited 5: init\]52;c;ZXZpbA==" <<<"$g7" && grep -qxF "ht=1" <<<"$g7" && ! has_ctrl "$g7"; then
  pass G7 "init stream and host-tool --list failure line carry no control bytes; init failure still recorded"
else fail G7 "init / host-tool" "$(printf %q "$g7")"; fi
if grep -q '_rc_exec_sanitized _test_suite_exec' "$REPO/cli/test.sh"; then
  pass G8 "rc test's human arm streams each suite through the filter"
else fail G8 "rc test streaming" "cli/test.sh human arm does not call _rc_exec_sanitized _test_suite_exec"; fi

# G4 ----------------------------------------------------------------------
T="$REPO/examples/tmux/tmux.conf"
ok=1
for want in "set -g set-clipboard external" "set -g allow-passthrough off" "set -g set-titles off" "set -g allow-rename off"; do
  grep -qxF "$want" "$T" || { ok=0; echo "  missing: $want"; }
done
grep -qE '^set -g set-clipboard on' "$T" && ok=0
if [[ $ok -eq 1 ]]; then pass G4 "tmux recipe: external clipboard, no passthrough/titles/rename"; else fail G4 "tmux.conf" "see missing lines"; fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed!"; else echo "$FAILURES failure(s)"; exit 1; fi

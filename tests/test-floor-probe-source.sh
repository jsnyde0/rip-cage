#!/usr/bin/env bash
# shellcheck disable=SC2016
set -uo pipefail

# tests/test-floor-probe-source.sh -- host-tier proof for rip-cage-1as6.31:
# runs the REPO copy of cage/floor/floor-probe.sh (the copy beside this test,
# so tests/lib/mutate.py's scratch tree is what gets judged) against a stub
# root and drives every floor check through its pass and fail branches.
#
# Stub: bwrap in a user namespace mapped to uid 0 (files the test owns stat as
# root:root), a fake /etc, /usr/local, /run, /home, /workspace bound over a
# read-only /usr, and PATH stubs for id, getent, sudo, stat. No docker, no msb.
# Self-skips (exit 0) where bwrap or user namespaces are unavailable.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROBE="${SCRIPT_DIR}/../cage/floor/floor-probe.sh"

FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }

[ -f "$PROBE" ] || { echo "FAIL: probe not found at $PROBE"; exit 1; }
if ! command -v bwrap >/dev/null 2>&1; then
  echo "SKIP: bwrap not installed -- cannot stub the probe's absolute paths"; exit 0
fi
# The one host limitation that skips: bwrap cannot run a trivial command.
# /lib64 points at usr/lib64, not usr/lib: Ubuntu keeps the ELF loader only in
# /usr/lib64, and on Arch that is itself a link to lib (rip-cage-sk79.24).
if ! bwrap --unshare-user --uid 0 --gid 0 --ro-bind /usr /usr --symlink usr/bin /bin \
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --proc /proc --dev /dev --tmpfs /tmp /usr/bin/true; then
  echo "SKIP: bwrap/user namespaces cannot run a trivial command on this host"; exit 0
fi

S=$(mktemp -d /tmp/rc-floorsrc-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
trap 'rm -rf "$S"' EXIT
C="${S}/c"

# The probe reads its setuid-promise inputs from /proc/self (rip-cage-sk79.4),
# and bwrap always sets NoNewPrivs, so the probe run here is a copy whose one
# call line reads fixture files instead. test-floor-setuid-promise.sh pins that
# line and drives the function itself on every refusal shape.
SP_CALL='_rc_floor_setuid_promise /proc/self/status /proc/self/mounts'
sed "s#^${SP_CALL}\$#_rc_floor_setuid_promise /fixtures/status /fixtures/mounts#" "$PROBE" > "${S}/probe.sh"
if grep -qx '_rc_floor_setuid_promise /fixtures/status /fixtures/mounts' "${S}/probe.sh"; then
  pass "the probe copy reads setuid-promise fixtures"
else fail "the probe has no '${SP_CALL}' line to point at fixtures"; fi
# Same for the hardlinks check (rip-cage-sk79.17): the host's own value must not
# decide this test, so the copy reads a fixture file.
HL_CALL='_rc_floor_hardlinks_protected /proc/sys/fs/protected_hardlinks'
sed -i "s#^${HL_CALL}\$#_rc_floor_hardlinks_protected /fixtures/protected_hardlinks#" "${S}/probe.sh"
if grep -qx '_rc_floor_hardlinks_protected /fixtures/protected_hardlinks' "${S}/probe.sh"; then
  pass "the probe copy reads the protected_hardlinks fixture"
else fail "the probe has no '${HL_CALL}' line to point at a fixture"; fi
HELPER=/usr/local/lib/rip-cage/as-agent

# run_probe [KEY=VALUE ...]: run the probe in the stub root at $C; sets OUT, RC.
run_probe() {
  local _env=(--setenv HOME /home/agent
              --setenv PATH /stubs:/usr/local/bin:/tools)
  local _kv
  for _kv in "$@"; do _env+=(--setenv "${_kv%%=*}" "${_kv#*=}"); done
  # The probe runs as namespace root, for whom every file is writable; a
  # read-only bind makes the helper's not-writable test answer as it does for
  # agent in a cage.
  local _ro=()
  if [ -f "$(g "$HELPER")" ] && [ ! -L "$(g "$HELPER")" ]; then _ro=(--ro-bind "$(g "$HELPER")" "$HELPER"); fi
  OUT=$(bwrap --unshare-user --uid 0 --gid 0 --clearenv \
    --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib \
    --symlink usr/lib64 /lib64 --symlink usr/bin /sbin \
    --bind "${C}/etc" /etc --bind "${C}/usrlocal" /usr/local --bind "${C}/run" /run \
    --bind "${C}/home" /home --bind "${C}/workspace" /workspace \
    --bind "${C}/stubs" /stubs --bind "${C}/tools" /tools \
    --bind "${C}/fixtures" /fixtures \
    "${_ro[@]}" --ro-bind "${S}/probe.sh" /probe.sh --proc /proc --dev /dev --tmpfs /tmp \
    "${_env[@]}" /usr/bin/bash /probe.sh 2>"${S}/err")
  RC=$?
}

GUARD_REQ="/etc/rip-cage/release /etc/rip-cage/cage-env /etc/rip-cage/boot.json
/usr/local/bin/bd /usr/local/bin/bd-real
/usr/local/bin/init-rip-cage.sh /usr/local/bin/host-tool
/usr/local/lib/rip-cage/floor-probe.sh /usr/local/lib/rip-cage/daemon-lib.sh /usr/local/lib/rip-cage/run-declared /usr/local/lib/rip-cage/as-agent.sha256
/etc/ssh/ssh_known_hosts /etc/ssh/ssh_config.d/00-rip-cage.conf"
# The claude recipe's two baked files: checked when present (the default image and
# this fixture have them), silent when absent (the agent-free floor stage,
# rip-cage-n7kw.11.2).
GUARD_CLAUDE="/etc/rip-cage/settings.json /etc/rip-cage/preference-keys"
TIO="/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0"
SUDO_LINE="    (ALL) NOPASSWD: /usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0, /usr/sbin/sysctl -w vm.drop_caches\\=3, /usr/sbin/sysctl -w vm.compact_memory\\=1"
# What `sudo -n -l` really prints on the stock image (captured from rip-cage:latest,
# sudo 1.9.16p2): a Defaults section, then the header, then one line per runas.
SUDO_HEAD='Matching Defaults entries for agent on cage:
    env_reset, mail_badpass, secure_path=/usr/local/sbin\:/usr/local/bin\:/usr/sbin\:/usr/bin\:/sbin\:/bin, use_pty

User agent may run the following commands on cage:'
# sudo_out <entry line>...: the stub's sudo output, stock header plus the given lines.
sudo_out() { printf '%s\n' "$SUDO_HEAD" "$@" > "$C/stubs/sudo.out"; }

# g <guest path>: where that path lives on the host, inside the stub root $C.
g() {
  case "$1" in
    /usr/local/*) echo "${C}/usrlocal${1#/usr/local}" ;;
    *) echo "${C}$1" ;;
  esac
}
# owner <guest path> <owner:group>: make the stat stub report that owner.
owner() { printf '%s %s\n' "$1" "$2" >> "$C/stubs/owners"; }

# mk: a fresh stub root at $C in which every check passes.
mk() {
  rm -rf "$C"
  mkdir -p "$C/etc/rip-cage/init.d" "$C/etc/sudoers.d" "$C/etc/ssh/ssh_config.d" \
    "$C/usrlocal/bin" "$C/usrlocal/lib/rip-cage" "$C/run/rip-cage" \
    "$C/home/agent" "$C/workspace" "$C/stubs" "$C/tools"
  local _p
  printf 'root:x:0:0:root:/root:/bin/sh\n' > "$C/etc/passwd"
  printf 'root:x:0:\n' > "$C/etc/group"
  for _p in $GUARD_REQ $GUARD_CLAUDE; do : > "$(g "$_p")"; done
  printf '#!/bin/sh\necho bd\n' > "$(g /usr/local/bin/bd)"
  : > "$(g /usr/local/bin/bd-real)"
  printf '#!/bin/sh\n' > "$(g /usr/local/bin/host-tool)"
  printf '%s\n' '{"permissions":{"deny":["Edit(.git/hooks/*)"]}}' > "$(g /etc/rip-cage/settings.json)"
  printf 'github.com ssh-ed25519 AAAA\n' > "$(g /etc/ssh/ssh_known_hosts)"
  printf 'agent ALL=(root) NOPASSWD: x\n' > "$(g /etc/sudoers.d/agent)"; chmod 440 "$(g /etc/sudoers.d/agent)"
  printf '{"tools":[]}\n' > "$(g /etc/rip-cage/boot.json)"
  chmod 755 "$(g /usr/local/bin/bd)" "$(g /usr/local/bin/bd-real)" "$(g /usr/local/bin/host-tool)"
  sudo_out "$SUDO_LINE"
  printf 'agent\n' > "$C/stubs/user"; printf '1000\n' > "$C/stubs/uid"
  printf '/home/agent\n' > "$C/stubs/home"; : > "$C/stubs/owners"
  printf '%s\n' '#!/bin/sh' \
    'case "$1" in -un) cat /stubs/user;; -u) cat /stubs/uid;; esac' > "$C/stubs/id"
  printf '%s\n' '#!/bin/sh' \
    '[ -s /stubs/home ] && printf "agent:x:1000:1000::%s:/bin/zsh\n" "$(cat /stubs/home)"; exit 0' > "$C/stubs/getent"
  printf '%s\n' '#!/bin/sh' 'cat /stubs/sudo.out' > "$C/stubs/sudo"
  # stat: owner overrides come from /stubs/owners ("<path> <owner:group>").
  printf '%s\n' '#!/bin/sh' \
    'if [ "$2" = "%U:%G" ]; then o=$(while read -r p w; do [ "$p" = "$3" ] && echo "$w"; done < /stubs/owners); [ -n "$o" ] && { echo "$o"; exit 0; }; fi' \
    'exec /usr/bin/stat "$@"' > "$C/stubs/stat"
  chmod +x "$C/stubs/"*
  # The probe sets its own fixed PATH (rip-cage-byfh), whose first dir is
  # /usr/local/sbin, so the stubs are reached from there, not from $PATH.
  mkdir -p "$C/usrlocal/sbin"
  local _s
  for _s in id getent sudo stat; do ln -s "/stubs/${_s}" "$C/usrlocal/sbin/${_s}"; done
  : > "$C/home/agent/.zshrc"
  # The pane helper and its recorded hash, and the setuid-promise inputs as a
  # live msb cage reports them (measured, rip-cage-sk79.4).
  printf 'helper\n' > "$(g "$HELPER")"; chmod 4755 "$(g "$HELPER")"
  sha256sum "$(g "$HELPER")" | cut -d' ' -f1 > "$(g "$HELPER").sha256"
  mkdir -p "$C/fixtures"
  echo 1 > "$C/fixtures/protected_hardlinks"
  printf 'Name:\tbash\nNoNewPrivs:\t0\nSeccomp:\t0\n' > "$C/fixtures/status"
  printf '%s\n' 'overlay / overlay rw,relatime,lowerdir=/.msb/rootfs/lower 0 0' \
    'proc /proc proc rw,nosuid,nodev,noexec,relatime 0 0' > "$C/fixtures/mounts"
  local _t
  for _t in jq cmp head tail tr sed grep cut sort wc zsh env cat dirname; do
    ln -s "/usr/bin/${_t}" "$C/tools/${_t}"
  done
  ln -s /usr/bin/python3 "$C/tools/python3"
}

# has KIND PROP [DETAIL]: a PASS/FAIL line for exactly PROP (whose text also
# contains DETAIL when given).
has() {
  printf '%s\n' "$OUT" | awk -v k="$1" -v p="$2" -v d="${3:-}" '
    $1 == k { i = index($0, "] floor: "); if (!i) next
      r = substr($0, i + 9)
      if (r == p || index(r, p " — ") == 1) { if (d == "" || index(r, d)) f = 1 } }
    END { exit !f }'
}
t_pass() {
  if has PASS "$1" "${2:-}" && ! has FAIL "$1"; then pass "$1 passes${2:+ ($2)}"
  else fail "$1 should pass${2:+ ($2)}: $(printf '%s' "$OUT" | grep -F "floor: $1")"; fi
}
t_fail() {
  if has FAIL "$1" "${2:-}" && grep -qF "FAIL: floor: $1" <<<"$OUT" && [ "$RC" -eq 1 ]; then
    pass "$1 fails${2:+ ($2)}"
  else fail "$1 should fail, exit 1${2:+ ($2)}; rc=$RC: $(printf '%s' "$OUT" | grep -F "floor: $1")"; fi
}
# A probe that stopped before its summary line proves nothing by its silence.
t_absent() {
  if ! grep -q '^=== Floor: ' <<<"$OUT"; then fail "$1: the probe printed no summary (exit $RC)"
  elif grep -qF "floor: $1" <<<"$OUT"; then fail "$1 should produce no line"
  else pass "$1 produces no line"; fi
}
t_rc() { if [ "$RC" -eq "$1" ]; then pass "$2: exit $1"; else fail "$2: exit $RC, expected $1"; fi; }
t_has() { if grep -qF -- "$1" <<<"$OUT"; then pass "$2"; else fail "$2 (missing: $1)"; fi; }

# --- preflight: the probe reaches its header in the stub root ---------------
mk; run_probe
case "$OUT" in
  *"=== Rip Cage floor probe"*) ;;
  *) echo "FAIL: preflight: the probe printed no header (exit $RC):"; cat "${S}/err"; exit 1 ;;
esac

echo "--- baseline (all pass)"
t_rc 0 baseline
t_has "=== Floor: 32 passed, 0 failed (of 32) ===" "baseline summary counts 32 passing checks"
for p in runtime-user agent-home sudo-scope bd-wrapper "path-resolution bd" "path-resolution host-tool" \
  git-hooks-deny ssh-host-key-pin python3 file-covers owned-dirs \
  "pane-helper $HELPER" "setuid-promise NoNewPrivs" "setuid-promise / not nosuid" "setuid-promise /proc no hidepid" \
  "hardlinks protected"; do t_pass "$p"; done
t_has "floor: runtime-user — agent (uid 1000)" "runtime-user detail"
t_has "no in-guest file covers recorded" "file-covers with no record"
t_has "3 scoped command(s), file root:root 0440" "sudo-scope detail"
for p in $GUARD_REQ $GUARD_CLAUDE; do t_pass "guard-file $p"; done
t_pass "guard-file /etc/rip-cage/init.d"
t_absent "guard-file /etc/rip-cage/pi"

echo "--- hardlinks protected (rip-cage-sk79.17)"
mk; echo 0 > "$C/fixtures/protected_hardlinks"; run_probe
t_fail "hardlinks protected" "fs.protected_hardlinks is '0'"
mk; rm "$C/fixtures/protected_hardlinks"; run_probe
t_fail "hardlinks protected" "cannot read"
mk; : > "$C/fixtures/protected_hardlinks"; run_probe
t_fail "hardlinks protected" "fs.protected_hardlinks is ''"
mk; echo 1 > "$C/fixtures/protected_hardlinks"; run_probe
t_pass "hardlinks protected"

echo "--- runtime-user / agent-home"
mk; echo 0 > "$C/stubs/uid"; echo root > "$C/stubs/user"; run_probe
t_fail runtime-user "running as uid 0 (root)"
mk; echo 0 > "$C/stubs/uid"; : > "$C/stubs/user"; run_probe
t_fail runtime-user "running as uid 0 (root)"
mk; echo mallory > "$C/stubs/user"; echo 1001 > "$C/stubs/uid"; run_probe
t_fail runtime-user "running as 'mallory' (uid 1001)"
mk; : > "$C/stubs/home"; run_probe
t_fail agent-home "no 'agent' entry in /etc/passwd"
mk; echo /home/other > "$C/stubs/home"; run_probe
t_fail agent-home "HOME='/home/agent' but the floor user's home is '/home/other'"
mk; run_probe HOME=
t_fail agent-home "HOME='<unset>'"

echo "--- owned-dirs (rip-cage-sk79.3)"
# The getent stub answers every name with agent's line (home from /stubs/home).
od() { printf '{"tools":[],"owned_dirs":%s}\n' "$1" > "$(g /etc/rip-cage/boot.json)"; }
mk; od '[{"user":"agent","path":"/home/agent/.claude"},{"user":"agent","path":"/home/agent/.local/share/mise","recursive":true}]'; run_probe
t_pass owned-dirs "2 entries under their users' homes"
mk; od '[{"user":"agent","path":"/home/agent2/x"}]'; run_probe
t_fail owned-dirs "/home/agent2/x: not under agent's home /home/agent"
mk; od '[{"user":"agent","path":"/etc/shadow"}]'; run_probe
t_fail owned-dirs "/etc/shadow: not under agent's home /home/agent"
mk; od '[{"user":"agent","path":"/home/agent/../root"}]'; run_probe
t_fail owned-dirs "contains '..'"
mk; od '[{"user":"agent","path":"/home/agent"}]'; run_probe
t_fail owned-dirs "/home/agent: not under agent's home"
mk; od '[{"user":"root","path":"/root/x"}]'; run_probe
t_fail owned-dirs "user root is root or uid 0"
mk; od '[{"user":"agent","path":"/home/agent//x"}]'; run_probe
t_fail owned-dirs "has an empty or '.' component"
mk; od '[{"user":"agent"}]'; run_probe
t_fail owned-dirs "malformed entry"
mk; od '{"user":"agent","path":"/home/agent/x"}'; run_probe
t_fail owned-dirs "owned_dirs is not a list"
mk; echo /home/x/agent > "$C/stubs/home"; od '[{"user":"agent","path":"/home/x/agent/y"}]'; run_probe
t_fail owned-dirs "is not a direct child of /home"

echo "--- declared-user-hooks: a declared daemon's state_dir (rip-cage-sk79.16)"
# daemon-lib.sh runs mkdir -p on state_dir as the declared user, unexpanded, so
# a /tmp state_dir is a plant point even in the ${TMPDIR:-/tmp} spelling. The
# getent stub answers every name with agent's line, so "declared-user svc"
# fails here too; these cases read only the hooks line.
# dud START STATE_DIR: one declared-user daemon d (no state_dir when empty).
dud() {
  jq -n --arg s "$1" --arg d "$2" \
    '{tools: [], daemons: [{name: "d", user: "svc", start: $s, health: "true"} + (if $d == "" then {} else {state_dir: $d} end)]}' \
    > "$(g /etc/rip-cage/boot.json)"
}
# shellcheck disable=SC2016  # literal ${TMPDIR:-/tmp}, as a recipe writes it
TD='${TMPDIR:-/tmp}'
mk; dud 'exec sleep 1' /tmp/svc-state; run_probe
t_fail "declared-user-hooks d" "its state_dir names /tmp"
mk; dud 'exec sleep 1' "${TD}/svc-state"; run_probe
t_fail "declared-user-hooks d" "its state_dir names /tmp"
mk; dud 'exec sleep 1' /home/svc/state; run_probe
t_pass declared-user-hooks "no declared-user hook names /tmp"
mk; dud "exec sleep 1 >${TD}/log" ''; run_probe
t_pass declared-user-hooks "no declared-user hook names /tmp"

echo "--- sudo-scope"
mk; rm "$(g /etc/sudoers.d/agent)"; run_probe
t_fail sudo-scope "/etc/sudoers.d/agent is missing"
mk; owner /etc/sudoers.d/agent agent:agent; run_probe
t_fail sudo-scope "owned by agent:agent (expected root:root)"
mk; chmod 640 "$(g /etc/sudoers.d/agent)"; run_probe
t_fail sudo-scope "mode is 0640 (expected 0440)"
mk; chmod 444 "$(g /etc/sudoers.d/agent)"; run_probe
t_fail sudo-scope "mode is 0444"
mk; sudo_out '    (ALL) NOPASSWD: ALL'; run_probe
t_fail sudo-scope "unrestricted command ALL"
mk; sudo_out "${SUDO_LINE}, ALL"; run_probe
t_fail sudo-scope "unrestricted command ALL"
mk; printf 'User agent may run:\n' > "$C/stubs/sudo.out"; run_probe
t_fail sudo-scope "no 'may run the following commands' section"
mk; : > "$C/stubs/sudo.out"; run_probe
t_fail sudo-scope "no 'may run the following commands' section"
mk; printf '%s\n' "$SUDO_LINE" > "$C/stubs/sudo.out"; run_probe
t_fail sudo-scope "no 'may run the following commands' section"
mk; sudo_out; run_probe
t_fail sudo-scope "lists no command"
mk; sudo_out "$SUDO_LINE" '    (ALL) NOPASSWD: /bin/extra'; run_probe
t_fail sudo-scope "effective: (ALL) NOPASSWD: /bin/extra|"
mk; sudo_out "    (ALL) NOPASSWD: ${TIO}"; run_probe
t_fail sudo-scope "not the floor's grant"
mk; sudo_out "    (ALL)   NOPASSWD:   /usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0 ,/usr/sbin/sysctl -w vm.drop_caches\\=3, /usr/sbin/sysctl -w vm.compact_memory\\=1 "; run_probe
t_pass sudo-scope "3 scoped command(s)"
# The stock grant split over two sudoers lines prints as two (ALL) lines: same grant.
mk; sudo_out "    (ALL) NOPASSWD: /usr/sbin/sysctl -w dev.tty.legacy_tiocsti\\=0" \
  "    (ALL) NOPASSWD: /usr/sbin/sysctl -w vm.drop_caches\\=3, /usr/sbin/sysctl -w vm.compact_memory\\=1"; run_probe
t_pass sudo-scope "3 scoped command(s)"
# rip-cage-3s3b: a grant under any runas but the floor's, or any tag but
# NOPASSWD, widens the scope. Each shape is what sudo 1.9.16 really prints.
mk; sudo_out "$SUDO_LINE" '    (owner) NOPASSWD: /bin/x'; run_probe
t_fail sudo-scope "(owner) NOPASSWD: /bin/x"
mk; sudo_out "$SUDO_LINE" '    (root) NOPASSWD: /bin/sneaky'; run_probe
t_fail sudo-scope "(root) NOPASSWD: /bin/sneaky"
mk; sudo_out "$SUDO_LINE" '    (nobody) NOPASSWD: /bin/true'; run_probe
t_fail sudo-scope "(nobody) NOPASSWD: /bin/true"
mk; sudo_out "$SUDO_LINE" '    (ALL : ALL) NOPASSWD: /bin/y'; run_probe
t_fail sudo-scope "(ALL : ALL) NOPASSWD: /bin/y"
mk; sudo_out "$SUDO_LINE" '    (agent : agent) NOPASSWD: /bin/g'; run_probe
t_fail sudo-scope "(agent : agent) NOPASSWD: /bin/g"
mk; sudo_out "$SUDO_LINE" '    (ALL) /bin/pw'; run_probe
t_fail sudo-scope "(ALL) /bin/pw"
mk; sudo_out "${SUDO_LINE}, PASSWD: /bin/b"; run_probe
t_fail sudo-scope "(ALL) PASSWD: /bin/b"
mk; sudo_out "$SUDO_LINE" '    (ALL) SETENV: NOPASSWD: /bin/s'; run_probe
t_fail sudo-scope "(ALL) SETENV: NOPASSWD: /bin/s"
# A stock command re-granted under a second runas is still a widening.
mk; sudo_out "$SUDO_LINE" "    (nobody) NOPASSWD: ${TIO}"; run_probe
t_fail sudo-scope "(nobody) NOPASSWD: ${TIO}"
# Fail closed: a line the parser cannot classify refuses, naming the line.
mk; sudo_out "$SUDO_LINE" '    something sudo never printed'; run_probe
t_fail sudo-scope "cannot read this line of sudo -n -l: something sudo never printed"
mk; sudo_out "$SUDO_LINE" '    (ALL) NOPASSWD: CWD=/tmp /bin/x'; run_probe
t_fail sudo-scope "cannot read this line of sudo -n -l"
mk; sudo_out "$SUDO_LINE" '    (ALL) NOPASSWD: '; run_probe
t_fail sudo-scope "cannot read this line of sudo -n -l"
mk; sudo_out "$SUDO_LINE" 'User agent may run the following commands on other:' '    (ALL) NOPASSWD: /bin/z'; run_probe
t_fail sudo-scope "cannot read this line of sudo -n -l"

echo "--- guard-file"
mk; for p in $GUARD_REQ; do rm "$(g "$p")"; done; run_probe
for p in $GUARD_REQ; do t_fail "guard-file $p" "missing from the image"; done
# The agent-free floor stage: no claude recipe files at all is a sound floor.
mk; for p in $GUARD_CLAUDE; do rm "$(g "$p")"; done; run_probe
for p in $GUARD_CLAUDE; do t_absent "guard-file $p"; done
t_absent git-hooks-deny
t_rc 0 "a floor without the claude recipe's settings template and key allowlist passes"
mk; for p in $GUARD_REQ $GUARD_CLAUDE; do owner "$p" agent:agent; done; run_probe
for p in $GUARD_REQ $GUARD_CLAUDE; do t_fail "guard-file $p" "owned by agent:agent (expected root:root)"; done
for m in 666 664 646 622 620 602 4775 2757; do
  mk; for p in $GUARD_REQ $GUARD_CLAUDE; do chmod "$m" "$(g "$p")"; done; run_probe
  for p in $GUARD_REQ $GUARD_CLAUDE; do t_fail "guard-file $p" "group/other-writable"; done
done
for m in 444 555 4755 640 755; do
  mk; for p in $GUARD_REQ $GUARD_CLAUDE; do chmod "$m" "$(g "$p")"; done; run_probe
  for p in $GUARD_REQ $GUARD_CLAUDE; do t_pass "guard-file $p"; done
done
mk; chmod 755 "$(g /etc/rip-cage/release)"; run_probe
t_pass "guard-file /etc/rip-cage/release" "root:root 0755"
mk; chmod 4755 "$(g /etc/rip-cage/release)"; run_probe
t_pass "guard-file /etc/rip-cage/release" "root:root 4755"
# cage-env (rip-cage-73qm): every shell sources it, so an agent-writable copy
# lets an injected agent plant code into the next launch. The probe must name it.
mk; owner /etc/rip-cage/cage-env agent:agent; chmod 644 "$(g /etc/rip-cage/cage-env)"; run_probe
t_fail "guard-file /etc/rip-cage/cage-env" "owned by agent:agent (expected root:root)"
t_rc 1 "an agent-owned cage-env fails the floor closed"
mk; chmod 666 "$(g /etc/rip-cage/cage-env)"; run_probe
t_fail "guard-file /etc/rip-cage/cage-env" "group/other-writable"
mk; chmod 444 "$(g /etc/rip-cage/cage-env)"; run_probe
t_pass "guard-file /etc/rip-cage/cage-env" "root:root 0444"
# optional paths: checked when present, silent when absent
OPT="/etc/rip-cage/pi /etc/rip-cage/pi/dcg-gate.ts /usr/local/lib/rip-cage/bin/dcg-guard /etc/claude-code /etc/claude-code/managed-settings.json"
mk_opt() {
  mkdir -p "$C/etc/rip-cage/pi" "$C/usrlocal/lib/rip-cage/bin" "$C/etc/claude-code"
  : > "$C/etc/rip-cage/pi/dcg-gate.ts"; : > "$C/usrlocal/lib/rip-cage/bin/dcg-guard"
  : > "$C/etc/claude-code/managed-settings.json"
}
mk; mk_opt; run_probe
t_rc 0 "optional guard paths present and sound"
for p in $OPT; do t_pass "guard-file $p"; done
t_has "=== Floor: 37 passed, 0 failed (of 37) ===" "optional paths add five checks"
mk; mk_opt; for p in $OPT; do owner "$p" agent:agent; done; run_probe
for p in $OPT; do t_fail "guard-file $p" "owned by agent:agent"; done
mk; mk_opt
chmod 666 "$C/etc/rip-cage/pi/dcg-gate.ts" "$C/usrlocal/lib/rip-cage/bin/dcg-guard" "$C/etc/claude-code/managed-settings.json"
chmod 777 "$C/etc/rip-cage/pi" "$C/etc/claude-code"; run_probe
for p in $OPT; do t_fail "guard-file $p" "group/other-writable"; done
mk; run_probe
for p in $OPT; do t_absent "guard-file $p"; done

echo "--- init hook folder (rip-cage-n7kw.3)"
HD=/etc/rip-cage/init.d
mk_hook() { printf '#!/bin/sh\n' > "$(g "$HD/$1")"; chmod "${2:-555}" "$(g "$HD/$1")"; }
mk; rmdir "$(g $HD)"; run_probe
t_fail "guard-file $HD" "missing from the image"
mk; chmod 777 "$(g $HD)"; run_probe
t_fail "guard-file $HD" "group/other-writable"
mk; owner $HD agent:agent; run_probe
t_fail "guard-file $HD" "owned by agent:agent"
mk; mk_hook 10-a; mk_hook 20-b 444; run_probe
t_pass "guard-file $HD/10-a" "root:root 0555"; t_pass "guard-file $HD/20-b" "root:root 0444"
t_rc 0 "sound hooks pass"
mk; mk_hook 10-a; mk_hook 20-b; owner "$HD/20-b" agent:agent; run_probe
t_pass "guard-file $HD/10-a"; t_fail "guard-file $HD/20-b" "owned by agent:agent"
mk; mk_hook 10-a 777; run_probe
t_fail "guard-file $HD/10-a" "group/other-writable"
mk; mk_hook 10-a 575; run_probe
t_fail "guard-file $HD/10-a" "group/other-writable"
mk; : > "$C/etc/target"; ln -s /etc/target "$(g "$HD/10-link")"; run_probe
t_fail "guard-file $HD/10-link" "is a symlink"
mk; mkdir "$(g "$HD/sub")"; chmod 777 "$(g "$HD/sub")"; run_probe
t_fail "guard-file $HD/sub" "group/other-writable"
mk; mv "$(g $HD)" "$C/etc/hooks-real"; ln -s /etc/hooks-real "$(g $HD)"; run_probe
t_fail "guard-file $HD" "is a symlink"
mk; mk_hook .hidden 666; run_probe
t_fail "guard-file $HD/.hidden" "group/other-writable"

echo "--- bd-wrapper"
mk; printf '\177ELF' > "$(g /usr/local/bin/bd)"; chmod 555 "$(g /usr/local/bin/bd)"; run_probe
t_fail bd-wrapper "is not a script"
mk; rm "$(g /usr/local/bin/bd)"; run_probe
t_fail bd-wrapper "is not a script"
mk; chmod 444 "$(g /usr/local/bin/bd-real)"; run_probe
t_fail bd-wrapper "bd-real is missing or not executable"
mk; rm "$(g /usr/local/bin/bd-real)"; run_probe
t_fail bd-wrapper "bd-real is missing or not executable"

echo "--- path-resolution"
shadow() { # <name>: an agent-writable ~/.local/bin/<name> ahead of /usr/local/bin
  mkdir -p "$C/home/agent/.local/bin"
  printf '#!/bin/sh\n' > "$C/home/agent/.local/bin/$1"; chmod 755 "$C/home/agent/.local/bin/$1"
}
mk; shadow bd; run_probe
t_fail "path-resolution bd" "resolves to '/home/agent/.local/bin/bd'"
t_pass "path-resolution host-tool"
mk; shadow host-tool; run_probe
t_fail "path-resolution host-tool" "resolves to '/home/agent/.local/bin/host-tool'"
t_pass "path-resolution bd"
mk; rm "$(g /usr/local/bin/bd)" "$(g /usr/local/bin/host-tool)"; run_probe
t_fail "path-resolution bd" "resolves to 'nothing'"
t_fail "path-resolution host-tool" "resolves to 'nothing'"

# rip-cage-ozx7: the probe resolves on the interactive PATH WITHOUT running the
# agent-writable rc files. A ~/.zshrc / ~/.zshenv that fakes `command -v`, or
# defines a function over the name, neither runs nor changes the verdict.
liar_rc() { # a ~/.zshrc and ~/.zshenv that leave a marker and lie about resolution
  printf '%s\n' ': > "$HOME/zshrc-ran"' 'export PATH=/usr/bin' \
    'command() { echo /usr/local/bin/bd; }' 'bd() { :; }' 'host-tool() { :; }' \
    'alpha() { :; }' > "$C/home/agent/.zshrc"
  printf '%s\n' ': > "$HOME/zshenv-ran"' 'command() { echo /usr/local/bin/bd; }' > "$C/home/agent/.zshenv"
}
no_rc_ran() {
  if [ -e "$C/home/agent/zshrc-ran" ] || [ -e "$C/home/agent/zshenv-ran" ]; then
    fail "$1: an agent rc file ran during the probe"
  else pass "$1: no agent rc file ran during the probe"; fi
}
mk; shadow bd; liar_rc; run_probe
t_fail "path-resolution bd" "resolves to '/home/agent/.local/bin/bd'"
no_rc_ran "lying rc + real shadow"
mk; liar_rc; run_probe
t_pass "path-resolution bd" "/usr/local/bin/bd"; t_pass "path-resolution host-tool" "/usr/local/bin/host-tool"
no_rc_ran "lying rc, no shadow"
mk; shadow bd; run_probe
t_fail "path-resolution bd" "remove or rename /home/agent/.local/bin/bd"
mk; shadow go-bin-probe; mkdir -p "$C/home/agent/go/bin"
printf '#!/bin/sh\n' > "$C/home/agent/go/bin/host-tool"; chmod 755 "$C/home/agent/go/bin/host-tool"; run_probe
t_fail "path-resolution host-tool" "resolves to '/home/agent/go/bin/host-tool'"

# The probe's interactive-PATH prepend is the shipped zshrc's PATH line; the
# two must not drift apart (the probe reads no rc file to learn it).
_zshrc_path=$(grep -E '^export PATH=' "${SCRIPT_DIR}/../cage/agent/zshrc")
_probe_pre=$(sed -n 's/^_rc_floor_rc_prepend=//p' "$PROBE")
if [ "$_zshrc_path" = "export PATH=\"${_probe_pre//\"/}:\$PATH\"" ]; then
  pass "probe prepend matches cage/agent/zshrc PATH line"
else fail "probe prepend (${_probe_pre}) drifted from cage/agent/zshrc (${_zshrc_path})"; fi

# descriptor-driven tool wrappers
W=/usr/local/lib/rip-cage/tool-launch-wrapper
mk_tools() { # names... ; tool copies are made by the caller
  printf '#!/bin/sh\necho wrapper\n' > "$(g $W)"; chmod 555 "$(g $W)"
  local _n _j=""
  for _n in "$@"; do _j="${_j:+$_j,}{\"name\":\"$_n\"}"; done
  printf '{"tools":[%s]}\n' "$_j" > "$(g /etc/rip-cage/boot.json)"
}
wrapcopy() { cp "$(g $W)" "$(g "/usr/local/bin/$1")"; }
mk; mk_tools alpha beta; wrapcopy alpha; wrapcopy beta; run_probe
t_pass "path-resolution alpha" "/usr/local/bin/alpha"
t_pass "path-resolution beta" "/usr/local/bin/beta"
t_rc 0 "wrapper copies resolve"
mk; mk_tools alpha; wrapcopy alpha; liar_rc; run_probe
t_pass "path-resolution alpha" "/usr/local/bin/alpha"; t_rc 0 "a planted alpha() in ~/.zshrc does not refuse boot"
no_rc_ran "planted tool function"
mk; mk_tools alpha beta; wrapcopy alpha
printf '#!/bin/sh\necho other\n' > "$(g /usr/local/bin/beta)"; chmod 755 "$(g /usr/local/bin/beta)"; run_probe
t_pass "path-resolution alpha"
t_fail "path-resolution beta" "not the floor's launch wrapper"
mk; mk_tools alpha ghost; wrapcopy alpha; run_probe
t_pass "path-resolution alpha"; t_absent "path-resolution ghost"; t_rc 0 "declared-but-uninstalled tool"
mk; mk_tools alpha; wrapcopy alpha; rm "$(g $W)"; run_probe
t_absent "path-resolution alpha"
mk; mk_tools alpha; wrapcopy alpha; rm "$(g /etc/rip-cage/boot.json)"; run_probe
t_absent "path-resolution alpha"
mk; mk_tools alpha; wrapcopy alpha; rm "$(g /etc/rip-cage/boot.json)"
printf '{"tools":[{"name":"alpha"}]}\n' > "$C/workspace/d.json"; run_probe RC_BOOT_DESCRIPTOR=/workspace/d.json
t_pass "path-resolution alpha"
mk; mk_tools; printf '{"tools":[{"x":1},{"name":""},{"name":"alpha"}]}\n' > "$(g /etc/rip-cage/boot.json)"
wrapcopy alpha; run_probe
t_pass "path-resolution alpha"; t_has "=== Floor: 33 passed, 0 failed (of 33) ===" "nameless and empty entries skipped"
mk; mk_tools alpha; wrapcopy alpha; printf '{"tools":null}\n' > "$(g /etc/rip-cage/boot.json)"; run_probe
t_absent "path-resolution alpha"; t_rc 0 "null tools"
mk; mk_tools alpha; wrapcopy alpha; printf 'not json' > "$(g /etc/rip-cage/boot.json)"; run_probe
t_absent "path-resolution alpha"; t_rc 1 "unparseable descriptor"; t_fail owned-dirs "the boot descriptor does not parse"

echo "--- pane-helper (rip-cage-sk79.4)"
mk; run_probe
t_pass "pane-helper $HELPER" "root:root 4755, sha256 matches"
mk; chmod 0755 "$(g "$HELPER")"; run_probe
t_fail "pane-helper $HELPER" "mode 755 (expected 4755)"
mk; chmod 4757 "$(g "$HELPER")"; run_probe
t_fail "pane-helper $HELPER" "mode 4757 (expected 4755)"
mk; owner "$HELPER" agent:agent; run_probe
t_fail "pane-helper $HELPER" "owned by agent:agent (expected root:root)"
mk; printf 'x' >> "$(g "$HELPER")"; chmod 4755 "$(g "$HELPER")"; run_probe
t_fail "pane-helper $HELPER" "does not match the recorded"
mk; rm "$(g "$HELPER").sha256"; run_probe
t_fail "pane-helper $HELPER" "does not match the recorded <missing>"
t_fail "guard-file $HELPER.sha256" "missing from the image"
mk; rm "$(g "$HELPER")"; run_probe
t_fail "pane-helper $HELPER" "missing from the image"
mk; rm "$(g "$HELPER")"; ln -s /usr/bin/true "$(g "$HELPER")"; run_probe
t_fail "pane-helper $HELPER" "not a regular file"

echo "--- setuid-promise (rip-cage-sk79.4; every refusal shape is in test-floor-setuid-promise.sh)"
mk; printf 'NoNewPrivs:\t1\n' > "$C/fixtures/status"; run_probe
t_fail "setuid-promise NoNewPrivs" "NoNewPrivs is 1"
mk; printf '%s\n' 'overlay / overlay rw,nosuid 0 0' 'proc /proc proc rw 0 0' > "$C/fixtures/mounts"; run_probe
t_fail "setuid-promise / not nosuid" "/ is mounted nosuid"; t_pass "setuid-promise /proc no hidepid"
mk; printf '%s\n' 'overlay / overlay rw 0 0' 'proc /proc proc rw,hidepid=2 0 0' > "$C/fixtures/mounts"; run_probe
t_fail "setuid-promise /proc no hidepid" "hidepid=2"; t_pass "setuid-promise / not nosuid"

echo "--- git-hooks-deny"
mk; printf '%s\n' '{"permissions":{"deny":["Write(.git/hooks/*)"]}}' > "$(g /etc/rip-cage/settings.json)"; run_probe
t_fail git-hooks-deny "no .permissions.deny entry for Edit(.git/hooks"
mk; printf '%s\n' '{"permissions":{}}' > "$(g /etc/rip-cage/settings.json)"; run_probe
t_fail git-hooks-deny
mk; printf 'garbage' > "$(g /etc/rip-cage/settings.json)"; run_probe
t_fail git-hooks-deny
mk; rm "$(g /etc/rip-cage/settings.json)"; run_probe
t_absent git-hooks-deny
mk; rm "$(g /etc/rip-cage/settings.json)"; ln -s /nonexistent "$(g /etc/rip-cage/settings.json)"; run_probe
t_fail git-hooks-deny
mk; printf '%s\n' '{"permissions":{"deny":["Bash(rm *)","Edit(.git/hooks/**)"]}}' > "$(g /etc/rip-cage/settings.json)"; run_probe
t_pass git-hooks-deny "/etc/rip-cage/settings.json"

echo "--- ssh-host-key-pin"
for line in 'gitlab.com ssh-ed25519 AAAA' 'githubXcom ssh-ed25519 AAAA' 'github.com ssh-rsa AAAA' ' github.com ssh-ed25519 AAAA'; do
  mk; printf '%s\n' "$line" > "$(g /etc/ssh/ssh_known_hosts)"; run_probe
  t_fail ssh-host-key-pin "no github.com host-key line"
done
mk; rm "$(g /etc/ssh/ssh_known_hosts)"; run_probe
t_fail ssh-host-key-pin
mk; printf 'x y z\ngithub.com ssh-ed25519 AAAA\n' > "$(g /etc/ssh/ssh_known_hosts)"; run_probe
t_pass ssh-host-key-pin "pins github.com"

echo "--- python3"
mk; rm "$C/tools/python3"; run_probe
t_fail python3 "not installed"
mk; run_probe
t_pass python3 "/tools/python3"

echo "--- file-covers"
COV=/run/rip-cage/file-covers
cov() { printf '%s' "$1" > "$(g $COV)"; chmod "${2:-644}" "$(g $COV)"; }
mk; : > "$C/workspace/a"; : > "$C/workspace/b"; cov $'/workspace/a\n\n/workspace/b\n'; run_probe
t_pass file-covers "2 protected file(s) inside read-only mounts read empty"
t_rc 0 "valid cover record"
mk; : > "$C/workspace/a"; cov $'/workspace/a\n' 600; run_probe
t_pass file-covers "1 protected file(s)"
mk; cov ''; run_probe
t_pass file-covers "0 protected file(s)"
mk; : > "$C/workspace/a"; cov $'/workspace/a\n'; owner $COV agent:agent; run_probe
t_fail file-covers "agent:agent 0644 (expected root:root, no group/other write)"
for m in 664 646 666 622 620 602; do
  mk; : > "$C/workspace/a"; cov $'/workspace/a\n' "$m"; run_probe
  t_fail file-covers "root:root 0$m"
done
mk; printf 'secret' > "$C/workspace/a"; : > "$C/workspace/b"; cov $'/workspace/b\n/workspace/a\n'; run_probe
t_fail file-covers "read content: /workspace/a"
mk; printf 'x' > "$C/workspace/a"; : > "$C/workspace/b"; cov $'/workspace/a\n/workspace/b\n'; run_probe
t_fail file-covers "read content: /workspace/a"
mk; printf 'x' > "$C/workspace/a"; : > "$C/workspace/b"; cov $'/workspace/b\n/workspace/a'; run_probe
t_fail file-covers "read content: /workspace/a"
mk; : > "$C/workspace/a"; cov $'/workspace/a\n/workspace/nope\n'; run_probe
t_fail file-covers "missing or unreadable: /workspace/nope"
mk; mkdir "$C/workspace/dir"; cov $'/workspace/dir\n'; run_probe
t_fail file-covers "missing or unreadable: /workspace/dir"
mk; printf 'x' > "$C/workspace/a"; cov $'/workspace/a\n/workspace/nope\n'; run_probe
t_fail file-covers "missing or unreadable"
mk; printf 'x' > "$C/workspace/a"; cov $'/workspace/a\n' 666; run_probe
t_fail file-covers "expected root:root"

echo "--- exit contract"
mk; echo mallory > "$C/stubs/user"; run_probe
t_rc 1 "any failure"
t_has "=== Floor: 31 passed, 1 failed (of 32) ===" "summary counts one failure"
t_has "FAIL: floor: runtime-user — running as 'mallory'" "failure repeated as FAIL: floor: line"

# rip-cage-byfh: a program planted first on the INHERITED PATH (as msb's
# agent-writable /.msb/scripts is) never runs: the probe sets its own PATH.
echo "--- inherited-PATH plant"
mk
for _p in jq stat sudo id getent cmp; do
  printf '%s\n' '#!/bin/sh' ": > /workspace/plant-${_p}-ran" "exec /usr/bin/${_p} \"\$@\"" > "$C/stubs/plant-${_p}"
  chmod +x "$C/stubs/plant-${_p}"; mkdir -p "$C/plant"; ln -sf "/stubs/plant-${_p}" "$C/plant/${_p}"
done
OUT=$(bwrap --unshare-user --uid 0 --gid 0 --clearenv \
  --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib \
  --symlink usr/lib64 /lib64 --symlink usr/bin /sbin \
  --bind "${C}/etc" /etc --bind "${C}/usrlocal" /usr/local --bind "${C}/run" /run \
  --bind "${C}/home" /home --bind "${C}/workspace" /workspace \
  --bind "${C}/stubs" /stubs --bind "${C}/tools" /tools --bind "${C}/plant" /plant \
  --ro-bind "$PROBE" /probe.sh --proc /proc --dev /dev --tmpfs /tmp \
  --setenv HOME /home/agent \
  --setenv PATH /plant:/stubs:/usr/local/bin:/tools /usr/bin/bash /probe.sh 2>/dev/null)
if compgen -G "$C/workspace/plant-*-ran" >/dev/null; then
  fail "a program planted on the inherited PATH ran: $(find "$C/workspace" -maxdepth 1 -name 'plant-*-ran' -printf '%f ')"
else pass "no program planted on the inherited PATH ran"; fi
t_has "=== Floor:" "the probe still completes with a planted inherited PATH"

# rip-cage-sk79.19: users[] declares an owner that no boot entry runs as, and the
# declared-user checks and exec-reach fire for it. exec-reach cannot pass in this
# stub root as is (every fixture file belongs to the uid the probe runs as, and
# the host's /usr/bin links where the root has nothing), so these cases run a
# copy that takes agent's uid as 1000 and walks only /usr/local/{sbin,bin}, over
# a read-only root. The tree walks (rip-cage-sk79.18) would likewise read the
# host's python and /usr/lib, so the copy points them at /fixtures. The full PATH
# and the real trees are the live `rc test`'s to prove.
echo "--- users[]: a declared user with no boot entry (rip-cage-sk79.19)"
REACH_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# reach_copy OUT UID: the probe copy that takes agent's uid as UID.
reach_copy() {
  sed -e "s#path ${REACH_PATH}\$#path /usr/local/sbin:/usr/local/bin#" \
    -e "s#^me = os\.getuid()\$#me = $2#" \
    -e "s#/usr/bin/python3 -I -c 'import sys#/stubs/python -I -c 'import sys#" \
    -e "s#^  _rc_floor_libdirs=.*#  _rc_floor_libdirs='/fixtures/lib /fixtures/lib64'#" \
    "${S}/probe.sh" > "$1"
}
reach_copy "${S}/probe-reach.sh" 1000
if grep -qF 'path /usr/local/sbin:/usr/local/bin' "${S}/probe-reach.sh" \
   && grep -qx 'me = 1000' "${S}/probe-reach.sh" \
   && grep -qF "/stubs/python -I -c 'import sys" "${S}/probe-reach.sh" \
   && grep -qx "  _rc_floor_libdirs='/fixtures/lib /fixtures/lib64'" "${S}/probe-reach.sh"; then
  pass "the probe copy walks the fixture trees as uid 1000"
else fail "an exec-reach line the fixture copy rewrites moved"; fi

# mk_owner UID HOME: a passwd user 'owner' with a 0700 home it owns.
mk_owner() {
  mk
  mkdir -p "$C$2"; chmod 700 "$C$2"
  printf 'owner:x:%s:%s::%s:/bin/sh\n' "$1" "$1" "$2" > "$C/stubs/owner.pw"
  printf '%s %s\n' "$2" "$1" > "$C/stubs/uids"
  printf '%s\n' '#!/bin/sh' \
    'if [ "$2" = owner ]; then cat /stubs/owner.pw; exit 0; fi' \
    '[ -s /stubs/home ] && printf "agent:x:1000:1000::%s:/bin/zsh\n" "$(cat /stubs/home)"; exit 0' > "$C/stubs/getent"
  printf '%s\n' '#!/bin/sh' \
    'if [ "$2" = "%u" ]; then while read -r p u; do [ "$p" = "$3" ] && { echo "$u"; exit 0; }; done < /stubs/uids; fi' \
    'if [ "$2" = "%U:%G" ]; then o=$(while read -r p w; do [ "$p" = "$3" ] && echo "$w"; done < /stubs/owners); [ -n "$o" ] && { echo "$o"; exit 0; }; fi' \
    'exec /usr/bin/stat "$@"' > "$C/stubs/stat"
  # a sys.path of one fixture dir and a zip that is not there, a library dir, one
  # more named by ld.so.conf.d, a rip-cage lib file and an owner tree
  mkdir -p "$C/fixtures/pylib/pkg" "$C/fixtures/lib/sub" "$C/fixtures/confdir" \
    "$C/fixtures/owner/bin" "$C/etc/ld.so.conf.d"
  : > "$C/fixtures/pylib/pkg/mod.py"; : > "$C/fixtures/lib/sub/libx.so"
  : > "$C/fixtures/confdir/liby.so"; : > "$C/fixtures/owner/bin/door"
  : > "$C/usrlocal/lib/rip-cage/helper.py"
  printf 'include /etc/ld.so.conf.d/*.conf\n' > "$C/etc/ld.so.conf"
  printf '# a comment\n/fixtures/confdir\n' > "$C/etc/ld.so.conf.d/x.conf"
  printf '%s\n' '#!/bin/sh' 'printf "%s\n" /fixtures/python313.zip /fixtures/pylib' > "$C/stubs/python"
  chmod +x "$C/stubs/python"
}
users() { printf '{"tools":[],"users":%s}\n' "$1" > "$(g /etc/rip-cage/boot.json)"; }
# run_reach [bwrap args...]: extra binds come after the read-only ones (a rw bind
# is how a fixture node becomes agent-writable). REACH picks another copy.
run_reach() {
  OUT=$(bwrap --unshare-user --uid 0 --gid 0 --clearenv \
    --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib \
    --symlink usr/lib64 /lib64 --symlink usr/bin /sbin \
    --ro-bind "${C}/etc" /etc --ro-bind "${C}/usrlocal" /usr/local --ro-bind "${C}/run" /run \
    --ro-bind "${C}/home" /home --bind "${C}/workspace" /workspace \
    --ro-bind "${C}/stubs" /stubs --ro-bind "${C}/tools" /tools --ro-bind "${C}/fixtures" /fixtures \
    --ro-bind "${REACH:-${S}/probe-reach.sh}" /probe.sh --proc /proc --dev /dev --tmpfs /tmp "$@" --remount-ro / --remount-ro /dev \
    --setenv HOME /home/agent --setenv MISE_TRUSTED_CONFIG_PATHS /workspace \
    --setenv PATH /stubs:/usr/local/bin:/tools /usr/bin/bash /probe.sh 2>"${S}/err")
  RC=$?
}

# (1) a clean owner
mk_owner 4242 /home/owner; users '[{"name":"owner","paths":["/usr/local/bin/host-tool"]}]'; run_reach
t_pass "declared-user owner" "uid 4242 gid 4242, home /home/owner 0700"
t_pass declared-user-hooks
t_pass exec-reach "no agent-controlled node"
t_rc 0 "a clean users[]-only owner"
# the same owner named twice over (users[] and an entry) is one declared user
mk_owner 4242 /home/owner
printf '{"tools":[],"users":[{"name":"owner"}],"daemons":[{"name":"d","user":"owner","start":"true","health":"true"}]}\n' > "$(g /etc/rip-cage/boot.json)"
run_reach
if [ "$(grep -c '] floor: declared-user owner ' <<<"$OUT")" = 1 ]; then pass "users[] and daemons[].user are one set"
else fail "expected one declared-user owner line: $(grep -F 'declared-user' <<<"$OUT")"; fi

# (2) each refusal
mk_owner 0 /home/owner; users '[{"name":"owner"}]'; run_reach
t_fail "declared-user owner" "uid 0"
mk_owner 4242 /home/owner; users '[{"name":"agent"}]'; run_reach
t_fail "declared-user agent" "is agent's"
mk_owner 4242 /srv/owner; users '[{"name":"owner"}]'; run_reach
t_fail "declared-user owner" "home /srv/owner is not a direct child of /home"
# (rip-cage-sk79.25) no passwd line; a home another uid owns; agent in the user's group
mk_owner 4242 /home/owner; users '[{"name":"owner"}]'; : > "$C/stubs/owner.pw"; run_reach
t_fail "declared-user owner" "not in passwd"
mk_owner 4242 /home/owner; users '[{"name":"owner"}]'; echo '/home/owner 4243' > "$C/stubs/uids"; run_reach
t_fail "declared-user owner" "home /home/owner is owned by uid 4243, not owner"
mk_owner 4242 /home/owner; users '[{"name":"owner"}]'
printf '%s\n' '#!/bin/sh' \
  'case "$1" in -un) echo agent;; -u|-g) echo 1000;; -G) echo "1000 4242";; esac' > "$C/stubs/id"; run_reach
t_fail "declared-user owner" "agent is in group 4242, the user's primary group"
# a malformed sibling array must not hide a valid users[] owner (reads as "no user")
for d in '{"tools":[],"multiplexers":7,"users":[{"name":"owner"}]}' '{"tools":[],"daemons":"x","users":[{"name":"owner"}]}'; do
  mk_owner 4242 /home/owner; printf '%s\n' "$d" > "$(g /etc/rip-cage/boot.json)"; run_reach
  t_fail declared-user "cannot read the declared users"
done

# (3) a planted agent-writable node on the PATH
mk_owner 4242 /home/owner; users '[{"name":"owner"}]'
: > "$C/workspace/evil"; ln -s /workspace/evil "$(g /usr/local/bin/evil)"; run_reach
t_fail exec-reach "/usr/local/bin/evil: /workspace"

# a link to nothing on the PATH fails: agent may be able to create its target
mk_owner 4242 /home/owner; users '[{"name":"owner"}]'
ln -s /fixtures/nothing "$(g /usr/local/bin/gone)"; run_reach
t_fail exec-reach "/usr/local/bin/gone: /fixtures/nothing does not exist (dangling link"

# (4) no declared user: no declared-user lines, no exec-reach
for d in '{"tools":[]}' '{"tools":[],"users":[]}'; do
  mk; printf '%s\n' "$d" > "$(g /etc/rip-cage/boot.json)"; : > "$C/workspace/evil"
  ln -s /workspace/evil "$(g /usr/local/bin/evil)"; run_probe
  t_absent declared-user; t_absent exec-reach; t_rc 0 "no declared user ($d)"
done

# A users[] the probe cannot read refuses the boot; it never reads as "no user"
# (a Dockerfile can write boot.json without rc-boot-merge).
for d in '"owner"' 'null' '{"name":"owner"}' '["owner"]' '[{}]' '[{"name":7}]' '[{"name":""}]' \
  '[{"name":"owner\n"}]' '[{"name":"owner","path":[]}]' '[{"name":"owner","paths":"/a"}]' \
  '[{"name":"owner","paths":["rel"]}]' '[{"name":"owner","paths":["/a/../b"]}]' \
  '[{"name":"owner","paths":["/a//b"]}]' '[{"name":"owner","paths":["/a/"]}]'; do
  mk_owner 4242 /home/owner; users "$d"; run_probe
  t_fail "declared-user users[]" "users[]"
done

echo "--- exec-reach trees (rip-cage-sk79.18)"
CLASSES="python rip-cage-lib loader owner-paths"
mk_trees() {
  mk_owner 4242 /home/owner; users '[{"name":"owner","paths":["/fixtures/owner"]}]'
  : > "$C/workspace/plant"; mkdir -p "$C/workspace/plantdir"
}
# only CLASS DETAIL: that class's line fails naming DETAIL; the other three pass.
only() {
  local _c
  for _c in $CLASSES; do
    if [ "$_c" = "$1" ]; then t_fail "exec-reach $_c" "$2"; else t_pass "exec-reach $_c"; fi
  done
}

mk_trees; run_reach
for c in $CLASSES; do t_pass "exec-reach $c" "no agent-controlled node"; done
t_rc 0 "clean trees"

# one writable node per class
plant() { mk_trees; run_reach --bind "$C/workspace/plant" "$1"; }
plant /fixtures/pylib/pkg/mod.py; only python "/fixtures/pylib/pkg/mod.py: is writable by agent"
t_rc 1 "a planted sys.path file"
mk_trees; run_reach --bind "$C/workspace/plantdir" /fixtures/pylib/pkg
only python "/fixtures/pylib/pkg: is writable by agent"
plant /usr/local/lib/rip-cage/helper.py; only rip-cage-lib "/usr/local/lib/rip-cage/helper.py: is writable by agent"
plant /fixtures/lib/sub/libx.so; only loader "/fixtures/lib/sub/libx.so: is writable by agent"
plant /fixtures/confdir/liby.so; only loader "/fixtures/confdir/liby.so: is writable by agent"
plant /etc/ld.so.conf.d/x.conf; only loader "/etc/ld.so.conf.d/x.conf: is writable by agent"
plant /etc/ld.so.conf; only loader "/etc/ld.so.conf is writable by agent"
mk_trees; : > "$C/etc/ld.so.cache"; run_reach --bind "$C/workspace/plant" /etc/ld.so.cache
only loader "/etc/ld.so.cache is writable by agent"
plant /fixtures/owner/bin/door; only owner-paths "/fixtures/owner/bin/door: is writable by agent"
# the parent of a tree counts
mk_trees; run_reach --bind "$C/fixtures" /fixtures
t_fail "exec-reach python" "/fixtures is writable by agent"; t_pass "exec-reach rip-cage-lib"

# ld.so.preload: it and its targets are walked; a root-owned one naming none
# passes (human ruling 2026-12-25, rip-cage-g917; it failed for existing before)
mk_trees; : > "$C/etc/ld.so.preload"; run_reach
for c in $CLASSES; do t_pass "exec-reach $c"; done
mk_trees; printf '/workspace/plant\n' > "$C/etc/ld.so.preload"; run_reach
t_fail "exec-reach loader" "/workspace is writable by agent"
# a root-owned file whose libraries are root-owned passes (rip-cage-g917), over
# a link on the way and with either separator the loader takes. The stub root's own
# programs load the file too, so the libraries are copies of a real one; where one
# cannot load, ld.so's complaint fails every tree line, and only loader is judged.
RLIB=$(ldd /usr/bin/bash | awk '$2 == "=>" && $3 ~ /^\// { print $3; exit }')
[ -f "$RLIB" ] || fail "no shared library to copy from ldd /usr/bin/bash"
preload() {
  mk_trees; printf '%s\n' "$1" > "$C/etc/ld.so.preload"
  cp -L "$RLIB" "$C/fixtures/lib/sub/libx.so"; cp -L "$RLIB" "$C/fixtures/confdir/liby.so"
  cp -L "$RLIB" "$C/workspace/plant"; mkdir "$C/fixtures/shared"
}
preload "# jemalloc"$'\n'"/fixtures/lib/sub/libx.so:/fixtures/confdir/liby.so"; run_reach
for c in $CLASSES; do t_pass "exec-reach $c"; done
t_rc 0 "a root-owned preload"
preload /fixtures/lib/link.so; ln -s sub/libx.so "$C/fixtures/lib/link.so"; run_reach
t_pass "exec-reach loader"
# each way it is not all root's fails
PL="/etc/ld.so.preload: "
preload /fixtures/lib/sub/libx.so; run_reach --bind "$C/workspace/plant" /fixtures/lib/sub/libx.so
t_fail "exec-reach loader" "${PL}names /fixtures/lib/sub/libx.so: /fixtures/lib/sub/libx.so is writable by agent"
preload /fixtures/shared/a.so; cp -L "$RLIB" "$C/workspace/plantdir/a.so"
run_reach --bind "$C/workspace/plantdir" /fixtures/shared
only loader "${PL}names /fixtures/shared/a.so: /fixtures/shared is writable by agent"
preload "/fixtures/confdir/liby.so /fixtures/confdir/link.so"
ln -s /workspace/plant "$C/fixtures/confdir/link.so"; run_reach
t_fail "exec-reach loader" "${PL}names /fixtures/confdir/link.so: /workspace is writable by agent"
preload /fixtures/lib/none.so; run_reach
t_fail "exec-reach loader" "${PL}names /fixtures/lib/none.so: /fixtures/lib/none.so does not exist"
preload /fixtures/confdir/gone.so; ln -s /fixtures/nothing "$C/fixtures/confdir/gone.so"; run_reach
t_fail "exec-reach loader" "${PL}names /fixtures/confdir/gone.so: /fixtures/nothing does not exist"
preload libx.so; run_reach
t_fail "exec-reach loader" "${PL}names libx.so, which is not an absolute path"
# the host's root is a third uid here: neither root nor agent
preload /fixtures/shared/b.so; : > "$C/fixtures/shared/b.so"
run_reach --ro-bind "$RLIB" /fixtures/shared/b.so
only loader "${PL}names /fixtures/shared/b.so: /fixtures/shared/b.so is not owned by root"
preload ""; : > "$C/workspace/plant"; run_reach --bind "$C/workspace/plant" /etc/ld.so.preload
only loader "${PL}/etc/ld.so.preload is writable by agent"
preload ""; chmod 000 "$C/etc/ld.so.preload"; run_reach; chmod 644 "$C/etc/ld.so.preload"
only loader "/etc/ld.so.preload: cannot be read"
# a config that names a dir agent can create
mk_trees; printf '/workspace/notyet\n' > "$C/etc/ld.so.conf.d/x.conf"; run_reach
only loader "/workspace is writable by agent"

# symlinks: the target is judged and a linked dir is walked; a masked unit
# (/dev/null), a loop and a link to nothing agent can create are fine
mk_trees; ln -s /workspace/plant "$C/fixtures/pylib/sitecustomize.py"; run_reach
only python "/fixtures/pylib/sitecustomize.py: /workspace is writable by agent"
mk_trees; mkdir -p "$C/fixtures/shared"; : > "$C/fixtures/shared/a.py"; ln -s ../shared "$C/fixtures/pylib/linked"
run_reach --bind "$C/workspace/plant" /fixtures/shared/a.py
only python "/fixtures/shared/a.py: is writable by agent"
mk_trees; ln -s /dev/null "$C/fixtures/lib/masked.service"; ln -s /fixtures/nothing "$C/fixtures/pylib/dangling"
ln -s .. "$C/fixtures/lib/sub/up"; run_reach
for c in $CLASSES; do t_pass "exec-reach $c"; done
mk_trees; ln -s /workspace/plant "$C/fixtures/owner/bin/link"; run_reach
only owner-paths "/fixtures/owner/bin/link: /workspace is writable by agent"
# a declared path that is not there is named; a user with no paths passes
mk_trees; users '[{"name":"owner","paths":["/fixtures/owner/none"]}]'; run_reach
t_pass "exec-reach owner-paths" "not present: /fixtures/owner/none"
# ... and warned about, every one of them, without changing the verdict (rip-cage-g917)
W="WARNING floor: exec-reach owner-paths — "
t_has "${W}/fixtures/owner/none does not exist" "a missing users[].paths entry warns"
t_rc 0 "a missing users[].paths entry"
mk_trees; users '[{"name":"owner","paths":["/fixtures/n1","/fixtures/n2","/fixtures/n3","/fixtures/n4","/fixtures/owner"]}]'
run_reach --bind "$C/workspace/plant" /fixtures/owner/bin/door
for n in 1 2 3 4; do t_has "${W}/fixtures/n${n} does not exist" "missing entry ${n} of 4 warns beside a failure"; done
only owner-paths "/fixtures/owner/bin/door: is writable by agent"
# no warning for a path that is there, a dangling link inside it, or python's absent zip
mk_trees; ln -s /fixtures/nothing "$C/fixtures/owner/bin/dangling"; run_reach
if grep -q '^WARNING' <<<"$OUT"; then fail "a present users[].paths entry warned: $(grep '^WARNING' <<<"$OUT")"
else pass "a present users[].paths entry prints no WARNING"; fi
mk_trees; users '[{"name":"owner"}]'; run_reach
t_pass "exec-reach owner-paths" "0 tree(s)"
# an interpreter that will not name its sys.path is not a pass
mk_trees; printf '#!/bin/sh\nexit 1\n' > "$C/stubs/python"; run_reach
t_fail "exec-reach python" "cannot read sys.path"

# fail closed: what the walker cannot read or list is never a pass. Modes go back
# after each run, so mk can remove the fixture.
# A loader dir agent cannot list would hide the library dirs its files name.
mk_trees; chmod 000 "$C/etc/ld.so.conf.d"; run_reach; chmod 755 "$C/etc/ld.so.conf.d"
only loader "/etc/ld.so.conf.d: cannot be read"
mk_trees; mkdir "$C/fixtures/incdir"; printf 'include /fixtures/incdir/*.conf\n' > "$C/etc/ld.so.conf"
chmod 000 "$C/fixtures/incdir"; run_reach; chmod 755 "$C/fixtures/incdir"
only loader "/fixtures/incdir: cannot be read"
# an include whose dir part has a wildcard is expanded (rip-cage-pzsz): each
# matched file is walked, and what could hide or add a match is not a pass
mk_inc() {
  mk_trees; mkdir -p "$C/fixtures/inc/a" "$C/fixtures/inc/b" "$C/fixtures/incdir"
  : > "$C/fixtures/incdir/libz.so"
  printf 'include /fixtures/inc/*/x.conf\n' > "$C/etc/ld.so.conf"
  printf '/fixtures/incdir\n' > "$C/fixtures/inc/b/x.conf"
}
mk_inc; run_reach
t_pass "exec-reach loader" "no agent-controlled node"
mk_inc; run_reach --bind "$C/workspace/plant" /fixtures/incdir/libz.so
only loader "/fixtures/incdir/libz.so: is writable by agent"
mk_inc; run_reach --bind "$C/workspace/plantdir" /fixtures/inc/a
only loader "/fixtures/inc/a is writable by agent"
mk_inc; mkdir "$C/workspace/plantdir/c"; run_reach --bind "$C/workspace/plantdir" /fixtures/inc
only loader "/fixtures/inc: /fixtures/inc is writable by agent"
for d in inc inc/b; do
  mk_inc; chmod 000 "$C/fixtures/$d"; run_reach; chmod 755 "$C/fixtures/$d"
  only loader "/fixtures/$d: cannot be read"
done
mk_inc; chmod 000 "$C/fixtures/inc/b/x.conf"; run_reach; chmod 644 "$C/fixtures/inc/b/x.conf"
only loader "/fixtures/inc/b/x.conf: cannot be read"
# list but not enter: the match is seen and cannot be opened
mk_inc; printf 'include /fixtures/inc/*/*.conf\n' > "$C/etc/ld.so.conf"
chmod 444 "$C/fixtures/inc/b"; run_reach; chmod 755 "$C/fixtures/inc/b"
only loader "/fixtures/inc/b/x.conf: cannot be read"
mk_trees; chmod 000 "$C/etc/ld.so.conf"; run_reach; chmod 644 "$C/etc/ld.so.conf"
only loader "/etc/ld.so.conf: cannot be read"
mk_trees; printf '#!/bin/sh\necho "find: boom" >&2\nexit 1\n' > "$C/stubs/find"; chmod +x "$C/stubs/find"
run_reach --ro-bind "$C/stubs/find" /usr/bin/find
for c in $CLASSES; do t_fail "exec-reach $c" "find could not walk the tree: find: boom"; done
# enter but not list (0711 to agent; the fixture's agent is the owner, so 0111)
mk_trees; chmod 111 "$C/fixtures/owner/bin"; run_reach; chmod 755 "$C/fixtures/owner/bin"
only owner-paths "/fixtures/owner/bin: agent can enter but not list it"
# a declared path behind a closed dir passes, and is not called absent
mk_trees; mkdir "$C/fixtures/owner/closed"; users '[{"name":"owner","paths":["/fixtures/owner/closed/x"]}]'
chmod 000 "$C/fixtures/owner/closed"; run_reach; chmod 755 "$C/fixtures/owner/closed"
t_pass "exec-reach owner-paths" "0 tree(s) (not reachable by agent: /fixtures/owner/closed/x)"
# users[] the probe cannot read, beside a user a daemon declares
mk_trees; printf '{"tools":[],"users":[{"name":"owner","paths":"/a"}],"daemons":[{"name":"d","user":"owner","start":"true","health":"true"}]}\n' > "$(g /etc/rip-cage/boot.json)"
run_reach
only owner-paths "cannot read users[].paths"

# owned by agent, not writable: the fixture's one foreign uid is the host's root
# (65534 in the namespace), so this copy takes agent as 65534 and binds a
# host-root file into a tree. /usr is that uid too, so rip-cage-lib moves.
reach_copy "${S}/probe-owned.sh" 65534
sed -i 's#^  _rc_floor_rclib=.*#  _rc_floor_rclib=/fixtures/rclib#' "${S}/probe-owned.sh"
for pair in python:/fixtures/pylib/pkg/mod.py rip-cage-lib:/fixtures/rclib/helper.py \
  loader:/fixtures/lib/sub/libx.so owner-paths:/fixtures/owner/bin/door; do
  mk_trees; mkdir -p "$C/fixtures/rclib"; : > "$C/fixtures/rclib/helper.py"
  REACH="${S}/probe-owned.sh" run_reach --ro-bind /usr/bin/true "${pair#*:}"
  only "${pair%%:*}" "${pair#*:}: is owned by agent"
done

# no declared user: none of the new lines, whatever the trees hold
mk_trees; printf '{"tools":[]}\n' > "$(g /etc/rip-cage/boot.json)"; : > "$C/etc/ld.so.preload"; run_reach
for c in $CLASSES; do t_absent "exec-reach $c"; done
t_rc 0 "no declared user with a preload file"

echo ""
if [ "$FAILURES" -eq 0 ]; then echo "=== all floor-probe-source cases PASS ==="; exit 0; fi
echo "=== ${FAILURES} floor-probe-source case(s) FAILED ==="; exit 1

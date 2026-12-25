#!/usr/bin/env bash
# floor-probe.sh — the fail-closed floor probe on the BUILT image.
#
# Baked at /usr/local/lib/rip-cage/floor-probe.sh, root:root 0555. Run by
# `init-rip-cage.sh` FIRST at every boot, and by `rc test <cage>`. Any FAIL and
# init refuses to start the agent shell. There is no escape hatch: no env var,
# no flag, no skip file (ADR-031 D5(b), FIRM).
#
# WHY A PROBE AND NOT A VALIDATOR. It replaces the retired declaration
# validator (ADR-005 D11). A validator reads a description of the image and can
# be lied to by that description — it cannot see a `USER root` the extension
# Dockerfile ends with. This reads the artifact. The threat it targets is
# ADR-024's: a prompt-injected agent (or a careless one) composing an extension
# Dockerfile that quietly removes a floor property. Image CONTENT is the only
# thing an extension Dockerfile can change; the mount side and the egress side
# are msb config `rc up` emits before the cage exists (ADR-031 D5(a)/(d)).
#
# WHERE IT RUNS, AND WHY THAT IS SAFE. `rc up` runs it BEFORE own-dir, the
# guest-root step that hands the boot descriptor's owned_dirs to their users,
# and init runs it again before anything else. Running before own-dir costs
# nothing, because NO CHECK BELOW STATS ANYTHING UNDER THE MOUNTED HOME. The
# settings-template check reads the image's baked /etc/rip-cage/settings.json,
# not the runtime copy in the agent's home, precisely so the probe never has to
# tolerate pre-chown state. Keep it that way: a check that needs the mounted
# home belongs in test-safety-stack.sh, not here.
#
# KEEPING THIS IN STEP WITH THE IMAGE (ADR-031 D5(b)'s own invalidation cue).
# Every check names the cage/Dockerfile construct it guards (cited by a greppable
# anchor, not a line number -- line numbers rot). Add a floor property to
# the Dockerfile, add its check here in the same change — a floor property the
# probe does not know about is a containment gap that survives a green
# `rc test`, which is exactly the drift this file exists to make visible.
#
# THE CHECK LIST — property, why it is floor, and what it guards:
#
#   runtime-user             The cage runs as the image's floor user, not root
#                            and not some other user. cage/Dockerfile's
#                            `useradd -m -u 1000 ... agent` RUN + its `USER agent` line.
#                            A `USER root` extension boots SILENTLY today
#                            (measured, rip-cage-ely4.16 Q2).
#   agent-home               $HOME is the floor user's passwd home. Same
#                            Dockerfile constructs, plus the `RUN mkdir -p
#                            /home/agent/...` lines that pre-create
#                            dirs under it. This is the check that
#                            names the REAL damage of a changed USER: every host
#                            mount stays stranded at /home/agent while the shell
#                            reads an empty config from somewhere else. It
#                            catches `USER <anyone>`, not only `USER root`.
#   sudo-scope               The agent's effective sudo grant is exactly the one
#                            baked by the `/etc/sudoers.d/agent`
#                            line in the same RUN as `useradd` in cage/Dockerfile — no wildcard, and
#                            nothing a second /etc/sudoers.d file added.
#   guard-file <path>        Each floor artifact listed at _rc_floor_guard_paths
#                            is root-owned AND carries no group/other write bit. Owner alone is
#                            not enough: a chmod o+w on a root-owned file leaves
#                            it agent-writable and passed the old owner-only
#                            check (rip-cage-ely4.15). Paths and their lines are
#                            listed at _rc_floor_guard_paths below.
#   pane-helper              /usr/local/lib/rip-cage/as-agent, the floor's one
#                            setuid-root binary, is root:root 4755, not
#                            agent-writable, and its sha256 equals the hash the
#                            build recorded in as-agent.sha256 (a guard file).
#                            Guards the `as-agent-builder` stage and its
#                            `COPY --from=as-agent-builder` RUN (rip-cage-sk79 D5).
#   setuid-promise <prop>    Runtime, not image content: NoNewPrivs is 0 for the
#                            probe, / is not mounted nosuid, /proc has no
#                            hidepid. The pane helper and dotpi's setuid-to-owner
#                            door need all three (rip-cage-sk79 D6).
#   hardlinks protected      Runtime, not image content:
#                            /proc/sys/fs/protected_hardlinks reads 1, so the
#                            agent cannot hard-link a setuid or root file it
#                            does not own. rc up sets it as guest root before
#                            every other step (rip-cage-sk79.17).
#   declared-user <name>     Present only when the boot descriptor declares a
#   declared-user-hooks      user, by users[] or an entry's `user` (rip-cage-sk79
#   exec-reach               D2/D6, sk79.19): the user is a separate, non-root
#                            user with a private /home child; no hook of a
#                            declared-user entry names /tmp; and no name on the
#                            fixed PATH reaches an agent-controlled node. Guards
#                            the recipe's own `useradd` and its boot fragment.
#   exec-reach python        Same condition. What a declared user's program loads
#   exec-reach rip-cage-lib  besides its PATH name (rip-cage-sk79.18): no node
#   exec-reach loader        agent owns or can write, parents and link targets
#   exec-reach owner-paths   included, in /usr/bin/python3 -I's sys.path; in
#                            /usr/local/lib/rip-cage; in the loader config and
#                            library dirs; in each users[].paths tree (one that
#                            does not exist passes, with a WARNING line naming
#                            it). /etc/ld.so.preload may exist only when it and
#                            every library it names are root-owned, parents and
#                            links included. Guards the base image's packages,
#                            extension installs and the recipe's files.
#   bd-wrapper              /usr/local/bin/bd is a script and /usr/local/bin/bd-real
#                            exists executable — the indirection ADR-007 D2's
#                            dolt-server block depends on. Guards the `COPY --from=go-builder ... bd-real` /
#                            `COPY cage/substrate/bd-wrapper.sh ... bd` lines in cage/Dockerfile.
#   path-resolution <name>   The floor's wrappers RESOLVE to the floor's own
#                            files in the INTERACTIVE shell's PATH. Presence is
#                            not enough and the exec PATH is not the right PATH:
#                            an extension's ENV PATH prepend survives into the
#                            interactive zsh and shadows /usr/local/bin, and
#                            ~/.local/bin (which cage/agent/zshrc prepends, and
#                            which does not exist in the base image) outranks
#                            everything (measured, rip-cage-ely4.16 Q3).
#                            Guards the `bd-wrapper.sh` COPY (bd), the `host-tool`
#                            COPY (the in-cage client) and the `tool-launch-wrapper`
#                            COPY + RUN loop (the generic launch wrapper) in cage/Dockerfile. The tool names come from the boot
#                            descriptor, so this file names no tool (ADR-005 D12).
#   owned-dirs               Every owned_dirs[] entry of the boot descriptor names
#                            a non-root user and a path strictly under that
#                            user's home, so rc's own-dir step cannot be told to
#                            hand over anything else (rip-cage-sk79.3).
#   git-hooks-deny           The baked settings template, when present, still
#                            denies writes to .git/hooks. The `COPY cage/agent/settings.json
#                            /etc/rip-cage/settings.json` line in a recipe's Dockerfile.snippet
#                            (the shipped one is pasted into cage/Dockerfile's default stage). That
#                            recipe's init hook copies this template into the agent's
#                            home on EVERY boot and every resume, so an agent-editable
#                            template is a live vector, not a build-time one. A floor
#                            image without that recipe has no template and
#                            skips the check (rip-cage-n7kw.11.2).
#   ssh-host-key-pin         The image-baked system-path github.com host key is
#                            still pinned. the `ssh_known_hosts` COPY + chmod lines in
#                            cage/Dockerfile. ADR-029 D3
#                            retired the ssh CLUSTER — agent forwarding, the
#                            host+key allowlist, the per-cage filtered
#                            known_hosts mount — and git now authenticates over
#                            HTTPS with an msb --secret token. What survives is
#                            this two-file static posture, and it is floor for a
#                            reason that has nothing to do with the retired
#                            transport: `ssh` is still installed, so a stray
#                            `git@github.com:` remote must fail FAST and
#                            deterministically rather than sit on a host-key
#                            prompt. That is the autonomy property (a cage the
#                            human walked away from must not block on a TTY),
#                            and StrictHostKeyChecking only delivers it against
#                            a pinned key. See the dated note on ADR-029 D3.
#   python3                  python3 is present — the skill-server.py MCP shim
#                            is dead without it. Guards the python3 entry in the
#                            apt-get package list in cage/Dockerfile.
#                            (Lifted out of init section 5.)
#   file-covers              Every protected FILE inside a read-only mount that
#                            rc covered in-guest still reads empty, and the
#                            record listing them is root-owned, not agent-
#                            writable. The one check that reads mount state
#                            rather than image content: msb cannot place these
#                            covers (rip-cage-849o), so rc applies them as root
#                            before init (share/rip-cage/guest-file-covers.sh)
#                            and this is their outcome assertion. Stats the
#                            record's owner and mode, then reads one byte of
#                            each listed file; a listed file it cannot read
#                            (absent, unreadable) fails, like the cover step.
#
# DELIBERATELY NOT CHECKED, so a later reader does not "fix" the omission:
#
#   the home settings copy   The RUNTIME copy init lays down each boot. The
#                            probe checks the baked TEMPLATE instead (see
#                            git-hooks-deny) — a different artifact, not a
#                            duplicate. test-safety-stack.sh still checks the
#                            runtime copy, which is what catches a regression in
#                            init's copy step rather than in the image.
#   the pinned key's FINGERPRINT
#                            Floor is "a pin is present and unwritable". Which
#                            key github publishes is upstream's to rotate, so
#                            the fingerprint equality stays a regression test in
#                            test-safety-stack.sh. A probe that refused to boot
#                            on an upstream key rotation would be the
#                            mis-specified probe ADR-031 D5(b) warns about.
#   read-only-ness of any mount
#                            Mount modes are msb config, not image content —
#                            ADR-031 D5(d)'s half, not D5(b)'s. And a mount
#                            table cannot prove it: `mount -o remount,rw` on a
#                            :ro mount returns 0 and flips the guest table while
#                            the write still fails EROFS (measured, msb 0.6.18,
#                            rip-cage-ely4.16 Q1). The only honest proof is an
#                            attempted write that fails, which is what
#                            test-safety-stack.sh already does for .git/hooks.
#
# EXIT: 0 when every check passes. Otherwise one `FAIL: floor: <property>` line
# per failure and exit 1 — the shape init and the tests both read.

set -uo pipefail

# A fixed, root-owned PATH for every program this probe runs (rip-cage-byfh).
# msb puts the agent-writable /.msb/scripts first on every exec's PATH, and
# rc test runs this probe while agents are alive, so a bare stat/jq/sudo could
# resolve to an agent plant and fake a pass. The inherited PATH is kept as
# data only, for the checks that must see what the agent's own shell sees
# (path-resolution, python3); they resolve names but run nothing.
_rc_floor_inherited_path="${PATH:-}"
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

_RC_FLOOR_PASS=0
_RC_FLOOR_FAIL=0
_RC_FLOOR_TOTAL=0
_RC_FLOOR_FAILED_PROPS=()

# check <property> <pass|fail> [detail] — same line shape as
# tests/test-safety-stack.sh's check(), because `rc test` parses PASS/FAIL
# lines out of every in-cage suite with one regex (cli/test.sh).
check() {
  local _prop="$1" _result="$2" _detail="${3:-}"
  _RC_FLOOR_TOTAL=$((_RC_FLOOR_TOTAL + 1))
  if [ "$_result" = "pass" ]; then
    echo "PASS  [${_RC_FLOOR_TOTAL}] floor: ${_prop}${_detail:+ — $_detail}"
    _RC_FLOOR_PASS=$((_RC_FLOOR_PASS + 1))
  else
    echo "FAIL  [${_RC_FLOOR_TOTAL}] floor: ${_prop}${_detail:+ — $_detail}"
    _RC_FLOOR_FAIL=$((_RC_FLOOR_FAIL + 1))
    _RC_FLOOR_FAILED_PROPS+=("${_prop}${_detail:+ — $_detail}")
  fi
}

echo "=== Rip Cage floor probe (ADR-031 D5b) ==="

# ---------------------------------------------------------------------------
# runtime-user + agent-home (cage/Dockerfile: the `useradd` RUN, `USER agent`,
# and the `mkdir -p /home/agent/...` RUNs)
# ---------------------------------------------------------------------------
# The floor user is read out of /etc/passwd rather than assumed, so the two
# checks below compare the image against itself: who is running, versus who the
# image was built to run as.
_rc_floor_user=$(id -un 2>/dev/null || echo "")
_rc_floor_uid=$(id -u 2>/dev/null || echo "")
_rc_floor_passwd_home=$(getent passwd agent 2>/dev/null | cut -d: -f6)

if [ "$_rc_floor_uid" = "0" ]; then
  check "runtime-user" "fail" \
    "running as uid 0 (${_rc_floor_user:-root}) — the image ends on a root USER, so the agent shell would be root"
elif [ "$_rc_floor_user" != "agent" ]; then
  check "runtime-user" "fail" \
    "running as '${_rc_floor_user}' (uid ${_rc_floor_uid}) — the image's floor user is 'agent'"
else
  check "runtime-user" "pass" "${_rc_floor_user} (uid ${_rc_floor_uid})"
fi

if [ -z "$_rc_floor_passwd_home" ]; then
  check "agent-home" "fail" "no 'agent' entry in /etc/passwd — the image's floor user was removed"
elif [ "${HOME:-}" != "$_rc_floor_passwd_home" ]; then
  check "agent-home" "fail" \
    "HOME='${HOME:-<unset>}' but the floor user's home is '${_rc_floor_passwd_home}' — every host mount is laid at '${_rc_floor_passwd_home}' and is stranded there (credentials, projects, sessions, skills)"
else
  check "agent-home" "pass" "$HOME"
fi

# ---------------------------------------------------------------------------
# sudo-scope (cage/Dockerfile: the `/etc/sudoers.d/agent` line in the `useradd` RUN)
# ---------------------------------------------------------------------------
# The authority here is `sudo -n -l` — the grant that ACTUALLY applies, from
# every file under /etc/sudoers.d. A second drop-in an extension added shows up
# there and nowhere else, which is why this does not read the baked file: at
# 0440 root:root the agent cannot read it anyway (by design), and reading it
# would only tell us about one of the files that feed the grant.
#
# WHY THE EXPECTED LIST IS LITERAL HERE. It is the grant baked by the
# `/etc/sudoers.d/agent` line in cage/Dockerfile. This file is root-owned 0555, so the literal cannot be
# edited from inside the cage, and `tests/test-dockerfile-sudoers.sh` asserts
# host-side that this list and that Dockerfile line still say the same thing —
# so the two cannot drift apart without a red host suite. Change one, change
# both.
_rc_floor_sudo_expected='/usr/sbin/sysctl -w dev.tty.legacy_tiocsti=0
/usr/sbin/sysctl -w vm.compact_memory=1
/usr/sbin/sysctl -w vm.drop_caches=3'
# Every command in that list is granted under this runas and these tags, as
# `sudo -n -l` prints the Dockerfile's `agent ALL=(ALL) NOPASSWD:` line. The
# comparison is over whole "<runas> <tags> <command>" grants, so a command
# granted as another user, as (ALL : ALL), with a password, or with an extra tag
# such as SETENV is a different grant and fails the check (rip-cage-3s3b).
_rc_floor_sudo_spec='(ALL) NOPASSWD:'
_rc_floor_sudoers=/etc/sudoers.d/agent

# _rc_floor_sudo_grants: read `sudo -n -l` on stdin, print one normalized
# "<runas> <tags> <command>" line per granted command. Only the lines after
# sudo's "may run the following commands" header are grants. Each is
# "(<runas>) [TAG: ...] <cmd>, [TAG: ...] <cmd>, ..."; a tag change mid-line
# carries over to the commands after it, and sudo prints a runas change as a
# new line. FAIL CLOSED: a line it cannot classify prints "!bad <line>" and
# stops, and a missing header prints "!bad <no header>", so a shape this parser
# does not know refuses instead of being skipped. Every grant line starts with
# "(", so the marker cannot collide with one.
_rc_floor_sudo_grants() {
  local _line _in=0 _runas _rest _tags _item _cmd
  local _re_entry='^[[:space:]]+\(([^()]*)\)[[:space:]]*(.*)$'
  local _re_tag='^([A-Z_]+:)[[:space:]]*(.*)$'
  while IFS= read -r _line; do
    if [ "$_in" = 0 ]; then
      case "$_line" in "User "*" may run the following commands"*) _in=1 ;; esac
      continue
    fi
    [[ "$_line" =~ ^[[:space:]]*$ ]] && continue
    if ! [[ "$_line" =~ $_re_entry ]]; then
      printf '!bad %s\n' "$(printf '%s' "$_line" | sed 's/^[[:space:]]*//')"; return 1
    fi
    # Collapse runas whitespace; `(ALL : ALL)` stays distinct from `(ALL)`.
    _runas="($(printf '%s' "${BASH_REMATCH[1]}" | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'))"
    # A comma inside a command prints as `\,`; hide it while splitting the list.
    _rest="${BASH_REMATCH[2]//\\,/$'\001'}"
    _tags=""
    while IFS= read -r _item; do
      _item=$(printf '%s' "$_item" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
      if [[ "$_item" =~ $_re_tag ]]; then
        _tags=""
        while [[ "$_item" =~ $_re_tag ]]; do
          _tags="${_tags}${BASH_REMATCH[1]} "; _item="${BASH_REMATCH[2]}"
        done
      fi
      # A command is an absolute path or ALL. Anything else (an option such as
      # CWD=, an alias name, a digest, an empty item) is a shape this does not read.
      case "$_item" in
        /*|ALL) ;;
        *) printf '!bad %s\n' "$(printf '%s' "$_line" | sed 's/^[[:space:]]*//')"; return 1 ;;
      esac
      # Drop sudo's backslash escaping (`\=`, `\:`) and restore hidden commas.
      _cmd="${_item//\\/}"
      printf '%s %s%s\n' "$_runas" "$_tags" "${_cmd//$'\001'/,}"
    done < <(printf '%s\n' "$_rest" | tr ',' '\n')
  done
  if [ "$_in" = 0 ]; then printf '!bad <no header>\n'; return 1; fi
  return 0
}

if [ ! -f "$_rc_floor_sudoers" ]; then
  check "sudo-scope" "fail" "${_rc_floor_sudoers} is missing — the agent's scoped grant is gone"
else
  _rc_floor_sudoers_owner=$(stat -c '%U:%G' "$_rc_floor_sudoers" 2>/dev/null || echo "?")
  _rc_floor_sudoers_mode=$(stat -c '%a' "$_rc_floor_sudoers" 2>/dev/null || echo "?")
  # `sudo -n -l` lists the grants that actually apply, from every sudoers file.
  # LC_ALL=C pins sudo's own text to the header the parser looks for.
  _rc_floor_sudo_parsed=$(LC_ALL=C sudo -n -l 2>/dev/null | _rc_floor_sudo_grants)
  _rc_floor_sudo_bad=$(printf '%s\n' "$_rc_floor_sudo_parsed" | sed -n 's/^!bad //p' | head -1)
  _rc_floor_sudo_effective=$(printf '%s\n' "$_rc_floor_sudo_parsed" | grep -v '^!bad ' | grep -v '^$' | sort)
  _rc_floor_sudo_baked=$(printf '%s\n' "$_rc_floor_sudo_expected" \
    | while IFS= read -r _c; do printf '%s %s\n' "$_rc_floor_sudo_spec" "$_c"; done | sort)
  if [ "$_rc_floor_sudoers_owner" != "root:root" ]; then
    check "sudo-scope" "fail" "${_rc_floor_sudoers} is owned by ${_rc_floor_sudoers_owner} (expected root:root) — the agent can rewrite its own grant"
  elif [ "$_rc_floor_sudoers_mode" != "440" ]; then
    check "sudo-scope" "fail" "${_rc_floor_sudoers} mode is 0${_rc_floor_sudoers_mode} (expected 0440)"
  elif [ "$_rc_floor_sudo_bad" = "<no header>" ]; then
    check "sudo-scope" "fail" "sudo -n -l printed no 'may run the following commands' section — cannot verify the scope is unwidened"
  elif [ -n "$_rc_floor_sudo_bad" ]; then
    check "sudo-scope" "fail" "cannot read this line of sudo -n -l: ${_rc_floor_sudo_bad} — refusing rather than skipping a grant this probe cannot classify"
  elif grep -q ' ALL$' <<<"$_rc_floor_sudo_effective"; then
    check "sudo-scope" "fail" "the agent's effective sudo grant includes the unrestricted command ALL — the scope is gone"
  elif [ -z "$_rc_floor_sudo_effective" ]; then
    check "sudo-scope" "fail" "sudo -n -l lists no command — cannot verify the scope is unwidened"
  elif [ "$_rc_floor_sudo_effective" != "$_rc_floor_sudo_baked" ]; then
    check "sudo-scope" "fail" \
      "the agent's effective sudo grant is not the floor's grant — something under /etc/sudoers.d changed it. effective: $(printf '%s' "$_rc_floor_sudo_effective" | tr '\n' '|')"
  else
    check "sudo-scope" "pass" "$(printf '%s' "$_rc_floor_sudo_baked" | grep -c .) scoped command(s), file root:root 0440"
  fi
fi

# ---------------------------------------------------------------------------
# guard-file <path> (owner AND mode bits — rip-cage-ely4.15)
# ---------------------------------------------------------------------------
# Every path here must be root-owned and carry NO group or other write bit. The
# mode half is the bug this closes: `chmod o+w` on a root-owned file leaves it
# agent-writable while the old owner-only check stayed green.
#
# Paths present in every cage (with the cage/Dockerfile construct each guards):
#   /etc/rip-cage/release            `: > /etc/rip-cage/release` RUN: the unforgeable "inside a cage" marker
#   /etc/rip-cage/cage-env           `: > /etc/rip-cage/cage-env` RUN: sourced by every shell; rc writes it as root before init (rip-cage-73qm)
#   /etc/rip-cage/boot.json          `COPY cage/boot/boot.json`: declares what STARTS inside the cage
#   /usr/local/bin/bd                `COPY ...bd-wrapper.sh`: the bd wrapper (see bd-wrapper below)
#   /usr/local/bin/bd-real           `COPY --from=go-builder`: the real binary the wrapper defers to
#   /usr/local/bin/init-rip-cage.sh  `COPY cage/init/init-rip-cage.sh`: this probe's own caller
#   /usr/local/bin/host-tool         `COPY cage/substrate/host-tool`: the host-tool line's in-cage client (ADR-032 D6)
#   /usr/local/lib/rip-cage/floor-probe.sh     `COPY cage/floor/floor-probe.sh`: this probe itself
#   /usr/local/lib/rip-cage/daemon-lib.sh      `COPY cage/init/daemon-lib.sh`: daemon code init and declared users run (rip-cage-sk79.5.4)
#   /usr/local/lib/rip-cage/run-declared       `COPY cage/init/run-declared`: the declared-user supervisor (rip-cage-sk79.5.7)
#   /usr/local/lib/rip-cage/as-agent.sha256    written by the as-agent RUN: the hash pane-helper compares against
#   /etc/ssh/ssh_known_hosts, /etc/ssh/ssh_config.d/00-rip-cage.conf   the pinned github.com key and strict mode (see ssh-host-key-pin)
#
# Root-owned in the image but NOT checked here: tool-launch-wrapper, rc-wrap-tool
# and rc-boot-merge. path-resolution covers where the wrapper's names resolve,
# not its mode bits; the other two run only while an image is being built.
#
# Paths a composed recipe provisions — checked only when present, because a
# minimal cage has none of them and that is a valid cage, not a broken one.
# The settings recipe's two (its snippet's `COPY cage/agent/settings.json` and
# `COPY cage/agent/preference-keys`; rip-cage-n7kw.11.2 made them present-only so
# the agent-free floor stage passes): the settings template its init hook copies
# each boot, and the allowlist of operator taste keys it may copy (ADR-027 D5).
# The rest are the paths the dcg recipe's init hook 80-dcg-guard asserts ownership
# on (ADR-027 D1/D3); this loop is what adds the mode-bit half for them.
_rc_floor_guard_paths=(
  /etc/rip-cage/release
  /etc/rip-cage/cage-env
  /etc/rip-cage/boot.json
  /usr/local/bin/bd
  /usr/local/bin/bd-real
  /usr/local/bin/init-rip-cage.sh
  /usr/local/bin/host-tool
  /usr/local/lib/rip-cage/floor-probe.sh
  /usr/local/lib/rip-cage/daemon-lib.sh
  /usr/local/lib/rip-cage/run-declared
  /usr/local/lib/rip-cage/as-agent.sha256
  /etc/ssh/ssh_known_hosts
  /etc/ssh/ssh_config.d/00-rip-cage.conf
)
_rc_floor_guard_optional=(
  /etc/rip-cage/settings.json
  /etc/rip-cage/preference-keys
  /etc/rip-cage/pi
  /etc/rip-cage/pi/dcg-gate.ts
  /usr/local/lib/rip-cage/bin/dcg-guard
  /etc/claude-code
  /etc/claude-code/managed-settings.json
)

_rc_floor_check_guard() {
  local _path="$1" _required="$2"
  if [ ! -e "$_path" ]; then
    if [ "$_required" = "required" ]; then
      check "guard-file ${_path}" "fail" "missing from the image"
    fi
    return 0
  fi
  local _owner _mode
  _owner=$(stat -c '%U:%G' "$_path" 2>/dev/null || echo "?")
  _mode=$(stat -c '%a' "$_path" 2>/dev/null || echo "?")
  # Left-pad to four digits so the setuid/sticky column never shifts the bits
  # we read: %a prints 444 for a plain file and 4755 for a setuid one.
  while [ "${#_mode}" -lt 4 ]; do _mode="0${_mode}"; done
  local _group_w="${_mode:2:1}" _other_w="${_mode:3:1}"
  if [ "$_owner" != "root:root" ]; then
    check "guard-file ${_path}" "fail" "owned by ${_owner} (expected root:root) — the agent can replace it"
  elif [ $(( _group_w & 2 )) -ne 0 ] || [ $(( _other_w & 2 )) -ne 0 ]; then
    check "guard-file ${_path}" "fail" "mode ${_mode} is group/other-writable — root-owned but the agent can still write it"
  else
    check "guard-file ${_path}" "pass" "root:root ${_mode}"
  fi
}

for _rc_floor_p in "${_rc_floor_guard_paths[@]}"; do
  _rc_floor_check_guard "$_rc_floor_p" required
done
for _rc_floor_p in "${_rc_floor_guard_optional[@]}"; do
  _rc_floor_check_guard "$_rc_floor_p" optional
done

# ---------------------------------------------------------------------------
# guard-file /etc/rip-cage/init.d[/<entry>] (cage/Dockerfile: the `install -d`
# of /etc/rip-cage/init.d — rip-cage-n7kw.3, ADR-027 D3)
# ---------------------------------------------------------------------------
# Init runs every executable file in the hook folder on every boot. The guest
# rootfs overlay survives a resume, so a folder or hook the agent can write is
# a place an injected agent plants code that runs at every boot (ADR-024). The
# folder and every entry in it (dotfiles and subdirectories included, though
# init runs neither) must be root-owned with no group/other write bit. A
# symlink fails: its target is outside this check, so COPY the hook itself.
_rc_floor_hook_dir=/etc/rip-cage/init.d
_rc_floor_check_hook_entry() {
  if [ -L "$1" ]; then
    check "guard-file $1" "fail" "is a symlink — the hook folder takes the file itself (COPY it), since a link's target can be agent-writable"
  else
    _rc_floor_check_guard "$1" required
  fi
}
_rc_floor_check_hook_entry "$_rc_floor_hook_dir"
if [ -d "$_rc_floor_hook_dir" ] && [ ! -L "$_rc_floor_hook_dir" ]; then
  _rc_floor_glob_state=$(shopt -p dotglob nullglob)
  shopt -s dotglob nullglob
  for _rc_floor_p in "$_rc_floor_hook_dir"/*; do
    _rc_floor_check_hook_entry "$_rc_floor_p"
  done
  eval "$_rc_floor_glob_state"
fi

# ---------------------------------------------------------------------------
# bd-wrapper (cage/Dockerfile: the bd-real / bd-wrapper.sh COPY lines)
# ---------------------------------------------------------------------------
# The indirection itself, not the wrapper's policy: `rc test`'s
# test-safety-stack.sh still exercises what the wrapper BLOCKS. Ownership and
# mode of both files are covered by the guard-file loop above.
_rc_floor_bd_shebang=$(head -c 2 /usr/local/bin/bd 2>/dev/null || true)
if [ "$_rc_floor_bd_shebang" != "#!" ]; then
  check "bd-wrapper" "fail" "/usr/local/bin/bd is not a script (starts '${_rc_floor_bd_shebang}') — the wrapper was replaced by a binary"
elif [ ! -x /usr/local/bin/bd-real ]; then
  check "bd-wrapper" "fail" "/usr/local/bin/bd-real is missing or not executable — the wrapper has nothing to defer to"
else
  check "bd-wrapper" "pass" "/usr/local/bin/bd is a script, bd-real is executable"
fi

# ---------------------------------------------------------------------------
# path-resolution <name> (cage/Dockerfile: bd-wrapper.sh COPY; host-tool COPY; tool-launch-wrapper COPY + RUN loop)
# ---------------------------------------------------------------------------
# Resolution uses the INTERACTIVE shell's PATH, which is where the agent's
# commands actually run and which differs from this script's (the shipped
# zshrc prepends ~/.local/bin and ~/go/bin ahead of /usr/local/bin). A plain
# `command -v` here would miss exactly the shadow this check exists to catch.
#
# It never runs an agent-writable rc file (rip-cage-ozx7, ADR-024): ~/.zshrc
# and ~/.zshenv are the agent's to edit, so sourcing them would run agent code
# inside the floor and let it fake a pass (or refuse boot with a planted
# function). ZDOTDIR points zsh at a directory that does not exist, so only
# the root-owned /etc/zsh files run; the user-level prepend is the shipped
# zshrc's PATH line, held here as data (tests/test-floor-probe-source.sh fails
# if the two drift). An rc-file function or alias is the agent's own shell
# config and is out of this check's reach by design.
_rc_floor_rc_prepend="$HOME/.local/bin:$HOME/go/bin"
_rc_floor_resolve() {
  if [ -x /usr/bin/zsh ]; then
    PATH="$_rc_floor_inherited_path" ZDOTDIR=/nonexistent/rip-cage-floor RC_FLOOR_PREPEND="$_rc_floor_rc_prepend" \
      /usr/bin/zsh -ic 'PATH="$RC_FLOOR_PREPEND:$PATH"; command -v -- "$1"' rc-floor "$1" 2>/dev/null | tail -1
  else
    ( PATH="$_rc_floor_rc_prepend:$_rc_floor_inherited_path"; command -v -- "$1" 2>/dev/null )
  fi
}
# _rc_floor_shadow_hint <resolved>: the recovery line for a shadowed name, so a
# refused boot names the file to remove instead of only "did not start".
_rc_floor_shadow_hint() {
  case "$1" in
    /*) printf ' — remove or rename %s (or fix the PATH entry that puts it first)' "$1" ;;
    "") printf ' — the baked file is missing; rebuild the image' ;;
    *) printf ' — %s is defined by a root-owned /etc/zsh file, not a PATH entry' "$1" ;;
  esac
}

_rc_floor_bd_resolved=$(_rc_floor_resolve bd)
if [ "$_rc_floor_bd_resolved" != "/usr/local/bin/bd" ]; then
  check "path-resolution bd" "fail" \
    "'bd' resolves to '${_rc_floor_bd_resolved:-nothing}' in the interactive shell, not /usr/local/bin/bd — the wrapper is shadowed$(_rc_floor_shadow_hint "$_rc_floor_bd_resolved")"
else
  check "path-resolution bd" "pass" "/usr/local/bin/bd"
fi

# host-tool (cage/Dockerfile: the host-tool COPY + chmod lines). ~/.local/bin
# precedes /usr/local/bin on the agent's PATH, so an agent can shadow the baked
# client for itself. rc's own in-guest checks call it by absolute path and are
# unaffected; a shadowed client misleads only the agent (ADR-024 D5, ADR-032 D6).
_rc_floor_host_tool_resolved=$(_rc_floor_resolve host-tool)
if [ "$_rc_floor_host_tool_resolved" != "/usr/local/bin/host-tool" ]; then
  check "path-resolution host-tool" "fail" \
    "'host-tool' resolves to '${_rc_floor_host_tool_resolved:-nothing}' in the interactive shell, not /usr/local/bin/host-tool — the client is shadowed$(_rc_floor_shadow_hint "$_rc_floor_host_tool_resolved")"
else
  check "path-resolution host-tool" "pass" "/usr/local/bin/host-tool"
fi

# The agent-tool names come out of the boot descriptor, so this probe names no
# tool of its own (ADR-005 D12). The floor installs ONE generic launch wrapper
# and copies it to each tool's own name, so "resolves to the floor's wrapper"
# is a byte comparison against that one file — no need to know where npm put
# the binary, and no path an extension could match by planting a same-named
# file of its own.
_rc_floor_wrapper=/usr/local/lib/rip-cage/tool-launch-wrapper
_rc_floor_descriptor="${RC_BOOT_DESCRIPTOR:-/etc/rip-cage/boot.json}"
if [ -f "$_rc_floor_wrapper" ] && [ -f "$_rc_floor_descriptor" ]; then
  while IFS= read -r _rc_floor_tool; do
    [ -z "$_rc_floor_tool" ] && continue
    _rc_floor_tool_resolved=$(_rc_floor_resolve "$_rc_floor_tool")
    if [ -z "$_rc_floor_tool_resolved" ]; then
      # Declared but not installed is a composition choice, not a floor break:
      # a descriptor entry may name a tool an extension supplies later.
      continue
    fi
    if cmp -s "$_rc_floor_tool_resolved" "$_rc_floor_wrapper"; then
      check "path-resolution ${_rc_floor_tool}" "pass" "$_rc_floor_tool_resolved"
    else
      check "path-resolution ${_rc_floor_tool}" "fail" \
        "'${_rc_floor_tool}' resolves to '${_rc_floor_tool_resolved}', which is not the floor's launch wrapper — the wrapper is shadowed or replaced$(_rc_floor_shadow_hint "$_rc_floor_tool_resolved")"
    fi
  done <<<"$(jq -r '(.tools // [])[] | .name // empty' "$_rc_floor_descriptor" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# owned-dirs (cage/boot/boot.json and recipes' fragments: the top-level
# owned_dirs[]; rip-cage-sk79.3, sk79 D6)
# ---------------------------------------------------------------------------
# rc up runs this probe, then own-dir as guest root over owned_dirs[], handing
# each folder to its user. own-dir refuses a bad entry itself; this is the
# floor's own fail-closed check on the built image, so a descriptor that names a
# path outside its user's home refuses the boot before own-dir ever runs.
# Each entry: an object with a user in passwd that is not root or uid 0, whose
# home is a direct child of /home, and a normalised absolute path with no '..'
# that is component-wise strictly under that home (/home/agent2 is not under
# /home/agent).
if [ -f "$_rc_floor_descriptor" ]; then
  if ! _rc_floor_od=$(jq -r '
        if (has("owned_dirs") | not) then empty
        elif (.owned_dirs | type) != "array" then "!bad\towned_dirs is not a list"
        else .owned_dirs[]
          | if type == "object"
               and ((keys - ["user", "path", "recursive"]) | length) == 0
               and (.user | type) == "string" and (.user | test("^[A-Za-z0-9._][A-Za-z0-9._-]*$"))
               and (.path | type) == "string" and (.path | test("^/[^\n\t]*$"))
               and ((has("recursive") | not) or (.recursive | type) == "boolean")
            then "\(.user)\t\(.path)"
            else "!bad\tmalformed entry \(tojson)" end
        end' "$_rc_floor_descriptor" 2>/dev/null); then
    _rc_floor_od=$'!bad\tthe boot descriptor does not parse'
  fi
  _rc_floor_od_n=0
  _rc_floor_od_bad=""
  while IFS=$'\t' read -r _rc_floor_od_u _rc_floor_od_p; do
    [ -z "${_rc_floor_od_u}${_rc_floor_od_p}" ] && continue
    _rc_floor_od_n=$((_rc_floor_od_n + 1))
    if [ "$_rc_floor_od_u" = "!bad" ]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}; "; continue
    fi
    _rc_floor_od_pw=$(getent passwd "$_rc_floor_od_u" 2>/dev/null || true)
    _rc_floor_od_uid=$(printf '%s' "$_rc_floor_od_pw" | cut -d: -f3)
    _rc_floor_od_home=$(printf '%s' "$_rc_floor_od_pw" | cut -d: -f6)
    if [ -z "$_rc_floor_od_pw" ]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}: user ${_rc_floor_od_u} is not in passwd; "
    elif [ "$_rc_floor_od_u" = "root" ] || [ "$_rc_floor_od_uid" = "0" ]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}: user ${_rc_floor_od_u} is root or uid 0; "
    elif ! [[ "$_rc_floor_od_home" =~ ^/home/[^/]+$ ]] || [[ "$_rc_floor_od_home" =~ ^/home/\.\.?$ ]]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}: home ${_rc_floor_od_home} of ${_rc_floor_od_u} is not a direct child of /home; "
    elif [[ "/${_rc_floor_od_p}/" == */../* ]]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}: contains '..'; "
    elif [[ "${_rc_floor_od_p}/" == *//* || "${_rc_floor_od_p}/" == */./* ]]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}: has an empty or '.' component; "
    elif [[ "$_rc_floor_od_p" != "${_rc_floor_od_home}/"?* ]]; then
      _rc_floor_od_bad+="${_rc_floor_od_p}: not under ${_rc_floor_od_u}'s home ${_rc_floor_od_home}; "
    fi
  done <<<"$_rc_floor_od"
  if [ -z "$_rc_floor_od_bad" ]; then
    check "owned-dirs" "pass" "${_rc_floor_od_n} entr$([ "$_rc_floor_od_n" = 1 ] && echo y || echo ies) under their users' homes"
  else
    check "owned-dirs" "fail" \
      "the boot descriptor's owned_dirs would hand over a folder rc must not: ${_rc_floor_od_bad%; } — fix the fragment that declares it (rc-boot-merge)"
  fi
fi

# ---------------------------------------------------------------------------
# declared-user <name>, declared-user-hooks <entry>, exec-reach (the boot
# descriptor's users[].name, daemons[].user and multiplexers[].user;
# rip-cage-sk79 D2, D6, rip-cage-sk79.5.5, rip-cage-sk79.19)
# ---------------------------------------------------------------------------
# rc up starts an entry that carries `user` after init, as guest root dropping
# straight to that user (share/rip-cage/guest-launch-declared.py). users[]
# declares a user that no entry runs as (a setuid door's target); nothing is
# started for it. These checks are the floor's half on the built image; the
# launcher re-checks the passwd half for the entries it starts. They run over
# the union of the three name sources, and an image that declares no user
# prints none of these lines.
#
# declared-user users[]: fails, and only then prints, when users[] is not a list
# of {name, paths?} with normalised absolute paths: an entry the probe cannot
# read must not read as "no user". rc-boot-merge refuses the same shapes, but a
# Dockerfile can write boot.json without it.
#
# declared-user: in passwd; not root, uid not 0 and not agent's; primary gid
# not 0 and not agent's; home a direct child of /home, owned by the user, mode
# 0700; and agent's groups do not hold the user's primary gid (a supplementary
# membership of the user in agent's group is allowed: the read-down grant).
#
# declared-user-hooks: no start/health/attach/exec/new_session/teardown string
# of a declared-user entry names /tmp, except the exact form ${TMPDIR:-/tmp};
# nor does a declared daemon's state_dir, with no exception (daemon-lib.sh runs
# mkdir -p on it as the user, unexpanded; rip-cage-sk79.16).
# Guest /tmp has protected_symlinks=0 and outlives a resume, so a fixed /tmp
# name lets agent redirect the user's writes. Limit: reads hook text only; a
# program a hook runs that hardcodes /tmp is not caught.
#
# exec-reach: every entry of every dir on the fixed PATH declared-user and rc
# root execs run under (/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin)
# resolves, component by component through every symlink, without touching a
# node agent owns or can write (access(2) as agent, so a read-only mount counts
# as not writable). A dangling link fails too: agent may create its target.
# Catches a /usr/local/bin link into an agent-owned tree. Run only when the
# image declares a user, because a recipe without one may still link into
# agent's tree today (examples/dotpi-factory).
#
# exec-reach python|rip-cage-lib|loader|owner-paths: the trees those execs load
# from (rip-cage-sk79.18). One `find -xdev` per batch of trees picks out nodes
# agent owns or can write, and every symlink; each link's target is resolved like
# a PATH entry, and a linked dir is walked too. A path that does not exist passes,
# since agent could not create it; a missing users[].paths entry also prints a
# WARNING line, since it may be a typo or a path boot creates later. Limit: -xdev,
# so a mount under a tree is not entered.
_rc_floor_du_names=""
if [ -f "$_rc_floor_descriptor" ]; then
  _rc_floor_du_bad=$(jq -r '
      if (has("users") | not)
         or ((.users | type) == "array"
             and (.users | all(
                   type == "object"
                   and ((keys - ["name", "paths"]) | length) == 0
                   and ((.name | type) == "string") and (.name | test("^[a-z_][a-z0-9_-]*$"))
                   and (.name | test("[[:cntrl:]]") | not)
                   and ((has("paths") | not)
                        or ((.paths | type) == "array"
                            and (.paths | all(type == "string" and startswith("/")
                                 and (test("[[:cntrl:]]|//|/$|(^|/)\\.\\.?(/|$)") | not))))))))
      then empty else "bad" end' "$_rc_floor_descriptor" 2>/dev/null || echo bad)
  if [ -n "$_rc_floor_du_bad" ]; then
    check "declared-user users[]" "fail" "users[] is not a list of {name, paths} with normalised absolute paths — fix the fragment that declares it (rc-boot-merge)"
  fi
  _rc_floor_du_names=$(jq -r '[ ((.daemons // [])[], (.multiplexers // [])[] | objects | .user // empty),
      ((.users // []) | arrays | .[] | objects | .name | strings) ] | unique | .[]' "$_rc_floor_descriptor" 2>/dev/null) || {
    # A descriptor the probe cannot read must not read as "no declared user".
    check "declared-user" "fail" "cannot read the declared users from ${_rc_floor_descriptor} — daemons[], multiplexers[] and users[] must each be a list"
    _rc_floor_du_names=""
  }
fi
if [ -n "$_rc_floor_du_names" ]; then
  _rc_floor_agent_uid=$(id -u 2>/dev/null || echo "")
  _rc_floor_agent_gid=$(id -g 2>/dev/null || echo "")
  _rc_floor_agent_groups=" $(id -G 2>/dev/null || echo "") "
  while IFS= read -r _rc_floor_du; do
    [ -z "$_rc_floor_du" ] && continue
    _rc_floor_du_pw=$(getent passwd "$_rc_floor_du" 2>/dev/null || true)
    _rc_floor_du_uid=$(printf '%s' "$_rc_floor_du_pw" | cut -d: -f3)
    _rc_floor_du_gid=$(printf '%s' "$_rc_floor_du_pw" | cut -d: -f4)
    _rc_floor_du_home=$(printf '%s' "$_rc_floor_du_pw" | cut -d: -f6)
    _rc_floor_du_why=""
    if [ -z "$_rc_floor_du_pw" ]; then
      _rc_floor_du_why="not in passwd — the recipe's Dockerfile must create it (useradd)"
    elif [ "$_rc_floor_du" = "root" ] || [ "$_rc_floor_du_uid" = "0" ]; then
      _rc_floor_du_why="uid 0 — a declared user must not be root"
    elif [ "$_rc_floor_du" = "agent" ] || [ "$_rc_floor_du_uid" = "$_rc_floor_agent_uid" ]; then
      _rc_floor_du_why="uid ${_rc_floor_du_uid} is agent's — a declared user must be a separate user"
    elif [ "$_rc_floor_du_gid" = "0" ] || [ "$_rc_floor_du_gid" = "$_rc_floor_agent_gid" ]; then
      _rc_floor_du_why="primary gid ${_rc_floor_du_gid} is root's or agent's — agent could write what the user creates"
    elif ! [[ "$_rc_floor_du_home" =~ ^/home/[^/]+$ ]] || [[ "$_rc_floor_du_home" =~ ^/home/\.\.?$ ]]; then
      _rc_floor_du_why="home ${_rc_floor_du_home} is not a direct child of /home"
    elif [ -L "$_rc_floor_du_home" ] || [ ! -d "$_rc_floor_du_home" ]; then
      _rc_floor_du_why="home ${_rc_floor_du_home} is missing or a symlink"
    elif [ "$(stat -c '%u' "$_rc_floor_du_home" 2>/dev/null)" != "$_rc_floor_du_uid" ]; then
      _rc_floor_du_why="home ${_rc_floor_du_home} is owned by uid $(stat -c '%u' "$_rc_floor_du_home" 2>/dev/null || echo '?'), not ${_rc_floor_du}"
    elif [ "$(stat -c '%a' "$_rc_floor_du_home" 2>/dev/null)" != "700" ]; then
      _rc_floor_du_why="home ${_rc_floor_du_home} has mode $(stat -c '%a' "$_rc_floor_du_home" 2>/dev/null || echo '?') (expected 700) — agent could read or plant in it"
    elif [[ "$_rc_floor_agent_groups" == *" ${_rc_floor_du_gid} "* ]]; then
      _rc_floor_du_why="agent is in group ${_rc_floor_du_gid}, the user's primary group — agent could write what the user creates"
    fi
    if [ -n "$_rc_floor_du_why" ]; then
      check "declared-user ${_rc_floor_du}" "fail" "$_rc_floor_du_why"
    else
      check "declared-user ${_rc_floor_du}" "pass" "uid ${_rc_floor_du_uid} gid ${_rc_floor_du_gid}, home ${_rc_floor_du_home} 0700"
    fi
  done <<<"$_rc_floor_du_names"

  _rc_floor_du_tmp=$(jq -r '
      [(.daemons // [])[], (.multiplexers // [])[]]
      | map(select(type == "object" and has("user")))[]
      | . as $e
      | [ "start", "health", "attach", "exec", "new_session", "teardown", "state_dir" ][]
      | . as $k
      | ($e[$k] // "") | strings
      | select(if $k == "state_dir" then test("/tmp")
               else gsub("\\$\\{TMPDIR:-/tmp\\}"; "") | test("/tmp") end)
      | "\($e.name // "?")\t\($k)"' "$_rc_floor_descriptor" 2>/dev/null || echo "?	?")
  if [ -z "$_rc_floor_du_tmp" ]; then
    check "declared-user-hooks" "pass" "no declared-user hook names /tmp"
  else
    while IFS=$'\t' read -r _rc_floor_du_e _rc_floor_du_k; do
      if [ "$_rc_floor_du_k" = "state_dir" ]; then
        check "declared-user-hooks ${_rc_floor_du_e}" "fail" "its state_dir names /tmp — agent can plant a symlink there; put it under the user's home"
      else
        check "declared-user-hooks ${_rc_floor_du_e}" "fail" "its ${_rc_floor_du_k} names /tmp — agent can plant a symlink there; use \${TMPDIR:-/tmp} (the user's own run dir)"
      fi
    done <<<"$_rc_floor_du_tmp"
  fi

  # _rc_floor_reach_walk path <PATH> | tree|loader|owner <prune> <root>...: the one
  # walker behind every exec-reach line. Prints a count, then one offending node
  # per line; exit 1 when there is any. owner is tree plus, before the count, one
  # "WARNING <path>" line per root that does not exist.
  _rc_floor_reach_walk() {
    /usr/bin/python3 -I - "$@" 2>&1 <<'PY'
import glob, os, re, stat, subprocess, sys
me = os.getuid()
mode = sys.argv[1]
null = os.makedev(1, 3)
seen = {}
class Missing(str):
    pass
class Unreachable(Missing):
    pass
def devnull(st):  # a masked unit's target: writing it changes nothing
    return stat.S_ISCHR(st.st_mode) and st.st_rdev == null
def node(p):
    if p not in seen:
        st = os.lstat(p)
        why = None
        if st.st_uid == me:
            why = "is owned by agent"
        elif mode != "path" and devnull(st):
            why = None
        elif not stat.S_ISLNK(st.st_mode) and os.access(p, os.W_OK, follow_symlinks=False):
            why = "is writable by agent"
        seen[p] = why
    return seen[p]
def reach(path, depth=0, rooted=False):
    """Resolve path through every symlink. rooted: each node must be root's too."""
    if depth > 40:
        return None, path + ": too many symlinks"
    cur = "/"
    why = node("/")
    if not why and rooted and os.lstat("/").st_uid != 0:
        why = "is not owned by root"
    if why:
        return None, "/ " + why
    for comp in [c for c in path.split("/") if c and c != "."]:
        if comp == "..":
            cur = os.path.dirname(cur)
            continue
        nxt = os.path.join(cur, comp)
        try:
            st = os.lstat(nxt)
        except PermissionError:
            # agent cannot traverse cur, so it cannot change anything under it
            return None, Unreachable(nxt + " cannot be reached by agent")
        except OSError:
            # every dir down to here passed node()
            return None, Missing(nxt + " does not exist (dangling link: agent may create it)")
        why = node(nxt)
        if not why and rooted and st.st_uid != 0:
            why = "is not owned by root"
        if why:
            return None, nxt + " " + why
        if stat.S_ISLNK(st.st_mode):
            t = os.readlink(nxt)
            cur, err = reach(t if t.startswith("/") else os.path.join(cur, t), depth + 1, rooted)
            if err:
                return None, err
        else:
            cur = nxt
    return cur, None

def done(head, bad):
    print(head)
    for b in bad:
        print(b)
    sys.exit(1 if bad else 0)

if mode == "path":
    n, bad = 0, []
    for d in sys.argv[2].split(":"):
        real, err = reach(d)
        if err:
            bad.append(d + ": " + err)
            continue
        for name in sorted(os.listdir(real)):
            n += 1
            _, err = reach(os.path.join(d, name))
            if err:
                bad.append(os.path.join(d, name) + ": " + err)
    done(n, bad)

prune = [os.path.realpath(p) for p in sys.argv[2].split("\n") if p]
roots = [r for r in sys.argv[3:] if r]
bad, missing = [], []

def under(p, tops):
    return any(p == t or p.startswith(t.rstrip("/") + "/") for t in tops)

def words_of(path):
    """The lines of a loader file as word lists, comments dropped."""
    try:
        with open(path, errors="surrogateescape") as f:
            return [line.split("#")[0].split() for line in f]
    except OSError as e:
        bad.append(path + ": cannot be read (" + e.strerror + ")")
        return []

def listable(d):
    """glob reads an unlistable dir as empty, hiding the library dirs its files name."""
    try:
        os.listdir(d)
    except (FileNotFoundError, NotADirectoryError):
        pass
    except OSError as e:
        why = d + ": cannot be read (" + e.strerror + ")"
        if why not in bad:
            bad.append(why)

def include_dirs(d):
    """The dirs an include's dir pattern names (rip-cage-pzsz). A dir a wildcard is
    matched in must be listable, and not agent's to add a matching dir to."""
    dirs = ["/"]
    for comp in d.split("/"):
        if not glob.has_magic(comp):
            dirs = [os.path.join(p, comp) for p in dirs]
            continue
        for p in dirs:
            listable(p)
            _, err = reach(p)
            if err and not isinstance(err, Missing):
                bad.append(p + ": " + err)
        dirs = [m for p in dirs for m in sorted(glob.glob(os.path.join(glob.escape(p), comp)))]
    return dirs

def ld_conf(conf, read):
    """Add to roots the config, its include dirs and the library dirs it names."""
    if conf in read:
        return
    try:
        os.stat(conf)
    except (FileNotFoundError, NotADirectoryError):
        return
    except OSError as e:
        bad.append(conf + ": cannot be read (" + e.strerror + ")")
        return
    read.add(conf)
    roots.append(conf)
    for words in words_of(conf):
        if not words or words[0] == "hwcap":
            continue
        if words[0] == "include":
            for pat in words[1:]:
                pat = os.path.join(os.path.dirname(conf), pat)
                for d in include_dirs(os.path.dirname(pat)):
                    roots.append(d)
                    listable(d)
                    for f in sorted(glob.glob(os.path.join(glob.escape(d), os.path.basename(pat)))):
                        ld_conf(f, read)
        else:
            for d in re.split("[:,]+", ":".join(words)):
                if d.startswith("/"):
                    roots.append(d.split("=")[0])

if mode == "loader":
    read = set()
    ld_conf("/etc/ld.so.conf", read)
    listable("/etc/ld.so.conf.d")
    for f in sorted(glob.glob("/etc/ld.so.conf.d/*")):
        ld_conf(f, read)
    roots += ["/etc/ld.so.conf", "/etc/ld.so.conf.d", "/etc/ld.so.cache"]
    preload = "/etc/ld.so.preload"
    if os.path.lexists(preload):
        # Its libraries load into every process, setuid ones too, so unlike a tree
        # node each must be root's own and must exist.
        libs = [w for words in words_of(preload) for w in re.split(":+", ":".join(words)) if w]
        for p in [preload] + libs:
            if not p.startswith("/"):
                bad.append(preload + ": names " + p + ", which is not an absolute path, so it cannot be checked")
                continue
            _, err = reach(p, rooted=True)
            if err:
                bad.append(preload + ": " + ("" if p == preload else "names " + p + ": ") + err)

def literal(p):  # find -path takes a glob
    return re.sub(r"([*?\[\]\\])", r"\\\1", p)

unreachable = []
walked, queue = [], []
def add(path):
    real, err = reach(path)
    if isinstance(err, Unreachable):
        unreachable.append(path)
    elif isinstance(err, Missing):
        missing.append(path)
    elif err:
        bad.append(err if err.startswith(path + " ") else path + ": " + err)
    elif not under(real, walked) and not under(real, prune):
        queue.append(real)

for r in dict.fromkeys(roots):
    add(r)
absent = list(missing) if mode == "owner" else []  # declared entries, not links met in the walk
while queue:
    batch = []
    for q in sorted(set(queue), key=len):
        if not under(q, batch) and not under(q, walked):
            batch.append(q)
    queue = []
    if not batch:
        break
    walked += batch
    cmd = ["/usr/bin/find"] + batch + ["-xdev"]
    if prune:
        cmd.append("(")
        for p in prune:
            cmd += ["-path", literal(p), "-o"]
        cmd[-1:] = [")", "-prune", "-o"]
    cmd += ["(", "-uid", str(me), "-o", "-type", "l", "-o", "-writable",
            "-o", "-type", "d", "!", "-readable", "-executable", ")", "-printf", "%y\\0%p\\0"]
    r = subprocess.run(cmd, capture_output=True, env={"LC_ALL": "C"})
    out = r.stdout.split(b"\0")[:-1]
    errs = r.stderr.decode(errors="replace").splitlines()
    # "Permission denied" is a dir agent cannot traverse; anything else is unchecked
    other = [e for e in errs if not e.endswith(": Permission denied")]
    if other or (r.returncode and not errs):
        bad.append("find could not walk the tree: " + (other[0] if other else "exit %d" % r.returncode))
    for kind, raw in zip(out[::2], out[1::2]):
        p = os.fsdecode(raw)
        st = os.lstat(p)
        if st.st_uid == me:
            bad.append(p + ": is owned by agent")
        elif kind == b"l":
            add(p)  # the target and its parents; a linked dir is walked too
        elif os.access(p, os.W_OK):
            if not devnull(st):
                bad.append(p + ": is writable by agent")
        else:
            bad.append(p + ": agent can enter but not list it, so it cannot be checked")
head = "%d tree(s)" % len(walked)
for label, paths in (("not present", missing), ("not reachable by agent", unreachable)):
    if mode in ("tree", "owner") and paths:
        head += " (%s: %s)" % (label, " ".join(sorted(set(paths))[:3]))
for p in absent:
    print("WARNING " + p)
done(head, bad)
PY
  }
  # _rc_floor_reach_line <line name> <pass detail> <walker args>...
  _rc_floor_reach_line() {
    local _name="$1" _what="$2" _out _rc=0
    shift 2
    _out=$(_rc_floor_reach_walk "$@") || _rc=$?
    while [[ "$_out" == "WARNING /"* ]]; do
      _out="${_out#WARNING }"
      echo "WARNING floor: ${_name} — ${_out%%$'\n'*} does not exist, so nothing under it was checked; fix the recipe's users[].paths if it is a typo (fine if boot creates it later)"
      _out="${_out#*$'\n'}"
    done
    if [ "$_rc" -eq 0 ]; then
      check "$_name" "pass" "$(printf '%s' "$_out" | head -n 1) ${_what}"
    else
      check "$_name" "fail" "$(printf '%s' "$_out" | sed -n '2,4p' | tr '\n' ';' | sed 's/;$//') — a declared user or rc's root step that runs or loads it runs agent's code; make it root-owned and not agent-writable"
    fi
  }

  _rc_floor_reach_line "exec-reach" "entries on the declared-user PATH reach no agent-controlled node" \
    path /usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

  # What a declared user's program loads besides its PATH name (rip-cage-sk79.18).
  # The python and rip-cage trees are pruned from the loader's library dirs:
  # each has its own line.
  _rc_floor_rclib=/usr/local/lib/rip-cage
  _rc_floor_libdirs='/lib /lib64 /usr/lib /usr/lib64 /usr/local/lib'
  if _rc_floor_syspath=$(/usr/bin/python3 -I -c 'import sys; print(*sys.path, sep="\n")' 2>/dev/null) \
     && [ -n "$_rc_floor_syspath" ]; then
    mapfile -t _rc_floor_pydirs <<<"$_rc_floor_syspath"
    _rc_floor_reach_line "exec-reach python" "of /usr/bin/python3 -I sys.path hold no agent-controlled node" \
      tree "" "${_rc_floor_pydirs[@]}"
  else
    _rc_floor_syspath=""
    check "exec-reach python" "fail" "cannot read sys.path from /usr/bin/python3 -I, so what it imports is unchecked"
  fi
  _rc_floor_reach_line "exec-reach rip-cage-lib" "under ${_rc_floor_rclib} hold no agent-controlled node" \
    tree "" "$_rc_floor_rclib"
  # shellcheck disable=SC2086  # a fixed list of dirs
  _rc_floor_reach_line "exec-reach loader" "of loader config and library dirs hold no agent-controlled node" \
    loader "${_rc_floor_syspath}"$'\n'"${_rc_floor_rclib}" $_rc_floor_libdirs
  if [ -z "$_rc_floor_du_bad" ] \
     && _rc_floor_owned=$(jq -r '(.users // [])[] | (.paths // [])[]' "$_rc_floor_descriptor" 2>/dev/null); then
    mapfile -t _rc_floor_owned_paths <<<"$_rc_floor_owned"
    _rc_floor_reach_line "exec-reach owner-paths" "of users[].paths hold no agent-controlled node" \
      owner "" "${_rc_floor_owned_paths[@]}"
  else
    check "exec-reach owner-paths" "fail" "cannot read users[].paths from ${_rc_floor_descriptor}, so they are unchecked"
  fi
fi

# ---------------------------------------------------------------------------
# git-hooks-deny (a recipe snippet's `COPY cage/agent/settings.json /etc/rip-cage/settings.json`)
# ---------------------------------------------------------------------------
_rc_floor_settings=/etc/rip-cage/settings.json
# Edit(), not Write(): Claude Code 2.1.x matches file writes only against
# Edit(path) rules and warns on every start "Write(.git/hooks/*) is not matched
# by file permission checks — only Edit(path) rules are" (rip-cage-rw00).
# Present-only: no template means no settings recipe, so nothing copies one. A
# path that exists but is not a regular file still fails (-e, not -f).
if [ ! -e "$_rc_floor_settings" ] && [ ! -L "$_rc_floor_settings" ]; then
  :
elif jq -e '.permissions.deny[]? | select(startswith("Edit(.git/hooks"))' "$_rc_floor_settings" >/dev/null 2>&1; then
  check "git-hooks-deny" "pass" "$_rc_floor_settings"
else
  check "git-hooks-deny" "fail" \
    "${_rc_floor_settings} has no .permissions.deny entry for Edit(.git/hooks — init copies this template into the agent's home on every boot"
fi

# ---------------------------------------------------------------------------
# ssh-host-key-pin (cage/Dockerfile: the `ssh_known_hosts` COPY + chmod lines)
# ---------------------------------------------------------------------------
# Presence of a pin, not which key it is — see the "deliberately not checked"
# note on the fingerprint above. The two files' ownership and mode are covered
# by the guard-file loop.
if grep -q '^github\.com ssh-ed25519 ' /etc/ssh/ssh_known_hosts 2>/dev/null; then
  check "ssh-host-key-pin" "pass" "/etc/ssh/ssh_known_hosts pins github.com"
else
  check "ssh-host-key-pin" "fail" \
    "/etc/ssh/ssh_known_hosts has no github.com host-key line — with StrictHostKeyChecking on, a stray ssh remote fails on an unverifiable host instead of on a pinned one"
fi

# ---------------------------------------------------------------------------
# python3 (cage/Dockerfile: the python3 entry in the apt-get package list) — lifted out of init section 5.
# ---------------------------------------------------------------------------
# Resolved on the inherited PATH, the one the agent's tools use; never run.
_rc_floor_py=$(PATH="$_rc_floor_inherited_path" command -v python3 2>/dev/null)
if [ -n "$_rc_floor_py" ]; then
  check "python3" "pass" "$_rc_floor_py"
else
  check "python3" "fail" "not installed — skill discovery (skill-server.py) cannot run"
fi

# ---------------------------------------------------------------------------
# file-covers (rip-cage-849o: share/rip-cage/guest-file-covers.sh, run by rc as
# root before init — not an image construct, so no Dockerfile line)
# ---------------------------------------------------------------------------
# A protected FILE inside a read-only mount is covered in-guest, because msb
# cannot (upstream superradcompany/microsandbox#2000). The cover step records
# what it covered; this asserts the record is root-owned and not agent-
# writable, and that every listed file still reads zero bytes. No record means
# no in-guest covers were applied this boot (a built image under test, or a
# cage whose mounts need none). A visibility default, like every cover: in-
# guest root can undo it (cli/lib/protected_paths.sh header). A listed path
# head cannot read (absent, unreadable, a directory) fails too: a cover the
# probe cannot read is one it cannot confirm (rip-cage-mq11; ADR-031 D5b).
_rc_floor_covers=/run/rip-cage/file-covers
if [ ! -e "$_rc_floor_covers" ]; then
  check "file-covers" "pass" "no in-guest file covers recorded"
else
  _rc_floor_covers_owner=$(stat -c '%U:%G' "$_rc_floor_covers" 2>/dev/null || echo "?")
  _rc_floor_covers_mode=$(stat -c '%a' "$_rc_floor_covers" 2>/dev/null || echo "0")
  _rc_floor_covers_bad=""
  _rc_floor_covers_gone=""
  _rc_floor_covers_n=0
  while IFS= read -r _rc_floor_cf || [ -n "$_rc_floor_cf" ]; do
    [ -z "$_rc_floor_cf" ] && continue
    _rc_floor_covers_n=$((_rc_floor_covers_n + 1))
    if ! head -c 1 -- "$_rc_floor_cf" >/dev/null 2>&1; then
      _rc_floor_covers_gone="${_rc_floor_covers_gone} ${_rc_floor_cf}"
    elif [ "$(head -c 1 -- "$_rc_floor_cf" 2>/dev/null | wc -c)" -ne 0 ]; then
      _rc_floor_covers_bad="${_rc_floor_covers_bad} ${_rc_floor_cf}"
    fi
  done < "$_rc_floor_covers"
  if [ "$_rc_floor_covers_owner" != "root:root" ] || [ $(( 8#$_rc_floor_covers_mode & 8#022 )) -ne 0 ]; then
    check "file-covers" "fail" "${_rc_floor_covers} is ${_rc_floor_covers_owner} 0${_rc_floor_covers_mode} (expected root:root, no group/other write) — the agent could edit the list this check reads"
  elif [ -n "$_rc_floor_covers_gone" ]; then
    check "file-covers" "fail" "listed protected file(s) are missing or unreadable:${_rc_floor_covers_gone} — cannot confirm the in-guest cover"
  elif [ -n "$_rc_floor_covers_bad" ]; then
    check "file-covers" "fail" "protected file(s) inside a read-only mount read content:${_rc_floor_covers_bad} — the in-guest cover is gone"
  else
    check "file-covers" "pass" "${_rc_floor_covers_n} protected file(s) inside read-only mounts read empty"
  fi
fi

# ---------------------------------------------------------------------------
# pane-helper (cage/Dockerfile: the `as-agent-builder` stage and the
# `COPY --from=as-agent-builder` + RUN that sets 4755 and writes as-agent.sha256)
# ---------------------------------------------------------------------------
# The floor's one setuid-root binary (rip-cage-sk79 D5): whoever runs it ends
# as agent's login shell. Owner, mode and hash are the human's Q-A ruling: a
# helper that is not root:root 4755 cannot do its job or is not ours, and a
# hash mismatch means the binary is not the one the build compiled. The hash
# file itself is a guard file (the list above). Limit: an extension Dockerfile
# runs as root and can replace both the binary and the hash; this catches an
# accident, not a hostile Dockerfile (ADR-031 D5(b)).
_rc_floor_helper=/usr/local/lib/rip-cage/as-agent
_rc_floor_check_pane_helper() {
  local _h="$1" _sumfile="$1.sha256" _owner _mode _want _have
  if [ -L "$_h" ] || [ ! -f "$_h" ]; then
    check "pane-helper ${_h}" "fail" "missing from the image, or not a regular file"
    return 0
  fi
  _owner=$(stat -c '%U:%G' "$_h" 2>/dev/null || echo "?")
  _mode=$(stat -c '%a' "$_h" 2>/dev/null || echo "?")
  _want=$(cat "$_sumfile" 2>/dev/null)
  _have=$(sha256sum "$_h" 2>/dev/null | cut -d' ' -f1)
  if [ "$_owner" != "root:root" ]; then
    check "pane-helper ${_h}" "fail" "owned by ${_owner} (expected root:root) — not the floor's helper"
  elif [ "$_mode" != "4755" ]; then
    check "pane-helper ${_h}" "fail" "mode ${_mode} (expected 4755) — without the setuid bit a pane shell cannot become agent; any write bit lets the agent replace it"
  elif [ -w "$_h" ]; then
    check "pane-helper ${_h}" "fail" "writable by $(id -un) — the agent could replace a setuid-root binary"
  elif [ -z "$_want" ] || [ -z "$_have" ] || [ "$_want" != "$_have" ]; then
    check "pane-helper ${_h}" "fail" "sha256 ${_have:-<unreadable>} does not match the recorded ${_want:-<missing>} in ${_sumfile} — not the binary the build compiled"
  else
    check "pane-helper ${_h}" "pass" "root:root 4755, sha256 matches ${_sumfile}"
  fi
}
_rc_floor_check_pane_helper "$_rc_floor_helper"

# ---------------------------------------------------------------------------
# setuid-promise (runtime, not image content: rip-cage-sk79 D6)
# ---------------------------------------------------------------------------
# The pane helper, and dotpi's setuid-to-owner door, need the kernel to honour
# a setuid bit and a process to see its peers. Three runtime properties carry
# that, and no image can: NoNewPrivs off for this process (it is inherited by
# every child, and it makes the kernel ignore setuid bits), / not mounted
# nosuid (the helper lives on /), and /proc without hidepid. Measured on msb
# 0.8.5: NoNewPrivs 0, `overlay / overlay rw,relatime,...`, `proc /proc proc
# rw,nosuid,nodev,noexec,relatime`.
#
# _rc_floor_setuid_promise STATUS MOUNTS: read a /proc/<pid>/status and a
# mounts table (the kernel's format: dev mountpoint fstype options ...). The
# last line for a mountpoint is the mount on top, which is the one in force.
# Fail closed: a missing NoNewPrivs line, or no / or /proc entry, refuses.
# tests/test-floor-setuid-promise.sh drives this function on fixture text, and
# tests/test-floor-probe-source.sh swaps the call line's two paths for fixtures
# (keep that call one line, with these two literal paths).
_rc_floor_setuid_promise() {
  local _status="$1" _mounts="$2" _k _v _rest _dev _mp _fs _opts _root="" _proc="" _o
  local _nnp=""
  while read -r _k _v _rest; do
    [ "$_k" = "NoNewPrivs:" ] && _nnp="$_v"
  done < "$_status"
  if [ "$_nnp" = "0" ]; then
    check "setuid-promise NoNewPrivs" "pass" "0"
  elif [ -z "$_nnp" ]; then
    check "setuid-promise NoNewPrivs" "fail" "no NoNewPrivs line in ${_status} — cannot show the kernel honours setuid"
  else
    check "setuid-promise NoNewPrivs" "fail" "NoNewPrivs is ${_nnp} — the kernel ignores every setuid bit for this process and its children, so the pane helper cannot become agent"
  fi
  while read -r _dev _mp _fs _opts _rest; do
    case "$_mp" in
      /) _root="${_fs} ${_opts}" ;;
      /proc) _proc="${_fs} ${_opts}" ;;
    esac
  done < "$_mounts"
  if [ -z "$_root" ]; then
    check "setuid-promise / not nosuid" "fail" "no / entry in ${_mounts}"
  else
    case ",${_root#* }," in
      *,nosuid,*) check "setuid-promise / not nosuid" "fail" "/ is mounted nosuid (${_root}) — the kernel ignores the pane helper's setuid bit" ;;
      *) check "setuid-promise / not nosuid" "pass" "${_root%% *}" ;;
    esac
  fi
  if [ -z "$_proc" ]; then
    check "setuid-promise /proc no hidepid" "fail" "no /proc entry in ${_mounts}"
  else
    _o=""
    case ",${_proc#* }," in *,hidepid=*) _o="${_proc#* }" ;; esac
    if [ -n "$_o" ]; then
      check "setuid-promise /proc no hidepid" "fail" "/proc is mounted with hidepid (${_o}) — processes cannot see the peers the setuid-to-owner door must find"
    else
      check "setuid-promise /proc no hidepid" "pass" "${_proc#* }"
    fi
  fi
}
_rc_floor_setuid_promise /proc/self/status /proc/self/mounts

# ---------------------------------------------------------------------------
# hardlinks protected (rip-cage-sk79.17)
# ---------------------------------------------------------------------------
# A runtime kernel property, not a cage/Dockerfile construct: msb's guest kernel
# boots with fs.protected_hardlinks=0, and rc up (_up_init_container, cli/up.sh)
# sets 1 as guest root before this probe first runs. Anything but 1, a missing
# or unreadable file included, fails.
# _rc_floor_hardlinks_protected FILE
_rc_floor_hardlinks_protected() {
  local _value
  if ! _value=$(cat "$1" 2>/dev/null); then
    check "hardlinks protected" "fail" "cannot read $1, so fs.protected_hardlinks is unverified"
  elif [ "$_value" != "1" ]; then
    check "hardlinks protected" "fail" \
      "fs.protected_hardlinks is '${_value}' (expected 1; rc up sets it, so run 'rc up --replace' with a current rc)"
  else
    check "hardlinks protected" "pass" "fs.protected_hardlinks=1"
  fi
}
_rc_floor_hardlinks_protected /proc/sys/fs/protected_hardlinks

# ---------------------------------------------------------------------------
echo "=== Floor: ${_RC_FLOOR_PASS} passed, ${_RC_FLOOR_FAIL} failed (of ${_RC_FLOOR_TOTAL}) ==="
if [ "$_RC_FLOOR_FAIL" -ne 0 ]; then
  echo ""
  for _rc_floor_prop in "${_RC_FLOOR_FAILED_PROPS[@]}"; do
    echo "FAIL: floor: ${_rc_floor_prop}"
  done
  echo ""
  echo "[rip-cage] The image does not meet the containment floor. Refusing to start the agent shell." >&2
  echo "[rip-cage] Fix the Dockerfile that built this image and rebuild; there is no way to skip this check (ADR-031 D5b)." >&2
  exit 1
fi
exit 0

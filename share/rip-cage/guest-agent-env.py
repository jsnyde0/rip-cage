# share/rip-cage/guest-agent-env.py -- writes /etc/rip-cage/agent-env as guest
# root (rip-cage-sk79 D1, rip-cage-sk79.5.6). HOST-SIDE FILE: rc reads it and
# runs its text inside the cage, PATH-proof, on every create and every resume,
# after cage-env and before init:
#   msb exec -u root -w / <cage> -- /usr/bin/env PATH=<fixed> /usr/bin/python3 -I -c "<this file>"
# Never baked into the image, so an extension Dockerfile cannot replace it.
#
# WHY. Agents reach their API through the sandbox environment msb sets: the
# CCTOK placeholder bound as CLAUDE_CODE_OAUTH_TOKEN, every `env:` row of the
# cage config, --env-file keys. A pane a declared-user multiplexer starts
# through the pane helper (as-agent) begins with a clean environment, so it
# would lose them all. This file carries them; agent's zshrc sources it.
#
# WHAT. Every variable of this process's environment, which is msb's sandbox
# environment (it comes from the host config, not from agent; rc runs this
# with --keep-env and overrides only PATH), except the fixed exclusion list
# below: those describe a process or a user, not the sandbox. Each line is
# `export NAME='value'` with every ' written as '\'' so a sourcing shell
# expands nothing: a placeholder like $MSB_CCTOK stays literal. A name that
# is not a shell identifier is skipped.
#
# WHO READS IT. root:agent 0440: root and agent's group. agent can read these
# values from its own environment today, so the exposure is unchanged. Nothing
# run as a declared user sources it.
#
# ATOMIC. Written to an O_EXCL, O_NOFOLLOW temp file in /etc/rip-cage (a
# root-owned dir: agent can pre-plant or swap nothing there), then renamed.
#
# One optional argument relocates the target, for the host test only; rc
# never passes one, and the ownership step runs only as root.
import grp
import os
import re
import sys

EXCLUDE = {"PATH", "HOME", "PWD", "SHLVL", "_", "HOSTNAME", "USER", "LOGNAME", "SHELL"}
NAME = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def render(environ):
    lines = ["# Written by rc up as guest root (share/rip-cage/guest-agent-env.py). Do not edit."]
    for name in sorted(environ):
        if name in EXCLUDE or not NAME.match(name):
            continue
        lines.append("export %s='%s'" % (name, environ[name].replace("'", "'\\''")))
    return "\n".join(lines) + "\n"


def main():
    target = sys.argv[1] if len(sys.argv) > 1 else "/etc/rip-cage/agent-env"
    tmp = os.path.join(os.path.dirname(target), ".agent-env.tmp")
    try:
        os.unlink(tmp)
    except FileNotFoundError:
        pass
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        os.write(fd, render(os.environ).encode())
        if os.geteuid() == 0:
            os.fchown(fd, 0, grp.getgrnam("agent").gr_gid)
        os.fchmod(fd, 0o440)
    finally:
        os.close(fd)
    os.rename(tmp, target)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # fail loud, one line, non-zero: rc stops before init
        print("[rip-cage] ERROR: could not write /etc/rip-cage/agent-env: %s" % e, file=sys.stderr)
        sys.exit(1)

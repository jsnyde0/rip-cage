# share/rip-cage/guest-launch-declared.py -- starts the boot descriptor's
# declared-user entries, as guest root dropping straight to each user
# (rip-cage-sk79 D1, D2; rip-cage-sk79.5.7). HOST-SIDE FILE: rc up reads it and
# runs its text inside the cage after a successful init, on every create and
# every resume, PATH-proof:
#   msb exec -u root -w / <cage> -- /usr/bin/env PATH=<fixed> /usr/bin/python3 -I -c "<this file>"
# Never baked into the image, so an extension Dockerfile cannot replace it.
#
# ROOT ONLY VALIDATES AND DROPS. For every daemons[] entry carrying `user`, and
# for the multiplexers[] entry RC_MULTIPLEXER (msb sandbox environment, set by
# rc up at create) selects when it carries `user`:
#   1. validate the user (D2): in passwd; not root, uid 0 or agent; primary gid
#      not 0 or agent's; home a direct child of /home, owned by the user;
#   2. create the user's private run dir $HOME/.rip-cage-run (0700, the
#      user's), walking with O_NOFOLLOW from /home so no link is followed;
#   3. run /usr/bin/setpriv --reuid --regid --init-groups --inh-caps=-all
#      --ambient-caps=-all under /usr/bin/env -i with a fresh environment and
#      cwd = HOME, into the baked, guard-pinned run-declared <name> (a daemon)
#      or the multiplexer's start hook, synchronously.
# Root runs no start, no health, nothing in /tmp: every hook runs as the user.
#
# THE FRESH ENVIRONMENT (ADR-032 D6 shape): HOME, USER, LOGNAME, SHELL from
# passwd; the fixed PATH below; TMPDIR = the run dir; TERM and LANG from msb's
# sandbox environment (the image's ENV; rc keeps that environment for this
# step only to read those two, and it comes from the host, not from agent),
# each through attach's filter, falling back to its default.
# Nothing else carries over.
#
# FAIL LOUD (ADR-001): a bad declaration exits 1 naming the entry, and rc up
# reports the boot failed. A daemon whose health check fails is fail-WARN, as
# in init (ADR-005 D10): run-declared prints the warning and exits 0.
import json
import os
import pwd
import re
import stat
import subprocess
import sys

DESCRIPTOR = "/etc/rip-cage/boot.json"
RUN_DECLARED = "/usr/local/lib/rip-cage/run-declared"
FIXED_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
SETPRIV = "/usr/bin/setpriv"
ENV = "/usr/bin/env"
RUN_DIR = ".rip-cage-run"
# The filter attach applies to the same two values in cli/up.sh; a value that
# fails it becomes the default (rip-cage-sk79.16).
TERM_RE = re.compile(r"[A-Za-z0-9._+-]+")
LANG_RE = re.compile(r"[A-Za-z0-9._@-]+")


def safe(name, pattern, default):
    value = os.environ.get(name, "")
    return value if pattern.fullmatch(value) else default


def die(msg):
    print("[rip-cage] ERROR: " + msg, file=sys.stderr)
    sys.exit(1)


def check_user(kind, entry_name, user):
    """D2's refusals. Returns the passwd entry."""
    where = "%s '%s' declares user '%s'" % (kind, entry_name, user)
    if not isinstance(user, str) or not re.match(r"^[a-z_][a-z0-9_-]*$", user):
        die("%s, which is not a user name (ADR-001 fail-loud)." % where)
    try:
        pw = pwd.getpwnam(user)
    except KeyError:
        die("%s, which is not in passwd. The recipe's Dockerfile must create it (useradd)." % where)
    agent = pwd.getpwnam("agent")
    if user in ("root", "agent") or pw.pw_uid in (0, agent.pw_uid):
        die("%s, which is root or agent; a declared user is a separate, non-root user." % where)
    if pw.pw_gid in (0, agent.pw_gid):
        die("%s, whose primary gid %d is root's or agent's." % (where, pw.pw_gid))
    if not re.match(r"^/home/[^/]+$", pw.pw_dir) or pw.pw_dir in ("/home/.", "/home/.."):
        die("%s, whose home %s is not a direct child of /home." % (where, pw.pw_dir))
    return pw


def make_run_dir(where, pw):
    """Open /home, then the home, then the run dir, never following a link."""
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    home_fd = run_fd = -1
    top = os.open("/home", flags)
    try:
        home_fd = os.open(os.path.basename(pw.pw_dir), flags, dir_fd=top)
        st = os.fstat(home_fd)
        if st.st_uid != pw.pw_uid:
            die("%s: home %s is owned by uid %d, not the user." % (where, pw.pw_dir, st.st_uid))
        try:
            os.mkdir(RUN_DIR, 0o700, dir_fd=home_fd)
        except FileExistsError:
            pass
        run_fd = os.open(RUN_DIR, flags, dir_fd=home_fd)
        st = os.fstat(run_fd)
        if not stat.S_ISDIR(st.st_mode) or st.st_uid not in (0, pw.pw_uid):
            die("%s: %s/%s is not the user's own directory." % (where, pw.pw_dir, RUN_DIR))
        os.fchown(run_fd, pw.pw_uid, pw.pw_gid)
        os.fchmod(run_fd, 0o700)
    finally:
        for fd in (run_fd, home_fd, top):
            if fd >= 0:
                os.close(fd)
    return os.path.join(pw.pw_dir, RUN_DIR)


def run_as(pw, run_dir, argv):
    fresh = [
        "HOME=" + pw.pw_dir,
        "USER=" + pw.pw_name,
        "LOGNAME=" + pw.pw_name,
        "SHELL=" + pw.pw_shell,
        "PATH=" + FIXED_PATH,
        "TMPDIR=" + run_dir,
        "TERM=" + safe("TERM", TERM_RE, "xterm-256color"),
        "LANG=" + safe("LANG", LANG_RE, "C.UTF-8"),
    ]
    cmd = [SETPRIV, "--reuid", str(pw.pw_uid), "--regid", str(pw.pw_gid), "--init-groups",
           "--inh-caps=-all", "--ambient-caps=-all", "--", ENV, "-i"] + fresh + argv
    return subprocess.run(cmd, cwd=pw.pw_dir, env={}, stdin=subprocess.DEVNULL).returncode


def main():
    mux = os.environ.get("RC_MULTIPLEXER") or "none"
    with open(DESCRIPTOR, "rb") as f:
        desc = json.load(f)
    jobs = []
    for d in desc.get("daemons") or []:
        if isinstance(d, dict) and "user" in d:
            jobs.append(("daemon", d.get("name"), d["user"], None))
    for m in desc.get("multiplexers") or []:
        if isinstance(m, dict) and "user" in m and m.get("name") == mux:
            start = m.get("start")
            if not isinstance(start, str) or not start:
                die("multiplexer '%s' has no start hook (ADR-001 fail-loud)." % mux)
            jobs.append(("multiplexer", mux, m["user"], start))
    # Validate every declaration before starting any, so a bad one starts nothing.
    checked = []
    for kind, name, user, start in jobs:
        if not isinstance(name, str) or not re.match(r"^[A-Za-z0-9._-]+$", name):
            die("a %s entry declaring user '%s' has no usable name." % (kind, user))
        checked.append((kind, name, check_user(kind, name, user), start))
    for kind, name, pw, start in checked:
        where = "%s '%s' (user %s)" % (kind, name, pw.pw_name)
        run_dir = make_run_dir(where, pw)
        if kind == "daemon":
            print("[rip-cage] starting daemon '%s' as %s" % (name, pw.pw_name), flush=True)
            rc = run_as(pw, run_dir, ["/bin/bash", RUN_DECLARED, name])
        else:
            print("[rip-cage] multiplexer=%s: running start command as %s..." % (name, pw.pw_name), flush=True)
            rc = run_as(pw, run_dir, ["/bin/sh", "-c", start])
        if rc != 0:
            die("%s exited %d." % (where, rc))


if __name__ == "__main__":
    main()

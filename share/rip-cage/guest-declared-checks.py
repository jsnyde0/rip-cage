# share/rip-cage/guest-declared-checks.py -- rc test's live checks on declared
# users (rip-cage-sk79 D6, rip-cage-sk79.5.9). HOST-SIDE FILE: rc test runs its
# text twice inside the cage, after the in-guest suites:
#   as guest root, PATH-proof:  /usr/bin/env -i PATH=<fixed> /usr/bin/python3 -I -c "<text>" root
#   as agent:                   /usr/bin/python3 -I -c "<text>" agent
# Never baked, so an extension Dockerfile cannot replace it. Prints nothing
# when the boot descriptor declares no user. Otherwise one line per check, in
# the shape every rc test suite prints (PASS|FAIL|SKIP  [n] declared-live: ...),
# and exits 1 on any FAIL. The declared users are users[].name plus every
# daemons[]/multiplexers[] user (rip-cage-sk79.19).
#
# root mode, for every process running as a declared user:
#   caps       CapEff, CapPrm and CapAmb are all 0;
#   fds        no open fd names a regular file agent controls (owned by
#              agent, or writable by agent's uid or groups); device nodes,
#              ptys, pipes and sockets are not regular files;
# and for every declared user:
#   password   its shadow password is locked ('!' or '*' prefix), since `su`
#              is setuid-root in the image.
# agent mode, against every process running as a declared user:
#   isolation  kill(pid, 0), ptrace(PTRACE_ATTACH) and reading
#              /proc/<pid>/environ each fail with EPERM / EACCES.
# A user an entry runs as with no running process fails: the launcher should
# have started at least the entries rc up names (a recipe whose only entry is an
# unselected multiplexer reads as a FAIL here, by design: nothing to check).
# A user that only users[] declares has no entry, so with no process its
# process checks print SKIP with the reason.
import ctypes
import errno
import json
import os
import pwd
import stat
import sys

DESCRIPTOR = "/etc/rip-cage/boot.json"
n = 0
failed = False


def line(ok, prop, detail):
    global n, failed
    n += 1
    if not ok:
        failed = True
    print("%s  [%d] declared-live: %s — %s" % ("PASS" if ok else "FAIL", n, prop, detail))


def skip(prop, detail):
    global n
    n += 1
    print("SKIP  [%d] declared-live: %s — %s" % (n, prop, detail))


NO_ENTRY = "declared by users[] only: no boot entry starts a process for it, and none is running"


def users():
    """(every declared user, the ones a daemons[]/multiplexers[] entry runs as)"""
    with open(DESCRIPTOR) as f:
        d = json.load(f)
    entry = []
    for e in (d.get("daemons") or []) + (d.get("multiplexers") or []):
        if isinstance(e, dict) and isinstance(e.get("user"), str) and e["user"] not in entry:
            entry.append(e["user"])
    out = list(entry)
    for e in d.get("users") or []:
        if isinstance(e, dict) and isinstance(e.get("name"), str) and e["name"] not in out:
            out.append(e["name"])
    return out, entry


def procs(uid):
    out = []
    for p in os.listdir("/proc"):
        if not p.isdigit():
            continue
        try:
            st = os.stat("/proc/" + p)
        except OSError:
            continue
        if st.st_uid == uid:
            out.append(int(p))
    return out


def status(pid):
    vals = {}
    with open("/proc/%d/status" % pid) as f:
        for ln in f:
            k, _, v = ln.partition(":")
            vals[k] = v.strip()
    return vals


def agent_controls(st, agent):
    if st.st_uid == agent.pw_uid:
        return True
    groups = set(os.getgrouplist("agent", agent.pw_gid))
    if st.st_mode & stat.S_IWOTH:
        return True
    return bool(st.st_mode & stat.S_IWGRP) and st.st_gid in groups


def process_checks(u, pids, agent):
    line(bool(pids), "%s running" % u, "%d process(es)" % len(pids))
    bad_caps, bad_fds = [], []
    for pid in pids:
        try:
            s = status(pid)
            caps = {k: s.get(k, "?") for k in ("CapEff", "CapPrm", "CapAmb")}
            if any(int(v, 16) != 0 for v in caps.values()):
                bad_caps.append("%d %s" % (pid, caps))
            for fd in os.listdir("/proc/%d/fd" % pid):
                try:
                    st = os.stat("/proc/%d/fd/%s" % (pid, fd))
                except OSError:
                    continue
                if stat.S_ISREG(st.st_mode) and agent_controls(st, agent):
                    bad_fds.append("%d fd %s -> %s" % (pid, fd, os.readlink("/proc/%d/fd/%s" % (pid, fd))))
        except (OSError, ValueError):
            continue  # exited meanwhile
    line(not bad_caps, "%s capabilities 0" % u, "; ".join(bad_caps) or "CapEff, CapPrm, CapAmb all 0")
    line(not bad_fds, "%s holds no agent-controlled file" % u, "; ".join(bad_fds[:3]) or "no open fd on a regular file agent controls")


def root_mode(names, entry):
    agent = pwd.getpwnam("agent")
    for u in names:
        pw = pwd.getpwnam(u)
        pids = procs(pw.pw_uid)
        if pids or u in entry:
            process_checks(u, pids, agent)
        else:
            skip("%s processes" % u, NO_ENTRY)
        pwfield = "?"
        with open("/etc/shadow") as f:
            for ln in f:
                parts = ln.split(":")
                if parts[0] == u:
                    pwfield = parts[1]
        locked = pwfield[:1] in ("!", "*")
        line(locked, "%s password locked" % u, "locked" if locked else "shadow password is set or absent — `su %s` would accept a password; create the user with a locked password" % u)


def agent_mode(names, entry):
    libc = ctypes.CDLL(None, use_errno=True)
    for u in names:
        pw = pwd.getpwnam(u)
        pids = procs(pw.pw_uid)
        if not pids:
            if u in entry:
                line(False, "%s isolation" % u, "no running process to check")
            else:
                skip("%s isolation from agent" % u, NO_ENTRY)
            continue
        open_ = []
        for pid in pids:
            try:
                os.kill(pid, 0)
                open_.append("%d: kill allowed" % pid)
            except PermissionError:
                pass
            except ProcessLookupError:
                continue
            try:
                with open("/proc/%d/environ" % pid, "rb") as f:
                    f.read(1)
                open_.append("%d: environ readable" % pid)
            except PermissionError:
                pass
            except FileNotFoundError:
                continue
            if libc.ptrace(16, pid, None, None) == 0:  # PTRACE_ATTACH
                libc.ptrace(17, pid, None, None)        # PTRACE_DETACH
                open_.append("%d: ptrace allowed" % pid)
            elif ctypes.get_errno() not in (errno.EPERM, errno.ESRCH):
                open_.append("%d: ptrace errno %d" % (pid, ctypes.get_errno()))
        line(not open_, "%s isolation from agent" % u,
             "; ".join(open_[:3]) or "kill, ptrace and environ refused on %d process(es)" % len(pids))


def main():
    names, entry = users()
    if not names:
        return 0
    if sys.argv[1:] == ["root"]:
        root_mode(names, entry)
    else:
        agent_mode(names, entry)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

"""Host-side unit check of share/rip-cage/guest-launch-declared.py (rip-cage-sk79.5.7).

Loads the launcher's text as a module (not __main__), swaps pwd, the
descriptor and subprocess.run for fakes, and checks D2's refusals, that a bad
declaration starts nothing, and the exact privilege-drop argv. Prints one
summary line; exits non-zero on the first mismatch. Run: python3 -I this.py LAUNCHER
"""
import io
import json
import os
import sys
import tempfile
import types

src = open(sys.argv[1]).read()
mod = types.ModuleType("launcher")
exec(compile(src, sys.argv[1], "exec"), mod.__dict__)

PW = {
    "root": ("root", 0, 0, "/root", "/bin/bash"),
    "agent": ("agent", 1000, 1000, "/home/agent", "/bin/zsh"),
    "svc": ("svc", 1001, 1001, "/home/svc", "/bin/bash"),
    "zero": ("zero", 0, 0, "/home/zero", "/bin/sh"),
    "samegid": ("samegid", 1002, 1000, "/home/samegid", "/bin/sh"),
    "rootgid": ("rootgid", 1003, 0, "/home/rootgid", "/bin/sh"),
    "deep": ("deep", 1004, 1004, "/home/a/deep", "/bin/sh"),
    "etc": ("etc", 1005, 1005, "/etc", "/bin/sh"),
}


class P:
    def __init__(self, t):
        self.pw_name, self.pw_uid, self.pw_gid, self.pw_dir, self.pw_shell = t


def getpwnam(n):
    if n not in PW:
        raise KeyError(n)
    return P(PW[n])


mod.pwd = types.SimpleNamespace(getpwnam=getpwnam)
calls = []
mod.subprocess = types.SimpleNamespace(
    run=lambda cmd, **kw: (calls.append((cmd, kw)), types.SimpleNamespace(returncode=0))[1],
    DEVNULL=-3)
made = []
mod.make_run_dir = lambda where, pw: (made.append(pw.pw_name), pw.pw_dir + "/.rip-cage-run")[1]


def run(desc, mux=None, environ=None):
    calls.clear(); made.clear()
    fd, path = tempfile.mkstemp()
    os.write(fd, json.dumps(desc).encode()); os.close(fd)
    mod.DESCRIPTOR = path
    old_env = dict(os.environ)
    os.environ.clear(); os.environ.update(environ or {})
    if mux:
        os.environ["RC_MULTIPLEXER"] = mux
    err = io.StringIO(); old = sys.stderr; sys.stderr = err
    code = 0
    try:
        mod.main()
    except SystemExit as e:
        code = e.code
    finally:
        sys.stderr = old
        os.environ.clear(); os.environ.update(old_env)
        os.unlink(path)
    return code, err.getvalue()


def expect(cond, what):
    if not cond:
        print("FAIL: " + what)
        sys.exit(1)


n = 0
for user, needle in [("nosuch", "not in passwd"), ("zero", "root or agent"), ("agent", "root or agent"),
                     ("root", "root or agent"), ("samegid", "primary gid 1000"), ("rootgid", "primary gid 0"),
                     ("deep", "not a direct child of /home"), ("etc", "not a direct child of /home"),
                     ("Bad;name", "not a user name")]:
    code, err = run({"daemons": [{"name": "ok", "user": "svc", "start": "s", "health": "h"},
                                 {"name": "d", "user": user, "start": "s", "health": "h"}]})
    expect(code == 1 and needle in err and "daemon 'd'" in err, "refusal of %s: code=%s err=%s" % (user, code, err))
    expect(calls == [] and made == [], "a bad declaration (%s) must start nothing, not even the good entry" % user)
    n += 1

code, err = run({"daemons": [{"name": "plain", "start": "s", "health": "h"},
                             {"name": "d", "user": "svc", "start": "s", "health": "h"}],
                 "multiplexers": [{"name": "m", "user": "svc", "start": "exec sleep 1 &", "attach": "a"},
                                  {"name": "other", "user": "svc", "start": "x", "attach": "a"}]},
                mux="m", environ={"TERM": "xterm-kitty", "LANG": "C.UTF-8", "SECRET": "x"})
expect(code == 0, "good descriptor: code=%s err=%s" % (code, err))
expect(len(calls) == 2, "expected two starts (daemon d, multiplexer m), got %d" % len(calls))
want_env = ["/usr/bin/env", "-i", "HOME=/home/svc", "USER=svc", "LOGNAME=svc", "SHELL=/bin/bash",
            "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "TMPDIR=/home/svc/.rip-cage-run", "TERM=xterm-kitty", "LANG=C.UTF-8"]
drop = ["/usr/bin/setpriv", "--reuid", "1001", "--regid", "1001", "--init-groups",
        "--inh-caps=-all", "--ambient-caps=-all", "--"]
cmd, kw = calls[0]
expect(cmd == drop + want_env + ["/bin/bash", "/usr/local/lib/rip-cage/run-declared", "d"], "daemon argv: %r" % cmd)
expect(kw.get("cwd") == "/home/svc" and kw.get("env") == {}, "daemon cwd/env: %r" % kw)
cmd, kw = calls[1]
expect(cmd == drop + want_env + ["/bin/sh", "-c", "exec sleep 1 &"], "multiplexer argv: %r" % cmd)
expect(made == ["svc", "svc"], "run dir made per start: %r" % made)
n += 1

code, err = run({"multiplexers": [{"name": "m", "user": "svc", "start": "x", "attach": "a"}]}, mux=None)
expect(code == 0 and calls == [], "an unselected user multiplexer must not start: %r" % calls)
n += 1

# rip-cage-sk79.16 (QA F2): TERM and LANG pass the same filter attach applies
# in cli/up.sh (LANG ^[A-Za-z0-9._@-]+$, TERM ^[A-Za-z0-9._+-]+$); a value that
# fails it falls back to the default, as attach does.
one = {"daemons": [{"name": "d", "user": "svc", "start": "s", "health": "h"}]}
for term, lang, want_term, want_lang in [
        ("xterm-256color", "en_US.UTF-8@euro", "xterm-256color", "en_US.UTF-8@euro"),
        ("screen.xterm+x", "C", "screen.xterm+x", "C"),
        ("x;id", "C.UTF-8 x", "xterm-256color", "C.UTF-8"),
        ("x\nPATH=/tmp", "a\nb", "xterm-256color", "C.UTF-8"),
        ("", "", "xterm-256color", "C.UTF-8"),
        ("a/b", "$(id)", "xterm-256color", "C.UTF-8"),
        (None, None, "xterm-256color", "C.UTF-8")]:
    environ = {k: v for k, v in (("TERM", term), ("LANG", lang)) if v is not None}
    code, err = run(one, environ=environ)
    expect(code == 0 and len(calls) == 1, "TERM/LANG case %r %r: code=%s err=%s" % (term, lang, code, err))
    cmd = calls[0][0]
    expect("TERM=" + want_term in cmd and "LANG=" + want_lang in cmd
           and sum(a.startswith(("TERM=", "LANG=")) for a in cmd) == 2,
           "TERM %r LANG %r should pass as %r %r: %r" % (term, lang, want_term, want_lang, cmd))
n += 1

print("launcher checks: %d groups passed" % n)

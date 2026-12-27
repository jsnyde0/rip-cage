"""Host-side behavior check for share/rip-cage/guest-own-dir.py (rip-cage-sk79.3).

Usage: python3 -I tests/own-dir-check.py <path to guest-own-dir.py>

Loads own-dir's text as a module and drives check(), apply() and run() against
a scratch root the caller owns, with a stand-in passwd. Ownership cannot change
without root, so each case asserts on what own-dir DID (its refusal, exit code,
and the paths it reports chowning or skipping), not on a resulting owner; the
live cage drive asserts on the owner itself. A second filesystem cannot be
mounted without root, so the fs-crossing case stands in a device number
through own-dir's one _dev seam.
Exit 0 and a one-line summary on success; exit 1 naming every failed case.
"""
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile


def load(path):
    loader = importlib.machinery.SourceFileLoader("guest_own_dir", path)
    spec = importlib.util.spec_from_loader("guest_own_dir", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def main():
    mod = load(sys.argv[1])
    uid, gid = os.getuid(), os.getgid()
    failures = []
    cases = 0

    def case(name, ok):
        nonlocal cases
        cases += 1
        if not ok:
            failures.append(name)

    users = {
        "agent": (uid, gid, "/home/agent"),
        "agent2": (uid, gid, "/home/agent2"),
        "zero": (0, gid, "/home/zero"),
        "gzero": (uid, 0, "/home/gzero"),
        "deep": (uid, gid, "/home/x/deep"),
        "rooty": (uid, gid, "/root"),
        "dots": (uid, gid, "/home/.."),
    }

    def getpw(name):
        return users[name]

    def refused(entry, needle):
        try:
            mod.check(entry, getpw)
        except mod.Refused as e:
            return needle in str(e)
        return False

    # --- check(): every named bad input refuses, naming its case ---
    case("'..' refused", refused({"user": "agent", "path": "/home/agent/../agent2/x"}, "'..'"))
    case("'..' at the end refused", refused({"user": "agent", "path": "/home/agent/x/.."}, "'..'"))
    case("/home/agent2 is not under /home/agent",
         refused({"user": "agent", "path": "/home/agent2/x"}, "not under the home"))
    case("the home itself is not a target", refused({"user": "agent", "path": "/home/agent"}, "not under the home"))
    case("a path outside /home refused", refused({"user": "agent", "path": "/etc/x"}, "not under the home"))
    case("root user refused", refused({"user": "root", "path": "/root/x"}, "user is root"))
    case("uid 0 refused", refused({"user": "zero", "path": "/home/zero/x"}, "uid 0"))
    case("primary gid 0 refused", refused({"user": "gzero", "path": "/home/gzero/x"}, "gid 0"))
    case("unknown user refused", refused({"user": "nobody2", "path": "/home/nobody2/x"}, "not in passwd"))
    case("home not a direct child of /home refused (deep)",
         refused({"user": "deep", "path": "/home/x/deep/y"}, "not a direct child of /home"))
    case("home not a direct child of /home refused (/root)",
         refused({"user": "rooty", "path": "/root/y"}, "not a direct child of /home"))
    case("home /home/.. refused", refused({"user": "dots", "path": "/home/../y"}, "'..'"))
    case("malformed: not an object", refused(["agent", "/home/agent/x"], "malformed"))
    case("malformed: no user", refused({"path": "/home/agent/x"}, "malformed"))
    case("malformed: empty user", refused({"user": "", "path": "/home/agent/x"}, "malformed"))
    case("malformed: no path", refused({"user": "agent"}, "malformed"))
    case("malformed: relative path", refused({"user": "agent", "path": "home/agent/x"}, "malformed"))
    case("malformed: recursive not a bool", refused({"user": "agent", "path": "/home/agent/x", "recursive": "yes"}, "malformed"))
    case("malformed: unknown key", refused({"user": "agent", "path": "/home/agent/x", "mode": 7}, "unknown key"))
    case("unnormalised path refused", refused({"user": "agent", "path": "/home/agent//x"}, "empty or '.'"))
    case("'.' component refused", refused({"user": "agent", "path": "/home/agent/./x"}, "empty or '.'"))
    try:
        ok = mod.check({"user": "agent", "path": "/home/agent/.local/share/mise", "recursive": True}, getpw)
        case("a good entry is accepted", ok == (uid, gid, ["home", "agent", ".local", "share", "mise"], True))
    except mod.Refused:
        case("a good entry is accepted", False)

    with tempfile.TemporaryDirectory() as root:
        home = os.path.join(root, "home", "agent")
        outside = os.path.join(root, "outside")
        os.makedirs(os.path.join(outside, "share", "mise"))
        os.makedirs(os.path.join(outside, "agent", ".local", "share", "mise"))
        victim = os.path.join(outside, "victim")
        open(victim, "w").close()
        os.makedirs(home)

        def apply_refused(parts, recursive=False):
            try:
                mod.apply(root, parts, uid, gid, recursive)
            except mod.Refused:
                return True
            return False

        # A real directory is accepted and handed over.
        os.makedirs(os.path.join(home, ".claude"))
        done, _ = mod.apply(root, ["home", "agent", ".claude"], uid, gid, False)
        case("real dir handed over", done == [os.path.join(home, ".claude")])

        # An absent target is a no-op.
        done, _ = mod.apply(root, ["home", "agent", ".claude-state"], uid, gid, False)
        case("absent target is a no-op", done == [])

        # A symlink at EACH component of /home/agent/.local/share/mise refuses.
        mise_parts = ["home", "agent", ".local", "share", "mise"]
        for depth in range(len(mise_parts)):
            with tempfile.TemporaryDirectory() as r2:
                real = os.path.join(r2, "real")
                os.makedirs(os.path.join(real, *mise_parts[depth + 1:]) if depth + 1 < len(mise_parts) else real)
                parent = os.path.join(r2, *mise_parts[:depth])
                os.makedirs(parent, exist_ok=True)
                os.symlink(real, os.path.join(parent, mise_parts[depth]))
                try:
                    mod.apply(r2, mise_parts, uid, gid, True)
                    case(f"symlink at component {depth} ({mise_parts[depth]}) refused", False)
                except mod.Refused:
                    case(f"symlink at component {depth} ({mise_parts[depth]}) refused", True)

        # A symlink to a FILE as the final component refuses (ENOTDIR/ELOOP).
        os.symlink(victim, os.path.join(home, ".claude-state"))
        case("final-component symlink to a file refused", apply_refused(["home", "agent", ".claude-state"]))
        # A plain file as the target refuses too.
        open(os.path.join(home, ".notadir"), "w").close()
        case("a file as the target refused", apply_refused(["home", "agent", ".notadir"]))

        # Recursive: plain file handed over, hardlink skipped, symlink not followed.
        mise = os.path.join(home, ".local", "share", "mise")
        os.makedirs(os.path.join(mise, "sub"))
        plain = os.path.join(mise, "sub", "plain")
        open(plain, "w").close()
        os.symlink(outside, os.path.join(mise, "escape"))
        # A FILE symlink to a single-link outside file: neither fwalk nor the
        # hardlink check drops it, so only O_NOFOLLOW on the file open does.
        lone = os.path.join(outside, "lone")
        open(lone, "w").close()
        fsym = os.path.join(mise, "fsym")
        os.symlink(lone, fsym)
        hl = os.path.join(mise, "hl")
        os.link(victim, hl)
        other_fs = os.path.join(mise, "otherfs")
        os.makedirs(other_fs)
        open(os.path.join(other_fs, "inner"), "w").close()

        # The fs-crossing stand-in: otherfs reports a different device.
        real_dev = mod._dev
        other_ino = os.stat(other_fs).st_ino

        def fake_dev(fd):
            st = os.fstat(fd)
            return st.st_dev + 1 if st.st_ino == other_ino else st.st_dev

        mod._dev = fake_dev
        # Hand over to uid/gid -1: every owner then reads as a mismatch, so the
        # walk runs past the ownership guard, and chown(-1, -1) changes nothing,
        # so it succeeds without root.
        try:
            done, skipped = mod.apply(root, mise_parts, -1, -1, True)
        finally:
            mod._dev = real_dev
        case("recursive: plain file handed over", plain in done)
        case("recursive: hardlink skipped", hl in skipped and hl not in done)
        case("recursive: symlink not followed", os.path.join(mise, "escape") not in done)
        case("recursive: file symlink skipped, not handed over", fsym in skipped and fsym not in done)
        case("recursive: nothing outside the tree touched", not any(p.startswith(outside) for p in done))
        case("recursive: another filesystem is not entered",
             other_fs in skipped and os.path.join(other_fs, "inner") not in done)

        # The chown lands on the inode that was checked, not on whatever the name
        # says by then: swap the file for a symlink at the last moment, and record
        # the inode the chown call resolves to (rip-cage-rsh9.16).
        race = os.path.join(root, "home", "agent", "race")
        os.makedirs(race)
        swapped = os.path.join(race, "f")
        open(swapped, "w").close()
        checked_ino = os.stat(swapped).st_ino
        hits = []
        real_chown = os.chown

        def swapping_chown(path, _uid, _gid, *, dir_fd=None, follow_symlinks=True):
            os.rename(swapped, os.path.join(outside, "moved"))
            os.symlink(lone, swapped)
            hits.append(os.stat(path, dir_fd=dir_fd, follow_symlinks=follow_symlinks).st_ino)

        os.chown = swapping_chown
        try:
            mod.apply(root, ["home", "agent", "race"], -1, -1, True)
        finally:
            os.chown = real_chown
        case("recursive: a file swapped after the check is not what gets chowned", hits == [checked_ino])

        # The ownership-mismatch guard: a recursive top already ours is not walked.
        done, skipped = mod.apply(root, mise_parts, uid, gid, True)
        case("recursive top already owned is not re-walked", done == [] and skipped == [])

        # --- run(): end to end over a descriptor; refusal changes nothing ---
        desc = os.path.join(root, "boot.json")

        def run_with(owned, getpw_=getpw):
            with open(desc, "w") as f:
                json.dump({"owned_dirs": owned} if owned is not None else {}, f)
            calls = []
            real_apply = mod.apply

            def rec(*a):
                calls.append(a)
                return real_apply(*a)

            mod.apply = rec
            err = io.StringIO()
            try:
                rc = mod.run(desc, getpw_, root=root, out=err)
            finally:
                mod.apply = real_apply
            return rc, calls, err.getvalue()

        rc, calls, err = run_with([{"user": "agent", "path": "/home/agent/.claude"}])
        case("run: a good descriptor exits 0", rc == 0 and len(calls) == 1)
        rc, calls, err = run_with(None)
        case("run: no owned_dirs is a no-op", rc == 0 and calls == [])
        rc, calls, err = run_with([{"user": "agent", "path": "/home/agent/.claude"},
                                   {"user": "agent", "path": "/home/agent2/x"}])
        case("run: a refused entry exits 2 naming it, before any chown",
             rc == 2 and calls == [] and "owned_dirs[1]" in err and "not under the home" in err)
        rc, calls, err = run_with("nope")
        case("run: owned_dirs not a list exits 2", rc == 2 and "not a list" in err)
        rc, calls, err = run_with([{"user": "agent", "path": "/home/agent/.claude-state"}])
        case("run: a substituted component exits 2 naming it", rc == 2 and "not a real directory" in err)
        with open(desc, "w") as f:
            f.write("{not json")
        err = io.StringIO()
        case("run: an unreadable descriptor exits 1", mod.run(desc, getpw, root=root, out=err) == 1)
        err = io.StringIO()
        case("run: a missing descriptor exits 1",
             mod.run(os.path.join(root, "absent.json"), getpw, root=root, out=err) == 1)

    if failures:
        print("FAILED: " + "; ".join(failures))
        return 1
    print(f"{cases} cases passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""share/rip-cage/guest-own-dir.py -- own-dir: hand each folder the boot
descriptor declares to its user, as guest root, before init (rip-cage-sk79 D3).

HOST-SIDE FILE. rc reads this text from its own install and runs it inside the
cage as root, PATH-proof (rip-cage-byfh):

    msb exec -u root -w / <cage> -- /usr/bin/env -i PATH=<fixed> \
        /usr/bin/python3 -I -c "<this file>"

on every create and every resume, after the covers, cage-env and a passing
floor probe, and BEFORE init. It is never baked into the image, so an extension
Dockerfile cannot replace it. -I drops PYTHON* variables, the user site and the
script/cwd entry from sys.path, and -w / keeps the cwd off /workspace, so no
agent-planted module is imported (round 2, F2).

WHY. msb creates a mount's parent dirs and a fresh named volume root-owned, so a
folder the agent must write (~/.claude, ~/.local/share/mise, ...) needs root to
hand it over. That used to be the agent's `sudo own-agent-dir` grant; the host
now does it once at boot, so the agent holds no ownership door (ADR-002 D12 as
evolved by rip-cage-sk79 D7).

INPUT. The top-level owned_dirs[] of the root-owned, baked descriptor
/etc/rip-cage/boot.json: {"user": NAME, "path": "/home/NAME/...", "recursive":
bool (default false)}. rc-boot-merge composes recipes' entries into it.

REFUSALS (fail closed, exit 2, naming the case). Every entry is checked before
the first chown, so a check-time refusal changes nothing; a chown-time refusal
(the last case) can come after earlier entries were already handed over:
  - a malformed entry, or owned_dirs not a list;
  - a user absent from passwd, root, uid 0, or primary gid 0;
  - a home that is not a direct child of /home;
  - a path with a `..`, `.` or empty component, or not component-wise strictly
    under the user's home (/home/agent2 is not under /home/agent);
  - at chown time: a symlink or non-directory at ANY component from / down.

THE CORE, kept from cage/substrate/own-agent-dir (rip-cage-rsh9.1):
  - every component from / down is opened O_NOFOLLOW|O_DIRECTORY, so the fd is
    the real directory (dirs cannot be hardlinked);
  - a recursive entry is walked by fd (os.fwalk, follow_symlinks=False), never
    leaving the target's filesystem; each non-directory is opened
    O_PATH|O_NOFOLLOW and chowned through that fd, so the inode checked is the
    inode changed; symlinks are left alone; a file with more than one hard link
    is skipped, since it may be a root file linked in. rc up sets
    fs.protected_hardlinks=1 before this runs (rip-cage-sk79.17), but that stops
    only new links: one planted earlier stays on the rootfs across resumes;
  - the ownership-mismatch guard: a recursive target whose top is already the
    user's is not re-walked, so a large mise cache is not walked every boot.
  - an absent target is a no-op: the recipe's hook creates it as the user.

Exit: 0 done, 1 the descriptor is unreadable or not JSON, 2 refused.
"""
import json
import os
import pwd
import stat
import sys

DESCRIPTOR = "/etc/rip-cage/boot.json"
_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


# Said with a substituted component. The plant outlives a stop and a start, so
# every rc up refuses until it is gone (each way driven live, rip-cage-5d3q).
_RECOVER = ("to recover: if that path is in a host folder or named volume the cage mounts, "
            "delete the symlink there (on the host it can look like a small plain file); "
            "if not, run 'rc up --replace <project>'")


class Refused(Exception):
    """An entry rc must not act on; the message names the case."""


def _dev(fd):
    # One seam for the filesystem-crossing check, so the unit test can stand in
    # a second filesystem without root (tests/own-dir-check.py).
    return os.fstat(fd).st_dev


def _components(path):
    """The path's components, or Refused when it is not a normal absolute path."""
    if not isinstance(path, str) or not path.startswith("/"):
        raise Refused("malformed entry: path is not an absolute path string")
    parts = path.split("/")[1:]
    if any(p == ".." for p in parts):
        raise Refused("path contains '..'")
    if any(p in ("", ".") for p in parts):
        raise Refused("path has an empty or '.' component (write it normalised)")
    return parts


def check(entry, getpw):
    """Validate one entry. Returns (uid, gid, rel_parts, recursive): rel_parts
    are the components below / (home first). getpw(name) -> (uid, gid, home),
    raising KeyError for an unknown user. Raises Refused naming the case."""
    if not isinstance(entry, dict):
        raise Refused("malformed entry: not an object")
    unknown = set(entry) - {"user", "path", "recursive"}
    if unknown:
        raise Refused("malformed entry: unknown key(s) " + ", ".join(sorted(unknown)))
    user = entry.get("user")
    if not isinstance(user, str) or not user or "/" in user:
        raise Refused("malformed entry: user is not a non-empty name")
    recursive = entry.get("recursive", False)
    if not isinstance(recursive, bool):
        raise Refused("malformed entry: recursive is not true or false")
    parts = _components(entry.get("path"))
    if user == "root":
        raise Refused("user is root")
    try:
        uid, gid, home = getpw(user)
    except KeyError:
        raise Refused(f"user {user!r} is not in passwd") from None
    if uid == 0:
        raise Refused(f"user {user!r} is uid 0")
    if gid == 0:
        raise Refused(f"user {user!r} has primary gid 0")
    home_parts = home.split("/")[1:] if home.startswith("/") else []
    if len(home_parts) != 2 or home_parts[0] != "home" or home_parts[1] in ("", ".", ".."):
        raise Refused(f"home {home!r} of user {user!r} is not a direct child of /home")
    if len(parts) <= 2 or parts[:2] != home_parts:
        raise Refused(f"path is not under the home {home} of user {user!r}")
    return uid, gid, parts, recursive


def _open_nofollow(root, parts):
    """fd of root/parts with no symlink at any component; None when a component
    is absent. Raises OSError (ELOOP, ENOTDIR) on a substituted component."""
    fd = os.open(root, _DIR_FLAGS)
    try:
        for part in parts:
            try:
                nfd = os.open(part, _DIR_FLAGS, dir_fd=fd)
            except FileNotFoundError:
                os.close(fd)
                return None
            os.close(fd)
            fd = nfd
        return fd
    except BaseException:
        os.close(fd)
        raise


def _own_fd(fd, uid, gid):
    st = os.fstat(fd)
    if st.st_uid != uid or st.st_gid != gid:
        os.fchown(fd, uid, gid)


def apply(root, parts, uid, gid, recursive):
    """Hand root/parts to uid:gid. Returns (done, skipped) path lists. Raises
    Refused on a substituted component."""
    done, skipped = [], []
    top = os.path.join(root, *parts)
    try:
        fd = _open_nofollow(root, parts)
    except OSError as e:
        raise Refused(f"{top} is not a real directory at every component ({e.strerror}); {_RECOVER}") from None
    if fd is None:
        return done, skipped
    try:
        st = os.fstat(fd)
        if recursive and st.st_uid == uid and st.st_gid == gid:
            return done, skipped  # the ownership-mismatch guard: already handed over
        _own_fd(fd, uid, gid)
        done.append(top)
        if not recursive:
            return done, skipped
        top_dev = _dev(fd)
        for rel, dirs, files, rfd in os.fwalk(".", dir_fd=fd, follow_symlinks=False):
            base = os.path.normpath(os.path.join(top, rel))
            if _dev(rfd) != top_dev:
                dirs[:] = []
                skipped.append(base)
                continue
            if rel != ".":
                _own_fd(rfd, uid, gid)
                done.append(base)
            for name in files:
                path = os.path.join(base, name)
                try:
                    efd = os.open(name, os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=rfd)
                except OSError:
                    skipped.append(path)
                    continue
                try:
                    est = os.fstat(efd)
                    if stat.S_ISLNK(est.st_mode) or est.st_nlink > 1:
                        skipped.append(path)
                        continue
                    if est.st_uid != uid or est.st_gid != gid:
                        # The O_PATH fd's /proc magic link names exactly this inode.
                        os.chown(f"/proc/self/fd/{efd}", uid, gid)
                    done.append(path)
                finally:
                    os.close(efd)
        return done, skipped
    finally:
        os.close(fd)


def run(descriptor, getpw, root="/", out=sys.stderr):
    """The whole step: read, check every entry, then apply. Returns the exit code."""
    try:
        with open(descriptor, encoding="utf-8") as f:
            desc = json.load(f)
    except (OSError, ValueError) as e:
        print(f"own-dir: ERROR: cannot read the boot descriptor {descriptor}: {e}", file=out)
        return 1
    entries = desc.get("owned_dirs", []) if isinstance(desc, dict) else None
    if not isinstance(entries, list):
        print("own-dir: refused: owned_dirs in the boot descriptor is not a list", file=out)
        return 2
    checked = []
    for i, entry in enumerate(entries):
        try:
            checked.append(check(entry, getpw))
        except Refused as e:
            print(f"own-dir: refused owned_dirs[{i}] {json.dumps(entry)}: {e}", file=out)
            return 2
    for i, (uid, gid, parts, recursive) in enumerate(checked):
        try:
            _done, skipped = apply(root, parts, uid, gid, recursive)
        except Refused as e:
            print(f"own-dir: refused owned_dirs[{i}]: {e}", file=out)
            return 2
        for path in skipped:
            print(f"own-dir: skipped {path} (symlink, hardlink or other filesystem)", file=out)
    return 0


def _getpw(name):
    p = pwd.getpwnam(name)
    return p.pw_uid, p.pw_gid, p.pw_dir


if __name__ == "__main__":
    sys.exit(run(DESCRIPTOR, _getpw))

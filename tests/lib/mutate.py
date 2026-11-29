#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = []
# ///
"""Scoped one-line mutation runner for shell targets (rip-cage-1as6.22).

usage: uv run tests/lib/mutate.py --target cli/lib/protected_paths.sh \
           --tests 'tests/test-protected-paths-*.sh' [--max 25] [--timeout 120]

For each deterministic one-line mutant of --target, copies the git tree (tracked + untracked-unignored)
(working-tree contents) to a scratch dir, applies the mutant there, runs each
covering test with `bash`, and reports:
  KILLED     a test exited non-zero, timed out, or printed a FAIL line
  SURVIVED   every test exited 0 with no FAIL line
  UNJUDGED   no kill, and every test self-skipped (SKIP line) -- cannot be judged
  INVALID    the mutant fails `bash -n`; not counted
The real checkout is never touched. A baseline (unmutated) run goes first; if
it already fails, the run aborts, since kills would be meaningless.
Control: --tests tests/lib/fixtures/always-pass.sh must yield all SURVIVED.
"""
import argparse, glob, os, re, shutil, signal, subprocess, sys, tempfile

# (name, regex, replacement) applied to code lines (comments skipped).
OPS = [
    ("-eq->-ne", re.compile(r" -eq "), " -ne "),
    ("-ne->-eq", re.compile(r" -ne "), " -eq "),
    ("-z->-n", re.compile(r"(\[\[? )-z "), r"\1-n "),
    ("-n->-z", re.compile(r"(\[\[? )-n "), r"\1-z "),
    ("==->!=", re.compile(r" == "), " != "),
    ("!=->==", re.compile(r" != "), " == "),
    ("drop || exit/return", re.compile(r" \|\| (?:exit|return)(?: \d+)?\s*(?=$|;|\})"), ""),
    ("drop leading !", re.compile(r"(\bif |\[\[ |\[ |&& |\|\| )! "), r"\1"),
    ("exit 1->0", re.compile(r"\bexit 1\b"), "exit 0"),
    ("return 1->0", re.compile(r"\breturn 1\b"), "return 0"),
]


def candidates(text):
    lines = text.split("\n")
    out = []
    for i, line in enumerate(lines):
        if line.lstrip().startswith("#"):
            continue
        for name, rx, rep in OPS:
            for m in rx.finditer(line):
                out.append((i, name, line[: m.start()] + rep_expand(m, rep) + line[m.end():]))
    return lines, out


def rep_expand(m, rep):
    return m.expand(rep)


def pick(cands, cap):
    if cap <= 0 or len(cands) <= cap:
        return cands
    step = len(cands) / cap  # evenly spaced, deterministic
    return [cands[int(k * step)] for k in range(cap)]


def copy_tree(root, dest):
    files = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"], capture_output=True, check=True).stdout.split(b"\0")
    for f in files:
        if not f:
            continue
        rel = f.decode()
        src = os.path.join(root, rel)
        if not os.path.lexists(src):
            continue
        dst = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        if os.path.islink(src):
            os.symlink(os.readlink(src), dst)
        else:
            shutil.copy2(src, dst)


def kill_group(p):
    """SIGKILL p's whole process group, then reap p and drain its pipes."""
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        p.communicate(timeout=5)
    except subprocess.TimeoutExpired:  # a member escaped the group and holds a pipe
        p.kill()
        p.wait()


def run_tests(tree, tests, timeout):
    """-> (verdict, detail) with verdict in KILLED / SURVIVED / UNJUDGED."""
    skipped = 0
    for t in tests:
        # Own session + killpg: subprocess.run(timeout=) kills only the direct
        # bash child, orphaning any forked subshell still looping (rip-cage-jqmj).
        p = subprocess.Popen(["bash", t], cwd=tree, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            stdout, stderr = p.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            kill_group(p)
            return "KILLED", f"{t}: timeout"
        kill_group(p)  # also reap background stragglers a finished test left behind
        out = stdout + stderr
        if p.returncode != 0:
            return "KILLED", f"{t}: exit {p.returncode}"
        m = re.search(r"^FAIL.*$", out, re.M)
        if m:
            return "KILLED", f"{t}: {m.group(0)[:100]}"
        if re.search(r"^SKIP", out, re.M):
            skipped += 1
    if skipped == len(tests):
        return "UNJUDGED", "every test self-skipped"
    return "SURVIVED", ""


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--target", required=True)
    ap.add_argument("--tests", required=True, nargs="+", help="globs or files, relative to repo root")
    ap.add_argument("--max", type=int, default=25, help="mutant cap (0 = no cap)")
    ap.add_argument("--timeout", type=int, default=120, help="per-test seconds")
    a = ap.parse_args()

    root = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True).stdout.strip()
    tests = sorted({os.path.relpath(f, root) for pat in a.tests for f in glob.glob(os.path.join(root, pat))})
    if not tests:
        sys.exit("no test files matched")
    with open(os.path.join(root, a.target)) as fh:
        text = fh.read()
    lines, cands = candidates(text)
    chosen = pick(cands, a.max)
    print(f"target={a.target} tests={len(tests)} candidates={len(cands)} running={len(chosen)}")

    counts = {"KILLED": 0, "SURVIVED": 0, "UNJUDGED": 0, "INVALID": 0}
    with tempfile.TemporaryDirectory(prefix="mutate-") as scratch:
        base = os.path.join(scratch, "baseline")
        copy_tree(root, base)
        v, d = run_tests(base, tests, a.timeout)
        if v == "KILLED":
            sys.exit(f"baseline (unmutated) already fails: {d}; aborting")
        print(f"baseline: {v if v == 'UNJUDGED' else 'green'} (unmutated)")
        shutil.rmtree(base)
        for n, (i, name, newline) in enumerate(chosen):
            tree = os.path.join(scratch, f"m{n}")
            copy_tree(root, tree)
            mutated = lines[:i] + [newline] + lines[i + 1:]
            tp = os.path.join(tree, a.target)
            with open(tp, "w") as fh:
                fh.write("\n".join(mutated))
            label = f"{a.target}:{i + 1} [{name}] `{lines[i].strip()[:70]}` -> `{newline.strip()[:70]}`"
            if subprocess.run(["bash", "-n", tp], capture_output=True).returncode != 0:
                v, d = "INVALID", "bash -n fails"
            else:
                v, d = run_tests(tree, tests, a.timeout)
            counts[v] += 1
            print(f"{v:9} {label}" + (f"  ({d})" if d and v != "SURVIVED" else ""), flush=True)
            shutil.rmtree(tree)
    judged = counts["KILLED"] + counts["SURVIVED"]
    print(f"TOTAL killed={counts['KILLED']} survived={counts['SURVIVED']} unjudged={counts['UNJUDGED']} invalid={counts['INVALID']} (kill ratio {counts['KILLED']}/{judged})")


if __name__ == "__main__":
    main()

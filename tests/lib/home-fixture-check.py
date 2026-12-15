"""Fixture-honesty check for the launch-argument ratchet (rip-cage-vgtv.7).

The populated-HOME fixture in tests/test-up-run-args-e2e.sh plants a source for
every host condition `rc up` tests while building the `msb create` argv. This
script is the static half that keeps the fixture honest: it lists every
`${HOME}/<path>` (and the realpath copies `${_hr}` / `${_home}`) that `cli/`
names in code, and fails on each one the fixture does not plant and the
EXEMPT table below does not explain.

Usage: home-fixture-check.py --cli cli --fixture tests/test-up-run-args-e2e.sh

A cli path Q is covered when the fixture plants P with P == Q or P under Q.
Comment lines are not code and are skipped.
"""

import argparse
import glob
import os
import re
import sys

# `${HOME}/x`, `$HOME/x`, and the realpath copies `${_hr}/x`, `${_home}/x`.
HOME_PATH = re.compile(r"(?<!\\)\$\{?(?:HOME|_hr|_home)\}?/([^\"'\s}$)`;|:]*)")
# What the fixture plants: "$h/x", "${TEST_HOME}/x", "$TEST_HOME/x".
PLANTED = re.compile(r"(?:\$h|\$\{?TEST_HOME\}?)/([^\"'\s}$)`;|:]*)")

# Paths cli/ names under HOME that do NOT decide whether an argument reaches the
# argv. Each is a reviewed claim; adding one is the edit that says "this path
# cannot add a launch argument". Prefix match on whole path components.
EXEMPT = {
    ".config": "XDG config root: rc reads the cage config, tools declaration and protected-paths here; none is a host condition on an argument (the fixture sets XDG_CONFIG_HOME)",
    ".local/state": "rc's own state dir, created by rc; the only argument it feeds (rc.state-dir) is gated on the host-tool declaration, not on this path",
    ".cache/rc": "rc's own scratch (gitfile copy, hidden-repo placeholder), created by rc, not a host condition",
    ".cache/rip-cage": "rc's own per-cage cache dir, created by rc, not a host condition",
    ".claude/projects": "the cage's own project key dir, created by rc itself (_up_precreate_state_sources, for a declared state dir); a config row's source, never an rc argument",
    ".claude/sessions": "the cage's own sessions dir, created by rc itself; a config row's source, never an rc argument",
    ".microsandbox": "msb's storage root: rc build reads its mode only to word a failed msb load's chmod hint (rip-cage-14j4); never an rc up argument",
}


def under(path, base):
    return path == base or path.startswith(base + "/")


def cli_paths(cli_dir):
    found = {}
    for f in sorted(glob.glob(os.path.join(cli_dir, "**", "*.sh"), recursive=True)):
        with open(f, encoding="utf-8") as fh:
            for n, line in enumerate(fh, 1):
                if line.lstrip().startswith("#"):
                    continue
                for m in HOME_PATH.finditer(line):
                    p = m.group(1).rstrip("/")
                    if p:
                        found.setdefault(p, []).append(f"{f}:{n}")
    return found


def planted_paths(fixture):
    with open(fixture, encoding="utf-8") as fh:
        text = fh.read()
    return {m.group(1).rstrip("/") for m in PLANTED.finditer(text) if m.group(1).rstrip("/")}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--cli", required=True)
    ap.add_argument("--fixture", required=True)
    args = ap.parse_args(argv)
    cli = cli_paths(args.cli)
    planted = planted_paths(args.fixture)
    bad = 0
    for q in sorted(cli):
        if any(under(p, q) for p in planted):
            continue
        if any(under(q, e) for e in EXEMPT):
            continue
        bad += 1
        print(f"NO-FIXTURE-LINE ${{HOME}}/{q}  ({', '.join(cli[q][:3])}): cli/ names this host path but the populated-HOME fixture plants no source for it and it is not in EXEMPT")
    print(f"home-fixture-check: {len(cli)} cli path(s), {len(planted)} planted, {bad} without a fixture line")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

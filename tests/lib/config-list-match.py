"""Match the rc-added tokens of an `msb create` argv against the config.md list.

rip-cage-vgtv.3. docs/reference/config.md section "What `rc up` adds to the
`msb create` argv" is the one full list of what `rc up` puts on that command
line beyond the --conf file. This script is the scripted half of that claim:
it reads the section's table and one or more argv snapshots (one argument per
line, as tests/test-up-run-args-e2e.sh records them) and names every token no
row matches. The ratchet rip-cage-vgtv.7 imports or shells out to the same
script; nothing here is specific to one test.

Usage:
  config-list-match.py --list docs/reference/config.md --argv SNAP [--argv SNAP ...]
  config-list-match.py --list docs/reference/config.md --entries      # rows as JSON
  config-list-match.py --argv SNAP --tokens                            # tokens only

Exit 0 only when the list parses clean and no snapshot has a miss.

Token notation (also stated in the config.md section): `FLAG KEY`, where KEY is
  -v, --mount-file  guest path, plus ":ro" when read-only; the guest path is
                    prefixed "=" when the host path is the same string (a
                    mirror mount) and "hidden:" when the host side is rc's
                    hidden-repo placeholder directory
  -e                variable name       --label  label key
  --tmpfs           guest path          --vsock  port
  anything else     the flag alone (value elided); unknown flags keep their value
Row patterns are fnmatch globs against that string.
"""

import argparse
import fnmatch
import json
import re
import sys

HEADING = re.compile(r"^## What `rc up` adds to the `msb create` argv\s*$")
KIND_OK = re.compile(r"^(floor|mechanic|default rip-cage-[a-z0-9]+(\.[0-9]+)*)$")
FLAGS_WITH_VALUE = {
    "--conf", "--name", "--log-level", "--workdir", "-p", "-e", "--label",
    "-v", "--mount-file", "--tmpfs", "--vsock", "--secret",
}
# rip-cage-vgtv.7: the ADR-027 D5 projection rows' guest paths. A row whose token
# mounts one of these must be `default <bead>`, whatever its D5 column says, so
# a hard-wired projection cannot be relabelled mechanic to escape the bead rule.
D5_GUEST_PATHS = (
    "/home/agent/.rc-context/*",       # skills, commands, agents, both CLAUDE.md, pi pieces, preferences, output-styles
    "/home/agent/.claude/projects*",   # D5 projects/sessions default row
    "/home/agent/.claude/sessions*",
)
HIDDEN_SRC = re.compile(r"(^|/)hidden-repo$")


def parse_list(text):
    """Return (rows, errors). Each row: dict(token, kind, d5, when, line)."""
    rows, errors = [], []
    in_section = False
    for n, line in enumerate(text.splitlines(), 1):
        if HEADING.match(line):
            in_section = True
            continue
        if in_section and line.startswith("## "):
            break
        if not in_section or not line.startswith("| `"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split(" | ")]
        if len(cells) < 4:
            errors.append(f"LIST-ERROR line {n}: row has {len(cells)} cells, want 4: {line[:80]}")
            continue
        tok = cells[0]
        if not (tok.startswith("`") and tok.endswith("`") and tok.count("`") == 2):
            errors.append(f"LIST-ERROR line {n}: first cell is not one backticked token: {tok}")
            continue
        tok = tok[1:-1]
        kind, d5 = cells[1], cells[2]
        row = {"token": tok, "kind": kind, "d5": d5, "when": cells[3], "line": n}
        if not KIND_OK.match(kind):
            errors.append(f"LIST-ERROR line {n}: `{tok}` Kind '{kind}' is not floor, mechanic or 'default <bead>'")
        if d5 != "-" and not kind.startswith("default "):
            errors.append(f"LIST-ERROR line {n}: `{tok}` implements D5 row '{d5}' so its Kind must be default <bead>, not '{kind}'")
        flag, _, key = tok.partition(" ")
        if flag in ("-v", "--mount-file") and key and not kind.startswith("default "):
            guest = re.sub(r"^(=|hidden:)", "", key)
            guest = re.sub(r":ro$", "", guest)
            if any(fnmatch.fnmatchcase(guest, g) for g in D5_GUEST_PATHS):
                errors.append(f"LIST-ERROR line {n}: `{tok}` mounts {guest}, an ADR-027 D5 projection path, so its Kind must be default <bead>, not '{kind}'")
        if flag in ("-v", "-e", "--label") and key and set(key) <= {"*"}:
            errors.append(f"LIST-ERROR line {n}: `{tok}` is too broad: a flag-wide pattern can never miss")
        rows.append(row)
    if not rows and not errors:
        errors.append("LIST-ERROR: no rows found under the section heading (a list that reads empty would match nothing)")
    return rows, errors


def extract_tokens(argv_lines):
    """Turn an argv (one argument per line) into [(token, raw)] pairs."""
    toks = []
    i, n = 0, len(argv_lines)
    while i < n:
        a = argv_lines[i]
        if a in ("msb", "create"):
            i += 1
            continue
        if "=" in a and a.startswith("--") and a.split("=", 1)[0] in ("--cpus", "--memory", "--pids-limit"):
            toks.append((a.split("=", 1)[0], a))
            i += 1
            continue
        if a not in FLAGS_WITH_VALUE and a.startswith("-"):
            if i + 1 < n and not argv_lines[i + 1].startswith("-") and a not in ("--replace",):
                # unknown flag with a value: keep the value so the miss names it
                toks.append((f"{a} {argv_lines[i + 1]}", f"{a} {argv_lines[i + 1]}"))
                i += 2
            else:
                toks.append((a, a))
                i += 1
            continue
        val = argv_lines[i + 1] if i + 1 < n else ""
        raw = f"{a} {val}"
        if a in ("--conf", "--name", "--log-level", "--workdir"):
            toks.append((a, raw))
        elif a == "-p":
            toks.append((f"-p {val}", raw))
        elif a == "-e":
            toks.append((f"-e {val.split('=', 1)[0]}", raw))
        elif a == "--label":
            toks.append((f"--label {val.split('=', 1)[0]}", raw))
        elif a == "--tmpfs":
            toks.append((f"--tmpfs {val}", raw))
        elif a == "--vsock":
            toks.append((f"--vsock {val.rsplit(':', 1)[-1]}", raw))
        elif a in ("-v", "--mount-file"):
            toks.append((f"{a} {mount_key(val)}", raw))
        else:
            toks.append((raw, raw))
        i += 2
    return toks


def mount_key(spec):
    parts = spec.split(":")
    src, dst = parts[0], parts[1] if len(parts) > 1 else ""
    mode = ":" + parts[2] if len(parts) > 2 else ""
    if HIDDEN_SRC.search(src):
        return f"hidden:{dst}{mode}"
    if src == dst:
        return f"={dst}{mode}"
    return f"{dst}{mode}"


def row_matches(row_token, token):
    return fnmatch.fnmatchcase(token, row_token)


def match_snapshot(rows, argv_lines):
    toks = extract_tokens(argv_lines)
    misses = [(t, raw) for t, raw in toks if not any(row_matches(r["token"], t) for r in rows)]
    return toks, misses


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--list", help="docs/reference/config.md")
    ap.add_argument("--argv", action="append", default=[], help="argv snapshot (one argument per line); repeatable")
    ap.add_argument("--entries", action="store_true", help="print the list rows as JSON")
    ap.add_argument("--tokens", action="store_true", help="print each snapshot's extracted tokens")
    args = ap.parse_args(argv)

    rows, errors = [], []
    if args.list:
        with open(args.list, encoding="utf-8") as fh:
            rows, errors = parse_list(fh.read())
    for e in errors:
        print(e)
    if args.entries:
        print(json.dumps(rows, indent=1))
    failed = bool(errors)
    for path in args.argv:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().split("\n")
        if lines and lines[-1] == "":
            lines.pop()
        if args.tokens:
            for t, _raw in extract_tokens(lines):
                print(f"{path}: {t}")
        if not args.list:
            continue
        toks, misses = match_snapshot(rows, lines)
        for t, _raw in misses:
            print(f"MISS {path}: {t}")
        print(f"snapshot {path}: {len(toks)} tokens, {len(misses)} misses")
        failed = failed or bool(misses)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

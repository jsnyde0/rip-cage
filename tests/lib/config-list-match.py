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
  -e                NAME=VALUE          --label  KEY=VALUE
  --tmpfs           guest path          --vsock  PATH:PORT (the whole value)
  --workdir, --log-level, -p   the flag and its value
  --conf, --name, --cpus, --memory, --replace
                    the flag alone (the value is computed per launch, elided)
  anything else     the flag and its value
Row patterns are fnmatch globs against that string. `{protected}` in a row
stands for one name from the protected-paths list (the guest path's basename
must match a line of it). A row's "When it appears" cell may open with `xN:` to
declare that its token appears up to N times in one snapshot; otherwise a row
with no glob in its name matches at most one token, and every token at most
once.
"""

import argparse
import fnmatch
import json
import os
import re
import sys

HEADING = re.compile(r"^## What `rc up` adds to the `msb create` argv\s*$")
KIND_OK = re.compile(r"^(floor|mechanic|default rip-cage-[a-z0-9]+(\.[0-9]+)*)$")
# Flags a row may name bare (value elided): the value is computed per launch.
BARE_OK = {"--conf", "--name", "--replace", "--cpus", "--memory"}
FLAG_WORD = re.compile(r"^-{1,2}[A-Za-z][A-Za-z-]*$")
MULT_DECL = re.compile(r"^x([0-9]+):\s")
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
D5_EXACT = ("/home/agent/.rc-context",)
PROTECTED_NAMES = []  # loaded from the protected-paths list (--protected-paths)


def has_literal(key):
    """True when KEY holds a literal character: an alphanumeric outside a
    bracket class, or a non-negated bracket class holding one. `*?`, `/*`,
    `[!x]*` and `[/]*` hold none, so a row of that shape can match anything."""
    i, n = 0, len(key)
    while i < n:
        c = key[i]
        if c == "[":
            j = key.find("]", i + 2)
            if j < 0:
                return False
            cls = key[i + 1:j]
            if not cls.startswith(("!", "^")) and any(ch.isalnum() for ch in cls):
                return True
            i = j + 1
            continue
        if c.isalnum():
            return True
        i += 1
    return False


def is_d5_guest(guest):
    return guest in D5_EXACT or any(fnmatch.fnmatchcase(guest, g) for g in D5_GUEST_PATHS)


def guest_of(flag, key):
    """The guest path a -v / --mount-file / --tmpfs key names."""
    guest = re.sub(r"^(=|hidden:)", "", key)
    return re.sub(r":ro$", "", guest)


def load_protected(path):
    names = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            names.append(re.sub(r"^(file|prune):", "", line))
    return names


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
        if not FLAG_WORD.match(flag):
            errors.append(f"LIST-ERROR line {n}: `{tok}` is too broad: the row must start with one literal flag")
        elif not key and flag not in BARE_OK:
            errors.append(f"LIST-ERROR line {n}: `{tok}` is too broad: a flag-wide pattern can never miss (only {', '.join(sorted(BARE_OK))} stand alone)")
        elif key and not has_literal(key):
            errors.append(f"LIST-ERROR line {n}: `{tok}` is too broad: its key has no literal character, so it can match any argument")
        m = MULT_DECL.match(cells[3])
        row["mult"] = int(m.group(1)) if m else 1
        name_part = key.split("=", 1)[0] if flag in ("-e", "--label") else key
        row["single"] = not re.search(r"[*?\[{]", name_part)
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
        if "=" in a and a.startswith("--") and a.split("=", 1)[0] in ("--cpus", "--memory"):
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
        if a in ("--conf", "--name"):
            toks.append((a, raw))
        elif a in ("-p", "-e", "--label", "--tmpfs", "--vsock", "--log-level", "--workdir"):
            toks.append((f"{a} {val}", raw))
        elif a in ("-v", "--mount-file"):
            toks.append((f"{a} {mount_key(val)}", raw))
        else:
            toks.append((raw, raw))
        i += 2
    return toks


def mount_key(spec):
    parts = spec.split(":")
    src, dst = parts[0], parts[1] if len(parts) > 1 else ""
    # The config row's own limits passed on (rip-cage-p4ss.6, rip-cage-u105), not a different mount.
    opts = [o for o in ":".join(parts[2:]).split(",")
            if o and not o.startswith("quota=") and o not in ("nosuid", "noexec", "nodev")]
    mode = ":" + ",".join(opts) if opts else ""
    if HIDDEN_SRC.search(src):
        return f"hidden:{dst}{mode}"
    if src == dst:
        return f"={dst}{mode}"
    return f"{dst}{mode}"


def row_matches(row_token, token):
    if "{protected}" in row_token:
        if not fnmatch.fnmatchcase(token, row_token.replace("{protected}", "*")):
            return False
        flag, _, key = token.partition(" ")
        base = guest_of(flag, key).rsplit("/", 1)[-1]
        return any(fnmatch.fnmatchcase(base, name) for name in PROTECTED_NAMES)
    return fnmatch.fnmatchcase(token, row_token)


def match_snapshot(rows, argv_lines):
    """Return (tokens, misses, dups, kind_errors); the last three are lists of strings."""
    toks = extract_tokens(argv_lines)
    misses, kind_errors, owned, seen = [], [], {}, {}
    for t, _raw in toks:
        hits = [r for r in rows if row_matches(r["token"], t)]
        if not hits:
            misses.append(t)
            continue
        owner = hits[0]
        owned[owner["line"]] = owned.get(owner["line"], []) + [t]
        if not owner["single"]:
            seen[t] = seen.get(t, 0) + 1
        flag, _, key = t.partition(" ")
        if flag in ("-v", "--mount-file") and is_d5_guest(guest_of(flag, key)):
            if not any(r["kind"].startswith("default ") for r in hits):
                kinds = ", ".join(sorted({r["kind"] for r in hits}))
                kind_errors.append(f"{t} mounts an ADR-027 D5 projection path but only rows of Kind {kinds} name it; a `default <bead>` row must")
    dups = []
    for r in rows:
        ts = owned.get(r["line"], [])
        if r["single"] and len(ts) > r["mult"]:
            dups.append(f"{r['token']} x{len(ts)} (row allows {r['mult']}): {', '.join(ts)}")
    for t, c in seen.items():
        if c > 1 and not any(t in d for d in dups):
            dups.append(f"{t} x{c}")
    return toks, misses, dups, kind_errors


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--list", help="docs/reference/config.md")
    ap.add_argument("--argv", action="append", default=[], help="argv snapshot (one argument per line); repeatable")
    ap.add_argument("--protected-paths", default=None, help="the protected-paths list a {protected} row reads (default: share/rip-cage/protected-paths)")
    ap.add_argument("--entries", action="store_true", help="print the list rows as JSON")
    ap.add_argument("--tokens", action="store_true", help="print each snapshot's extracted tokens")
    args = ap.parse_args(argv)

    pp = args.protected_paths or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "share", "rip-cage", "protected-paths")
    PROTECTED_NAMES[:] = load_protected(pp) if os.path.exists(pp) else []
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
        toks, misses, dups, kind_errors = match_snapshot(rows, lines)
        for t in misses:
            print(f"MISS {path}: {t}")
        for d in dups:
            print(f"DUP {path}: {d}")
        for k in kind_errors:
            print(f"KIND {path}: {k}")
        print(f"snapshot {path}: {len(toks)} tokens, {len(misses)} misses, {len(dups)} duplicates, {len(kind_errors)} kind errors")
        failed = failed or bool(misses or dups or kind_errors)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

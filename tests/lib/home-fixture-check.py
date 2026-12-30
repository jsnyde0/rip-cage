"""Static half of the launch-argument ratchet (rip-cage-vgtv.7, rip-cage-yw9a).

tests/test-argv-ratchet.sh reads the LIVE `msb create` argv, which only shows an
argument whose host condition the fixture in tests/test-up-run-args-e2e.sh
meets. This script covers what the fixture could miss, in three checks:

  conditions  a host condition `cli/` spells in code (a path under ${HOME},
              the realpath copies ${_hr}/${_home}, ~/ or an $XDG_*_HOME root;
              an absolute path in a file test, or an /etc path a guard line
              reads; a `git config` key or --list) is planted by the fixture, or
              an EXEMPT table below says why it needs no line NO-FIXTURE-LINE
  arguments   a place `cli/` appends a launch argument (the shapes of SITE) is
              named by a row of docs/reference/config.md, whatever condition
              guards it. A place whose text does not name its argument (all
              variables, a computed KEY or guest path) is pinned in OPAQUE_SITES
                                              UNNAMED-ARG / OPAQUE-SITE
  sources     (--sources) in a real argv, every mount a `floor` row names comes
              from the host path that row is about         FLOOR-SOURCE

Usage:
  home-fixture-check.py --cli cli --fixture tests/test-up-run-args-e2e.sh [--list config.md]
  home-fixture-check.py --list config.md --sources ARGV --root HOST=GUEST
      [--hidden-src PATH] [--cover-src PATH] [--need-row=TOKEN ...] [--need-git-rows]

A cli path Q is covered when the fixture plants P with P == Q or P under Q.
Comment lines are not code and are skipped; a backslash continuation is joined.

LIMITS. This reads shell text with regular expressions, so it catches the common
spellings of an honest edit, not every one. NOT seen:
  - a condition reached through a variable (`f=/etc/x; [[ -e $f ]]`), or one
    that asks whether a program is on PATH (`command -v x`);
  - a file read by a command other than stat, cat, grep or readlink, and an
    absolute path outside /etc read by those;
  - an argument built with mapfile, read or `printf -v`, or in an array not
    listed in ARGV_ARRAYS whose first element is not a literal flag.
An unseen condition still leaves its argument to `arguments`, which is red only
when no row names that argument: a second, conditional copy of a named one stays
green. The backstop is the live argv (A2 in tests/test-argv-ratchet.sh), which
sees whatever the fixture's own conditions light, however it was built.
"""

import argparse
import bisect
import fnmatch
import functools
import glob
import importlib.util
import os
import re
import sys

PLAIN_CHARS = r"[^\"'\s}$)`;|:]*"
# The same, with a simple expansion inside the path kept (path_name() shows it as *).
EXPANSION = r"\$\{[^{}]*\}|\$\w+"
PATH_CHARS = r"(?:[^\"'\s}$)`;|:]|" + EXPANSION + ")*"
# `${HOME}/x`, `$HOME/x`, `"$HOME"/x`, `${HOME:-}/x`, `${HOME%/}/x`, HOME
# as another expansion's default (`${X:-$HOME}/x`, `${X:-${HOME}}/x`), and the
# realpath copies `${_hr}/x`, `${_home}/x`.
HOME_PATH = re.compile(
    r"(?<!\\)\$(?:(?:HOME|_hr|_home)\b|\{(?:HOME|_hr|_home)(?:[^\w{}][^{}]*)?\})\}*[\"']?/(" + PATH_CHARS + ")")
TILDE_PATH = re.compile(r"(?:^|(?<=[\s=(]))~/(\.?\w" + PATH_CHARS + ")")
# `$XDG_CONFIG_HOME/x`, `${XDG_CONFIG_HOME}/x`, `${XDG_CONFIG_HOME:-default}/x`.
XDG_PATH = re.compile(
    r"(?<!\\)\$(?:(XDG_\w+)|\{(XDG_\w+)(?::?[-=?+](?:[^{}]|\{[^{}]*\})*)?\})[\"']?/(" + PATH_CHARS + ")")
# An absolute literal in a file test: `[[ -e /etc/x`, `test -f "/etc/x`.
ABS_TEST = re.compile(r"(?:\[|\btest\b|&&|\|\|)[^\]]*?\s-[a-zA-Z]\s+[\"']?(/[A-Za-z]" + PATH_CHARS + ")")
# A command that reads a path under /etc, and what makes its line a guard.
ETC_READ = re.compile(r"\b(?:stat|cat|grep|readlink)\b[^;&|]*")
ETC_PATH = re.compile(r"(?<=[\s\"'])(/etc/" + PATH_CHARS + ")")
GUARD = re.compile(r"&&|\|\||\b(?:if|elif|while|until)\b")
# From here on a line reads files in the guest, or in an image, not on the host.
IN_GUEST = re.compile(r"_msb_exec")
IN_IMAGE = re.compile(r"_msb_exec|\b(?:docker|msb) run\b")
# What the fixture plants: "$h/x", "${TEST_HOME}/x", "$TEST_HOME/x".
PLANTED = re.compile(r"(?:\$h|\$\{?TEST_HOME\}?)/(" + PLAIN_CHARS + ")")
# The XDG roots as the fixture (or the XDG default) places them under HOME.
XDG_ROOTS = {
    "XDG_CONFIG_HOME": ".config",
    "XDG_STATE_HOME": ".local/state",
    "XDG_DATA_HOME": ".local/share",
    "XDG_CACHE_HOME": ".cache",
}
GIT_CONFIG = re.compile(
    r"\bgit(?:\s+(?:(?:-[cC]|--(?:git-dir|work-tree|namespace))\s+(?:\"[^\"]*\"|\S+)"
    r"|--?[\w-]+(?:=(?:\"[^\"]*\"|\S+))?))*\s+config\s+")
GIT_OPT_WITH_VALUE = {"-f", "--file", "--type", "--default", "--blob"}

# Paths cli/ names under HOME that need no fixture line, nearly always because
# they do NOT decide whether an argument reaches the argv. Each is a reviewed claim; adding one is the edit that says "this path
# cannot add a launch argument". Prefix match on whole path components.
EXEMPT = {
    ".local/state/rip-cage": "rc's own state dir, created by rc; the only argument it feeds (rc.state-dir) is gated on the host-tool declaration, not on this path",
    ".cache/rc": "rc's own scratch (gitfile copy, hidden-repo placeholder), created by rc, not a host condition",
    ".claude/projects": "the cage's own project key dir, created by rc itself (_up_precreate_state_sources, for a declared state dir); a config row's source, never an rc argument",
    ".claude/sessions": "the cage's own sessions dir, created by rc itself; a config row's source, never an rc argument",
    ".microsandbox": "msb's storage root: rc build reads its mode only to word a failed msb load's chmod hint (rip-cage-14j4); never an rc up argument",
}
# Exact match only, so another file beside or under one still needs a fixture
# line. A `*` here is an expansion in cli/'s text, not a glob.
EXEMPT_EXACT = {
    "*": "a config value's leading ~ spelled out; a path wholly in a variable is a limit named above",
    ".config/rip-cage/*": "the operator's copy of a shipped list (protected-paths, projection-rows); rc falls back to the shipped one, so its presence adds no argument",
    ".config/rip-cage/images": "named in a refusal's text",
    ".config/rip-cage/projects": "the directory the cage configs live in: searched for a config, and refused as a mount source",
    ".config/rip-cage/projects/*.yaml": "the cage config itself: rc refuses to launch without one, and always passes it as --conf",
    ".config/rip-cage/projects/*.tools.yaml": "IS a condition (--vsock, rc.host-tools, rc.state-dir). The full scenario meets it beside its RC_CAGE_CONF file, and A2c needs --vsock and rc.state-dir in that argv",
    ".config/rip-cage/secrets": "values for the config's own `secrets:` entries, exported for msb; never an rc argument",
    ".config": "the default half of an XDG_CONFIG_HOME expansion",
    ".local/state": "the default half of an XDG_STATE_HOME expansion",
}
EXEMPT_ABS = {
    "/proc": "reads a gatekeeper process's own command line, never a host condition on an argument",
}
EXEMPT_OTHER_XDG = {
    "XDG_RUNTIME_DIR/docker.sock": "recognises a local docker socket for rc build; never an rc up argument",
}
EXEMPT_GIT = {
    "--file extensions.worktreeConfig": "read from a mounted repo's own config: decides the config.worktree cover, which tests/test-argv-ratchet.sh A5 lights",
    r"--file ^submodule\..*\.path$": "read from a mounted repo's .gitmodules: finds submodule .git files to cover (floor row `-v [=/]*/.git:ro`)",
}

# The arrays whose content becomes the argv; an append SITE matches is a site.
ARGV_ARRAYS = ("_UP_CREATE_FLAGS", "_UP_MSB_ARGV", "_UP_PROTECTED_COVERS")
SITE = re.compile(
    r"(?P<arr>\b(?:" + "|".join(ARGV_ARRAYS) + r")(?:\[(?:[^][]|\[[^][]*\])*\])?\+?=)"
    r"|(?P<other>\b\w+\+?=)(?=\(\s*[\"']?-)"
    r"|(?P<out>\b(?:printf\s+(?:--\s+)?(?:'[^']*'|\"[^\"]*\")|echo)\s+)(?=[\"']?-)"
)
MSB_FLAGS = {
    "-v", "-e", "-p", "--volume", "--env", "--publish", "--port", "--label", "--workdir",
    "--mount", "--mount-file", "--mount-dir", "--tmpfs", "--vsock", "--secret",
    "--conf", "--name", "--log-level", "--replace", "--cpus", "--memory", "--user", "--network",
}
# Arrays that hold flags for something other than `msb create`.
OTHER_ARRAYS = {
    "_conv_args": "rc up's own flags, for the converge's re-entry into cmd_up",
    "_env": "`msb exec` flags for the in-guest test run",
}
# Sites whose text does not name the argument, so no row can be read off it:
# "<file>: <site>" -> (how many, what the argument is). An added or changed one is
# red until someone reviews it and says here where its value is named.
OPAQUE_SITES = {
    'lib/git_covers.sh: printf \'%s\\n\' -v "$(_protected_paths_hidden_repo_dir):${_pg}:ro"': (1, 'row `-v hidden:*:ro`; live in the full scenario'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "$1:$2"': (1, 'a gitdir pinned over itself: rows `-v [=/]*/.git` and `.git/modules/*`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_entry}:${_g}:ro"': (1, 'row `-v [=/]*/.git:ro`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_w}:${_n}:ro"': (2, 'the config.worktree rows (the --dry-run preview and the real launch); A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_h}/commondir:${_g}/commondir:ro"': (1, 'row `-v [=/]*/.git/commondir:ro`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_h}/config:${_g}/config:ro"': (1, 'row `-v [=/]*/.git/config:ro`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_h}/hooks:${_g}/hooks:ro"': (1, 'row `-v [=/]*/.git/hooks:ro`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_h}/info:${_g}/info:ro"': (1, 'row `-v [=/]*/.git/info:ro`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_w}/commondir:${_g}/worktrees/${_n}/commondir:ro"': (1, 'row `-v [=/]*/.git/worktrees/*/commondir:ro`; A5'),
    'lib/git_covers.sh: printf \'%s\\n\' -v "${_p}:${_g}/${_n}:ro"': (2, 'the five `-v /*/.beads/...:ro` rows (the --dry-run preview and the real launch)'),
    'up.sh: printf \'%s\\n\' -v "${_h}:${_g}" ;;': (1, 'a .beads pinned over itself: rows `-v /workspace/.beads` and `-v /*/*/.beads`'),
    'up.sh: printf \'%s\\n\' -v "${_h}:${_g}:ro" ;;': (1, 'row `-v /*/.beads:ro`'),
    'lib/protected_paths.sh: _covers+=(--mount-file "${_breadcrumb}:${_guest_target}:ro")': (1, 'row `--mount-file /*/{protected}:ro`; live in the full scenario'),
    'lib/protected_paths.sh: _covers+=(--tmpfs "${_guest_target}")': (1, 'row `--tmpfs /*/{protected}`; live in the full scenario'),
    'up.sh: _UP_MSB_ARGV+=("$_gm_spec")': (1, 'output of _protected_paths_enforce, whose sites are above'),
    'up.sh: _UP_MSB_ARGV+=("$_line")': (2, 'the two phases of _up_beads_argv; their sites are read here'),
    'up.sh: _UP_MSB_ARGV+=(${_UP_CREATE_FLAGS[@]+"${_UP_CREATE_FLAGS[@]}"})': (1, 'the producers\' array; its sites are read here'),
    'up.sh: _UP_MSB_ARGV+=(-v "$_a")': (1, 'output of _up_parent_pins: a folder above a mounted repo, a submodule or a .beads pinned over itself, any path, so rows `-v [=/]*/.git` and `-v /*/*/.beads` name it in words; test-git-parent-pins.sh'),
    'up.sh: _UP_MSB_ARGV[_i+1]="${_spec}:${_besto}"': (1, 'a mount already in the argv, given the quota=, nosuid, noexec and nodev of its config row; same guest path, test-mount-quota.sh'),
    'up.sh: _UP_MSB_ARGV[_i+1]="${_spec},${_besto}"': (1, 'the same for a read-only mount of rc, without the quota; test-config-locks.sh K13'),
    'up.sh: _UP_MSB_ARGV+=("${_UP_PROTECTED_COVERS[@]}")': (1, 'the covers array; its sites are read here'),
    'up.sh: _UP_PROTECTED_COVERS+=("$_cover_line")': (2, 'output of _protected_paths_enforce and _git_exec_covers, whose sites are above'),
    'up.sh: _UP_PROTECTED_COVERS+=(-v "$_val")': (1, 'output of _up_scan_config_locks: the config-lock rows; test-config-locks.sh'),
    'up.sh: _UP_PROTECTED_COVERS=("${_kept[@]+"${_kept[@]}"}")': (2, 'the same array with entries dropped'),
    'up.sh: _UP_CREATE_FLAGS+=("$(_up_resolve_mount_source_path "$_wt_line")")': (1, 'output of _git_exec_ro_covers: row `-v /workspace/.git-main/*:ro`; A5'),
    'up.sh: _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${wt_main_git}:/workspace/.git-main")")': (1, 'row `-v /workspace/.git-main`; test-up-create-flags.sh W1'),
    'up.sh: _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${gitfile}:/workspace/.git:ro")")': (1, 'row `-v [=/]*/.git:ro`; test-up-create-flags.sh W1'),
    'up.sh: _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${resolved_beads}:/workspace/.beads")")': (1, 'row `-v /workspace/.beads`; test-up-create-flags.sh P4'),
    'up.sh: _UP_CREATE_FLAGS+=(-v "$(_up_resolve_mount_source_path "${resolved_main_beads}:/workspace/.beads")")': (1, 'row `-v /workspace/.beads`, a worktree\'s main .beads'),
    'up.sh: _UP_CREATE_FLAGS+=(-e "$_env_line")': (1, "a line of the operator's own --env-file, which config.md puts out of scope"),
    'up.sh: _UP_CREATE_FLAGS+=(-e "$_dolt_port_env_arg")': (1, 'BEADS_DOLT_SERVER_PORT from _bd_dolt_port_inject_arg; live in the populated scenario'),
    'up.sh: _UP_CREATE_FLAGS=("${_kept[@]+"${_kept[@]}"}")': (1, 'the same array with entries dropped'),
    'up.sh: _UP_CREATE_FLAGS=(${_new[@]+"${_new[@]}"})': (1, 'the same array with entries dropped'),
}

# First path component of each shipped `lock` line (share/rip-cage/agent-config-paths).
LOCKED = {".claude", ".mcp.json", ".pi", ".vscode", ".envrc", ".mise.toml"}

DYN = "\0"  # stands for one shell expansion inside a word


def load_matcher():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "config-list-match.py")
    spec = importlib.util.spec_from_file_location("config_list_match", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.PROTECTED_NAMES[:] = mod.load_protected(
        os.path.join(os.path.dirname(path), "..", "..", "share", "rip-cage", "protected-paths"))
    return mod


def under(path, base):
    return path == base or path.startswith(base + "/")


def close_of(s, i):
    """Index just past the bracket that closes the one at s[i], quotes respected."""
    pairs = {"(": ")", "{": "}"}
    want, i = [pairs[s[i]]], i + 1
    while i < len(s) and want:
        c, top = s[i], want[-1]
        if c == "\\":
            i += 1
        elif c == '"':
            if top == '"':
                want.pop()
            else:
                want.append('"')
        elif c == "'" and top != '"':
            i = s.find("'", i + 1)
            if i < 0:
                return len(s)
        elif c == top:
            want.pop()
        elif c == "$" and s[i + 1:i + 2] in ("(", "{"):
            want.append(pairs[s[i + 1]])
            i += 1
        elif c == "(" and top == ")":
            want.append(")")
        i += 1
    return i


SIMPLE_VAR = re.compile(r"\$(?:\w+|[@*#?!-])")


def words(s):
    """Split shell text into words, quotes removed, each expansion as DYN; stops
    at the first unquoted operator."""
    out, cur, i, dq = [], None, 0, False
    while i < len(s):
        c = s[i]
        var = SIMPLE_VAR.match(s, i)
        if c == "\\" and i + 1 < len(s):
            if s[i + 1] != "\n":
                cur = (cur or "") + s[i + 1]
            i += 2
        elif c == '"':
            dq, cur, i = not dq, cur or "", i + 1
        elif c == "'" and not dq:
            j = s.find("'", i + 1)
            j = len(s) if j < 0 else j
            cur, i = (cur or "") + s[i + 1:j], j + 1
        elif c == "$" and s[i + 1:i + 2] in ("(", "{"):
            cur, i = (cur or "") + DYN, close_of(s, i + 1)
        elif var:
            cur, i = (cur or "") + DYN, var.end()
        elif not dq and c.isspace():
            if cur is not None:
                out.append(cur)
            cur, i = None, i + 1
        elif not dq and c in ";|&<>()":
            break
        else:
            cur, i = (cur or "") + c, i + 1
    if cur is not None:
        out.append(cur)
    return out


CONTINUED = re.compile(r"(?<!\\)((?:\\\\)*)\\\n")


class Code:
    """One cli/ file: comment lines blanked, backslash line continuations joined."""

    def __init__(self, name, lines):
        raw = "".join("\n" if ln.lstrip().startswith("#") else ln for ln in lines)
        self.name, self.text, self.joins, end = name, "", [], 0
        for m in CONTINUED.finditer(raw):
            self.text += raw[end:m.end(1)]
            self.joins.append(len(self.text))
            end = m.end()
        self.text += raw[end:]

    def at(self, pos):
        """file:line of an offset in the joined text, as the file on disk has it."""
        return f"{self.name}:{self.text.count(chr(10), 0, pos) + 1 + bisect.bisect_right(self.joins, pos)}"


def cli_code(cli_dir):
    files = []
    for f in sorted(glob.glob(os.path.join(cli_dir, "**", "*.sh"), recursive=True)):
        with open(f, encoding="utf-8") as fh:
            files.append(Code(f, fh))
    return files


# --- conditions -------------------------------------------------------------

def git_keys(line):
    """(offset, what) for each `git config` call on the line: `--file KEY` when it
    names its file, else `KEY` (DYN if computed), or `--list` for the whole config."""
    for m in GIT_CONFIG.finditer(line):
        ws, i, scope = words(line[m.end():]), 0, ""
        while i < len(ws) and (ws[i].startswith("-") or ws[i] in ("get", "list")):
            if ws[i] in ("-l", "--list", "list"):
                yield m.start(), "--list"
                break
            if ws[i] == "-f" or ws[i].startswith("--file"):
                scope = "--file "
            i += 2 if ws[i] in GIT_OPT_WITH_VALUE else 1
        else:
            if i < len(ws):
                yield m.start(), scope + ws[i]


def path_name(p):
    """A path as the tables spell it: each expansion, and a <name> in help text,
    is a `*`; a sentence's full stop is dropped."""
    return re.sub(EXPANSION + r"|<[\w-]+>", "*", p).rstrip("/.")


def conditions(files):
    """(home paths, other conditions): each a dict of name -> [file:line]."""
    home, other = {}, {}

    def scan(code, start, line):
        def add(table, name, pos):
            table.setdefault(name, []).append(code.at(start + pos))

        for rx in (HOME_PATH, TILDE_PATH):
            for m in rx.finditer(line):
                if path_name(m.group(1)):
                    add(home, path_name(m.group(1)), m.start())
        for m in XDG_PATH.finditer(line):
            var, p = m.group(1) or m.group(2), path_name(m.group(3))
            if var in XDG_ROOTS:
                add(home, f"{XDG_ROOTS[var]}/{p}".rstrip("/"), m.start())
            else:
                add(other, f"${var}/{p}", m.start())
        # The joined line up to a guest command, then each line of the file that
        # holds none: a host test may follow the guest command on a line of its own.
        cuts = [0, *(j - start for j in code.joins if start < j < start + len(line)), len(line)]
        parts = [(0, IN_GUEST.split(line, maxsplit=1)[0])]
        parts += [(a, line[a:b]) for a, b in zip(cuts, cuts[1:]) if len(cuts) > 2 and not IN_GUEST.search(line[a:b])]
        for pos, part in parts:
            for m in ABS_TEST.finditer(part):
                add(other, path_name(m.group(1)), pos + m.start(1))
        here = IN_IMAGE.split(line, maxsplit=1)[0]
        if GUARD.search(here):
            for r in ETC_READ.finditer(here):
                for m in ETC_PATH.finditer(r.group()):
                    add(other, path_name(m.group(1)), r.start() + m.start(1))
        for pos, k in git_keys(line):
            add(other, f"git config {k.replace(DYN, '<computed>')}", pos)

    for code in files:
        start = 0
        for line in code.text.split("\n"):
            scan(code, start, line)
            start += len(line) + 1
    return home, other


def planted_paths(text):
    return {m.group(1).rstrip("/") for m in PLANTED.finditer(text) if m.group(1).rstrip("/")}


def planted_git_keys(text):
    keys = set()
    for m in re.finditer(r"'\[(\w+)\]((?:\\n\\t\w+ = [^\\']*)+)", text):
        keys |= {f"{m.group(1)}.{k}" for k in re.findall(r"\\n\\t(\w+) = ", m.group(2))}
    return keys


def other_ok(name, git_planted):
    if name.startswith("git config "):
        key = name[len("git config "):]
        return key in git_planted or key in EXEMPT_GIT
    if name.startswith("$"):
        return name[1:] in EXEMPT_OTHER_XDG
    return any(under(name, e) for e in EXEMPT_ABS)


def check_conditions(files, fixture):
    with open(fixture, encoding="utf-8") as fh:
        text = fh.read()
    planted, git_planted = planted_paths(text), planted_git_keys(text)
    home, other = conditions(files)
    bad = 0
    for q in sorted(home):
        covers = re.compile("[^/]*".join(map(re.escape, q.split("*"))) + "(?:/|$)")
        if any(covers.match(p) for p in planted) or q in EXEMPT_EXACT or any(under(q, e) for e in EXEMPT):
            continue
        bad += 1
        print(f"NO-FIXTURE-LINE ${{HOME}}/{q}  ({', '.join(home[q][:3])}): cli/ names this host path but the populated-HOME fixture plants no source for it and it is not in EXEMPT")
    for q in sorted(other):
        if other_ok(q, git_planted):
            continue
        bad += 1
        print(f"NO-FIXTURE-LINE {q}  ({', '.join(other[q][:3])}): cli/ tests this host condition but the populated-HOME fixture does not meet it and no EXEMPT table names it")
    return bad, f"{len(home)} cli path(s), {len(other)} other condition(s), {len(planted)} planted, {bad} without a fixture line"


# --- arguments --------------------------------------------------------------

def glob_items(pat):
    """A glob as a list of items: '*', ('?',), ('[', class) or a literal."""
    items, i = [], 0
    while i < len(pat):
        j = pat.find("]", i + 2) if pat[i] == "[" else -1
        if j > 0:
            items.append(("[", pat[i:j + 1]))
            i = j + 1
        else:
            items.append("*" if pat[i] in "*" + DYN else ("?",) if pat[i] == "?" else pat[i])
            i += 1
    return items


def globs_meet(a, b):
    """True when some string matches both globs (DYN in either is a `*`)."""
    x, y = glob_items(a), glob_items(b)

    def one(p, q):
        if isinstance(p, str) and isinstance(q, str):
            return p == q
        if isinstance(p, str):
            p, q = q, p
        return p[0] == "?" or not isinstance(q, str) or fnmatch.fnmatchcase(q, p[1])

    @functools.lru_cache(maxsize=None)
    def go(i, j):
        if i == len(x) and j == len(y):
            return True
        if i < len(x) and x[i] == "*":
            return go(i + 1, j) or (j < len(y) and go(i, j + 1))
        if j < len(y) and y[j] == "*":
            return go(i, j + 1) or (i < len(x) and go(i + 1, j))
        return i < len(x) and j < len(y) and one(x[i], y[j]) and go(i + 1, j + 1)

    return go(0, 0)


def sites(files):
    """The places SITE finds where cli/ appends or prints a launch argument: (file, file:line, text, words)."""
    for code in files:
        text = code.text
        for m in SITE.finditer(text):
            if text[m.end():m.end() + 1] == "(":
                end = close_of(text, m.end())
                body = text[m.end() + 1:end - 1]
            else:
                end = text.find("\n", m.end())
                end = len(text) if end < 0 else end
                body = text[m.end():end]
            if (m.group("other") or "").rstrip("+=") in OTHER_ARRAYS:
                continue
            ws = words(body)
            if not m.group("arr") and (not ws or ws[0].split("=", 1)[0] not in MSB_FLAGS):
                continue
            yield code.name, code.at(m.start()), " ".join(text[m.start():end].split()), ws


def is_opaque(flag, key):
    """True when the text does not say which argument this is: nothing literal in
    it, or an expansion in what names it (a KEY=value's KEY, a mount's guest path).
    Such a key would meet a `*` row by overlap, so it needs a reviewed line."""
    if not any(c.isalnum() for c in re.sub(r":ro$", "", key)):
        return True
    if flag in ("-e", "--env", "--label"):
        return DYN in key.partition("=")[0]
    return flag in ("-v", "--volume", "--mount-file", "--tmpfs") and DYN in key


def site_tokens(ws):
    """[(flag, key glob)]; a key of None means the text names no argument."""
    i = 0
    while i < len(ws):
        w = ws[i]
        flag, eq, val = w.partition("=")
        if not w.startswith("-") or DYN in flag:
            if w not in ("msb", "create"):
                yield w, None
            i += 1
        elif flag in ("--replace", "--cpus", "--memory"):
            yield flag, ""
            i += 1
        elif eq:
            yield flag, None if is_opaque(flag, val) else val
            i += 1
        else:
            val = ws[i + 1] if i + 1 < len(ws) else ""
            i += 2
            if flag in ("--conf", "--name"):
                yield flag, ""
            elif flag in ("-v", "--volume", "--mount-file"):
                parts = val.split(":")
                key = (parts[1] if len(parts) > 1 else DYN) + (":ro" if "ro" in parts[2:] else "")
                yield flag, None if is_opaque(flag, key) else key
            else:
                yield flag, None if is_opaque(flag, val) else val


def row_names(rows, flag, key):
    """True when some config.md row can name `flag key`."""
    for r in rows:
        rflag, _, rkey = r["token"].partition(" ")
        if rflag != flag:
            continue
        rkey = rkey.replace("{protected}", "*")
        # No `hidden:` form: that row would name any `:ro` mount, and its one site
        # is in OPAQUE_SITES.
        if not key or not rkey or globs_meet(rkey, key):
            return True
    return False


def check_arguments(files, cli_dir, rows):
    bad, n, opaque = 0, 0, {}
    for f, at, shown, ws in sites(files):
        n += 1
        for flag, key in site_tokens(ws):
            if key is None:
                opaque.setdefault(f"{os.path.relpath(f, cli_dir)}: {shown}", set()).add(at)
            elif not row_names(rows, flag, key):
                bad += 1
                print(f"UNNAMED-ARG {flag} {key.replace(DYN, '<computed>')}  ({at}): cli/ adds this launch argument but no row of the config.md list names it")
    for site, found in sorted(opaque.items()):
        want = OPAQUE_SITES.get(site, (0, ""))[0]
        if len(found) != want:
            bad += 1
            print(f"OPAQUE-SITE {site}  ({', '.join(sorted(found))}): cli/ adds a launch argument whose text does not name it, {len(found)} time(s) where OPAQUE_SITES reviews {want}")
    return bad, f"{n} argument site(s), {bad} not named"


# --- sources ----------------------------------------------------------------

def check_sources(matcher, rows, args):
    roots = [r.rsplit("=", 1) for r in args.root]
    with open(args.sources, encoding="utf-8") as fh:
        argv = fh.read().splitlines()
    bad, seen = 0, set()
    for flag, spec in zip(argv, argv[1:]):
        if flag not in ("-v", "--mount-file"):
            continue
        token = f"{flag} {matcher.mount_key(spec)}"
        hits = [r["token"] for r in rows if r["kind"] == "floor" and matcher.row_matches(r["token"], token)]
        if not hits:
            continue
        seen.update(hits)
        src, guest = spec.split(":")[:2]
        # A git cover pins the host path over itself; an empty placeholder is
        # right only for a hidden repo or a protected file, never a .git or .beads piece.
        parts = guest.split("/")
        # The same holds for a config lock (LOCKED): the project's own file, read-only.
        if ".git" in parts or ".git-main" in parts or (flag == "-v" and (".beads" in parts or LOCKED & set(parts))):
            near = max((r for r in roots if under(guest, r[1])), key=lambda r: len(r[1]), default=None)
            want = [near[0] + guest[len(near[1]):]] if near else []
        else:
            want = [args.cover_src if flag == "--mount-file" else args.hidden_src]
        # One cover file per cage (rip-cage-rsh9.13): --cover-src may hold a `*`.
        if not any(src == w or (w == args.cover_src and w and fnmatch.fnmatchcase(src, w)) for w in want):
            bad += 1
            print(f"FLOOR-SOURCE {token}: a floor row's mount comes from {src}, want {' or '.join(map(str, want)) or 'a path under a known root'}")
    need = args.need_row + [r["token"] for r in rows if args.need_git_rows and r["kind"] == "floor"
                            and r["token"].startswith("-v ") and ".git" in r["token"]]
    for t in need:
        if t not in seen:
            bad += 1
            print(f"FLOOR-SOURCE {t}: no mount in {args.sources} matches this floor row, so its source is unchecked")
    print(f"home-fixture-check: {len(seen)} floor mount row(s) checked, {bad} wrong source(s)")
    return 1 if bad else 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--cli")
    ap.add_argument("--fixture")
    ap.add_argument("--list", help="docs/reference/config.md")
    ap.add_argument("--sources", help="an argv, one argument per line")
    ap.add_argument("--root", action="append", default=[], help="HOST=GUEST; repeatable")
    ap.add_argument("--hidden-src")
    ap.add_argument("--cover-src")
    ap.add_argument("--need-row", action="append", default=[], help="a floor row the argv must exercise; repeatable")
    ap.add_argument("--need-git-rows", action="store_true", help="need every floor -v row naming a .git path")
    args = ap.parse_args(argv)
    rows = []
    if args.list:
        matcher = load_matcher()
        with open(args.list, encoding="utf-8") as fh:
            rows, errors = matcher.parse_list(fh.read())
        if errors:
            print("\n".join(errors))
            return 1
    if args.sources:
        if not rows:
            ap.error("--sources needs --list")
        return check_sources(matcher, rows, args)
    if not args.cli or not args.fixture:
        ap.error("--cli and --fixture are required without --sources")
    files = cli_code(args.cli)
    bad, summary = check_conditions(files, args.fixture)
    if rows:
        bad_args, s = check_arguments(files, args.cli, rows)
        bad, summary = bad + bad_args, f"{summary}; {s}"
    print(f"home-fixture-check: {summary}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""List the tools the base image installs and the floor's scripts run.

Used by tests/test-base-image-tool-allowlist.sh (rip-cage-0xm8.3). Prints one
"<kind><TAB><name><TAB><file>:<line>" row per mention; judges nothing.

  floor    a package, a downloaded release or an outside image, in any
           cage/Dockerfile stage but the default one
  default  the same, in the default stage (the pasted recipe blocks)
  hook     a command name or /bin path in a boot hook the default stage copies in
  run      a command name or /bin path in the floor's shell scripts, or the
           command an MCP server or hook in cage/agent/settings.json starts

The floor's scripts are those in SCRIPT_DIRS. Any other file a COPY or ADD
brings in from this repo is read too: the packages and downloads it names, and
for a boot hook (from or into an init.d folder) or a file from cage/guards also
the commands it runs (as "run" when a floor stage copies it).

What it cannot read is an error (exit 1), never a short list: a script it
cannot parse, a heredoc in the Dockerfile, a package named by a variable or a
$(...), an installer or runner fed by xargs, given no package or with a ; & or |
in a quoted word, a runner option it does not know (its value could pass for the
package), a COPY source it cannot find.

Not seen:
  - a binary, an archive or a .md file committed here and copied in;
  - what a Python or C file runs, unless it spells out an install command;
  - the plain commands of a RUN line, and of a copied script that is no hook;
  - CMD, ENTRYPOINT and HEALTHCHECK lines;
  - a script reached another way: RUN --mount=type=bind, ONBUILD, a git clone;
  - an installer, runner or install verb that INSTALLERS and RUNNERS do not name
    (`uv sync`, `make install`), or one whose own name is in a variable
    or has a backslash in it (`n\\px`);
  - a runner with an option before its verb (`npm -s exec`, `uv -q tool run`);
  - the text of an echo "..." that runs later, unless a | follows it before the
    next ; or & (`echo "npx x" > run.sh`);
  - the text of an echo "..." run by substitution (`$(echo ...)` or backticks in
    command position, eval), or piped from outside the group or quote that holds
    it (`{ echo "npx x"; } | sh`, `sh -c 'echo "npx x"' | sh`);
  - the package behind an npm alias (`git@npm:cowsay` is named git);
  - which registry a name comes from: apt, npm and PyPI names share one list, so
    `npx -y curl` passes because apt's curl is on it;
  - a download whose whole address is in a variable, or has no http:// or https://
    in front (`curl evil.dev/x | sh`).

Usage: base-image-tool-names.py ROOT
"""
import glob
import json
import os
import re
import sys

SCRIPT_DIRS = ["cage/boot", "cage/floor", "cage/init"]
# Shell syntax and builtins (bash and POSIX sh): not tools.
KEYWORDS = {"if", "then", "elif", "else", "while", "until", "do", "!", "{", "time"}
CLOSERS = {"fi", "done", "esac", "}"}
BUILTINS = set("""
. : [ [[ alias bg break builtin cd command compgen complete continue declare
dirs disown echo enable eval exec exit export false fg getopts hash help
history jobs kill let local logout mapfile popd printf pushd pwd read readarray
readonly return set shift shopt source suspend test times trap true type
typeset ulimit umask unalias unset wait
""".split())
# Commands whose first operand is itself a command.
PREFIXES = {"sudo", "exec", "command", "env", "nohup", "setsid", "timeout",
            "nice", "xargs", "builtin", "stdbuf"}
NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.+-]*$")
BINPATH = re.compile(r"(?<![\w}./-])/(?:usr/)?(?:local/)?s?bin/([A-Za-z0-9_][\w.+-]*)")
ASSIGN = re.compile(r"^[A-Za-z_]\w*(\[[^\]]*\])?\+?=")
CASE = re.compile(r"(case|esac)\b")
HEREDOC = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_]\w*)\2")


class Shell:
    """A small shell reader: finds the words in command position, at any nesting."""

    def __init__(self, text, line=1):
        self.s, self.i, self.base = text, 0, line
        self.found, self.funcs, self.heredocs = [], set(), []

    def line(self, pos):
        return self.base + self.s.count("\n", 0, pos)

    def nested(self, text, pos):
        sub = Shell(text, self.line(pos))
        sub.run()
        self.found += sub.found
        self.funcs |= sub.funcs

    def paren_end(self, i):
        """Index just past the ')' closing the '(' before i."""
        s, depth, cases = self.s, 1, 0
        while i < len(s):
            c = s[i]
            word = CASE.match(s, i)
            if c == "\\":
                i += 2
            elif c == "'":
                i = s.index("'", i + 1) + 1
            elif c == '"':
                i = self.dquote_end(i + 1, False)
            elif c == "#" and s[i - 1] in " \t\n;(":
                i = s.index("\n", i)
            elif word and not (s[i - 1].isalnum() or s[i - 1] in "_-$/."):
                cases += 1 if word[1] == "case" else -1
                i = word.end()
            elif c == "(":
                depth += 1
                i += 1
            elif c == ")" and not (cases and depth == 1):  # else a case pattern's
                depth -= 1
                i += 1
                if not depth:
                    return i
            else:
                i += 1
        raise ValueError("unclosed ( near line %d" % self.line(i))

    def dquote_end(self, i, read):
        """Index just past the closing '"'; reads the $(...) inside when asked."""
        s = self.s
        while s[i] != '"':
            if s[i] == "\\":
                i += 2
            elif s.startswith("$(", i):
                end = self.paren_end(i + 2)
                if read and not s.startswith("$((", i):
                    self.nested(s[i + 2:end - 1], i + 2)
                i = end
            else:
                i += 1
        return i + 1

    def word(self):
        """Read the word at self.i and return its text."""
        s, start = self.s, self.i
        while self.i < len(s):
            c = s[self.i]
            if c == "(" and self.i > start and s[self.i - 1] == "=":  # array value
                self.i = self.paren_end(self.i + 1)
            elif c in " \t\n;&|<>()":
                break
            elif c == "\\":
                self.i += 2
            elif c == "'":
                self.i = s.index("'", self.i + 1) + 1
            elif c == '"':
                self.i = self.dquote_end(self.i + 1, True)
            elif s.startswith("$(", self.i):
                pos = self.i
                self.i = self.paren_end(pos + 2)
                if not s.startswith("$((", pos):
                    self.nested(s[pos + 2:self.i - 1], pos + 2)
            elif s.startswith("${", self.i):
                self.i = self.brace_end(self.i + 2)
            elif c == "`":
                end = s.index("`", self.i + 1)
                self.nested(s[self.i + 1:end], self.i + 1)
                self.i = end + 1
            else:
                self.i += 1
        return s[start:self.i]

    def brace_end(self, i):
        depth = 1
        while depth:
            c = self.s[i]
            if c == "\\":
                i += 1
            elif c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
            i += 1
        return i

    def blanks(self):
        while self.s[self.i] in " \t":
            self.i += 1

    def skip_heredocs(self):
        """Just past a newline: step over the bodies of pending heredocs."""
        for tag, dash in self.heredocs:
            while self.i < len(self.s):
                end = self.s.find("\n", self.i)
                end = len(self.s) if end < 0 else end
                row = self.s[self.i:end]
                self.i = end + 1
                if (row.lstrip("\t") if dash else row) == tag:
                    break
        self.heredocs = []

    def redirect(self):
        s = self.s
        m = HEREDOC.match(s, self.i)
        if m and not s.startswith("<<<", self.i):
            self.heredocs.append((m[3], bool(m[1])))
            self.i = m.end()
            return
        while s[self.i] in "<>&|" and not s.startswith(("<(", ">("), self.i):
            self.i += 1
        self.blanks()
        if s.startswith(("<(", ">("), self.i):
            pos = self.i
            self.i = self.paren_end(pos + 2)
            self.nested(s[pos + 2:self.i - 1], pos + 2)
        else:
            self.word()

    def run(self):
        s = self.s
        command, prefix = True, False  # next word is a command / a prefix's operand
        cases = []                     # per open case: True while reading patterns
        while self.i < len(s):
            c = s[self.i]
            if c in " \t":
                self.i += 1
            elif s.startswith("\\\n", self.i):
                self.i += 2
            elif c == "#":             # word() eats any '#' inside a word
                end = s.find("\n", self.i)
                self.i = len(s) if end < 0 else end
            elif s.startswith("((", self.i):
                self.i = self.paren_end(self.i + 1)
                command = False
            elif c in "\n;&|()":
                if s.startswith("&>", self.i):
                    self.redirect()
                    continue
                if s.startswith(";;", self.i) and cases:
                    cases[-1] = True
                    self.i += 1
                elif c == ")" and cases:
                    cases[-1] = False
                self.i += 1
                if c == "\n":
                    self.skip_heredocs()
                command, prefix = True, False
            elif c in "<>":
                self.redirect()
            else:
                pos, w = self.i, self.word()
                if w.isdigit() and s[self.i:self.i + 1] in ("<", ">"):
                    continue           # the 2 of 2>file
                if not command or (cases and cases[-1] and w != "esac"):
                    continue
                if prefix and (w[0] == "-" or ASSIGN.match(w) or re.match(r"\d+[smh]?$", w)):
                    continue           # sudo -n, timeout 5, env A=b
                if not prefix:
                    if w in KEYWORDS or ASSIGN.match(w):
                        continue
                    if s.startswith("()", self.i):
                        self.funcs.add(w)
                        self.i += 2
                        continue
                    if w == "function":
                        self.blanks()
                        self.funcs.add(self.word())
                        continue
                    if w == "case":
                        self.blanks()
                        self.word()
                        self.i = re.compile(r"\s+in\b").match(s, self.i).end()
                        cases.append(True)
                        continue
                    if w == "[[":
                        self.i = re.compile(r"\s\]\](?=[\s;)&|]|$)").search(s, self.i).end()
                    if w == "esac":
                        cases.pop()
                    if w in CLOSERS or w in ("[[", "for", "select"):
                        command = False
                        continue
                w = w.strip("'\"")
                if NAME.match(w):
                    self.found.append((w, self.line(pos)))
                command = prefix = w in PREFIXES


def scripts(root, files):
    """The commands run by the shell scripts among FILES, {path: kind}."""
    parsed = []
    for rel in sorted(files):
        with open(os.path.join(root, rel), encoding="utf-8") as f:
            text = f.read()
        if not (rel.endswith(".sh") or re.match(r"#!.*\b(ba|da|z)?sh\b", text)):
            continue
        sh = Shell(text)
        try:
            sh.run()
        except (ValueError, IndexError, AttributeError) as err:
            sys.exit("%s: cannot read this script near line %d (%s)" % (rel, sh.line(sh.i), err))
        for n, row in enumerate(text.split("\n"), 1):
            if not row.lstrip().startswith("#"):
                sh.found += [(m, n) for m in BINPATH.findall(row)]
        parsed.append((rel, sh))
    funcs = set().union(*(sh.funcs for _, sh in parsed))
    for rel, sh in parsed:
        for name, n in sh.found:
            if name not in BUILTINS and name not in funcs:
                yield files[rel], name, "%s:%d" % (rel, n)


def settings(root):
    rel = "cage/agent/settings.json"
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        text = f.read()

    def commands(node):
        if isinstance(node, dict):
            for key, val in node.items():
                if key == "command" and isinstance(val, str):
                    yield val
                else:
                    yield from commands(val)
        elif isinstance(node, list):
            for val in node:
                yield from commands(val)

    for cmd in commands(json.loads(text)):
        n = text.count("\n", 0, text.index(json.dumps(cmd))) + 1
        yield "run", os.path.basename(cmd.split()[0]), "%s:%d" % (rel, n)


# One group per package manager: the operands of its install verb.
INSTALLERS = re.compile(
    r"\b(?:apt-get|apt|aptitude)\b[^;&|]*?\binstall\b([^;&|]*)"
    r"|\bapk\b[^;&|]*?\badd\b([^;&|]*)"
    r"|\b(?:npm|pnpm|yarn|bun)\s[^;&|]*?\b(?:install|i|add|ci)(?=[\s;&|)\"']|$)([^;&|]*)"
    r"|\b(?:pip3?|pipx)\b[^;&|]*?\binstall\b([^;&|]*)"
    r"|\buv\s+(?:(?:tool|pip|python)\s+install|add)\b([^;&|]*)"
    r"|\b(?:cargo|go|gem|brew|dpkg)\s+(?:install|binstall|-i|--install)\b([^;&|]*)")
# One group per command that downloads a package and runs it at once.
RUNNERS = re.compile(
    r"\b(?:npx|pnpx|bunx|uvx)\s([^;&|]*)"
    r"|\b(?:npm\s+(?:exec|x)|(?:pnpm|yarn)\s+dlx|bun\s+x|uv\s+tool\s+run|(?:pipx|go)\s+run)\b([^;&|]*)")
PACKAGE_FLAG = re.compile(r"(?:-p|--package|--from|--with)(?:=(.*))?$")
# Runner options that take no value, in every runner that has them.
BARE_FLAGS = {"-y", "--yes", "-q", "--quiet", "--"}
# A quote that opens a word and never closes: a ; & or | inside it cut the line short.
CUT = re.compile(r"""(?:^|[\s=])(["'])(?!.*\1)""")
QUOTED = re.compile(r"""\\.|'[^']*'|"(?:\\.|[^"\\])*\"""")
# Quotes around plain characters change nothing: "npx" and n"p"x are npx. An escaped quote is none.
NEEDLESS = re.compile(r"""\\.|(["'])([\w./@+-]*)\1""")
VERSIONED = re.compile(r"(?<![\w/@.-])(npx|pnpx|bunx|uvx|npm|pnpm|yarn|bun|uv|pipx)@[^\s;&|\"')]+")
# An echo of a plain message, unless its output is piped on, maybe into a shell: any | before the next ; or &. The & of a
# redirect (2>&1, &>log) and a ; or & in quotes end nothing. Loud on a harmless `echo "npx x" | tee log`. SPANS also steps
# over other quoted text, so that an echo cannot start inside one and end outside it.
MESSAGE = r'"(?:\\.|[^"\\`$]|\$(?!\())*"'
PIPED = r"""(?:\\.|'[^']*'|"(?:\\.|[^"\\])*"|[<>]&|&>|[^;&|"'\\])*\|"""
ECHO = re.compile(r"\becho\s+" + MESSAGE + "(?!" + PIPED + ")")
SPANS = re.compile(ECHO.pattern + r"""|\\.|'[^']*'|"(?:\\.|[^"\\`$]|\$(?!\()|\$\([^()]*\))*\"""")
# A for list, where a command can start.
FOR = re.compile(r"""((?:^|[;&|(){`]|["'](?=for))\s*(?:(?:do|then|else)\s+)?)for\s+\w+\s+in\b(?:[^;&|`$]|\$(?!\())*""")
NOT_NAME = re.compile(r"-|\d*[<>]")  # an option or a redirect
# example.com is reserved: a script can only probe it.
URL = re.compile(r"https?://(?!example\.com\b)[^\s\"'|;)]+")


def package(word, at):
    name = re.sub(r"(?<=.)[@=].*$", "", word.strip("'\")"))
    if "$" in name or "`" in name:
        sys.exit("%s: cannot read which package %s names; write the name out" % (at, word))
    return name


def cut(text, m):
    """Whether match M of TEXT ends, at a ; & or |, inside a quote that opened within it."""
    if CUT.search(m[0]):
        return True
    around, rest = re.search("[\"']", QUOTED.sub("", text[:m.start()])), m[0]
    if around and around[0] in rest:  # the quote around the whole command closes
        rest = rest.split(around[0], 1)[1]
    # Where the quotes of the whole line do not pair up, this one closes a string from a line above.
    return bool(re.search("[\"']", QUOTED.sub("", rest))) and not re.search("[\"']", QUOTED.sub("", text))


def installs(text, at):
    """The packages and downloads one shell command line names."""
    # A message or a for list runs nothing, short of a $(...) in it; see package() for the loop's $x.
    text = VERSIONED.sub(r"\1", NEEDLESS.sub(lambda m: m[2] if m[1] else m[0], text))
    text = SPANS.sub(lambda m: ECHO.sub("echo", m[0]), text)
    text = FOR.sub(r"\1for ", text)
    for m in INSTALLERS.finditer(text):
        words = next(g for g in m.groups() if g is not None).split()
        names = [package(w, at) for w in words if not NOT_NAME.match(w)]
        if not any(names) or cut(text, m) or re.search(r"\bxargs\b[^;&|]*$", text[:m.start()]):
            sys.exit("%s: cannot read which packages this installs: %s" % (at, m[0].strip()))
        yield from names
    for m in RUNNERS.finditer(text):
        words = next(g for g in m.groups() if g is not None).split()
        if words == ["--version"]:  # prints its own version, runs no package
            continue
        # Name the package flags' values and the first operand: after --with that is a package too.
        names, operand, value = [], None, False
        for w, after in zip(words, words[1:] + [""]):
            flag = PACKAGE_FLAG.match(w)
            if value:
                value = False
            elif flag:
                names.append(flag[1] or after)
                value = flag[1] is None
            elif operand is None and w not in BARE_FLAGS:
                if NOT_NAME.match(w):
                    sys.exit("%s: cannot read which package this runs, %s may take a value: %s\n"
                             "Drop it, or add it to BARE_FLAGS in %s if it takes none."
                             % (at, w, m[0].strip(), os.path.basename(__file__)))
                operand = w
        names += [operand] if operand else []
        if not any(names) or cut(text, m) or re.search(r"\bxargs\b[^;&|]*$", text[:m.start()]):
            sys.exit("%s: cannot read which packages this runs: %s" % (at, m[0].strip()))
        yield from (package(w, at) for w in names)
    for url in URL.findall(text):
        # A download is named by its host and first two path parts, up to a version.
        fixed = url.split("//", 1)[1].split("$")[0]
        yield "/".join(re.sub(r"/v?$", "", fixed).split("/")[:3])


def json_run(rest):
    """RUN ["npx", "x"] as the shell line npx x; any other RUN as it is."""
    m = re.match(r"(?:--\S+\s+)*(\[.*\])\s*$", rest)
    try:
        words = json.loads(m[1]) if m else [rest]
    except ValueError:  # the shell's own [ ... ]
        words = [rest]
    if m:  # a newline ends a command; a word with a separator keeps its quotes, see CUT
        words = [str(w).replace("\n", ";") for w in words]
        words = ['"%s"' % w if re.search("[;&|]", w) else w for w in words] + [""]
    return " ".join(words)


def copied(root, rest, at):
    """The repo files a COPY or ADD without --from brings in."""
    words = [w for w in rest.split() if not w.startswith("--")]
    if words[0].startswith("["):
        words = json.loads(" ".join(words))
    for src in words[:-1]:
        if URL.match(src):
            continue
        found = [] if "$" in src else glob.glob(os.path.join(root, src.lstrip("/")))
        if not found:
            sys.exit("%s: cannot find the COPY source %s in this repo" % (at, src))
        for path in found:
            tree = [os.path.join(d, n) for d, _, names in os.walk(path) for n in names]
            for name in [path] if os.path.isfile(path) else tree:
                yield os.path.relpath(name, root)


def file_installs(root, rel):
    """(name, line) for each package and download a copied file names."""
    with open(os.path.join(root, rel), "rb") as f:
        raw = f.read()
    if b"\0" in raw or rel.endswith(".md"):  # a binary, or prose
        return
    text, start = "", 0
    for n, row in enumerate(raw.decode("utf-8", "replace").split("\n"), 1):
        if row.lstrip().startswith("#"):
            continue
        start = start if text else n
        text += row[:-1] if row.endswith("\\") else row + " "  # sh and Docker join with no space
        if not row.endswith("\\"):
            for name in installs(text, "%s:%d" % (rel, start)):
                yield name, start
            text = ""


def dockerfile(root, files, hooks):
    """The names in the Dockerfile. Adds each file it copies in to FILES, {path: kind},
    and each it copies into an init.d folder to HOOKS."""
    rel = "cage/Dockerfile"
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        rows = [(n, row.rstrip()) for n, row in enumerate(f.read().split("\n"), 1)
                if row.strip() and not row.lstrip().startswith("#")]
    stages, args, kind = set(), {}, "floor"
    text, start = "", 0
    for n, row in rows:
        start = start if text else n
        text += row[:-1] if row.endswith("\\") else row + " "  # sh and Docker join with no space
        if row.endswith("\\"):
            continue
        op, rest = (text.split(None, 1) + [""])[:2]
        text, op, at = "", op.upper(), "%s:%d" % (rel, start)
        if re.search(r"(?<!<)<<-?\s*[^\s<]", rest):
            sys.exit("%s: cannot read a heredoc; write the commands on the RUN line" % at)
        if op == "ARG":
            rest = rest.strip()
            args[rest.partition("=")[0]] = rest.partition("=")[2].strip("\"'")
        elif op == "FROM":
            words = [w for w in rest.split() if not w.startswith("--")]
            image = re.sub(r"\$\{?(\w+)\}?", lambda m: args.get(m[1]) or m[0], words[0])
            kind = "default" if words[2:] == ["default"] else "floor"
            if image not in stages:
                yield kind, re.sub(r"(:[^/@]*)?(@.*)?$", "", image, count=1), at
            stages.update(words[2:])
        elif op in ("COPY", "ADD"):
            m = re.search(r"--from=(\S+)", rest)
            if m and m[1] not in stages:
                yield kind, m[1], at
            for path in [] if m else copied(root, rest, at):
                files[path] = "floor" if files.get(path) == "floor" else kind
                if "/init.d" in rest:
                    hooks.add(path)
        if op == "RUN":
            rest = json_run(rest)
        if op in ("RUN", "ADD"):
            for name in installs(rest, at):
                yield kind, name, at


def main():
    root = sys.argv[1]
    own = {d + "/" + n: "run" for d in SCRIPT_DIRS for n in os.listdir(os.path.join(root, d))}
    files, into_hooks = {}, set()
    rows = list(dockerfile(root, files, into_hooks))
    for rel, kind in {**files, **dict.fromkeys(own, "floor")}.items():
        rows += [(kind, name, "%s:%d" % (rel, n)) for name, n in file_installs(root, rel)]
    hooks = {rel: "run" if kind == "floor" else "hook" for rel, kind in files.items()
             if rel in into_hooks or "/init.d/" in rel or rel.startswith("cage/guards/")}
    rows += scripts(root, {**hooks, **own})
    rows += settings(root)
    for row in rows:
        print("%s\t%s\t%s" % row)


main()

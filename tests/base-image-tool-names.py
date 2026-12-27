#!/usr/bin/env python3
"""List the tools the base image installs and the floor's scripts run.

Used by tests/test-base-image-tool-allowlist.sh (rip-cage-0xm8.3). Prints one
"<kind><TAB><name><TAB><file>:<line>" row per mention; judges nothing.

  floor    a package, a downloaded release or an outside image, in any
           cage/Dockerfile stage but the default one
  default  the same, in the default stage (the pasted recipe blocks)
  run      a command name or /bin path in the floor's shell scripts, or the
           command an MCP server or hook in cage/agent/settings.json starts

A script it cannot read is an error (exit 1), never a short list. Not seen: a
binary committed here and copied in, and what a Python or C file runs.

Usage: base-image-tool-names.py ROOT
"""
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


def scripts(root):
    parsed = []
    for rel in sorted(d + "/" + n for d in SCRIPT_DIRS for n in os.listdir(os.path.join(root, d))):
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
                yield "run", name, "%s:%d" % (rel, n)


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
    r"|\b(?:npm|pnpm|yarn|bun)\s[^;&|]*?\b(?:install|i|add)\s([^;&|]*)"
    r"|\b(?:pip3?|pipx)\b[^;&|]*?\binstall\b([^;&|]*)"
    r"|\buv\s+(?:tool|pip|python)\s+install\b([^;&|]*)"
    r"|\b(?:cargo|go|gem|brew|dpkg)\s+(?:install|-i)\b([^;&|]*)")
URL = re.compile(r"https?://[^\s\"'|;)]+")


def dockerfile(root):
    rel = "cage/Dockerfile"
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        rows = [(n, row.rstrip()) for n, row in enumerate(f.read().split("\n"), 1)
                if row.strip() and not row.lstrip().startswith("#")]
    stages, args, kind = set(), {}, "floor"
    text, start = "", 0
    for n, row in rows:
        start = start if text else n
        text += row.rstrip("\\") + " "
        if row.endswith("\\"):
            continue
        op, _, rest = text.strip().partition(" ")
        text, op, at = "", op.upper(), "%s:%d" % (rel, start)
        if op == "ARG":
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
        if op in ("RUN", "ADD"):
            rest = re.sub(r'\becho\s+"[^"]*"', "echo", rest)  # a message installs nothing
            for m in INSTALLERS.finditer(rest):
                for w in next(g for g in m.groups() if g is not None).split():
                    if not re.match(r"[-$]|\d*[<>]", w):
                        yield kind, re.sub(r"(?<=.)[@=].*$", "", w.strip("'\"")), at
            for url in URL.findall(rest):
                # A download is named by its host and first two path parts, up to a version.
                fixed = url.split("//", 1)[1].split("$")[0]
                yield kind, "/".join(re.sub(r"/v?$", "", fixed).split("/")[:3]), at


def main():
    root = sys.argv[1]
    for found in (dockerfile(root), scripts(root), settings(root)):
        for kind, name, at in found:
            print("%s\t%s\t%s" % (kind, name, at))


main()

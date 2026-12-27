#!/usr/bin/env bash
# tests/test-image-fetch-pins.sh -- every download in the image build is pinned by digest,
# checksum or commit, or is an exception ADR-005 D3 names (rip-cage-p4ss.5). Host-only, static.
#
# Subjects: cage/Dockerfile, examples/*/Dockerfile.snippet, and the build script a snippet runs.
#   P1  no curl or wget output is piped into another program
#   P2  every curl or wget writes to a file with -o, and that file goes through a
#       `sha256sum -c -` that can fail, in the same instruction
#   P3  every external image (FROM, --from=, the `# syntax=` line) carries a sha256 digest
#       (rip-cage's own image: ADR-024 D6)
#   P4  nothing else fetches: no ADD from a URL, git clone or fetch, added apt source, or
#       pip, pipx, uv tool, go, gem or cargo install; except `cargo install --git` of a full commit
#   P5  every global npm package has an exact version, from its ARG; no npx
#   P6  the exceptions apt, npm and the rip-cage image are named in ADR-005 D3
#   R   each rule goes red on a planted line
# It reads these shapes and no others: a download inside a python or node one-liner, or in a
# script a recipe newly COPYs and runs, is for the reviewer of that change.
# shellcheck disable=SC2015,SC2016  # `A && pass || fail`: pass never fails; literal Dockerfile text
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAILURES=0
pass() { echo "PASS  $1"; }
fail() { FAILURES=$((FAILURES + 1)); echo "FAIL  $1 -- $2"; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rc-fetch-pins-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "${WORK}/scan.py" <<'PY'
"""Print "<rule> <file>: <instruction>" for each unpinned fetch in the files given."""
import re
import sys

# In command position, so that `apt-get install -y curl git` is not a download.
START = r"(?:^RUN\s+(?:--\S+\s+)*|^\s*|[;&|({]\s*|\b(?:then|do|else)\s+)"
FETCH = re.compile(START + r"((?:curl|wget)\s[^;&|]*)")
OTHER = re.compile(r"\bgit (?:clone|fetch|pull)\b|sources\.list|add-apt-repository|apt-key"
                   r"|\b(?:pip3?|pipx|uv tool|uv pip|go|gem|cargo) install\b|\buvx\s+[a-z]")
CARGO = re.compile(r"\bcargo install\s[^;&|]*--git\s[^;&|]*--rev \"?(?:\$\{\w+\}|[0-9a-f]{40})")
DIGEST = re.compile(r"@sha256:[0-9a-f]{64}$")
OWN = re.compile(r"ghcr\.io/jsnyde0/rip-cage:")

for path in sys.argv[1:]:
    text = open(path).read()
    # As docker reads it: comment lines out, then continued lines joined.
    code = re.sub(r"^[ \t]*#.*\n", "", text, flags=re.M).replace("\\\n", " ")
    args = dict(re.findall(r"^ARG (\w+)=(\S+)", code, re.M))
    stages = set(re.findall(r"^FROM .*\bAS (\S+)", code, re.M | re.I))

    def bad(rule, line):
        print(rule, f"{path}: {' '.join(line.split())[:140]}")

    for line in code.splitlines():
        for match in FETCH.finditer(line):
            if re.match(r"\|(?!\|)", line[match.end():]):
                bad("P1", line)
            out = re.search(r"\s-(?:[a-zA-Z]*o|O)\s+(\S+)", match[1])
            check = out and re.search(r"\s" + re.escape(out[1]) + r"\"\s*\|\s*sha256sum -c -\s*(\|\|)?",
                                      line[match.end():])
            if not check or check[1]:
                bad("P2", line)
        images = re.findall(r"^FROM\s+(?:--\S+\s+)*(\S+)", line, re.I)
        images += re.findall(r"(?:--|,)from=([^\s,]+)", line)
        for image in images:
            name = re.sub(r"\$\{(\w+)\}", lambda m: args.get(m[1], ""), image)
            if name not in stages and not OWN.match(name) and not DIGEST.search(name):
                bad("P3", line)
        if re.match(r"ADD\s.*(https?:|git@)", line, re.I) or OTHER.search(CARGO.sub("", line)):
            bad("P4", line)
        for command in re.findall(START + r"npm (?:install|i|add)\s([^;&|]*)", line):
            for package in (w for w in command.split() if not w.startswith("-")):
                arg = re.search(r"@\$\{(\w+)\}$", package)
                if not arg or not re.fullmatch(r"\d+\.\d+\.\d+", args.get(arg[1], "")):
                    bad("P5", line)
        if re.search(r"\bnpx\s", line):
            bad("P5", line)
    for name in re.findall(r"^# syntax=(\S+)", text, re.M):
        if not DIGEST.search(name):
            bad("P3", f"# syntax={name}")
PY
_scan() { python3 "${WORK}/scan.py" "$@"; }

DCG_BUILD="${REPO}/examples/dcg/build-dcg-from-source.sh"
_files=("${REPO}/cage/Dockerfile" "${REPO}"/examples/*/Dockerfile.snippet "$DCG_BUILD")
OUT=$(_scan "${_files[@]}" 2>&1); RC=$?
[[ "$RC" == 0 && ${#_files[@]} -gt 5 ]] && pass "P0 ${#_files[@]} build files scanned" || fail "P0 scan" "rc=$RC $OUT"
_rule() { # RULE LABEL
  local hits; hits=$(grep "^$1 " <<<"$OUT")
  [[ "$RC" == 0 && -z "$hits" ]] && pass "$1 $2" || fail "$1 $2" "${hits:-scan failed}"
}
_rule P1 "no download is piped into another program"
_rule P2 "every downloaded file is checked against a sha256"
_rule P3 "every external image carries a digest"
_rule P4 "nothing else fetches, and cargo builds a named commit"
_rule P5 "every global npm package has an exact version"
grep -qE '^DCG_COMMIT="[0-9a-f]{40}"$' "$DCG_BUILD" && pass "P4b dcg's commit is a full hash" || fail "P4b dcg" "no 40-digit DCG_COMMIT"

_d3=$(sed -n '/^### D3:/,/^### D4:/p' "${REPO}/docs/decisions/ADR-005-ecosystem-tools.md")
_missing=""
for w in 'Accepted exceptions' 'Debian packages' 'npm packages' 'ADR-024'; do grep -qF "$w" <<<"$_d3" || _missing+=" '$w'"; done
[[ -z "$_missing" ]] && pass "P6 ADR-005 D3 names the exceptions" || fail "P6 ADR-005 D3" "missing:$_missing"

# --- R: each rule goes red --------------------------------------------------------------
_red() { # RULE LABEL LINE
  printf '%s\n' "$3" > "${WORK}/planted"
  grep -q "^$1 " < <(_scan "${WORK}/planted") && pass "R $1 catches $2" || fail "R $1" "$2 not caught"
}
_red P1 "a script piped into a shell" 'RUN curl -LsSf https://x.example/install.sh | env A=1 sh'
_red P1 "a pipe on a continued line" $'RUN curl -fsSL https://x.example/k.gpg \\\n  | dd of=/k'
_red P2 "a download with no checksum" 'RUN curl -fsSL -o /tmp/a https://x.example/a && install /tmp/a /usr/bin/a'
_red P2 "a second download behind one checksum" 'RUN curl -o /a https://x/a && sha256sum -c s && wget https://x/b'
_red P3 "a base image by tag" 'FROM rust:1-slim-trixie AS b'
_red P3 "a base image ARG by tag" $'ARG B=debian:trixie\nFROM ${B}'
_red P3 "a COPY from an outside image by tag" 'COPY --from=busybox:latest /bin/sh /sh'
_red P4 "ADD from a URL" 'ADD https://x.example/a /a'
_red P4 "cargo install from a tag" 'cargo install --git https://x.example/r --tag v1'
_red P5 "a floating npm package" 'RUN npm install -g foo@latest'
_red P5 "an npm package with no version" 'RUN npm install -g foo'

_S='&& echo "x  /a" | sha256sum -c -'
_red P2 "a URL held in a variable" 'RUN curl "$URL" -o /a && install /a /b'
_red P2 "a checksum of another file" "RUN curl -fsSL -o /b https://x/b $_S"
_red P2 "a checksum whose failure is ignored" "RUN curl -fsSL -o /a https://x/a $_S || true"
_red P3 "an unpinned syntax line" '# syntax=docker/dockerfile:1'
_red P3 "a mount from an outside image" 'RUN --mount=type=bind,from=busybox:latest,target=/m true'
_red P4 "an added apt source" 'RUN echo "deb https://x.example s main" > /etc/apt/sources.list.d/x.list'
_red P4 "a pip install" 'RUN pip install foo'
_red P4 "a crate from the registry" 'RUN cargo install foo'
_red P4 "a second cargo install beside a pinned one" "RUN cargo install --git https://x --rev $(printf 'a%.0s' {1..40}) y && cargo install foo"
_red P5 "npm i -g" 'RUN npm i -g foo'
_red P5 "a second, floating package on one line" $'ARG A_VERSION=1.2.3\nRUN npm install -g a@${A_VERSION} b@latest'
_red P5 "npx" 'RUN npx -y foo'
printf '%s\n' 'RUN apt-get install -y curl git wget' "RUN curl -fsSL -o /a https://x/a $_S" > "${WORK}/clean"
[[ -z "$(_scan "${WORK}/clean" 2>&1)" ]] && pass "R a checked download and an apt line naming curl are clean" || fail "R clean" "$(_scan "${WORK}/clean" 2>&1)"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

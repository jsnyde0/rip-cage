#!/usr/bin/env bash
# tests/test-image-fetch-pins.sh -- every download in the image build is pinned by digest,
# checksum or commit, or is an exception ADR-005 D3 names (rip-cage-p4ss.5). Host-only, static.
#
# Subjects: cage/Dockerfile, examples/*/Dockerfile.snippet, and the build script a snippet runs.
#   P2  curl appears in one form only, and wget in none (an `apt-get install` list aside):
#         curl -fsSL -o FILE URL && echo "SUM  FILE" | sha256sum -c - && ...
#       (URL before -o is fine too). Any other use fails, whatever it does.
#   P3  every external image (FROM, --from=, the `# syntax=` line) carries a sha256 digest
#       (rip-cage's own image: ADR-024 D6)
#   P4  none of: ADD from a URL, git clone/fetch/pull, an added apt source, pip, pipx, uvx,
#       uv tool, go, gem or cargo install; except `cargo install --git` of a full commit
#   P5  every npm package has an exact version, from its ARG; no npx
#   P6  the exceptions apt, npm and the rip-cage image are named in ADR-005 D3
#   R   each rule goes red on a planted line
# Other ways to fetch (a python or node one-liner, a script a recipe newly COPYs and runs)
# are for the reviewer of that change.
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

CHECKED = re.compile(r"\bcurl\s+-fsSL\s+(?:-o\s+(?P<a>\S+)\s+\S+|\S+\s+-o\s+(?P<b>\S+))\s+&&\s+"
                     r"echo\s+\"\S+  (?:(?P=a)|(?P=b))\"\s*\|\s*sha256sum -c -\s+&&\s")
APT = re.compile(r"\bapt-get install\b[^;&|]*")
CARGO = re.compile(r"\bcargo install\s[^;&|]*--git\s[^;&|]*--rev \"?(?:\$\{\w+\}|[0-9a-f]{40})")
OTHER = re.compile(r"\bgit\b[^;&|]*\s(?:clone|fetch|pull)\b|sources\.list|add-apt-repository|apt-key"
                   r"|\b(?:pip3?|pipx)\b|\b(?:uv tool|uv pip|go|gem|cargo) install\b|\buvx\s+[a-z]")
DIGEST = re.compile(r"@sha256:[0-9a-f]{64}$")
OWN = re.compile(r"ghcr\.io/jsnyde0/rip-cage:")
NPM_VERBS = {"install", "i", "add", "exec"}

for path in sys.argv[1:]:
    text = open(path).read()
    # As docker reads it: comment lines out, then continued lines joined.
    code = re.sub(r"^[ \t]*#.*\n", "", text, flags=re.M).replace("\\\n", " ")
    args = dict(re.findall(r"^ARG (\w+)=(\S+)", code, re.M))
    stages = set(re.findall(r"^FROM .*\bAS (\S+)", code, re.M | re.I))

    def bad(rule, line):
        print(rule, f"{path}: {' '.join(line.split())[:140]}")

    for line in code.splitlines():
        # Drop the allowed forms; whatever still names a fetcher is not one of them.
        rest = CARGO.sub("", APT.sub("", CHECKED.sub("", line)))
        if re.search(r"\b(?:curl|wget)\b", rest):
            bad("P2", line)
        images = re.findall(r"^FROM\s+(?:--\S+\s+)*(\S+)", line, re.I)
        images += re.findall(r"(?:--|,)from=([^\s,]+)", line)
        for image in images:
            name = re.sub(r"\$\{(\w+)\}", lambda m: args.get(m[1], ""), image)
            if name not in stages and not OWN.match(name) and not DIGEST.search(name):
                bad("P3", line)
        if re.match(r"ADD\s.*(https?:|git@)", line, re.I) or OTHER.search(rest):
            bad("P4", line)
        # Messages out: `echo "... npm install failed"` is no install.
        for command in re.findall(r"\bnpm\s([^;&|]*)", re.sub(r"\becho \"[^\"]*\"", "", rest)):
            words = [w for w in command.split() if not w.startswith("-")]
            if not NPM_VERBS & set(words[:1]):
                continue
            for package in words[1:]:
                arg = re.search(r"@\$\{(\w+)\}$", package)
                if not arg or not re.fullmatch(r"\d+\.\d+\.\d+", args.get(arg[1], "")):
                    bad("P5", line)
        if re.search(r"\bnpx\s", rest):
            bad("P5", line)
    for name in re.findall(r"^#\s*syntax\s*=\s*(\S+)", text, re.M):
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
_rule P2 "every curl is the checked form, and there is no wget"
_rule P3 "every external image carries a digest"
_rule P4 "nothing else fetches, and cargo builds a named commit"
_rule P5 "every npm package has an exact version"
grep -qE '^DCG_COMMIT="[0-9a-f]{40}"$' "$DCG_BUILD" && pass "P4b dcg's commit is a full hash" || fail "P4b dcg" "no 40-digit DCG_COMMIT"

_d3=$(sed -n '/^### D3:/,/^### D4:/p' "${REPO}/docs/decisions/ADR-005-ecosystem-tools.md")
_missing=""
for w in 'Accepted exceptions' 'Debian packages' 'npm packages' 'ADR-024'; do grep -qF "$w" <<<"$_d3" || _missing+=" '$w'"; done
[[ -z "$_missing" ]] && pass "P6 ADR-005 D3 names the exceptions" || fail "P6 ADR-005 D3" "missing:$_missing"

# --- R: each rule goes red --------------------------------------------------------------
_red() { # RULE LINE...
  local rule="$1" line; shift
  for line in "$@"; do
    printf '%s\n' "$line" > "${WORK}/planted"
    [[ "$(_scan "${WORK}/planted" 2>&1)" == "$rule "* ]] && pass "R $rule catches: ${line//$'\n'/ }" || fail "R $rule" "not caught: $line"
  done
}
_get='curl -fsSL -o /a https://x/a'
_sum='echo "x  /a" | sha256sum -c -'
_red P2 'RUN curl -LsSf https://x/install.sh | env A=1 sh' \
  $'RUN curl -fsSL https://x/k.gpg \\\n  | dd of=/k' \
  "RUN $_get && install /a /b" \
  'RUN curl "$URL" -o /a && install /a /b' \
  "RUN curl -fsSL -o /b https://x/b && $_sum && install /b /c" \
  "RUN $_get && $_sum || true" \
  "RUN $_get && $_sum; install /a /b" \
  "RUN $_get; $_sum && install /a /b" \
  "RUN $_get && sh /a && $_sum && true" \
  "RUN $_get && $_sum && wget https://x/b" \
  "RUN if $_get; then sh /a; fi" \
  "RUN ! $_get" "RUN sudo $_get" "RUN A=1 $_get" "RUN /usr/bin/$_get" "run $_get" \
  'RUN sh -c "$(curl -fsSL https://x/i.sh)"' 'RUN bash <(curl -fsSL https://x/i.sh)'
_red P3 'FROM rust:1-slim-trixie AS b' $'ARG B=debian:trixie\nFROM ${B}' 'COPY --from=busybox:latest /bin/sh /sh' \
  'RUN --mount=type=bind,from=busybox:latest,target=/m true' '# syntax=docker/dockerfile:1' '#syntax=docker/dockerfile:1'
_red P4 'ADD https://x/a /a' 'cargo install --git https://x/r --tag v1' 'RUN cargo install foo' \
  "RUN cargo install --git https://x --rev $(printf 'a%.0s' {1..40}) y && cargo install foo" \
  'RUN echo "deb https://x s main" > /etc/apt/sources.list.d/x.list' \
  'RUN pip install foo' 'RUN pip --no-cache-dir install foo' 'RUN git clone https://x/r' 'RUN git -C /r fetch origin'
_red P5 'RUN npm install -g foo@latest' 'RUN npm install -g foo' 'RUN npm i -g foo' 'RUN npm -g install foo' \
  'RUN A=1 npm install -g foo' $'ARG A_VERSION=1.2.3\nRUN npm install -g a@${A_VERSION} b@latest' 'RUN npx -y foo'
printf '%s\n' 'RUN apt-get update && apt-get install -y curl git wget' "RUN $_get && $_sum && install /a /b" \
  "RUN curl -fsSL https://x/a -o /a && $_sum && install /a /b" 'ARG A_VERSION=1.2.3' \
  'RUN npm install -g a@${A_VERSION} && npm config set x 1 && echo "npm install failed"' > "${WORK}/clean"
OUT=$(_scan "${WORK}/clean" 2>&1)
[[ -z "$OUT" ]] && pass "R the allowed forms are clean" || fail "R clean" "$OUT"

echo "--- Results: ${FAILURES} failure(s) ---"
[[ $FAILURES -eq 0 ]]

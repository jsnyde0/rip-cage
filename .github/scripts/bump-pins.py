#!/usr/bin/env python3
"""Bump the versions pinned in cage/Dockerfile and examples/*/Dockerfile.snippet.

    python3 .github/scripts/bump-pins.py --dry-run   # current and newest, per pin
    python3 .github/scripts/bump-pins.py             # rewrite; print the bumps as markdown

Run weekly by .github/workflows/bump-pins.yml. Stdlib only. GITHUB_TOKEN, when set,
lifts the anonymous GitHub API rate limit. Any doubt exits non-zero naming the pin,
and then nothing is written. tests/test-pin-bump.sh covers it.

Every `ARG *_VERSION=` and `ARG *_IMAGE=` must be in PINS. A pin in DOWNLOADS has a sha256 ARG
per CPU type beside it; both files are downloaded and hashed at each bump. NOT covered, bump
these by hand:
  - cage/Dockerfile: the `# syntax=` digest
  - examples/dcg: DCG_COMMIT in build-dcg-from-source.sh
  - a new Node major: the "22" in PINS, with the "Node 22 LTS" comments
  - .github/ci-tool-versions.env, which must match the developer host (ADR-008 D4)
  - GitHub Action versions in .github/workflows/
"""
import argparse
import hashlib
import json
import os
import re
import sys
import urllib.request
from pathlib import Path

# name -> (upstream kind, upstream name). An npm pin has no name here: it is read from the
# `npm install -g <package>@${NAME}` line beside the ARG, so a renamed package is followed.
PINS = {
    "CLAUDE_CODE_VERSION": ("npm", None),
    "PI_VERSION": ("npm", None),
    "CODEX_VERSION": ("npm", None),
    "BUN_VERSION": ("npm", None),
    "BEADS_VERSION": ("github", "gastownhall/beads"),
    "DOLT_VERSION": ("github", "dolthub/dolt"),
    "MISE_VERSION": ("github", "jdx/mise"),
    "UV_VERSION": ("github", "astral-sh/uv"),
    "GH_VERSION": ("github", "cli/cli"),
    "NODE_VERSION": ("node", "22"),  # newest release of this major
    "herdr": ("github", "herdrdev/herdr"),
    "DEBIAN_IMAGE": ("image", "debian"),  # the tag stays, its digest moves
    "rust": ("image", "rust"),  # the same, on examples/dcg's FROM line
}
# name -> CPU type -> the file whose sha256 `ARG <NAME>_SHA256_<CPU>=` holds.
DOWNLOADS = {
    "NODE_VERSION": {"AMD64": "https://nodejs.org/dist/v{v}/node-v{v}-linux-x64.tar.gz",
                     "ARM64": "https://nodejs.org/dist/v{v}/node-v{v}-linux-arm64.tar.gz"},
    "UV_VERSION": {"AMD64": "https://github.com/astral-sh/uv/releases/download/{v}/uv-x86_64-unknown-linux-gnu.tar.gz",
                   "ARM64": "https://github.com/astral-sh/uv/releases/download/{v}/uv-aarch64-unknown-linux-gnu.tar.gz"},
    "GH_VERSION": {"AMD64": "https://github.com/cli/cli/releases/download/v{v}/gh_{v}_linux_amd64.tar.gz",
                   "ARM64": "https://github.com/cli/cli/releases/download/v{v}/gh_{v}_linux_arm64.tar.gz"},
    "MISE_VERSION": {"AMD64": "https://github.com/jdx/mise/releases/download/v{v}/mise-v{v}-linux-x64.tar.gz",
                     "ARM64": "https://github.com/jdx/mise/releases/download/v{v}/mise-v{v}-linux-arm64.tar.gz"},
    "BEADS_VERSION": {"AMD64": "https://github.com/gastownhall/beads/releases/download/v{v}/beads_{v}_linux_amd64.tar.gz",
                      "ARM64": "https://github.com/gastownhall/beads/releases/download/v{v}/beads_{v}_linux_arm64.tar.gz"},
    "DOLT_VERSION": {"AMD64": "https://github.com/dolthub/dolt/releases/download/v{v}/dolt-linux-amd64.tar.gz",
                     "ARM64": "https://github.com/dolthub/dolt/releases/download/v{v}/dolt-linux-arm64.tar.gz"},
    "herdr": {"x86_64": "https://github.com/herdrdev/herdr/releases/download/v{v}/herdr-linux-x86_64",
              "aarch64": "https://github.com/herdrdev/herdr/releases/download/v{v}/herdr-linux-aarch64"},
}
# name -> why the pin stays put. A held pin is looked up and listed, never rewritten.
# To hold one back, add it here and restore its old version, both on the bump PR's branch.
HELD = {
    "BEADS_VERSION": "moves with the host's bd",
    # `bd compact --dolt` runs this dolt on bd's own store, and 1.x cannot always read what 2.x wrote.
    "DOLT_VERSION": "moves with the host's bd",
}
# Printed beside a bump in the PR body: what CI on that PR does not check.
NOTES = {
    "CODEX_VERSION": "run the Check step of `examples/codex/README.md` before merging",
    "herdr": "run `tests/test-herdr-owner-live.sh` and the tests `examples/herdr/README.md` names before merging",
}
# One to six digits per part: no prerelease, no suffix, nothing a shell would read.
VERSION = re.compile(r"v?([0-9]{1,6}(?:\.[0-9]{1,6}){1,3})")
NPM_PACKAGE = re.compile(r"(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
IMAGE = re.compile(r"([a-z]+):([a-z0-9.-]+)@" + DIGEST.pattern)
HERDR_URL = re.compile(r"github\.com/herdrdev/herdr/releases/download/v([^/\s\"']+)/")
RUST_FROM = re.compile(r"^FROM[ \t]+(rust:\S+)", re.M)
HERDR_README = "examples/herdr/README.md"
INDEX_TYPES = ("application/vnd.oci.image.index.v1+json",
               "application/vnd.docker.distribution.manifest.list.v2+json")


class PinError(Exception):
    pass


def fetch(url, headers=None, method="GET"):
    """The one door to the network (the test replaces it): (body, lowercased headers)."""
    request = urllib.request.Request(url, method=method, headers={"User-Agent": "bump-pins"})
    for key, value in (headers or {}).items():
        # Unredirected: a token must not follow a redirect to another host.
        request.add_unredirected_header(key, value)
    with urllib.request.urlopen(request, timeout=120) as response:
        return response.read(), {k.lower(): v for k, v in response.headers.items()}


def key(version):
    parts = [int(p) for p in version.lstrip("v").split(".")]
    return parts + [0] * (4 - len(parts))


def newest(name, current, upstream):
    kind = PINS[name][0]
    try:
        if kind == "image":
            tag = IMAGE.fullmatch(current[0])[2]
            token = json.loads(fetch("https://auth.docker.io/token?service=registry.docker.io"
                                     f"&scope=repository:library/{upstream}:pull")[0])["token"]
            _, headers = fetch(f"https://registry-1.docker.io/v2/library/{upstream}/manifests/{tag}",
                               {"Authorization": f"Bearer {token}", "Accept": ", ".join(INDEX_TYPES)},
                               "HEAD")
            value = headers["docker-content-digest"]
            if headers.get("content-type") not in INDEX_TYPES or not DIGEST.fullmatch(value):
                raise PinError(f"{name}: not a multi-arch digest: {value!r}")
            return f"{upstream}:{tag}@{value}"
        if kind == "npm":
            latest = json.loads(fetch(f"https://registry.npmjs.org/{upstream}/latest")[0])
            if latest.get("deprecated"):
                raise PinError(f"{name}: npm says {upstream} is deprecated: {latest['deprecated']!r}")
            value = latest["version"]
        elif kind == "node":
            releases = json.loads(fetch("https://nodejs.org/dist/index.json")[0])
            line = [r["version"] for r in releases if r["version"].startswith(f"v{upstream}.")]
            if not line or not all(map(VERSION.fullmatch, line)):
                raise PinError(f"{name}: no plain Node {upstream} releases in nodejs.org's list")
            value = max(line, key=key)
        else:
            headers = {"Accept": "application/vnd.github+json"}
            if os.environ.get("GITHUB_TOKEN"):
                headers["Authorization"] = "Bearer " + os.environ["GITHUB_TOKEN"]
            value = json.loads(fetch(f"https://api.github.com/repos/{upstream}/releases/latest",
                                     headers)[0])["tag_name"]
        match = VERSION.fullmatch(value)
    except PinError:
        raise
    except Exception as error:
        raise PinError(f"{name}: lookup of {upstream} failed: {error!r}") from error
    if not match:
        raise PinError(f"{name}: {upstream} answered {value!r}, not a plain release version")
    return match.group(1)


def scan(root):
    """(texts by path, current values by pin, carrying paths by pin, upstream names by pin)."""
    files = [root / "cage/Dockerfile", *sorted(root.glob("examples/*/Dockerfile.snippet"))]
    texts = {path: path.read_text() for path in files}
    values, paths = {}, {}

    def found(name, value, path):
        values.setdefault(name, []).append(value)
        paths.setdefault(name, set()).add(path)

    for path, text in texts.items():
        # As docker reads it: comments out first, then continued lines joined, any case. A form
        # rewrite() cannot edit then fails there by name instead of going unseen here.
        code = re.sub(r"^[ \t]*#.*\n", "", text, flags=re.M).replace("\\\n", " ")
        for line in re.findall(r"^[ \t]*ARG[ \t].*$", code, re.M | re.I):
            for name, value in re.findall(r"\b([A-Za-z0-9_]+_VERSION)=(\S*)", line):
                if name == "RC_VERSION" and value == '""':
                    continue
                if name not in PINS:
                    raise PinError(f"{name}: pinned in {path.relative_to(root)} with no upstream in PINS")
                found(name, value, path)
            for name, value in re.findall(r"\b([A-Za-z0-9_]+_IMAGE)=(\S*)", line):
                if name not in PINS:
                    raise PinError(f"{name}: pinned in {path.relative_to(root)} with no upstream in PINS")
                found(name, value, path)
        for value in HERDR_URL.findall(text):
            found("herdr", value, path)
        for value in RUST_FROM.findall(text):
            found("rust", value, path)

    upstreams = {}
    for name, (kind, upstream) in PINS.items():
        if name not in values:
            raise PinError(f"{name}: in PINS but found in no Dockerfile; its form or home changed")
        for value in values[name]:
            if kind == "image":
                match = IMAGE.fullmatch(value)
                ok = match and match[1] == upstream
            else:
                ok = VERSION.fullmatch(value)
            if not ok:
                raise PinError(f"{name}: current value {value!r} is not a pinned version")
        if kind == "npm":
            upstream = npm_package(root, name, texts, paths[name])
        upstreams[name] = upstream
    return texts, values, paths, upstreams


def npm_package(root, name, texts, paths):
    """The one package every file carrying `ARG name` installs with it."""
    packages = set()
    for path in sorted(paths):
        code = re.sub(r"^[ \t]*#.*$", "", texts[path], flags=re.M)
        here = re.findall(rf"npm install -g (\S+)@\$\{{{name}\}}", code)
        if not here:
            raise PinError(f"{name}: {path.relative_to(root)} has no `npm install -g <package>@${{{name}}}` line")
        packages.update(here)
    if len(packages) != 1:
        raise PinError(f"{name}: files install different packages: {', '.join(sorted(packages))}")
    package = packages.pop()
    if not NPM_PACKAGE.fullmatch(package):
        raise PinError(f"{name}: {package!r} is not an npm package name")
    return package


def plan(values, upstreams):
    """[(name, distinct current values, newest, is it a bump)]. Held: never a bump, newest may be None."""
    for name in HELD:
        if name not in PINS:
            raise PinError(f"{name}: in HELD but not in PINS")
    rows = []
    for name in sorted(values):
        current = sorted(set(values[name]))
        try:
            new = newest(name, current, upstreams[name])
        except PinError as error:
            if name not in HELD:
                raise
            print(f"bump-pins: held, so not fatal: {error}", file=sys.stderr)
            new = None
        if name in HELD:
            rows.append((name, current, new, False))
            continue
        if PINS[name][0] == "image":
            if len({v.split("@")[0] for v in current}) > 1:
                raise PinError(f"{name}: copies name different tags: {', '.join(current)}")
            bump = any(v != new for v in current)
        else:
            bump = any(key(v) < key(new) for v in current)
            if bump and any(key(v) > key(new) for v in current):
                raise PinError(f"{name}: copies {current} sit on both sides of upstream {new}")
        rows.append((name, current, new, bump))
    return rows


def replace(name, texts, path, pattern, repl, copies=None):
    """Rewrite every match; refuse none at all, or a number other than copies."""
    texts[path], count = re.subn(pattern, repl, texts[path], flags=re.M)
    if not count or copies not in (None, count):
        raise PinError(f"{name}: rewrote {count} of {copies or 'at least 1'} for {pattern!r} in {path.name}")
    return count


def hashes(name, new):
    """The sha256 of each of the pin's downloads at version new, by CPU type."""
    result = {}
    for cpu, template in DOWNLOADS[name].items():
        url = template.format(v=new)
        try:
            body = fetch(url)[0]
        except Exception as error:
            raise PinError(f"{name}: download of {url} failed: {error!r}") from error
        if not body:
            raise PinError(f"{name}: download of {url} was empty")
        result[cpu] = hashlib.sha256(body).hexdigest()
    return result


def rewrite(root, rows, texts, paths):
    """Apply every bump to texts; return the paths that changed."""
    before = dict(texts)
    for name, current, new, bump in rows:
        if not bump:
            continue
        sums = hashes(name, new) if name in DOWNLOADS else {}
        for path in sorted(paths[name]):
            if name == "rust":
                replace(name, texts, path, RUST_FROM.pattern, lambda m: m[0].replace(m[1], new))
            elif PINS[name][0] == "image":
                replace(name, texts, path, rf"^([ \t]*ARG[ \t].*?\b{name}=)\S+", lambda m: m[1] + new)
            elif name != "herdr":
                copies = replace(name, texts, path, rf"^([ \t]*ARG[ \t].*?\b{name}=)(v?)\S+",
                                 lambda m: m[1] + m[2] + new)
                for cpu, digest in sums.items():
                    arg = name.replace("_VERSION", f"_SHA256_{cpu}")
                    replace(name, texts, path, rf"^(ARG {arg}=)[0-9a-f]{{64}}$", lambda m: m[1] + digest, copies)
        if name != "herdr":
            continue
        readme = root / HERDR_README
        texts[readme] = before[readme] = readme.read_text()
        old = "|".join(re.escape(v) for v in current)
        replace(name, texts, readme, rf"(\*\*herdr v)(?:{old})(\*\*)", lambda m: m[1] + new + m[2])
        replace(name, texts, root / "examples/herdr/Dockerfile.snippet",
                rf"(herdrdev/herdr v)(?:{old})(?=\. )", lambda m: m[1] + new)
        for path in sorted(paths[name]):
            replace(name, texts, path, HERDR_URL.pattern,
                    lambda m: m[0].replace(f"/v{m[1]}/", f"/v{new}/"))
            for cpu, digest in sums.items():
                replace(name, texts, path, rf"(TARGET={cpu}; EXPECTED_SHA=)[0-9a-f]{{64}}",
                        lambda m: m[1] + digest)
    return [path for path in texts if texts[path] != before[path]]


def short(value):
    """An image as tag@sha256:<12 digits>; anything else as it is."""
    match = IMAGE.fullmatch(value)
    return f"{match[2]}@{value.split('@')[1][:19]}" if match else value


def shown(current, new):
    """newest, written the way the tree writes this pin."""
    if new is None:
        return "unknown"
    return ("v" if current[0].startswith("v") else "") + short(new)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--dry-run", action="store_true", help="print current and newest; write nothing")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    args = parser.parse_args(argv)
    try:
        texts, values, paths, upstreams = scan(args.root)
        rows = plan(values, upstreams)
        changed = [] if args.dry_run else rewrite(args.root, rows, texts, paths)
    except PinError as error:
        print(f"bump-pins: {error}", file=sys.stderr)
        return 1
    if args.dry_run:
        table = [("pin", "current", "newest", "bump")]
        table += [(n, ",".join(map(short, c)), shown(c, v), "held" if n in HELD else "yes" if b else "no")
                  for n, c, v, b in rows]
        widths = [max(len(row[i]) for row in table) for i in range(3)]
        for row in table:
            print("  ".join(cell.ljust(w) for cell, w in zip(row, widths)) + "  " + row[3])
        return 0
    for path in changed:
        path.write_text(texts[path])
    for name, current, new, bump in rows:
        if bump:
            notes = [NOTES[name]] if name in NOTES else []
            if PINS[name][0] != "image" and any(key(v)[0] != key(new)[0] for v in current):
                notes.insert(0, "major: check before merge")
            note = f" ({'; '.join(notes)})" if notes else ""
            print(f"- `{name}`: {', '.join(map(short, current))} -> {shown(current, new)}{note}")
    if not any(row[3] for row in rows):
        print("Nothing to bump: every pin is current or held.")
    for name, current, new, _ in rows:
        if name in HELD:
            print(f"- `{name}`: {', '.join(map(short, current))}, held: {HELD[name]} (newest {shown(current, new)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())

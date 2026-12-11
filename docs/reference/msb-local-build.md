# Building msb from a release tag plus one upstream fix

**Use this when** an upstream msb bug blocks rip-cage, the fix is merged
upstream, and no release carries it yet. The recipe builds the release you run
plus that one fix, nothing else. It does not build `main`: a commit on `main`
can migrate msb's catalog one way (`~/.microsandbox/db`), and an older binary
then refuses it (rip-cage-i66t, 2026-12-10).

**The default is to wait for the release.** A local build costs two things:
the host no longer matches CI (CI installs a pinned release), and `msb update`
overwrites it silently. Installing one needs the human's word. The first case,
msb 0.8.4 plus fix #2125 for exec on mounts (#2121), was ruled the other way:
rip-cage carried a `nosuid` mount workaround instead (rip-cage-azco) until msb
0.8.5 shipped the fix (rip-cage-t4d9). This recipe was proven by a build that
was never installed; it stays as the recipe for the next such bug.

Every command below runs in a scratch directory. `SCRATCH`, `TAG` and `FIX`
are yours to set; the values shown are the proven case.

## 1. Tools

- `git`, and a Rust toolchain through `rustup` (`cargo`, `rustc`; 1.99.1 built
  the proven case).
- A C toolchain (`cc`) for the native crates. Nothing else on Linux: no
  `just`, no `musl-gcc`, no docker.

Why no `just` or musl: upstream's `just build-msb` first builds `agentd`, the
in-guest agent, as a static musl binary, then embeds it into `msb`. With the
crate's default features, `cargo` instead downloads the published `agentd` of
the same version (`download-binaries`, `crates/filesystem/build.rs`). That is
the right agent when the fix is host-side only, as #2125 is (one file under
`crates/filesystem/lib/backends/passthroughfs/`). **A fix that touches
`crates/agentd/` or `crates/protocol/` needs the real `just build-agentd`
path**: install `just` and your distro's musl toolchain, then run `just
build-msb release`. *Done when:* `git show --stat $FIX` names no file under
`crates/agentd/` or `crates/protocol/`, or you took the `just` path.

## 2. Source: the tag, then the fix

```bash
SCRATCH=/tmp/msb-build; TAG=v0.8.4; FIX=6a2d195   # #2125's merge commit
mkdir -p "$SCRATCH" && cd "$SCRATCH"
git clone --filter=blob:none https://github.com/superradcompany/microsandbox.git src
cd src && git checkout "$TAG" && git cherry-pick -n "$FIX"
git status --short          # only the fix's files, staged
```

*Done when:* the cherry-pick applied with no conflict and `git status` lists
only files the fix's PR touched. A conflict means the fix leans on other
`main` commits: stop and wait for the release.

## 3. Build

```bash
export CARGO_TARGET_DIR="$SCRATCH/target"
nice -n 10 cargo build --release -j 4 -p microsandbox-cli
```

Release profile is LTO with one codegen unit: slow. Check `host-room --run
cargo` first. The proven case (16 cores, `-j 4`, cold cargo cache): 12m52s, a 64 MB binary.

*Done when:* `$SCRATCH/target/release/msb` exists.

## 4. Verify, without any msb home

The binary must never see `~/.microsandbox` until you choose to install it.
Run `--version` under a scratch `HOME` and `MSB_HOME`:

```bash
mkdir -p "$SCRATCH/fakehome"
HOME="$SCRATCH/fakehome" MSB_HOME="$SCRATCH/fakehome/.microsandbox" \
  "$SCRATCH/target/release/msb" --version
```

It prints the tag's version (`msb 0.8.4`): a cherry-pick does not bump it, so
the version string cannot tell this build from the release. The marker in step
5 is what tells them apart. Proven case: `msb 0.8.4`, exit 0, and the scratch home stayed empty.

**The live-test hazard (rip-cage-uljh).** Thirteen live tests set `MSB_HOME`
to the real `~/.microsandbox`, whatever you export. Running the suite with
this binary on `PATH` drives the real home with it. Do not run live tests
against a scratch build; install it first (step 5), or run only commands you
point at a scratch `MSB_HOME` yourself.

*Done when:* `--version` printed the tag's version and `ls
"$SCRATCH/fakehome"` shows what it wrote there, nothing under `~/.microsandbox`
changed (`ls -la --time-style=full-iso ~/.microsandbox/db` before and after).

## 5. Install (only on the human's word)

msb is one binary; `~/.microsandbox/bin/microsandbox` is a symlink to it.
Running cages and desks keep the old binary until they restart, so mail any
seat running sandboxes on this host (switch-desk) before you install.

```bash
B=~/.microsandbox/bin
cp -p "$B/msb" "$B/msb.release-${TAG#v}"         # the official binary, kept
install -m 0755 "$SCRATCH/target/release/msb" "$B/msb"
printf 'msb %s + %s, built %s from %s\nundo: cp -p %s/msb.release-%s %s/msb\n' \
  "$TAG" "$FIX" "$(date -u +%FT%TZ)" "$SCRATCH/src" "$B" "${TAG#v}" "$B" \
  > ~/.microsandbox/LOCAL-BUILD
```

The marker `~/.microsandbox/LOCAL-BUILD` is how the next reader, human or
agent, learns the host runs a patched msb: say so in the bead that installed
it, and point the removal bead at the marker.

*Done when:* `msb --version` prints the tag's version, the marker exists, and
the rip-cage host gate plus the probe for the fixed bug pass.

## 6. Undo

```bash
B=~/.microsandbox/bin; cp -p "$B/msb.release-0.8.4" "$B/msb" && rm ~/.microsandbox/LOCAL-BUILD
```

Or `msb update` to the first release that carries the fix, which also
overwrites the build; then delete the marker and the kept binary. *Done
when:* no `LOCAL-BUILD` marker, and `msb --version` is a published release.

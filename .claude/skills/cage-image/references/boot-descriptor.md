# Reference: the boot descriptor

What the descriptor is, how each array behaves at boot, and the failure each
one produces when it is written wrong.

**The schema is not here.** It lives in the file itself, in the `_readme` key of
[`cage/boot/boot.json`](../../../../cage/boot/boot.json) — JSON has no comment
syntax, so that key IS the header comment. Read it there: a copy in this skill
would drift from the artifact the moment either changed, which is the failure
mode that retired the skill this one replaced.

This page covers what the schema does not: behaviour and diagnosis.

---

## What it is

One JSON file at `/etc/rip-cage/boot.json` inside the cage, read by init on
every boot. Three optional top-level arrays — `daemons[]`, `multiplexers[]`,
`tools[]` — declare what starts, what `rc up` attaches to, and how agent
binaries launch.

It is **root-owned deliberately.** A cage whose agent can rewrite it decides
what starts in its own cage.

Extensions merge into it at BUILD time with `rc-boot-merge`. `rip-cage` never
edits it for you: appending your fragment is mechanical, deciding what to
declare is yours.

A fragment may carry its own `_readme` key to document itself (its twin,
its reason). `rc-boot-merge` drops it: only the three arrays merge, and the
descriptor keeps the base `_readme`.

---

## `daemons[]` — something runs for the cage's life

init backgrounds `start`, records the pid, and uses `health` to answer "is it
up?".

**Two behaviours that decide whether your entry works:**

1. **The recorded pid is whatever `start` backgrounds.** A `start` that does
   setup before launching the server records the wrapper. Prefix the real
   server with `exec` so the recorded pid is the one that serves.
2. **Nothing in a cage reaps orphans.** msb's PID 1 leaves an exited daemon in
   state `Z` forever, and `kill -0` still succeeds against a zombie. So a pid
   check is not a liveness check. `health` is the authority — write one that
   asks the service (connect to the socket, run `SELECT 1`), not one that reads
   a pidfile.

**A daemon that exits stays dead until the next boot, unless its entry sets
`restart: always`.** Then init runs `start` again 5 seconds after each exit,
logging a WARNING with the exit code to `/tmp/rip-cage-daemon-<name>.log`. The
restarts begin only after the first start passes `health`. To stop a daemon
that restarts, kill the pid in `/tmp/rip-cage-daemon-<name>.supervisor.pid`,
not the daemon's own pid. That stops the daemon too only when `start` is
`exec`-prefixed; without `exec` it kills the wrapper shell and the server
survives as an orphan. A daemon that dies instantly logs a WARNING every 5
seconds until the next init run.

**A daemon with a slow first boot declares `health_timeout`** (seconds). By
default init gives `health` about 18 seconds and then WARNs; a daemon that
initialises state on first boot (a database's `initdb`) can lose that race and
be healthy minutes later. `health_timeout: N` (a JSON number, not a string)
makes init keep retrying for up to about N seconds instead. The cost: a
genuinely broken daemon holds init for about N seconds before the WARNING.
Semantics and limits: `docs/reference/in-cage-daemon.md`.

**Diagnosing:** init runs `health` at boot and warns on failure — read the
`rc up` output for `[rip-cage] daemon` lines, then run the `health` command
yourself inside the cage. "Alive but not serving" is case 2 above; "dead but
the process is there" is case 1. (`rc doctor` covers mounts, auth, egress and
runnability — it does not probe declared daemons.)

---

## `multiplexers[]` — a session surface `rc up` attaches to

`start` brings the server up at boot. `attach` is what `rc up` runs to put you
in a session, and it receives the `--session` name as `$1` — handle the case
where `$1` is empty, and the case where the named session does not exist yet.
`new_session` backs `rc up --new`. `exec` and `teardown` are optional.

**The refusal worth knowing:** `rc up` reads `RC_MULTIPLEXER` and refuses,
before any msb call, when it names a multiplexer this image's descriptor does
not declare. A typo fails loudly at launch instead of silently dropping you
into a plain shell that is not the session you asked for.

A new cage whose image declares exactly one multiplexer starts with it when
`RC_MULTIPLEXER` is unset; with none or several declared, it starts with none —
no multiplexer, a plain shell. `RC_MULTIPLEXER=none` opts out. A cage does not
need one.

**Diagnosing:** `rc up` lands you in a plain shell → either no multiplexer was
requested, or `attach` failed. Run the `attach` command by hand inside the cage
(`msb exec <cage> -- sh -c '<attach command>'`) and read the error.

---

## `tools[]` — how an agent binary launches

An entry is a `name` (required), an optional `launch` and an optional `state`.
`launch` wraps how the tool STARTS: the base image bakes one generic wrapper per
agent binary; the entry supplies the command it runs.

`state` lists the absolute guest dirs where the tool keeps state that must
outlive a cage recreate (conversation transcripts, say): the claude recipe
declares `["/home/agent/.claude/projects", "/home/agent/.claude/sessions"]`.
rc reads it host-side and names no tool: it creates the host source of each
config mount row at, below or above such a dir before boot, warns before boot
when no host mount persists one, and warns before a recreate (and in `rc doctor`)
that would lose it. The mount rows themselves stay in the cage config (the
`cage-config` skill writes them). `rc-boot-merge` refuses a relative or `..`
entry. Because a same-name fragment replaces the whole entry, a fragment that
overrides an agent's `launch` must repeat its `state`.

There is no boot-step field. `tools[].init` is retired: `rc-boot-merge` refuses a
fragment that carries it, and init on an older image prints a WARNING and ignores
it. A one-shot boot step is an executable file in the init hook folder
(`/etc/rip-cage/init.d`, the SKILL's "When you need a step to run at every
boot"), the only boot-step seam.

`rc-boot-merge` **replaces** a `tools[]` entry of the same name (unlike daemons
and multiplexers, which append). That is what lets a recipe override how an
agent launches without ending up with two entries fighting.

---

## Failure catalogue

| What you see | Why | Where to look |
|---|---|---|
| build aborts inside `rc-boot-merge` | fragment missing, unparseable, descriptor unwritable, a `tools[]` entry carries the retired `init`, or a `state` entry is not an absolute path without `..` | `jq . <fragment>`; is the image `FROM` the rip-cage base? Move an `init` command into a hook file; write `state` entries as absolute guest paths |
| init prints "tools[].init ... is ignored" | an image built before the refusal still carries `init` | rebuild with the step as a hook file in `/etc/rip-cage/init.d` |
| init exits non-zero naming a field and an entry | a required field is missing or empty (fail-loud, ADR-001) | the `_readme`'s per-array required list |
| init restarts a daemon whose pid exists | recorded pid is the wrapper's, or the daemon is wedged | add `exec` in `start` |
| daemon looks alive, service refuses connections | `health` checks a pid; the pid is a zombie | make `health` ask the service |
| `rc up` refuses naming a multiplexer | image's descriptor does not declare it | rebuild with the fragment, `rc up --replace` |
| two entries for one agent binary | you appended into `tools[]` by hand | let `rc-boot-merge` do it — it replaces by name |

---

## Extending it

```dockerfile
COPY boot-fragment.json /tmp/f.json
RUN rc-boot-merge /tmp/f.json && rm -f /tmp/f.json
```

`rc-boot-merge`'s own header
([`cage/boot/rc-boot-merge`](../../../../cage/boot/rc-boot-merge)) states the
merge rule and why it is a mechanical step rather than auto-wiring: without it
every recipe would copy the same long `jq` expression, where one typo silently
drops a daemon. It names no tool and blesses none.

A one-line operator-facing pointer also lives in
[`docs/reference/in-cage-daemon.md`](../../../../docs/reference/in-cage-daemon.md).

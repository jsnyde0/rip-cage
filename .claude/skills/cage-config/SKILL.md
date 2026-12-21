---
name: cage-config
description: "Write or repair a project's rip-cage config: mounts, secrets, egress allowlist, host tools. Use on CAGE_CONFIG_MISSING, to allow a host, or to declare a host command. Not the image (cage-image) or a live cage (cage-ops)."
---

# cage-config

Invoke this when a project needs a cage config written, read, or repaired: a
fresh project with no config, an `rc up` that refused because it found none, a
denied egress host that needs a line, a new mount, a new secret, or a human
asking what a line in an existing config does. The artifact you produce is one
YAML file a human can read before any cage starts — never a running cage.

## The one file, and where it lives

A cage launches from a **single native microsandbox config file**, per project:

```
~/.config/rip-cage/projects/<cage-name>.yaml
```

`rc up` takes the first of `rc up --conf <path>`, `$RC_CAGE_CONF`, then that
default path. `rc` reads this file and never writes it — writing it is your job
([ADR-031](../../../docs/decisions/ADR-031-opinionated-distribution-of-microsandbox.md) D2).

**Start from the shipped template, never a blank file:**
[`share/rip-cage/cage.yaml.template`](../../../share/rip-cage/cage.yaml.template).
Every section carries its own reason in a comment. Read it before you write —
it is the source of truth for the shape, and this skill deliberately does not
copy its contents.

**One file, lists complete.** msb overlays two `--conf` files per FIELD but
REPLACES lists. A defaults file plus a project overlay would silently drop the
session mounts or the whole allowlist. So there is no merge and no layering:
this file carries its lists in full.

## The cage name is derived, not chosen

`<cage-name>` comes from the last two components of the project path
(`~/code/personal/myapp` → `personal-myapp`), with a 4-char hash suffix on a
collision. Get it from `rc` rather than deriving it by hand:

```bash
bash -c "source /path/to/rc; container_name \"\$(cd <project> && pwd -P)\""
```

*Done when:* the filename you wrote matches what that command prints.

## Five things the file decides

Read the template for the syntax; this is what each section is FOR.

| Section | Decides | Get it wrong and |
|---|---|---|
| `image:` | which image the cage boots | the cage lacks a tool, or boots a stale build |
| `mounts:` | every host path the cage can see | a session dies on recreate, or a secret is readable |
| `secrets:` | credentials the guest never holds | the token lands on disk inside the cage |
| `network:` | which hosts the cage may reach | the agent stalls on a denied host mid-task |
| `workdir:`, `cpus:`, `memory:` | where it lands, how big it is | `memory:` is a ceiling, not a reservation: the host backs it lazily and never hands it back while the cage runs, so size it to what the host can spare (the template's `memory:` comment has the rest) |

**Not in this file: the multiplexer.** Which multiplexer a cage runs is
declared by the image's boot descriptor and picked at create by
`RC_MULTIPLEXER`. For that, read [`cage-image`](../cage-image/SKILL.md).

Three mount rules bite in practice, all worth repeating because they surface
only when you launch, not when you write the file:

- **Absolute paths only, with no symlink in them.** msb does not follow a
  host-side symlink in a bind source. On macOS `/tmp` and `/var` are symlinks —
  write `/private/tmp/...`. Resolve with `cd <path> && pwd -P`.
- **A source that does not exist fails the boot.** Do not declare a mount
  "just in case"; declare it when the host file is there.
- **A mount that equals or contains `$XDG_CONFIG_HOME/rip-cage/secrets`
  (the CCTOK non-possession bridge's host file, see
  [`docs/reference/auth.md`](../../../docs/reference/auth.md)) is refused
  before any msb call** — remove that mount line rather than narrowing it.
  The same refusal covers the agent-setup rows below.

## The mounts that make a session survive a recreate

Adding an allowlist host recreates the cage. The host mounts of
`~/.claude/projects` and `~/.claude/sessions` are what make the running Claude
session come back rather than vanish with it; the `~/.pi/agent/sessions` line
does the same for pi. **The config owns these lines; rc does not add them.** Delete them and a recreate loses the session
(`rc up` warns, naming the line to restore).

**Fill the two placeholders the template leaves** (ADR-027 D5: the cage gets its
own project's transcripts and memory, never another project's):

- `<HOST_PROJECT_KEY>`: the project's resolved absolute path (`cd <project> &&
  pwd -P`) with every character outside `A-Za-z0-9` (`/`, `.`, space, `_` ...) turned into `-`, the way host Claude and the claude recipe's init hook
  compute it. Claude counts UTF-16 code units, so a character outside the Basic
  Multilingual Plane (an emoji) becomes `--`:
  `perl -CA -le '$_=shift; s/([^\x{0}-\x{FFFF}])|[^A-Za-z0-9]/defined $1 ? "--" : "-"/ge; print' "$(cd <project> && pwd -P)"`
  (an all-ASCII path gives the same with `tr -c 'A-Za-z0-9' '-'`). A key over
  200 characters is shortened by Claude with a hash suffix: copy it from
  `ls ~/.claude/projects` after one host Claude run in the project.
  It appears twice on the projects line (host and guest side). A key that is not this one silently loses host persistence; the claude hook warns at boot naming the expected key.
- `<CAGE-NAME>`: the sessions directory this cage owns,
  `~/.claude/sessions/<cage-name>`; use the config's file name without `.yaml`.
  Two cages must not share one.
- `<PI_PROJECT_KEY>`: pi's name for the project's sessions dir: `--`, the
  resolved project path without its leading `/` and with every `/` turned into
  `-`, then `--` (`printf -- '--%s--\n' "$(cd <project> && pwd -P | cut -c2- | tr / -)"`;
  `ls ~/.pi/agent/sessions` after one host pi run in the project shows it). The
  guest side stays `/home/agent/.pi/agent/sessions/--workspace--`. Delete the
  line for a cage that never runs pi.

`rc up` creates the host directories. *Done when:* the projects line reads
`<absolute home>/.claude/projects/<key>:/home/agent/.claude/projects/<key>` with the
same key on both sides, the sessions line ends in
`/home/agent/.claude/sessions`, the pi line ends in
`/home/agent/.pi/agent/sessions/--workspace--`, and `rc up --dry-run <project>` prints no
"does not mount" warning. Never write the whole `projects`, `sessions` or
`~/.pi/agent/sessions` directory as the host side. Named volumes (`rc-state-*`,
`rc-history-*`, `rc-mise-cache-*`) survive too. The guest's own scratch does not.

Full list and what each one buys:
[`references/mount-set.md`](references/mount-set.md).

## Your Claude taste: the preferences file (optional)

A cage does not read your host `~/.claude/settings.json` (it carries hooks and
permissions that would rewire the cage). Your taste (model, effort, output
style) rides one file you own, the cage copies only the keys on the image's
**allowlist**, and the allowlist is floor: image data at
`/etc/rip-cage/preference-keys`, so a list widened in your own Dockerfile is the
one honoured. Skip this section if you want the cage's defaults.

1. Read the allowlist from the built image into `$KEYS` (docker is the build
   tool, so it is on the host that built the image; use your image tag):

```bash
KEYS="$(mktemp)"
docker run --rm --entrypoint cat "${IMAGE:-rip-cage:latest}" /etc/rip-cage/preference-keys > "$KEYS" \
  && [ -s "$KEYS" ] && echo "allowlist read: $(grep -cv '^[[:space:]]*\(#\|$\)' "$KEYS") key(s)" \
  || echo "could not read the allowlist from the image: build it (rc build) or set IMAGE, then rerun this step"
```

2. Extract only those keys from host settings.json (never print or `cat` that
   file), write the preferences file `0600`, and uncomment the two template
   lines in your cage config — set `CONF` to its real path first, e.g.
   `CONF=~/.config/rip-cage/projects/<cage>.yaml` (output-styles only if the host dir
   exists: msb fails the boot on an absent mount source). Needs `jq`; only
   string, number and boolean values are copied.

<!-- skill-step:preferences -->
```bash
( # subshell: a failure stops this step, not your shell
[ -s "${KEYS:-}" ] || { echo "allowlist is empty or unread: rerun step 1"; exit 1; }
[ -f "${CONF:-}" ] || { echo "set CONF to your cage config file first"; exit 1; }
PREFS="${XDG_CONFIG_HOME:-$HOME/.config}/rip-cage/claude-preferences.json"
if [ -f "$HOME/.claude/settings.json" ]; then
  mkdir -p "$(dirname "$PREFS")"
  _tmp="$(umask 077; mktemp "$PREFS.XXXXXX")"
  jq --argjson k "$(jq -R -n -c '[inputs | gsub("^[ \\t\\r]+|[ \\t\\r]+$"; "") | select(length > 0 and (startswith("#") | not))]' "$KEYS")" \
     'with_entries(select((.key | IN($k[])) and (.value | type | IN("string", "number", "boolean"))))' \
     "$HOME/.claude/settings.json" > "$_tmp" && mv "$_tmp" "$PREFS" && chmod 600 "$PREFS" \
     || { rm -f "$_tmp"; echo "could not extract preferences from host settings.json"; exit 1; }
  STYLES=""
  [ -d "$HOME/.claude/output-styles" ] && STYLES="$(cd "$HOME/.claude/output-styles" && pwd -P)"
  P="$(cd "$(dirname "$PREFS")" && pwd -P)/$(basename "$PREFS")" S="$STYLES" \
    awk '
      /^  # - "<ABSOLUTE_PATH_TO_YOUR_HOME>\/\.config\/rip-cage\/claude-preferences\.json:/ { print "  - \"" ENVIRON["P"] ":/home/agent/.rc-context/claude-preferences.json:ro\""; next }
      /^  # - "<ABSOLUTE_PATH_TO_YOUR_HOME>\/\.claude\/output-styles:/ && ENVIRON["S"] != "" { print "  - \"" ENVIRON["S"] ":/home/agent/.rc-context/output-styles:ro\""; next }
      { print }' "$CONF" > "$CONF.new" && cat "$CONF.new" > "$CONF" && rm -f "$CONF.new"
  echo "preferences file written ($PREFS); output-styles line: $([ -n "$STYLES" ] && echo uncommented || echo left commented)"
else
  echo "no host ~/.claude/settings.json: nothing to project"
fi
)
```

3. A style in `~/.claude/output-styles` that is a **symlink** (dotpi links its
   styles in) is a broken link in the cage unless a row mounts its target.
   `rc up` names that row for every link inside the output-styles row, as it
   does for skills; this step appends what it prints for output-styles. It
   needs `rc` (set `RC` if it is not on `PATH`) and `PROJECT`. Skip it when the
   output-styles line stayed commented: `rc up` then scans nothing there.

<!-- skill-step:preferences-links -->
```bash
( # subshell: a failure stops this step, not your shell
[ -f "${CONF:-}" ] || { echo "set CONF to your cage config file first"; exit 1; }
[ -d "${PROJECT:-}" ] || { echo "set PROJECT to the project directory first"; exit 1; }
ERR="$("${RC:-rc}" up --dry-run --conf "$CONF" "$PROJECT" 2>&1 >/dev/null)" \
  || { echo "rc up --dry-run refused; fix that first:"; echo "$ERR"; exit 1; }
NEW="$(mktemp)"
printf '%s\n' "$ERR" | grep -E '^  - ".*"  # symlink output-styles/' | grep -vF 'outside $HOME' | while IFS= read -r _l; do
  grep -qF -- "${_l%%  # symlink *}" "$CONF" || printf '%s\n' "$_l"
done > "$NEW" || true
awk 'FILENAME == ARGV[1] { a = a $0 "\n"; next } { print } /^mounts:/ && !d { printf "%s", a; d = 1 }' "$NEW" "$CONF" > "$CONF.new" \
  && cat "$CONF.new" > "$CONF" && rm -f "$CONF.new"
echo "output-styles link rows appended: $(wc -l < "$NEW" | tr -d ' ')"
printf '%s\n' "$ERR" | grep -E '# symlink output-styles/' | grep -F 'outside $HOME' | sed 's/^/  not appended (outside $HOME, your call): /' || true
rm -f "$NEW"
)
```

*Done when:* `$PREFS` exists `0600` and holds only allowlisted keys
(`jq 'keys' "$PREFS"` lists names, not values), the preferences line in `$CONF`
is uncommented, the output-styles line is uncommented only if
`~/.claude/output-styles` exists, and `rc up --dry-run <project>` exits 0 with
no `# symlink output-styles/` line in its warnings. Init
logs `Preferences applied:` and `Preferences dropped:` at the next boot; a
`not applied` line names why (allowlist absent or empty, a symlinked or over
64 KiB file). To widen the allowlist, `COPY` your own list over
`/etc/rip-cage/preference-keys` in your Dockerfile (see
[`cage-image`](../cage-image/SKILL.md)); `rc` has no flag for it.

## Your agent setup: skills, commands, agents, CLAUDE.md, pi

A cage has your skills, commands, agents, both `CLAUDE.md` files and pi's
instruction text only because **this file says so**: `rc` adds none of them
([ADR-027](../../../docs/decisions/ADR-027-agent-substrate-projection.md) D5;
rip-cage-1spv). Each is one read-only line at a `/home/agent/.rc-context/<name>`
path that the template carries commented (the block "your agent setup"), and
init links or copies it into place. Delete a line and that piece is off.

Never offered: what the projection-rows list marks `never` (shipped: pi's
`settings.json`, `models.json` and `auth.json`, `~/.claude/projects` and
`~/.claude/sessions`). A row's source must exist: `rc up` refuses a config that
names an absent one, before any msb call.

**Which pieces** is data, not code: the projection-rows list, the first of
`$RC_PROJECTION_ROWS`, `~/.config/rip-cage/projection-rows`, and the copy
shipped beside `rc` (`share/rip-cage/projection-rows`; its header has the
grammar). `rc up` and step 1 both read it. A new tool's piece is an `offer`
line in your copy plus a commented row for it in the config; no `rc` edit.

1. Uncomment the line of every piece the host has a source for. Set `CONF` to
   the config's real path first (and `RC` if `rc` is not on `PATH`: the step
   finds the shipped list beside it). A symlinked source (dotpi's `~/.pi/agent/skills`)
   is written at its **resolved** path, because msb does not follow a host symlink.
   Needs `realpath`. A piece with no host source stays commented. The step
   matches a row whether or not the home placeholder is already filled, and
   reports how many rows it changed.

<!-- skill-step:projections -->
```bash
( # subshell: a failure stops this step, not your shell
[ -f "${CONF:-}" ] || { echo "set CONF to your cage config file first"; exit 1; }
LIST="${RC_PROJECTION_ROWS:-${XDG_CONFIG_HOME:-$HOME/.config}/rip-cage/projection-rows}"
[ -n "${RC_PROJECTION_ROWS:-}" ] || [ -f "$LIST" ] \
  || command -v "${RC:-rc}" >/dev/null || { echo "rc not on PATH: set RC=/path/to/rc"; exit 1; }
[ -n "${RC_PROJECTION_ROWS:-}" ] || [ -f "$LIST" ] \
  || LIST="$(dirname "$(realpath "$(command -v "${RC:-rc}")")")/share/rip-cage/projection-rows"
[ -r "$LIST" ] || { echo "no readable projection-rows list at $LIST"; exit 1; }
MAP="$(mktemp)"; DONE="$(mktemp)"
SECRETS="${XDG_CONFIG_HOME:-$HOME/.config}/rip-cage/secrets"
[ -d "$SECRETS" ] && SECRETS="$(cd "$SECRETS" && pwd -P)"
want() { # NAME KIND(dir|file|any) HOSTPATH: record the row when the host source exists
  case "$2" in dir) [ -d "$3" ] || return 0 ;; file) [ -f "$3" ] || return 0 ;; *) [ -e "$3" ] || return 0 ;; esac
  _real="$(realpath "$3")"
  case "$_real" in "$SECRETS"|"$SECRETS"/*) echo "skipped $1: $3 resolves to $_real, inside the CCTOK secrets dir (never mounted)"; return 0 ;; esac
  printf '%s\t%s\n' "$1" "$_real" >> "$MAP"
}
while read -r _v _n _k _p _x; do
  [ "$_v" = offer ] || continue
  case "$_p" in "~/"*) _p="$HOME/${_p#\~/}" ;; esac
  want "$_n" "$_k" "$_p"
done < <(sed 's/#.*//' "$LIST")
awk -F'\t' -v done="$DONE" '
  FILENAME == ARGV[1] { m[$1] = $2; next }
  /^  # - ".*:\/home\/agent\/\.rc-context\/[^:"]*:ro"$/ {
    g = $0; sub(/^.*:\/home\/agent\/\.rc-context\//, "", g); sub(/:ro"$/, "", g)
    if (g in m) { print "  - \"" m[g] ":/home/agent/.rc-context/" g ":ro\""; print g > done; next }
  }
  { print }' "$MAP" "$CONF" > "$CONF.new" && cat "$CONF.new" > "$CONF" && rm -f "$CONF.new"
echo "pieces uncommented ($(wc -l < "$DONE" | tr -d ' ')): $(paste -sd' ' "$DONE")"
rm -f "$MAP" "$DONE"
)
```

2. A skill, command or agent that is a **symlink** is a broken link in the cage unless a
   row mounts its target, and the row depends on how the link is written
   (an absolute link needs its target at the same path; a relative one at the
   path the guest resolves it to, under `.rc-context`). `rc up` computes that
   line and prints it; this step appends what it prints. It needs `rc` (set `RC`
   if it is not on `PATH`) and the project directory.

<!-- skill-step:symlink-parents -->
```bash
( # subshell: a failure stops this step, not your shell
[ -f "${CONF:-}" ] || { echo "set CONF to your cage config file first"; exit 1; }
[ -d "${PROJECT:-}" ] || { echo "set PROJECT to the project directory first"; exit 1; }
ERR="$("${RC:-rc}" up --dry-run --conf "$CONF" "$PROJECT" 2>&1 >/dev/null)" \
  || { echo "rc up --dry-run refused; fix that first:"; echo "$ERR"; exit 1; }
NEW="$(mktemp)"
printf '%s\n' "$ERR" | grep -E '^  - ".*"  # symlink ' | grep -vF 'outside $HOME' | while IFS= read -r _l; do
  grep -qF -- "${_l%%  # symlink *}" "$CONF" || printf '%s\n' "$_l"
done > "$NEW" || true
awk 'FILENAME == ARGV[1] { a = a $0 "\n"; next } { print } /^mounts:/ && !d { printf "%s", a; d = 1 }' "$NEW" "$CONF" > "$CONF.new" \
  && cat "$CONF.new" > "$CONF" && rm -f "$CONF.new"
echo "symlink rows appended: $(wc -l < "$NEW" | tr -d ' ')"
printf '%s\n' "$ERR" | grep -F 'outside $HOME' | sed 's/^/  not appended (outside $HOME, your call): /' || true
rm -f "$NEW"
)
```

*Done when:* `rc up --dry-run <project>` exits 0 and prints no `declares no row
for` warning and no `host link(s) in a projected dir` warning (a piece you want off
stays a commented line; the warning counts that as your decision). A running
cage keeps the mounts it was created with: run `rc up --replace <project>` to
pick up the rows you added. A link added to `~/.claude/skills` after this config
was written is named at the next `rc up`; rerun step 2.

What `rc up` prints, and step 2 appends, exposes no more than the piece: the
target's parent directory (siblings included) when that parent is its own
tree, the **target alone** when the parent is `$HOME`, a direct child of
`$HOME` (`~/code`), inside `~/.config`, or inside a `narrow` path of the
projection-rows list (shipped: `~/.claude`, `~/.pi`). A target
outside `$HOME` is printed flagged and never appended; mount its parent
yourself or copy the skill in. `rc up` prints **no row** (a `host link(s) no
row can fix` entry, with the reason, is yours to resolve) for a link to a link
(point it at the final target), a path holding `:`, a backslash or a tab, a
target inside the CCTOK secrets dir, inside a `never` path of the list, or in
a hidden repo. Step 1 skips a piece whose resolved source lands inside the
secrets dir, and says so. Links inside every offered piece whose row sources a
directory are scanned, and inside the output-styles row when the config has it.

## The floor you do not write: protected paths

Independent of this file, `rc up` reads a list of path components that must
never reach a cage — credential stores, key directories — and enforces it
before any msb call:
[`share/rip-cage/protected-paths`](../../../share/rip-cage/protected-paths).

Its own header states exactly what each line does (refuse a direct mount,
auto-cover an occurrence inside a mounted tree, abort if the list is
unreadable). Read it there; do not restate it.

**To add a name:** copy the shipped file to
`~/.config/rip-cage/protected-paths` and add a line to your copy. A new
credential store is a line in that file, never an `rc` change.

*Done when:* `rc up --dry-run <project>` completes without a protected-path
refusal, and the name you added appears in your copy.

## Secret covers: masking what the floor does not know about

The protected-paths list covers well-known names. A secret file specific to
this project (`config/local-secrets.toml`, a `.env` the agent has no business
reading) is yours to cover: mount an empty read-only file over it. The cage
sees the name and zero bytes. The file must sit inside a read-write mount:
msb cannot create a file cover inside a read-only mount, and the boot dies.
For a secret inside a read-only mount, add its name to your protected-paths
copy instead: `rc` covers listed files there from inside the cage, before
init. Every cover, either kind, is a visibility default that in-guest root
can undo, not a boundary.

These are belt and braces — declare a cover for a name NOT on the
protected-paths list. The template's mounts block shows the line shape.

## Credentials the cage never holds

A `secrets:` entry binds a credential name to the hosts it may be injected
toward, and **leaves `value:` out**. msb then takes the real value from the
host environment at boot; the guest only ever sees the placeholder
`$` + `MSB_<NAME>` — on disk, in its environment, in `/proc`. Writing a `value:`
here would put the secret in this file, which is the one thing the shape exists
to avoid.

`rc` fills that host variable from
`~/.config/rip-cage/secrets/<NAME>` when that file exists. Otherwise export it
yourself before `rc up`, or msb fails loud naming it.

**Every entry names the one header its tool sends the credential in:**

```yaml
secrets:
  CCTOK:
    allow:
      - "api.anthropic.com"
    substitution:
      headers: true
      header_fields: ["authorization"]
```

Claude Code, OpenAI-style keys (OpenRouter, the OpenAI subscription) and
`gh`/git send `Authorization`; an Anthropic API key goes in `x-api-key`. For any
other tool, measure: point it at a local listener with a fake value and read
which header carries it. **Never leave `header_fields` out or empty:** msb then
swaps the real value into every header toward the host, and a host that echoes
a header back hands the real token to the guest
([secret-posture.md](../../../docs/reference/secret-posture.md#the-header-echo-leak)).

**pi's model credential rides this same shape**; rc never mounts the host's
`~/.pi/agent/auth.json`. OpenRouter (API key) and openai-codex (OpenAI
subscription) are proven, and pi never uses the Anthropic subscription — see
[`recipes/pi-providers.md`](recipes/pi-providers.md).

## Egress: default-deny plus a list you maintain

`network.policy: none` is msb's default-DENY. Only the hosts under
`network.allow` leave the cage, and each entry names its port:
`"<host>:tcp:443"`. A bare host would open every port; `host:443` without the
protocol is rejected at create. The target can be any kind msb's rule grammar
names (`msb create --help`, `--net-rule`): a domain (`github.com`), a suffix
(`*.githubusercontent.com`), an IP or CIDR (`149.154.160.0/20`) for a service
that has no name, or a group (`private`). A config with no `secrets:` entry
also needs `strict: false` under `network:`: msb 0.7.3+ defaults strict on,
and without a bound secret every name in the list fails at the TLS handshake.
The template binds CCTOK, so it needs no line. `rc up` warns on the breaking shape. While
a secret is bound, a non-TLS stream or a bare-IP HTTPS call to an IP allowed
on port 443 connects, then stalls, strict on or off
([`docs/reference/egress.md`](../../../docs/reference/egress.md#strict-hostname-checking-msb-073)).
The same section carries the measured port-80 recipe for a non-TLS, IP-only
protocol under a bound secret: the CIDR allowed on `tcp:80`, and the client
pinned to port 80.

The template's list is the starting set, with each entry's reason beside it.
For which hosts a coding agent actually needs and why, see
[`references/allowlist.md`](references/allowlist.md).

**A denied host is not a bug to design around.** When a cage hits one,
`rc doctor <cage>` prints the exact line to paste. That loop belongs to
cage-ops; this skill owns the file it edits.

## Declaring host tools

Reach for this when the cage needs a host command whose credential
`secrets:` cannot swap on the wire: a protocol that is not HTTP (SSH, a
messaging session, a database wire), a key that signs a request instead of
riding it, or a reply that must hand a key back. The agent calls
`host-tool <tool> <verb> --<slot> <value>`; the host runs the one command line
you declared for that verb, after checking each value against its slot type
([ADR-032](../../../docs/decisions/ADR-032-host-tool-line.md); mechanism in
[`docs/reference/host-tool-line.md`](../../../docs/reference/host-tool-line.md)).
rc names no tool: the command is yours. A worked one is
[`examples/host-tool/`](../../../examples/host-tool/README.md); copy its
[`example.tools.yaml`](../../../examples/host-tool/example.tools.yaml) and edit it.

**Where it lives.** A sibling of the config, never inside it (msb's `--conf`
rejects unknown keys): beside the config file's **real** path, named
`<real-file-stem>.tools.yaml`. For a default config that is a plain file that is
`~/.config/rip-cage/projects/<cage-name>.tools.yaml`; if that config is a
symlink, the declaration sits beside the symlink's target, named by the
target's stem; a `--conf <path>` or `RC_CAGE_CONF` config follows the same
rule. No file means no line. Write each key once; a repeated YAML key silently
keeps the last.

```yaml
tools:
  <tool>:                # [a-z][a-z0-9_-]{0,31}, as are verb and slot names
    verbs:
      <verb>:
        argv: ["/abs/path/to/command", "sub", "--chat", "{chat}", "--limit", "{limit}"]
        slots:
          chat:  {type: string, regex: "^-?[1-9][0-9]*$", allow_dash: true}
          limit: {type: int, min: 1, max: 100, default: 20}
        timeout: 30s     # <n>s or <n>m; a verb that waits on a human declares a long one
        returns_secret: false
```

- **`argv` is an array, executed directly; no shell.** Each `{slot}` is a whole
  element, used once, and fills exactly one argv element whatever it holds.
  `argv[0]` is a literal absolute path to an existing executable file.
- **Slot types.** `string` (`max` bytes, default 4096; `regex`, a full match;
  `allow_dash`; `allow_slash`), `int` (`min`, `max`), `enum` (`values`); each may
  have a `default`. Strings reject control characters. A value starting with `-`
  needs `allow_dash: true` (a negative id); a value that contains `/` or is
  exactly `..` needs `allow_slash: true` (a message that quotes a URL); a value
  that merely contains `..`, such as `a..b`, passes. Leave both off for anything
  a tool would read as an option or a file name.
- **No path slot, and no interpreter plus a free string.** `["/usr/bin/python3",
  "{script}"]` is host code execution however `script` is typed, and so is
  `["/bin/sh", "-c", "{cmd}"]`. A tool that needs a file reads it from a mount;
  a tool that needs a program runs a fixed command, not one the agent names.

**Which literals count as paths.** rc resolves every substring of an `argv`
literal that starts at a `/`, after splitting at each `=`, and refuses the
declaration if one lies inside a directory the cage mounts. A literal that
begins `./` or `~`, or holds a `..` segment, is refused outright. So
`refs/heads/main` and `application/json` pass; `-F/path`, `@/path`, `-I../x` and
`--opt=/path` are read as paths. This is why the example installs its scripts to
`~/.local/share/host-tool-examples` and not into the project: the workspace is a
mount, and a script the cage can rewrite is host code.

**The one instruction that follows.** rc checks the files `argv` names, not the
code they load (a shebang's interpreter, a venv behind an entry point, a sourced
library). Declare tools whose whole install, interpreter, venv and libraries,
lives outside every mount. Keep `~/.local`, the rc checkout and every declared
tool's install out of your mounts. `rc up` also refuses a mount that equals or
contains the projects directory, the state directory root or this config's own
directory, or lies inside the projects or state directory (a mount strictly
inside the config's directory is allowed). Every declared slot must appear in
`argv` exactly once; the loader refuses a slot with no placeholder.

**A tool runs with no terminal and a bare environment.** Its stdin is `/dev/null`. Its
environment is exactly `PATH=/usr/bin:/bin`, `HOME` and `LANG`; its working
directory **and** `HOME` are one fresh, empty directory per call, deleted when the
call ends. A tool therefore sees no dotfiles and keeps nothing between calls,
unless the declaration or a wrapper hands it a fixed path: a gitconfig through
`-c include.path=/abs/path/gitconfig`, a wrapper's inbox, a `HOME` it sets for
itself. **Any such path is authority: keep it out of every mount.** A wrapper that
needs `SSH_AUTH_SOCK` sets it from a fixed path it owns.

**What it cannot declare yet.** A verb over the mounted workspace itself (`git
push` on the project with the host's keys): the workspace is a mount, and a tool
that reads config or hooks from it runs guest-writable code on the host. It waits
for a project that needs one and a ruling on the repo-config cover (ADR-032 D2).

**Replies.** A request and a reply are each capped at 32 KiB on the wire. A tool
that can return more pages: give it an offset or a limit slot, and have the agent
loop. A verb whose reply hands the cage a real secret sets `returns_secret: true`;
`rc doctor` lists it as possession-mode. The preferred shape is the tool writing
the new value where `secrets:` reads it, so the guest keeps its placeholder.

**When an edit takes effect.** Adding or removing the file, and changing a
declared verb, take effect on `rc up` for a stopped cage and on `rc up --replace`
for a running one (a plain `rc up` on a running cage attaches and prints that the
declaration changed). One exception: if the gatekeeper of a **running** cage is
dead, plain `rc up` restarts it from the **current** file and prints no changed
line, so an edit takes effect then without a message. Revoking a verb is the
same two commands. Repairs:
[`cage-ops`](../cage-ops/SKILL.md).

**A line bypasses the allowlist.** A host tool reaches whatever its command
reaches, and `network.allow` never sees it. `rc doctor <cage>` lists the host
tools and states they bypass `network.allow`; say it to the human when you add
one.

*Done when:* `rc up --dry-run <project>` exits 0 with no `host-tool declaration`
error, every path in the file is absolute and outside every mount you declared,
and each verb's `timeout` covers its slowest expected run.

## Many repos: clone, do not mount

A cage that works across many repos mounts none of them: it clones each onto an
agent-owned named volume and pushes back. Follow
[`examples/workbench/`](../../../examples/workbench/README.md) (README plus
`cage.yaml.fragment`). rc hides every git repo inside a read-write mounted
folder; the remedy is to clone it onto your volume.

*Done when:* `rc up --dry-run <project>` exits 0, and in the cage
`ls -ld <VOLUME_PATH>` shows `agent` as owner and
`git clone <https-url> <VOLUME_PATH>/<name>` exits 0.

## A memory tool's store

A cage that runs a memory tool mounts its store as one host folder, read-write,
and names it to the tool under `env:`. Follow
[`examples/memory/`](../../../examples/memory/README.md) (README plus
`cage.yaml.fragment`). Read its host-read warning to the human before you add
the line: a note a cage writes is later read by host agents. Off by default;
add it only when asked.

*Done when:* `rc up --dry-run --conf <file>` exits 0 and the memory mount line
in the file carries no `:ro`.

## What rc adds beyond your file

The one full list, each entry marked floor, mechanic or default, is the section
"What `rc up` adds to the `msb create` argv" in
[`docs/reference/config.md`](../../../docs/reference/config.md#what-rc-up-adds-to-the-msb-create-argv).
Read it; this skill keeps no copy. Everything not on it belongs in your file.

**The device ceiling.** Every mount, named volume, hidden repo and the
host-tool route is one virtiofs device, and libkrun fails the boot past 104 on
Linux x86_64 (ADR-002 D11). `rc up` counts on create and converge and refuses
past it, printing the count. Cut devices by mounting the folder read-only
(`:ro`: not scanned for repos, one device), mounting only the wanted
sub-folders, or cloning onto a volume (next).

**Clone or mount.** Mount one project you want edited on the host as it changes;
clone onto a volume for many repos or a repo the agent owns end to end. The
side-by-side table is
[`examples/workbench/README.md`](../../../examples/workbench/README.md) section 9.

**Opting out of a projection.** Delete its line (or leave it commented):
that piece is off, and nothing else changes. The list above has no `default`
rows left: skills, commands, agents, both `CLAUDE.md` files and the pi pieces
are lines in your file ([above](#your-agent-setup-skills-commands-agents-claudemd-pi)).

*Done when:* `rc up --dry-run <project>` exits 0, and every `-v`, `-e` and
`--label` in its printed `Would run:` line has a row in that list (the dry-run
line omits the `always` labels and `-e RC_MULTIPLEXER`; the list names them).

## Two things never to do

1. **Never edit this file from inside a cage.** It sits outside every cage
   mount on purpose, and `rc` refuses a config that resolves inside a tree that
   same config mounts. An agent inside a cage that wants a host added
   **says so in prose** and waits for the human. It cannot self-grant.
2. **Never invent a key.** This is a native microsandbox config, not an rc
   schema. If a key is not in the template, check the upstream microsandbox
   skill — see below — before assuming it exists.

## microsandbox itself

`rc` is a thin opinionated wrapper; the config format, its keys, and their
semantics are microsandbox's. The maintained skill for msb lives at
`~/code/personal/superradcompany-skills/microsandbox/SKILL.md`, with its
`references/cli-reference.md` alongside. Read it for anything about msb the
template does not answer. **Do not copy it into this repo** — a copy diverges,
which is how the skill this one replaced went stale.

## Recipes

- [`recipes/first-cage.md`](recipes/first-cage.md) — a project with no cage,
  taken to a running one: config → `rc build` → `rc up`. Start here.
- [`recipes/walk-away-cage.md`](recipes/walk-away-cage.md) — a config tuned for
  an agent running unattended for hours.
- [`recipes/multi-account.md`](recipes/multi-account.md) — two cages on one
  host under different accounts, without either seeing the other's credential.
- [`recipes/pi-providers.md`](recipes/pi-providers.md) — in-cage pi on
  OpenRouter or the OpenAI subscription, each credential an msb secret.

## References

- [`references/allowlist.md`](references/allowlist.md) — the default allowlist,
  per-host rationale, and the port-443 rule.
- [`references/mount-set.md`](references/mount-set.md) — the mounts that make a
  session survive a cold recreate, and what a recreate costs.

## Done condition — report this

State all four, each with the command that showed it:

1. **The path you wrote**, and that it is the path `rc up` will read.
2. **`rc up --dry-run <project>` exits 0** and its argv names your config.
3. **Every mount source exists on the host** and contains no symlinked
   component (`cd <src> && pwd -P` equals the path you wrote).
4. **Every `secrets:` entry has no `value:`**, and the matching host variable
   resolves (a file under `~/.config/rip-cage/secrets/`, or an exported var).

If any of the four is not green, say which one and stop — do not start the cage
to find out.

Once the cage is up, add a fifth:

5. **One real prompt works in the fresh cage.** Run the command in
   `examples/claude/README.md`, section "Headless `claude -p` from the host"
   (stdin closed, hooks off, minutes-long bound). rc checks no secret's shape,
   so this is the check that the value is right. A 401 names the token: save a
   fresh value at the secret's file. A timeout or a DNS denial names the
   config: run `rc doctor <cage>` and add the line it prints.

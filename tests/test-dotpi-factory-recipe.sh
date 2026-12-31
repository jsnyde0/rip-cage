#!/usr/bin/env bash
# tests/test-dotpi-factory-recipe.sh -- host-only structure tests for the
# examples/dotpi-factory recipe (rip-cage-8jg5.2; the clock, rip-cage-8jg5.5).
#
# Reads the recipe as it ships: Dockerfile.snippet, boot-fragment.json and
# README.md. Covers the five CLI symlinks into the ro-mounted checkout (no
# dotpi code copied in), the snippet ending on USER agent, the boot fragment
# merging cleanly and declaring the clock as one pacemaker serve daemon and no
# tick loop, the README's config lines
# agreeing with the snippet's state dirs and DOTPI_DIR, and the reach-in facts
# (the secret-placeholder check lives in test-no-verbatim-placeholder.sh,
# which covers examples/). No docker/msb
# needed. The live leg (herdr version, CLIs from host msb exec, a grant row
# surviving rc up --replace) is recorded on the bead's ship-record.
#
# Positive-sentinel discipline: every failure increments FAILURES; script
# exits non-zero if FAILURES > 0.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RECIPE="${REPO_ROOT}/examples/dotpi-factory"
SNIPPET="${RECIPE}/Dockerfile.snippet"
BOOT="${RECIPE}/boot-fragment.json"
README="${RECIPE}/README.md"
HERDR_BOOT="${REPO_ROOT}/examples/herdr/boot-fragment.json"
BASE_BOOT="${REPO_ROOT}/cage/boot/boot.json"
BOOT_MERGE="${REPO_ROOT}/cage/boot/rc-boot-merge"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); echo "FAIL  [$TOTAL] $1 -- ${2:-}"; FAILURES=$((FAILURES + 1)); }

TMPROOT=$(mktemp -d)
cleanup() { rm -rf "$TMPROOT"; }
trap cleanup EXIT

echo "=== test-dotpi-factory-recipe.sh (rip-cage-8jg5.2) ==="

for f in "$SNIPPET" "$BOOT" "$README"; do
  if [[ -f "$f" ]]; then pass "recipe file present: ${f#"${REPO_ROOT}"/}"; else fail "recipe file present" "$f missing"; fi
done

# --- T1: the CLIs are symlinks into ${DOTPI_DIR}/public/tools, all five ------
dotpi_dir=$(sed -n 's/^ARG DOTPI_DIR=//p' "$SNIPPET")
if [[ "$dotpi_dir" == /home/agent/* ]]; then
  pass "T1 DOTPI_DIR defaults under the cage home ($dotpi_dir)"
else
  fail "T1 DOTPI_DIR defaults under the cage home" "got '${dotpi_dir}'"
fi
ln_line=$(grep -E '^RUN for t in .*; do ln -sf "\$\{DOTPI_DIR\}/public/tools/\$\{t\}" "/usr/local/bin/\$\{t\}"' "$SNIPPET")
clis=$(printf '%s\n' "$ln_line" | sed -n 's/^RUN for t in \([^;]*\); do.*/\1/p')
if [[ "$clis" == "grants seat mail dispatch pacemaker" ]]; then
  pass "T1 symlinks exactly grants seat mail dispatch pacemaker into \${DOTPI_DIR}/public/tools"
else
  fail "T1 CLI symlink line" "got '${clis}'"
fi

# --- T2: no dotpi code enters the image -------------------------------------
copies=$(grep -E '^(COPY|ADD) ' "$SNIPPET" | grep -vc '^COPY boot-fragment.json ')
if [[ "$copies" -eq 0 ]]; then
  pass "T2 the snippet copies nothing but its boot fragment"
else
  fail "T2 the snippet copies nothing but its boot fragment" "$copies extra COPY/ADD line(s)"
fi
if grep -qiE 'git clone|curl |wget |pip install|uv (tool |pip )?install|dotpi\.git' "$SNIPPET"; then
  fail "T2 no pre-baked dotpi checkout" "clone/fetch found in snippet"
else
  pass "T2 no pre-baked dotpi checkout"
fi

# --- T3: the snippet ends on USER agent --------------------------------------
last_user=$(grep -E '^USER ' "$SNIPPET" | tail -1)
if [[ "$last_user" == "USER agent" ]]; then pass "T3 snippet ends on USER agent"; else fail "T3 snippet ends on USER agent" "last is '${last_user}'"; fi

# --- T4: the boot fragment merges, declares the clock as ONE serve daemon, and
# carries no tick loop (rip-cage-8jg5.5; root D4, ADR-027 D4)
if jq -e '.daemons | type == "array"' "$BOOT" >/dev/null 2>&1; then
  pass "T4 boot fragment is JSON with a daemons[] seam"
else
  fail "T4 boot fragment is JSON with a daemons[] seam" "jq check failed"
fi
serve_count=$(jq '[.daemons[]? | select(.start | test("pacemaker +serve"))] | length' "$BOOT" 2>/dev/null)
daemon_count=$(jq '.daemons | length' "$BOOT" 2>/dev/null)
if [[ "$serve_count" == 1 && "$daemon_count" == 1 ]]; then
  pass "T4 exactly one daemon, and it runs pacemaker serve"
else
  fail "T4 exactly one daemon, and it runs pacemaker serve" "daemons=${daemon_count} serve=${serve_count}"
fi
if jq -e '.daemons[0] | (.name | length > 0) and (.health | length > 0) and (.start | test("--every +60"))' "$BOOT" >/dev/null 2>&1; then
  pass "T4 the serve daemon has a name, a health check, and ticks every 60s"
else
  fail "T4 the serve daemon has a name, a health check, and ticks every 60s" "$(jq -c '.daemons[0]' "$BOOT" 2>/dev/null)"
fi
# serve exits on TERM, disarm, state-file delete and its lease bound, and
# expects a re-spawn: the recipe opts into init's restart policy (rip-cage-vpxk).
if jq -e '.daemons[0].restart == "always"' "$BOOT" >/dev/null 2>&1; then
  pass "T4 the serve daemon opts into restart: always"
else
  fail "T4 the serve daemon opts into restart: always" "restart=$(jq -c '.daemons[0].restart' "$BOOT" 2>/dev/null)"
fi
if grep -qE 'pacemaker +tick([^s]|$)|while +sleep' <<<"$(jq -r '[.daemons[]?, .multiplexers[]?, .tools[]?] | map(tostring) | join("\n")' "$BOOT")"; then
  fail "T4 no clock loop in the boot fragment" "a tick loop is declared (root D4 / ADR-027 D4)"
else
  pass "T4 no clock loop in the boot fragment"
fi
if grep -qiE 'pacemaker +tick([^s]|$)|while +sleep|until .*sleep|cron|profile\.d' "$SNIPPET"; then
  fail "T4 no clock loop baked by the snippet" "a tick loop, cron or profile.d hook is in the snippet"
else
  pass "T4 no clock loop baked by the snippet"
fi
# The serve daemon derives herdr's socket from the COMPOSED descriptor at
# runtime (brain ruling (iv) on rip-cage-8jg5.5; ADR-027 D4 FIRM: no
# cross-recipe path literal). Run the real start string against a descriptor
# composed from base + herdr + this recipe, with a stub pacemaker on PATH.
if grep -qF 'rip-cage-herdr.sock' "$BOOT" "$SNIPPET"; then
  fail "T4 no herdr socket literal in the recipe's runtime files" "found in boot-fragment.json or Dockerfile.snippet"
else
  pass "T4 no herdr socket literal in the recipe's runtime files"
fi
mkdir -p "${TMPROOT}/stub"
# shellcheck disable=SC2016 # the stub expands these when it runs, not here
printf '#!/bin/sh\necho "SOCK=${HERDR_SOCKET_PATH:-} ARGS=$*"\n' > "${TMPROOT}/stub/pacemaker"
chmod +x "${TMPROOT}/stub/pacemaker"
serve_start=$(jq -r '.daemons[0].start // ""' "$BOOT")
cp "$BASE_BOOT" "${TMPROOT}/composed.json"
RC_BOOT_DESCRIPTOR="${TMPROOT}/composed.json" sh "$BOOT_MERGE" "$HERDR_BOOT" >/dev/null 2>&1
RC_BOOT_DESCRIPTOR="${TMPROOT}/composed.json" sh "$BOOT_MERGE" "$BOOT" >/dev/null 2>&1
# Bounded: a start string that blocks (a tick loop, a wait) must FAIL, not hang
# the suite. No timeout binary on macOS hosts, so perl's alarm -- but the
# repo's one-line `alarm shift; exec @ARGV` kills only bash: a blocking child
# (`sleep 60` in a tick loop) keeps the $(...) pipe open until it exits. So run
# the start string in its own process group and SIGKILL the whole group; exit
# 142 (128+SIGALRM) on the alarm.
run_start_bounded() {
  # shellcheck disable=SC2016 # the perl program is single-quoted on purpose
  env -u HERDR_SOCKET_PATH RC_BOOT_DESCRIPTOR="$1" PATH="${TMPROOT}/stub:${PATH}" \
    perl -e '$t = shift; $p = fork; if (!$p) { setpgrp(0, 0); exec @ARGV; exit 127 }
             $SIG{ALRM} = sub { kill "KILL", -$p; exit 142 }; alarm $t;
             waitpid($p, 0); exit(($? & 127) ? 128 + ($? & 127) : $? >> 8)' \
    10 bash -c "$serve_start" 2>&1
}
composed_out=$(run_start_bounded "${TMPROOT}/composed.json"); composed_rc=$?
if [[ "$composed_rc" -eq 142 ]]; then
  fail "T4 serve start returns within 10s (composed descriptor)" "alarm fired: the start string blocks: ${serve_start}"
fi
composed_sock=$(printf '%s\n' "$composed_out" | sed -n 's/^SOCK=\([^ ]*\) ARGS=.*/\1/p')
if [[ "$composed_sock" == /* ]] && [[ "$composed_out" == *"ARGS=serve --every 60"* ]]; then
  pass "T4 serve start derives an absolute HERDR_SOCKET_PATH from the composed descriptor ($composed_sock) and execs serve --every 60"
else
  fail "T4 serve start derives HERDR_SOCKET_PATH from the composed descriptor" "got '${composed_out}'"
fi
cp "$BASE_BOOT" "${TMPROOT}/bare.json"
bare_out=$(run_start_bounded "${TMPROOT}/bare.json"); bare_rc=$?
if [[ "$bare_rc" -eq 142 ]]; then
  fail "T4 serve start returns within 10s (bare descriptor)" "alarm fired: the start string blocks: ${serve_start}"
fi
if [[ "$bare_out" == *"WARNING: no HERDR_SOCKET_PATH"* && "$bare_out" == *"SOCK= ARGS=serve --every 60"* ]]; then
  pass "T4 without herdr composed, serve start warns and still execs serve"
else
  fail "T4 without herdr composed, serve start warns and still execs serve" "got '${bare_out}'"
fi
cp "$BASE_BOOT" "${TMPROOT}/boot.json"
if RC_BOOT_DESCRIPTOR="${TMPROOT}/boot.json" sh "$BOOT_MERGE" "$BOOT" >/dev/null 2>&1 \
   && jq -e --slurpfile b "$BASE_BOOT" '.tools == $b[0].tools and .multiplexers == $b[0].multiplexers' "${TMPROOT}/boot.json" >/dev/null 2>&1; then
  pass "T4 rc-boot-merge takes the fragment and leaves tools/multiplexers unchanged"
else
  fail "T4 rc-boot-merge takes the fragment" "merge failed or changed tools/multiplexers"
fi

# --- T5: README config lines agree with the snippet --------------------------
# `install -d -o` owns only the folders it is given, so the shared parent is
# named too, and first (rip-cage-h3jt).
state_root=/home/agent/.local/state
want=$(printf '%s\n' "$state_root" "$state_root"/{grants,mail,pacemaker,timer,seat})
made=$(sed -n '/^RUN install -d -o agent -g agent /,/[^\\]$/p' "$SNIPPET" | grep -oE '/home/agent/[^ ]+')
if [[ "$made" == "$want" ]]; then
  pass "T5 snippet creates ~/.local/state, then its grants, mail, pacemaker, timer and seat folders, agent-owned"
else
  fail "T5 snippet creates the agent-owned state dirs, parent first" "got '${made}'"
fi
# Every dotpi volume sits on one of those folders, and each folder has one.
targets=$(grep -A1 -E '^ +- named: "dotpi-' "$README" | sed -n 's/^ *target: //p' | sort)
if [[ -n "$targets" && "$targets" == "$(tail -n +2 <<<"$want" | sort)" ]]; then
  pass "T5 README mounts one named volume at each state dir, and no dotpi volume elsewhere"
else
  fail "T5 README mounts one named volume at each state dir, and no dotpi volume elsewhere" "targets '${targets}'"
fi
# The factory keeps nothing in a home dot-folder of its own: the allowed ones
# are the standard layout's and Claude's.
stray=$(grep -ohE '(~|/home/agent)/\.[A-Za-z0-9_-]+' "$SNIPPET" "$README" "$BOOT" "${RECIPE}/cage-reach" \
  | sed 's|.*/||' | sort -u | grep -vxE '\.(local|config|claude)')
if [[ -z "$stray" ]]; then
  pass "T5 the recipe names no home dot-folder outside the standard layout"
else
  fail "T5 the recipe names no home dot-folder outside the standard layout" "found: ${stray//$'\n'/ }"
fi
for sub in public/tools agent; do
  if grep -qF "\"<DOTPI>/${sub}:<DOTPI_DIR>/${sub}:ro\"" "$README"; then
    pass "T5 README mounts dotpi/${sub} read-only at <DOTPI_DIR>/${sub}"
  else
    fail "T5 README mounts dotpi/${sub} read-only" "line missing"
  fi
done
# rip-cage-5bwq: the trees dotpi's links resolve into. Host skill links point
# into public/skills; two agent/extensions entries link on into public/adapters.
for sub in public/skills public/adapters; do
  if grep -qF "\"<DOTPI>/${sub}:<DOTPI_DIR>/${sub}:ro\"" "$README"; then
    pass "T5 README mounts dotpi/${sub}, a tree dotpi's links resolve into"
  else
    fail "T5 README mounts dotpi/${sub}" "line missing"
  fi
done
if grep -qF 'needs those two trees and nothing else' "$README"; then
  fail "T5 README prose does not call two trees enough" "it still does"
else
  pass "T5 README prose does not call two trees enough"
fi
# shellcheck disable=SC2016 # the backticks are literal markdown, not command substitution
readme_default=$(grep -oE '`/home/agent/[^`]+`, the default' "$README" | sed -E 's/^`([^`]+)`.*/\1/')
if [[ -n "$dotpi_dir" && "$readme_default" == "$dotpi_dir" ]]; then
  pass "T5 README's stated DOTPI_DIR default matches the snippet's ARG"
else
  fail "T5 README's stated DOTPI_DIR default matches the snippet's ARG" "README '${readme_default}' vs snippet '${dotpi_dir}'"
fi
if grep -qE '^ +- "<DOTPI>:' "$README"; then
  fail "T5 README never mounts the whole checkout" "a whole-checkout line is present (rip-cage-dnwv)"
else
  pass "T5 README never mounts the whole checkout"
fi

# --- T5b: README says how to keep the clock off -------------------------------
# Under restart: always (rip-cage-vpxk) init re-spawns serve after it exits, so
# disarm only pauses the clock until the respawn, and keeping it off means
# stopping the supervisor. The README must say all three.
if grep -qF 'restart: always' "$README" \
   && grep -qF 'pacemaker disarm' "$README" && grep -qiE 'until the respawn' "$README" \
   && grep -qiE 'keep the clock off' "$README" \
   && grep -qF '/tmp/rip-cage-daemon-dotpi-pacemaker.supervisor.pid' "$README" \
   && grep -qF 'pacemaker serve --help' "$README"; then
  pass "T5 README: restart: always, disarm pauses until the respawn, keep it off via the supervisor, cites serve --help"
else
  fail "T5 README keep-off instruction" "one of: restart: always / disarm pauses until the respawn / keep the clock off / supervisor pidfile / serve --help is missing"
fi

# --- T6: reach-in facts, socket and log paths derived from the herdr recipe --
herdr_sock=$(jq -r '.multiplexers[0].start' "$HERDR_BOOT" | sed -n 's/^export HERDR_SOCKET_PATH=\([^;]*\);.*/\1/p')
if [[ -n "$herdr_sock" ]] && grep -qF "export HERDR_SOCKET_PATH=${herdr_sock};" "$README"; then
  pass "T6 README exports the herdr recipe's socket path ($herdr_sock)"
else
  fail "T6 README exports the herdr recipe's socket path" "herdr='${herdr_sock}'"
fi
herdr_log=$(jq -r '.multiplexers[0].start' "$HERDR_BOOT" | sed -n 's/.*herdr server > \([^ ]*\) 2>&1.*/\1/p')
if [[ -n "$herdr_log" ]] && grep -qF "\`${herdr_log}\`" "$README"; then
  pass "T6 README names the herdr recipe's server log path ($herdr_log)"
else
  fail "T6 README names the herdr recipe's server log path" "herdr='${herdr_log}'"
fi
if grep -qE "msb exec <cage> -- bash -lc '.*' < /dev/null" "$README"; then
  pass "T6 README closes stdin on host-side msb exec"
else
  fail "T6 README closes stdin on host-side msb exec" "no '< /dev/null' reach-in example"
fi

echo ""
echo "=== ${TOTAL} checks, ${FAILURES} failed ==="
[[ "$FAILURES" -eq 0 ]]

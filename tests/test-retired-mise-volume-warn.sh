#!/usr/bin/env bash
# rip-cage-p4ss.13: a cage config that still mounts the retired SHARED
# rc-mise-cache volume (no cage-name suffix) makes `rc up --dry-run` and
# `rc doctor` print a warning naming the rename; a per-cage name prints none.
# Runs the REAL rc behind the fake runtime; no cage, no docker, no msb.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
command -v yq >/dev/null 2>&1 || { echo "SKIP: yq not on PATH"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
# shellcheck source=tests/_fake-runtime-lib.sh
source "${SCRIPT_DIR}/_fake-runtime-lib.sh"

T=$(mktemp -d /tmp/rc-t-misewarn-XXXXXX) || { echo "FAIL: cannot create a temp dir"; exit 1; }
T=$(cd "$T" && pwd -P) || exit 1
LOG="${T}/calls.log"; : > "$LOG"
FAKE_BIN=$(fake_runtime_bin "$LOG")
trap 'rm -rf "$T" "$FAKE_BIN"' EXIT
export HOME="${T}/home" XDG_CONFIG_HOME="${T}/home/.config" XDG_STATE_HOME="${T}/home/.local/state"
export PATH="${FAKE_BIN}:${PATH}"
unset RC_STATE_DIR RC_PYTHON3 RC_CAGE_CONF
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$T/ws" "$T/conf" "$T/cwd"

mk_conf() { # FILE VOLNAME [comment]
  {
    printf 'image: rip-cage:latest\nworkdir: /workspace\nmounts:\n  - "%s/ws:/workspace"\n' "$T"
    printf '  - "%s/.claude/projects:/home/agent/.claude/projects"\n  - "%s/.claude/sessions:/home/agent/.claude/sessions"\n' "$HOME" "$HOME"
    if [[ "${3:-}" == comment ]]; then
      printf '  # - named: "%s"\n' "$2"
    else
      printf '  - named: "%s"\n    target: /home/agent/.local/share/mise\n    create: ensure-exists\n' "$2"
    fi
    printf 'network:\n  policy: none\n  strict: false\n  allow:\n    - "api.anthropic.com:tcp:443"\n'
  } > "$1"
}

OUT=''
up_dry() { OUT=$(cd "$T/cwd" && "$RC" up --dry-run --conf "$1" "$T/ws" 2>&1); }
doctor_of() { # CONF
  jq -n --arg ws "$T/ws" --arg conf "$1" \
    '{status: "Stopped", updated_at: "2026-01-01T00:00:00Z", config: {labels: {"rc.source.path": $ws, "rc.cage-conf": $conf}, mounts: [{host: $ws}]}}' > "$T/inspect.json"
  OUT=$(cd "$T" && FAKE_MSB_INSPECT_FILE="$T/inspect.json" "$RC" doctor cagea 2>&1)
}

mk_conf "$T/conf/shared.yaml" rc-mise-cache
mk_conf "$T/conf/percage.yaml" rc-mise-cache-cagea
mk_conf "$T/conf/commented.yaml" rc-mise-cache comment

want='retired shared volume'
for surface in up doctor; do
  if [[ "$surface" == up ]]; then up_dry "$T/conf/shared.yaml"; else doctor_of "$T/conf/shared.yaml"; fi
  if [[ "$OUT" == *"$want"* && "$OUT" == *"rc-mise-cache-<cage-name>"* ]]; then
    pass "$surface: shared rc-mise-cache warns, naming the rename"
  else
    fail "$surface: no warning for shared rc-mise-cache: ${OUT}"
  fi
  for ok in percage commented; do
    if [[ "$surface" == up ]]; then up_dry "$T/conf/$ok.yaml"; else doctor_of "$T/conf/$ok.yaml"; fi
    if [[ "$OUT" != *"$want"* ]]; then pass "$surface: $ok config prints no warning"; else fail "$surface: $ok config warned: ${OUT}"; fi
  done
done

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All tests passed."; else echo "${FAILURES} test(s) failed."; exit 1; fi

#!/usr/bin/env bash
# tests/test-multiplexer-session-name.sh -- HOST-ONLY producer test for the
# shared session variable (rip-cage-n7kw.4, ADR-027 D3 "Evolved in place
# 2026-12-09"): each multiplexer recipe makes RC_SESSION_NAME visible in the
# sessions it starts, through the recipe's OWN start path. Setting the variable
# by hand would prove only the consumer half (tests/test-claude-session-name.sh).
#
# tmux  : the recipe's start / attach / new_session hook strings, read out of
#         examples/tmux/boot-fragment.json and run with `sh -c` (as init does)
#         against a private tmux server; a process in each created session's
#         pane prints the variable. Paths /etc/rip-cage/tmux.conf and /workspace
#         are rewritten to scratch paths; nothing else in the string changes.
# herdr : the recipe's Dockerfile.snippet install lines (COPY + the RUN that
#         appends to /etc/zsh/zshenv) are run against scratch paths, then a zsh
#         with herdr's own HERDR_SESSION (what herdr exports in a named
#         session's panes) -- interactive-shell-free `zsh -c`, the
#         non-interactive launch path -- prints the variable.
#         M7 drives a real scratch herdr server with the start hook's own export.
#
# Cases: M1-M3 tmux hooks, M4 hand-made tmux session (later panes), M5-M6 herdr named-session override, M7 herdr start hook (real server).
# Skips (exit 0, visible) when tmux / zsh is absent.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
TMUX_DIR="${REPO_ROOT}/examples/tmux"
HERDR_DIR="${REPO_ROOT}/examples/herdr"

FAILURES=0
TOTAL=0
pass() { TOTAL=$((TOTAL + 1)); echo "PASS  [$TOTAL] $1"; }
fail() { TOTAL=$((TOTAL + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL  [$TOTAL] $1${2:+ -- $2}"; }

echo "=== test-multiplexer-session-name.sh ==="

WORK=$(mktemp -d "${TMPDIR:-/tmp}/rc-n7kw4m-XXXXXX")
export TMUX_TMPDIR="$WORK/tmuxsock"
mkdir -p "$TMUX_TMPDIR" "$WORK/ws"
cleanup() { tmux kill-server >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

# ---------------------------------------------------------------------------
# tmux
# ---------------------------------------------------------------------------
if ! command -v tmux >/dev/null 2>&1; then
  echo "SKIP: tmux not installed -- tmux cases not run"
else
  unset TMUX
  hook() { jq -r ".multiplexers[0].$1" "${TMUX_DIR}/boot-fragment.json" | sed "s#/etc/rip-cage/tmux.conf#${TMUX_DIR}/tmux.conf#g; s#/workspace#${WORK}/ws#g"; }

  # probe <session> <target-suffix>: a shell in the pane writes its variable to a file.
  probe() {
    local sess="$1" tgt="$2" out="$WORK/probe-${1}-${3:-0}"
    rm -f "$out"
    tmux send-keys -t "${sess}${tgt}" "printf '%s' \"\$RC_SESSION_NAME\" > '$out'" Enter
    local _try
    for _try in $(seq 1 40); do [[ -s "$out" ]] && break; sleep 0.1; done
    cat "$out" 2>/dev/null || printf 'NO-OUTPUT'
  }

  export SHELL=/bin/sh
  # M1 start hook -> session rip-cage
  sh -c "$(hook start)" >/dev/null 2>&1
  got=$(probe rip-cage "")
  if [[ "$got" == "rip-cage" ]]; then pass "M1 tmux start hook: a pane of the session it started sees RC_SESSION_NAME=rip-cage"
  else fail "M1 start hook session lacks RC_SESSION_NAME" "got: $got"; fi

  # M2 attach hook (creates the session when absent; the attach itself has no tty here)
  sh -c "$(hook attach)" sh work2 >/dev/null 2>&1 || true
  got=$(probe work2 "")
  if [[ "$got" == "work2" ]]; then pass "M2 tmux attach hook: the session it created sees RC_SESSION_NAME=work2"
  else fail "M2 attach hook session lacks RC_SESSION_NAME" "got: $got"; fi

  # M3 new_session hook -> rip-cage-2
  sh -c "$(hook new_session)" >/dev/null 2>&1 || true
  got=$(probe rip-cage-2 "")
  if [[ "$got" == "rip-cage-2" ]]; then pass "M3 tmux new_session hook: the session it created sees RC_SESSION_NAME=rip-cage-2"
  else fail "M3 new_session hook session lacks RC_SESSION_NAME" "got: $got"; fi

  # M3b a second window of a recipe-started session inherits it
  tmux new-window -t rip-cage -c "$WORK/ws" 2>/dev/null
  got=$(probe rip-cage ":1" w)
  if [[ "$got" == "rip-cage" ]]; then pass "M3b a new window in a recipe-started session also sees it"
  else fail "M3b new window lacks RC_SESSION_NAME" "got: $got"; fi

  # M4 a session made by hand (not by a recipe hook): later panes get it via tmux.conf
  tmux new-session -d -s hand -c "$WORK/ws"
  tmux new-window -t hand -c "$WORK/ws"
  got=$(probe hand ":1" h)
  if [[ "$got" == "hand" ]]; then pass "M4 hand-made session: a later pane sees RC_SESSION_NAME=hand (tmux.conf hook)"
  else fail "M4 hand-made session's later pane lacks RC_SESSION_NAME" "got: $got"; fi
  tmux kill-server >/dev/null 2>&1 || true
fi

# ---------------------------------------------------------------------------
# herdr
# ---------------------------------------------------------------------------
if ! command -v zsh >/dev/null 2>&1; then
  echo "SKIP: zsh not installed -- herdr cases not run"
else
  # M5 the snippet's install lines, run against scratch paths
  mkdir -p "$WORK/etc/rip-cage" "$WORK/etc/zsh"
  SNIP="${HERDR_DIR}/Dockerfile.snippet"
  copy_line=$(grep -E '^COPY session-name\.zsh ' "$SNIP" | head -1)
  # RUN is a backslash-continued block: join it, strip "RUN ", split on &&.
  run_block=$(awk '/^RUN chmod 0644 \/etc\/rip-cage\/herdr-session-name\.zsh/{f=1} f{print} f&&!/\\$/{exit}' "$SNIP" | sed 's/\\$//' | tr -d '\n' | sed 's/^RUN //')
  if [[ -z "$copy_line" || -z "$run_block" ]]; then
    fail "M5 herdr snippet has no session-name COPY/RUN install lines" "copy='$copy_line' run='$run_block'"
  else
    # shellcheck disable=SC2001
    rewritten=$(printf '%s' "$run_block" | sed "s#/etc/rip-cage/#${WORK}/etc/rip-cage/#g; s#/etc/zsh/#${WORK}/etc/zsh/#g")
    cp "${HERDR_DIR}/session-name.zsh" "$WORK/etc/rip-cage/herdr-session-name.zsh"
    sh -c "$rewritten"
    # M5a a named herdr session: HERDR_SESSION in, RC_SESSION_NAME out, through the installed zshenv
    got=$(env -i PATH="$PATH" HERDR_SESSION=alpha zsh -c ". '$WORK/etc/zsh/zshenv'; printf %s \"\$RC_SESSION_NAME\"" 2>&1)
    if [[ "$got" == "alpha" ]]; then pass "M5a herdr: the zshenv the snippet installs turns HERDR_SESSION=alpha into RC_SESSION_NAME=alpha in a non-interactive zsh -c"
    else fail "M5a herdr zshenv did not export RC_SESSION_NAME" "got: $got"; fi
    # M5b default (unnamed) session: the server's inherited value is left alone
    got=$(env -i PATH="$PATH" RC_SESSION_NAME=default zsh -c ". '$WORK/etc/zsh/zshenv'; printf %s \"\$RC_SESSION_NAME\"" 2>&1)
    if [[ "$got" == "default" ]]; then pass "M5b herdr: no HERDR_SESSION leaves the inherited RC_SESSION_NAME=default alone"
    else fail "M5b inherited RC_SESSION_NAME changed without HERDR_SESSION" "got: $got"; fi
    # M5c a named session's HERDR_SESSION overrides the server's inherited default
    got=$(env -i PATH="$PATH" HERDR_SESSION=alpha RC_SESSION_NAME=default zsh -c ". '$WORK/etc/zsh/zshenv'; printf %s \"\$RC_SESSION_NAME\"" 2>&1)
    if [[ "$got" == "alpha" ]]; then pass "M5c herdr: HERDR_SESSION=alpha overrides the inherited RC_SESSION_NAME=default"
    else fail "M5c HERDR_SESSION did not override the inherited default" "got: $got"; fi
  fi

  # M7 the recipe's own start path: the hook string carries an RC_SESSION_NAME export;
  # a real scratch herdr server started with exactly that export has panes that see it.
  # (The recipe's server has no --session, so its panes carry no HERDR_SESSION.)
  # Isolation per mem scratch-herdr-needs-xdg-config-home-isolated: HOME, all XDG_*
  # and the socket are scratch paths; the server is stopped by its PID.
  if ! command -v herdr >/dev/null 2>&1; then
    echo "SKIP: herdr not installed -- M7 not run"
  else
    start_hook=$(jq -r '.multiplexers[0].start' "${HERDR_DIR}/boot-fragment.json")
    export_stmt=$(printf '%s' "$start_hook" | grep -oE 'export RC_SESSION_NAME=[A-Za-z0-9._-]+' | head -1)
    pre=${start_hook%%herdr server*}
    if [[ -z "$export_stmt" ]]; then
      fail "M7 herdr start hook exports no RC_SESSION_NAME"
    elif [[ "$pre" != *"$export_stmt"* ]]; then
      fail "M7 RC_SESSION_NAME export is not before 'herdr server' in the start hook"
    else
      H="$WORK/herdr"; mkdir -p "$H/home" "$H/c" "$H/d" "$H/s" "$H/ca" "$H/r"; chmod 700 "$H/r"
      hx=(env -i PATH="$PATH" HOME="$H/home" XDG_CONFIG_HOME="$H/c" XDG_DATA_HOME="$H/d" XDG_STATE_HOME="$H/s" XDG_CACHE_HOME="$H/ca" XDG_RUNTIME_DIR="$H/r" HERDR_SOCKET_PATH="$H/herdr.sock" SHELL=/bin/sh)
      # run the hook's own export statement, then the server with that environment
      ( eval "$export_stmt"; exec "${hx[@]}" RC_SESSION_NAME="$RC_SESSION_NAME" herdr server ) >"$H/server.log" 2>&1 &
      HPID=$!
      for _ in $(seq 1 50); do "${hx[@]}" herdr workspace list >/dev/null 2>&1 && break; sleep 0.2; done
      if [[ "$("${hx[@]}" herdr workspace list 2>/dev/null | jq -r '.result.workspaces|length' 2>/dev/null)" != "0" ]]; then
        fail "M7 scratch herdr is not isolated or did not start (workspace list not empty) -- not driving it"
      else
        "${hx[@]}" herdr workspace create --cwd "$WORK/ws" >/dev/null 2>&1
        pane=$("${hx[@]}" herdr pane list 2>/dev/null | jq -r '.result.panes[0].pane_id' 2>/dev/null)
      # shellcheck disable=SC2016  # expands in the herdr pane, not here
        "${hx[@]}" herdr pane run "$pane" 'echo "M7[$RC_SESSION_NAME]"' >/dev/null 2>&1
        got=""
        for _ in $(seq 1 40); do
          got=$("${hx[@]}" herdr pane read "$pane" --lines 5 2>/dev/null | grep -o '^M7\[[^]]*\]' | head -1)
          [[ -n "$got" ]] && break; sleep 0.2
        done
        want="M7[${export_stmt#export RC_SESSION_NAME=}]"
        if [[ "$got" == "$want" ]]; then pass "M7 herdr: a pane of a server started with the start hook's own export sees RC_SESSION_NAME (${got})"
        else fail "M7 pane of the recipe-started herdr server lacks the hook's RC_SESSION_NAME" "got: '$got' want: '$want'"; fi
      fi
      kill "$HPID" 2>/dev/null; wait "$HPID" 2>/dev/null
    fi
  fi

  # M6 the herdr multiplexer entry (start/attach) is untouched by this, so the herdr-pi twin still holds
  if python3 - "${HERDR_DIR}/boot-fragment.json" "${REPO_ROOT}/examples/herdr-pi/boot-fragment.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))["multiplexers"][0]
b = json.load(open(sys.argv[2]))["multiplexers"][0]
sys.exit(0 if a == b else 1)
PY
  then pass "M6 herdr and herdr-pi multiplexer entries still equal (herdr-pi gets the variable via herdr's snippet)"
  else fail "M6 herdr / herdr-pi multiplexer entries differ"; fi
fi

echo ""
echo "=== test-multiplexer-session-name.sh complete: $((TOTAL - FAILURES))/$TOTAL passed ==="
exit "$FAILURES"

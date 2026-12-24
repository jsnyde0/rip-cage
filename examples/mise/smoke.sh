#!/usr/bin/env bash
# smoke.sh -- the mise recipe's in-cage checks, run by `rc test` through
# run-recipe-smokes.sh. Exit 0 = pass.
set -uo pipefail
PASS=0
FAIL=0
# `rc test --output json` parses only this `PASS  [n] name — detail` shape.
ok()  { PASS=$((PASS + 1)); echo "PASS  [$((PASS + FAIL))] mise: $*"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL  [$((PASS + FAIL))] mise: $*"; }

if v=$(/usr/local/bin/mise --version 2>/dev/null) && [[ -n "$v" ]]; then ok "binary runs — ${v%%$'\n'*}"
else bad "/usr/local/bin/mise does not run"; fi

# Wider than /workspace, mise would run config, hooks included, from outside the project.
if [[ "${MISE_TRUSTED_CONFIG_PATHS:-}" == "/workspace" ]]; then ok "trusted config path is /workspace"
else bad "MISE_TRUSTED_CONFIG_PATHS is '${MISE_TRUSTED_CONFIG_PATHS:-<unset>}', expected /workspace"; fi

if [[ -w /home/agent/.local/share/mise ]]; then ok "agent can write the cache dir"
else bad "/home/agent/.local/share/mise is missing or not writable by $(id -un)"; fi

if grep -q idiomatic_version_file_enable_tools /home/agent/.config/mise/config.toml 2>/dev/null; then ok "version-file detection is on"
else bad "/home/agent/.config/mise/config.toml does not enable version-file detection"; fi

# shellcheck disable=SC2016  # expanded by the inner zsh
if [[ "$(zsh -ic 'echo "shell=${MISE_SHELL:-}"' 2>/dev/null)" == *"shell=zsh"* ]]; then ok "active in an interactive zsh"
else bad "not active in an interactive zsh"; fi

echo "=== smoke summary: ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]

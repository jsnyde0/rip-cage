# Sourced from /etc/zsh/zprofile, so by login shells only: a herdr pane is one
# (as-agent execs `-zsh`); `rc up`'s plain shell and `zsh -c` are not. as-agent
# clears the environment and starts in agent's home, so the pane's session name
# (ADR-027 D3) and project directory are set here.
export RC_SESSION_NAME="${RC_SESSION_NAME:-default}"
if [[ "$PWD" == "$HOME" && -d /workspace ]]; then
  cd /workspace
fi

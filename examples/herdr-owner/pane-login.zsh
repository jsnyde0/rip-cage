# Sourced from /etc/zsh/zprofile, so by login shells only: a herdr pane is one
# (as-agent execs `-zsh`); `rc up`'s plain shell and `zsh -c` are not. as-agent
# clears the environment, so the pane's session name (ADR-027 D3) is set here.
# It keeps herdr's directory for the pane when agent can enter it, else starts in
# agent's home; a pane that lands in home is moved to the project directory.
export RC_SESSION_NAME="${RC_SESSION_NAME:-default}"
if [[ "$PWD" == "$HOME" && -d /workspace ]]; then
  cd /workspace
fi

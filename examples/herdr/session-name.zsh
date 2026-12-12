# RC_SESSION_NAME for herdr panes (rip-cage-n7kw.4, ADR-027 D3 evolved 2026-12-09).
# Tools that isolate per session (the claude recipe's wrapper) read RC_SESSION_NAME.
# The recipe's start hook exports RC_SESSION_NAME=default before `herdr server`, so
# panes of the unnamed session inherit `default`. herdr exports HERDR_SESSION in the
# panes of a named session (`herdr --session <name>`); this snippet, sourced from
# /etc/zsh/zshenv, lets that name override the inherited value in every zsh a pane
# runs, interactive or a non-interactive `zsh -c`.
if [[ -n "${HERDR_SESSION:-}" ]]; then
  export RC_SESSION_NAME="$HERDR_SESSION"
fi

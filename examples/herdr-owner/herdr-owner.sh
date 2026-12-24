#!/bin/sh
# herdr-owner [herdr args...]: herdr with this recipe's fixed environment, for
# the declared user `owner` only. The start hook, the attach hook and a host-side
# `msb exec -u owner` all go through it, because `herdr` starts a server when
# none answers, and a server without this environment would open panes as the owner.
#
# PATH names no directory, so herdr cannot start `git`: it would run as the
# owner on the agent's repo, where git's own ownership check is the only guard
# and a `trust_repository` request switches it off. as-agent gives each pane
# its own. SHELL repeats the config's default_shell, so an unreadable config
# still opens panes as agent.
if [ "$(/usr/bin/id -un)" != owner ]; then
  echo "herdr-owner: only the user 'owner' may drive this cage's herdr; its socket is closed to agents." >&2
  exit 1
fi
exec /usr/bin/env -i \
  HOME=/home/owner USER=owner LOGNAME=owner \
  TMPDIR=/home/owner/.rip-cage-run \
  PATH=/nonexistent \
  SHELL=/usr/local/lib/rip-cage/as-agent \
  TERM="${TERM:-xterm-256color}" LANG="${LANG:-C.UTF-8}" \
  HERDR_SOCKET_PATH=/home/owner/.rip-cage-run/herdr.sock \
  HERDR_CONFIG_PATH=/etc/rip-cage/herdr-owner/config.toml \
  HERDR_STARTUP_CWD=/workspace \
  /usr/local/bin/herdr "$@"

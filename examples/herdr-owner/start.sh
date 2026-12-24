#!/bin/sh
# The herdr-owner start hook: rc up runs it as `owner`, after init, on every
# create and resume. It returns once herdr answers and saved panes are back.
run=/home/owner/.rip-cage-run
if ! [ -x /workspace ]; then
  echo "[rip-cage] WARNING: user 'owner' cannot enter /workspace, so herdr cannot open panes there. On the host: chmod o+x <project dir>, then msb stop <cage> and rc up" >&2
fi
/usr/local/bin/herdr-owner server > "$run/herdr.log" 2>&1 &
n=0
until /usr/local/bin/herdr-owner workspace list > /dev/null 2>&1; do
  n=$((n + 1))
  if [ "$n" -ge 50 ]; then
    echo "[rip-cage] ERROR: herdr did not answer within 10s; last lines of $run/herdr.log:" >&2
    /usr/bin/tail -n 5 "$run/herdr.log" >&2
    exit 1
  fi
  /usr/bin/sleep 0.2
done
echo "[rip-cage] herdr server running as $(/usr/bin/id -un)"
# herdr restores saved panes on a client attach, not on server start.
if ! /usr/bin/python3 -I /usr/local/bin/herdr-scripted-attach.py --wait-seconds 15 --client /usr/local/bin/herdr-owner \
    > "$run/herdr-scripted-attach.log" 2>&1; then
  echo "[rip-cage] WARNING: herdr scripted attach failed; saved panes may not be back (see $run/herdr-scripted-attach.log)" >&2
fi

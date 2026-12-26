#!/usr/bin/env bash
# tests/_fake-runtime-lib.sh -- fake `docker` + `msb` for host-tier `rc up`
# calls (rip-cage-47gy).
#
# `rc up` runs check_docker (`docker info`) and check_msb (`msb --version`)
# before cmd_up, and cmd_up reads both image stores before its --dry-run exit.
# A host-tier test that reaches `rc up` with the REAL binaries on PATH depends
# on this host's docker and msb, and on 2026-09-28 such a run rewrote msb's
# rip-cage:latest. A host-tier `rc up` call runs behind these fakes instead.
#
# fake_runtime_bin [CALL_LOG]
#   Create a temp dir holding `docker` and `msb` executables that exit 0 with
#   empty output for every verb but `msb --version`, so both preflights pass, every cage probe
#   reads absent, and the image reads not-current (its version label comes
#   back empty), which sends rc up down the "Would pull" branch. When CALL_LOG
#   is given, each call is appended to it as "docker <args>" / "msb <args>".
#   Echoes the dir; the caller prepends it to PATH for the rc call (or the
#   whole file) and removes it when done.
#
#   `msb --version` answers "msb $FAKE_MSB_VERSION", read at call time, so a
#   case can put the fake below or above rc's msb floor (rip-cage-mssj). Unset,
#   it answers at the floor, so every other case passes check_msb_floor.
#
#   `msb inspect NAME --format json` prints the file $FAKE_MSB_INSPECT_FILE
#   names when it is set, read at call time (rip-cage-jdl2.3.2); unset, it
#   prints nothing, as before. Point it at JSON carrying status, config.labels
#   and config.mounts[].host to stand up an existing cage. start, stop and
#   create only record; `msb remove` also drops "<file>.removed" beside it,
#   after which inspect prints nothing again (the cage is gone). A case that
#   reuses the file removes the marker first. `msb image list --format json`
#   likewise prints $FAKE_MSB_IMAGE_LIST_FILE when set, so a stopped cage can
#   pass the resume image-drift guard (an image entry whose digest equals the
#   inspect JSON's config.manifest_digest).
#   `msb image inspect IMAGE --format json` prints $FAKE_MSB_IMAGE_INSPECT_FILE
#   when set (rip-cage-sygz.4), so a case can give msb's cached image a
#   config.labels version.
#   `msb run ... IMAGE -- /etc/rip-cage/boot.json` (rc reading the boot
#   descriptor from msb's copy, rip-cage-hzod) prints
#   $FAKE_MSB_BOOT_DESCRIPTOR_FILE and exits 0 when that file exists; otherwise
#   it prints nothing and exits 1, as an image without the file would.
#   `msb exec CAGE -- cat /etc/rip-cage/boot.json` (attach reading the running
#   cage's copy) prints the same file when it exists; otherwise it falls
#   through to the default empty exit 0, as before.
#
# A case that needs a specific answer from docker or msb (an image present, a
# drift state) writes its own fixture -- see tests/test-up-dry-run-pure.sh.

fake_runtime_bin() {
  local _log="${1:-/dev/null}" _bin _tool
  _bin=$(mktemp -d "${TMPDIR:-/tmp}/rc-fake-runtime.XXXXXX")
  for _tool in docker msb; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> %q\n' "$_tool" "$_log" > "${_bin}/${_tool}"
    chmod +x "${_bin}/${_tool}"
  done
  # shellcheck disable=SC2016,SC2129  # SC2016: expanded by the fake at call time; SC2129: each append carries its own comment, a { } group would bury them
  printf '[[ "${1:-}" == "--version" ]] && echo "msb ${FAKE_MSB_VERSION:-0.8.5}"\n' >> "${_bin}/msb"
  # shellcheck disable=SC2016  # expanded by the fake at call time
  # `msb remove` marks the inspect file consumed ("<file>.removed"), so after a
  # converge's remove the cage reads absent and the recursive create is reached.
  printf '[[ "${1:-}" == "remove" && -n "${FAKE_MSB_INSPECT_FILE:-}" ]] && : > "${FAKE_MSB_INSPECT_FILE}.removed"\n' >> "${_bin}/msb"
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf '[[ "${1:-}" == "inspect" && -n "${FAKE_MSB_INSPECT_FILE:-}" && ! -e "${FAKE_MSB_INSPECT_FILE}.removed" ]] && cat "${FAKE_MSB_INSPECT_FILE}"\n' >> "${_bin}/msb"
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf '[[ "${1:-}" == "image" && "${2:-}" == "list" && -n "${FAKE_MSB_IMAGE_LIST_FILE:-}" ]] && cat "${FAKE_MSB_IMAGE_LIST_FILE}"\n' >> "${_bin}/msb"
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf '[[ "${1:-}" == "image" && "${2:-}" == "inspect" && -n "${FAKE_MSB_IMAGE_INSPECT_FILE:-}" && -e "${FAKE_MSB_IMAGE_INSPECT_FILE}" ]] && { cat "${FAKE_MSB_IMAGE_INSPECT_FILE}"; exit 0; }\n' >> "${_bin}/msb"
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf 'if [[ "${1:-}" == "run" && "${!#}" == /etc/rip-cage/boot.json ]]; then [[ -n "${FAKE_MSB_BOOT_DESCRIPTOR_FILE:-}" && -e "${FAKE_MSB_BOOT_DESCRIPTOR_FILE}" ]] && { cat "${FAKE_MSB_BOOT_DESCRIPTOR_FILE}"; exit 0; }; exit 1; fi\n' >> "${_bin}/msb"
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf '[[ "${1:-}" == "exec" && "${!#}" == /etc/rip-cage/boot.json && -n "${FAKE_MSB_BOOT_DESCRIPTOR_FILE:-}" && -e "${FAKE_MSB_BOOT_DESCRIPTOR_FILE}" ]] && { cat "${FAKE_MSB_BOOT_DESCRIPTOR_FILE}"; exit 0; }\n' >> "${_bin}/msb"
  # Lifecycle behaviours (rip-cage-jdl2.3.3), all read at call time, all unset =
  # exit 0 as before:
  #   FAKE_MSB_INIT_EXIT      exit code of `msb exec ... init-rip-cage.sh`
  #   FAKE_MSB_ATTACH_EXIT    exit code of the interactive `msb exec -t ...`
  #   FAKE_MSB_ATTACH_SLEEP   seconds that attach sleeps before it exits
  #   FAKE_MSB_ATTACH_STARTED_FILE  written when the attach begins: the pid of
  #                           the process that called msb (rc itself)
  #   FAKE_MSB_CREATE_EXIT    exit code of `msb create`
  #   FAKE_MSB_CREATE_STDERR  text `msb create` prints on stderr before it exits
  #   FAKE_MSB_PULL_EXIT      exit code of `msb pull` (rip-cage-dgwm)
  #   FAKE_MSB_IMAGE_PULL_FAILS  how many `msb image pull` calls fail before one
  #                           succeeds, counted in CALL_LOG (rip-cage-am8h);
  #                           each failure prints FAKE_MSB_IMAGE_PULL_STDERR
  #   FAKE_MSB_IMAGE_SAVE_EXIT  exit code of `msb image save` (rip-cage-50fg)
  #   FAKE_MSB_LOAD_EXIT      exit code of `msb load` (rip-cage-am8h)
  #   FAKE_MSB_NO_VOLUMES     when set, `msb volume inspect` exits 1 (no volumes)
  #   FAKE_MSB_START_EXIT     exit code of `msb start`
  #   FAKE_MSB_INSPECT_FILE   (above) also makes `msb inspect` exit 1 when that
  #                           file is missing or consumed: the cage is gone
  #   FAKE_MSB_REMOVE_PROBE_PIDFILE  a gatekeeper pid-file path: `msb remove`
  #                           records "probe: gatekeeper.pid present|absent"
  #                           at the moment it runs
  printf 'FAKE_LOG=%q\n' "$_log" >> "${_bin}/msb.part"
  cat >> "${_bin}/msb.part" <<'FAKE'
if [[ "${1:-}" == "exec" ]]; then
  if [[ "${!#}" == */init-rip-cage.sh ]]; then exit "${FAKE_MSB_INIT_EXIT:-0}"; fi
  if [[ "${2:-}" == "-t" ]]; then
    [[ -n "${FAKE_MSB_ATTACH_STARTED_FILE:-}" ]] && echo "$PPID" > "${FAKE_MSB_ATTACH_STARTED_FILE}"
    [[ -n "${FAKE_MSB_ATTACH_SLEEP:-}" ]] && sleep "${FAKE_MSB_ATTACH_SLEEP}"
    exit "${FAKE_MSB_ATTACH_EXIT:-0}"
  fi
fi
[[ "${1:-}" == "start" ]] && exit "${FAKE_MSB_START_EXIT:-0}"
if [[ "${1:-}" == "create" ]]; then [[ -n "${FAKE_MSB_CREATE_STDERR:-}" ]] && printf '%s\n' "${FAKE_MSB_CREATE_STDERR}" >&2; exit "${FAKE_MSB_CREATE_EXIT:-0}"; fi
[[ "${1:-}" == "pull" ]] && exit "${FAKE_MSB_PULL_EXIT:-0}"
if [[ "${1:-} ${2:-}" == "image pull" ]]; then
  [[ "$(grep -c '^msb image pull' "$FAKE_LOG")" -gt "${FAKE_MSB_IMAGE_PULL_FAILS:-0}" ]] && exit 0
  echo "${FAKE_MSB_IMAGE_PULL_STDERR:-error: error decoding response body}" >&2; exit 1
fi
[[ "${1:-} ${2:-}" == "image save" ]] && exit "${FAKE_MSB_IMAGE_SAVE_EXIT:-0}"
[[ "${1:-}" == "load" ]] && { cat >/dev/null; exit "${FAKE_MSB_LOAD_EXIT:-0}"; }
[[ "${1:-}" == "volume" && "${2:-}" == "inspect" && -n "${FAKE_MSB_NO_VOLUMES:-}" ]] && exit 1
if [[ "${1:-}" == "remove" && -n "${FAKE_MSB_REMOVE_PROBE_PIDFILE:-}" ]]; then
  if [[ -e "${FAKE_MSB_REMOVE_PROBE_PIDFILE}" ]]; then echo "probe: gatekeeper.pid present" >> "$FAKE_LOG"; else echo "probe: gatekeeper.pid absent" >> "$FAKE_LOG"; fi
fi
# A cage that does not exist: FAKE_MSB_INSPECT_FILE set, its file missing or
# consumed by `msb remove`, makes `msb inspect` fail (exit 1, no output).
if [[ "${1:-}" == "inspect" && -n "${FAKE_MSB_INSPECT_FILE:-}" && ( ! -e "${FAKE_MSB_INSPECT_FILE}" || -e "${FAKE_MSB_INSPECT_FILE}.removed" ) ]]; then exit 1; fi
FAKE
  cat "${_bin}/msb.part" >> "${_bin}/msb"; rm -f "${_bin}/msb.part"
  # rip-cage-iq8m: `msb context --format json` answers the local backend, so
  # rc up's fail-closed backend check passes (tests/test-msb-backend-local.sh
  # appends its own answers for the other kinds).
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf '[[ "${1:-}" == "context" ]] && { echo '"'"'{"kind":"local","source":"default"}'"'"'; exit 0; }\n' >> "${_bin}/msb"
  # rip-cage-n7kw.16.3: `docker run ... -c 'cat /etc/rip-cage/boot.json'` (rc reading
  # the image's boot descriptor through docker, tried before msb) prints
  # $FAKE_DOCKER_BOOT_DESCRIPTOR_FILE when that file exists; otherwise the empty
  # exit 0 below reads as "unreadable", as before. Point it at cage/boot/boot.json
  # for the stock image's declarations (tools[].state).
  # shellcheck disable=SC2016  # expanded by the fake at call time
  printf '[[ "${1:-}" == "run" && "${!#}" == "cat /etc/rip-cage/boot.json" && -n "${FAKE_DOCKER_BOOT_DESCRIPTOR_FILE:-}" && -e "${FAKE_DOCKER_BOOT_DESCRIPTOR_FILE}" ]] && { cat "${FAKE_DOCKER_BOOT_DESCRIPTOR_FILE}"; exit 0; }\n' >> "${_bin}/docker"
  printf 'exit 0\n' >> "${_bin}/docker"
  printf 'exit 0\n' >> "${_bin}/msb"
  printf '%s\n' "$_bin"
}

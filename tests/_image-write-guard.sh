#!/usr/bin/env bash
# tests/_image-write-guard.sh -- the per-test runtime guard on the operator's
# production image tag, rip-cage:latest (rip-cage-mtlh).
#
# Usage: _image-write-guard.sh docker|msb REAL_BIN VIOLATION_LOG ARGS...
#
# run-host.sh puts a `docker` and an `msb` that call this file first on PATH for
# every host-tier test. A call that would write or remove rip-cage:latest, in
# docker or in msb's own image cache, is refused: one line lands in
# VIOLATION_LOG (run-host.sh fails the test on it, even when the test swallowed
# the exit status) and the real binary is never run. Everything else execs
# REAL_BIN unchanged. A test that needs a real image uses a scratch tag through
# RC_IMAGE.
#
# This catches accidents. It does not see a binary called by absolute path, a
# test that resets PATH, or a build whose tag sits in a file (known gaps:
# docker buildx bake, docker compose build); run-host.sh's start/end image
# comparison stays as the second line for those.
set -uo pipefail

tool="$1" real="$2" log="$3"
shift 3
args=("$@")

refuse() {
  echo "${tool} ${args[*]} -- $1" >> "$log"
  echo "REFUSED by the test image guard: ${tool} ${args[*]}" >&2
  echo "  $1. Point the test at a scratch tag with RC_IMAGE (rip-cage-mtlh)." >&2
  exit 1
}
allow() { exec "$real" ${args[@]+"${args[@]}"}; }

# Every spelling docker and msb resolve to the same local tag.
is_prod() {
  local ref="$1"
  ref="${ref#index.}"
  ref="${ref#docker.io/}"
  ref="${ref#library/}"
  case "$ref" in rip-cage | rip-cage:latest | rip-cage@* | rip-cage:latest@*) return 0 ;; esac
  return 1
}

refuse_if_named() {
  local does="$1" ref
  shift
  for ref in "$@"; do
    if is_prod "$ref"; then refuse "it would ${does} rip-cage:latest"; fi
  done
}

# An archive installs the names stored inside it, whatever --tag says (measured,
# msb 0.8.5), so the archive decides, and an unreadable or piped one is refused.
check_archive() {
  local names
  [[ -n "$1" ]] || refuse "a load from stdin cannot be checked for rip-cage:latest; load a file with -i"
  names="$(tar -xOf "$1" manifest.json 2>/dev/null || tar -xOf "$1" index.json 2>/dev/null)" \
    || refuse "the archive's image names cannot be read"
  if grep -qE '"((index\.)?docker\.io/)?(library/)?rip-cage:latest"' <<<"$names"; then
    refuse "the archive itself carries the name rip-cage:latest"
  fi
}

# Find the verb. Value-taking flags that come before it are skipped with their value.
i=0 verb=""
while [[ $i -lt ${#args[@]} ]]; do
  case "${args[$i]}" in
    -c | --context | -H | --host | --config | -l | --log-level | --tlscacert | --tlscert | --tlskey | --builder)
      if [[ "$tool" == docker ]]; then i=$((i + 1)); fi ;;
    -L | --levels) if [[ "$tool" == msb ]]; then i=$((i + 1)); fi ;;
    -*) ;;
    image | buildx | builder | system | container) verb="${verb}${args[$i]} " ;;
    *) verb="${verb}${args[$i]}"; i=$((i + 1)); break ;;
  esac
  i=$((i + 1))
done

# One pass over what follows the verb: tags given, archive path, positionals.
tags=() positional=() input="" all=0 help=0
while [[ $i -lt ${#args[@]} ]]; do
  a="${args[$i]}" next=""
  if [[ $((i + 1)) -lt ${#args[@]} ]]; then next="${args[$((i + 1))]}"; fi
  case "$a" in
    -h | --help) help=1 ;;
    -t | -qt | --tag) tags+=("$next"); i=$((i + 1)) ;;
    --tag=*) tags+=("${a#--tag=}") ;;
    -t*) a="${a#-t}"; tags+=("${a#=}") ;;
    -qt*) a="${a#-qt}"; tags+=("${a#=}") ;;
    -i | -qi | --input) input="$next"; i=$((i + 1)) ;;
    --input=*) input="${a#--input=}" ;;
    -i*) a="${a#-i}"; input="${a#=}" ;;
    -a | --all | --all=true | -af | -fa) all=1 ;;
    -*) ;;
    *) positional+=("$a") ;;
  esac
  i=$((i + 1))
done

case "$tool $verb" in
  "docker tag" | "docker image tag" | "docker commit" | "docker container commit" | "docker import" | "docker image import")
    # The destination is the last name; a lone name is a source.
    if [[ ${#positional[@]} -gt 1 ]]; then
      refuse_if_named overwrite "${positional[$((${#positional[@]} - 1))]}"
    fi
    ;;
  "docker build" | "docker image build" | "docker buildx build" | "docker buildx b" | "docker builder build")
    refuse_if_named "build onto" ${tags[@]+"${tags[@]}"}
    ;;
  "docker pull" | "docker image pull" | "msb pull" | "msb image pull")
    refuse_if_named "pull over" ${positional[@]+"${positional[@]}"}
    ;;
  "docker push" | "docker image push")
    refuse "a test never publishes an image"
    ;;
  "docker rmi" | "docker image rm" | "docker image remove" | "msb image rm" | "msb image remove" | "msb rmi")
    refuse_if_named remove ${positional[@]+"${positional[@]}"}
    # The same image named by its id: `docker rmi <id>` drops the tag with it.
    if [[ "$tool" == docker && ${#positional[@]} -gt 0 ]]; then
      prod_id="$("$real" image inspect --format '{{.Id}}' rip-cage:latest 2>/dev/null)" || prod_id=""
      for ref in "${positional[@]}"; do
        [[ "$ref" =~ ^(sha256:)?[0-9a-f]{4,64}$ ]] || continue
        case "${prod_id#sha256:}" in "${ref#sha256:}"*) refuse "that id is rip-cage:latest" ;; esac
      done
    fi
    ;;
  "docker image prune" | "docker system prune")
    if [[ $all -eq 1 ]]; then refuse "it removes every image no container runs, rip-cage:latest included"; fi
    ;;
  "msb image prune")
    refuse "it removes every image no sandbox uses, rip-cage:latest included"
    ;;
  "docker load" | "docker image load")
    if [[ $help -eq 0 ]]; then check_archive "$input"; fi
    ;;
  "msb load" | "msb image load")
    if [[ $help -eq 0 ]]; then
      if [[ ${#tags[@]} -eq 0 ]]; then refuse "a load with no --tag lands on whatever name the archive carries"; fi
      refuse_if_named "load over" "${tags[@]}"
      check_archive "$input"
    fi
    ;;
esac
allow

#!/usr/bin/env bash
# tests/pi-live-compose.sh DIR BASE-TAG -- write the build context for the image
# tests/test-pi-guard-herdr-live.sh boots: BASE-TAG plus the dcg, herdr and
# herdr-pi recipes, composed the way examples/herdr-pi/README.md says (every
# snippet verbatim except the first two's boot-fragment merge; herdr-pi's one
# merge carries both pi launch flags). Not a test: run-host.sh globs test-*.
set -euo pipefail

DIR="$1" BASE="$2"
EX="$(cd "$(dirname "${BASH_SOURCE[0]}")/../examples" && pwd)"
mkdir -p "$DIR"
cp -R "$EX"/dcg/* "$DIR/"
cp "$EX"/herdr/* "$DIR/"
cp "$EX/herdr-pi/boot-fragment.json" "$DIR/boot-fragment.json"
rm -f "$DIR/Dockerfile.snippet"

no_merge() { sed -E '/^(COPY boot-fragment\.json|RUN rc-boot-merge) /d'; }
{
  sed '/^USER root$/,$d' "$EX/dcg/Dockerfile.snippet"
  echo "FROM ${BASE}"
  sed -n '/^USER root$/,$p' "$EX/dcg/Dockerfile.snippet" | no_merge
  no_merge < "$EX/herdr/Dockerfile.snippet"
  cat "$EX/herdr-pi/Dockerfile.snippet"
} > "$DIR/Dockerfile"

[[ "$(grep -c '^RUN rc-boot-merge ' "$DIR/Dockerfile")" == 1 ]] \
  || { echo "pi-live-compose.sh: want exactly one boot-fragment merge" >&2; exit 1; }

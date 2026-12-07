#!/usr/bin/env bash
set -uo pipefail

# rip-cage-apgq — the docker-unreachable hint names `systemctl --user start
# docker` on rootless hosts and `sudo systemctl start docker` otherwise, in
# both the check_docker preflight and `rc doctor --host`. The preflight is
# driven through `rc build`, the verb that always runs it; `rc up` runs it only
# when it must provision the image (rip-cage-sygz.4).
# Hermetic: fake docker on PATH fails `docker info`; `docker context inspect`
# prints $FAKE_CTX_HOST. DOCKER_HOST / XDG_RUNTIME_DIR are set per case.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RC="${SCRIPT_DIR}/../rc"
FAILURES=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 — got: ${2:-}"; FAILURES=$((FAILURES + 1)); }

BIN=$(mktemp -d)
trap 'rm -rf "$BIN"' EXIT
cat > "$BIN/docker" <<'EOT'
#!/usr/bin/env bash
case "${1:-}" in
  info) echo "Cannot connect to the Docker daemon" >&2; exit 1 ;;
  context) echo "${FAKE_CTX_HOST:-unix:///var/run/docker.sock}"; exit 0 ;;
esac
exit 0
EOT
chmod +x "$BIN/docker"

export RC_DOCKER_PREFLIGHT_TIMEOUT=2
ROOTLESS_SOCK="unix:///run/user/1000/docker.sock"
ROOTFUL_SOCK="unix:///var/run/docker.sock"

check() {
  local label="$1" want="$2" out="$3"
  if [[ "$want" == rootless ]]; then
    if grep -qF 'systemctl --user start docker' <<<"$out" && ! grep -qF 'sudo systemctl start docker' <<<"$out"; then
      pass "$label names 'systemctl --user start docker'"
    else fail "$label should name the --user command only" "$out"; fi
  else
    if grep -qF 'sudo systemctl start docker' <<<"$out" && ! grep -qF 'systemctl --user' <<<"$out"; then
      pass "$label names 'sudo systemctl start docker'"
    else fail "$label should name the rootful command only" "$out"; fi
  fi
}

# run_case LABEL EXPECT(rootless|rootful) DOCKER_HOST FAKE_CTX_HOST
run_case() {
  local label="$1" want="$2" dh="$3" ctx="$4" out
  local -a envs=(env -u DOCKER_HOST -u XDG_RUNTIME_DIR "PATH=$BIN:$PATH" "FAKE_CTX_HOST=$ctx")
  [[ -n "$dh" ]] && envs+=("DOCKER_HOST=$dh")
  out=$("${envs[@]}" "$RC" build 2>&1 || true)
  check "$label: rc build" "$want" "$out"
  out=$("${envs[@]}" "$RC" --output json build 2>&1 || true)
  check "$label: rc build (json)" "$want" "$out"
  out=$("${envs[@]}" "$RC" doctor --host 2>&1 || true)
  check "$label: rc doctor --host" "$want" "$out"
}

run_case "DOCKER_HOST rootless"  rootless "$ROOTLESS_SOCK" "$ROOTFUL_SOCK"
run_case "context rootless"      rootless "" "$ROOTLESS_SOCK"
run_case "rootful (context)"     rootful  "" "$ROOTFUL_SOCK"
run_case "rootful (DOCKER_HOST)" rootful  "$ROOTFUL_SOCK" "$ROOTLESS_SOCK"

# macOS wording survives
out=$(env -u DOCKER_HOST "PATH=$BIN:$PATH" "$RC" doctor --host 2>&1 || true)
if grep -qF "'orb restart' (OrbStack) or restart Docker Desktop" <<<"$out"; then
  pass "doctor keeps OrbStack/Docker Desktop remedy"
else fail "doctor lost macOS remedy" "$out"; fi

echo ""
if [[ "$FAILURES" -eq 0 ]]; then echo "All rootless-hint tests passed."; else echo "$FAILURES test(s) FAILED."; exit 1; fi

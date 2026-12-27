#!/usr/bin/env bash
# test-container-name.sh — regression tests for container_name() collision-hash
# disambiguation (rip-cage-a0h item (c)).
#
# The disambiguation logic already exists (cli/lib/container.sh:container_name,
# rc:~4594-4618 the cmd_up disambiguation block) — this file only ADDS the
# missing regression test proving:
#   T1  Two paths with identical parent/basename both derive the SAME base
#       name from container_name() (the collision precondition).
#   T2  When a sandbox named after that base already exists (per an msb
#       PATH-shim `rc.source.path` label) for a DIFFERENT path, resolving a
#       second, colliding project fires disambiguation: the resulting name
#       gets a `-<4char-hash>` suffix and is DISTINCT from the first
#       project's name. Driven through the REAL `rc up --dry-run --output
#       json` path (not a reimplementation) via a docker+msb PATH-shim mock
#       — precedent: tests/test-image-drift-resume.sh.
#   T3  The resulting rc-state-<name> / rc-history-<name> volume mount args
#       (as produced by the REAL _up_prepare_docker_mounts) are distinct for
#       the two projects' names.
#
# Host-only: no real docker/msb daemon or sandboxes — driven entirely
# through the docker+msb PATH-shims + sourced rc functions. Registered in
# tests/run-host.sh alongside test-bd-host-preflight.sh / test-symlink-
# follow.sh.
#
# rip-cage-5iti (S10, msb migration test-suite port): T2's collision lookup
# (existing_path=$(_msb_label "$name" "rc.source.path")) was rewritten onto
# msb by rip-cage-rj68 (S6) -- it now reads `msb inspect NAME --format
# json`, not `docker inspect --format`. The docker stub still covers the
# (unchanged, still-docker-side) image-provisioning check
# (`docker image inspect $IMAGE`); an msb stub was added alongside it for
# the collision-lookup + `msb image list` provisioning check.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}/.."
RC="${REPO_ROOT}/rc"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_cage-conf-lib.sh"

FAILURES=0
TEST_HOME=""
STUB_DIR=""

pass() { echo "PASS $1: $2"; }
fail() { echo "FAIL $1: $2 -- $3"; FAILURES=$((FAILURES + 1)); }

# shellcheck disable=SC2329
cleanup() {
  [[ -n "${TEST_HOME:-}" && -d "${TEST_HOME:-}" ]] && rm -rf "$TEST_HOME"
  [[ -n "${STUB_DIR:-}" && -d "${STUB_DIR:-}" ]] && rm -rf "$STUB_DIR"
  return 0
}
trap cleanup EXIT

# The real RC_VERSION baked into rc (read from VERSION file at SCRIPT_DIR).
# The docker stub echoes this back for the image-version-label inspect so
# _image_is_current() succeeds and cmd_up doesn't divert into the
# would_pull/would_build dry-run branch (which omits name/name_disambiguated).
RC_VERSION_VAL=$(cat "${REPO_ROOT}/VERSION" 2>/dev/null || echo "unknown")

# ---------------------------------------------------------------------------
# Fake docker: minimal stub covering exactly what cmd_up's dry-run path needs
# before reaching the JSON output — image-current check + rc.source.path
# collision lookup + State.Status (always "not found", i.e. fresh container).
# Configured via env vars read at RUNTIME:
#   CN_EXISTING_NAME   the (undisambiguated) container name that already
#                       "exists" (per the docker mock)
#   CN_EXISTING_PATH   the rc.source.path label value that container carries
# ---------------------------------------------------------------------------
STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rc-cn-stub-XXXXXX")
cat > "${STUB_DIR}/docker" <<STUB
#!/usr/bin/env bash
set -u
case "\${1:-}" in
  image)
    shift
    if [[ "\${1:-}" == "inspect" ]]; then
      shift
      _fmt=""
      while [[ \$# -gt 0 ]]; do
        case "\$1" in
          --format) shift; _fmt="\${1:-}"; shift ;;
          *) shift ;;
        esac
      done
      case "\$_fmt" in
        *org.opencontainers.image.version*) echo "${RC_VERSION_VAL}"; exit 0 ;;
        *) exit 0 ;;
      esac
    fi
    exit 0
    ;;
  inspect)
    shift
    _fmt="" _name=""
    while [[ \$# -gt 0 ]]; do
      case "\$1" in
        --format) shift; _fmt="\${1:-}"; shift ;;
        *) _name="\$1"; shift ;;
      esac
    done
    case "\$_fmt" in
      *rc.source.path*)
        if [[ "\$_name" == "\${CN_EXISTING_NAME:-}" ]]; then
          echo "\${CN_EXISTING_PATH:-}"
          exit 0
        fi
        exit 1
        ;;
      '{{.State.Status}}')
        exit 1
        ;;
      *) exit 1 ;;
    esac
    ;;
  *) exit 0 ;;
esac
STUB
chmod +x "${STUB_DIR}/docker"

# Fake msb: covers the msb-side collision lookup (_msb_label, backed by
# `msb inspect NAME --format json`) + the msb-local-image-presence check
# (`msb image list --format json`) cmd_up's provisioning check ORs against
# the docker-side check above.
cat > "${STUB_DIR}/msb" <<'STUB'
#!/usr/bin/env bash
[[ "${1:-}" == "context" ]] && { echo '{"kind":"local","source":"default"}'; exit 0; }  # rip-cage-iq8m: rc up's backend check
[[ "${1:-}" == "--version" ]] && { echo "msb 0.8.5"; exit 0; }
set -u
case "${1:-}" in
  image)
    if [[ "${2:-}" == "list" ]]; then
      echo '[{"reference":"rip-cage:latest","digest":"sha256:0000000000000000000000000000000000000000000000000000000000fa"}]'
      exit 0
    fi
    exit 1
    ;;
  inspect)
    _name="${2:-}"
    if [[ "$_name" == "${CN_EXISTING_NAME:-}" ]]; then
      printf '{"status":"Stopped","config":{"manifest_digest":"","labels":{"rc.source.path":"%s"}}}' "${CN_EXISTING_PATH:-}"
      exit 0
    fi
    # A third project's cage already holds the suffixed name (T4).
    if [[ -n "${CN_THIRD_PATH:-}" && "$_name" == "${CN_EXISTING_NAME:-}"-* ]]; then
      printf '{"status":"Stopped","config":{"manifest_digest":"","labels":{"rc.source.path":"%s"}}}' "$CN_THIRD_PATH"
      exit 0
    fi
    exit 1
    ;;
  *) exit 0 ;;
esac
STUB
chmod +x "${STUB_DIR}/msb"

# Build a minimal sandbox. Sets TEST_HOME. Two workspace dirs (A, B) with
# IDENTICAL parent-basename/basename ("proj"/"foo") but DIFFERENT full
# paths — the collision precondition.
setup_sandbox() {
  TEST_HOME=$(mktemp -d "${TMPDIR:-/tmp}/rc-cn-test-XXXXXX")
  mkdir -p "${TEST_HOME}/.config/rip-cage"
  WS_A="${TEST_HOME}/teamA/proj/foo"
  WS_B="${TEST_HOME}/teamB/proj/foo"
  mkdir -p "$WS_A" "$WS_B"
}

teardown_sandbox() {
  [[ -n "${TEST_HOME:-}" ]] && rm -rf "$TEST_HOME"
  TEST_HOME="" WS_A="" WS_B=""
}

# ===========================================================================
# T1 — container_name() collision precondition: two paths with identical
# parent/basename both derive the SAME base name.
# ===========================================================================
test_t1_collision_precondition() {
  setup_sandbox

  local name_a name_b
  name_a=$(HOME="$TEST_HOME" bash -c "source '$RC'; container_name '$WS_A'")
  name_b=$(HOME="$TEST_HOME" bash -c "source '$RC'; container_name '$WS_B'")

  if [[ -n "$name_a" && "$name_a" == "$name_b" && "$name_a" == "proj-foo" ]]; then
    pass "T1" "container_name() derives identical base name ('$name_a') for both colliding paths"
  else
    fail "T1" "container_name collision precondition" "name_a=$name_a name_b=$name_b (expected both = proj-foo)"
  fi

  teardown_sandbox
}

# ===========================================================================
# T2 — disambiguation fires via the REAL `rc up --dry-run --output json`
# path when project B's derived name collides with an existing container
# whose rc.source.path label belongs to project A.
# ===========================================================================

# T4 -- the suffixed name belongs to a third project: refuse, never adopt that
# cage (rip-cage-p4ss.11). Control: the same name held by THIS project is fine.
test_t4_suffixed_name_taken() {
  setup_sandbox
  local out code _third
  for _third in /some/third/proj/foo "$WS_B"; do
    code=0
    out=$(PATH="${STUB_DIR}:${PATH}" HOME="$TEST_HOME" XDG_CONFIG_HOME="${TEST_HOME}/.config" \
      RC_CAGE_CONF="$(cage_conf_for "$WS_B")" CN_EXISTING_NAME="proj-foo" CN_EXISTING_PATH="$WS_A" \
      CN_THIRD_PATH="$_third" "$RC" --output json --dry-run up "$WS_B" 2>&1) || code=$?
    if [[ "$_third" == "$WS_B" ]]; then
      if [[ "$out" != *CAGE_NAME_TAKEN* ]]; then pass "T4b" "a suffixed cage of this project is not refused"; else fail "T4b" "own cage refused" "$out"; fi
    elif [[ "$code" -ne 0 && "$out" == *CAGE_NAME_TAKEN* && "$out" == *"$_third"* ]]; then
      pass "T4a" "a suffixed name held by another project is refused, naming it"
    else
      fail "T4a" "suffixed name of another project was not refused" "exit=$code out=$out"
    fi
  done
  teardown_sandbox
}

test_t2_disambiguation_fires() {
  setup_sandbox

  local base_name
  base_name="proj-foo"

  local out exit_code=0
  out=$(PATH="${STUB_DIR}:${PATH}" \
    HOME="$TEST_HOME" XDG_CONFIG_HOME="${TEST_HOME}/.config" \
    RC_CAGE_CONF="$(cage_conf_for "$WS_B")" \
    CN_EXISTING_NAME="$base_name" CN_EXISTING_PATH="$WS_A" \
    "$RC" --output json --dry-run up "$WS_B" 2>&1) || exit_code=$?

  local json_line name name_disambiguated
  json_line=$(echo "$out" | grep -m1 '^{' || true)
  name=$(echo "$json_line" | jq -r '.name // empty' 2>/dev/null)
  name_disambiguated=$(echo "$json_line" | jq -r '.name_disambiguated // empty' 2>/dev/null)

  if [[ "$exit_code" -eq 0 \
     && "$name_disambiguated" == "true" \
     && -n "$name" \
     && "$name" != "$base_name" \
     && "$name" == "${base_name}-"* ]]; then
    pass "T2" "collision fires disambiguation: name='$name' (base='$base_name'), name_disambiguated=true"
  else
    fail "T2" "disambiguation should fire with -<hash> suffix, distinct from base name" \
      "exit=$exit_code name=$name name_disambiguated=$name_disambiguated out=$out"
  fi

  teardown_sandbox
}

# ===========================================================================
# T3 — every named volume is KEYED ON THE CAGE NAME, so no two cages share one.
#
# RE-POINTED TWICE by rip-cage-ely4.9, and the second move is the honest one.
# This case used to read volume flags out of _up_prepare_docker_mounts. rc no
# longer emits them: spike rip-cage-ely4.16 Q4 measured msb 0.6.18 accepting a
# named volume in a --conf file, so the shipped template declares them and the
# launcher generates nothing (ADR-031 D2). The obvious replacement — assert on
# `rc destroy --dry-run` — does not work: destroy refuses a cage that does not
# exist, and standing up two real cages to check a naming rule is a live-cage
# cost this host-only suite should not pay.
#
# So the assertion lands on the shipped template, which is where the keying
# decision now lives. This is NOT a restatement of T2: T2 proves rc derives
# distinct NAMES, and this proves the template spends those names on the
# volumes, which is the step that makes the state actually separate.
#
# The mise toolchain cache (commented out in the template: the mise recipe's row,
# rip-cage-0xm8.4) joined the keyed set with rip-cage-p4ss.2 (ADR-015
# D2 evolved): one writable cache shared by every cage let any cage replace a
# tool binary that every later cage ran. The check renders the template for two
# cage names, the way an operator fills it in, and requires the two rendered
# volume sets to be disjoint — so a template edit that reintroduces ANY shared
# volume fails here, not just the three named. Commented rows render too.
# ===========================================================================
test_t3_distinct_state_history_volumes() {
  local template="${REPO_ROOT}/share/rip-cage/cage.yaml.template"

  if [[ ! -f "$template" ]]; then
    fail "T3" "per-cage volume keying" "shipped template not found at $template"
    return
  fi

  local state_keyed history_keyed mise_keyed
  state_keyed=$(grep -c 'named: "rc-state-<CAGE-NAME>"' "$template" || true)
  history_keyed=$(grep -c 'named: "rc-history-<CAGE-NAME>"' "$template" || true)
  mise_keyed=$(grep -c 'named: "rc-mise-cache-<CAGE-NAME>"' "$template" || true)

  # Render for two cages and collect each one's named volumes.
  local vols_a vols_b shared
  vols_a=$(sed 's#<CAGE-NAME>#proj-a#g' "$template" | sed -n 's/^ *\(# *\)\{0,1\}- named: "\(.*\)"$/\2/p' | sort -u)
  vols_b=$(sed 's#<CAGE-NAME>#proj-b#g' "$template" | sed -n 's/^ *\(# *\)\{0,1\}- named: "\(.*\)"$/\2/p' | sort -u)
  shared=$(comm -12 <(printf '%s\n' "$vols_a") <(printf '%s\n' "$vols_b") | tr '\n' ' ')

  if [[ "$state_keyed" -gt 0 && "$history_keyed" -gt 0 && "$mise_keyed" -gt 0 \
        && -n "$vols_a" && -z "${shared// /}" ]]; then
    pass "T3" "template keys rc-state/rc-history/rc-mise-cache on the cage name; two rendered cages share no volume"
  else
    fail "T3" "per-cage volume keying in the shipped template" \
      "state_keyed=$state_keyed history_keyed=$history_keyed mise_keyed=$mise_keyed shared='${shared}' template=$template"
  fi
}

# ---------------------------------------------------------------------------
# Run all tests
# ---------------------------------------------------------------------------
echo "=== test-container-name.sh — container_name() collision-hash disambiguation regression ==="
test_t1_collision_precondition
test_t2_disambiguation_fires
test_t4_suffixed_name_taken
test_t3_distinct_state_history_volumes

echo ""
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All tests passed."
  exit 0
else
  echo "$FAILURES test(s) failed."
  exit 1
fi

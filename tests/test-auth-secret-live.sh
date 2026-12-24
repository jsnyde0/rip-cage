#!/usr/bin/env bash
# tests/test-auth-secret-live.sh -- container-tier proof that the Claude login
# reaches the guest ONLY through msb --secret (rip-cage-ely4.7.17).
#
# Boots ONE scratch cage from the shipped template config
# (share/rip-cage/cage.yaml.template) under a temp HOME and XDG_CONFIG_HOME, and
# asserts:
#   L1  no /home/agent/.claude/.credentials.json in the guest
#   L2  the guest's CLAUDE_CODE_OAUTH_TOKEN is exactly the placeholder $MSB_CCTOK
#   L3  the real token appears nowhere in the guest's environment (checked by
#       grep -F -f against the host file, never by printing either side)
#   L4  `claude -p` exits 0 with non-empty output against api.anthropic.com
#   L5  the same credential sent to an allowed host its binding does not name
#       is refused by msb and never leaves the host (rip-cage-xq7i)
#
# The real token is needed for L4. Its only touch is a `cp -p` of the host
# secrets file into the temp XDG tree, deleted in teardown. Nothing here
# prints, logs or echoes its content. Source file: RC_LIVE_CCTOK_SRC, default
# ~/.config/rip-cage/secrets/CCTOK. Absent -> SKIP (no token, nothing to prove).
#
# Image: RC_IMAGE, REQUIRED to be an explicit scratch tag, never
# rip-cage:latest (rip-cage-ely4.7.17 fix round 3, finding 4). `rc up`'s
# image-present branch still takes the image-absent (pull+tag+load) path when
# the LOCAL tag's org.opencontainers.image.version label doesn't match rc's
# own VERSION file (_image_is_current, cli/build.sh) -- not just when the tag
# is missing entirely. That is exactly the shape of this bead's own INCIDENT
# note: a real non-dry-run rc up reached that branch and re-tagged the
# operator's production rip-cage:latest. Build a scratch tag with
# `RC_IMAGE=<tag> rc build --file cage/Dockerfile` to prove an unreleased tree.
#
# NEEDS_CONTAINER (registered in tests/run-host.sh).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RC="${REPO_ROOT}/rc"
IMAGE="${RC_IMAGE:-rip-cage:latest}"
REAL_HOME="$HOME"
CCTOK_SRC="${RC_LIVE_CCTOK_SRC:-${REAL_HOME}/.config/rip-cage/secrets/CCTOK}"

FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1${2:+ -- $2}"; FAILS=$((FAILS + 1)); }

if [[ ! -f "$CCTOK_SRC" ]]; then
  echo "SKIP: no host CCTOK secrets file at ${CCTOK_SRC} (run 'claude setup-token', save it there, chmod 600)"
  exit 0
fi
# rip-cage-ely4.7.17 fix round 3, finding 4: never run against rip-cage:latest
# at all -- the operator's production tag is exactly what an earlier round's
# INCIDENT rewrote. Before any rc call.
# shellcheck source=tests/_scratch-cage-lib.sh
source "${SCRIPT_DIR}/_scratch-cage-lib.sh"
if [[ -z "${RC_IMAGE:-}" ]]; then
  echo "SKIP: RC_IMAGE must be set to an explicit scratch tag other than rip-cage:latest -- this proof never runs rc up against the operator's production tag. Build one: RC_IMAGE=<tag> rc build --file cage/Dockerfile"
  exit 0
fi
# rip-cage-b8kd.44: every spelling of the production tag, not just the literal.
if scratch_image_is_production "$RC_IMAGE"; then
  echo "FAIL: RC_IMAGE=${RC_IMAGE} names the operator's production tag (rip-cage:latest) -- this test never boots a cage on it. Build a scratch tag: RC_IMAGE=<tag> rc build --file cage/Dockerfile"
  exit 1
fi
command -v msb >/dev/null 2>&1 || { echo "SKIP: msb not on PATH"; exit 0; }
msb image inspect "$IMAGE" --format json >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in msb's cache"; exit 0; }
# rc up's image-absent branch pulls and re-tags. Require the image locally in
# docker too, and pin rc to the same tag, so this test can never trigger a pull
# or touch an image it did not name.
docker image inspect "$IMAGE" >/dev/null 2>&1 || { echo "SKIP: image ${IMAGE} not in docker's store (refusing to let rc up pull)"; exit 0; }
# rc up ALSO takes that same pull+tag path when the tag EXISTS but carries a
# stale version label -- reuse rc's OWN _image_is_current (cli/build.sh),
# sourced rather than re-implemented, same idiom as container_name below, so
# this guard can never drift from the check rc up itself makes.
if ! ( RC_IMAGE="$IMAGE" bash -c "source '${RC}' 2>/dev/null; _image_is_current" ); then
  echo "SKIP: ${IMAGE} is not current per rc's own _image_is_current check (org.opencontainers.image.version label doesn't match rc's VERSION file) -- rc up would take the image-absent branch and pull/tag/load onto it. Build a fresh scratch tag: RC_IMAGE=${IMAGE} rc build --file cage/Dockerfile"
  exit 0
fi
export RC_IMAGE="$IMAGE"

# The short scratch root (symlink-resolved: msb does not follow a host-side
# symlink in a mount source), so the cage name is "rc-live-auth.XXXXXX-<subdir>",
# a shape the scratch-cage registry persists and sweeps (rip-cage-znws).
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/_host-sandbox-lib.sh"
T=$(_host_scratch_mktemp_d rc-live-auth)
T=$(cd "$T" && pwd -P)

cleanup_tmp() {
  rm -f "${T}/xdg/rip-cage/secrets/CCTOK" 2>/dev/null
  rm -rf "$T"
}
trap cleanup_tmp EXIT

export HOME="${T}/home"
export XDG_CONFIG_HOME="${T}/xdg"
# Same pins test-e2e-lifecycle.sh uses under a scratch HOME: the real msb home
# (image cache) and the real docker context, and nothing else from the real HOME.
export MSB_HOME="${MSB_HOME:-${REAL_HOME}/.microsandbox}"
mkdir -p "$HOME/.claude/projects" "$HOME/.claude/sessions" "$HOME/.claude/skills"
echo '{}' > "$HOME/.claude.json"
[[ -e "${REAL_HOME}/.docker" ]] && ln -sfn "${REAL_HOME}/.docker" "${HOME}/.docker"
unset CCTOK

WS="${T}/ws"
mkdir -p "$WS"
git -C "$WS" init -q
echo "# live auth proof" > "$WS/README"

NAME=$(bash -c "source '${RC}' 2>/dev/null; container_name '$WS'")
[[ -n "$NAME" ]] || { echo "FATAL: could not derive cage name"; exit 1; }

# rip-cage-0czy: the template's projects row carries <HOST_PROJECT_KEY>; fill it
# with the claude recipe's derivation (its 10-claude hook: tr -c 'A-Za-z0-9' '-'
# on the host project path; rc no longer computes the key, rip-cage-n7kw.16.3)
# so the template is the post-1spv, fully-filled shape.
PKEY=$(printf '%s' "$WS" | tr -c 'A-Za-z0-9' '-')
[[ -n "$PKEY" ]] || { echo "FATAL: could not derive project key"; exit 1; }
# pi's name for the project's sessions dir (rip-cage-78m3): --, path minus its leading /, each / as -, --.
PIKEY="--$(printf '%s' "${WS#/}" | tr '/' '-')--"

mkdir -p "${XDG_CONFIG_HOME}/rip-cage/projects" "${XDG_CONFIG_HOME}/rip-cage/secrets"
CONF="${XDG_CONFIG_HOME}/rip-cage/projects/${NAME}.yaml"
# The shipped template VERBATIM, placeholders filled (rip-cage-mxr8 removed the
# workaround that dropped three colliding mount lines here).
sed -e "s#<ABSOLUTE_PATH_TO_YOUR_PROJECT>#${WS}#g" \
    -e "s#<ABSOLUTE_PATH_TO_YOUR_HOME>#${HOME}#g" \
    -e "s#<HOST_PROJECT_KEY>#${PKEY}#g" \
    -e "s#<PI_PROJECT_KEY>#${PIKEY}#g" \
    -e "s#<CAGE-NAME>#${NAME}#g" \
    -e "s#^image: rip-cage:latest#image: ${IMAGE}#" \
    "${REPO_ROOT}/share/rip-cage/cage.yaml.template" > "$CONF"
cp -p "$CCTOK_SRC" "${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK"
TOKFILE="${XDG_CONFIG_HOME}/rip-cage/secrets/CCTOK"

scratch_cage_register "$NAME"

echo "cage=${NAME} image=${IMAGE} host=$(uname -srm) $(msb --version)"
echo "conf=${CONF} (shipped template, placeholders filled)"

# rc auth must accept the copied file (host tier covers the failure cases).
if RC_CAGE_CONF="$CONF" "$RC" auth >/dev/null 2>&1; then pass "rc auth accepts the 0600 setup-token file"; else fail "rc auth rejected the copied token file"; fi

# gexec SECS CMD... -- one guest command, stdin closed and time-bounded.
# macOS has no timeout(1); perl alarm SIGALRMs the exec'd msb (exit 142).
# An unbounded msb exec with inherited stdin once hung >10 min here.
gexec() {
  local _secs="$1"; shift
  perl -e 'alarm shift; exec @ARGV' "$_secs" msb exec "$NAME" -- "$@" < /dev/null
}

UP_LOG="${T}/up.log"
"$RC" up "$WS" < /dev/null > "$UP_LOG" 2>&1
up_rc=$?
if [[ "$(msb inspect "$NAME" --format json 2>/dev/null | jq -r '.status // .state // empty')" =~ ^[Rr]unning$ ]] || gexec 30 true >/dev/null 2>&1; then
  pass "rc up booted the template cage (rc up exit ${up_rc})"
else
  fail "rc up did not produce a running cage (exit ${up_rc})" "log tail: $(tail -5 "$UP_LOG" | tr '\n' ' ')"
  exit 1
fi

# M1-M3 (rip-cage-mxr8, updated rip-cage-0czy for rip-cage-1spv): the template
# boots with init exit 0; rc makes NO skills projection of its own (the skills
# row ships commented, so ~/.claude/skills is not an rc symlink into
# .rc-context); and no Claude-home mount warning fired on the filled template.
if [[ $up_rc -eq 0 ]]; then pass "M1 rc up (init included) exit 0 on the template config"; else fail "M1 rc up exit ${up_rc}" "log tail: $(tail -5 "$UP_LOG" | tr '\n' ' ')"; fi
skills_link=$(gexec 30 readlink /home/agent/.claude/skills 2>/dev/null)
if [[ "$skills_link" != "/home/agent/.rc-context/skills" ]]; then pass "M2 rc makes no skills projection of its own (~/.claude/skills readlink='${skills_link:-<none>}', not the .rc-context link)"; else fail "M2 ~/.claude/skills is an rc-made projection symlink -- rc projects again (pre-1spv behaviour)" "readlink=${skills_link}"; fi
# rip-cage-n7kw.16.3: the state warning is rc's generic "mounts nothing there"
# (the image declares claude's state dirs); the mount-shape warnings are the
# claude hook's boot output, "WARNING: the cage config mounts ...".
if grep -q "mounts nothing there from the host\|WARNING: the cage config mounts\|mounts ~/.claude/skills itself" "$UP_LOG"; then fail "M3 a Claude-home mount warning fired on the template" "$(grep -i 'warning' "$UP_LOG" | head -2 | cut -c1-200 | tr '\n' ' ')"; else pass "M3 no Claude-home mount warning on the template"; fi

# L1
gexec 30 test -e /home/agent/.claude/.credentials.json >/dev/null 2>&1
l1_rc=$?
if [[ $l1_rc -eq 1 ]]; then
  pass "L1 no /home/agent/.claude/.credentials.json in the guest"
elif [[ $l1_rc -eq 0 ]]; then
  fail "L1 /home/agent/.claude/.credentials.json EXISTS in the guest"
else
  fail "L1 probe did not answer (exit ${l1_rc})"
fi

# L2 -- the placeholder is not a secret; printing it is the proof.
# shellcheck disable=SC2016  # expands in the guest shell, not here
guest_tok=$(gexec 30 sh -c 'printf %s "${CLAUDE_CODE_OAUTH_TOKEN:-<unset>}"' 2>/dev/null)
# shellcheck disable=SC2016  # the literal placeholder string
if [[ "$guest_tok" == '$MSB_CCTOK' ]]; then
  pass "L2 guest CLAUDE_CODE_OAUTH_TOKEN=${guest_tok} (placeholder only)"
else
  # Never echo a non-placeholder value: it could be the real token.
  fail "L2 guest CLAUDE_CODE_OAUTH_TOKEN is not the placeholder" "length=${#guest_tok}"
fi

# L3 -- grep the captured guest environment for the real token without
# printing either. Covers the exec environment and PID 1's environment.
ENV_DUMP="${T}/guest-env"
gexec 30 sh -c 'env; tr "\0" "\n" < /proc/1/environ 2>/dev/null' > "$ENV_DUMP" 2>/dev/null
if [[ ! -s "$ENV_DUMP" ]]; then
  fail "L3 could not capture the guest environment"
elif grep -qF -f "$TOKFILE" "$ENV_DUMP"; then
  fail "L3 the REAL token appears in the guest environment"
else
  pass "L3 real token absent from guest env and PID 1 environ ($(wc -l < "$ENV_DUMP" | tr -d ' ') lines scanned)"
fi
rm -f "$ENV_DUMP"

# L4 -- macOS has no timeout(1); perl alarm bounds the call.
CL_OUT="${T}/claude.out"
gexec 180 bash -lc 'command -v claude >&2; claude -p "Reply with exactly the word ok and nothing else. Do not use tools."' \
  > "$CL_OUT" 2> "${CL_OUT}.err"   # apart: `command -v` alone must not count as a reply
cl_rc=$?
if grep -qF -f "$TOKFILE" "$CL_OUT" "${CL_OUT}.err"; then
  fail "L4 claude -p output contains the real token (not shown)"
elif [[ $cl_rc -eq 0 && -s "$CL_OUT" ]]; then
  pass "L4 claude -p exit 0, output: $(head -c 200 "$CL_OUT" | tr '\n' ' ')"
else
  fail "L4 claude -p exit ${cl_rc}" "output: $(cat "$CL_OUT" "${CL_OUT}.err" | head -c 400 | tr '\n' ' ')"
fi

# L5 -- wrong host. mcp-proxy.anthropic.com is allowed by the template and is
# NOT in CCTOK's binding; it is Anthropic's own, so even a broken guard would
# hand the token to nobody new. The same request without the credential is the
# control: it must get an HTTP answer, or a refusal proves nothing.
L5_URL="https://mcp-proxy.anthropic.com/"
l5_ctl=$(gexec 30 curl -sS -m 15 -o /dev/null -w '%{http_code}' "$L5_URL" 2>&1)
# shellcheck disable=SC2016  # expands in the guest shell, not here
l5_out=$(gexec 30 sh -c 'curl -sS -m 15 -w "\ncode=%{http_code}" -H "Authorization: Bearer $CLAUDE_CODE_OAUTH_TOKEN" "$1"' _ "$L5_URL" 2>&1)
if grep -qF -f "$TOKFILE" <<<"$l5_out"; then
  fail "L5 the wrong-host reply contains the real token (not shown)"
elif [[ ! "$l5_ctl" =~ ^[1-5][0-9][0-9]$ ]]; then
  fail "L5 control: ${L5_URL} without the credential gave no HTTP answer" "got: ${l5_ctl}"
elif [[ "$l5_out" == *'"code":"secret_policy_denied"'*'"domain":"mcp-proxy.anthropic.com"'*"code=403"* ]]; then
  pass "L5 msb refuses the credential toward a host outside its binding (secret_policy_denied; without it the same URL answers HTTP ${l5_ctl})"
else
  fail "L5 msb did not refuse the credential toward ${L5_URL}" "control=${l5_ctl} got: $(tr '\n' ' ' <<<"$l5_out" | head -c 300)"
fi

# E1-E2 (rip-cage-q146): the template leaves network.strict at msb's default
# (true on 0.7.3+). A host allowed by name WITHOUT a secret of its own still
# connects (the CCTOK binding turns TLS interception on), and default-deny
# still holds for a name the list does not carry.
e1_code=$(gexec 30 curl -sS -m 15 -o /dev/null -w '%{http_code}' https://github.com 2>&1)
if [[ "$e1_code" == "200" ]]; then pass "E1 github.com (allowed, no secret) -> HTTP 200 under the template's strict default"; else fail "E1 github.com under the template" "got: ${e1_code}"; fi
# getent exits 2 for "not found"; github.com proves the lookup works here at all.
gexec 30 getent hosts github.com >/dev/null 2>&1; e2_ctl=$?
gexec 30 getent hosts example.com >/dev/null 2>&1; e2_rc=$?
if [[ $e2_rc -eq 0 ]]; then
  fail "E2 example.com (not allowed) RESOLVES -- default-deny is off"
elif [[ $e2_ctl -eq 0 && $e2_rc -eq 2 ]]; then
  pass "E2 example.com (not allowed) does not resolve, github.com does"
else
  fail "E2 the lookup probe did not answer" "getent exit: github.com ${e2_ctl} (want 0), example.com ${e2_rc} (want 2)"
fi

# M4 (rip-cage-mxr8): a PRE-mxr8 config -- no session lines, the old skills
# line still present -- boots, and rc up names both problems before msb
# instead of init failing (the state lines by the image's declared state dirs,
# rip-cage-n7kw.16.3). Same cage name, recreated via --replace.
LEGACY_CONF="${T}/legacy.yaml"
sed -e '\#/.claude/projects/.*:/home/agent/.claude/projects/.*"#d' \
    -e '\#/.claude/sessions/.*:/home/agent/.claude/sessions"#d' \
    -e '\#:/home/agent/.rc-context/skills:ro"#d' \
    -e "s#^  - \"${WS}:/workspace[^\"]*\"#&\\
  - \"${HOME}/.claude/skills:/home/agent/.claude/skills:ro\"#" \
    "$CONF" > "$LEGACY_CONF"
if grep -qF "${HOME}/.claude/skills:/home/agent/.claude/skills:ro" "$LEGACY_CONF"; then
  cp "$LEGACY_CONF" "$CONF"
  LEG_LOG="${T}/up-legacy.log"
  "$RC" up --replace "$WS" < /dev/null > "$LEG_LOG" 2>&1
  leg_rc=$?
  if [[ $leg_rc -eq 0 ]]; then pass "M4a legacy config boots, rc up exit 0"; else fail "M4a legacy config rc up exit ${leg_rc}" "log tail: $(tail -5 "$LEG_LOG" | tr '\n' ' ')"; fi
  # rip-cage-n7kw.16.3: rc names each declared state dir the config leaves unmounted.
  if grep -q "claude keeps state at /home/agent/.claude/projects, but .* mounts nothing there" "$LEG_LOG" && grep -q "claude keeps state at /home/agent/.claude/sessions, but .* mounts nothing there" "$LEG_LOG"; then pass "M4b rc up names both missing session lines"; else fail "M4b missing-session-line warning absent" "$(grep -m3 'Warning' "$LEG_LOG" | cut -c1-200 | tr '\n' ' ')"; fi
  # rip-cage-0czy: post-1spv rc no longer says "mounts ~/.claude/skills itself"; a
  # config with no .rc-context/skills row (not even a commented one) gets the
  # missing-projection-row warning naming skills and the exact line to add.
  if grep -q "declares no row for:.*skills" "$LEG_LOG"; then pass "M4c rc up names the missing skills projection row (1spv)"; else fail "M4c missing-projection-row warning for skills absent" "$(grep -m2 'Warning' "$LEG_LOG" | cut -c1-200 | tr '\n' ' ')"; fi
  # shellcheck disable=SC2016  # awk program runs in the guest
  if gexec 30 awk '$5 == "/home/agent/.claude/skills" { f=1 } END { exit !f }' /proc/self/mountinfo >/dev/null 2>&1; then pass "M4d init left the config's skills mount in place"; else fail "M4d ~/.claude/skills is not the config mount after init"; fi
else
  fail "M4 could not build the legacy config fixture"
fi

echo ""
if [[ $FAILS -eq 0 ]]; then echo "ALL LIVE CHECKS PASSED"; exit 0; fi
echo "${FAILS} LIVE CHECK(S) FAILED"
exit 1

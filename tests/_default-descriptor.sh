#!/usr/bin/env bash
# tests/_default-descriptor.sh -- source me. The ONE place a host test gets "the
# stock default image's boot descriptor" (rip-cage-n7kw.11.6).
#
# cage/boot/boot.json is the FLOOR descriptor and names no tool. The default image
# (cage/Dockerfile, stage `default`) merges the claude and pi recipes' fragments
# onto it with rc-boot-merge. A test that stands in for "what rc reads from the
# stock image" must read that composed file, not the floor one.
#
# rc_default_descriptor <out-path>
#   Writes the composed descriptor to <out-path> by running the real
#   cage/boot/rc-boot-merge (RC_BOOT_DESCRIPTOR points it at the copy), in the
#   Dockerfile's order: claude, then pi. Fails loud (non-zero, stderr) on any
#   merge error, so a broken fragment cannot pass as an empty descriptor.

_RC_DD_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

rc_default_descriptor() {
  local out="${1:?rc_default_descriptor: usage: rc_default_descriptor <out-path>}"
  rm -f "$out"
  cp "${_RC_DD_REPO}/cage/boot/boot.json" "$out" || return 1
  chmod u+w "$out"
  RC_BOOT_DESCRIPTOR="$out" sh "${_RC_DD_REPO}/cage/boot/rc-boot-merge" \
    "${_RC_DD_REPO}/examples/claude/boot-fragment.json" \
    "${_RC_DD_REPO}/examples/pi/boot-fragment.json" >/dev/null || {
      echo "rc_default_descriptor: rc-boot-merge failed composing ${out}" >&2
      return 1
    }
}

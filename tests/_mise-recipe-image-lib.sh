# shellcheck shell=bash
# _mise-recipe-image-lib.sh -- compose examples/mise on a base image, the way its
# README says, and load it into msb. Sourced by the live tests that need a cage with
# mise, which the base image does not carry (rip-cage-0xm8.4).
#
# mise_recipe_image <base-tag> <scratch-tag> <empty-work-dir>
#   0 when <scratch-tag> is in docker and msb; else 1, with the build log's tail on stderr.
# mise_recipe_image_rm <scratch-tag>
#   removes it from both.
_MISE_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mise_recipe_image() {
  local _base="$1" _tag="$2" _dir="$3" _recipe="${_MISE_LIB_DIR}/../examples/mise"
  mkdir -p "$_dir" || return 1
  cp -R "${_recipe}/." "$_dir/" || return 1
  { echo "FROM ${_base}"; cat "${_recipe}/Dockerfile.snippet"; } > "${_dir}/Dockerfile"
  if RC_IMAGE="$_tag" "${_MISE_LIB_DIR}/../rc" build --file "${_dir}/Dockerfile" > "${_dir}/build.log" 2>&1 \
      && docker save "$_tag" -o "${_dir}/img.tar" >> "${_dir}/build.log" 2>&1 \
      && msb load --tag "$_tag" -i "${_dir}/img.tar" >> "${_dir}/build.log" 2>&1; then
    rm -f "${_dir}/img.tar"
    return 0
  fi
  rm -f "${_dir}/img.tar"
  tail -20 "${_dir}/build.log" >&2
  return 1
}

mise_recipe_image_rm() {
  docker image rm -f "$1" >/dev/null 2>&1
  msb image remove -f "$1" >/dev/null 2>&1
  return 0
}

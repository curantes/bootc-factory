#!/usr/bin/env bash
# Print the logically bound images (one per line) declared in a built image.
#
#   scripts/bound-images.sh <image> <version>
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

bound_images "$(local_ref "${1:?image}" "${2:?version}")"

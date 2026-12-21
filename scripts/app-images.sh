#!/usr/bin/env bash
# Print the app images (one per line) embedded in a built image.
#
#   scripts/app-images.sh <image> <version>
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

app_images "$(local_ref "${1:?image}" "${2:?version}")"

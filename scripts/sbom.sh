#!/usr/bin/env bash
# Generate SPDX JSON SBOMs with Syft for a locally built image (its mounted
# root filesystem, minus the duplicate /sysroot object store) and for each
# app image embedded in it, and merge them into the one that gets attested.
#
#   scripts/sbom.sh <image> <version>
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

name=${1:?usage: sbom.sh <image> <version>}
ver=${2:?usage: sbom.sh <image> <version>}
ref=$(local_ref "$name" "$ver")
out=$(outdir "$name" "$ver")

rootfs=$(mount_image "$ref")
trap 'unmount_image "$ref"' EXIT

log "SBOM for $ref"
"${PODMAN[@]}" run --rm --security-opt label=disable \
	-v "$rootfs:/rootfs:ro" -v "$out:/work" "$SYFT_IMAGE" \
	scan dir:/rootfs --exclude './sysroot/**' \
	--source-name "bootc-$name" --source-version "$ver" \
	-o "spdx-json=/work/sbom-full.spdx.json"

# Not a process substitution: its failure would look like "no apps".
apps=$("$REPO_ROOT/scripts/app-images.sh" "$name" "$ver")
app_sboms=()
while read -r app; do
	[[ -n $app ]] || continue
	digest=${app##*:}
	safe=$(basename "${app%%@*}" | tr ':/' '__')-${digest:0:12}
	log "SBOM for app image $app"
	"${PODMAN[@]}" run --rm --security-opt label=disable -v "$out:/work" "$SYFT_IMAGE" \
		scan "registry:$app" --platform "linux/$ARCH" -o "spdx-json=/work/sbom-app-$safe.spdx.json"
	app_sboms+=("$out/sbom-app-$safe.spdx.json")
done <<<"$apps"

# The attested SBOM covers the OS image and the app images inside it (Syft
# can't see into their OCI layouts). It is package-level: ~34k per-file
# entries of a bootc OS would exceed the 16 MB attestation limit. The full
# ones are kept as reports.
rm -f "$out/sbom.spdx.json"  # may be owned by the container user from an earlier run
python3 -I "$REPO_ROOT/scripts/sbom-trim.py" "$out/sbom-full.spdx.json" "$out/sbom.spdx.json" "${app_sboms[@]}"

# GitHub attestations accept predicates up to 16 MB.
size=$(stat -c %s "$out/sbom.spdx.json")
((size < 16 * 1024 * 1024)) || die "SBOM is $((size / 1024 / 1024)) MB; GitHub attestations allow 16 MB"
log "SBOMs in $out"

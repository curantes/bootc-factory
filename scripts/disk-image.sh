#!/usr/bin/env bash
# Build a compressed qcow2 disk image from a (signed) container image with
# image-builder, using the CIS disk layout in disk/qcow2.toml.
#
#   scripts/disk-image.sh <repo>:<tag>[@<digest>] <output.qcow2>
#
# <digest> is what gets installed (default: what the tag points at now).
# <repo>:<tag> is what installed systems follow with `bootc upgrade`, so the
# tag is required: a system installed with a digest there never updates.
# localhost/ images are taken from local storage.
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

usage="usage: disk-image.sh <repo>:<tag>[@<digest>] <output.qcow2>"
ref=${1:?$usage}
dest=${2:?$usage}
track=${ref%%@*}
[[ ${track##*/} == *:* ]] || die "$ref has no tag for installed systems to follow ($usage)"
repo=$(ref_repo "$ref")
# The layout is LVM, and the host's udev has to create /dev/<vg>/<lv>: without
# it bootc fails after minutes with "No filesystem uuid found in target root".
lvm_rules=(/usr/lib/udev/rules.d/*lvm.rules) # no compgen in Nix's bash
[[ -e ${lvm_rules[0]} ]] ||
	die "the host needs LVM's udev rules (Ubuntu: sudo apt install lvm2)"
mkdir -p "$REPO_ROOT/out" # git-ignored, so absent on a fresh checkout
work=$(mktemp -d "$REPO_ROOT/out/disk.XXXXXX")
trap 'sudo rm -rf "$work"' EXIT

if [[ $repo == localhost/* ]]; then
	[[ $ref == "$track" ]] || die "$ref: localhost/ images take a tag only"
	log "Using $track from local storage (systems installed from it can't update)"
else
	source_ref=$track
	[[ $ref == "$track" ]] || source_ref="$repo@${ref#*@}"
	skopeo inspect --raw "docker://$source_ref" >"$work/manifest"
	digest="sha256:$(sha256sum <"$work/manifest" | cut -d' ' -f1)"
	# image-builder looks the image's manifest digest up in local storage,
	# where podman doesn't record an index digest: pull the per-arch manifest.
	if jq -e '.manifests' "$work/manifest" >/dev/null; then
		digest=$(jq -r --arg arch "$ARCH" \
			'[.manifests[] | select(.platform.os == "linux" and .platform.architecture == $arch)][0].digest // empty' "$work/manifest")
		[[ -n $digest ]] || die "$ref has no linux/$ARCH image"
	fi
	log "Installing $repo@$digest, updates follow $track"
	"${PODMAN[@]}" pull -q "$repo@$digest" >/dev/null
	# image-builder records --bootc-ref as the update ref: give it the tag.
	"${PODMAN[@]}" tag "$repo@$digest" "$track"
fi

# bootc install copies logically bound images from the host's root storage
# (osbuild mounts it into the build) and fails if one is missing.
bound=$(bound_images "$track")
for image in $bound; do
	log "Pulling bound image $image"
	"${PODMAN[@]}" pull -q "$image" >/dev/null
done

mkdir -p "$work/output"
"${PODMAN[@]}" run --rm --privileged --pull=missing \
	--security-opt label=type:unconfined_t \
	-v "$REPO_ROOT/disk/qcow2.toml:/blueprint.toml:ro" \
	-v "$work/output:/output" \
	-v /var/lib/containers/storage:/var/lib/containers/storage \
	"$IMAGE_BUILDER_IMAGE" \
	build --blueprint /blueprint.toml --output-dir /output --with-manifest \
	--bootc-ref "$track" --bootc-default-fs xfs qcow2

# A wrong update ref breaks nothing until the first missed update, so check
# what was really installed rather than what we asked for.
manifest=$(sudo find "$work/output" -name '*.osbuild-manifest.json' -print -quit)
[[ -n $manifest ]] || die "image-builder exported no manifest to check"
target=$(sudo cat "$manifest" | jq -r \
	'[.pipelines[].stages[]? | select(.type == "org.osbuild.bootc.install-to-filesystem") | .options["target-imgref"]] | unique | join(" ")')
[[ $target == "$track" ]] || die "installed systems would update from '$target', not $track"
log "Installed systems update from $target"

src=$(sudo find "$work/output" -name '*.qcow2' -print -quit)
[[ -n $src ]] || die "image-builder produced no qcow2"
log "Compressing $src -> $dest"
sudo qemu-img convert -c -O qcow2 "$src" "$dest"
sudo chown "$(id -u):$(id -g)" "$dest"
log "Wrote $dest ($(du -h "$dest" | cut -f1))"

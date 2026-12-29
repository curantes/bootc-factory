#!/usr/bin/env bash
# Build one image for one major version on the host architecture, then
# rechunk it for efficient client updates.
#
#   scripts/build.sh <base|role> <version>
#
# Env: IMAGE_NAMESPACE  where CI publishes; the signature policy must trust it
#      BASE_IMAGE       base image for roles (default: local base build)
#      PODMAN           podman command (default: root podman via sudo)
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

name=${1:?usage: build.sh <image> <version>}
ver=${2:?usage: build.sh <image> <version>}
require_image "$name"
ref=$(local_ref "$name" "$ver")
raw="$ref-raw"

# Hosts would refuse every update from a namespace their policy doesn't list.
policy=images/base/rootfs/etc/containers/policy.json
if [[ -n ${IMAGE_NAMESPACE:-} ]]; then
	jq -e --arg ns "$IMAGE_NAMESPACE" '.transports.docker | has($ns)' "$policy" >/dev/null ||
		die "$policy does not trust $IMAGE_NAMESPACE; change it there and in registries.d/bootc-factory.yaml"
fi

# Local builds may happen before the first commit or with uncommitted changes.
revision=$(git rev-parse --verify -q HEAD || echo uncommitted)
[[ -z $(git status --porcelain 2>/dev/null) ]] || revision+="-dirty"

# Image metadata, set on the final image: the OCI image spec's predefined keys.
declare -A meta=(
	[revision]=$revision
	[created]=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	# Upstream's, inherited, would name AlmaLinux as the distributor.
	[vendor]=${GITHUB_REPOSITORY_OWNER:-local}
)
if [[ -n ${GITHUB_SERVER_URL:-} ]]; then
	meta[source]=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY
	meta[url]=${meta[source]}
fi

if [[ $name == base ]]; then
	upstream=$(upstream_image "$ver")
	pull_verified_upstream "$upstream"
	# Build only from the verified copy, never pull the upstream again. It is
	# stored as repo@digest; the pinned tag is only there for Renovate.
	pull=never
	repo=${upstream%%@*}
	meta[base.name]=$repo
	meta[base.digest]=${upstream#*@}
	upstream="${repo%:*}@${upstream#*@}"
	args=(
		--build-arg "UPSTREAM_IMAGE=$upstream"
		-f images/base/Containerfile .
	)
else
	pull=missing
	base=${BASE_IMAGE:-$(local_ref base "$ver")}
	# A base built in the same CI run is still local, but published by then.
	meta[base.name]=${base%%@*}
	[[ $base != localhost/* || -z ${IMAGE_NAMESPACE:-} ]] || meta[base.name]="$IMAGE_NAMESPACE/bootc-base:$ver"
	args=(--build-arg "BASE_IMAGE=$base" -f "images/roles/$name/Containerfile" "images/roles/$name")
fi

# What the last build step (finalize) needs, mounted into the build and not
# copied: none of it belongs on a host.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
factory=$tmp/factory
mkdir "$factory"
cp lib/factory/finalize "$factory/"
echo "bootc-$name" >"$factory/image-id"
cis_unselect "$name" exception >"$factory/cis-unselect"
args=(--build-context "factory=$factory" "${args[@]}")

log "Building $raw"
"${PODMAN[@]}" build --pull="$pull" -t "$raw" "${args[@]}"
if [[ $name != base ]]; then
	meta[base.digest]=${base#*@}
	[[ $base == *@* ]] || meta[base.digest]=$("${PODMAN[@]}" image inspect --format '{{.Digest}}' "$base")
fi

# Like upstream's: <major.minor>.<date>.<build>. The minor comes from the image,
# because `dnf upgrade` can be ahead of the base. It is only recorded: hosts
# follow the major tag, since a minor gets no updates once the next one is out.
# shellcheck disable=SC2016 # expanded inside the container
minor=$("${PODMAN[@]}" run --rm --network=none --entrypoint /usr/bin/bash "$raw" -c '. /etc/os-release && echo "$VERSION_ID"')
[[ $minor =~ ^$ver\.[0-9]+$ ]] || die "$raw is AlmaLinux '$minor', not $ver"
meta[version]=$minor.$(date -u +%Y%m%d).${GITHUB_RUN_NUMBER:-0}
for key in title description; do
	meta[$key]=$("${PODMAN[@]}" image inspect --format "{{index .Config.Labels \"org.opencontainers.image.$key\"}}" "$raw")
done

# As labels, which bootc and podman show, and as manifest annotations, where the
# spec defines them. Rechunking leaves its own temporary image as base.name.
metadata=(--label "redhat.version-id=$minor")
for key in "${!meta[@]}"; do
	[[ $key == base.* ]] || metadata+=(--label "org.opencontainers.image.$key=${meta[$key]}")
	metadata+=(--annotation "org.opencontainers.image.$key=${meta[$key]}")
done
# Inherited values that describe upstream's image, not this one.
for key in build-date release version; do metadata+=(--unsetlabel "$key"); done

chunked="$ref-chunked"
log "Rechunking into $chunked"
# rpm-ostree from the image itself splits content into stable layers, so
# clients only download what changed.
"${PODMAN[@]}" run --rm --privileged \
	-v /var/lib/containers:/var/lib/containers \
	--entrypoint /usr/bin/rpm-ostree "$raw" \
	compose build-chunked-oci --bootc --format-version=1 \
	--from "$raw" --output "containers-storage:$chunked"

# Rechunking re-creates directories that span several chunks with default
# metadata, undoing CIS permission fixes (e.g. /etc/cron.d 0700 -> 0755).
# Compare ownership/modes before and after, restore any difference in one
# small final layer, and set the image metadata there.
snapshot() {
	"${PODMAN[@]}" run --rm --network=none --entrypoint /usr/bin/find "$1" / -xdev \
		\( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp \) -prune -o \
		\( -type d -o -type f \) -printf '%m %U %G %p\n'
}
fixdir=$tmp/fix
mkdir "$fixdir"
snapshot "$raw" >"$fixdir/before"
snapshot "$chunked" >"$fixdir/after"
python3 -I "$REPO_ROOT/scripts/metadata-fix.py" "$fixdir/before" "$fixdir/after" >"$fixdir/fix.sh"
log "Restoring $(grep -c '^ch' "$fixdir/fix.sh" || true) metadata changes made by rechunking"
printf '%s\n' \
	"FROM $chunked" \
	"RUN --network=none --mount=type=bind,source=fix.sh,target=/run/fix.sh sh -eu /run/fix.sh" \
	>"$fixdir/Containerfile"
"${PODMAN[@]}" build --pull=never "${metadata[@]}" -t "$ref" "$fixdir"
"${PODMAN[@]}" rmi "$raw" "$chunked" >/dev/null

log "Linting $ref"
"${PODMAN[@]}" run --rm "$ref" bootc container lint --fatal-warnings

# Rechunking rewrites the image. A damaged RPM database still lists every
# package, but dependency lookups fail, breaking dnf here and in every image
# built on top (seen by AlmaLinux after a rechunk). Check both databases.
log "Checking the RPM database of $ref"
# shellcheck disable=SC2016 # expanded inside the container
"${PODMAN[@]}" run --rm --network=none --entrypoint /usr/bin/bash "$ref" -euc '
	rpmdb --verifydb
	base_db=/usr/lib/sysimage/rpm-ostree-base-db
	if [[ -d $base_db ]]; then rpmdb --verifydb --dbpath "$base_db"; fi' ||
	die "RPM database of $ref is damaged"
log "Built $ref"

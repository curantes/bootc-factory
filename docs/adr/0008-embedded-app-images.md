# 8. App images embedded in the OS image

Date: 2026-12-04 · Status: accepted · Supersedes [0004](0004-logically-bound-images.md) · Amended by [0010](0010-app-images-with-quadlet-image-units.md): the scripts below are gone

## Context

ADR 0004 shipped apps as Quadlets over logically bound images, pinned by
image index digest. No disk image could be built that way: `bootc install`
(1.16.4) copies bound images out of the host's container storage, and
containers/image refuses any such copy to a digest-pinned destination
("Digest of source image's manifest would not match destination reference"
for an index; "Destination specifies a digest" for a per-arch manifest,
because containers-storage keeps layers uncompressed). Bound images also
need every host to reach the upstream registry on every upgrade, and the
signature policy to accept those repositories unsigned.

## Decision

Ship each app image **inside the OS image**, the pattern the Fedora and RHEL
bootc docs describe for physically bound images:

- Quadlets keep `Image=<repo>:<tag>@sha256:<index digest>` in git, so
  Renovate and the policy-guard rules are unchanged, and are linked from
  `/usr/share/bootc-factory/embedded-images.d/`.
- At build time `finalize` runs `embed-images`: it fetches the pinned index,
  checks its sha256, writes the linux/<arch> manifest digest into the
  quadlet (podman matches a digest against the image's own manifest), and
  copies that image unchanged (`skopeo --preserve-digests`) into an OCI
  layout under `/usr/lib/bootc-factory/images/`.
- At boot `bootc-factory-load-images.service` removes other versions of the
  same repositories from podman's storage, copies in each image that is
  missing, and checks it by digest. Quadlets use `Pull=never` and `Wants=` +
  `After=` the loader: if one image fails to load, the other apps still start.
- Not an additional image store under `/usr`: the bootc docs advise against
  it (the store isn't built to be swapped on each update).

## Consequences

- Disk images install offline; hosts never pull app images, so the
  signature policy no longer accepts any upstream repository unsigned, and
  hosts need no egress to quay.io. The OS image's cosign signature covers
  the apps.
- OS and apps move and roll back together; a rollback re-loads its own app
  images from its `/usr`.
- The OS image grows by the compressed app images (node-exporter ~14 MB;
  measured base image 1.77 → 1.79 GB). An app bump ships a new OS image,
  and rechunking decides how much of it hosts re-download.
- Image builds need registry access for the app images (they already do
  for `dnf`); arch comes from the build host, so multi-arch builds stay
  per-arch.
- Each app image exists twice on a host (OCI layout in `/usr`, unpacked in
  `/var/lib/containers`); the first boot of a deployment spends seconds
  loading it.
- Trivy and Syft scan the embedded refs (`scripts/app-images.sh`) as before.
  The apps' packages are merged into the OS image's attested SBOM, since the
  apps now ship inside it.
- `bound-images.d` is rejected by lint, so a role can't reintroduce the
  install failure.

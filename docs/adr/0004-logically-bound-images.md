# 4. Applications as Quadlet + logically bound images

Date: 2026-11-15 · Status: accepted

## Context

Roles need applications (Prometheus, Alertmanager, node_exporter). EPEL RPMs
lag and add a third-party repo; raw binaries need their own update plumbing.

## Decision

Run applications as Podman **Quadlet** units from upstream images pinned by
digest, declared as bootc **logically bound images**
(`/usr/lib/bootc/bound-images.d/` symlinks). `bootc upgrade` pulls them
before switching, so OS + app versions move and roll back together.
Renovate bumps the digests; the Trivy gate and SBOM step cover them.

Because they are digest-pinned inside the signed OS image, the signature
policy allows those exact repositories without a signature
(`policy.d/*.json`); everything else stays `reject`.

## Consequences

- Git pins each image index (what Renovate updates), but `bootc install`
  copies bound images with `podman image push`, which fails for an index
  digest. So every image build (`finalize` → `pin-bound-images`) fetches the
  pinned index, checks its sha256 and writes the linux/<arch> manifest digest
  into the quadlet, keeping the tag. Built images therefore pin per arch,
  and the Trivy gate and SBOM scan exactly what hosts run. The build needs
  registry access for this, as it already does for `dnf`.
- Disk-image builds must pre-pull bound images into root's container storage:
  `bootc install` copies them from there and fails if one is missing
  (`scripts/disk-image.sh` does).
- Containers run read-only, `NoNewPrivileges`, all capabilities dropped;
  node_exporter needs `SecurityLabelDisable` to read the host filesystem.

# 7. Generic qcow2 disk images with image-builder

Date: 2026-11-15 · Status: accepted

## Decision

- Publish a **generic KVM/QEMU cloud image** (qcow2 with internal
  compression, cloud-init with datasource auto-detection) per image ×
  version × arch, weekly and on demand, as a GitHub Release with
  `SHA256SUMS`, a cosign blob bundle and a provenance attestation.
- Build with **image-builder** (`ghcr.io/osbuild/image-builder`; the
  `image-builder-cli` image is the same build under its pre-merge name):
  `bootc-image-builder` is deprecated and merged into image-builder.
- Disk layout (`disk/qcow2.toml`): LVM with separate `/var`, `/var/log`,
  `/var/log/audit`, `/var/tmp`; free VG space for growth.
- Only images whose container signature verifies are converted.
- image-builder runs privileged and the disk is booted for a test, so a job
  without credentials does both. Separate jobs sign and attest the result, by
  the SHA256 that the build job reports (`_disk-image.yml`, added 2026-12-30).
  The release job publishes exactly the planned disks, and only as signed in
  the same run: the sign job also signs a manifest with the run id, SHA256 and
  file name, which a disk's own signature doesn't cover.

## Consequences

image-builder doesn't work on hosts that load Ubuntu's AppArmor profile
`bwrap-userns-restrict`: it also confines the bwrap inside the privileged
container. `scripts/ci-setup.sh disk-image` unloads it on GitHub-hosted
runners only; elsewhere that is the host administrator's decision.
The host also needs LVM's udev rules (package `lvm2`, preinstalled on
GitHub's runners): image-builder relies on them for the LVM layout.

image-builder records the ref it is given as the installed system's update
source. `scripts/disk-image.sh` therefore pulls by verified digest, hands
image-builder the moving tag (`<repo>:<ver>`), and fails if the manifest's
`target-imgref` is anything else: with a digest there, `bootc upgrade`
silently never finds an update.

`scripts/disk-test.sh` boots each qcow2 twice before it is signed (added
2026-12-26). CI's boot test runs the container image without installing it, so
it can't see what `bootc install` set up. Both boots use UEFI Secure Boot. The
first has no network, which proves the apps start from the disk alone; the
second checks that the host refuses unsigned and wrongly signed updates.

Releases are platform-neutral; any hypervisor/cloud that imports qcow2 over
HTTPS works. GitHub release assets are limited to 2 GiB each.

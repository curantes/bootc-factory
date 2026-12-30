# Adding a role

A role is a bootc image built `FROM` the hardened base. It inherits CIS
hardening, the signature policy, update timers and node_exporter, and gets
its own build matrix, gates, signatures, SBOM, provenance and disk images
automatically.

## 1. Scaffold

```sh
just new-role grafana
```

This copies `images/roles/_template` to `images/roles/grafana`:

| File | Purpose |
|---|---|
| `role.yaml` | name, description, optional `versions` subset, `boot_test` |
| `Containerfile` | `FROM ${BASE_IMAGE}`; **must end with** the `RUN --mount=… finalize` line of the template (lint checks it) |
| `rootfs/` | copied to `/` in the image; the build sets `IMAGE_ID=bootc-<role>` in `os-release` |
| `cis-exceptions.txt` | role-specific CIS exceptions (normally empty) |
| `tests/vm-test.sh` | assertions run as root inside the booted VM |

## 2. Add the application

Prefer **Quadlet + an embedded app image** (see `images/roles/prometheus`
and ADR 0010):

1. Pin the image in `rootfs/usr/share/bootc-factory/app-images.d/<role>.env`:
   a `# renovate:` line and `<APP>=<registry>/<repo>/<app>:<tag>@sha256:<index
   digest>`. The build embeds it as `<app>`, the last part of the repository.
2. In `rootfs/usr/share/containers/systemd/`, copy `prometheus.image` to
   `<app>.image` and change the names, then write `<app>.container` with
   `Image=<app>.image` and `Pull=never`. The host loads the image at boot; no
   registry access or signature-policy entry is needed. Don't use
   `bound-images.d`: lint rejects it.
3. Open ports with `firewall-offline-cmd --add-service=…` in the Containerfile.
   Use firewalld's own service if it has one (`firewall-cmd --get-services`),
   else add a file in `rootfs/usr/lib/firewalld/services/`.
4. Name an app's files after the app, like `tmpfiles.d/<app>.conf` or
   `/usr/share/<app>/` (ADR 0009).
5. Put secrets and per-host config in cloud-init, never in the image. Gate the
   unit with `ConditionPathExists=` on its config. An app that sees the host's
   files or processes gets a user and group of its own, like node_exporter:
   the images' default, 65534, is shared.

RPMs from the AlmaLinux repos are fine too: `RUN dnf -y install …`.

## 3. Test locally

```sh
just build base 10
just build grafana 10
just check grafana 10        # SBOM, Trivy, OpenSCAP, boot test
```

## 4. Open a PR

CI builds only what changed. On merge to `main` the role is published as
`ghcr.io/curantes/bootc-grafana:<ver>`. After the first publish, make the
package public (see `scripts/setup-wizard.sh`, step 8). It is included in the
next weekly disk-image release.

## Rules

- Never weaken a base setting outside `finalize`: `finalize` re-applies CIS.
- Every CIS exception needs a reason and a CODEOWNERS security review.
- Keep `boot_test: true` unless the role truly cannot boot in a plain VM.

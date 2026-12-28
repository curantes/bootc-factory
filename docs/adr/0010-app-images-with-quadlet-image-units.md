# 10. App images loaded by Quadlet `.image` units

Date: 2026-12-28 · Status: accepted · Amends [0008](0008-embedded-app-images.md)

## Context

ADR 0008 embeds the app images in the OS image with two scripts of ours:
`embed-images` at build time and `load-images` on every host. ADR 0009 keeps
such scripts only while upstream has no option. Podman does have one: a Quadlet
`.image` unit can load an OCI layout from disk.

## Decision

The app images still ship inside the OS image, one OCI layout per app under
`/usr/lib/containers-image-cache/`, the directory Fedora's bootc example for
[physically bound images](https://gitlab.com/fedora/bootc/examples/-/tree/main/physically-bound-images)
uses. The example stores `dir:` copies and a `mapping.txt` for its own load
script; we store `oci:` layouts, because those carry the image name that Quadlet
needs. What changes is who puts them there and who loads them:

- **Pins** move from the quadlets to
  `/usr/share/bootc-factory/app-images.d/<base|role>.env`, still
  `<repo>:<tag>@sha256:<index digest>`. Renovate, policy-guard, Trivy and Syft
  read them there.
- **Build:** `finalize` runs one `skopeo copy --preserve-digests` per pin. It
  picks this arch's image from the index and fails if a digest doesn't match,
  so nothing rewrites the pins per arch any more.
- **Host:** `<app>.image` pulls `oci:/usr/lib/containers-image-cache/<app>` into
  Podman's storage, and `<app>.container` names it with `Image=<app>.image`.
  Quadlet makes the container wait for its own image only, so a broken image
  can't stop another app.
- **Cleanup:** every version gets the same name, `localhost/<app>:embedded`.
  Loading another version, after an update or a rollback, takes the name away
  from the old one. `bootc-factory-image-prune.service` then removes it with
  `podman image prune`, once, after all apps have started: Podman stores a new
  image before it names it, so a prune during another app's load could remove
  that app's image.

## Consequences

- No script of ours runs on hosts, and `embed-images` is gone too.
- `podman ps` shows `localhost/<app>:embedded` instead of the version. `podman
  image inspect` still shows upstream's digest; the version is in the `.env`
  file on the host.
- The unit loads its image on every boot, also when it is already there. Podman
  then reuses the stored layers.
- The old version is removed after the new one is loaded, not before, so
  `/var` needs room for both for a moment.
- `podman image prune` removes every untagged image on the host, not only ours.
- Removing an app from the OS image leaves its last image in Podman's storage.
  So do hosts installed before this change, with the images that `load-images`
  stored as `quay.io/prometheus/...`. Remove those once with `podman rmi`.
- If loading fails, the app stays down until the next boot or a `systemctl
  start`, even if the right image is already stored: it never runs another
  version than the OS image ships.

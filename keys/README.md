# Signing keys

`cosign.pub` is the public half of the cosign key that signs every published
image. It is baked into the base image (`/etc/pki/containers/bootc-factory/`)
and named in `images/base/rootfs/etc/containers/policy.json`, so hosts reject
updates that are not signed with it.

- Create it with `scripts/setup-wizard.sh` (private key + password go to the
  `release` environment secrets; keep an offline backup in your password
  manager).
- New keys are RSA-3072. The current one is P-256, which NIST already
  deprecates and disallows for new signatures after 2027, so rotate before
  then. See docs/adr/0002-keyed-cosign-signing.md.
- Rotation: add the new key as `cosign-YYYY.pub` and to `policy.json`, ship
  one release (hosts then trust both), switch the secrets, then remove the old
  `.pub`. See docs/operations.md#key-rotation.

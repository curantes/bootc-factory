# 2. Keyed cosign signatures, provenance for workflow identity

Date: 2026-11-15 · Status: accepted · Amended: 2026-11-21 (keyless signing dropped), 2026-12-31 (RSA-3072 for new keys)

## Context

Hosts must refuse unsigned or foreign updates. `bootc` verifies via
`containers-policy.json` (`sigstoreSigned`). As of late 2026 that policy can
not verify GitHub Actions keyless (Fulcio) certificates: it matches only an
e-mail SAN, while Actions certificates carry a URI SAN
(containers/container-libs#625 is open). We have no cloud KMS.

## Decision

- Sign every published image (index and per-arch, `--recursive`) with a
  **password-protected cosign key pair**. The private key and password are
  secrets of the `release` GitHub environment (deployable from `main` only);
  an offline backup lives in a password manager.
- `keys/*.pub` is baked into the base image and named in the static
  `/etc/containers/policy.json` (default `reject`). During a rotation it lists
  both keys (`keyPaths`), so the new key ships one release ahead. Local-only transports
  (`containers-storage`, `oci`, `oci-archive`) are accepted: they hold content
  already on the machine and are needed by rpm-ostree rechunking and osbuild.
- Workflow identity comes from the GitHub build provenance attestation
  (`actions/attest`, verified with `gh attestation verify
  --signer-workflow … --source-ref refs/heads/main`), not from a keyless cosign signature. Until
  2026-11-21 images were also signed keylessly; nothing verified that
  signature (bootc can't, see above), the provenance already binds the
  digest to the workflow with the same Sigstore trust root, and without
  it the job holding the key no longer needs `id-token: write` once the
  index attestation moves to a job of its own.
- New keys are **RSA-3072**, created with OpenSSL and imported into cosign;
  the P-256 key in use stays until the next rotation, before the end of 2027.
  [NIST](https://csrc.nist.gov/projects/crypto-transitions) (as of
  2026-12-30) deprecates curves below 384 bits, P-256 included, recommends
  moving off them now, and disallows them for new signatures after 2027.
  Signing with a deprecated key until the rotation is an accepted risk.
  RSA-2048 and larger are acceptable through 2028, deprecated from 2029, and
  planned to be disallowed after 2032.
  **Not P-384**: tested on 2026-12-31, the policy check in skopeo 1.25.2
  rejects what cosign 2.6.6 signs with such a key, so hosts would refuse
  every update. That check always uses SHA-256; cosign most likely signs
  with SHA-384 there.
- Pin cosign to **2.x**: cosign 3 stores signatures where podman/bootc do not
  look yet.
- Installed systems enforce signatures from the first boot:
  `/usr/lib/bootc/install/10-bootc-factory.toml` sets
  `enforce-container-sigpolicy`, which `bootc install` records in the
  deployment. (Until 2026-12-26 a unit switched it on after the first boot,
  effective one reboot later.)

## Consequences

- A leaked key + password allows signing; mitigated by environment
  protection, yearly rotation, and build provenance as a second check.
  Revisit KMS or keyless-only once the policy supports URI SANs
  (containers/container-libs#625): then hosts can verify a keyless
  signature themselves.
- RSA-3072 is no post-quantum key. Move to ML-DSA once cosign and the host
  policy both support it, ideally before 2029.

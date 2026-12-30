# 3. Supply chain: gates before promotion, SBOM, SLSA Build L3

Date: 2026-11-15 · Status: accepted

## Decision

Per image × version × arch, in the reusable workflow `_image.yml`:

1. build + rechunk (`rpm-ostree compose build-chunked-oci`)
2. `bootc container lint`
3. SBOM (Syft, SPDX JSON) for the image and each embedded app image,
   merged into the one that is attested
4. **Vulnerability gate** (Trivy): fail on CRITICAL/HIGH with a fix available.
   For the OS image the gate covers distribution packages (RPM advisories);
   Trivy leaves out Go/Python libraries vendored inside AlmaLinux RPMs, since
   their fixes arrive as RPM errata. Embedded app images
   (upstream builds) are gated on everything. Exceptions in `security/trivyignore.yaml`
   require a statement and an expiry. GitHub code scanning gets what Trivy finds
   in the OS and the apps at any severity, exceptions included: an accepted CVE
   stays an open alert until it is fixed. CVEs that AlmaLinux has no fix for
   yet are not listed (Trivy only knows its released errata), so 0 findings in
   the OS means nothing left to update, not no CVEs. For those, scan the
   published SBOM with Grype; on 2026-12-27 it listed about 8,200 for the base,
   7,400 of them in the kernel.
   Scanners read the mounted image root filesystem: after rechunking, files
   are hardlinks into `/sysroot/ostree`, which layer-based scanning skips.
5. **Compliance gate** (OpenSCAP, CIS L2 Server minus documented exceptions)
6. **Boot test** in an ephemeral KVM VM (bcvk) on x86_64

The work is split into jobs so that third-party code never shares a job
with a publishing credential:

1. **build** (read-only token) exports the gated image as an OCI archive
   (artifact, 1 day), with the manifest digest and SBOM hash as job outputs.
   It is the only job that runs RPM scriptlets, scanners or a VM.
2. **sarif** (`security-events`) uploads the Trivy results to code scanning.

Only on `main`, after all gates pass:

3. **push** (`packages`, `id-token`; no checkout) checks the archive and
   SBOM against build's outputs before logging in, pushes the archive
   unchanged (`skopeo --preserve-digests`) as a dated per-arch tag and
   attests provenance + SBOM.
4. **publish** (`release` environment with the cosign key; no `id-token`)
   creates the index from build's digests, signs it with the key, attests
   SBOMs with the key, verifies the signatures as bootc does, and **only
   then** moves `<ver>`, `<minor>-<date>` and `latest`.
5. **attest-index** (`id-token`; no key) attests the index digest from
   publish's output and verifies it with `gh attestation verify`.

Any job in a run can write any artifact, so artifacts carry content only.
Digests that get pushed, signed or attested always come from job outputs.
These have static names: a new version or arch needs a line in `_image.yml`
(the matrix job fails until it has one).

A role builds on the published base only if the base carries our signature
(`scripts/verify-image.sh`), and on `main` on the exact base that the same run
published, if any. Otherwise anyone who can write packages could move the base
tag and have the next role build sign their image.

**Accepted risk: older images.** A signature says nothing about age, and bootc
installs whatever the tag names if it is signed, older or not (tested
2026-12-30 with bootc 1.17.1). So anyone who can write packages can send role
builds and hosts back to an older image of ours, with its known
vulnerabilities, but never to an image we didn't sign. We accept that because
moving the tag back is also how we roll back all hosts (`docs/operations.md`).
A check on the host couldn't tell the two apart, and wouldn't notice a tag
that is held still. So keep `write:packages` to CI, and tokens for a rollback
short-lived. Look at this again for long-lived production hosts: the weekly
update could refuse an image with an older build date unless told otherwise.

The split confines third-party code. It does not confine people or bots
that can push branches here: their pull requests run their own copy of the
workflows and can request `packages: write` or `id-token`. Only the cosign
key is out of their reach (`release` environment, `main` only), so the key
signature is what hosts trust. Pull requests from forks get read-only
tokens.

## Scanner choice: Trivy, not Grype

Evaluated 2026-11-15 on `bootc-base:10` (AlmaLinux 10.2, fully updated).
Trivy: 0 fixable CRITICAL/HIGH, matching `dnf upgrade` ("nothing to do").
Grype on the Syft SBOM: 4,408 findings, mostly noise for a gate:
~3,900 kernel matches from Syft's binary classifier compared against
kernel.org versions (ignores RHEL backports), and 351 RPM matches whose
fixes exist only in the next minor release (`el10_3`), not yet installable
on AlmaLinux. Trivy's AlmaLinux errata data matches the gate's definition
("fix available to us"), so Trivy stays the single gating scanner.

## SLSA

Build and provenance generation happen inside a reusable workflow on
GitHub-hosted runners via `actions/attest`, which GitHub documents as meeting
SLSA v1.0 **Build L3**. Verify with
`gh attestation verify oci://… --repo curantes/bootc-factory --signer-workflow
curantes/bootc-factory/.github/workflows/_image.yml --source-ref refs/heads/main`.
The branch matters too: a pull request from a branch here can run its own copy
of the workflow and attest what it built.
`slsa-github-generator` is unmaintained and not used.

## Hygiene

Actions pinned by SHA, tool images pinned by digest (Renovate),
`permissions: {}` by default, harden-runner (audit), zizmor, actionlint,
shellcheck, branch ruleset with two required checks:
`ci-ok` (every gate) and `policy-guard`.

`renovate.json5` extends a
[preset](https://github.com/curantes/.github/blob/main/renovate-config.json)
that all my repositories share. It is followed unpinned, so a change to it
applies here without a pull request. What may merge without a human is
decided here: the preset has no automerge. `nix flake check` validates the
config, locally and in CI.

`policy-guard` (`scripts/policy-guard.py`, run from the default branch via
`pull_request_target`, never executing PR code) decides who may merge without
an approval: the owner's PRs, and Renovate PRs that only bump a pin, digest or
patch version in the files Renovate maintains. Anything else, including gate
and SBOM tool images and every protected path (`.github/`, `keys/`, `security/`,
`lib/factory/`, CIS exceptions, `factory.yaml`), needs the owner's approval of
the head commit. It backs up `renovate.json5` rather than trusting it: a
misconfigured or tampered automerge rule, here or in the preset, still can't
merge a minor bump or a new mount. It does not stop someone who can push
workflows (a compromised Renovate app could fake any check), and required
approvals stay 0 until there are co-maintainers.

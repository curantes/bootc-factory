# Operations

## Images

| Image | Tags |
|---|---|
| `ghcr.io/curantes/bootc-base` | `9`, `10`, `latest` (= 10), `<minor>-<yyyymmdd>`, `<minor>.<yyyymmdd>.<run>` |
| `ghcr.io/curantes/bootc-<role>` | same scheme |

Hosts follow `10`. The other tags have the form AlmaLinux uses: every build has
its version as a tag, such as `10.3.20261228.42`, which `bootc status` shows
too, and `10.3-20261228` is the latest build of that day. There is no `10.3` tag
on purpose: AlmaLinux stops updating a minor release when the next one is out, so
a host that followed it would get no more security fixes.

Verify before use:

```sh
# containers/image policy with keys/cosign.pub, as bootc and podman verify.
# (cosign verify --key fails here: it prefers the provenance bundle.)
scripts/verify-image.sh ghcr.io/curantes/bootc-base:10
gh attestation verify oci://ghcr.io/curantes/bootc-base:10 --repo curantes/bootc-factory \
  --signer-workflow curantes/bootc-factory/.github/workflows/_image.yml \
  --source-ref refs/heads/main
```

Keep `--signer-workflow` and `--source-ref`: with `--repo` alone, provenance from
any workflow on any branch of the repository passes.

## Creating a VM from the qcow2 release

Download from the latest `disk-*` release and verify:

```sh
sha256sum -c SHA256SUMS --ignore-missing
cosign verify-blob --key https://raw.githubusercontent.com/curantes/bootc-factory/main/keys/cosign.pub \
  --bundle bootc-prometheus-10.3-x86_64.qcow2.sigstore.json bootc-prometheus-10.3-x86_64.qcow2
gh attestation verify bootc-prometheus-10.3-x86_64.qcow2 --repo curantes/bootc-factory \
  --signer-workflow curantes/bootc-factory/.github/workflows/_disk-image.yml \
  --source-ref refs/heads/main
```

Take the key from the repository, as above: whoever could replace a disk in a
release could replace the `cosign.pub` next to it too.

Releases before `disk-20261230-16` were built by `disk-images.yml`: name that
workflow for them.

Any KVM/QEMU platform or cloud that imports qcow2 works; the image uses
cloud-init with datasource auto-detection (NoCloud, ConfigDrive, OpenStack,
…). Boot with **UEFI and Secure Boot**. Example with libvirt and a NoCloud
seed:

```sh
cloud-localds seed.iso docs/examples/base-user-data.yaml
qemu-img create -f qcow2 -F qcow2 -b bootc-base-10.3-x86_64.qcow2 vm1.qcow2 40G
virt-install --name vm1 --memory 4096 --vcpus 2 --import \
  --disk vm1.qcow2 --disk seed.iso,device=cdrom \
  --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes \
  --os-variant almalinux10 --network default --noautoconsole
```

For the `prometheus` role, attach a second disk for data and use
`docs/examples/prometheus-user-data.yaml`: it formats the disk with the label
`promdata` on first boot and adds a systemd mount unit for it. If the disk is
missing, Prometheus and Alertmanager don't start; `systemctl status` says why,
but `systemctl --failed` doesn't list them. Without the mount unit, data stays
on the `/var` LV.

A host set up before 2026-12-28 has no such unit, and its disk was only mounted
on the boot that formatted it. Add `var-lib-prometheus.mount` from the example,
then:

```sh
systemctl daemon-reload
systemctl stop prometheus.service alertmanager.service
systemctl enable --now var-lib-prometheus.mount
systemctl start prometheus.service alertmanager.service
```

Metrics stored on `/var` in the meantime are then hidden below the mount and
still use space: `mount --bind /var /mnt` shows them in `/mnt/lib/prometheus`.

### Console access

Root login is disabled for SSH, and the bootloader has no password (CIS
exception, ADR 0005). **Restrict access to the VM console in your
hypervisor/cloud platform.**

## Updates and reboots

- Sunday 03:00: `bootc-fetch-apply-updates.timer` downloads the update,
  verifies its signature and reboots into it. No update, no reboot.
- Change the window per host:

  ```ini
  # /etc/systemd/system/bootc-fetch-apply-updates.timer.d/50-window.conf
  [Timer]
  OnCalendar=
  OnCalendar=Wed *-*-* 02:00:00
  ```

  Stay clear of the daily AIDE check at 04:05, or it may report the whole
  update as changes.
- A host that is off during its window misses that update until the next one:
  give it a window when it runs.

- Update by hand only: `systemctl mask --now bootc-fetch-apply-updates.timer`,
  then `bootc upgrade --apply` when it suits you.
- Status: `bootc status`. Update now: `bootc upgrade --apply`.

## Rollback

### One host

```sh
bootc rollback && systemctl reboot                       # previous deployment
systemctl mask --now bootc-fetch-apply-updates.timer     # after the reboot
```

Mask the timer only after the reboot: each deployment has its own `/etc`.
Without it, the next window installs the newest image again. Or follow a dated
build instead (kept 90 days; the package page lists the tags, and older builds
have no minor release in theirs: `10-<yyyymmdd>`), and later return to the
moving tag, unmasking the timer first if you masked it:

```sh
bootc switch --enforce-container-sigpolicy --apply ghcr.io/curantes/bootc-base:10.3-20261228
systemctl unmask bootc-fetch-apply-updates.timer
bootc switch --enforce-container-sigpolicy --apply ghcr.io/curantes/bootc-base:10
```

Always pass `--enforce-container-sigpolicy`: `bootc switch` turns enforcement
off without it.

### All hosts

Point the tag that hosts follow back at an older build. They take it like any
update, in their next window or with `bootc upgrade --apply`: bootc installs
whatever the tag names if we signed it, older or not (ADR 0003).

1. Pause CI, and wait for or cancel a run on `main` that is still going.
   Otherwise the next merge or scheduled build moves the tag forward again,
   often the same night: an older image usually has RPM updates waiting.

   ```sh
   gh workflow disable ci.yml
   ```

2. Pick a build from the package page (kept 90 days), check it and move the
   tag. Do this for each affected image: every role has its own. It needs
   `skopeo login ghcr.io` with a token that has `write:packages`; delete that
   token afterwards.

   ```sh
   image=ghcr.io/curantes/bootc-base build=10.3.20261228.213
   scripts/verify-image.sh "$image:$build"
   skopeo copy --all --preserve-digests "docker://$image:$build" "docker://$image:10"
   ```

   `--all --preserve-digests` keeps the digests, and with them the signatures.

3. Fix forward. Pull requests get no checks while CI is paused, so turn it on
   again when the fix is ready, and merge before the hosts' next window:

   ```sh
   gh workflow enable ci.yml
   ```

   If the merge doesn't rebuild the image, run
   `gh workflow run ci.yml -f force=true`.

Only the OS goes back. `/var` stays as it is, so check that the older apps can
read data that the newer ones wrote.
On a Prometheus host, see "Passwords for scraping" first.

## Passwords for scraping

Prometheus sends `node-password` to every host it scrapes, so a compromised
host learns it. It must not open Prometheus or Alertmanager: those use
`scrape-password` (both in `/etc/prometheus/secrets/`).

On a host set up without `node-password`, such as any from before 2026-12-31,
it starts as a copy of `scrape-password`: scraping works, but the two are the
same. To separate them, change only the Prometheus host, not the hosts it
scrapes:

1. Check that `node-password` exists and that the `node` job in
   `/etc/prometheus/prometheus.yml` uses it, as must any other job that scrapes
   other hosts. A host that edited this file keeps its own version.
2. `systemctl stop prometheus.service`. A running Prometheus reads the password
   again for every scrape, and with its old configuration would send the new
   one to every host.
3. Write a new password to `scrape-password`, and its hash
   (`htpasswd -nbBC 10 "" '<password>' | tr -d ':\n'`) to the `prometheus` user
   in `/etc/prometheus/web.yml` and `/etc/alertmanager/web.yml`.
4. `systemctl restart alertmanager.service prometheus.service`

Builds from before 2026-12-31 send `scrape-password` to every host. Before such
a host goes back to one by its tag, edit its `prometheus.yml` (a comment is
enough): an update keeps an edited file. `bootc rollback` is safe, since it
brings back that deployment's own `/etc`.

## Signature enforcement

Systems installed from our images enforce signatures from the first boot
(`/usr/lib/bootc/install/10-bootc-factory.toml`). Check with
`bootc status --json | jq .status.booted.image.image.signature`
→ `"containerPolicy"`.

A host that switched to our image from another one, or was installed before
2026-12-26, may not. Switch it on once; it takes effect after a reboot:

```sh
bootc switch --enforce-container-sigpolicy ghcr.io/curantes/bootc-base:10
```

## Compliance scan on a host

```sh
oscap xccdf eval \
  --profile xccdf_io.github.bootc-factory_profile_cis_host \
  --tailoring-file /usr/share/bootc-factory/cis-host-tailoring.xml \
  --report /root/cis-report.html \
  /usr/share/xml/scap/ssg/content/ssg-almalinux10-ds.xml
```

The host tailoring excludes only accepted-risk `exception` rules, so this
also checks the `deploy-time` rules (partitions, mount options, kargs).

## Key rotation

Yearly, or immediately if the key may be exposed:

1. Create an RSA-3072 key locally, in an empty directory outside the
   repository. Don't use `cosign generate-key-pair` (P-256) or a P-384 key,
   whose signatures hosts reject; see
   [ADR 0002](adr/0002-keyed-cosign-signing.md).

   ```bash
   # The unencrypted key only goes through a pipe; cosign asks for a new password.
   cosign import-key-pair --output-key-prefix cosign \
     --key <(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 2>/dev/null)
   ```

   Save `cosign.key` and its password in your password manager.
2. Commit the new public key as `keys/cosign-<yyyy>.pub` **next to** the old
   one, and in `images/base/rootfs/etc/containers/policy.json` replace
   `"keyPath": "…"` with `"keyPaths": ["…", "…"]` naming both (lint checks
   that it matches `keys/`); merge. Every image now trusts both keys.
3. Check that every host has booted an image that trusts both keys (`bootc
   status`; a host may miss a window): one that only knows the old key
   refuses every later update. Then replace the
   `COSIGN_PRIVATE_KEY` / `COSIGN_PASSWORD` secrets of the `release`
   environment and rename the new key to `keys/cosign.pub` (CI verifies with
   that file), removing the old one, with `policy.json` back to one
   `keyPath`; merge.
4. On compromise: do the same without waiting for the Sunday window. After
   step 2, run `bootc upgrade --apply` on every host before you switch the
   secrets; recreate a host that missed it from a new disk image. Then
   rebuild everything (`workflow_dispatch` with `force`).

## Retention

- Dated image tags: 90 days. Moving tags: never deleted.
- Disk-image releases: 8 weeks.
- `cleanup.yml` is dry-run until `gh variable set CLEANUP_DRY_RUN --body false`.

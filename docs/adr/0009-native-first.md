# 9. Upstream features before our own scripts

Date: 2026-12-26 · Status: accepted

## Context

The image had grown six scripts that ran on every host. Several repeated what
bootc, systemd or Podman already do, and they failed in ways upstream's units
don't: started from a script, bootc must re-execute itself from `$TMPDIR`,
which CIS mounts `noexec`.

## Decision

- **On hosts: no scripts of our own.** Use units, drop-ins, `tmpfiles.d`,
  `sysusers.d`, `kargs.d`, Quadlet and bootc's config files. Units call the
  tools directly.
- **In the image build:** a script only where upstream has no option. The
  table below says what would replace it.
- CI and developer scripts never reach a host and aren't covered.

| Script | Why it exists | Goes away when |
|---|---|---|
| `load-images` (host) | bootc can't install digest-pinned bound images (ADR 0008) | Quadlet `.image` units can load the embedded copy, or bootc fixes bound images |
| `embed-images` | embeds the app images and pins them per arch | with `load-images` |
| `base-setup` | packages, services and signature policy | its steps move to the Containerfile and static files |
| `render-policy.py` | builds `policy.json` from fragments | `policy.json` is a static file |
| `gen-tailoring.py` | turns our exception files into an XCCDF tailoring | `autotailor` (openscap-utils) does it |
| `finalize` | the last step every image shares: hardening, cleanup, lint | stays, but shorter |

Replaced on 2026-12-26: the update timers and reboot script by bootc's own
timer ([0006](0006-update-and-reboot-policy.md)), the script that switched on
signature enforcement by bootc's install config
([0002](0002-keyed-cosign-signing.md)), and the AIDE script by a plain unit.

## Consequences

- `scripts/disk-test.sh` checks the result on an installed system, since we
  now depend on upstream behaviour that can change with a package update.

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
- **Names and paths follow upstream too.** Use what the package ships (firewalld's
  `prometheus` and `prometheus-node-exporter` services), else the path upstream
  documents or uses in its examples, else its naming pattern. Only what exists
  nowhere upstream is called `bootc-factory`: `/usr/share/bootc-factory/`,
  `/usr/libexec/bootc-factory/`, our units and drop-ins.

| Script | Why it exists | Goes away when |
|---|---|---|
| `finalize` | the last step every image shares: hardening, cleanup, lint | stays |

Replaced on 2026-12-26: the update timers and reboot script by bootc's own
timer ([0006](0006-update-and-reboot-policy.md)), the script that switched on
signature enforcement by bootc's install config
([0002](0002-keyed-cosign-signing.md)), the AIDE script by a plain unit,
`base-setup` by Containerfile steps, the generated signature policy by a static
`policy.json`, and our tailoring generator by `autotailor` (openscap-utils).
On 2026-12-28: `load-images` and `embed-images` by Quadlet `.image` units and
`skopeo` ([0010](0010-app-images-with-quadlet-image-units.md)).

## Consequences

- `policy.json` names the registry namespace. A fork or copy of this repository
  must change it there and in `registries.d/`; CI refuses to build otherwise.
- `bootc container lint` runs with `--fatal-warnings`, so new content in `/var`
  or `/boot` fails the build until it is removed or declared in `tmpfiles.d`.
- `scripts/disk-test.sh` checks the result on an installed system, since we
  now depend on upstream behaviour that can change with a package update.

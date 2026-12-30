# 6. Updates in a weekly window

Date: 2026-11-15 · Status: accepted · Amended: 2026-12-26 (bootc's own units)

## Decision

Use bootc's own `bootc-fetch-apply-updates.timer`, with drop-ins:

- The timer runs on Sunday at 03:00. Its service runs `bootc upgrade --apply`,
  which downloads and verifies the update and reboots into it. Without an
  update it does nothing.
- A failed run is retried three times, 10 minutes apart, and each attempt may
  take 30 minutes. After that the host waits for the next window, so a late
  success can't reboot it midweek.
- Hosts and roles change the window with a timer drop-in. Masking the timer
  leaves updates to an operator.
- `bootc-factory-aide-baseline.service` takes a new AIDE baseline once per OS
  image, since every update legitimately changes `/usr`. It compares
  `IMAGE_VERSION` in `os-release`, which `finalize` sets on every build.

Rollback: `bootc rollback` and reboot, or pin a dated tag with `bootc switch`.
After a rollback, mask the timer or the next window installs the newest image
again. To roll back all hosts, move the tag they follow (`docs/operations.md`).

## Consequences

- The download happens inside the window, so the window is a few minutes
  longer. In return nothing is staged beforehand, and an unplanned reboot
  midweek never applies an update.
- A host that is off during its window misses that update. Catching up at the
  next boot (`Persistent=`) would reboot it outside the window.
- The new baseline also accepts any change made in `/etc` before the update.

Until 2026-12-26 two timers of our own staged updates nightly and rebooted on
Sundays, driven by scripts that parsed `bootc status`.

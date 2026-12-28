#!/usr/bin/env bash
# Vulnerability gate with Trivy.
#
# Fails on CRITICAL/HIGH vulnerabilities that have a fixed version:
#   - OS image: distribution packages (RPM advisories). Trivy leaves out
#     Go/Python libraries vendored inside AlmaLinux RPMs: their fixes ship as
#     RPM errata, which the OS scan already covers.
#   - Embedded app images: everything (they are upstream builds).
# Exceptions live in security/trivyignore.yaml (statement + expiry each).
#
# Also writes trivy.sarif for GitHub code scanning: what the same scans find
# at any severity, exceptions included.
#
#   scripts/scan.sh <image> <version>
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

name=${1:?usage: scan.sh <image> <version>}
ver=${2:?usage: scan.sh <image> <version>}
ref=$(local_ref "$name" "$ver")
out=$(outdir "$name" "$ver")
cache="$REPO_ROOT/out/.trivy-cache"
mkdir -p "$cache"

rootfs=$(mount_image "$ref")
trap 'unmount_image "$ref"' EXIT

trivy() {
	"${PODMAN[@]}" run --rm --security-opt label=disable \
		-v "$rootfs:/rootfs:ro" -v "$out:/work" -v "$cache:/cache" \
		-v "$REPO_ROOT/security:/security:ro" \
		"$TRIVY_IMAGE" --cache-dir /cache "$@"
}
os_scan=(rootfs --scanners vuln --skip-dirs /rootfs/sysroot)

rc=0
# No report from an earlier run may pass for this one's.
rm -f "$out/trivy.sarif"
trivy "${os_scan[@]}" --format sarif --output /work/trivy-os.sarif /rootfs
# Gate.
log "Trivy gate: $ref (OS packages)"
trivy "${os_scan[@]}" --pkg-types os \
	--severity CRITICAL,HIGH --ignore-unfixed \
	--ignorefile /security/trivyignore.yaml \
	--exit-code 1 --format table --output /work/trivy-gate.txt /rootfs || rc=1
cat "$out/trivy-gate.txt"

# Not a process substitution: its failure would look like "no apps".
apps=$("$REPO_ROOT/scripts/app-images.sh" "$name" "$ver")
app_reports=() complete=1
while read -r app; do
	[[ -n $app ]] || continue
	digest=${app##*:}
	safe=$(basename "${app%%@*}" | tr ':/' '__')-${digest:0:12}
	if trivy image --platform "linux/$ARCH" --scanners vuln \
		--format sarif --output "/work/trivy-app-$safe.sarif" "$app"; then
		app_reports+=("$(basename "$(ref_repo "$app")")=$out/trivy-app-$safe.sarif")
	else
		complete=0 rc=1
	fi
	log "Trivy gate: app image $app"
	trivy image --platform "linux/$ARCH" --scanners vuln \
		--severity CRITICAL,HIGH --ignore-unfixed \
		--ignorefile /security/trivyignore.yaml \
		--exit-code 1 --format table --output "/work/trivy-gate-$safe.txt" "$app" || rc=1
	cat "$out/trivy-gate-$safe.txt"
done <<<"$apps"

# Also after a failed gate: that is when the findings matter. But not without
# an app's report: its CVEs would look fixed.
if ((complete)); then
	python3 -I "$REPO_ROOT/scripts/sarif-merge.py" \
		"$out/trivy.sarif" "$out/trivy-os.sarif" "${app_reports[@]}"
else
	log "No report for code scanning: an app image could not be scanned"
fi

if ((rc == 0)); then log "Vulnerability gate passed"; else log "Vulnerability gate FAILED"; fi
exit "$rc"

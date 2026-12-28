#!/usr/bin/bash
# Checks for a system installed from a disk image: things an ephemeral VM
# (boot-test.sh) can't show. scripts/disk-test.sh runs this as root INSIDE the
# VM, once on each of two boots: the first without network, the second with.
# Prints one PASS or FAIL line per check and keeps going after a failure.
# shellcheck disable=SC2319 # verdict takes the status of the [[ ]] before it
set -uo pipefail
cd "$(dirname "$0")" || exit 1

verdict() { # <0 = pass> <name> [detail]
	if [[ $1 == 0 ]]; then echo "PASS $2"; else echo "FAIL $2${3:+: $3}"; fi
}

# Started from a script, bootc re-executes itself from $TMPDIR, and /tmp is
# noexec (CIS): use the unit's RuntimeDirectory.
bootc() { TMPDIR=$RUNTIME_DIRECTORY command bootc "$@"; }

# Print a value from `bootc status --json`, given as its path, or null.
status() {
	bootc status --json | python3 -I -c '
import json, sys
value = json.load(sys.stdin)["status"]
for key in sys.argv[1:]:
    value = (value or {}).get(key)
print(value if isinstance(value, str) else json.dumps(value))' "$@"
}

# Where the spare disk is mounted: empty unless the role test uses it.
spare() { findmnt -nro TARGET "$(readlink -f /dev/disk/by-id/virtio-spare)"; }

baseline() { stat -c '%i %Y' /var/lib/aide/aide.db.gz; }

first_boot() {
	local sig sb=/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c
	# Four bytes of attributes, then the value.
	[[ -r $sb && $(od -An -tu1 -j4 -N1 "$sb") -eq 1 ]]
	verdict $? "booted with UEFI Secure Boot"

	sig=$(status booted image image signature)
	[[ $sig == containerPolicy ]]
	verdict $? "signatures enforced from the first boot" "signature mode is $sig"

	(($(stat -c %Y /var/lib/aide/aide.db.gz) >= $(sed -n 's/^btime //p' /proc/stat)))
	verdict $? "AIDE baseline created on the first boot"
	baseline >aide-baseline

	# Known: a new /var is still unlabeled this early in the first boot.
	systemctl reset-failed systemd-random-seed.service 2>/dev/null
	bash ./base.sh
	verdict $? "base checks, offline"
	if [[ -f role.sh ]]; then
		bash ./role.sh
		verdict $? "role checks, offline"
	fi
	spare >spare-mount
}

# The published image is signed correctly, so change what the host expects
# instead. The VM is thrown away afterwards: nothing is restored.
refuses() { # <name> <expected error>
	local out rc staged
	staged=$(status staged)
	out=$(bootc upgrade 2>&1)
	rc=$?
	((rc != 0)) && [[ $(status staged) == "$staged" ]] && grep -q "$2" <<<"$out"
	verdict $? "$1 is refused" "exit $rc, $(tail -n 1 <<<"$out")"
}

second_boot() {
	local q unit failed ref out key
	for q in /usr/share/containers/systemd/*.container; do
		unit=$(basename "$q" .container).service
		# "no" also stands for "never tried to start", which must fail below.
		if [[ $(systemctl show -P ConditionTimestampMonotonic "$unit") != 0 &&
			$(systemctl show -P ConditionResult "$unit") == no ]]; then
			echo "SKIP $unit: not configured on this host"
			continue
		fi
		systemctl is-active --quiet "$unit"
		verdict $? "$unit starts by itself"
	done

	if [[ -s spare-mount ]]; then
		[[ $(spare) == "$(<spare-mount)" ]]
		verdict $? "data disk mounted by itself" "expected on $(<spare-mount), is on: $(spare)"
	fi

	[[ $(baseline) == "$(<aide-baseline)" ]]
	verdict $? "AIDE baseline kept over a reboot of the same image"

	failed=$(systemctl --failed --no-legend --plain | awk '{print $1}' | tr '\n' ' ')
	[[ -z $failed ]]
	verdict $? "no failed units" "$failed"

	ref=$(status booted image image image)
	if [[ $ref == localhost/* ]]; then
		echo "SKIP signature checks: $ref is a local build, no registry to update from"
		return
	fi
	# First with everything in order, or a refusal below proves nothing.
	out=$(bootc upgrade --check 2>&1)
	verdict $? "a signed image is accepted" "$(tail -n 1 <<<"$out")"
	for key in /etc/pki/containers/bootc-factory/*.pub; do
		openssl ecparam -name prime256v1 -genkey -noout | openssl ec -pubout 2>/dev/null >"$key"
	done
	refuses "an image signed with another key" "signature verification failed"
	sed -i 's/use-sigstore-attachments: true/use-sigstore-attachments: false/' \
		/etc/containers/registries.d/bootc-factory.yaml
	refuses "an unsigned image" "signature was required"
}

if [[ ! -e aide-baseline ]]; then first_boot; else second_boot; fi
echo "DONE"

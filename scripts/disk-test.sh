#!/usr/bin/env bash
# Install test: boot a qcow2 disk image (scripts/disk-image.sh) twice in a KVM
# VM and run scripts/vm-checks/ inside it. boot-test.sh boots the container
# image without installing it, so it can't see what `bootc install` set up.
#
#   scripts/disk-test.sh <image> <version> <disk.qcow2>
#
# The disk itself is not changed.
# Env: QEMU_ACCEL (default kvm; tcg works without KVM but is very slow)
#      TIMEOUT per boot (default 10m)
# shellcheck source=lib.sh
source "$(dirname "$0")/lib.sh"

usage="usage: disk-test.sh <image> <version> <disk.qcow2>"
name=${1:?$usage}
ver=${2:?$usage}
disk=$(realpath "${3:?$usage}")
require_image "$name"
out=$(outdir "$name" "$ver")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Boot as docs/operations.md says: UEFI with Secure Boot, Microsoft's keys.
ovmf=/usr/share/OVMF
[[ -e $ovmf/OVMF_CODE_4M.ms.fd ]] ||
	die "the host needs UEFI firmware (Ubuntu: sudo apt install ovmf)"
cp "$ovmf/OVMF_VARS_4M.ms.fd" "$work/vars.fd"

qemu-img create -q -f qcow2 -b "$disk" -F qcow2 "$work/overlay.qcow2"
# An empty disk (/dev/disk/by-id/virtio-spare) for a role that uses a data disk.
qemu-img create -q -f qcow2 "$work/spare.qcow2" 2G

# Root can't log in (CIS), so cloud-init installs a unit that runs the checks
# on every boot, writes to a virtio port and powers off.
cat >"$work/unit" <<'UNIT'
[Unit]
Description=bootc-factory disk test
After=multi-user.target cloud-init.target
SuccessAction=poweroff
FailureAction=poweroff

[Service]
Type=oneshot
RuntimeDirectory=disk-test
ExecStart=/usr/bin/bash /var/lib/disk-test/installed.sh
StandardOutput=file:/dev/virtio-ports/disk-test
StandardError=inherit

[Install]
WantedBy=multi-user.target
UNIT
files=("$work/unit" /etc/systemd/system/disk-test.service)
for f in installed base; do
	files+=("scripts/vm-checks/$f.sh" "/var/lib/disk-test/$f.sh")
done
role_test="$(image_dir "$name")/tests/vm-test.sh"
[[ -f $role_test ]] && files+=("$role_test" /var/lib/disk-test/role.sh)

mkdir "$work/seed"
echo "instance-id: disk-test" >"$work/seed/meta-data"
{
	echo "#cloud-config" # followed by JSON, which is YAML too
	for ((i = 0; i < ${#files[@]}; i += 2)); do
		jq -n --rawfile content "${files[i]}" --arg path "${files[i + 1]}" '{$path, $content}'
	done | jq -s '{
		write_files: .,
		runcmd: [
			["systemctl", "daemon-reload"],
			["systemctl", "enable", "--now", "--no-block", "disk-test.service"]
		]}'
} >"$work/seed/user-data"

rc=0
boot() { # <number> <extra -netdev options>
	local log="$out/disk-test-$1.log" console="$out/disk-test-$1-console.log"
	log "Boot $1 of $disk"
	rm -f "$log" "$console"
	# The seed directory is presented as a FAT disk labelled cidata (NoCloud).
	timeout --foreground "${TIMEOUT:-10m}" qemu-system-x86_64 \
		-machine q35,smm=on -accel "${QEMU_ACCEL:-kvm}" -cpu max -m 4096 -smp 2 \
		-global driver=cfi.pflash01,property=secure,value=on \
		-drive "if=pflash,unit=0,format=raw,readonly=on,file=$ovmf/OVMF_CODE_4M.ms.fd" \
		-drive "if=pflash,unit=1,format=raw,file=$work/vars.fd" \
		-display none -monitor none -serial "file:$console" \
		-drive "file=$work/overlay.qcow2,if=virtio" \
		-drive "if=virtio,read-only=on,format=raw,file.driver=vvfat,file.label=cidata,file.dir=$work/seed" \
		-drive "file=$work/spare.qcow2,if=none,id=spare" -device virtio-blk-pci,drive=spare,serial=spare \
		-netdev "user,id=net$2" -device virtio-net-pci,netdev=net \
		-device virtio-serial-pci -chardev "file,id=report,path=$log" \
		-device virtserialport,chardev=report,name=disk-test ||
		echo "QEMU failed or timed out" >&2
	cat "$log"
	if ! grep -qx 'DONE' "$log"; then
		echo "FAIL boot $1 did not finish; end of its console ($console):"
		tail -n 40 "$console"
		rc=1
	elif grep -q '^FAIL ' "$log"; then
		rc=1
	fi
}
boot 1 ",restrict=on" # no network: the apps must start from the disk alone
boot 2 ""

((rc == 0)) || die "disk test failed (logs: $out/disk-test-*.log)"
log "Disk test passed"

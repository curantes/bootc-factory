#!/usr/bin/bash
# Role test: runs as root INSIDE an ephemeral VM, after scripts/vm-checks/base.sh.
# Gives both services a throwaway TLS config and checks they become ready.
set -euo pipefail

command -v openssl >/dev/null || { echo "openssl missing in image"; exit 1; }
tmp=$(mktemp -d)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
	-subj /CN=localhost -addext subjectAltName=DNS:localhost \
	-keyout "$tmp/tls.key" -out "$tmp/tls.crt" 2>/dev/null

# Group "nobody" on purpose, as in docs/examples/prometheus-user-data.yaml: on
# this host that is gid 99, not the containers' 65534, and the role's tmpfiles
# lines must fix it before the services start.
for svc in prometheus alertmanager; do
	install -d -m 0750 -g nobody "/etc/$svc/tls"
	install -m 0640 -g nobody "$tmp/tls.key" "$tmp/tls.crt" "/etc/$svc/tls/"
	install -m 0640 -g nobody "$tmp/tls.crt" "/etc/$svc/tls/ca.crt"
	printf 'tls_server_config:\n  cert_file: /etc/%s/tls/tls.crt\n  key_file: /etc/%s/tls/tls.key\n' \
		"$svc" "$svc" >"/etc/$svc/web.yml"
	chmod 0640 "/etc/$svc/web.yml" # as in the example
done

# A data disk, set up as in docs/examples/prometheus-user-data.yaml.
# disk-test.sh attaches one and checks it again after a reboot.
if [[ -b /dev/disk/by-id/virtio-spare ]]; then
	disk=$(readlink -f /dev/disk/by-id/virtio-spare)
	mkfs.xfs -q -L promdata "$disk"
else
	truncate -s 512M "$tmp/data.img"
	mkfs.xfs -q -L promdata "$tmp/data.img"
	disk=$(losetup --find --show "$tmp/data.img")
fi
cat >/etc/systemd/system/var-lib-prometheus.mount <<'UNIT'
[Mount]
What=/dev/disk/by-label/promdata
Where=/var/lib/prometheus
Type=xfs
Options=nodev,nosuid,noexec,nofail

[Install]
WantedBy=multi-user.target
UNIT

diagnose() {
	systemctl status --no-pager --full prometheus-image.service alertmanager-image.service var-lib-prometheus.mount || true
	for svc in prometheus alertmanager; do
		systemctl status --no-pager --full "$svc.service" || true
		journalctl -b -u "$svc.service" --no-pager | tail -40
	done
}

systemctl daemon-reload
# Only for the next boot: now the services themselves must pull in the mount.
systemctl enable var-lib-prometheus.mount
systemctl start prometheus.service alertmanager.service || { diagnose; exit 1; }
if [[ $(findmnt -no SOURCE /var/lib/prometheus) != "$disk" ]]; then
	echo "data disk $disk is not mounted"
	diagnose
	exit 1
fi
echo "data disk mounted before the services"

ready() {
	local url=$1
	for _ in $(seq 60); do
		curl -fsk --cacert "$tmp/tls.crt" "$url" >/dev/null 2>&1 && return 0
		sleep 5
	done
	return 1
}
ready https://localhost:9090/-/ready || { journalctl -u prometheus --no-pager | tail -50; exit 1; }
ready https://localhost:9093/-/ready || { journalctl -u alertmanager --no-pager | tail -50; exit 1; }
echo "prometheus and alertmanager are ready"

# node_exporter (started by base.sh) sees the host's files and processes, but
# must not read the apps' secrets, on the host or through their processes.
exporter_reads() { podman exec node-exporter cat "$1" >/dev/null 2>&1; }
exporter_reads /host/etc/os-release || { echo "can't read files as node_exporter"; exit 1; }
for svc in prometheus alertmanager; do
	pid=$(podman inspect --format '{{.State.Pid}}' "$svc")
	exporter_reads "/proc/$pid/status" || { echo "node_exporter doesn't see $svc (pid $pid)"; exit 1; }
	for f in "/host/etc/$svc/web.yml" "/host/etc/$svc/tls/tls.key" "/proc/$pid/root/etc/$svc/tls/tls.key"; do
		! exporter_reads "$f" || { echo "node_exporter can read $f"; exit 1; }
	done
done
echo "node_exporter can't read the apps' secrets"

# rule_files is a glob: Prometheus starts without a word if it matches nothing.
rules=$(curl -fsk https://localhost:9090/api/v1/rules) || { echo "can't list the alert rules"; exit 1; }
for f in /usr/share/prometheus/rules/*.yml; do
	grep -qF "\"/etc/prometheus-baseline/${f##*/}\"" <<<"$rules" ||
		{ echo "alert rules not loaded: $f"; exit 1; }
done
echo "the image's alert rules are loaded"

code=$(curl -sk -o /dev/null -w '%{http_code}' -X POST https://localhost:9090/api/v1/admin/tsdb/snapshot)
[[ $code != 200 ]] || { echo "admin API is enabled"; exit 1; }
echo "admin API disabled (HTTP $code)"

firewall-cmd --permanent --query-service=prometheus
firewall-cmd --permanent --query-service=prometheus-alertmanager

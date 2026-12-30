#!/usr/bin/bash
# Base checks: run as root INSIDE an ephemeral VM for every image.
set -euo pipefail

fail() { echo "FAIL: $*"; exit 1; }
check() { echo "--- $*"; }

# Wait until boot has settled (only this test job left in the queue).
for _ in $(seq 60); do
	(($(systemctl list-jobs --no-legend | wc -l) <= 1)) && break
	sleep 5
done

check "no failed units"
failed=$(systemctl --failed --no-legend --plain | awk '{print $1}')
if [[ -n $failed ]]; then
	for u in $failed; do journalctl -u "$u" --no-pager -n 30; done
	fail "failed units: $failed"
fi

check "SELinux enforcing"
if grep -qw 'selinux=0' /proc/cmdline; then
	# bcvk ephemeral VMs always boot with selinux=0 (virtiofs root cannot
	# carry labels, bootc-dev/bcvk#22). Check what the image controls; the
	# live mode is only verifiable on a real deployment.
	echo "note: booted with selinux=0 (bcvk); checking the image's SELinux config instead"
	grep -qx 'SELINUX=enforcing' /etc/selinux/config || fail "/etc/selinux/config does not set SELINUX=enforcing"
	policy=$(sed -n 's/^SELINUXTYPE=//p' /etc/selinux/config)
	[[ -n $policy && -d /etc/selinux/$policy/policy ]] || fail "SELinux policy '$policy' is not installed"
else
	[[ $(getenforce) == Enforcing ]] || fail "SELinux is $(getenforce)"
fi

check "core services active"
for u in sshd firewalld auditd; do
	systemctl is-active --quiet "$u" || fail "$u not active"
done
# firewalld stays active when it can't load its configuration (a zone that names
# an unknown service is enough), but then ignores all of /etc/firewalld.
[[ $(firewall-cmd --state 2>&1) == running ]] || fail "firewalld could not load its configuration"

check "update policy"
timer=bootc-fetch-apply-updates.timer
systemctl is-enabled --quiet "$timer" || fail "$timer not enabled"
# Exactly one window (a role may move it): upstream's every 8 hours must be gone.
triggers=$(systemctl show -p TimersCalendar -p TimersMonotonic "$timer" | grep -o 'On[A-Za-z]*=[^;]*' || true)
[[ $(wc -l <<<"$triggers") == 1 && $triggers == OnCalendar=* ]] || fail "$timer triggers: $triggers"

check "/tmp is tmpfs with nodev,nosuid,noexec"
opts=$(findmnt -no FSTYPE,OPTIONS /tmp) || fail "/tmp not mounted"
for o in tmpfs nodev nosuid noexec; do [[ $opts == *"$o"* ]] || fail "/tmp: missing $o ($opts)"; done

check "container signature policy: signed registries only"
# tests/test_signature_policy.py checks the base's file; this catches a role
# or package that replaced it.
python3 -I - /etc/containers/policy.json <<'EOF' || fail "policy.json accepts unsigned images"
import json, sys
policy = json.load(open(sys.argv[1]))
local = {"containers-storage", "oci", "oci-archive"}
ok = policy["default"] == [{"type": "reject"}] and policy["transports"].get("docker")
for transport, scopes in policy["transports"].items():
    for reqs in scopes.values():
        kinds = {r["type"] for r in reqs}
        ok = ok and (transport in local or kinds == {"reject"} or kinds == {"sigstoreSigned"})
sys.exit(not ok)
EOF

check "crypto policy is not LEGACY"
[[ $(update-crypto-policies --show) != LEGACY* ]] || fail "crypto policy is LEGACY"

check "sshd: no root login"
sshd -T 2>/dev/null | grep -qx 'permitrootlogin no' || fail "PermitRootLogin is not 'no'"

check "CIS tailoring present"
test -s /usr/share/bootc-factory/cis-host-tailoring.xml || fail "host tailoring missing"

check "no build-time files (ADR 0009)"
extra=$(find /usr/libexec/bootc-factory /usr/share/bootc-factory -mindepth 1 -maxdepth 1 \
	! -name app-images.d ! -name cis-host-tailoring.xml 2>/dev/null || true)
[[ -z $extra ]] || fail "not needed on a host: $extra"
grep -q '^IMAGE_ID=bootc-' /etc/os-release || fail "os-release has no IMAGE_ID"

check "AIDE uses one worker (more hang or corrupt the database, aide#231)"
[[ $(grep -E '^num_workers' /etc/aide.conf) == num_workers=1 ]] || fail "num_workers in /etc/aide.conf"

check "node_exporter runs with the documented setup"
# Group "nobody" on purpose, as in docs/examples/base-user-data.yaml: here
# that is gid 99, not the container's 60910, and the image must fix it.
ne=/etc/node_exporter
install -d -m 0755 "$ne" "$ne/tls"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
	-subj /CN=localhost -addext subjectAltName=DNS:localhost \
	-keyout "$ne/tls/tls.key" -out "$ne/tls/tls.crt" 2>/dev/null || fail "openssl"
printf 'tls_server_config:\n  cert_file: %s/tls/tls.crt\n  key_file: %s/tls/tls.key\n' "$ne" "$ne" >"$ne/web.yml"
chgrp nobody "$ne/web.yml" "$ne/tls/tls.key"
chmod 0640 "$ne/web.yml" "$ne/tls/tls.key"
systemctl daemon-reload
up=""
if systemctl start node-exporter.service; then
	for _ in $(seq 30); do
		curl -fs --cacert "$ne/tls/tls.crt" -o /dev/null https://localhost:9100/metrics && up=1 && break
		sleep 2
	done
fi
if [[ -z $up ]]; then
	journalctl -b -u node-exporter.service --no-pager | tail -30
	fail "node_exporter does not answer"
fi
# The systemd collector needs D-Bus, which has to accept the container's user.
curl -fs --cacert "$ne/tls/tls.crt" https://localhost:9100/metrics | grep '^node_systemd_unit_state' >/dev/null ||
	fail "node_exporter reports no systemd units"
[[ $(stat -c %G "$ne/web.yml") == node-exporter ]] || fail "$ne/web.yml has group $(stat -c %G "$ne/web.yml")"
# docs/examples/base-user-data.yaml opens the port with firewalld's own service.
[[ $(firewall-cmd --permanent --service=prometheus-node-exporter --get-ports) == 9100/tcp ]] ||
	fail "firewalld has no prometheus-node-exporter service for 9100/tcp"

echo "base checks passed"

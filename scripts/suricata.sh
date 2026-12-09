#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z ${PVE_HOST:-} && -z ${SURICATA_REEXEC:-} ]]; then
  SURICATA_REEXEC=1 exec scripts/with-secrets.sh "$PWD/scripts/suricata.sh" "$@"
fi
[[ ${1:-} == install ]] || { echo "usage: suricata.sh install (SURICATA_HOME_NET=[cidr,!ip])" >&2; exit 2; }
: "${PVE_HOST:?set PVE_HOST}"
host=${PVE_HOST%%:*}
[[ $host =~ ^[A-Za-z0-9.-]+$ ]] || { echo "PVE_HOST has unexpected characters" >&2; exit 1; }
home_net=${SURICATA_HOME_NET:?set SURICATA_HOME_NET}
[[ $home_net =~ ^\[[0-9./!,]+\]$ ]] || { echo "SURICATA_HOME_NET must look like [192.0.2.0/24,!192.0.2.9]" >&2; exit 1; }

push() { ssh "root@$host" "pct exec 107 -- tee $2 >/dev/null" <"$1"; }

push proxmox/suricata/threshold.config /etc/suricata/threshold.config
push proxmox/suricata/logrotate /etc/logrotate.d/suricata
ssh -n "root@$host" "pct exec 107 -- mkdir -p /etc/systemd/system/logrotate.timer.d"
push proxmox/suricata/logrotate-timer.conf /etc/systemd/system/logrotate.timer.d/hourly.conf
ssh -n "root@$host" "pct exec 107 -- sed -i 's|^ *HOME_NET:.*|    HOME_NET: \"$home_net\"|' /etc/suricata/suricata.yaml"
ssh -n "root@$host" "pct exec 107 -- suricata -T -c /etc/suricata/suricata.yaml"
ssh -n "root@$host" "pct exec 107 -- systemctl daemon-reload"
ssh -n "root@$host" "pct exec 107 -- systemctl restart suricata"

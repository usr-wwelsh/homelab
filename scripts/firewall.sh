#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z ${PVE_HOST:-} && -z ${FIREWALL_REEXEC:-} ]]; then
  FIREWALL_REEXEC=1 exec scripts/with-secrets.sh "$PWD/scripts/firewall.sh" "$@"
fi
: "${PVE_HOST:?set PVE_HOST}"
host=${PVE_HOST%%:*}
[[ $host =~ ^[A-Za-z0-9.-]+$ ]] || { echo "PVE_HOST has unexpected characters" >&2; exit 1; }
tfvars=${FIREWALL_TFVARS:-tofu/firewall.auto.tfvars}
settle=${FIREWALL_SETTLE:-6}

sshc() { ssh ${PVE_SSH_OPTS:-} "$@"; }

arm() {
  sshc -n "root@$host" "systemd-run --unit=fw-deadman --on-active=300 sh -c \"sed -i 's/^enable: 1/enable: 0/' /etc/pve/firewall/cluster.fw && pve-firewall restart\""
}
disarm() { sshc -n "root@$host" "systemctl stop fw-deadman.timer"; }
rollback() {
  sshc -n "root@$host" "sed -i 's/^enable: 1/enable: 0/' /etc/pve/firewall/cluster.fw && pve-firewall restart; systemctl stop fw-deadman.timer || true"
}
settle() { [[ $settle -eq 0 ]] || sleep "$settle"; }
finish() {
  if scripts/verify-firewall.sh "$1"; then
    disarm
    echo "$1: verified, dead-man switch disarmed"
  else
    rollback
    echo "$1: verification failed, datacenter firewall rolled back" >&2
    exit 1
  fi
}

case ${1:-} in
  enable-host)
    arm
    sshc "root@$host" "cat > /etc/pve/firewall/cluster.fw && pve-firewall restart" <proxmox/firewall/cluster.fw
    settle
    finish host
    ;;
  enable-vm)
    name=${2:-}
    [[ $name == sites || $name == cloudflared ]] || { echo "usage: firewall.sh enable-vm sites|cloudflared" >&2; exit 2; }
    grep -E '^firewall_enforced[[:space:]]*=' "$tfvars" | grep -q "\"$name\"" \
      || { echo "$name is not in firewall_enforced in $tfvars, add it there first so the record matches" >&2; exit 1; }
    arm
    tofu -chdir=tofu apply -auto-approve
    if [[ $name == sites ]]; then
      sshc -n "root@$host" "/var/lib/vz/snippets/suricata-mirror.sh 202 post-start"
    fi
    settle
    finish "$name"
    ;;
  rollback)
    rollback
    ;;
  *)
    echo "usage: firewall.sh enable-host | enable-vm sites|cloudflared | rollback" >&2
    exit 2
    ;;
esac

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
  if scripts/verify-firewall.sh "$@"; then
    disarm
    echo "$*: verified, dead-man switch disarmed"
  else
    rollback
    echo "$*: verification failed, datacenter firewall rolled back" >&2
    exit 1
  fi
}
declare -A ctid=([adguard]=100 [forgejo]=101 [runner]=104 [turbolab]=105 [npm]=106 [suricata]=107)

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
  enable-ct)
    name=${2:-}
    [[ -n ${ctid[$name]:-} ]] || { echo "usage: firewall.sh enable-ct adguard|forgejo|runner|turbolab|npm|suricata" >&2; exit 2; }
    id=${ctid[$name]}
    grep -E '^firewall_enforced[[:space:]]*=' "$tfvars" | grep -q "\"$name\"" \
      || { echo "$name is not in firewall_enforced in $tfvars, add it there first so the record matches" >&2; exit 1; }
    arm
    sshc -n "root@$host" "n=\$(pct config $id | sed -n 's/^net0: //p'); case \$n in *firewall=1*) ;; *) pct set $id --net0 \"\$n,firewall=1\" ;; esac"
    tofu -chdir=tofu apply -auto-approve
    ip=$(sshc -n "root@$host" "pct exec $id -- ip -4 -o addr show dev eth0 | awk '{sub(/\\/.*/,\"\",\$4); print \$4; exit}'")
    [[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { rollback; echo "$name: could not find the container address, rolled back" >&2; exit 1; }
    settle
    finish ct "$name" "$ip"
    ;;
  rollback)
    rollback
    ;;
  *)
    echo "usage: firewall.sh enable-host | enable-vm sites|cloudflared | enable-ct NAME | rollback" >&2
    exit 2
    ;;
esac

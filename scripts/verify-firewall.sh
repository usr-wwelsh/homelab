#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=${1:-}
[[ $stage == host || $stage == sites || $stage == cloudflared ]] || { echo "usage: verify-firewall.sh host|sites|cloudflared" >&2; exit 2; }
: "${PVE_HOST:?set PVE_HOST}"
pve=${PVE_HOST%%:*}
[[ $pve =~ ^[A-Za-z0-9.-]+$ ]] || { echo "PVE_HOST has unexpected characters" >&2; exit 1; }
tfvars=${FIREWALL_TFVARS:-tofu/firewall.auto.tfvars}

val() {
  local v
  v=$(sed -nE "s/^$1[[:space:]]*=[[:space:]]*\"([0-9]{1,3}(\.[0-9]{1,3}){3})\"[[:space:]]*$/\1/p" "$tfvars" | head -1)
  [[ -n $v ]] || { echo "$1 missing or not an IPv4 address in $tfvars" >&2; exit 1; }
  echo "$v"
}

tcp_open() { timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }

fail=0
bad() { echo "verify $stage: $1" >&2; fail=1; }

for h in vitals research omnimux; do
  code=$(env -u SSL_CERT_FILE curl -s -o /dev/null -m10 -w '%{http_code}' --doh-url https://1.1.1.1/dns-query "https://$h.wwel.sh/" || true)
  [[ $code == 200 ]] || bad "$h.wwel.sh answered $code, expected 200"
done

case $stage in
  host)
    code=$(curl -sk -o /dev/null -m5 -w '%{http_code}' "https://$pve:8006/" || true)
    [[ $code == 200 ]] || bad "proxmox ui on 8006 answered $code, the management rule must stay open"
    tcp_open "$pve" 111 && bad "port 111 is still open, the host firewall is not enforcing"
    ;;
  sites)
    sites=$(val sites_ip)
    tcp_open "$sites" 22 || bad "ssh to the sites VM from the dev machine is blocked"
    tcp_open "$sites" 8080 && bad "8080 on the sites VM is open to the dev machine, only cloudflared may reach it"
    if ssh -o BatchMode=yes -o ConnectTimeout=5 sites-vm true >/dev/null 2>&1; then
      p=$(val pve_host_ip)
      ssh -o BatchMode=yes -o ConnectTimeout=5 sites-vm "curl -sI -m8 https://ghcr.io >/dev/null && timeout 3 bash -c '</dev/tcp/$p/8006' && ! timeout 3 bash -c '</dev/tcp/$p/22'" \
        || bad "sites VM egress is wrong: ghcr.io 443 and the proxmox api must work, ssh to the host must not"
    else
      echo "verify $stage: WARN skipped the egress checks, ssh sites-vm is not reachable" >&2
    fi
    ;;
  cloudflared) ;;
esac

exit $fail

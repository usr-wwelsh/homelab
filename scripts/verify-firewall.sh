#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=${1:-}
ct=
if [[ $stage == ct ]]; then
  ct=${2:-}
  ctip=${3:-}
  [[ $ct =~ ^(adguard|forgejo|runner|turbolab|npm|suricata)$ ]] || { echo "usage: verify-firewall.sh ct adguard|forgejo|runner|turbolab|npm|suricata <ip>" >&2; exit 2; }
  [[ $ctip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || { echo "verify ct: bad container address" >&2; exit 2; }
elif [[ $stage != host && $stage != sites && $stage != cloudflared ]]; then
  echo "usage: verify-firewall.sh host|sites|cloudflared|ct <name> <ip>" >&2; exit 2
fi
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
  ct)
    declare -A open=([adguard]="22 53 80" [forgejo]="22 3000" [runner]="22" [turbolab]="22" [npm]="22 80 443 81" [suricata]="22 5636")
    declare -A host_blocked=([adguard]="22" [forgejo]="22" [runner]="22" [turbolab]="22" [npm]="22 81" [suricata]="22")
    for p in ${open[$ct]}; do
      tcp_open "$ctip" "$p" || bad "$ct port $p is not reachable from the dev machine"
    done
    for p in ${host_blocked[$ct]}; do
      ssh ${PVE_SSH_OPTS:-} "root@$pve" "timeout 3 bash -c 'exec 3<>/dev/tcp/$ctip/$p'" >/dev/null 2>&1 \
        && bad "the proxmox host can still reach $ct port $p, only the dev machine may, so the firewall is not enforcing"
    done
    if [[ $ct == adguard ]]; then
      python3 -c 'import socket,sys;q=bytes.fromhex("beef01000001000000000000076578616d706c6503636f6d0000010001");s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.settimeout(3);s.sendto(q,(sys.argv[1],53));d=s.recv(512);sys.exit(0 if d[:2]==q[:2] and d[3]&15==0 else 1)' "$ctip" \
        || bad "adguard does not answer dns over udp, the whole lan depends on it"
    fi
    ;;
esac

exit $fail

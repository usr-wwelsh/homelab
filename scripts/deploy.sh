#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z ${PVE_HOST:-} && -z ${DEPLOY_REEXEC:-} ]]; then
  DEPLOY_REEXEC=1 exec scripts/with-secrets.sh "$PWD/scripts/deploy.sh" "$@"
fi
case ${1:-} in
  sites) names=(sites) ;;
  cloudflared) names=(cloudflared) ;;
  all) names=(cloudflared sites) ;;
  *) echo "usage: deploy.sh sites|cloudflared|all" >&2; exit 2 ;;
esac
: "${PVE_HOST:?set PVE_HOST}"
host=${PVE_HOST%%:*}
[[ $host =~ ^[A-Za-z0-9.-]+$ ]] || { echo "PVE_HOST has unexpected characters" >&2; exit 1; }
declare -A vmid=([cloudflared]=201 [sites]=202)

ctl=$(mktemp -d)
trap 'rm -rf "$ctl"' EXIT
sshc() { ssh -o ControlMaster=auto -o ControlPath="$ctl/c" -o ControlPersist=60 "$@"; }

tofu -chdir=tofu apply

for name in "${names[@]}"; do
  id=${vmid[$name]}
  snippet=/run/deploy-$name.ign
  if [[ $name == sites ]]; then
    sshc "root@$host" "cat > /var/lib/vz/snippets/suricata-mirror.sh && chmod 755 /var/lib/vz/snippets/suricata-mirror.sh && qm set $id --hookscript local:snippets/suricata-mirror.sh && /var/lib/vz/snippets/suricata-mirror.sh $id post-start" <proxmox/hookscripts/suricata-mirror.sh
  fi
  status=$(sshc -n "root@$host" "qm status $id")
  if [[ $status != "status: stopped" ]]; then
    echo "$name (VM $id) is not stopped, skipping" >&2
    continue
  fi
  "scripts/render-$name.sh" | sshc "root@$host" "umask 077; trap 'rm -f $snippet' EXIT; cat > $snippet && qm set $id --args '-fw_cfg name=opt/com.coreos/config,file=$snippet' && qm start $id && qm set $id --delete args"
done

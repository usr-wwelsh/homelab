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
  snippet=/var/lib/vz/snippets/$name.ign
  status=$(sshc -n "root@$host" "qm status $id")
  if [[ $status != "status: stopped" ]]; then
    echo "$name (VM $id) is not stopped, skipping" >&2
    continue
  fi
  "scripts/render-$name.sh" | sshc "root@$host" "umask 077 && cat > $snippet"
  sshc -n "root@$host" "qm set $id --args '-fw_cfg name=opt/com.coreos/config,file=$snippet' && qm start $id; rc=\$?; rm -f $snippet; exit \$rc"
done

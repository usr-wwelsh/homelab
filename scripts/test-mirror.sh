#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
script=$PWD/proxmox/hookscripts/suricata-mirror.sh
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
export STUB_LOG=$t/log

for c in tc ethtool; do
  printf '#!/usr/bin/env bash\necho "%s $*" >>"$STUB_LOG"\n' "$c" >"$t/bin/$c"
done
cat >"$t/bin/ip" <<'STUB'
#!/usr/bin/env bash
[[ $1 == link && $2 == show ]] || exit 0
case $3 in
  tap202i0) [[ ${VM202:-running} == running ]] ;;
  veth107i1) [[ ${CT107:-running} == running ]] ;;
  *) exit 1 ;;
esac
STUB
cat >"$t/bin/qm" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "status 202") echo "status: ${VM202:-running}" ;;
  "config 201") echo "net0: virtio=02:00:00:AA:BB:CC,bridge=vmbr0,firewall=1" ;;
esac
STUB
cat >"$t/bin/pct" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "status 107") echo "status: ${CT107:-running}" ;;
  "exec 107") echo "pct $*" >>"$STUB_LOG" ;;
esac
STUB
chmod +x "$t/bin/"*

run() { : >"$STUB_LOG"; PATH=$t/bin:$PATH bash "$script" "$@" >/dev/null 2>&1; }
saw() { grep -qE -- "$1" "$STUB_LOG"; }
expect() { local d=$1; shift; "$@" || { echo "mirror: $d"; fail=1; }; }
refute() { local d=$1; shift; "$@" && { echo "mirror: $d"; fail=1; }; return 0; }

[ -f "$script" ] || { echo "mirror: $script is missing"; exit 1; }

run 202 post-start
expect "sites VM start mirrors the cloudflared hop to the suricata veth" saw 'tc filter add dev tap202i0 .*mirred egress mirror dev veth107i1'
expect "frames from cloudflared are matched by source mac" saw 'tap202i0 parent 1: .*flower src_mac 02:00:00:aa:bb:cc'
expect "frames to cloudflared are matched by destination mac" saw 'tap202i0 parent ffff: .*flower dst_mac 02:00:00:aa:bb:cc'
refute "sites VM start must not touch nic0" saw 'dev nic0'
expect "existing tap qdiscs are cleared first so reruns do not stack" saw 'tc qdisc del dev tap202i0'

run 202 pre-start
refute "only post-start installs the mirror" saw 'tc '
run 202 post-stop
refute "post-stop installs nothing" saw 'tc '

CT107=stopped run 202 post-start
refute "no mirror target, no tc rules" saw 'tc filter'

run 107 post-start
expect "suricata start keeps the nic0 mirror" saw 'tc filter add dev nic0 parent ffff: .*mirred egress mirror dev veth107i1'
expect "suricata start restores the tap mirror for a running sites VM" saw 'tc filter add dev tap202i0 '
expect "mirror interface is promiscuous with offloads off" saw 'pct exec 107 -- ip link set mirrorAD up promisc on'

VM202=stopped run 107 post-start
expect "suricata start with sites VM down still mirrors nic0" saw 'tc filter add dev nic0 '
refute "suricata start with sites VM down must not touch its tap" saw 'dev tap202i0'

run 150 post-start
refute "other guests are ignored" saw 'tc '

exit $fail

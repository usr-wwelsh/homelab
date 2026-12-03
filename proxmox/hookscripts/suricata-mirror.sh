#!/bin/bash
[ "$2" = post-start ] || exit 0

IDS=107
SITES=202
CLOUDFLARED=201
NIC=nic0
V=veth107i1
TAP=tap${SITES}i0

mirror_nic() {
  tc qdisc del dev $NIC ingress 2>/dev/null
  tc qdisc del dev $NIC root 2>/dev/null
  tc qdisc add dev $NIC handle ffff: ingress
  tc filter add dev $NIC parent ffff: protocol all matchall action mirred egress mirror dev $V
  tc qdisc add dev $NIC handle 1: root prio
  tc filter add dev $NIC parent 1: protocol all matchall action mirred egress mirror dev $V
  pct exec $IDS -- ip link set mirrorAD up promisc on
  pct exec $IDS -- ethtool -K mirrorAD gro off lro off
  ethtool -K $NIC gro off tso off gso off
  ethtool -K $V gro off tso off gso off
  pct exec $IDS -- ethtool -K eth0 tso off gso off gro off
  pct exec $IDS -- ethtool -K mirrorAD tso off gso off
}

mirror_hop() {
  ip link show $TAP >/dev/null 2>&1 || return 0
  ip link show $V >/dev/null 2>&1 || return 0
  mac=$(qm config $CLOUDFLARED | sed -nE 's/^net0: [a-z0-9]+=([0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}).*/\1/p' | tr A-F a-f)
  [[ $mac =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || { echo "no mac for VM $CLOUDFLARED, hop not mirrored" >&2; return 0; }
  tc qdisc del dev $TAP ingress 2>/dev/null
  tc qdisc del dev $TAP root 2>/dev/null
  tc qdisc add dev $TAP handle ffff: ingress
  tc filter add dev $TAP parent ffff: protocol all flower dst_mac "$mac" action mirred egress mirror dev $V
  tc qdisc add dev $TAP handle 1: root prio
  tc filter add dev $TAP parent 1: protocol all flower src_mac "$mac" action mirred egress mirror dev $V
}

case $1 in
  $IDS) mirror_nic; mirror_hop ;;
  $SITES) mirror_hop ;;
esac
exit 0

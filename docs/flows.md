# Allowed flows

Default deny everywhere. Anything not listed is dropped. Enforced by the Proxmox firewall, rules defined in `tofu/`.

Internal addresses are not in this repo. Rules reference named aliases (`adguard`, `pve_host`, `dev_machine`) whose values live in a gitignored `tofu/*.auto.tfvars`.

| # | Source | Destination | Port | Why |
|---|---|---|---|---|
| 1 | Internet | Cloudflare edge | 443 | Public entry |
| 2 | cloudflared VM | Cloudflare edge | 7844/udp, 7844/tcp | Tunnel (QUIC, http2 fallback) |
| 3 | cloudflared VM | sites VM | 8080/tcp | Proxy to nginx |
| 4 | dev machine (Tailscale subnet route) | sites VM | 22/tcp | Key-only SSH |
| 5 | dev machine (Tailscale subnet route) | sites VM | OpenObserve UI | Local-only dashboards, 5080/tcp from the dev machine only |
| 6 | sites VM | ghcr.io, docker.io | 443 | Image pulls (vitalSVG from ghcr.io, nginx from docker.io, both digest-pinned or tag-promoted) |
| 7 | both VMs | `adguard` | 53/udp, 53/tcp | Resolution (LAN exception, this host only) |
| 8 | sites VM | config repo host | 443 | Signed config sync |
| 9 | sites VM | Proxmox API (`pve_host`) | 8006 | vitalSVG, PVEAuditor token only |
| 10 | sites VM | CT107 | log port | One-way audit/journald push |
| 11 | both VMs | KVM host clock | none | Time sync over the KVM PTP clock (chrony `PHC0`), no network path. The Fedora NTP pool is a blocked fallback |
| 12 | both VMs | updates.coreos.fedoraproject.org | 443 | Zincati update check |
| 13 | both VMs | quay.io | 443 | OS image pull (`ostree-image-signed:docker://quay.io/fedora/fedora-coreos:stable`). Update polling verified; the first real pull is not yet observed |
| 14 | cloudflared VM | docker.io | 443 | Image pull for cloudflared, digest-pinned |
| 15 | CT107 | sites VM | 5080/tcp | Suricata alert push (Vector on CT107 to OpenObserve, own non-root user) |

Explicitly denied: sites VM to cloudflared VM (any), cloudflared VM to anything else not listed, VM to LAN except #7, #9, #10.

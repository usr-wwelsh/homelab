# Allowed flows

Default deny everywhere. Anything not listed is dropped. Enforced by the Proxmox firewall, rules defined in `tofu/`.

| # | Source | Destination | Port | Why |
|---|---|---|---|---|
| 1 | Internet | Cloudflare edge | 443 | Public entry |
| 2 | cloudflared VM | Cloudflare edge | 7844 | Tunnel |
| 3 | cloudflared VM | sites VM | 80/tcp | Proxy to nginx |
| 4 | dev machine (Tailscale subnet route) | sites VM | 22/tcp | Key-only SSH |
| 5 | dev machine (Tailscale subnet route) | sites VM | OpenObserve UI | Local-only dashboards |
| 6 | sites VM | ghcr.io | 443 | Image pulls |
| 7 | sites VM | DNS | 53 | Resolution |
| 8 | sites VM | config repo host | 443 | Signed config sync |
| 9 | sites VM | Proxmox API | 8006 | vitalSVG, PVEAuditor token only |
| 10 | sites VM | CT107 | log port | One-way audit/journald push |

Explicitly denied: sites VM to cloudflared VM (any), cloudflared VM to anything else, VM to LAN.

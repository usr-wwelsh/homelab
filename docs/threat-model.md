# Threat model

## Assets

- Cloudflare tunnel token
- Proxmox API token (read-only, PVEAuditor)
- Navidrome DB and music library
- Integrity of the Proxmox host and the rest of the LAN
- Audit evidence

## Attackers

- Internet scanners and opportunistic exploitation of web apps
- Targeted attacker with RCE in a site container
- Supply chain: malicious image or dependency
- Compromised dev machine or stolen signing key

## Trust boundaries

| Boundary | Control |
|---|---|
| Internet to cloudflared VM | Cloudflare edge filtering, tunnel only, no inbound ports |
| cloudflared VM to sites VM | Port 8080 only, nginx rate limits, Suricata mirror |
| Container to host | Rootless podman, SELinux, auditd |
| VM to Proxmox host | Separate kernel (the reason for moving off LXC) |
| VM to LAN | Default-deny egress allowlist |
| Git to VM | SSH-signed commits, verified against baked-in allowed_signers |

## Key decisions

- Tunnel token lives only in the cloudflared VM; an LXC escape would have landed on the host kernel.
- No automated Proxmox credential on any VM; VM builds are manual.
- Logs the sites VM can delete are mirrored one-way to CT107.
- No orchestrator: no control plane to attack.

## Residual risk

- Compromised sites VM can still serve malicious content until noticed.
- Single Proxmox host is a single point of failure and of trust.
- Cloudflare is a trusted third party.
- Egress allowlists for ghcr.io, Cloudflare and FCOS image hosts are IP-based on CDNs, so exfiltration to any endpoint behind the same CDN is not blocked.

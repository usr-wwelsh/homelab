# Threat model

## Assets

- Cloudflare tunnel token
- Proxmox API token for vitalSVG (read-only, PVEAuditor)
- Proxmox API token for OpenTofu (VM management, scoped to /vms and two storages)
- age private key that decrypts `secrets.enc.yaml`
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
- No Proxmox credential beyond the read-only vitalSVG token on any VM. The OpenTofu token lives only on the dev machine. Delivering Ignition through `qm set --args` (fw_cfg) is restricted by Proxmox to root@pam, so an API token cannot do it and OpenTofu cannot own that step; `scripts/deploy.sh` does it over root SSH from the dev machine instead.
- Secrets are committed only as sops + age ciphertext (`secrets.enc.yaml`). The age key stays off the repo and off every VM; decryption happens on the dev machine at deploy time.
- nginx sets `set_real_ip_from 0.0.0.0/0` to trust `CF-Connecting-IP`. This is safe only because flow 3 admits the cloudflared VM alone to port 8080; if that rule is dropped, any client can spoof its address and bypass the rate limits.
- Config sync trusts only the `allowed_signers` file baked into Ignition, never one fetched from the repo. It verifies the tip commit's SSH signature, refuses anything that does not descend from the last applied commit (no replay of old signed commits), dry-runs quadlets and `nginx -t` before touching live files, and rolls back if the restarted units are not active. The script itself and the trust root change only through a rebuild.
- App releases: a tag in an app repo builds, scans and pushes `:stable`; `podman-auto-update` pulls it. Image signatures are not verified, so a compromised app repo or ghcr token ships code to the VM. Pin by digest in a signed commit for anything that should not auto-update.
- Logs the sites VM can delete are mirrored one-way to CT107.
- No orchestrator: no control plane to attack.

## Residual risk

- Compromised sites VM can still serve malicious content until noticed.
- Single Proxmox host is a single point of failure and of trust.
- Cloudflare is a trusted third party.
- The rendered Ignition (tunnel token, read-only Proxmox token) is streamed over SSH to a tmpfs file under `/run` on the Proxmox host and deleted on any exit once the VM has started, never written to disk on either machine (`scripts/deploy.sh`). During that window it sits in plaintext in host memory, mode 0600.
- The age private key is the single secret that unlocks every committed secret. Git history is permanent, so a leaked key exposes every past version; recovery is rotating every secret in `secrets.enc.yaml`. The passphrase-encrypted backup of the key must stay off the Proxmox host and the VMs.
- Deploys use root SSH to the Proxmox host from the dev machine, so a compromised dev machine can already reach everything.
- Egress allowlists for ghcr.io, docker.io, Cloudflare and FCOS image hosts are IP-based on CDNs, so exfiltration to any endpoint behind the same CDN is not blocked.

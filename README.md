# homelab

[![Read about the commits](https://img.shields.io/badge/commits-code%20blog-1a1a1a?style=flat-square)](https://wwel.sh/digest.html?repo=homelab)

Hardened, declarative hosting for public sites on a Proxmox homelab. Public workloads run in their own Fedora CoreOS VMs instead of sharing the host kernel through LXCs. Everything is code: OpenTofu provisions, Butane/Ignition configures, rootless podman quadlets run the services.

Status: groundwork only, nothing deployed.

## Traffic path

```
Cloudflare -> cloudflared VM (1 GB, no sshd) -> sites VM (6 GB): nginx -> containers
                                                    |
                     Suricata (CT107) <- tc mirror of the plaintext hop
```

## Goals

- Kernel isolation for anything internet-facing
- Minimal attack surface: immutable OS, rootless containers, no orchestrator, no EDR agent
- Default-deny network: Proxmox firewall rules kept in OpenTofu, allowlisted egress
- No standing credentials: VMs are built only by a manual `tofu apply` from the dev machine
- Signed config: VMs pull the repo and verify the commit's SSH signature before applying
- Tamper-resistant evidence: host audit logs pushed one-way to a separate box

## Layout

| Path | Purpose |
|---|---|
| `docs/vision.md` | Full design |
| `docs/threat-model.md` | Assets, attackers, boundaries, mitigations |
| `docs/flows.md` | Allowed network flows (firewall source of truth) |
| `tofu/` | OpenTofu: VMs, disks, firewall |
| `butane/` | Butane to Ignition: per-VM OS config |
| `scripts/check.sh` | Local and CI validation |

## Build order

- [ ] Hand-built FCOS VMs running vitalSVG via cloudflared and nginx
- [ ] Butane + OpenTofu, rebuild once from nothing
- [ ] Config sync timer with signature verification, tag-to-ghcr app deploys
- [ ] Research Digest
- [ ] omniMux and Navidrome

## Checks

```
scripts/check.sh
```

## License

MIT

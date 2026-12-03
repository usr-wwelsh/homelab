# homelab

[![Read about the commits](https://img.shields.io/badge/commits-code%20blog-1a1a1a?style=flat-square)](https://wwel.sh/digest.html?repo=homelab)

Hardened, declarative hosting for public sites on a Proxmox homelab. Public workloads run in their own Fedora CoreOS VMs instead of sharing the host kernel through LXCs. Everything is code: OpenTofu provisions, Butane/Ignition configures, rootless podman quadlets run the services.

Status: both VMs are built from this repo and rebuild from nothing with one command. Public sites are still on the old LXCs until the remaining services are ready.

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
- No standing credentials: VMs are built only from the dev machine; secrets are committed only as sops + age ciphertext
- Signed config: VMs pull the repo and verify the commit's SSH signature before applying
- Tamper-resistant evidence: host audit logs pushed one-way to a separate box

## Layout

| Path | Purpose |
|---|---|
| `docs/vision.md` | Full design |
| `docs/threat-model.md` | Assets, attackers, boundaries, mitigations |
| `docs/flows.md` | Allowed network flows (firewall source of truth) |
| `tofu/` | OpenTofu: VMs and disks, tested with `tofu test` |
| `butane/` | Butane to Ignition: per-VM OS config |
| `scripts/deploy.sh` | One-command build: `tofu apply`, then Ignition delivery and start |
| `secrets.enc.yaml` | sops + age encrypted secrets |
| `scripts/check.sh` | Local and CI validation |

## Build order

- [x] Hand-built FCOS VMs running vitalSVG via cloudflared and nginx
- [x] Butane + OpenTofu, rebuild once from nothing
- [ ] Config sync timer with signature verification, tag-to-ghcr app deploys
- [ ] Research Digest
- [ ] omniMux and Navidrome
- [ ] Cut public hostnames over from the old LXCs

## Checks

```
scripts/check.sh
```

## License

MIT

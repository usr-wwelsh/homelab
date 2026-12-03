# homelab

[![Read about the commits](https://img.shields.io/badge/commits-code%20blog-1a1a1a?style=flat-square)](https://wwel.sh/digest.html?repo=homelab)
[![CI](https://github.com/usr-wwelsh/homelab/actions/workflows/ci.yml/badge.svg?style=flat-square)](https://github.com/usr-wwelsh/homelab/actions/workflows/ci.yml)

Hardened, declarative hosting for public sites on a Proxmox homelab. Public workloads run in their own Fedora CoreOS VMs instead of sharing the host kernel through LXCs. Everything is code: OpenTofu provisions, Butane/Ignition configures, rootless podman quadlets run the services.

Status: both VMs are built from this repo and rebuild from nothing with one command; config and app updates then roll out without a rebuild. All three public sites (vitalSVG, Research Digest, omniMux) now run on these VMs, and a rebuild keeps the music volume.

## Traffic path

```mermaid
flowchart TD
  U([Internet]) -->|443| CF[Cloudflare edge]
  CF ==>|7844 tunnel| CFD
  subgraph PVE[Proxmox host, default-deny firewall on host, VMs and CTs]
    CFD["cloudflared VM<br/>no sshd"] -->|8080| NG
    subgraph SITES[sites VM]
      NG[nginx] --> APP[rootless podman containers]
      VEC["Vector<br/>journald, nginx, auditd, host metrics"] --> OO[("OpenObserve<br/>14d retention, own disk")]
    end
    NG -. tc mirror .-> IDS["CT107<br/>Suricata"]
    VEC -->|8006, PVEAuditor token| API[Proxmox API]
    SITES -. planned one-way push .-> IDS
  end
  DEV[dev machine] -->|Tailscale, key-only SSH| SITES
  DEV -->|5080 UI, dev machine only| OO
  DEV -->|tofu + sops deploy| PVE
  GH[(GitHub + ghcr.io)] -->|signed config sync, stable and digest-pinned images| SITES
  classDef edge fill:#1a1a1a,color:#fff,stroke:#888
  class CF,U edge
```

## Goals

- Kernel isolation for anything internet-facing
- Minimal attack surface: immutable OS, rootless containers, no orchestrator, no EDR agent
- Default-deny network: Proxmox firewall rules kept in OpenTofu, allowlisted egress
- No standing credentials: VMs are built only from the dev machine; secrets are committed only as sops + age ciphertext
- Signed config: VMs pull the repo and verify the commit's SSH signature before applying, with rollback on failure
- Tag-to-deploy apps: a git tag builds, scans and publishes `:stable` to ghcr, and the VM auto-updates to it
- Tamper-resistant evidence: host audit logs pushed one-way to a separate box

## Layout

| Path | Purpose |
|---|---|
| [`docs/vision.md`](docs/vision.md) | Full design |
| [`docs/threat-model.md`](docs/threat-model.md) | Assets, attackers, boundaries, mitigations |
| [`docs/flows.md`](docs/flows.md) | Allowed network flows (firewall source of truth) |
| `tofu/` | OpenTofu: VMs and disks, tested with `tofu test` |
| `butane/` | Butane to Ignition: per-VM OS config |
| `scripts/deploy.sh` | One-command build: `tofu apply`, then Ignition delivery and start |
| `butane/files/sites/` | Config the sites VM syncs from signed commits: quadlets and nginx.conf |
| `butane/files/homelab-sync.sh` | Sync timer script: verify, validate, apply, roll back |
| `.github/workflows/app-release.yml` | Reusable tag-to-ghcr release workflow for app repos |
| `images/nginx/` | Patched, digest-pinned nginx image, built and scanned in CI |
| `secrets.enc.yaml` | sops + age encrypted secrets |
| `scripts/check.sh` | Local and CI validation |
| `.github/workflows/` | CI: checks, SBOM, image vulnerability scans |

## Build order

- [x] Hand-built FCOS VMs running vitalSVG via cloudflared and nginx
- [x] Butane + OpenTofu, rebuild once from nothing
- [x] Config sync timer with signature verification, tag-to-ghcr app deploys
- [x] Research Digest
- [x] omniMux and Navidrome
- [x] Cut public hostnames over from the old LXCs

## Checks

```
scripts/check.sh
```

CI runs it on every push and PR, plus grype image scans and an SBOM for each pinned container. `check.sh` enforces:

- Butane strict compilation of every VM config
- Hardening invariants: sshd masked on the tunnel VM, digest-pinned images, read-only nginx, no lowered unprivileged ports, verified Proxmox TLS
- Secrets hygiene: sops-only ciphertext, gitignored plaintext, no tokens or private addresses in committed config
- Config sync behavior against a real git repo and SSH signatures: unsigned, forged, replayed, invalid or unhealthy commits are refused or rolled back
- Deploy script behavior against stubbed `ssh`/`sops`: tmpfs-only Ignition, never touches a running VM
- Actions pinned to commit SHAs
- `tofu fmt`, `validate` and `test`

## License

[MIT](LICENSE)

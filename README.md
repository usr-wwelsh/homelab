# homelab

[![Read about the commits](https://img.shields.io/badge/commits-code%20blog-1a1a1a?style=flat-square)](https://wwel.sh/digest.html?repo=homelab)
[![CI](https://github.com/usr-wwelsh/homelab/actions/workflows/ci.yml/badge.svg?style=flat-square)](https://github.com/usr-wwelsh/homelab/actions/workflows/ci.yml)

[![sites status](https://vitals.wwel.sh/badge/proxmox/sites/status.svg)](https://github.com/usr-wwelsh/vitalSVG) [![sites cpu](https://vitals.wwel.sh/badge/proxmox/sites/cpu.svg)](https://github.com/usr-wwelsh/vitalSVG) [![sites ram](https://vitals.wwel.sh/badge/proxmox/sites/ram.svg)](https://github.com/usr-wwelsh/vitalSVG) [![sites uptime](https://vitals.wwel.sh/badge/proxmox/sites/uptime.svg)](https://github.com/usr-wwelsh/vitalSVG)
[![sites cpu trend](https://vitals.wwel.sh/badge/proxmox/sites/sparkline.svg?metric=cpu)](https://github.com/usr-wwelsh/vitalSVG) [![sites ram trend](https://vitals.wwel.sh/badge/proxmox/sites/sparkline.svg?metric=ram)](https://github.com/usr-wwelsh/vitalSVG)

[![cloudflared status](https://vitals.wwel.sh/badge/proxmox/cloudflared/status.svg)](https://github.com/usr-wwelsh/vitalSVG) [![cloudflared cpu](https://vitals.wwel.sh/badge/proxmox/cloudflared/cpu.svg)](https://github.com/usr-wwelsh/vitalSVG) [![cloudflared ram](https://vitals.wwel.sh/badge/proxmox/cloudflared/ram.svg)](https://github.com/usr-wwelsh/vitalSVG) [![cloudflared uptime](https://vitals.wwel.sh/badge/proxmox/cloudflared/uptime.svg)](https://github.com/usr-wwelsh/vitalSVG)

Hardened, declarative hosting for public sites on a Proxmox homelab. Internet-facing workloads run in their own Fedora CoreOS VMs instead of sharing the host kernel through LXCs. Everything is code: OpenTofu provisions, Butane/Ignition configures, rootless podman quadlets run the services. Currently serving [vitalSVG](https://vitals.wwel.sh), [Research Digest](https://research.wwel.sh) and [omniMux](https://omnimux.wwel.sh).

## How it works

- **Isolation:** a `cloudflared` VM terminates the tunnel and has no sshd. A `sites` VM runs nginx and the apps as rootless containers. Neither shares the host kernel with anything else public.
- **Network:** Cloudflare is the only way in. The Proxmox firewall is default-deny on the host, VMs and containers, with rules kept in OpenTofu.
- **No standing credentials:** VMs are built only from the dev machine, and secrets are committed only as sops + age ciphertext.
- **Signed config:** the sites VM pulls this repo on a timer, verifies the commit's SSH signature, validates, applies, and rolls back if the services turn unhealthy.
- **Tag-to-deploy apps:** a git tag builds, scans and publishes `:stable` to ghcr, and the VM auto-updates to it. nginx is a patched, digest-pinned image built and scanned here.
- **Rebuildable:** one command rebuilds both VMs from nothing, and the music volume survives.
- **Observability:** Vector ships journald, nginx, auditd and Proxmox host metrics into OpenObserve (14 days, own disk). Suricata on a separate container watches a mirror of the plaintext hop.
- **Hostile traffic:** nginx drops scanner probes with `444` and logs country and a scanner flag.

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
  end
  DEV[dev machine] -->|Tailscale, key-only SSH| SITES
  DEV -->|5080 UI, dev machine only| OO
  DEV -->|tofu + sops deploy| PVE
  GH[(GitHub + ghcr.io)] -->|signed config sync, stable and digest-pinned images| SITES
  classDef edge fill:#1a1a1a,color:#fff,stroke:#888
  class CF,U edge
```

## Layout

| Path | Purpose |
|---|---|
| [`docs/`](docs) | [Design](docs/vision.md), [threat model](docs/threat-model.md), [allowed flows](docs/flows.md) |
| `tofu/` | OpenTofu: VMs, disks and firewall, tested with `tofu test` |
| `butane/` | Per-VM OS config, plus the files the sites VM syncs from signed commits |
| `images/` | Patched, digest-pinned container images |
| `scripts/` | Deploy, sync and firewall tooling, with their tests |
| `secrets.enc.yaml` | sops + age encrypted secrets |

## Checks

CI runs `scripts/check.sh` on every push, plus grype image scans and an SBOM for each pinned container. It enforces:

- Butane strict compilation of every VM config
- Hardening invariants: sshd masked on the tunnel VM, digest-pinned images, read-only nginx, no lowered unprivileged ports, verified Proxmox TLS
- Secrets hygiene: sops-only ciphertext, no tokens or private addresses in committed config
- Config sync behavior against real SSH signatures: unsigned, forged, replayed, invalid or unhealthy commits are refused or rolled back
- Actions pinned to commit SHAs, and `tofu fmt`, `validate` and `test`

## License

[MIT](LICENSE)

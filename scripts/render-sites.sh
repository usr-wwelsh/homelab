#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PVE_HOST:?set PVE_HOST}"
: "${PVE_TOKEN_ID:?set PVE_TOKEN_ID}"
: "${PVE_TOKEN_SECRET:?set PVE_TOKEN_SECRET}"
[[ $PVE_HOST =~ ^[A-Za-z0-9._:-]+$ ]] || { echo "PVE_HOST has unexpected characters" >&2; exit 1; }
[[ $PVE_TOKEN_ID =~ ^[A-Za-z0-9@!._-]+$ ]] || { echo "PVE_TOKEN_ID has unexpected characters" >&2; exit 1; }
[[ $PVE_TOKEN_SECRET =~ ^[A-Za-z0-9-]+$ ]] || { echo "PVE_TOKEN_SECRET has unexpected characters" >&2; exit 1; }
export PVE_HOST PVE_TOKEN_ID PVE_TOKEN_SECRET
butane --strict --files-dir butane butane/sites.bu | jq '.storage.files += [{
  path: "/etc/vitalsvg/pve.env",
  mode: 256,
  user: {name: "web"},
  contents: {source: ("data:," + ("VITALSVG_PROXMOX_HOST=" + env.PVE_HOST + "\nVITALSVG_PROXMOX_TOKEN_ID=" + env.PVE_TOKEN_ID + "\nVITALSVG_PROXMOX_TOKEN_SECRET=" + env.PVE_TOKEN_SECRET + "\n" | @uri))}
}]'

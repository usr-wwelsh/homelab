#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PVE_HOST:?set PVE_HOST}"
: "${PVE_TOKEN_ID:?set PVE_TOKEN_ID}"
: "${PVE_TOKEN_SECRET:?set PVE_TOKEN_SECRET}"
: "${OMNIMUX_JWT_SECRET:?set OMNIMUX_JWT_SECRET}"
: "${SITES_SSH_HOST_KEY:?set SITES_SSH_HOST_KEY}"
: "${OPENOBSERVE_ROOT_PASSWORD:?set OPENOBSERVE_ROOT_PASSWORD}"
: "${CLOUDFLARE_API_TOKEN:?set CLOUDFLARE_API_TOKEN}"
: "${CLOUDFLARE_ZONE_ID:?set CLOUDFLARE_ZONE_ID}"
[[ $PVE_HOST =~ ^[A-Za-z0-9._:-]+$ ]] || { echo "PVE_HOST has unexpected characters" >&2; exit 1; }
[[ $PVE_TOKEN_ID =~ ^[A-Za-z0-9@!._-]+$ ]] || { echo "PVE_TOKEN_ID has unexpected characters" >&2; exit 1; }
[[ $PVE_TOKEN_SECRET =~ ^[A-Za-z0-9-]+$ ]] || { echo "PVE_TOKEN_SECRET has unexpected characters" >&2; exit 1; }
[[ $OMNIMUX_JWT_SECRET =~ ^[0-9a-f]{64}$ ]] || { echo "OMNIMUX_JWT_SECRET must be 64 hex chars" >&2; exit 1; }
[[ $SITES_SSH_HOST_KEY =~ ^[A-Za-z0-9+/]{200,}={0,2}$ ]] || { echo "SITES_SSH_HOST_KEY must be the base64 of the private key file on one line" >&2; exit 1; }
[[ $CLOUDFLARE_API_TOKEN =~ ^[A-Za-z0-9_-]{20,80}$ ]] || { echo "CLOUDFLARE_API_TOKEN has unexpected characters" >&2; exit 1; }
[[ $CLOUDFLARE_ZONE_ID =~ ^[0-9a-f]{32}$ ]] || { echo "CLOUDFLARE_ZONE_ID must be 32 hex chars" >&2; exit 1; }
p=$OPENOBSERVE_ROOT_PASSWORD
[[ $p =~ ^[A-Za-z0-9._!@%^*+=-]{12,128}$ && $p =~ [a-z] && $p =~ [A-Z] && $p =~ [0-9] && $p =~ [._!@%^*+=-] ]] || { echo "OPENOBSERVE_ROOT_PASSWORD must be 12-128 chars from A-Za-z0-9._!@%^*+=- with a lowercase, uppercase, digit and special" >&2; exit 1; }
export PVE_HOST PVE_TOKEN_ID PVE_TOKEN_SECRET OMNIMUX_JWT_SECRET SITES_SSH_HOST_KEY OPENOBSERVE_ROOT_PASSWORD CLOUDFLARE_API_TOKEN CLOUDFLARE_ZONE_ID
butane --strict --files-dir butane butane/sites.bu | jq '.storage.files += [{
  path: "/etc/vitalsvg/pve.env",
  mode: 256,
  user: {name: "web"},
  contents: {source: ("data:," + ("VITALSVG_PROXMOX_HOST=" + env.PVE_HOST + "\nVITALSVG_PROXMOX_TOKEN_ID=" + env.PVE_TOKEN_ID + "\nVITALSVG_PROXMOX_TOKEN_SECRET=" + env.PVE_TOKEN_SECRET + "\n" | @uri))}
}, {
  path: "/etc/omnimux/api.env",
  mode: 256,
  user: {name: "web"},
  contents: {source: ("data:," + ("JWT_SECRET=" + env.OMNIMUX_JWT_SECRET + "\n" | @uri))}
}, {
  path: "/etc/openobserve/root.env",
  mode: 256,
  user: {name: "web"},
  contents: {source: ("data:," + ("ZO_ROOT_USER_PASSWORD=" + env.OPENOBSERVE_ROOT_PASSWORD + "\n" | @uri))}
}, {
  path: "/var/home/web/vector/secrets.json",
  mode: 256,
  user: {name: "web"},
  contents: {source: ("data:," + ({auth: ("Basic " + (("admin@sites.local:" + env.OPENOBSERVE_ROOT_PASSWORD) | @base64)), pve_host: env.PVE_HOST, pve_auth: ("PVEAPIToken=" + env.PVE_TOKEN_ID + "=" + env.PVE_TOKEN_SECRET), cf_auth: ("Bearer " + env.CLOUDFLARE_API_TOKEN), cf_body: ({query: ("query{viewer{zones(filter:{zoneTag:\"" + env.CLOUDFLARE_ZONE_ID + "\"}){httpRequests1dGroups(limit:1,orderBy:[date_DESC],filter:{date_geq:\"" + (now - 2592000 | strftime("%Y-%m-%d")) + "\"}){dimensions{date} sum{requests cachedRequests threats bytes countryMap{clientCountryName requests}}}}}}")} | tojson)} | tojson | @uri))}
}, {
  path: "/etc/ssh/ssh_host_ed25519_key",
  mode: 384,
  user: {name: "root"},
  group: {name: "root"},
  contents: {source: ("data:;base64," + env.SITES_SSH_HOST_KEY)}
}]'

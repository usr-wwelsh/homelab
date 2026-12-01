#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${TUNNEL_TOKEN:?set TUNNEL_TOKEN}"
export TUNNEL_TOKEN
butane --strict butane/cloudflared.bu | jq '.storage.files += [{
  path: "/etc/cloudflared/token.env",
  mode: 256,
  user: {name: "tunnel"},
  contents: {source: ("data:," + (("TUNNEL_TOKEN=" + env.TUNNEL_TOKEN) | @uri))}
}]'

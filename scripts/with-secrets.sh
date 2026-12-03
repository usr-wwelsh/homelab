#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -gt 0 ]] || { echo "usage: with-secrets.sh command [args...]" >&2; exit 2; }
exec sops exec-env secrets.enc.yaml "$(printf '%q ' "$@")"

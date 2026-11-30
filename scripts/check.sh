#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0

for f in butane/*.bu; do
  butane --strict --files-dir butane "$f" >/dev/null || fail=1
done

butane --strict butane/cloudflared.bu | jq -e '.systemd.units[] | select(.name == "sshd.service" and .mask == true)' >/dev/null \
  || { echo "cloudflared VM must mask sshd"; fail=1; }

tofu -chdir=tofu fmt -check -recursive || fail=1
tofu -chdir=tofu init -backend=false -input=false >/dev/null
tofu -chdir=tofu validate || fail=1

exit $fail

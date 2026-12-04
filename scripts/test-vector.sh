#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
rt=$(command -v podman || command -v docker) || { echo "test-vector: needs podman or docker" >&2; exit 1; }
image=$(sed -n 's/^Image=//p' butane/files/sites/quadlets/vector.container)
[[ -n $image ]] || { echo "test-vector: vector.container has no Image=" >&2; exit 1; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
echo '{"auth":"Basic dGVzdA==","cf_auth":"Bearer test","cf_body":"{}","pve_host":"pve.example:8006","pve_auth":"PVEAPIToken=a@pve!b=00000000-0000-0000-0000-000000000000"}' >"$t/secrets.json"
sed "s#/etc/vector/secrets.json#/t/secrets.json#" butane/files/sites/vector.yaml >"$t/vector.yaml"
cp scripts/vector-tests.yaml "$t/tests.yaml"
chmod -R a+rX "$t"
"$rt" run --rm -v "$t:/t:ro,z" "$image" test /t/vector.yaml /t/tests.yaml

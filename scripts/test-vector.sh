#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
rt=$(command -v podman || command -v docker) || { echo "test-vector: needs podman or docker" >&2; exit 1; }
image=$(sed -n 's/^Image=//p' butane/files/sites/quadlets/vector.container)
[[ -n $image ]] || { echo "test-vector: vector.container has no Image=" >&2; exit 1; }
"$rt" run --rm -v "$PWD/butane/files/sites/vector.yaml:/t/vector.yaml:ro,z" -v "$PWD/scripts/vector-tests.yaml:/t/tests.yaml:ro,z" "$image" test /t/vector.yaml /t/tests.yaml

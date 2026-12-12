#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../docs/diagrams"
for f in *.dot; do
  dot -Tsvg "$f" -o "${f%.dot}.svg"
done

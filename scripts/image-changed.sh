#!/usr/bin/env bash
set -euo pipefail
image=${1:-}
before=${2:-}
after=${3:-}
[[ $image =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "bad image name" >&2; exit 2; }
[[ $before =~ ^[0-9a-f]{40}$ ]] || { echo "bad before commit" >&2; exit 2; }
[[ $after =~ ^[0-9a-f]{40}$ ]] || { echo "bad after commit" >&2; exit 2; }
if [[ $before =~ ^0+$ ]] || ! git cat-file -e "$before^{commit}" 2>/dev/null; then
  exit 0
fi
git diff --quiet "$before" "$after" -- "images/$image" && exit 1
exit 0

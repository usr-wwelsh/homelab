#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/.."
script=$PWD/scripts/image-changed.sh
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
[ -x "$script" ] || { echo "image-changed: $script is missing or not executable"; exit 1; }

git init -q -b main "$t/r"
g() { git -C "$t/r" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false "$@"; }
mkdir -p "$t/r/images/a" "$t/r/images/b" "$t/r/scripts"
echo 1 >"$t/r/images/a/f"; echo 1 >"$t/r/images/b/f"; echo 1 >"$t/r/scripts/s"
g add -A; g commit -q -m c1; c1=$(g rev-parse HEAD)
echo 2 >"$t/r/images/a/f"; g commit -q -am c2; c2=$(g rev-parse HEAD)
echo 2 >"$t/r/scripts/s"; g commit -q -am c3; c3=$(g rev-parse HEAD)

changed() { (cd "$t/r" && "$script" "$@") >/dev/null 2>&1; }
expect() { local d=$1; shift; "$@" || { echo "image-changed: $d"; fail=1; }; }
refute() { local d=$1; shift; "$@" && { echo "image-changed: $d"; fail=1; }; return 0; }

expect "a push that edits images/a reports a as changed" changed a "$c1" "$c2"
refute "a push that edits only images/a must not report b as changed" changed b "$c1" "$c2"
refute "a push that edits only scripts must not report any image as changed" changed a "$c2" "$c3"
expect "a multi-commit push is judged over the whole range" changed a "$c1" "$c3"
refute "an image untouched across a multi-commit push stays unchanged" changed b "$c1" "$c3"
expect "a first push (all-zero before) fails safe and publishes" changed b 0000000000000000000000000000000000000000 "$c3"
expect "an unknown before commit fails safe and publishes" changed b ffffffffffffffffffffffffffffffffffffffff "$c3"
changed '../etc' "$c1" "$c2"; [[ $? -ne 0 ]] || { echo "image-changed: must reject image names with path characters"; fail=1; }
(cd "$t/r" && "$script" '../etc' "$c1" "$c2" >/dev/null 2>&1); [[ $? -eq 2 ]] || { echo "image-changed: a bad image name must exit 2, not look like unchanged"; fail=1; }
(cd "$t/r" && "$script" a 'x; rm -rf /' "$c2" >/dev/null 2>&1); [[ $? -eq 2 ]] || { echo "image-changed: a malformed commit must exit 2"; fail=1; }

exit $fail

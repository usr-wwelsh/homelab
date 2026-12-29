#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/.."
script=$PWD/butane/files/shame.sh
fail=0
[ -x "$script" ] || { echo "shame: $script is missing or not executable"; exit 1; }

log() { printf '{"t":"2026-12-05T00:00:00+00:00","ip":"%s","host":"%s","method":"GET","uri":"%s","status":%s,"cc":"%s","scan":1,"bytes":0,"ua":"x","rt":0.0}\n' "$@"; }

fixture=$(
  log 203.0.113.7 vitals.wwel.sh /.env 444 CN
  log 203.0.113.7 vitals.wwel.sh "/.env?token=hunter2" 444 CN
  log 198.51.100.9 research.wwel.sh /.env 444 RU
  log 198.51.100.9 research.wwel.sh /wp-config.backup.php 444 RU
  log 198.51.100.9 research.wwel.sh /wp-config.backup.php 444 RU
  log 198.51.100.9 research.wwel.sh /shell.php 444 RU
  log 198.51.100.9 research.wwel.sh /phpmyadmin/ 444 RU
  log 198.51.100.9 research.wwel.sh /random-thing 444 RU
  log 192.0.2.50 192.0.2.99 /.git/HEAD 444 US
  log 192.0.2.1 vitals.wwel.sh / 200 US
  log 192.0.2.1 vitals.wwel.sh /secret-ok 404 US
  log 2001:db8::1 vitals.wwel.sh '/a|b`c<script>' 444 NL
  echo 'not json'
)
export SHAME_NOW=2026-12-05T12:34:56Z
out=$("$script" <<<"$fixture")

expect() { grep -qF -- "$2" <<<"$out" || { echo "shame: $1"; fail=1; }; }
refute() { grep -qF -- "$2" <<<"$out" && { echo "shame: $1"; fail=1; }; return 0; }

expect "report states when the stats were generated" 'Generated: 2026-12-05T12:34:56Z (UTC), covering the last 24h, refreshed hourly'
[ "$(env -u SHAME_NOW "$script" <<<'' | head -1 | grep -cE '^Generated: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z \(UTC\)')" = 1 ] || { echo "shame: default timestamp must be the current UTC time"; fail=1; }
expect "total blocked and unique paths are reported" 'Blocked: 10, unique paths: 7'
expect "a path blocked three times shows with its count" '| `/.env` | 3 |'
expect "a path blocked twice shows with its count" '| `/wp-config.backup.php` | 2 |'
refute "paths blocked once are not listed" '/shell.php`'
refute "paths blocked once are not listed (random)" 'random-thing'
expect "wordpress wins over php for wp-config.backup.php" '| wordpress | 2 |'
expect "env and git probes count as secrets" '| secrets | 4 |'
expect "php probes are their own kind" '| php/asp/jsp/cgi | 1 |'
expect "admin panels are their own kind" '| admin panels | 1 |'
expect "unrecognised paths fall into other" '| other | 2 |'
expect "known sites are counted" '| vitals.wwel.sh | 3 |'
expect "unknown Host headers are lumped together" '| other | 1 |'
refute "an IP used as Host never appears" '192.0.2.99'
refute "served requests are not listed" 'secret-ok'
refute "query strings are dropped" 'hunter2'
refute "IPv4 addresses never appear" '203.0.113.7'
refute "IPv4 addresses never appear (second)" '198.51.100.9'
refute "IPv6 addresses never appear" '2001:db8'
refute "country codes never appear" '| CN |'
refute "markdown metacharacters in paths are neutralised" '<script>'
refute "pipes in paths cannot break the table" 'a|b'
[ "$("$script" <<<'' | wc -l)" -gt 0 ] || { echo "shame: empty input must still produce a report"; fail=1; }

badge=$("$script" --badge <<<"$fixture")
bexpect() { jq -e "$2" <<<"$badge" >/dev/null 2>&1 || { echo "shame: $1"; fail=1; }; }
bexpect "badge is valid shields endpoint json" '.schemaVersion == 1 and (.label | type == "string") and (.message | type == "string")'
bexpect "badge label names the page" '.label == "wall of shame"'
bexpect "badge message carries blocked count, unique paths and window" '.message == "10 blocked · 7 paths · 24h"'
bexpect "badge uses the dark label and red message colours" '.labelColor == "1a1a1a" and .color == "c0392b"'
[ "$("$script" --badge <<<'' | jq -r .message)" = "0 blocked · 0 paths · 24h" ] || { echo "shame: empty input must give a zero badge"; fail=1; }

pub=$(mktemp -d)
trap 'rm -rf "$pub"' EXIT
"$script" --publish "$pub" <<<"$fixture"
[ "$(cat "$pub/shame.md")" = "$out" ] || { echo "shame: publish must write the same report as stdout mode"; fail=1; }
[ "$(jq -r .message "$pub/shame.json")" = "10 blocked · 7 paths · 24h" ] || { echo "shame: publish must write the badge json"; fail=1; }
[ "$(ls "$pub" | sort | tr '\n' ' ')" = "shame.json shame.md " ] || { echo "shame: publish must leave no temp files behind"; fail=1; }
[ "$(stat -c %a "$pub/shame.md")" = 644 ] || { echo "shame: published files must be world-readable for nginx"; fail=1; }
"$script" --publish "$pub/missing" <<<"$fixture" 2>/dev/null && { echo "shame: publish into a missing dir must fail"; fail=1; }

kind_of() { log 192.0.2.1 wwel.sh "$1" 444 US | "$script" | awk -F' \\| ' '/^\| Kind/{f=1;getline;getline;sub(/^\| /,"");print $1;exit}'; }
kinds() { local want=$1 p got; shift; for p in "$@"; do got=$(kind_of "$p"); [ "$got" = "$want" ] || { echo "shame: $p must count as $want, got $got"; fail=1; }; done; }
kinds "source maps" /app/pwa.js.map /_app/immutable/entry/start.js.map
kinds "config probes" /config.js /config.json /env.js /env-config.js /runtime-config.js /api/auth/appsettings.json /app/env.js
kinds "secrets" /.netrc /.kube/config /actuator/env /.docker/config.json /.env
kinds "wordpress" /wp-includes/x.js.map

served=$(sed -nE 's/^\s*server_name ([^_;][^;]*);/\1/p' butane/files/sites/nginx.conf | tr ' ' '\n' | sort)
counted=$(for h in $served; do log 192.0.2.1 "$h" /x 444 US; done | "$script")
[ -n "$served" ] || { echo "shame: no server names found in nginx.conf"; fail=1; }
for h in $served; do
  grep -qF -- "| $h | 1 |" <<<"$counted" || { echo "shame: served site $h must be counted by name"; fail=1; }
done

exit $fail

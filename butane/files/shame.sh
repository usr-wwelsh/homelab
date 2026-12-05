#!/usr/bin/env bash
set -euo pipefail
top=${1:-10}
[[ $top =~ ^[0-9]+$ ]] || { echo "usage: shame.sh [top-n] < nginx-json.log" >&2; exit 2; }
hosts=${SHAME_HOSTS:-vitals.wwel.sh research.wwel.sh omnimux.wwel.sh}

jq -R -c --arg hosts "$hosts" '
  def kind:
    if test("wp-|wordpress"; "i") then "wordpress"
    elif test("\\.env|\\.git|credential|secret|\\.aws|tfstate|\\.ssh|id_rsa|shadow|\\.htpasswd|\\.bak|\\.sql|\\.log$|\\.ya?ml$|\\.json$"; "i") then "secrets"
    elif test("phpmyadmin|admin|manager|console|login"; "i") then "admin panels"
    elif test("\\.(php|asp|aspx|jsp|cgi)$"; "i") then "php/asp/jsp/cgi"
    else "other" end;
  ($hosts | split(" ")) as $known
  | fromjson? | select(type == "object" and .status == 444)
  | (.uri | tostring | split("?")[0] | .[0:60] | gsub("[^A-Za-z0-9/._~%-]"; "?")) as $p
  | {path: $p, kind: ($p | kind), host: ((.host // "") as $h | if $known | index($h) then $h else "other" end)}
' | jq -s -r --argjson top "$top" '
  def rank(k): group_by(.[k]) | map({k: .[0][k], n: length}) | sort_by(-.n, .k);
  "Blocked: \(length), unique paths: \(map(.path) | unique | length)",
  "",
  "| Kind | Blocked |", "|---|---|",
  (rank("kind")[] | "| \(.k) | \(.n) |"),
  "",
  "| Path | Blocked |", "|---|---|",
  (rank("path") | map(select(.n >= 2))[:$top][] | "| `\(.k)` | \(.n) |"),
  "",
  "| Site | Blocked |", "|---|---|",
  (rank("host")[] | "| \(.k) | \(.n) |")
'

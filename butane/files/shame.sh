#!/usr/bin/env bash
set -euo pipefail
usage() { echo "usage: shame [top-n | --badge | --publish DIR] < nginx-json.log" >&2; exit 2; }
mode=md top=10 dir=
case ${1:-} in
  "") ;;
  --badge) mode=badge ;;
  --publish) mode=publish; dir=${2:-}; [[ -d $dir ]] || usage ;;
  *[!0-9]*) usage ;;
  *) top=$1 ;;
esac
hosts=${SHAME_HOSTS:-wwel.sh www.wwel.sh gallery.wwel.sh git.wwel.sh vitals.wwel.sh research.wwel.sh omnimux.wwel.sh}

now=${SHAME_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}

rows=$(jq -R -c --arg hosts "$hosts" '
  def kind:
    if test("wp-|wordpress"; "i") then "wordpress"
    elif test("\\.map$"; "i") then "source maps"
    elif test("^/(api/(auth/)?|app/)?(config|env|env-config|runtime-config|appsettings)\\.(json|js)$"; "i") then "config probes"
    elif test("\\.env|\\.git|credential|secret|\\.aws|tfstate|\\.ssh|netrc|\\.kube|actuator/env|id_rsa|shadow|\\.htpasswd|\\.bak|\\.sql|\\.log$|\\.ya?ml$|\\.json$"; "i") then "secrets"
    elif test("phpmyadmin|admin|manager|console|login"; "i") then "admin panels"
    elif test("\\.(php|asp|aspx|jsp|cgi)$"; "i") then "php/asp/jsp/cgi"
    else "other" end;
  ($hosts | split(" ")) as $known
  | fromjson? | select(type == "object" and .status == 444)
  | (.uri | tostring | split("?")[0] | .[0:60] | gsub("[^A-Za-z0-9/._~%-]"; "?")) as $p
  | {path: $p, kind: ($p | kind), host: ((.host // "") as $h | if $known | index($h) then $h else "other" end)}
')

report() {
  jq -s -r --argjson top "$top" --arg now "$now" '
    def rank(k): group_by(.[k]) | map({k: .[0][k], n: length}) | sort_by(-.n, .k);
    "Generated: \($now) (UTC), covering the last 24h, refreshed hourly",
    "",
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
  ' <<<"$rows"
}

badge() {
  jq -s -c '{schemaVersion: 1, label: "wall of shame",
    message: "\(length) blocked · \(map(.path) | unique | length) paths · 24h",
    color: "c0392b", labelColor: "1a1a1a"}' <<<"$rows"
}

publish() {
  tmp=$(mktemp -d -p "$dir")
  trap 'rm -rf "${tmp:-}"' EXIT
  report >"$tmp/shame.md"
  badge >"$tmp/shame.json"
  chmod 644 "$tmp/shame.md" "$tmp/shame.json"
  mv -f "$tmp/shame.md" "$dir/shame.md"
  mv -f "$tmp/shame.json" "$dir/shame.json"
}

case $mode in
  md) report ;;
  badge) badge ;;
  publish) publish ;;
esac

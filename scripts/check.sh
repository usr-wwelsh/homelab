#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0

for f in butane/*.bu; do
  butane --strict --files-dir butane "$f" >/dev/null || fail=1
done

butane --strict butane/cloudflared.bu | jq -e '.systemd.units[] | select(.name == "sshd.service" and .mask == true)' >/dev/null \
  || { echo "cloudflared VM must mask sshd"; fail=1; }

sites=$(butane --strict --files-dir butane butane/sites.bu)
cf=$(butane --strict --files-dir butane butane/cloudflared.bu)

has_file() { jq -e --arg p "$2" '.storage.files[]? | select(.path == $p)' <<<"$1" >/dev/null; }
file_body() { jq -r --arg p "$2" '.storage.files[] | select(.path == $p) | .contents | "\(.compression // "")\t\(.source)"' <<<"$1" | python3 -c 'import sys,gzip,base64,urllib.parse;c,_,s=sys.stdin.read().rstrip("\n").partition("\t");h,_,d=s.partition(",");b=base64.b64decode(d) if h.endswith("base64") else urllib.parse.unquote_to_bytes(d);sys.stdout.write((gzip.decompress(b) if c=="gzip" else b).decode())'; }

for v in "$sites" "$cf"; do
  jq -e '.systemd.units[]? | select(.name == "multi-user.target") | .dropins[]? | select(.contents | test("Wants=network-online.target"))' <<<"$v" >/dev/null \
    || { echo "VM must pull in network-online.target so rootless quadlets do not stall"; fail=1; }
done

for q in nginx.container vitalsvg.container sites.pod; do
  has_file "$sites" "/etc/containers/systemd/users/1001/$q" || { echo "sites VM missing quadlet $q"; fail=1; }
done

has_file "$cf" /etc/containers/systemd/users/1001/cloudflared.container || { echo "cloudflared VM missing quadlet"; fail=1; }

for n in CF-Connecting-IP limit_req limit_conn 444; do
  file_body "$sites" /var/home/web/nginx/nginx.conf | grep -q "$n" || { echo "nginx.conf missing $n"; fail=1; }
done

jq -e '.storage.files[] | select(.path == "/var/home/web/nginx/nginx.conf" and .user.name == "web")' <<<"$sites" >/dev/null \
  || { echo "nginx.conf must be owned by the rootless user so podman can relabel it"; fail=1; }
file_body "$sites" /var/home/web/nginx/nginx.conf | grep -qE 'proxy_pass http://127\.0\.0\.1:9100' \
  || { echo "nginx must proxy to an IP literal so it starts when the backend is down"; fail=1; }
for q in nginx vitalsvg; do
  file_body "$sites" "/etc/containers/systemd/users/1001/$q.container" | grep -q '^Pod=sites.pod$' \
    || { echo "$q must join sites.pod"; fail=1; }
done
nginx_q=$(file_body "$sites" /etc/containers/systemd/users/1001/nginx.container)
grep -qE '^Image=ghcr\.io/usr-wwelsh/sites-nginx@sha256:[0-9a-f]{64}$' <<<"$nginx_q" \
  || { echo "nginx quadlet must run the patched ghcr image pinned by digest"; fail=1; }
grep -q "^Tmpfs=/var/cache/nginx:mode=1777$" <<<"$nginx_q" \
  || { echo "read-only nginx needs a tmpfs at /var/cache/nginx"; fail=1; }
grep -q "^Volume=/var/home/web/nginx/nginx.conf:/etc/nginx/nginx.conf:ro,Z$" <<<"$nginx_q" \
  || { echo "nginx quadlet must mount the web-owned config with ,Z"; fail=1; }

df=images/nginx/Dockerfile
[ -f "$df" ] || { echo "patched nginx image needs $df"; fail=1; }
if [ -f "$df" ]; then
  grep -qE '^FROM docker\.io/nginxinc/nginx-unprivileged:[^@ ]+@sha256:[0-9a-f]{64}$' "$df" \
    || { echo "nginx image base must be digest-pinned"; fail=1; }
  grep -q 'apk upgrade --no-cache' "$df" \
    || { echo "nginx image must apply Alpine security updates"; fail=1; }
  [ "$(grep -E '^USER ' "$df" | tail -1)" = "USER 101" ] \
    || { echo "nginx image must end as unprivileged user 101"; fail=1; }
fi
grep -q 'images/nginx' .github/workflows/*.yml \
  || { echo "CI must build and scan the patched nginx image"; fail=1; }

has_file "$sites" /etc/sysctl.d/90-unprivileged-ports.conf \
  && { echo "sites VM must not lower ip_unprivileged_port_start; publish on 8080"; fail=1; }
file_body "$sites" /etc/containers/systemd/users/1001/sites.pod | grep -q '^PublishPort=8080:8080$' \
  || { echo "sites pod must publish 8080:8080"; fail=1; }

vq=$(file_body "$sites" /etc/containers/systemd/users/1001/vitalsvg.container)
grep -q '^Environment=SSL_CERT_FILE=/etc/pve-ca.pem$' <<<"$vq" \
  || { echo "vitalsvg must verify Proxmox TLS against the pinned CA"; fail=1; }
grep -q '^Volume=/var/home/web/pve-root-ca.pem:/etc/pve-ca.pem:ro,Z$' <<<"$vq" \
  || { echo "vitalsvg must mount the pinned CA read-only"; fail=1; }
grep -q 'SKIP_TLS=true' <<<"$vq" \
  && { echo "vitalsvg must not skip TLS verification"; fail=1; }
has_file "$sites" /var/home/web/pve-root-ca.pem \
  || { echo "sites VM must ship the pinned Proxmox CA"; fail=1; }

jq -e '.systemd.units[]? | select(.name == "sshd.service" and .mask == true)' <<<"$sites" >/dev/null \
  && { echo "sites VM must keep sshd"; fail=1; }

rendered=$(TUNNEL_TOKEN=dummy-token scripts/render-cloudflared.sh)
jq -e '.storage.files[] | select(.path == "/etc/cloudflared/token.env" and .mode == 256 and .user.name == "tunnel")' <<<"$rendered" >/dev/null \
  || { echo "rendered cloudflared config must carry a 0400 tunnel-owned token file"; fail=1; }
grep -q "^EnvironmentFile=/etc/cloudflared/token.env" <<<"$(file_body "$cf" /etc/containers/systemd/users/1001/cloudflared.container)" \
  || { echo "cloudflared quadlet must read the token file"; fail=1; }
if file_body "$cf" /etc/containers/systemd/users/1001/cloudflared.container | grep -qE "^(User|Group)=0|^Environment=.*TOKEN"; then
  echo "cloudflared quadlet must not embed the token"; fail=1
fi
git check-ignore -q x.ign || { echo "*.ign must be gitignored"; fail=1; }

if git grep -nIE '(eyJ[A-Za-z0-9_-]{20,}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\b(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]+\.[0-9]+)' -- butane tofu docs >/dev/null; then
  echo "secret or private address committed"; fail=1
fi

if grep -hE '^\s*-?\s*uses:' .github/workflows/*.yml | grep -vqE 'uses: [^@ ]+@[0-9a-f]{40}( |$)'; then
  echo "workflow actions must be pinned to a full commit SHA"; fail=1
fi

tofu -chdir=tofu fmt -check -recursive || fail=1
tofu -chdir=tofu init -backend=false -input=false >/dev/null
tofu -chdir=tofu validate || fail=1

exit $fail

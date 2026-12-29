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

for q in nginx.container vitalsvg.container research-digest.container sites.pod; do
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
for q in nginx vitalsvg research-digest; do
  file_body "$sites" "/etc/containers/systemd/users/1001/$q.container" | grep -q '^Pod=sites.pod$' \
    || { echo "$q must join sites.pod"; fail=1; }
done
nginx_q=$(file_body "$sites" /etc/containers/systemd/users/1001/nginx.container)
grep -qE '^Image=ghcr\.io/usr-wwelsh/sites-nginx@sha256:[0-9a-f]{64}$' <<<"$nginx_q" \
  || { echo "nginx quadlet must run the patched ghcr image pinned by digest"; fail=1; }
grep -q "^Tmpfs=/var/cache/nginx:mode=1777$" <<<"$nginx_q" \
  || { echo "read-only nginx needs a tmpfs at /var/cache/nginx"; fail=1; }
grep -q "^Tmpfs=/var/lib/nginx/tmp:mode=1777$" <<<"$nginx_q" \
  || { echo "read-only Alpine nginx needs a tmpfs at /var/lib/nginx/tmp"; fail=1; }
grep -q "^Volume=/var/home/web/nginx/nginx.conf:/etc/nginx/nginx.conf:ro,Z$" <<<"$nginx_q" \
  || { echo "nginx quadlet must mount the web-owned config with ,Z"; fail=1; }

ngx_conf=$(file_body "$sites" /var/home/web/nginx/nginx.conf)
scanner_re=$(sed -n 's/^    ~\*(\(.*\)) 1;$/\1/p' <<<"$ngx_conf")
[[ -n $scanner_re ]] || { echo "nginx scanner map regex not found"; fail=1; }
python3 - "$scanner_re" <<'PY' || fail=1
import re, sys
rx = re.compile(sys.argv[1], re.I)
drop = ["/index.php", "/wp-content/x.php", "/a/b.PHP", "/shell.asp", "/x.aspx", "/x.jsp", "/x.cgi", "/wp-includes/js/x.js", "/phpinfo", "/_profiler/phpinfo", "/.env", "/.git/config", "/actuator/env", "/actuator/configprops", "/firebase-adminsdk.json", "/webroot/index.php/_environment", "/.kube/config", "/.docker/config.json", "/.netrc", "/.aws/credentials", "/.aws/credentials.bak", "/s3-credentials.bak", "/slaabid.sql", "/info.php.bak", "/a.old", "/x.swp", "/.ssh/id_rsa", "/.ssh/config", "/.npmrc", "/.composer/auth.json", "/.svn/wc.db", "/.hg/requires", "/config.json", "/config.js", "/env.js", "/env.json", "/env-config.js", "/appsettings.json", "/runtime-config.js", "/api/env.js", "/api/auth/appsettings.json", "/app/runtime-config.json", "/config.json?v=1", "/docker-compose.yml", "/openapi.json", "/api/swagger.json", "/app/db.js.map", "/_app/immutable/entry/start.js.map"]
keep = ["/", "/robots.txt", "/_app/immutable/entry/start.js", "/api/library/stream/abc", "/api/resources", "/badge/master.svg", "/app/digest.html", "/.well-known/security.txt", "/icons/icon.svg", "/api/library/old-songs", "/app/backup-guide.html", "/.vite/manifest.json", "/manifest.json", "/api/settings", "/app/settings.js", "/vendor/ort/ort-wasm-simd-threaded.asyncify.wasm", "/homelab/blob/main/config.json", "/repo/blob/main/docker-compose.yml"]
bad = [u for u in drop if not rx.search(u)] + [u for u in keep if rx.search(u)]
if bad:
    print("scanner map mismatch:", ", ".join(bad))
    sys.exit(1)
PY
grep -qxF '  limit_conn_status 429;' <<<"$ngx_conf" \
  || { echo "nginx must answer a connection limit with 429, the default 503 reads as an outage"; fail=1; }
file_body "$sites" /etc/systemd/user/podman.service.d/log-level.conf 2>/dev/null | grep -qxF 'Environment=LOGGING=--log-level=warn' \
  || { echo "podman API service must log at warn, vitalsvg polling floods the journal at info"; fail=1; }
grep -qF '"cc":"$http_cf_ipcountry"' <<<"$ngx_conf" \
  || { echo "nginx access log must record the Cloudflare country as cc, the traffic dashboard groups by it"; fail=1; }
grep -qF '"scan":$scanner' <<<"$ngx_conf" \
  || { echo "nginx access log must record the scanner flag as scan"; fail=1; }
for host in vitals research; do
  blk=$(awk -v h="server_name $host.wwel.sh;" 'index($0,h){f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
  grep -qF 'if ($request_method !~ ^(GET|HEAD)$) {' <<<"$blk" \
    || { echo "$host.wwel.sh is read-only and must reject methods other than GET and HEAD"; fail=1; }
done
grep -nE '^      +add_header ' <<<"$ngx_conf" >/dev/null \
  && { echo "add_header inside a location discards every inherited security header; keep add_header at server level"; fail=1; }
for host in vitals omnimux research; do
  blk=$(awk -v h="server_name $host.wwel.sh;" 'index($0,h){f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
  grep -q 'location = /robots.txt' <<<"$blk" && grep -q 'Content-Signal: search=' <<<"$blk" \
    || { echo "$host.wwel.sh must serve its own robots.txt with a Content-Signal"; fail=1; }
done
for host in vitals omnimux research; do
  blk=$(awk -v h="server_name $host.wwel.sh;" 'index($0,h){f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
  grep -q 'location = /.well-known/security.txt' <<<"$blk" \
    && grep -qF "Contact: mailto:hello@wwel.sh" <<<"$blk" \
    && grep -qF "Canonical: https://$host.wwel.sh/.well-known/security.txt" <<<"$blk" \
    && grep -qE 'Expires: 20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]+Z' <<<"$blk" \
    || { echo "$host.wwel.sh must serve an RFC 9116 security.txt with Contact, Expires and Canonical"; fail=1; }
done
omx_robots=$(awk 'index($0,"server_name omnimux.wwel.sh;"){f=1} f&&/location = \/robots.txt/{g=1} g{print} g&&/^    }$/{exit}' <<<"$ngx_conf")
grep -q 'Disallow: /\\n' <<<"$omx_robots" && grep -q 'search=no' <<<"$omx_robots" \
  || { echo "omnimux.wwel.sh must stay out of search"; fail=1; }
for host in vitals omnimux; do
  blk=$(awk -v h="server_name $host.wwel.sh;" 'index($0,h){f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
  for hdr in Content-Security-Policy X-Content-Type-Options X-Frame-Options Referrer-Policy Permissions-Policy Cross-Origin-Opener-Policy; do
    grep -qE "^    add_header $hdr .* always;$" <<<"$blk" \
      || { echo "$host.wwel.sh must send $hdr from nginx"; fail=1; }
  done
  grep -q "frame-ancestors 'none'" <<<"$blk" \
    || { echo "$host.wwel.sh CSP must forbid framing"; fail=1; }
done
hc_server=$(awk '/listen 127\.0\.0\.1:9199;/{f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
grep -q 'location = /healthz' <<<"$hc_server" && grep -q 'return 200' <<<"$hc_server" \
  || { echo "nginx must answer /healthz itself on a loopback-only listener, so its health never depends on a backend"; fail=1; }
grep -q 'return 444;' <<<"$hc_server" \
  || { echo "the health listener must drop everything except /healthz"; fail=1; }
grep -qE 'listen (0\.0\.0\.0:|\*:)?9199' <<<"$ngx_conf" \
  && { echo "the health listener must bind 127.0.0.1 only, never the pod's published address"; fail=1; }
grep -q '^HealthCmd=wget -qO- http://127.0.0.1:9199/healthz -T 2 || exit 1$' <<<"$nginx_q" \
  || { echo "nginx health check must hit its own loopback /healthz, a bare 127.0.0.1:8080 request is dropped by the 444 catch-all and can never pass"; fail=1; }
grep -qxF 'HealthInterval=5m' <<<"$nginx_q" \
  || { echo "nginx health check must run every 5m, each run is audited and logged"; fail=1; }
grep -qE '^PublishPort=9199' <<<"$(file_body "$sites" /etc/containers/systemd/users/1001/sites.pod)" \
  && { echo "the health port must never be published"; fail=1; }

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
grep -qF 'images/${{ matrix.image }}' .github/workflows/ci.yml \
  || { echo "CI must build the patched images from images/<name>"; fail=1; }
grep -qE 'image: \[nginx, navidrome, vector\]' .github/workflows/ci.yml \
  || { echo "CI must build and scan the nginx, navidrome and vector images"; fail=1; }

nd=images/navidrome/Dockerfile
[ -f "$nd" ] || { echo "patched navidrome image needs $nd"; fail=1; }
if [ -f "$nd" ]; then
  grep -qE '^FROM docker\.io/deluan/navidrome@sha256:[0-9a-f]{64}$' "$nd" \
    || { echo "navidrome image base must be digest-pinned"; fail=1; }
  grep -q 'apk upgrade --no-cache' "$nd" \
    || { echo "navidrome image must apply Alpine security updates"; fail=1; }
fi

vd=images/vector/Dockerfile
[ -f "$vd" ] || { echo "patched vector image needs $vd"; fail=1; }
if [ -f "$vd" ]; then
  grep -qE '^FROM docker\.io/timberio/vector:[0-9.]+-debian@sha256:[0-9a-f]{64}$' "$vd" \
    || { echo "vector image base must be the digest-pinned debian variant"; fail=1; }
  grep -q 'apt-get upgrade -y' "$vd" \
    || { echo "vector image must apply Debian security updates"; fail=1; }
fi

has_file "$sites" /etc/sysctl.d/90-unprivileged-ports.conf \
  && { echo "sites VM must not lower ip_unprivileged_port_start; publish on 8080"; fail=1; }
file_body "$sites" /etc/containers/systemd/users/1001/sites.pod | grep -q '^PublishPort=8080:8080$' \
  || { echo "sites pod must publish 8080:8080"; fail=1; }

vq=$(file_body "$sites" /etc/containers/systemd/users/1001/vitalsvg.container)
grep -qxF 'Environment=VITALSVG_POLL_INTERVAL=2m' <<<"$vq" \
  || { echo "vitalsvg must poll every 2m, the 30s default floods the journal and audit log"; fail=1; }
grep -q '^Environment=SSL_CERT_FILE=/etc/pve-ca.pem$' <<<"$vq" \
  || { echo "vitalsvg must verify Proxmox TLS against the pinned CA"; fail=1; }
grep -q '^Volume=/var/home/web/pve-root-ca.pem:/etc/pve-ca.pem:ro,Z$' <<<"$vq" \
  || { echo "vitalsvg must mount the pinned CA read-only"; fail=1; }
grep -q 'SKIP_TLS=true' <<<"$vq" \
  && { echo "vitalsvg must not skip TLS verification"; fail=1; }
has_file "$sites" /var/home/web/pve-root-ca.pem \
  || { echo "sites VM must ship the pinned Proxmox CA"; fail=1; }

grep -q '^EnvironmentFile=/etc/vitalsvg/pve.env$' <<<"$vq" \
  || { echo "vitalsvg must read Proxmox credentials from the rendered env file"; fail=1; }
grep -qE '^Secret=|^Environment=.*TOKEN' <<<"$vq" \
  && { echo "vitalsvg quadlet must not embed or depend on hand-made secrets"; fail=1; }

rq=$(file_body "$sites" /etc/containers/systemd/users/1001/research-digest.container)
grep -qE '^Image=ghcr\.io/usr-wwelsh/research-digest:' <<<"$rq" \
  || { echo "research-digest must run the ghcr image"; fail=1; }
grep -qE '^Image=ghcr\.io/usr-wwelsh/research-digest:stable$' <<<"$rq" \
  || { echo "research-digest must follow the stable tag"; fail=1; }
grep -q '^AutoUpdate=registry$' <<<"$rq" \
  || { echo "research-digest must track its stable tag with AutoUpdate=registry"; fail=1; }
grep -q '^Environment=ADDR=127.0.0.1:9101$' <<<"$rq" \
  || { echo "research-digest must listen on 127.0.0.1:9101, nginx owns 8080 in the pod"; fail=1; }
for k in ReadOnly=true DropCapability=ALL NoNewPrivileges=true; do
  grep -q "^$k$" <<<"$rq" || { echo "research-digest must set $k"; fail=1; }
done
file_body "$sites" /var/home/web/nginx/nginx.conf | grep -qE 'proxy_pass http://127\.0\.0\.1:9101' \
  || { echo "nginx must proxy research.wwel.sh to 127.0.0.1:9101"; fail=1; }
file_body "$sites" /var/home/web/nginx/nginx.conf | grep -q 'server_name research.wwel.sh;' \
  || { echo "nginx must serve research.wwel.sh"; fail=1; }

pq=$(file_body "$sites" /etc/containers/systemd/users/1001/portfolio.container 2>/dev/null || true)
grep -qx 'Image=ghcr.io/usr-wwelsh/portfolio:stable' <<<"$pq" \
  || { echo "portfolio must follow the stable tag"; fail=1; }
for k in Pod=sites.pod AutoUpdate=registry ReadOnly=true DropCapability=ALL NoNewPrivileges=true Tmpfs=/tmp; do
  grep -qxF "$k" <<<"$pq" || { echo "portfolio.container must set $k"; fail=1; }
done
pf=$(file_body "$sites" /var/home/web/nginx/nginx.conf | awk '/server_name wwel.sh www.wwel.sh;/{f=1} f{print} f&&/^  }$/{exit}')
for k in 'proxy_pass http://127.0.0.1:9102;' 'proxy_set_header X-Real-IP $remote_addr;' 'proxy_http_version 1.1;' 'limit_req zone=' 'if ($scanner) {' 'if ($request_method !~ ^(GET|HEAD)$) {'; do
  grep -qF "$k" <<<"$pf" || { echo "wwel.sh server block missing: $k"; fail=1; }
done
grep -q 'add_header' <<<"$pf" && { echo "wwel.sh security headers come from the portfolio container, adding them at the edge would duplicate them"; fail=1; }

gq=$(file_body "$sites" /etc/containers/systemd/users/1001/git-gallery.container 2>/dev/null || true)
grep -qx 'Image=ghcr.io/usr-wwelsh/git-gallery:stable' <<<"$gq" \
  || { echo "git-gallery must follow the stable tag"; fail=1; }
for k in Pod=sites.pod AutoUpdate=registry ReadOnly=true DropCapability=ALL NoNewPrivileges=true Tmpfs=/tmp; do
  grep -qxF "$k" <<<"$gq" || { echo "git-gallery.container must set $k"; fail=1; }
done
gl=$(awk '/server_name gallery.wwel.sh;/{f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
for k in 'proxy_pass http://127.0.0.1:9103;' 'proxy_set_header X-Real-IP $remote_addr;' 'limit_req zone=' 'if ($scanner) {' 'if ($request_method !~ ^(GET|HEAD)$) {'; do
  grep -qF "$k" <<<"$gl" || { echo "gallery.wwel.sh server block missing: $k"; fail=1; }
done
gr=$(awk '/server_name git.wwel.sh;/{f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx_conf")
for k in 'return 302 https://github.com/usr-wwelsh$request_uri;' 'limit_req zone=' 'location = /robots.txt'; do
  grep -qF "$k" <<<"$gr" || { echo "git.wwel.sh server block missing: $k"; fail=1; }
done
grep -qF '$scanner' <<<"$gr" && { echo "git.wwel.sh must not drop scanner matches, clone URLs contain .git"; fail=1; }

jq -e '.storage.files[] | select(.path == "/usr/local/bin/homelab-sync" and .mode == 493)' <<<"$sites" >/dev/null \
  || { echo "sites VM must ship an executable homelab-sync"; fail=1; }
file_body "$sites" /etc/homelab-sync/allowed_signers | grep -qE '^[^ ]+ namespaces="git" ssh-ed25519 [A-Za-z0-9+/]+$' \
  || { echo "allowed_signers must pin ed25519 signers for the git namespace"; fail=1; }
jq -e '.systemd.units[] | select(.name == "homelab-sync.timer" and .enabled == true)' <<<"$sites" >/dev/null \
  || { echo "homelab-sync.timer must be enabled"; fail=1; }
jq -e '.systemd.units[] | select(.name == "homelab-sync.service") | .contents | test("ExecStart=/usr/local/bin/homelab-sync") and test("NoNewPrivileges=true") and test("ProtectSystem=strict")' <<<"$sites" >/dev/null \
  || { echo "homelab-sync.service must run the script sandboxed"; fail=1; }
jq -e '.storage.files[] | select(.path == "/usr/local/bin/shame" and .mode == 493)' <<<"$sites" >/dev/null \
  || { echo "sites VM must ship an executable shame"; fail=1; }
jq -e '.systemd.units[] | select(.name == "shame.timer" and .enabled == true)' <<<"$sites" >/dev/null \
  || { echo "shame.timer must be enabled"; fail=1; }
jq -e '.systemd.units[] | select(.name == "shame.service") | .contents | test("NoNewPrivileges=true") and test("ProtectSystem=strict") and test("ReadWritePaths=/var/home/web/shame\n")' <<<"$sites" >/dev/null \
  || { echo "shame.service must run sandboxed with write access to its own directory only"; fail=1; }
file_body "$sites" /var/home/web/nginx/nginx.conf | grep -qE 'location = /shame \{' \
  || { echo "nginx.conf must serve /shame"; fail=1; }
file_body "$sites" /var/home/web/nginx/nginx.conf | grep -qE 'location = /shame\.json \{' \
  || { echo "nginx.conf must serve /shame.json for the README badge"; fail=1; }
jq -e '.systemd.units[] | select(.name == "shame.service") | .contents | test("shame --publish /var/home/web/shame")' <<<"$sites" >/dev/null \
  || { echo "shame.service must publish through shame --publish"; fail=1; }
file_body "$sites" /etc/containers/systemd/users/1001/nginx.container | grep -qE '^Volume=/var/home/web/shame:/srv/shame:ro' \
  || { echo "nginx must mount the shame directory read-only"; fail=1; }
jq -e '.storage.links[]? | select(.path == "/etc/systemd/user/timers.target.wants/podman-auto-update.timer")' <<<"$sites" >/dev/null \
  || { echo "podman-auto-update.timer must be enabled for rootless quadlets"; fail=1; }
file_body "$sites" /etc/systemd/user/podman-auto-update.timer.d/interval.conf | grep -qE '^OnCalendar=\*:0/[0-9]+$' \
  || { echo "podman-auto-update must run at least hourly"; fail=1; }
grep -q '^AutoUpdate=registry$' <<<"$(file_body "$sites" /etc/containers/systemd/users/1001/vitalsvg.container)" \
  || { echo "vitalsvg must track its stable tag with AutoUpdate=registry"; fail=1; }
grep -qE '^Image=ghcr\.io/usr-wwelsh/vitalsvg:stable$' <<<"$(file_body "$sites" /etc/containers/systemd/users/1001/vitalsvg.container)" \
  || { echo "vitalsvg must follow the stable tag"; fail=1; }

for q in podproxy.container; do
  has_file "$sites" "/etc/containers/systemd/users/1001/$q" || { echo "sites VM missing quadlet $q"; fail=1; }
done
has_file "$sites" /var/home/web/podproxy/nginx.conf || { echo "sites VM must ship the podman proxy config"; fail=1; }
jq -e '.storage.files[] | select(.path == "/var/home/web/podproxy/nginx.conf" and .user.name == "web")' <<<"$sites" >/dev/null \
  || { echo "podproxy nginx.conf must be owned by the rootless user so podman can relabel it"; fail=1; }
ppq=$(file_body "$sites" /etc/containers/systemd/users/1001/podproxy.container 2>/dev/null || true)
for k in Pod=sites.pod ContainerName=podproxy ReadOnly=true DropCapability=ALL NoNewPrivileges=true SecurityLabelDisable=true User=0 Volume=%t/podman/podman.sock:/run/podman/podman.sock Volume=/var/home/web/podproxy/nginx.conf:/etc/nginx/nginx.conf:ro,Z Volume=podproxy-run:/run/proxy; do
  grep -qxF "$k" <<<"$ppq" || { echo "podproxy.container must set $k"; fail=1; }
done
grep -qE '^Image=ghcr\.io/usr-wwelsh/sites-nginx@sha256:[0-9a-f]{64}$' <<<"$ppq" \
  || { echo "podproxy must run the patched nginx image pinned by digest"; fail=1; }
ppc=$(file_body "$sites" /var/home/web/podproxy/nginx.conf 2>/dev/null || true)
grep -q 'listen unix:/run/proxy/podman.sock;' <<<"$ppc" \
  || { echo "podproxy must listen on the shared unix socket"; fail=1; }
grep -qF 'if ($request_method != GET) { return 405; }' <<<"$ppc" \
  || { echo "podproxy must reject every method but GET"; fail=1; }
grep -qF 'location = /containers/json' <<<"$ppc" && grep -qF 'location ~ "^/containers/[0-9a-f]{64}/stats$"' <<<"$ppc" && grep -qF 'location / { return 404; }' <<<"$ppc" \
  || { echo "podproxy must allow only the container list and stats, everything else 404"; fail=1; }
vsq=$(file_body "$sites" /etc/containers/systemd/users/1001/vitalsvg.container)
for k in Volume=podproxy-run:/run/proxy:ro Environment=VITALSVG_DOCKER_ENABLED=true Environment=VITALSVG_DOCKER_SOURCE=podman Environment=VITALSVG_DOCKER_SOCKET=/run/proxy/podman.sock; do
  grep -qxF "$k" <<<"$vsq" || { echo "vitalsvg.container must set $k"; fail=1; }
done
grep -q 'podman.sock:' <<<"$vsq" && { echo "vitalsvg must never mount the real podman socket, only the proxy's"; fail=1; }
for q in nginx vitalsvg research-digest navidrome omnimux-api omnimux-web openobserve vector podproxy portfolio; do
  grep -qx "ContainerName=$q" <<<"$(file_body "$sites" /etc/containers/systemd/users/1001/$q.container)" \
    || { echo "$q.container must set ContainerName=$q so badges read /badge/podman/$q"; fail=1; }
done
scripts/test-sync.sh || fail=1
scripts/test-mirror.sh || fail=1
scripts/test-suricata.sh || fail=1
scripts/test-firewall.sh || fail=1
scripts/test-image-changed.sh || fail=1
scripts/test-shame.sh || fail=1
bi=$(awk '/^  built-images:/{f=1;next} f&&/^  [a-z]/{exit} f{print}' .github/workflows/ci.yml)
grep -q 'fetch-depth: 0' <<<"$bi" \
  || { echo "built-images needs full history so the changed-image range diff works"; fail=1; }
grep -qF '[[ $GITHUB_EVENT_NAME != push ]] || scripts/image-changed.sh "$IMAGE" "$BEFORE" "$GITHUB_SHA"' <<<"$bi" \
  || { echo "built-images must ask scripts/image-changed.sh whether images/<name> changed"; fail=1; }
grep -E "^\s+- if: .*github.ref == 'refs/heads/main'" <<<"$bi" | grep -q "steps.changed.outputs.changed == 'true'" \
  || { echo "an image must be published only on main and only when its own images/<name> changed"; fail=1; }
[[ $(grep -c "steps.changed.outputs.changed == 'true'" <<<"$bi") -ge 3 ]] \
  || { echo "an unchanged image must skip build, scan and publish on push"; fail=1; }
grep -qF '[[ $GITHUB_EVENT_NAME != push ]]' <<<"$bi" \
  || { echo "pull requests and the weekly schedule must still build and scan every image"; fail=1; }
butane --strict --files-dir butane butane/sites.bu | jq -e '.storage.filesystems[] | select(.path == "/var/mnt/o2" and .label == "o2data" and .wipeFilesystem == false and .device == "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi2")' >/dev/null \
  || { echo "sites must mount the OpenObserve data disk (scsi2) at /var/mnt/o2 without wiping it"; fail=1; }
for bu in butane/sites.bu butane/cloudflared.bu; do
  butane --strict --files-dir butane "$bu" | jq -e '.systemd.units[] | select(.name == "serial-getty@ttyS0.service" and .mask == true)' >/dev/null \
    || { echo "$bu must mask serial-getty@ttyS0.service, the VM has no serial device and the getty restarts forever, flooding the journal"; fail=1; }
  grep -q 'path: /etc/zincati/config.d/55-update-window.toml' "$bu" && grep -q 'strategy = "periodic"' "$bu" && grep -q 'start_time = "01:00"' "$bu" \
    || { echo "$bu must confine Zincati reboots to the 01:00 UTC window, immediate would reboot the public sites at any hour"; fail=1; }
done
grep -q '^OnCalendar=' proxmox/systemd/pct-fstrim.timer && grep -q '^Persistent=true' proxmox/systemd/pct-fstrim.timer \
  || { echo "pct-fstrim.timer must run on a schedule and catch up after downtime"; fail=1; }
grep -q 'pct fstrim' proxmox/systemd/pct-fstrim.service \
  || { echo "pct-fstrim.service must trim containers with pct fstrim"; fail=1; }
grep -q 'proxmox/hookscripts/suricata-mirror.sh' scripts/deploy.sh \
  || { echo "deploy.sh must ship the mirror hookscript to the Proxmox snippets dir"; fail=1; }
grep -q -- '--hookscript local:snippets/suricata-mirror.sh' scripts/deploy.sh \
  || { echo "deploy.sh must attach the mirror hookscript to the sites VM, a rebuilt VM loses it"; fail=1; }
awk '/--hookscript/{h=NR} /qm start/{s=NR} END{exit !(h && s && h<s)}' scripts/deploy.sh \
  || { echo "hookscript must be attached before qm start or the first post-start never fires"; fail=1; }

wf=.github/workflows/app-release.yml
[ -f "$wf" ] || { echo "reusable app release workflow missing"; fail=1; }
if [ -f "$wf" ]; then
  grep -q 'workflow_call:' "$wf" || { echo "app release must be a reusable workflow"; fail=1; }
  scan=$(grep -n 'anchore/scan-action' "$wf" | head -1 | cut -d: -f1)
  push=$(grep -n 'docker push' "$wf" | head -1 | cut -d: -f1)
  [[ -n $scan && -n $push && $scan -lt $push ]] || { echo "app release must scan before pushing"; fail=1; }
  grep -q 'fail-build: true' "$wf" || { echo "app release scan must fail the build"; fail=1; }
  grep -q ':stable' "$wf" || { echo "app release must move the stable tag"; fail=1; }
  grep '\${{ *inputs\.' "$wf" | grep -qv 'IMAGE_INPUT: ' \
    && { echo "app release must pass inputs through env, not shell"; fail=1; }
fi
[[ -f .grype.yaml ]] || { echo ".grype.yaml must hold the scan ignores"; fail=1; }
if [[ -f .grype.yaml ]]; then
  [[ $(grep -c '^  - vulnerability: CVE-' .grype.yaml) -eq $(grep -c '^      name: python$' .grype.yaml) ]] \
    || { echo "every grype ignore must be scoped to the python binary, nothing else"; fail=1; }
  grep -q 'vulnerability: CVE-' .grype.yaml || { echo ".grype.yaml must list the python CVEs with no released fix"; fail=1; }
fi
sed -n '/^  scan:/,/^  built-images:/p' .github/workflows/ci.yml | grep -q 'actions/checkout@' \
  || { echo "the scan job must check out the repo, grype reads .grype.yaml from it"; fail=1; }
grep -qE "^\s+- cron: '[0-9*/, ]+'" .github/workflows/ci.yml \
  || { echo "CI must rescan on a schedule so image rot shows up without a push"; fail=1; }
grep -q "severity-cutoff: \${{ github.event_name == 'schedule' && 'medium' || 'critical' }}" .github/workflows/ci.yml \
  || { echo "image scans must block pushes only on critical and report medium on the schedule"; fail=1; }
[[ $(grep -c "severity-cutoff: \${{ github.event_name == 'schedule' && 'medium' || 'critical' }}" .github/workflows/ci.yml) -eq 2 ]] \
  || { echo "built images must use the same critical-on-push, medium-on-schedule gate, upstream crates we cannot patch would block every push"; fail=1; }
grep -q 'butane/files/sites/quadlets' .github/workflows/ci.yml \
  || { echo "CI image scan matrix must include the synced quadlets"; fail=1; }

nq=$(file_body "$sites" /etc/containers/systemd/users/1001/navidrome.container 2>/dev/null || true)
aq=$(file_body "$sites" /etc/containers/systemd/users/1001/omnimux-api.container 2>/dev/null || true)
grep -qE '^Image=ghcr\.io/usr-wwelsh/sites-navidrome@sha256:[0-9a-f]{64}$' <<<"$nq" \
  || { echo "navidrome must run the patched ghcr image pinned by digest, upgrades migrate its DB and cannot be rolled back"; fail=1; }
grep -q '^AutoUpdate=' <<<"$nq" \
  && { echo "navidrome is pinned by digest, AutoUpdate would be a no-op"; fail=1; }
grep -q '^Volume=/var/mnt/music/music:/music:ro,z$' <<<"$nq" \
  || { echo "navidrome must mount the library read-only"; fail=1; }
grep -q '^Volume=/var/mnt/music/navidrome:/data:Z$' <<<"$nq" \
  || { echo "navidrome data must live on the music disk"; fail=1; }
grep -q '^Environment=ND_BASEURL=$' <<<"$nq" \
  || { echo "navidrome must keep the empty base url"; fail=1; }
grep -qE '^Image=ghcr\.io/usr-wwelsh/omnimux-api:stable$' <<<"$aq" \
  || { echo "omnimux-api must follow the stable tag"; fail=1; }
grep -q '^AutoUpdate=registry$' <<<"$aq" \
  || { echo "omnimux-api must track stable with AutoUpdate=registry"; fail=1; }
grep -q '^Volume=/var/mnt/music/music:/music:z$' <<<"$aq" \
  || { echo "omnimux-api must write to the library on the music disk"; fail=1; }
grep -q '^Volume=/var/mnt/music/omnimux:/data:Z$' <<<"$aq" \
  || { echo "omnimux-api data must live on the music disk"; fail=1; }
grep -q '^Environment=NAVIDROME_URL=http://127.0.0.1:4533$' <<<"$aq" \
  || { echo "omnimux-api must reach navidrome over the pod's localhost"; fail=1; }
grep -q '^EnvironmentFile=/etc/omnimux/api.env$' <<<"$aq" \
  || { echo "omnimux-api must read its JWT secret from the rendered env file"; fail=1; }
grep -qE 'UPDATER_TOKEN|omnimux-updater' <<<"$aq$nq" \
  && { echo "the opt-in updater is gone, quadlets must not reference it"; fail=1; }
for q in "$nq" "$aq"; do
  for k in Pod=sites.pod DropCapability=ALL NoNewPrivileges=true ReadOnly=true; do
    grep -q "^$k$" <<<"$q" || { echo "omniMux quadlets must set $k"; fail=1; }
  done
done

grep -q '^Environment="ND_SCANSCHEDULE=@every 1h"$' <<<"$nq" \
  || { echo "navidrome scan schedule has a space, quadlet needs the whole assignment quoted"; fail=1; }
wq=$(file_body "$sites" /etc/containers/systemd/users/1001/omnimux-web.container 2>/dev/null || true)
grep -qE '^Image=ghcr\.io/usr-wwelsh/omnimux-web:stable$' <<<"$wq" \
  || { echo "omnimux-web must follow the stable tag"; fail=1; }
grep -q '^AutoUpdate=registry$' <<<"$wq" \
  || { echo "omnimux-web must track stable with AutoUpdate=registry"; fail=1; }
for k in Pod=sites.pod ReadOnly=true NoNewPrivileges=true DropCapability=ALL; do
  grep -q "^$k$" <<<"$wq" || { echo "omnimux-web must set $k"; fail=1; }
done
grep -q '^AddCapability=' <<<"$wq" \
  && { echo "omnimux-web is unprivileged, it must not add capabilities"; fail=1; }
grep -q '^Tmpfs=/var/lib/nginx/tmp:mode=1777$' <<<"$wq" \
  || { echo "omnimux-web needs /var/lib/nginx/tmp as tmpfs on a read-only rootfs"; fail=1; }
oq=$(file_body "$sites" /etc/containers/systemd/users/1001/openobserve.container 2>/dev/null || true)
for k in Pod=sites.pod DropCapability=ALL NoNewPrivileges=true ReadOnly=true Environment=ZO_DATA_DIR=/data Environment=ZO_TELEMETRY=false Environment=ZO_COMPACT_DATA_RETENTION_DAYS=14 EnvironmentFile=/etc/openobserve/root.env Volume=/var/mnt/o2/openobserve:/data:Z; do
  grep -qxF "$k" <<<"$oq" || { echo "openobserve.container must set $k"; fail=1; }
done
grep -qE '^Image=docker\.io/openobserve/openobserve:v[0-9.]+@sha256:[0-9a-f]{64}$' <<<"$oq" \
  || { echo "openobserve must be pinned by version and digest"; fail=1; }
grep -qE '^Environment=ZO_ROOT_USER_PASSWORD' <<<"$oq" \
  && { echo "the OpenObserve root password must come from the rendered env file, never the quadlet"; fail=1; }
file_body "$sites" /etc/containers/systemd/users/1001/sites.pod | grep -qx 'PublishPort=5080:5080' \
  || { echo "sites.pod must publish the OpenObserve UI on 5080, the firewall limits it to the dev machine"; fail=1; }
vcq=$(file_body "$sites" /etc/containers/systemd/users/1001/vector.container 2>/dev/null || true)
for k in Pod=sites.pod DropCapability=ALL NoNewPrivileges=true ReadOnly=true GroupAdd=keep-groups Volume=/var/log/journal:/var/log/journal:ro Volume=/var/home/web/vector/vector.yaml:/etc/vector/vector.yaml:ro,Z Volume=/var/home/web/vector/secrets.json:/etc/vector/secrets.json:ro,Z Environment=PROCFS_ROOT=/host/proc Environment=SYSFS_ROOT=/host/sys Volume=/proc:/host/proc:ro Volume=/sys:/host/sys:ro Volume=/var/home/web/pve-root-ca.pem:/etc/vector/pve-ca.pem:ro; do
  grep -qxF "$k" <<<"$vcq" || { echo "vector.container must set $k"; fail=1; }
done
grep -qE '^Image=ghcr\.io/usr-wwelsh/sites-vector@sha256:[0-9a-f]{64}$' <<<"$vcq" \
  || { echo "vector must run the patched ghcr image pinned by digest"; fail=1; }
grep -q '^Volume=.*:/var/log/journal' <<<"$vcq" && ! grep -qx 'Volume=/var/log/journal:/var/log/journal:ro' <<<"$vcq" \
  && { echo "the journal must be mounted read-only"; fail=1; }
jq -e '.passwd.users[] | select(.name == "web" and (.groups // [] | index("systemd-journal")))' <<<"$sites" >/dev/null \
  || { echo "web must be in systemd-journal so vector can read the journal through keep-groups"; fail=1; }
[[ $(jq -r '[.passwd.users[] | select(.groups // [] | index("systemd-journal")) | .name] | join(",")' <<<"$sites") == web ]] \
  || { echo "only web may join systemd-journal"; fail=1; }
grep -qE 'EnvironmentFile=|root.env' <<<"$vcq" && { echo "vector gets its credential from the secrets file, never an env file or the OpenObserve root env"; fail=1; }
grep -qE '\$\{|password:' butane/files/sites/vector.yaml \
  && { echo "vector 0.63 does not interpolate env vars unless a dangerous flag is set, ships the literal text; use the SECRET[o2.auth] file backend"; fail=1; }
[[ $(grep -c 'Authorization: SECRET\[o2.auth\]' butane/files/sites/vector.yaml) == $(grep -cE '^    type: http$|^    type: prometheus_remote_write$' butane/files/sites/vector.yaml) ]] \
  || { echo "every vector sink must send Authorization: SECRET[o2.auth]"; fail=1; }
jq -e '.storage.files[] | select(.path == "/etc/audit/rules.d/audit.rules" and .overwrite == true)' <<<"$sites" >/dev/null \
  || { echo "sites must overwrite /etc/audit/rules.d/audit.rules, the image default is -a never,task which disables auditing"; fail=1; }
ar=$(cat butane/files/sites/audit.rules)
grep -qE 'never,task|^-e 2' <<<"$ar" && { echo "audit rules must not disable task auditing or lock the rules immutable"; fail=1; }
for k in 'execve.*-k container_exec' 'execve.*-k user_exec' '-w /etc/containers/systemd .*-k quadlet_change' '-w /etc/ssh .*-k ssh_config' '-w /etc/passwd .*-k identity' '-w /etc/shadow .*-k identity' '-w /etc/sudoers.d .*-k identity' '-w /var/home/web/nginx .*-k nginx_conf' '-w /etc/zincati .*-k update_config' '-w /usr/local/bin .*-k local_bin'; do
  grep -qE -- "$k" <<<"$ar" || { echo "audit.rules missing: $k"; fail=1; }
done
grep -q 'cgroups' butane/files/sites/vector.yaml && grep -q 'user@1001.service/app.slice' butane/files/sites/vector.yaml \
  || { echo "vector must collect per-container cgroup metrics under the web user's app.slice"; fail=1; }
grep -q 'SECRET\[o2.pve_auth\]' butane/files/sites/vector.yaml && grep -q 'SECRET\[o2.pve_host\]' butane/files/sites/vector.yaml \
  || { echo "vector must poll the Proxmox API with the token and host from the secrets file"; fail=1; }
has_file "$sites" /var/home/web/vector/vector.yaml || { echo "sites VM must ship the vector config"; fail=1; }
scripts/test-vector.sh >/dev/null 2>&1 || { echo "vector config must pass scripts/test-vector.sh"; fail=1; }
file_body "$sites" /etc/containers/systemd/users/1001/sites.pod | grep -q '^AddHost=omnimux-api:127.0.0.1$' \
  || { echo "sites pod must resolve omnimux-api to localhost for the web image's proxy_pass"; fail=1; }
ngx=$(file_body "$sites" /var/home/web/nginx/nginx.conf)
grep -q 'server_name omnimux.wwel.sh;' <<<"$ngx" \
  || { echo "nginx must serve omnimux.wwel.sh"; fail=1; }
omx=$(awk '/server_name omnimux.wwel.sh;/{f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx")
grep -q 'proxy_pass http://127.0.0.1:8081;' <<<"$omx" \
  || { echo "nginx must proxy omnimux.wwel.sh to the web container on 127.0.0.1:8081"; fail=1; }
grep -q 'client_max_body_size 6m;' <<<"$omx" \
  || { echo "omnimux vhost must allow the 6m uploads the api accepts"; fail=1; }
grep -q 'proxy_buffering off;' <<<"$omx" \
  || { echo "omnimux vhost must not buffer audio streams"; fail=1; }
grep -q 'proxy_set_header X-Forwarded-Proto https;' <<<"$omx" \
  || { echo "omnimux vhost must tell the app it is served over https"; fail=1; }
grep -q '^\s*if (\$scanner)' <<<"$omx" \
  || { echo "omnimux vhost must keep the scanner 444 rule"; fail=1; }

grep -q '^UserNS=' <<<"$nq$aq$wq" \
  && { echo "pod members cannot set UserNS, container root already maps to the web user"; fail=1; }
grep -q 'limit_req_zone \$binary_remote_addr zone=perapp:10m rate=60r/s;' <<<"$ngx" \
  || { echo "nginx needs a higher-rate zone for apps that fetch many small files per page"; fail=1; }
grep -q 'limit_req_status 429;' <<<"$ngx" \
  || { echo "rate limiting must answer 429, not a misleading 503"; fail=1; }
vit=$(awk '/server_name vitals.wwel.sh;/{f=1} f{print} f&&/^  }$/{exit}' <<<"$ngx")
for v in "$vit" "$omx"; do
  grep -q 'limit_req zone=perapp burst=' <<<"$v" \
    || { echo "vitals and omnimux load many assets per page and must use the perapp zone"; fail=1; }
done
music_fs='.storage.filesystems[]? | select(.path == "/var/mnt/music")'
jq -e "$music_fs | select(.device == \"/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1\" and .format == \"ext4\" and .label == \"music\")" <<<"$sites" >/dev/null \
  || { echo "sites VM must format the scsi1 data disk ext4 with label music at /var/mnt/music"; fail=1; }
jq -e "$music_fs | select(.wipe_filesystem != true)" <<<"$sites" >/dev/null \
  || { echo "music filesystem must never be wiped, a rebuild has to keep the library"; fail=1; }
jq -e '.systemd.units[]? | select(.name == "var-mnt-music.mount" and .enabled == true)' <<<"$sites" >/dev/null \
  || { echo "sites VM must mount the music disk at boot"; fail=1; }
jq -e '.storage.directories[]? | select(.path == "/var/mnt/music" and .user.name == "web")' <<<"$sites" >/dev/null \
  || { echo "music mount must be owned by the rootless web user"; fail=1; }

jq -e '.systemd.units[]? | select(.name == "sshd.service" and .mask == true)' <<<"$sites" >/dev/null \
  && { echo "sites VM must keep sshd"; fail=1; }

hk=$(mktemp -d)
ssh-keygen -q -t ed25519 -N '' -C test -f "$hk/k"
test_hostkey=$(base64 -w0 "$hk/k")
sites_env="CLOUDFLARE_API_TOKEN=cfTestToken_0123456789abcdefghijklmnopqrstuv CLOUDFLARE_ZONE_ID=0123456789abcdef0123456789abcdef PVE_HOST=pve.example:8006 PVE_TOKEN_ID=audit@pve!vitals PVE_TOKEN_SECRET=00000000-aaaa-bbbb-cccc-dddddddddddd OMNIMUX_JWT_SECRET=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef SITES_SSH_HOST_KEY=$test_hostkey OPENOBSERVE_ROOT_PASSWORD=Sup3r-secret-pass!"
rendered_sites=$(env $sites_env scripts/render-sites.sh 2>/dev/null || true)
jq -e '.storage.files[] | select(.path == "/etc/vitalsvg/pve.env" and .mode == 256 and .user.name == "web")' <<<"$rendered_sites" >/dev/null 2>&1 \
  || { echo "rendered sites config must carry a 0400 web-owned Proxmox env file"; fail=1; }
env_body=$(jq -r '.storage.files[]? | select(.path == "/etc/vitalsvg/pve.env") | .contents.source' <<<"$rendered_sites" 2>/dev/null | sed 's/^data:,//' | python3 -c 'import sys,urllib.parse;sys.stdout.write(urllib.parse.unquote(sys.stdin.read()))')
for k in VITALSVG_PROXMOX_HOST VITALSVG_PROXMOX_TOKEN_ID VITALSVG_PROXMOX_TOKEN_SECRET; do
  grep -q "^$k=." <<<"$env_body" || { echo "rendered env file missing $k"; fail=1; }
done
jq -e '.storage.files[] | select(.path == "/etc/omnimux/api.env" and .mode == 256 and .user.name == "web")' <<<"$rendered_sites" >/dev/null 2>&1 \
  || { echo "rendered sites config must carry a 0400 web-owned omniMux env file"; fail=1; }
jq -r '.storage.files[]? | select(.path == "/etc/omnimux/api.env") | .contents.source' <<<"$rendered_sites" 2>/dev/null | grep -q '^data:,JWT_SECRET%3D0123456789abcdef' \
  || { echo "omniMux env file must carry JWT_SECRET"; fail=1; }
jq -e '.storage.files[] | select(.path == "/etc/openobserve/root.env" and .mode == 256 and .user.name == "web")' <<<"$rendered_sites" >/dev/null 2>&1 \
  || { echo "rendered sites config must carry a 0400 web-owned OpenObserve env file"; fail=1; }
oo_env=$(jq -r '.storage.files[]? | select(.path == "/etc/openobserve/root.env") | .contents.source' <<<"$rendered_sites" 2>/dev/null | sed 's/^data:,//' | python3 -c 'import sys,urllib.parse;sys.stdout.write(urllib.parse.unquote(sys.stdin.read()))')
grep -qx "ZO_ROOT_USER_PASSWORD=Sup3r-secret-pass!" <<<"$oo_env" || { echo "OpenObserve env file must carry ZO_ROOT_USER_PASSWORD"; fail=1; }
env $sites_env OPENOBSERVE_ROOT_PASSWORD=weak scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject an OpenObserve password OpenObserve itself would refuse"; fail=1; }
env -u OPENOBSERVE_ROOT_PASSWORD ${sites_env% OPENOBSERVE_ROOT_PASSWORD=*} scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must require OPENOBSERVE_ROOT_PASSWORD"; fail=1; }
jq -e '.storage.files[] | select(.path == "/var/home/web/vector/secrets.json" and .mode == 256 and .user.name == "web")' <<<"$rendered_sites" >/dev/null 2>&1 \
  || { echo "rendered sites config must carry a 0400 web-owned vector secrets file"; fail=1; }
vec_auth=$(jq -r '.storage.files[]? | select(.path == "/var/home/web/vector/secrets.json") | .contents.source' <<<"$rendered_sites" 2>/dev/null | sed 's/^data:,//' | python3 -c 'import sys,urllib.parse;sys.stdout.write(urllib.parse.unquote(sys.stdin.read()))' | jq -r '.auth // empty')
[[ $vec_auth == "Basic $(printf '%s' 'admin@sites.local:Sup3r-secret-pass!' | base64 -w0)" ]] \
  || { echo "vector secrets file must carry {\"auth\": \"Basic base64(email:password)\"}"; fail=1; }
vec_secrets=$(jq -r '.storage.files[]? | select(.path == "/var/home/web/vector/secrets.json") | .contents.source' <<<"$rendered_sites" 2>/dev/null | sed 's/^data:,//' | python3 -c 'import sys,urllib.parse;sys.stdout.write(urllib.parse.unquote(sys.stdin.read()))')
[[ $(jq -r '.pve_auth // empty' <<<"$vec_secrets") == "PVEAPIToken=audit@pve!vitals=00000000-aaaa-bbbb-cccc-dddddddddddd" && $(jq -r '.pve_host // empty' <<<"$vec_secrets") == "pve.example:8006" ]] \
  || { echo "vector secrets file must carry pve_auth (PVEAPIToken=id=secret) and pve_host"; fail=1; }
[[ $(jq -r '.cf_auth // empty' <<<"$vec_secrets") == "Bearer cfTestToken_0123456789abcdefghijklmnopqrstuv" ]] \
  || { echo "vector secrets file must carry cf_auth (Bearer token)"; fail=1; }
jq -e '.cf_body | fromjson | .query | contains("0123456789abcdef0123456789abcdef") and contains("httpRequests1dGroups") and contains("date_geq")' <<<"$vec_secrets" >/dev/null 2>&1 \
  || { echo "vector secrets file must carry a cf_body GraphQL query scoped to the zone"; fail=1; }
grep -q 'SECRET\[o2.cf_auth\]' butane/files/sites/vector.yaml && grep -q 'SECRET\[o2.cf_body\]' butane/files/sites/vector.yaml \
  || { echo "vector must poll Cloudflare analytics with the token and query from the secrets file"; fail=1; }
env ${sites_env#* } scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must require CLOUDFLARE_API_TOKEN"; fail=1; }
env $sites_env CLOUDFLARE_ZONE_ID=nothex scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject a zone id that is not 32 hex chars"; fail=1; }
env $sites_env CLOUDFLARE_API_TOKEN=$'x\nEVIL=1' scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject a Cloudflare token with newlines"; fail=1; }
pub=butane/files/sites/ssh_host_ed25519_key.pub
ssh-keygen -l -f "$pub" 2>/dev/null | grep -q 'ED25519' \
  || { echo "$pub must be a valid ed25519 public key"; fail=1; }
jq -e --rawfile pub "$pub" '.storage.files[]? | select(.path == "/etc/ssh/ssh_host_ed25519_key.pub" and .mode == 420)' <<<"$sites" >/dev/null \
  || { echo "sites VM must ship the pinned host public key at 0644"; fail=1; }
[[ $(file_body "$sites" /etc/ssh/ssh_host_ed25519_key.pub) == "$(cat "$pub")" ]] \
  || { echo "shipped host public key must equal $pub"; fail=1; }
has_file "$sites" /etc/ssh/ssh_host_ed25519_key \
  && { echo "the private host key must never be in sites.bu, it is injected from sops at render time"; fail=1; }
[[ $(file_body "$sites" /etc/ssh/sshd_config.d/10-pinned-hostkey.conf) == "HostKey /etc/ssh/ssh_host_ed25519_key" ]] \
  || { echo "sshd must offer only the pinned ed25519 host key, or clients see a different key after every rebuild"; fail=1; }
git grep -lE 'BEGIN [A-Z ]*PRIVATE KEY' -- . ':!scripts/check.sh' ':!scripts/test-*.sh' | grep -q . \
  && { echo "a private key is committed"; fail=1; }
jq -e '.storage.files[]? | select(.path == "/etc/ssh/ssh_host_ed25519_key" and .mode == 384 and .user.name == "root")' <<<"$rendered_sites" >/dev/null 2>&1 \
  || { echo "rendered sites config must carry the pinned private host key at 0600 owned by root"; fail=1; }
jq -r '.storage.files[]? | select(.path == "/etc/ssh/ssh_host_ed25519_key") | .contents.source' <<<"$rendered_sites" 2>/dev/null | sed 's/^data:;base64,//' | base64 -d >"$hk/out" 2>/dev/null
chmod 600 "$hk/out"
[[ $(ssh-keygen -y -f "$hk/out" 2>/dev/null | cut -d' ' -f1,2) == "$(cut -d' ' -f1,2 "$hk/k.pub")" ]] \
  || { echo "rendered host key must decode to the exact key from SITES_SSH_HOST_KEY"; fail=1; }
env -u SITES_SSH_HOST_KEY ${sites_env% SITES_SSH_HOST_KEY=*} scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must require SITES_SSH_HOST_KEY"; fail=1; }
env $sites_env SITES_SSH_HOST_KEY='not base64!' scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject a host key that is not base64"; fail=1; }
env $sites_env SITES_SSH_HOST_KEY=$'AAAA\nEVIL=1' scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject a host key with newlines"; fail=1; }
rm -rf "$hk"
env $sites_env OMNIMUX_JWT_SECRET=short scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject a JWT secret that is not 64 hex chars"; fail=1; }
env -u OMNIMUX_JWT_SECRET PVE_HOST=pve.example:8006 PVE_TOKEN_ID=audit@pve!vitals PVE_TOKEN_SECRET=00000000-aaaa-bbbb-cccc-dddddddddddd scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must require OMNIMUX_JWT_SECRET"; fail=1; }
PVE_HOST=pve.example:8006 PVE_TOKEN_ID=audit@pve!vitals PVE_TOKEN_SECRET=$'x\nEVIL=1' scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must reject values with newlines"; fail=1; }
env -u PVE_TOKEN_SECRET PVE_HOST=pve.example:8006 PVE_TOKEN_ID=audit@pve!vitals scripts/render-sites.sh >/dev/null 2>&1 \
  && { echo "render-sites must require all three values"; fail=1; }

rendered=$(TUNNEL_TOKEN=dummy-token scripts/render-cloudflared.sh)
jq -e '.storage.files[] | select(.path == "/etc/cloudflared/token.env" and .mode == 256 and .user.name == "tunnel")' <<<"$rendered" >/dev/null \
  || { echo "rendered cloudflared config must carry a 0400 tunnel-owned token file"; fail=1; }
grep -q "^EnvironmentFile=/etc/cloudflared/token.env" <<<"$(file_body "$cf" /etc/containers/systemd/users/1001/cloudflared.container)" \
  || { echo "cloudflared quadlet must read the token file"; fail=1; }
if file_body "$cf" /etc/containers/systemd/users/1001/cloudflared.container | grep -qE "^(User|Group)=0|^Environment=.*TOKEN"; then
  echo "cloudflared quadlet must not embed the token"; fail=1
fi
git check-ignore -q x.ign || { echo "*.ign must be gitignored"; fail=1; }

grep -qE '^\s+age:\s+age1[a-z0-9]{50,}' .sops.yaml 2>/dev/null \
  || { echo ".sops.yaml must name an age recipient"; fail=1; }
grep -q 'sops exec-env secrets.enc.yaml' scripts/with-secrets.sh 2>/dev/null \
  || { echo "scripts/with-secrets.sh must run commands under sops exec-env"; fail=1; }
[[ -x scripts/with-secrets.sh ]] || { echo "scripts/with-secrets.sh must be executable"; fail=1; }
git check-ignore -q secrets.yaml || { echo "plaintext secrets.yaml must be gitignored"; fail=1; }
while IFS= read -r f; do
  grep -q '^sops:' "$f" && ! grep -qvE '^(sops:|  |#|$|[A-Za-z0-9_]+: ENC\[)' "$f" \
    || { echo "$f must be fully sops-encrypted"; fail=1; }
done < <(git ls-files '*.enc.yaml')
[[ -n $(git ls-files 'secrets.enc.yaml') ]] || { echo "secrets.enc.yaml must be committed"; fail=1; }

if git grep -nIE '(eyJ[A-Za-z0-9_-]{20,}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\b(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]+\.[0-9]+)' -- butane tofu docs | grep -vE '"(10\.0\.0\.0/8|172\.16\.0\.0/12|192\.168\.0\.0/16)"' | grep -q .; then
  echo "secret or private address committed"; fail=1
fi

if grep -hE '^\s*-?\s*uses:' .github/workflows/*.yml | grep -vqE 'uses: [^@ ]+@[0-9a-f]{40}( |$)'; then
  echo "workflow actions must be pinned to a full commit SHA"; fail=1
fi

stub=$(mktemp -d)
printf '#!/usr/bin/env bash\nexit 0\n' >"$stub/tofu"
cat >"$stub/ssh" <<'EOF'
#!/usr/bin/env bash
echo "ARGS: $*" >>"$STUB_LOG"
if [[ "$*" == *"qm status"* ]]; then echo "status: ${STUB_STATUS:-stopped}"
elif [[ "$*" == *"cat >"* ]]; then cat >>"$STUB_LOG"; fi
EOF
chmod +x "$stub/tofu" "$stub/ssh"
deploy() { env PATH="$stub:$PATH" STUB_LOG="$stub/log" $sites_env TUNNEL_TOKEN=dummy-token "$@"; }
ign_list() { find . -maxdepth 1 -name '*.ign' | sort; }
ign_before=$(ign_list)
: >"$stub/log"; deploy scripts/deploy.sh sites >/dev/null 2>&1 || true
grep -q "qm set 202 --args '-fw_cfg name=opt/com.coreos/config,file=/run/deploy-sites.ign' && qm start 202 && qm set 202 --delete args" "$stub/log" \
  || { echo "deploy must start VM 202 from a tmpfs snippet, then drop args so the VM can restart"; fail=1; }
[[ $(grep -c '^ARGS:.*ControlMaster=auto.*ControlPersist' "$stub/log") -eq $(grep -c '^ARGS:' "$stub/log") ]] \
  || { echo "deploy must share one ssh connection so the password is asked once"; fail=1; }
grep -q "trap 'rm -f /run/deploy-sites.ign' EXIT" "$stub/log" \
  || { echo "deploy must delete the snippet on any exit, including a dropped connection"; fail=1; }
grep -qE '/var/lib/vz[^ ]*\.ign' "$stub/log" && { echo "deploy must keep plaintext ignition off disk"; fail=1; }
awk '/--hookscript/{h=NR} /qm start 202/{s=NR} END{exit !(h && s && h<s)}' "$stub/log" \
  || { echo "deploy must attach the hookscript to VM 202 before it starts"; fail=1; }
grep -q 'VITALSVG_PROXMOX_TOKEN_SECRET' "$stub/log" \
  || { echo "deploy must stream the rendered ignition to the host"; fail=1; }
: >"$stub/log"; deploy scripts/deploy.sh cloudflared >/dev/null 2>&1 || true
grep -q 'qm set 201 --args' "$stub/log" || { echo "deploy must attach cloudflared.ign to VM 201"; fail=1; }
grep -q -- '--hookscript' "$stub/log" && { echo "only the sites VM gets the mirror hookscript"; fail=1; }
grep -q 'suricata-mirror.sh 202 post-start' "$stub/log" && { echo "only the sites deploy re-runs the mirror hook"; fail=1; }
[[ $ign_before == "$(ign_list)" ]] || { echo "deploy must not leave ignition files on the dev machine"; fail=1; }
: >"$stub/log"; STUB_STATUS=running deploy scripts/deploy.sh sites >/dev/null 2>&1 || true
grep -qE 'qm start|cat > /run/' "$stub/log" && { echo "deploy must not touch a VM that is not stopped"; fail=1; }
grep -q -- '--hookscript local:snippets/suricata-mirror.sh' "$stub/log" \
  || { echo "deploy must still attach the hookscript to a running sites VM, it applies at the next start"; fail=1; }
grep -q 'suricata-mirror.sh 202 post-start' "$stub/log" \
  || { echo "deploy must re-run the mirror hook for a running sites VM, a live NIC change wipes the tc rules and no hook phase fires"; fail=1; }
deploy scripts/deploy.sh bogus >/dev/null 2>&1 && { echo "deploy must reject unknown targets"; fail=1; }
cat >"$stub/sops" <<'EOF'
#!/usr/bin/env bash
echo "SOPS: $1 $2" >>"$STUB_LOG"
export PVE_HOST=pve.example:8006 PVE_TOKEN_ID=audit@pve!vitals PVE_TOKEN_SECRET=00000000-aaaa-bbbb-cccc-dddddddddddd OMNIMUX_JWT_SECRET=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef TUNNEL_TOKEN=dummy-token
exec bash -c "$3"
EOF
chmod +x "$stub/sops"
: >"$stub/log"; env -u PVE_HOST PATH="$stub:$PATH" STUB_LOG="$stub/log" scripts/deploy.sh sites >/dev/null 2>&1 || true
grep -q 'SOPS: exec-env secrets.enc.yaml' "$stub/log" && grep -q 'qm start 202' "$stub/log" \
  || { echo "deploy must load its own secrets through sops"; fail=1; }
rm -rf "$stub"

[[ $(grep -cE 'ignore_changes = \[kvm_arguments, started(, hook_script_file_id)?\]' tofu/main.tf) -eq 2 ]] \
  || { echo "both VMs must ignore started so tofu never stops a running VM"; fail=1; }
grep -q 'ignore_changes = \[kvm_arguments, started, hook_script_file_id\]' tofu/main.tf \
  || { echo "sites must ignore hook_script_file_id, deploy.sh sets it as root and the tofu token cannot, so tofu would try to remove it"; fail=1; }

tofu -chdir=tofu fmt -check -recursive || fail=1
tofu -chdir=tofu init -backend=false -input=false >/dev/null
tofu -chdir=tofu validate || fail=1
tofu -chdir=tofu test >/dev/null || { echo "tofu tests failed"; fail=1; }

exit $fail

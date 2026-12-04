#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
script=$root/butane/files/homelab-sync.sh
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"

ok() { local d=$1; shift; "$@" >/dev/null 2>&1 || { echo "sync: $d"; fail=1; }; }
no() { local d=$1; shift; "$@" >/dev/null 2>&1 && { echo "sync: $d"; fail=1; }; return 0; }

ssh-keygen -q -t ed25519 -N '' -C '' -f "$t/good"
ssh-keygen -q -t ed25519 -N '' -C '' -f "$t/evil"
echo "tester@example.com namespaces=\"git\" $(cut -d' ' -f1,2 "$t/good.pub")" >"$t/signers"

cat >"$t/bin/runuser" <<'STUB'
#!/usr/bin/env bash
exec "${@:4}"
STUB
cat >"$t/bin/podman" <<'STUB'
#!/usr/bin/env bash
echo "podman $*" >>"$STUB_LOG"
for a in "$@"; do [[ $a == *:/etc/nginx/nginx.conf:ro ]] && grep -q invalid "${a%%:*}" && exit 1; done
exit 0
STUB
cat >"$t/bin/quadlet" <<'STUB'
#!/usr/bin/env bash
echo "quadlet $*" >>"$STUB_LOG"
grep -rq MALFORMED "$QUADLET_UNIT_DIRS" && exit 1
exit 0
STUB
cat >"$t/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"$STUB_LOG"
if [[ $2 == is-active ]]; then ! grep -q BROKEN "$SYNC_QUADLET_DIR"/*.container; fi
STUB
chmod +x "$t/bin/"*

origin=$t/origin
git init -q -b main "$origin"
git -C "$origin" config user.email tester@example.com
git -C "$origin" config user.name tester
git -C "$origin" config gpg.format ssh
d=$origin/butane/files/sites
mkdir -p "$d/quadlets"

commit() { git -C "$origin" add -A; git -C "$origin" -c user.signingkey="${KEY:-$t/good}" commit -q -S -m "$1"; }
head() { git -C "$origin" rev-parse HEAD; }
applied() { cat "$t/state/applied" 2>/dev/null || true; }
log_count() { grep -c "$1" "$t/log" || true; }
run() {
  env PATH="$t/bin:$PATH" STUB_LOG="$t/log" GIT_ALLOW_PROTOCOL=file \
    SYNC_URL="$origin" SYNC_STATE="$t/state" SYNC_SIGNERS="$t/signers" \
    SYNC_QUADLET_DIR="$t/q" SYNC_NGINX_DIR="$t/n" SYNC_VECTOR_DIR="$t/v" SYNC_PODPROXY_DIR="$t/p" SYNC_QUADLET_BIN="$t/bin/quadlet" \
    SYNC_NGINX_OWNER="$(id -un):$(id -gn)" SYNC_HEALTH_TIMEOUT=2 "$script"
}
mkdir -p "$t/q" "$t/n" "$t/v" "$t/p"
: >"$t/log"

printf 'Image=x@sha256:aa\n' >"$d/quadlets/nginx.container"
printf 'Image=y:stable\n' >"$d/quadlets/vitalsvg.container"
printf '[Pod]\nPodName=sites\n' >"$d/quadlets/sites.pod"
echo v1 >"$d/nginx.conf"
echo vec1 >"$d/vector.yaml"
echo pp1 >"$d/podproxy.conf"
printf 'Image=v:1\n' >"$d/quadlets/vector.container"
commit one; c1=$(head)

ok "first signed commit must apply" run
[[ $(applied) == "$c1" ]] || { echo "sync: applied commit must be recorded"; fail=1; }
[[ $(cat "$t/n/nginx.conf" 2>/dev/null) == v1 ]] || { echo "sync: nginx.conf must be installed"; fail=1; }
[[ -f $t/q/sites.pod && -f $t/q/vitalsvg.container ]] || { echo "sync: quadlets must be installed"; fail=1; }
[[ $(cat "$t/v/vector.yaml" 2>/dev/null) == vec1 ]] || { echo "sync: vector.yaml must be installed"; fail=1; }
[[ $(cat "$t/p/nginx.conf" 2>/dev/null) == pp1 ]] || { echo "sync: podproxy.conf must be installed as nginx.conf in the podproxy dir"; fail=1; }
[[ $(stat -c %a "$t/p/nginx.conf" 2>/dev/null) == 444 ]] || { echo "sync: podproxy nginx.conf must be 0444"; fail=1; }
[[ $(stat -c %a "$t/v/vector.yaml") == 444 ]] || { echo "sync: vector.yaml must be 0444"; fail=1; }
[[ $(stat -c %a "$t/n/nginx.conf") == 444 ]] || { echo "sync: nginx.conf must be 0444"; fail=1; }

: >"$t/log"
ok "unchanged head is a no-op" run
[[ $(log_count restart) -eq 0 ]] || { echo "sync: no-op must not restart anything"; fail=1; }

echo v2 >"$d/nginx.conf"; commit two; c2=$(head)
: >"$t/log"
ok "config change must apply" run
[[ $(applied) == "$c2" ]] || { echo "sync: second commit must be recorded"; fail=1; }
grep -q 'restart nginx.service' "$t/log" || { echo "sync: changed nginx.conf must restart nginx"; fail=1; }
grep -q 'restart vitalsvg.service' "$t/log" && { echo "sync: unchanged units must not restart"; fail=1; }

echo vec2 >"$d/vector.yaml"; commit vectorchange; c2v=$(head)
: >"$t/log"
ok "vector.yaml change must apply" run
[[ $(cat "$t/v/vector.yaml") == vec2 ]] || { echo "sync: changed vector.yaml must be installed"; fail=1; }
grep -q 'restart vector.service' "$t/log" || { echo "sync: changed vector.yaml must restart vector"; fail=1; }
grep -q 'restart nginx.service' "$t/log" && { echo "sync: vector.yaml change must not restart nginx"; fail=1; }
c2=$c2v

echo pp2 >"$d/podproxy.conf"; commit podproxychange; c2p=$(head)
: >"$t/log"
ok "podproxy.conf change must apply" run
[[ $(cat "$t/p/nginx.conf") == pp2 ]] || { echo "sync: changed podproxy.conf must be installed"; fail=1; }
grep -q 'restart podproxy.service' "$t/log" || { echo "sync: changed podproxy.conf must restart podproxy"; fail=1; }
grep -q 'restart nginx.service' "$t/log" && { echo "sync: podproxy.conf change must not restart nginx"; fail=1; }
c2=$c2p

echo v3 >"$d/nginx.conf"; git -C "$origin" add -A; git -C "$origin" commit -q --no-gpg-sign -m unsigned
no "unsigned commit must be refused" run
[[ $(applied) == "$c2" && $(cat "$t/n/nginx.conf") == v2 ]] || { echo "sync: unsigned commit must not change anything"; fail=1; }

git -C "$origin" reset -q --hard "$c2"
echo v3 >"$d/nginx.conf"; KEY=$t/evil commit forged
no "commit signed by an unknown key must be refused" run
[[ $(applied) == "$c2" && $(cat "$t/n/nginx.conf") == v2 ]] || { echo "sync: forged commit must not change anything"; fail=1; }

git -C "$origin" reset -q --hard "$c1"
no "rewinding to an older signed commit must be refused" run
[[ $(applied) == "$c2" && $(cat "$t/n/nginx.conf") == v2 ]] || { echo "sync: rollback replay must not change anything"; fail=1; }

git -C "$origin" reset -q --hard "$c2"
echo invalid >"$d/nginx.conf"; commit badnginx; bad=$(head)
no "nginx config failing nginx -t must be refused" run
[[ $(applied) == "$c2" && $(cat "$t/n/nginx.conf") == v2 ]] || { echo "sync: invalid nginx.conf must not be installed"; fail=1; }

git -C "$origin" reset -q --hard "$c2"
echo MALFORMED >"$d/quadlets/extra.container"; commit badquadlet
no "quadlet failing dry-run must be refused" run
[[ ! -e $t/q/extra.container && $(applied) == "$c2" ]] || { echo "sync: invalid quadlet must not be installed"; fail=1; }
rm "$d/quadlets/extra.container"

git -C "$origin" reset -q --hard "$c2"
ln -s /etc/hostname "$d/quadlets/link.container"; commit symlink
no "symlinked files must be refused" run
rm "$d/quadlets/link.container"

git -C "$origin" reset -q --hard "$c2"
printf 'Image=x@sha256:bb\nBROKEN\n' >"$d/quadlets/nginx.container"; commit unhealthy
no "unhealthy rollout must report failure" run
grep -q BROKEN "$t/q/nginx.container" && { echo "sync: unhealthy rollout must roll back the quadlet"; fail=1; }
[[ $(applied) == "$c2" ]] || { echo "sync: rollback must keep the last good commit"; fail=1; }
: >"$t/log"
no "rejected commit must keep failing" run
[[ $(log_count restart) -eq 0 ]] || { echo "sync: rejected commit must not be retried"; fail=1; }

git -C "$origin" reset -q --hard "$c2"
git -C "$origin" rm -q "$d/quadlets/vitalsvg.container"; commit remove
: >"$t/log"
ok "removal must apply" run
[[ -e $t/q/vitalsvg.container ]] && { echo "sync: removed quadlet must be deleted"; fail=1; }
grep -q 'stop vitalsvg.service' "$t/log" || { echo "sync: removed quadlet must be stopped"; fail=1; }

exit $fail

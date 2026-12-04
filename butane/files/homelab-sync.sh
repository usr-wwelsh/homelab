#!/usr/bin/env bash
set -euo pipefail
export GIT_ALLOW_PROTOCOL=${GIT_ALLOW_PROTOCOL:-https}
url=${SYNC_URL:-https://github.com/usr-wwelsh/homelab.git}
state=${SYNC_STATE:-/var/lib/homelab-sync}
signers=${SYNC_SIGNERS:-/etc/homelab-sync/allowed_signers}
qdir=${SYNC_QUADLET_DIR:-/etc/containers/systemd/users/1001}
ndir=${SYNC_NGINX_DIR:-/var/home/web/nginx}
vdir=${SYNC_VECTOR_DIR:-/var/home/web/vector}
pdir=${SYNC_PODPROXY_DIR:-/var/home/web/podproxy}
quadlet=${SYNC_QUADLET_BIN:-/usr/libexec/podman/quadlet}
owner=${SYNC_NGINX_OWNER:-web:web}
user=${SYNC_USER:-web}
uid=${SYNC_UID:-1001}
timeout=${SYNC_HEALTH_TIMEOUT:-60}
src=butane/files/sites
repo=$state/repo

die() { echo "homelab-sync: $*" >&2; exit 1; }
as_user() { runuser -u "$user" -- env "XDG_RUNTIME_DIR=/run/user/$uid" "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" "$@"; }
unit_of() {
  case $1 in
    *.container) basename "$1" .container ;;
    *.pod) echo "$(basename "$1" .pod)-pod" ;;
  esac
}

extract() {
  local sha=$1 dir=$2
  git -C "$repo" archive "$sha" "$src" | tar -x -C "$dir" --strip-components=3
  [[ -z $(find "$dir" ! -type f ! -type d -print -quit) ]] || die "tree contains non-regular files"
  chmod -R a+rX "$dir"
}

validate() {
  local dir=$1 image
  as_user env "QUADLET_UNIT_DIRS=$dir/quadlets" "$quadlet" -dryrun -user >/dev/null || { echo "homelab-sync: quadlet dry-run failed" >&2; return 1; }
  image=$(sed -n 's/^Image=//p' "$dir/quadlets/nginx.container")
  as_user podman run --rm --network none --security-opt label=disable -v "$dir/nginx.conf:/etc/nginx/nginx.conf:ro" "$image" nginx -t >/dev/null 2>&1 \
    || { echo "homelab-sync: nginx -t failed" >&2; return 1; }
}

rollout() {
  local dir=$1 f name u
  local -a restart=() gone=()
  for f in "$qdir"/*; do
    [[ -e $f && ! -e $dir/quadlets/$(basename "$f") ]] && gone+=("$(basename "$f")")
  done
  for name in "${gone[@]}"; do
    u=$(unit_of "$name")
    as_user systemctl --user stop "$u.service" || true
    rm -f "$qdir/$name"
  done
  install -d -m 755 "$qdir"
  for f in "$dir"/quadlets/*; do
    name=$(basename "$f")
    cmp -s "$f" "$qdir/$name" && continue
    install -m 644 "$f" "$qdir/$name"
    restart+=("$(unit_of "$name").service")
  done
  if [[ ! -f $ndir/nginx.conf ]] || ! cmp -s "$dir/nginx.conf" "$ndir/nginx.conf"; then
    install -m 444 "$dir/nginx.conf" "$ndir/nginx.conf.new"
    chown "$owner" "$ndir/nginx.conf.new"
    mv -f "$ndir/nginx.conf.new" "$ndir/nginx.conf"
    restart+=(nginx.service)
  fi
  if [[ ! -f $vdir/vector.yaml ]] || ! cmp -s "$dir/vector.yaml" "$vdir/vector.yaml"; then
    install -m 444 "$dir/vector.yaml" "$vdir/vector.yaml.new"
    chown "$owner" "$vdir/vector.yaml.new"
    mv -f "$vdir/vector.yaml.new" "$vdir/vector.yaml"
    restart+=(vector.service)
  fi
  if [[ ! -d $pdir ]]; then
    install -d -m 755 "$pdir"
    chown "$owner" "$pdir"
  fi
  if [[ ! -f $pdir/nginx.conf ]] || ! cmp -s "$dir/podproxy.conf" "$pdir/nginx.conf"; then
    install -m 444 "$dir/podproxy.conf" "$pdir/nginx.conf.new"
    chown "$owner" "$pdir/nginx.conf.new"
    mv -f "$pdir/nginx.conf.new" "$pdir/nginx.conf"
    restart+=(podproxy.service)
  fi
  as_user systemctl --user daemon-reload
  if printf '%s\n' "${restart[@]}" | grep -qx 'sites-pod.service'; then
    restart=(sites-pod.service)
    for f in "$qdir"/*.container; do restart+=("$(unit_of "$f").service"); done
  fi
  for u in "${restart[@]}"; do as_user systemctl --user restart "$u"; done
  local waited=0
  for u in "${restart[@]}"; do
    until as_user systemctl --user is-active --quiet "$u"; do
      ((waited++ < timeout)) || return 1
      sleep 1
    done
  done
}

install -d -m 755 "$state"
[[ -d $repo/objects ]] || git init -q --bare "$repo"
git -C "$repo" -c transfer.fsckObjects=true fetch -q --no-tags "$url" '+refs/heads/main:refs/heads/main'
new=$(git -C "$repo" rev-parse refs/heads/main)
applied=$(cat "$state/applied" 2>/dev/null || true)
rejected=$(cat "$state/rejected" 2>/dev/null || true)

[[ $new == "$applied" ]] && exit 0
[[ $new == "$rejected" ]] && die "$new was rejected earlier; waiting for a new commit"
if [[ -n $applied ]]; then
  git -C "$repo" merge-base --is-ancestor "$applied" "$new" || die "$new does not descend from the applied commit"
fi
git -C "$repo" -c gpg.format=ssh -c "gpg.ssh.allowedSignersFile=$signers" verify-commit "$new" >/dev/null 2>&1 \
  || die "$new has no valid signature from an allowed signer"

stage=$(mktemp -d -p "$state")
trap 'rm -rf "$stage"' EXIT
chmod 755 "$stage"
mkdir "$stage/new" "$stage/old"
extract "$new" "$stage/new"

reject() {
  echo "$new" >"$state/rejected"
  die "$1"
}

validate "$stage/new" || reject "validation failed"
if ! rollout "$stage/new"; then
  if [[ -n $applied ]]; then
    extract "$applied" "$stage/old"
    rollout "$stage/old" || true
  fi
  reject "units unhealthy after rollout, rolled back"
fi
echo "$new" >"$state/applied"
rm -f "$state/rejected"

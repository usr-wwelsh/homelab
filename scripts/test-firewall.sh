#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
export STUB_LOG=$t/log

cat >"$t/vars" <<'VARS'
adguard_ip     = "198.51.100.10"
pve_host_ip    = "198.51.100.2"
dev_machine_ip = "198.51.100.22"
cloudflared_ip = "198.51.100.201"
sites_ip       = "198.51.100.202"
firewall_enforced = ["sites"]
VARS
cat >"$t/vars-empty" <<'VARS'
sites_ip = "198.51.100.202"
VARS
cat >"$t/bin/ssh" <<'STUB'
#!/usr/bin/env bash
echo "ssh $*" >>"$STUB_LOG"
[[ "$*" == *"cat >"* ]] && cat >>"$STUB_LOG"
exit 0
STUB
cat >"$t/bin/tofu" <<'STUB'
#!/usr/bin/env bash
echo "tofu $*" >>"$STUB_LOG"
STUB
cat >"$t/bin/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >>"$STUB_LOG"
if [[ "$*" == *wwel.sh* && -n ${SSL_CERT_FILE:-} ]]; then printf '000'; exit 0; fi
printf '%s' "${STUB_CURL_CODE:-200}"
STUB
cat >"$t/bin/timeout" <<'STUB'
#!/usr/bin/env bash
echo "tcp $*" >>"$STUB_LOG"
[[ $* =~ /dev/tcp/[^/]+/([0-9]+) ]] || exit 0
[[ " ${STUB_NC_OPEN:-} " == *" ${BASH_REMATCH[1]} "* ]]
STUB
chmod +x "$t/bin/"*

run() { : >"$STUB_LOG"; env PATH=$t/bin:$PATH SSL_CERT_FILE=/stub/pinned-proxmox-ca.pem FIREWALL_SETTLE=0 PVE_HOST=pve.example:8006 FIREWALL_TFVARS=${VARS:-$t/vars} "$@" >/dev/null 2>&1; }
saw() { grep -qE -- "$1" "$STUB_LOG"; }
line() { grep -nE -- "$1" "$STUB_LOG" | head -1 | cut -d: -f1; }
expect() { local d=$1; shift; "$@" || { echo "firewall: $d"; fail=1; }; }
refute() { local d=$1; shift; "$@" && { echo "firewall: $d"; fail=1; }; return 0; }
rolled_back() { [[ $(grep -c "sed -i .*enable: 0" "$STUB_LOG") -ge 2 ]]; }
before() { local a b; a=$(line "$1"); b=$(line "$2"); [[ -n $a && -n $b && $a -lt $b ]]; }

cf=proxmox/firewall/cluster.fw
[ -f "$cf" ] || { echo "firewall: $cf is missing"; exit 1; }
expect "cluster.fw must switch the datacenter firewall on" grep -qx 'enable: 1' "$cf"
refute "cluster.fw must carry no addresses, they live in gitignored tfvars" grep -qE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$cf"
refute "cluster.fw keeps Proxmox's default-drop host input, no policy override" grep -qiE 'policy_in: *ACCEPT' "$cf"

run scripts/firewall.sh enable-host
expect "enable-host arms the dead-man switch" saw 'systemd-run --unit=fw-deadman --on-active=300'
expect "dead-man rolls the datacenter firewall back to off" saw "enable: 0"
expect "enable-host installs cluster.fw" saw '^enable: 1$'
expect "dead-man is armed before the rules are written" before 'systemd-run --unit=fw-deadman' '^enable: 1$'
expect "enable-host verifies before it disarms" before 'curl .*pve.example:8006' 'systemctl stop fw-deadman.timer$'
expect "a verified enable disarms the dead-man switch" saw 'systemctl stop fw-deadman.timer$'

STUB_NC_OPEN="111" run scripts/firewall.sh enable-host && { echo "firewall: enable-host must fail when the host still answers on 111, the firewall is not enforcing"; fail=1; }
expect "a failed verification rolls back immediately, beyond the armed dead-man copy" rolled_back

STUB_CURL_CODE=502 run scripts/firewall.sh enable-host && { echo "firewall: enable-host must fail when the public sites are down"; fail=1; }
expect "a broken public site rolls back immediately, beyond the armed dead-man copy" rolled_back

STUB_NC_OPEN="22" run scripts/firewall.sh enable-vm sites
expect "enable-vm arms the dead-man switch" saw 'systemd-run --unit=fw-deadman'
expect "enable-vm applies tofu after arming" before 'systemd-run --unit=fw-deadman' 'tofu .*apply'
expect "enable-vm verifies the sites VM" saw 'tcp .*/dev/tcp/[^ ]*/22'
expect "enable-vm disarms after a good verification" before 'tofu .*apply' 'systemctl stop fw-deadman.timer$'
refute "enable-vm must not override firewall_enforced on the command line, tfvars is the record" saw 'tofu .*-var'

VARS=$t/vars-empty run scripts/firewall.sh enable-vm sites && { echo "firewall: enable-vm must refuse a VM not named in firewall_enforced"; fail=1; }
refute "enable-vm must not apply when the VM is not in firewall_enforced" saw 'tofu .*apply'

run scripts/firewall.sh enable-vm ../etc && { echo "firewall: enable-vm must reject names outside sites|cloudflared"; fail=1; }
run scripts/firewall.sh bogus && { echo "firewall: unknown subcommands must fail"; fail=1; }

run scripts/firewall.sh rollback
expect "rollback switches the datacenter firewall off" saw "sed -i .*enable: 0"

STUB_NC_OPEN="22 8080" run scripts/verify-firewall.sh sites && { echo "firewall: verify sites must fail when 8080 is open to the dev machine, only cloudflared may reach it"; fail=1; }
STUB_NC_OPEN="" run scripts/verify-firewall.sh sites && { echo "firewall: verify sites must fail when ssh from the dev machine is blocked"; fail=1; }
STUB_NC_OPEN="22" run scripts/verify-firewall.sh sites || { echo "firewall: verify sites must pass with 22 open, 8080 closed and the sites up"; fail=1; }

exit $fail

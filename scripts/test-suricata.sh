#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
script=$PWD/scripts/suricata.sh
fail=0
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat >"$t/bin/ssh" <<'STUB'
#!/usr/bin/env bash
cmd=${*: -1}
echo "$cmd" >>"$STUB_LOG"
if [[ $cmd == *tee* ]]; then cat >>"$STUB_LOG"; else cat >/dev/null; fi
STUB
chmod +x "$t/bin/ssh"
export STUB_LOG=$t/log PVE_HOST=pve.example:8006

run() { : >"$STUB_LOG"; PATH=$t/bin:$PATH bash "$script" "$@" >/dev/null 2>&1; }
saw() { grep -qE -- "$1" "$STUB_LOG" || { echo "suricata install: $2"; fail=1; }; }

SURICATA_HOME_NET='[10.0.0.0/24,!10.0.0.9]' run install || { echo "install must succeed with HOME_NET set"; fail=1; }
saw 'tee /etc/suricata/threshold.config' "must install threshold.config"
saw 'sig_id 2210045, type limit' "must rate-limit stream anomaly sigs"
saw 'tee /etc/logrotate.d/suricata' "must install logrotate"
saw 'maxsize 100M' "logrotate must cap a day's growth"
saw 'tee /etc/systemd/system/logrotate.timer.d/hourly.conf' "must install hourly timer drop-in"
saw 'HOME_NET: .*\[10\.0\.0\.0/24,!10\.0\.0\.9\]' "must set HOME_NET from env"
saw 'suricata -T -c /etc/suricata/suricata.yaml' "must validate before restart"
saw 'systemctl restart suricata' "must restart suricata"
[[ $(grep -n 'suricata -T' "$STUB_LOG" | head -1 | cut -d: -f1) -lt $(grep -n 'systemctl restart suricata' "$STUB_LOG" | head -1 | cut -d: -f1) ]] \
  || { echo "suricata install: validate must precede restart"; fail=1; }

SURICATA_HOME_NET= run install && { echo "install must refuse without HOME_NET"; fail=1; }
SURICATA_HOME_NET='$(rm -rf /)' run install && { echo "install must reject HOME_NET outside the allowlist"; fail=1; }
[[ ! -s $STUB_LOG ]] || { echo "rejected HOME_NET must not reach ssh"; fail=1; }

exit $fail

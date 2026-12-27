#!/bin/bash
# 各 VM の root で実行する。更新の件数と再起動待ちを 1 時間ごとに記録し、Zabbix Agent 2 の UserParameter で読めるようにする。
# 実行例: ssh pve "qm guest exec <vmid> --pass-stdin 1 --timeout 120 -- /bin/bash" < ops/guest/install-updates-collector.sh
set -eu
install -d -m 0755 /var/lib/homelab
cat > /usr/local/sbin/homelab-apt-status <<'SH'
#!/bin/bash
out=/var/lib/homelab/apt-status
tmp=$(mktemp)
up=$(LC_ALL=C apt list --upgradable 2>/dev/null | grep -c upgradable || true)
sec=$(LC_ALL=C apt list --upgradable 2>/dev/null | grep -ci security || true)
rb=0; [ -f /var/run/reboot-required ] && rb=1
running=$(uname -r)
newest=$(dpkg -l 'linux-image-[0-9]*' 2>/dev/null | awk '/^ii/{print $2}' | sed 's/linux-image-//' | sort -V | tail -1)
behind=0; [ -n "$newest" ] && [ "$newest" != "$running" ] && [ "$(printf '%s\n%s\n' "$running" "$newest" | sort -V | tail -1)" = "$newest" ] && behind=1
printf 'upgradable=%s\nsecurity=%s\nreboot=%s\nkernel_behind=%s\nupdated=%s\n' "$up" "$sec" "$rb" "$behind" "$(date +%s)" > "$tmp"
chmod 0644 "$tmp"; mv "$tmp" "$out"
SH
chmod 0755 /usr/local/sbin/homelab-apt-status
cat > /etc/systemd/system/homelab-apt-status.service <<'U'
[Unit]
Description=Write apt update status for Zabbix
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/homelab-apt-status
U
cat > /etc/systemd/system/homelab-apt-status.timer <<'U'
[Unit]
Description=Hourly apt update status
[Timer]
OnBootSec=2min
OnUnitActiveSec=1h
[Install]
WantedBy=timers.target
U
cat > /etc/zabbix/zabbix_agent2.d/homelab-updates.conf <<'C'
UserParameter=homelab.updates[*],grep "^$1=" /var/lib/homelab/apt-status | cut -d= -f2
C
systemctl daemon-reload
systemctl enable --now homelab-apt-status.timer >/dev/null 2>&1
systemctl start homelab-apt-status.service
systemctl restart zabbix-agent2
sleep 2
tr '\n' ' ' < /var/lib/homelab/apt-status; echo
# end

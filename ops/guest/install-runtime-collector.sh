#!/bin/bash
# 各 VM の root で実行する。apt の外で入れた Node.js のバージョンを、公式の一覧と 6 時間ごとに照合し、Zabbix で読めるようにする。
# 実行例: ssh pve "qm guest exec <vmid> --pass-stdin 1 --timeout 120 -- /bin/bash" < ops/guest/install-runtime-collector.sh
set -eu
install -d -m 0755 /var/lib/homelab
cat > /usr/local/sbin/homelab-runtime-status <<'PY'
#!/usr/bin/python3
"""Node.js のバージョンを https://nodejs.org/dist/index.json と照合して /var/lib/homelab/runtime-status に書く。
- running_*: 動いているプロセスの実行ファイル（実害に直結）
- installed_*: ディスク上にあるが動いていないもの（参考）
- outdated: 同じ系列に、より新しいセキュリティ修正版がある
- eol: 系列がもう更新されていない（他の系列だけに新しい版が出ている）
"""
import glob, json, os, re, subprocess, time, urllib.request

OUT = "/var/lib/homelab/runtime-status"
CACHE = "/var/lib/homelab/node-index.json"
GLOBS = ["/usr/bin/node", "/usr/local/bin/node", "/opt/*/bin/node", "/opt/*/*/bin/node",
         "/home/*/.local/*/bin/node", "/home/*/.nvm/versions/node/*/bin/node", "/root/.nvm/versions/node/*/bin/node"]

def vt(v):  # "v22.23.5" -> (22, 23, 5)
    return tuple(int(x) for x in v.lstrip("v").split(".")[:3])

def load_index():
    try:
        with urllib.request.urlopen("https://nodejs.org/dist/index.json", timeout=30) as r:
            data = r.read()
        json.loads(data)
        with open(CACHE + ".tmp", "wb") as f:
            f.write(data)
        os.replace(CACHE + ".tmp", CACHE)
    except Exception:
        pass  # 取れなければ前回の一覧を使う（index_age で古さが分かる）
    with open(CACHE) as f:
        return json.load(f), int(time.time() - os.path.getmtime(CACHE))

def version_of(path):
    try:
        return subprocess.run([path, "--version"], capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        return None

def main():
    index, index_age = load_index()
    newest_sec = {}   # 系列ごとの最新のセキュリティ修正版
    newest_any = {}   # 系列ごとの最新版の日付
    for r in index:
        if not re.fullmatch(r"v\d+\.\d+\.\d+", r["version"]):
            continue  # 試験版（-alpha など）は対象外
        t = vt(r["version"]); m = t[0]
        if r.get("security") and t > newest_sec.get(m, (0, 0, 0)):
            newest_sec[m] = t
        if r["date"] > newest_any.get(m, ""):
            newest_any[m] = r["date"]
    latest_date = max(newest_any.values())

    running = set()
    for exe in glob.glob("/proc/[0-9]*/exe"):
        try:
            p = os.path.realpath(exe)
        except OSError:
            continue
        if os.path.basename(p) == "node":
            running.add(p)
    installed = {os.path.realpath(p) for g in GLOBS for p in glob.glob(g)} | running

    stats = {"running": 0, "running_outdated": 0, "running_eol": 0, "installed_outdated": 0}
    detail = []
    for p in sorted(installed):
        v = version_of(p)
        if not v or not re.fullmatch(r"v\d+\.\d+\.\d+", v):
            continue
        t = vt(v); m = t[0]
        # 系列の最新版が、全体の最新版より 90 日以上古ければ、系列はもう更新されていない
        eol = m not in newest_any or (time.mktime(time.strptime(latest_date, "%Y-%m-%d")) -
                                      time.mktime(time.strptime(newest_any[m], "%Y-%m-%d"))) > 90 * 86400
        outdated = m in newest_sec and t < newest_sec[m]
        is_run = p in running
        if is_run:
            stats["running"] += 1
            stats["running_outdated"] += int(outdated)
            stats["running_eol"] += int(eol)
        else:
            stats["installed_outdated"] += int(outdated or eol)
        if outdated or eol or is_run:
            want = "v%d.%d.%d" % newest_sec[m] if m in newest_sec else "-"
            state = "EOL" if eol else ("OUTDATED" if outdated else "OK")
            detail.append("%s %s %s (fix %s)%s" % (p, v, state, want, " RUNNING" if is_run else ""))

    lines = ["node_%s=%d" % kv for kv in stats.items()]
    lines += ["node_detail=%s" % (" | ".join(detail) or "-"), "index_age=%d" % index_age, "updated=%d" % time.time()]
    with open(OUT + ".tmp", "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(OUT + ".tmp", 0o644)
    os.replace(OUT + ".tmp", OUT)

main()
PY
chmod 0755 /usr/local/sbin/homelab-runtime-status
cat > /etc/systemd/system/homelab-runtime-status.service <<'U'
[Unit]
Description=Compare Node.js runtimes with nodejs.org security releases
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/homelab-runtime-status
U
cat > /etc/systemd/system/homelab-runtime-status.timer <<'U'
[Unit]
Description=Node.js runtime check every 6 hours
[Timer]
OnBootSec=5min
OnUnitActiveSec=6h
RandomizedDelaySec=10min
[Install]
WantedBy=timers.target
U
if [ -d /etc/zabbix/zabbix_agent2.d ]; then
cat > /etc/zabbix/zabbix_agent2.d/homelab-runtime.conf <<'C'
UserParameter=homelab.runtime[*],grep "^$1=" /var/lib/homelab/runtime-status | cut -d= -f2-
C
fi
systemctl daemon-reload
systemctl enable --now homelab-runtime-status.timer >/dev/null 2>&1
systemctl start homelab-runtime-status.service
systemctl is-active --quiet zabbix-agent2 2>/dev/null && systemctl restart zabbix-agent2
cat /var/lib/homelab/runtime-status
# end

#!/bin/bash
# 各 VM の root で実行する。週 1 回、OS・アプリ・コンテナの部品を Trivy サーバーの脆弱性データベースと照合する。
# 結果の件数を /var/lib/homelab/trivy-status に書き、Zabbix Agent 2 の UserParameter で読めるようにする。
# 環境変数:
#   TRIVY_VERSION、TRIVY_SHA256、TRIVY_TOKEN  install-trivy-server.sh と同じ値
#   TRIVY_SERVER                              Trivy サーバーの URL（例: http://10.0.10.40:4954）
#   TARGETS                                   検査するアプリのフォルダー（空白区切り。なければ空）
set -euo pipefail
: "${TRIVY_VERSION:?}" "${TRIVY_SHA256:?}" "${TRIVY_TOKEN:?}" "${TRIVY_SERVER:?}"
TARGETS="${TARGETS:-}"

if [ "$(/usr/local/bin/trivy --version 2>/dev/null | awk '/^Version/{print $2}')" != "$TRIVY_VERSION" ]; then
  w="$(mktemp -d)"; tgz="trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz"
  curl -fsSL -o "$w/$tgz" "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/${tgz}"
  echo "${TRIVY_SHA256}  $w/$tgz" | sha256sum -c - >/dev/null
  tar -xzf "$w/$tgz" -C "$w" trivy
  install -m 0755 "$w/trivy" /usr/local/bin/trivy
  rm -rf "$w"
fi

install -d -m 0755 /etc/homelab /var/lib/homelab
install -d -m 0700 /var/lib/homelab/trivy /var/cache/trivy-client
umask 077
printf 'TRIVY_TOKEN=%s\nTRIVY_SERVER=%s\n' "$TRIVY_TOKEN" "$TRIVY_SERVER" > /etc/homelab/trivy.env
umask 022
tr -s ' ' '\n' <<<"$TARGETS" > /etc/homelab/trivy-targets

cat > /usr/local/sbin/homelab-trivy-scan <<'SH'
#!/bin/bash
# OS（dpkg の一覧だけを写した最小のフォルダー）、アプリのフォルダー、動いているコンテナのファイルを照合する。
# 結果の JSON は /var/lib/homelab/trivy/ に置き、件数だけを /var/lib/homelab/trivy-status に書く。
set -uo pipefail
. /etc/homelab/trivy.env; export TRIVY_TOKEN
R=/var/lib/homelab/trivy; rm -f "$R"/*.json
export GOMEMLIMIT=400MiB  # メモリ 1GB の VM でも止まらないように、Go のメモリ回収を早める
export TRIVY_SKIP_VERSION_CHECK=true
T=(/usr/local/bin/trivy --quiet --cache-dir /var/cache/trivy-client --server "$TRIVY_SERVER" --scanners vuln --format json --timeout 30m)
# **/pip/_vendor: pip が同梱する部品。setuptools の一部（pkg_resources）だけを持つのに setuptools 70.3.0
# 全体として誤検知される（最新の pip でも出る。2026-11-26 に確認）。pip 自体のバージョンは dist-info で検査される。
SKIP='**/.git,**/.cache,**/.tmp,**/tmp,**/uploads,**/media,**/.next/cache,**/logs,**/pip/_vendor'

w="$(mktemp -d)"; mkdir -p "$w/etc" "$w/var/lib/dpkg"
# Trivy は Ubuntu を lsb-release、Debian を debian_version で判定する（os-release だけでは OS 不明＝0 件になる）。
for f in os-release lsb-release debian_version; do [ -e "/etc/$f" ] && cp -L "/etc/$f" "$w/etc/"; done
# 動いていない古いカーネル（予備として残る分）は一覧から外す。カーネルは CVE が 1 万件規模で、
# 残すと結果が大きくなり、メモリの少ない VM や Trivy サーバーがメモリ不足で止まる。
/usr/bin/python3 - /var/lib/dpkg/status "$w/var/lib/dpkg/status" <<'PY'
import os, re, sys
m = re.match(r"\d+\.\d+\.\d+-\d+", os.uname().release); abi = m.group(0) if m else ""
pat = re.compile(r"^Package: linux-[a-z-]*?(\d+\.\d+\.\d+-\d+)", re.M)
keep = []
for para in open(sys.argv[1], encoding="utf-8", errors="replace").read().split("\n\n"):
    k = pat.search(para)
    if k and k.group(1) != abi:
        continue
    keep.append(para)
open(sys.argv[2], "w", encoding="utf-8").write("\n\n".join(keep))
PY
# 修正版の無いものも含めて全件を記録する（警告は修正版があるものだけで出す）。
"${T[@]}" rootfs --pkg-types os -o "$R/os.json" "$w"; echo "os=$?" > "$R/exit.txt"
rm -rf "$w"

n=0
while read -r d; do
  [ -n "$d" ] && [ -d "$d" ] || continue
  n=$((n+1))
  "${T[@]}" rootfs --pkg-types library --skip-dirs "$SKIP" -o "$R/app-$n.json" "$d"; echo "app-$n=$? $d" >> "$R/exit.txt"
done < /etc/homelab/trivy-targets

# コンテナ: Docker 29 のイメージ書き出しを Trivy が読めない（空レイヤーで unexpected EOF）ため、
# 動いているコンテナのファイル一式を docker export で取り出して検査する。ボリューム（メディアなど）は含まれない。
if command -v docker >/dev/null 2>&1; then
  i=0
  for ctr in $(docker ps --format '{{.Names}}'); do
    i=$((i+1)); x="$(mktemp -d -p /var/tmp trivy-ctr-XXXX)"
    docker export "$ctr" | tar -x -C "$x" --exclude='proc/*' --exclude='sys/*' --exclude='dev/*' 2>/dev/null
    "${T[@]}" rootfs --skip-dirs "$SKIP" -o "$R/image-$i.json" "$x"; echo "image-$i=$? $ctr" >> "$R/exit.txt"
    rm -rf "$x"
  done
fi

/usr/local/sbin/homelab-trivy-summarize
SH
chmod 0755 /usr/local/sbin/homelab-trivy-scan

# 集計は別スクリプトにし、検査をやり直さずに数え方だけ変えられるようにする。
cat > /usr/local/sbin/homelab-trivy-summarize <<'PY'
#!/usr/bin/python3
"""/var/lib/homelab/trivy/ の検査結果を集計し、Zabbix が読む件数と、全件の一覧を書く。

カーネルは別に数える。2024 年から修正ごとに CVE が付き、1 台で 5,000 件を超えるため、
ほかの部品と混ぜると、対応の要るものが埋もれる。
"""
import hashlib
import json
import os
import re
import time
from pathlib import Path

STATE = Path("/var/lib/homelab")
RESULTS = STATE / "trivy"
SEVERITIES = ("critical", "high", "medium", "low")
KINDS = ("os", "app", "image", "kernel")
KERNEL_PACKAGES = ("linux-image", "linux-modules", "linux-headers", "linux-tools", "linux-cloud-tools",
                   "linux-libc-dev", "linux-hwe", "linux-buildinfo")
KERNEL_VERSION = r"\d+\.\d+\.\d+-\d+"


def write(path, text):
    """途中の状態を Zabbix に読ませないように、書き終えてから置き換える。"""
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    tmp.chmod(0o644)
    tmp.replace(path)


def pick_cvss(vuln):
    """CVSS の基本値を 1 つ選ぶ。NVD、GHSA、Trivy が使った判定元の順。同じ判定元では v3、v4、v2 の順。"""
    sources = vuln.get("CVSS") or {}
    for name in ["nvd", "ghsa", vuln.get("SeveritySource") or "", *sorted(sources)]:
        for key in ("V3Score", "V40Score", "V2Score"):
            score = (sources.get(name) or {}).get(key)
            if score:
                return float(score), name
    return None, "-"


# exit.txt は「<結果の名前>=<終了コード> <アプリのフォルダーかコンテナの名前>」の行が並ぶ
exit_codes, places = {}, {}
for line in (RESULTS / "exit.txt").read_text().splitlines():
    name, _, rest = line.partition("=")
    exit_codes[name], _, places[name] = rest.partition(" ")
errors = sum(1 for code in exit_codes.values() if code != "0")

match = re.match(KERNEL_VERSION, os.uname().release)
running_kernel = match.group(0) if match else ""
old_kernel_packages, seen, rows = set(), set(), []

for path in sorted(RESULTS.glob("*.json")):
    kind = path.stem.split("-")[0]
    try:
        report = json.loads(path.read_text(encoding="utf-8"))
    except ValueError:
        errors += 1
        continue
    # OS を判定できないと、Trivy は 0 件と答える。安全なのではなく検査できていないので、失敗に数える。
    if kind == "os" and ((report.get("Metadata") or {}).get("OS") or {}).get("Family") in (None, "", "none"):
        errors += 1

    for result in report.get("Results") or []:
        for vuln in result.get("Vulnerabilities") or []:
            severity = vuln.get("Severity", "").lower()
            package = vuln.get("PkgName") or ""
            key = (vuln["VulnerabilityID"], package, vuln.get("InstalledVersion"), result.get("Target"))
            if severity not in SEVERITIES or key in seen:
                continue
            seen.add(key)
            is_kernel = kind == "os" and package.startswith(KERNEL_PACKAGES)
            if is_kernel:
                version = re.search(KERNEL_VERSION, package)
                if version and version.group(0) != running_kernel:
                    old_kernel_packages.add(package)   # 予備として残っている、動いていないカーネル
                    continue
            # 検査に使った一時フォルダーの名前は毎回変わるため、場所から外す
            where = re.sub(r"^/(var/)?tmp/(tmp\.|trivy-ctr-)\w+[/ ]?", "", vuln.get("PkgPath") or result.get("Target", ""))
            if places.get(path.stem):
                where = places[path.stem] + ":" + where
            score, source = pick_cvss(vuln)
            rows.append({
                "kind": "kernel" if is_kernel else kind, "severity": severity.upper(), "cvss": score, "cvss_source": source,
                "id": vuln["VulnerabilityID"], "pkg": package, "installed": vuln.get("InstalledVersion") or "",
                "fixed": vuln.get("FixedVersion") or "", "where": where,
                "title": re.sub(r"\s+", " ", vuln.get("Title") or "")[:120]})

# 修正版があるもの、CVSS が高いもの、重大度が高いものの順に並べる
rows.sort(key=lambda r: (not r["fixed"], -(r["cvss"] or 0), SEVERITIES.index(r["severity"].lower())))
kernel = [r for r in rows if r["kind"] == "kernel"]
main = [r for r in rows if r["kind"] != "kernel"]
fixable = [r for r in main if r["fixed"]]
scores = [r["cvss"] for r in main if r["cvss"] is not None]


def count(items, severity, kind=None):
    return sum(1 for r in items if r["severity"] == severity.upper() and kind in (None, r["kind"]))


def highest(items):
    return "%.1f" % max((r["cvss"] for r in items if r["cvss"] is not None), default=0)


def describe(r):
    score = "-" if r["cvss"] is None else "%.1f" % r["cvss"]
    return (f"{r['severity']} {r['id']} CVSS{score} {r['pkg']}@{r['installed']}->{r['fixed'] or 'none'} "
            f"[{r['kind']} {r['where'][-60:]}]")


status = {f"{kind}_{s}": count(rows, s, kind) for kind in KINDS for s in SEVERITIES}
status |= {s: count(main, s) for s in SEVERITIES}
status |= {f"fixable_{s}": count(fixable, s) for s in SEVERITIES}
status |= {
    "kernel_total": len(kernel), "kernel_fixable": sum(1 for r in kernel if r["fixed"]),
    "kernel_max_cvss": highest(kernel), "kernel_old_pkgs": len(old_kernel_packages),
    "total": len(main), "unfixed": len(main) - len(fixable),
    "max_cvss": highest(main), "max_cvss_fixable": highest(fixable),
    "cvss9": sum(1 for x in scores if x >= 9.0), "cvss7": sum(1 for x in scores if x >= 7.0),
    "scan_errors": errors,
    "detail": " | ".join([describe(r) for r in main
                          if r["severity"] in ("CRITICAL", "HIGH") or (r["cvss"] or 0) >= 7.0][:15]) or "-",
    "updated": int(time.time()),
}
write(STATE / "trivy-status", "".join(f"{k}={v}\n" for k, v in status.items()))

# 全件の一覧。部品名とバージョンだけで、アプリのデータは含まない
columns = ("kind", "severity", "cvss", "cvss_source", "id", "pkg", "installed", "fixed", "where", "title")
table = ["\t".join(columns)] + ["\t".join("" if r[c] is None else str(r[c]) for c in columns) for r in rows]
write(RESULTS / "report.tsv", "\n".join(table) + "\n")

# Zabbix のローレベルディスカバリ用。修正版があるか CVSS 7.0 以上のものを、40 件まで 1 件 1 項目で登録する
discovery, values = [], []
for r in [r for r in main if r["fixed"] or (r["cvss"] or 0) >= 7.0][:40]:
    key = hashlib.sha1("|".join((r["id"], r["pkg"], r["installed"], r["where"])).encode()).hexdigest()[:12]
    discovery.append({"{#VKEY}": key, "{#CVE}": r["id"], "{#PKG}": r["pkg"], "{#INSTALLED}": r["installed"],
                      "{#FIXED}": r["fixed"] or "なし", "{#SEV}": r["severity"], "{#KIND}": r["kind"],
                      "{#WHERE}": r["where"].replace("/node_modules/", "/nm/")[-50:]})
    values.append(key + "=" + ("-1" if r["cvss"] is None else "%.1f" % r["cvss"]))
write(STATE / "trivy-lld.json", json.dumps(discovery, ensure_ascii=False))
write(STATE / "trivy-cvss", "".join(v + "\n" for v in values))
PY
chmod 0755 /usr/local/sbin/homelab-trivy-summarize

cat > /etc/systemd/system/homelab-trivy-scan.service <<'U'
[Unit]
Description=Weekly Trivy scan against the homelab Trivy server
After=network-online.target
[Service]
Type=oneshot
Nice=15
IOSchedulingClass=idle
ExecStart=/usr/local/sbin/homelab-trivy-scan
U
cat > /etc/systemd/system/homelab-trivy-scan.timer <<'U'
[Unit]
Description=Weekly Trivy scan (Saturday night, before the Sunday patch run)
[Timer]
OnCalendar=Sat *-*-* 02:00
RandomizedDelaySec=90min
Persistent=true
[Install]
WantedBy=timers.target
U
if [ -d /etc/zabbix/zabbix_agent2.d ]; then
cat > /etc/zabbix/zabbix_agent2.d/homelab-trivy.conf <<'C'
UserParameter=homelab.trivy[*],grep "^$1=" /var/lib/homelab/trivy-status | cut -d= -f2-
UserParameter=homelab.trivy.lld,cat /var/lib/homelab/trivy-lld.json 2>/dev/null || echo '[]'
UserParameter=homelab.trivy.cvss[*],grep "^$1=" /var/lib/homelab/trivy-cvss | cut -d= -f2-
C
systemctl restart zabbix-agent2
fi
systemctl daemon-reload
systemctl enable --now homelab-trivy-scan.timer >/dev/null 2>&1
echo "installed: $(/usr/local/bin/trivy --version | head -1); targets: $(tr '\n' ' ' < /etc/homelab/trivy-targets)"
# end

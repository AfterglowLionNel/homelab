#!/bin/bash
# 監視用の VM の root で実行する。Trivy をサーバーとして動かし、脆弱性データベースを 1 か所に持つ。
# 各 VM のクライアント（install-trivy-client.sh）は、ここへトークン付きで問い合わせる。
# 環境変数:
#   TRIVY_VERSION、TRIVY_SHA256  配布物の sha256 と GitHub の attestation を、先に手元で確認した値
#   TRIVY_TOKEN                  クライアントと共有するトークン
#   CLIENT_CIDR                  接続を許可するアドレスの範囲（例: 10.0.10.0/24）
set -euo pipefail
: "${TRIVY_VERSION:?}" "${TRIVY_SHA256:?}" "${TRIVY_TOKEN:?}" "${CLIENT_CIDR:?}"

install_trivy(){
  local tgz="trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" w; w="$(mktemp -d)"
  if [ "$(/usr/local/bin/trivy --version 2>/dev/null | awk '/^Version/{print $2}')" != "$TRIVY_VERSION" ]; then
    curl -fsSL -o "$w/$tgz" "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/${tgz}"
    echo "${TRIVY_SHA256}  $w/$tgz" | sha256sum -c - >/dev/null
    tar -xzf "$w/$tgz" -C "$w" trivy
    install -m 0755 "$w/trivy" /usr/local/bin/trivy
  fi
  rm -rf "$w"
}
install_trivy

id trivy >/dev/null 2>&1 || useradd --system --home /var/cache/trivy --shell /usr/sbin/nologin trivy
install -d -o trivy -g trivy -m 0750 /var/cache/trivy
install -d -m 0755 /etc/homelab
umask 077
printf 'TRIVY_TOKEN=%s\n' "$TRIVY_TOKEN" > /etc/homelab/trivy-server.env
chmod 0600 /etc/homelab/trivy-server.env

cat > /etc/systemd/system/trivy-server.service <<'U'
[Unit]
Description=Trivy server (vulnerability DB for homelab scanners)
After=network-online.target
Wants=network-online.target
[Service]
User=trivy
EnvironmentFile=/etc/homelab/trivy-server.env
ExecStart=/usr/local/bin/trivy server --listen 0.0.0.0:4954 --cache-dir /var/cache/trivy
Restart=on-failure
RestartSec=30
# 複数の VM が同時に検査すると 1G を超えて止まった（2026-11-26）。上限を上げ、Go のメモリ回収を早める。
Environment=GOMEMLIMIT=1100MiB
MemoryMax=1536M
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/var/cache/trivy
PrivateTmp=yes
[Install]
WantedBy=multi-user.target
U
systemctl daemon-reload
systemctl enable --now trivy-server.service
ufw allow from "$CLIENT_CIDR" to any port 4954 proto tcp comment 'trivy server' >/dev/null
for _ in $(seq 60); do ss -tln | grep -q ':4954 ' && break; sleep 5; done
systemctl is-active trivy-server; ss -tln | grep ':4954 ' | head -1
/usr/local/bin/trivy --version | head -1
# end

# 環境に固有の値。config.psd1 という名前で複製して使う（config.psd1 は Git に入れない）。
@{
    # ~/.ssh/config に書いた、Proxmox VE のホストの別名
    PveHost          = 'pve'

    # 更新の記録を残すフォルダー
    WorkLogRoot      = 'C:\homelab\log'

    # バックアップを置く Proxmox VE の保存先の ID と、取った直後に検査するフック（ops/host/vzdump-verify.sh）
    BackupStorage    = 'hdd-backup'
    BackupHook       = '/usr/local/sbin/vzdump-verify'

    # 更新の後で応答を確かめる公開サイト
    PublicSite       = 'https://app.example.com/'

    # メンテナンス表示を切り替える Ansible の場所と実行ユーザー（Proxmox VE のホスト上）
    AnsibleDir       = '/home/ansible/homelab/ansible'
    AnsibleUser      = 'ansible'

    # 週次更新の対象。Maintenance が $true の VM は、作業の間メンテナンス表示にする
    PatchTargets     = @(
        @{ VmId = 201; SshTarget = 'web'; Maintenance = $true; Services = @('nginx', 'app', 'postgresql@16-main', 'cloudflared') }
        @{ VmId = 202; SshTarget = 'apps'; Maintenance = $false; Services = @('gateway', 'tailscaled') }
    )

    # apt の外で入れた Node.js
    NodeRuntimes     = @(
        @{ VmId = 201; Link = '/opt/node'; Dest = '/opt/node-runtimes'; Owner = 'root:root'; Services = @('app.service'); UserUnits = @(); Maintenance = $true }
        @{ VmId = 202; Link = '/home/app/.local/node'; Dest = ''; Owner = 'app:app'; Services = @('gateway.service'); UserUnits = @('app:notes'); Maintenance = $false }
    )
}

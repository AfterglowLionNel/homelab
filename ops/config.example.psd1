# 環境に固有の値。config.psd1 という名前で複製して使う（config.psd1 は Git に入れない）。
@{
    # ~/.ssh/config に書いた、Proxmox VE のホストの別名
    PveHost          = 'pve'

    # バックアップと作業の記録の保存先。Proxmox VE のホストとは別の機器に置く
    BackupRoot       = 'E:\backup\homelab'

    # この容量より空きが少ないときは、バックアップを始めない。
    # いちばん大きい VM の、圧縮した後のサイズに余裕を足した値にする
    BackupMinFreeGiB = 45

    # タスクスケジューラーに登録した、週次バックアップのタスクの名前
    BackupTask       = 'homelab-weekly-backup'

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

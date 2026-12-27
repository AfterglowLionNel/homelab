# 自宅サーバーの設計と運用の記録

物理サーバー1台に Proxmox VE を入れ、自分で使うアプリと公開サイトを動かしている。このリポジトリには、構成とその理由、運用の進め方、運用に使うスクリプトをまとめた。

IP アドレス、VM の番号、ホスト名、サービス名は見本の値に置き換えてある。日付と計測値は実際の記録による。構成と台数は 2026年12月28日時点のもの。

## 構成

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 200}}}%%
flowchart TB
  visitor([サイトの利用者]) --> cf[Cloudflare]

  subgraph home [自宅]
    wan1[主回線のルーター<br>10ギガ回線]
    wan2[予備回線のルーター<br>1ギガ回線]
    rtx[RTX1210<br>回線の切り替え<br>フィルター]
    sw[SWX2300-24G]
    pc[管理PC<br>週次の作業]

    subgraph pve [PowerEdge R740 / Proxmox VE]
      web[公開サイト<br>2台]
      apps[個人用アプリ<br>1台]
      labs[演習環境<br>5台]
      media[メディアサーバー<br>1台]
      dev[開発環境<br>1台]
      mon[監視<br>1台]

      %% 見えない線で2段に並べる
      apps ~~~ media
      web ~~~ dev
      labs ~~~ mon
    end

    wan1 --- rtx
    wan2 -.- rtx
    rtx --- sw --- pve
    rtx --- pc
  end

  cf ---|cloudflared が内側から接続| web
  admin([外出先の管理者]) -.->|Tailscale| pve

  classDef default fill:none,stroke:#888
  style home fill:none,stroke:#888
  style pve fill:none,stroke:#888
```

- 公開サイトへの通信は Cloudflare Tunnel で受ける。ルーターでポートは開けていない。
- 公開サイトの VM から自宅のほかの機器への通信は、名前解決など必要なものを除き、VM の外側にある Proxmox VE のファイアウォールで止めている。
- 主回線が止まると、RTX1210 が予備回線へ自動で切り替える。
- 毎週日曜の朝に VM のバックアップを取り、それを確認できたときだけ更新と再起動を行う。

## 文書

| 文書 | 内容 |
| --- | --- |
| [構成](docs/architecture.md) | 機器、VM の分け方、起動の順番 |
| [ネットワーク](docs/network.md) | 回線の自動切り替え、LAN の間の遮断、外からの接続 |
| [公開サーバーの隔離と脆弱性への対応](docs/isolation-and-patching.md) | VM から出ていく通信の制限、ソフトウェアの種類ごとの検査と更新 |
| [バックアップと復元](docs/backup-and-restore.md) | 取得、照合、隔離した環境での復元試験 |
| [変更の進め方](docs/operations.md) | 変更の記録、承認の要る作業、週の予定、監視 |

## スクリプト

| 場所 | 内容 |
| --- | --- |
| [ops/Backup-HomelabVm.ps1](ops/Backup-HomelabVm.ps1) | VM のバックアップを1台ずつ取り、sha256 を照合して保存先へ移す |
| [ops/Invoke-WeeklyPatch.ps1](ops/Invoke-WeeklyPatch.ps1) | バックアップを確かめ、公開サイトと個人用アプリの VM を更新する |
| [ops/Update-Vm.ps1](ops/Update-Vm.ps1) | 1台を更新して再起動し、サービスが起動したことを確かめる |
| [ops/guest/](ops/guest/) | VM の中で動かすもの。更新の状態の記録、Node.js の入れ替え、Trivy による検査 |
| [ansible/](ansible/README.md) | メンテナンス表示の切り替えと、共通設定のロール |
| [tests/](tests/README.md) | 上のスクリプトの試験 |

環境に固有の値は `ops/config.psd1` に書く。[見本](ops/config.example.psd1)を複製して作る。

```powershell
Copy-Item ops/config.example.psd1 ops/config.psd1
./ops/Backup-HomelabVm.ps1 -VmId 201 -DryRun
```

自宅の定期実行では、公開用に整理する前の版を使っている。このリポジトリの版は、環境に固有の値を設定ファイルに分け、判定の部分をサーバーとの通信から切り離したもので、[試験](tests/README.md)と、実際の環境での `-DryRun` で動作を確かめた。動作の違いは2つある。取得できない配布元があれば更新を始めないことと、バックアップを始める前に求める空き容量を20GiB から45GiB に増やしたことである。

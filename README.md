# 自宅サーバーの設計と運用の記録

物理サーバー1台に Proxmox VE を入れ、自分で使うアプリと公開サイトを動かしている。このリポジトリには、構成とその理由、運用に使うスクリプト、起きた障害の原因と対処をまとめた。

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
    pc[管理PC<br>バックアップの保存<br>週次の作業]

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
| [公開サーバーの隔離と脆弱性への対応](docs/isolation-and-patching.md) | 発信の制限とその検証、部品の種類ごとの検査と更新 |
| [バックアップと復元](docs/backup-and-restore.md) | 取得、照合、隔離した環境での復元試験 |
| [変更の進め方](docs/operations.md) | 変更の記録、実行レベル、週の予定、監視 |

## 起きた障害

| 日付 | 起きたこと | 原因 |
| --- | --- | --- |
| 2026-12-28 | [隔離したはずの VM から、IPv6 で管理画面につながった](docs/incidents/2026-12-28-ipv6-bypassed-isolation.md) | ファイアウォールの規則が、IPv4 の宛先だけを対象にしていた |
| 2026-12-27 | [パッケージの更新が途中で止まった](docs/incidents/2026-12-27-patch-killed-itself.md) | 更新を実行していたゲストエージェントが、その更新によって再起動した |
| 2026-12-27 | [週次バックアップが1か月動いていなかった](docs/incidents/2026-12-27-backup-never-ran.md) | タスクスケジューラーが PowerShell を見つけられなかった |
| 2026-12-24 | [サイトが開けたり開けなかったりした](docs/incidents/2026-12-24-ipv6-and-ds-lite.md) | 管理PCのファイアウォールの規則が消え、IPv6 の経路が2時間30分で切れていた。IPv4 では、事業者の装置で使えるポートを使い切ったと見ている |
| 2026-11-26 | [脆弱性検査の「0件」が誤りだった](docs/incidents/2026-11-26-scan-reported-zero.md) | 検査ツールが OS を判定できず、検査していなかった |
| 2026-07-12 | [IPv6 の通信がすべて失敗した](docs/incidents/2026-07-12-rogue-ra.md) | インターネットにつながっていないルーターが、自分をデフォルトゲートウェイとして通知し続けていた |

### 失敗が成功に見えていた例

障害を調べると、エラーが出ないまま失敗していたものが多かった。それぞれ、終了コードや件数だけでなく、結果そのものを確かめるように変えた。

| 成功に見えたもの | 実際に起きていたこと | 今の確かめ方 |
| --- | --- | --- |
| 登録を終えたバックアップのタスク | 5回とも、バックアップを作っていなかった | 本番のタスクを実際に動かし、すべての VM の複製ができて sha256 が一致することを確かめる |
| `conhost --headless` の終了コード 0 | 実行したコマンドが失敗しても 0 を返す | 終了コードをそのまま返す [run-hidden.js](ops/lib/run-hidden.js) から起動する |
| `apt list --upgradable` の残り0件 | 27個のパッケージが設定の途中で止まっていた | `dpkg --audit` と、新しいカーネルで起動できることを確かめてから再起動する |
| `apt-get update` の終了コード 0 | 配布元につながらず、2週間前の一覧を使っていた | `APT::Update::Error-Mode=any` を付け、取得できない配布元が1つでもあれば更新を始めない |
| 隔離の試験で、つながった相手が0件 | 試したのは IPv4 だけで、IPv6 では管理画面につながった | LAN にいる機器を先に調べ、IPv4 と IPv6 の両方で接続を試す |
| 脆弱性検査の0件 | OS を判定できず、検査していなかった | OS を判定できないときは、検査の失敗として数える |

## スクリプト

| 場所 | 内容 |
| --- | --- |
| [ops/Backup-HomelabVm.ps1](ops/Backup-HomelabVm.ps1) | VM を1台ずつ取得し、sha256 を照合して管理PCへ移す |
| [ops/Invoke-WeeklyPatch.ps1](ops/Invoke-WeeklyPatch.ps1) | バックアップを確かめ、公開サイトと個人用アプリの VM を更新する |
| [ops/Update-Vm.ps1](ops/Update-Vm.ps1) | 1台を更新して再起動し、サービスが戻ったことを確かめる |
| [ops/guest/](ops/guest/) | VM の中で動かすもの。更新の状態の記録、Node.js の入れ替え、Trivy による検査 |
| [ansible/](ansible/README.md) | メンテナンス表示の切り替えと、共通設定のロール |
| [tests/](tests/README.md) | 上のスクリプトの試験 |

環境に固有の値は `ops/config.psd1` に書く。[見本](ops/config.example.psd1)を複製して作る。

```powershell
Copy-Item ops/config.example.psd1 ops/config.psd1
./ops/Backup-HomelabVm.ps1 -VmId 201 -DryRun
```

自宅の定期実行では、公開用に整理する前の版を使っている。このリポジトリの版は、環境に固有の値を設定ファイルに分け、判定の部分をサーバーとの通信から切り離したもので、[試験](tests/README.md)と、実際の環境での `-DryRun` で動作を確かめた。動作の違いは2つある。取得できない配布元があれば更新を始めないことと、バックアップを始める前に求める空き容量を20GiB から45GiB に増やしたことである。

## 今の限界

- VM はすべて SSD 1本に置いている。壊れたときは、管理PCのバックアップから戻す。
- バックアップの保存先は自宅の管理PC だけで、離れた場所には置いていない。
- サーバー LAN は VLAN で分けていない。公開サイトの隔離は、VM ごとのファイアウォールの規則を正しく保つことに頼っている。
- バックアップや更新に失敗しても通知は届かない。タスクの結果コードと要約を見て確かめている。
- 回線の切り替えは ICMP で判定する。ping に応答したまま TCP の接続だけが失敗する障害では切り替わらず、2026年12月24日に実際に起きた。
- バックアップと更新のタスクは、12月27日に直した後、手動で開始して確かめた。予定した時刻での実行はまだ確かめていない。

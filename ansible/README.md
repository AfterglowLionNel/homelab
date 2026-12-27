# Ansible

## 公開サイトのメンテナンス表示

`roles/maintenance_page` は、Nginx の応答をアプリと案内ページの間で切り替える。`/etc/nginx/maintenance.flag` がある間は、アプリに転送せず、案内ページを HTTP 503 で返す。設定ファイルを書き換えないので、切り替えるときに Nginx の再読み込みは要らない。

```bash
cp inventory/example.yml inventory/production.yml     # アドレスを書き換える
ansible-playbook playbooks/maintenance_deploy.yml     # 設定を配置する
ansible-playbook playbooks/maintenance_on.yml         # メンテナンス表示にする
ansible-playbook playbooks/maintenance_off.yml        # 通常の表示に戻す
```

どの手順でも、最後に応答を確かめる。

- 配置に失敗したら、変更前の設定に戻す。`nginx -t` に通っても、アプリに接続できなければ失敗として扱う。
- メンテナンス表示にした後、ページと API の両方が 503 になったことを確かめる。
- 通常の表示に戻す前に、アプリと必要なサービスが動いていることを確かめる。動いていなければ、メンテナンス表示を続ける。

目印のファイルは VM を再起動しても残る。更新のための再起動をはさんでも、確認が済むまで案内ページを出し続けられる。VM が止まっている間は Nginx も止まるので、案内ページは出ない。

## 共通設定

| ロール | 内容 |
| --- | --- |
| `common` | 基本のパッケージ、時刻同期、タイムゾーン |
| `access` | sshd のパスワード認証と root のログインを止める |
| `service_unit` | 常駐するサービスの unit を作る |
| `zabbix_agent` | Zabbix Agent 2 を入れ、事前共有鍵を設定する |

`playbooks/site.yml` で適用する。`zabbix_agent` に渡す事前共有鍵は Git に入れず、`-e @<ファイル>` か ansible-vault で渡す。

## 確かめた範囲

- メンテナンス表示は本番で使っている手順を一般化したもので、この版は[コンテナでの試験](../tests/README.md)で確かめた。
- `access` と `service_unit` も、同じ試験の中で適用している。
- `common` と `zabbix_agent` は、文法の検査だけを行った。
- 共通設定の4つのロールは、自宅の VM にはまだ適用していない。今の VM は、個別のスクリプトで設定している。

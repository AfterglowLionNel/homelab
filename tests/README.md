# 試験の実行方法

試験は、実際のサーバーやインターネット上のサービスには接続しない。CI（`.github/workflows/ci.yml`）でも同じものを実行する。

| 対象 | 方法 | 場所 |
| --- | --- | --- |
| 運用スクリプト（`ops/*.ps1`） | `ssh` を同じ名前の関数に置き換え、スクリプト全体を動かす | `tests/powershell/` |
| バックアップの検査（vzdump のフック） | 正しいファイル、1ビットだけ違うファイル、途中で切れたファイルを作って読ませる | `tests/host/` |
| VM の中で動くスクリプト | `apt-get` や `systemctl` などを偽のコマンドに置き換え、一時フォルダーの中で動かす | `tests/guest/` |
| 埋め込んだ Python | シェルスクリプトから取り出し、作った検査結果を読ませる | `tests/python/` |
| Ansible のロール | systemd が動くコンテナに、実際に適用する | `tests/ansible/` |

## PowerShell

PowerShell 7.4 以降と Pester 6 を使う。

```powershell
Install-PSResource Pester -Version 6.3.0 -TrustRepository
Invoke-Pester tests/powershell -Output Detailed
```

`run-hidden.js` の試験は Windows でだけ動く。ほかの OS では省略される。

## シェルと Python

Linux で実行する。

```bash
tests/host/test-vzdump-verify.sh
tests/guest/test-apt-upgrade.sh
tests/guest/test-update-node-runtime.sh
python3 -m unittest discover -s tests/python
python3 tests/check_links.py
```

## Ansible

ロールは Nginx と sshd の設定を書き換えるため、使い捨てのコンテナで動かす。コンテナの中で systemd を動かすので `--privileged` を付ける。

```bash
docker build -t homelab-ansible-test tests/ansible
docker run -d --privileged --name homelab-test -v "$PWD:/repo:ro" homelab-ansible-test
docker exec homelab-test /repo/tests/ansible/run.sh deploy
docker rm -f homelab-test
```

`deploy` のほかに `rollback` と `toggle` がある。1つのコンテナで試すのは1つだけにする。前の試験で置いた設定が残っていると、結果が変わるため。

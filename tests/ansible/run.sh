#!/bin/bash
# メンテナンス表示のロールを実際に動かして確かめる。Nginx と sshd の設定を書き換えるので、使い捨てのコンテナで実行する。
#   run.sh deploy    設定の配置
#   run.sh rollback  誤った設定を配置したときの巻き戻し
#   run.sh toggle    メンテナンス表示の切り替え
# コンテナの作り方は tests/README.md にある。
set -uo pipefail
cd "$(dirname "$0")/../../ansible" || exit 1
export ANSIBLE_CONFIG=$PWD/ansible.cfg ANSIBLE_INVENTORY=../tests/ansible/inventory.yml
log=$(mktemp)
failures=0

check() {   # check <名前> <期待> <実際>
  if [ "$2" = "$3" ]; then echo "OK  $1"; else echo "NG  $1: 期待 $2、実際 $3"; failures=$((failures + 1)); fi
}
play() { ansible-playbook "$@" > "$log" 2>&1; echo $?; }
recap() { grep -oE "$1=[0-9]+" "$log" | tail -1 | cut -d= -f2; }
status() { curl -s -o /dev/null -w '%{http_code}' -H 'Host: app.example.com' -H 'X-Forwarded-Proto: https' "http://127.0.0.1:8080${1:-/}"; }
hashes() { cat /etc/nginx/sites-available/public-site /etc/nginx/snippets/maintenance-page.conf | sha256sum; }

prepare() {
  for _ in $(seq 30); do systemctl is-active --quiet nginx && break; sleep 1; done
  check "試験の準備" 0 "$(play ../tests/ansible/setup.yml)"
  [ "$failures" = 0 ] || { cat "$log"; exit 1; }
  check "sshd: cloud-init の設定よりも強化の設定が優先される" "passwordauthentication no" "$(sshd -T | grep '^passwordauthentication')"
}

test_deploy() {
  # はじめての配置に失敗したら、置いたファイルを残さない
  check "初回の配置に失敗すると止まる" 2 "$(play playbooks/maintenance_deploy.yml -e maintenance_page_app_url=http://127.0.0.1:9)"
  check "初回の配置に失敗したら、ファイルを残さない" "" "$(ls /etc/nginx/sites-enabled/public-site /etc/nginx/sites-available/public-site /etc/nginx/snippets/maintenance-page.conf 2>/dev/null)"

  check "配置" 0 "$(play playbooks/maintenance_deploy.yml)"
  check "配置の後は通常の表示" 200 "$(status)"
  check "配置の 2 回目は何も変えない" "0 0" "$(play playbooks/maintenance_deploy.yml) $(recap changed)"
}

test_rollback() {
  check "配置" 0 "$(play playbooks/maintenance_deploy.yml)"
  local before; before=$(hashes)
  check "構文の誤りで止まる" 2 "$(play playbooks/maintenance_deploy.yml -e maintenance_page_app_url=http://)"
  check "構文の誤りの後、設定が元に戻る" "$before" "$(hashes)"
  check "アプリにつながらない設定で止まる" 2 "$(play playbooks/maintenance_deploy.yml -e maintenance_page_app_url=http://127.0.0.1:9)"
  check "つながらない設定の後、設定が元に戻る" "$before" "$(hashes)"
  sleep 1
  check "失敗の後も通常の表示" 200 "$(status)"
}

test_toggle() {
  check "配置" 0 "$(play playbooks/maintenance_deploy.yml)"
  check "メンテナンス表示にする" 0 "$(play playbooks/maintenance_on.yml)"
  check "ページが 503" 503 "$(status)"
  check "API が 503" 503 "$(status /api/items)"
  check "2 回目は何も変えない" "0 0" "$(play playbooks/maintenance_on.yml) $(recap changed)"
  check "メンテナンス中の配置は断る" 2 "$(play playbooks/maintenance_deploy.yml)"

  # アプリが止まったままでは、通常の表示に戻さない
  systemctl stop dummy-app
  check "アプリの停止中は戻さない" 2 "$(play playbooks/maintenance_off.yml)"
  check "メンテナンス表示が続く" 503 "$(status)"
  systemctl start dummy-app
  check "通常の表示に戻す" 0 "$(play playbooks/maintenance_off.yml)"
  check "戻した後は通常の表示" 200 "$(status)"
  check "2 回目は何も変えない" "0 0" "$(play playbooks/maintenance_off.yml) $(recap changed)"
}

case "${1:-}" in
  deploy)   prepare; test_deploy ;;
  rollback) prepare; test_rollback ;;
  toggle)   prepare; test_toggle ;;
  *) echo "使い方: run.sh deploy|rollback|toggle" >&2; exit 2 ;;
esac

if [ "$failures" = 0 ]; then echo "すべて成功"; exit 0; fi
echo "失敗 $failures 件。最後に実行したプレイブックの記録:"; tail -40 "$log"; exit 1

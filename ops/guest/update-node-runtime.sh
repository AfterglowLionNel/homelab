#!/bin/bash
# apt の外で入れた Node.js（公式バイナリ）を、同じ系列の新しいバージョンへ入れ替える。
# VM の中の root で実行する（qm guest exec --pass-stdin）。環境変数で指定する。
#   VERSION=v22.23.5  LINK=/home/app/.local/node  OWNER=app:app  SERVICE=gateway.service  [DEST=/opt/node-runtimes]
#   SERVICE は空白区切りで複数指定できる（同じ Node.js を使うサービスをまとめて再起動する）
# 手順: 取得 -> SHASUMS256 で照合 -> LINK の隣へ展開 -> LINK を差し替え（実体のディレクトリなら .bak へ退避）
#       -> サービス再起動 -> 起動を確認。失敗したら LINK を元に戻して再起動する。
set -euo pipefail
: "${VERSION:?}" "${LINK:?}" "${OWNER:?}"
read -ra SERVICES <<<"${SERVICE:-}"        # 空なら再起動しない（ビルドだけで使う Node.js など）
read -ra UNITS <<<"${USER_UNITS:-}"        # 例: "app:notes app:notes-worker"（systemd --user のサービス）
NAME="node-${VERSION}-linux-x64"
DIR="${DEST:-$(dirname "$LINK")}"          # バージョンごとのフォルダーの置き場所（省略時は LINK と同じ場所）
NEW="${DIR}/${NAME}"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT

restart_user_units(){
  local entry user unit
  for entry in "${UNITS[@]}"; do
    user="${entry%%:*}"; unit="${entry#*:}"
    runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$(id -u "$user")" systemctl --user restart "$unit"
    sleep 3
    echo "$user の $unit: $(runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$(id -u "$user")" systemctl --user is-active "$unit")"
  done
}

# 1. 取得して照合し、展開する
cd "$WORK"
curl -fsSLO "https://nodejs.org/dist/${VERSION}/${NAME}.tar.xz"
curl -fsSLO "https://nodejs.org/dist/${VERSION}/SHASUMS256.txt"
grep " ${NAME}.tar.xz\$" SHASUMS256.txt | sha256sum -c - >/dev/null
echo "照合OK: ${NAME}.tar.xz"
[ -d "$NEW" ] || { tar -xJf "${NAME}.tar.xz" -C "$DIR"; chown -R "$OWNER" "$NEW"; }

# 2. 戻す先を決める。LINK が実体のフォルダーなら、名前を変えて残す
if [ -L "$LINK" ]; then
  OLD="$(readlink -f "$LINK")"
else
  OLD="${LINK}.bak-$("$LINK/bin/node" -v 2>/dev/null || echo unknown)"
  mv -T "$LINK" "$OLD"
fi
echo "旧: $OLD ($("$OLD/bin/node" -v))"

# 3. リンクを差し替え、新しい Node.js で起動することを確かめる。失敗したら元に戻す
swap(){ ln -sfn "$1" "${LINK}.tmp"; mv -Tf "${LINK}.tmp" "$LINK"; chown -h "$OWNER" "$LINK"; }
works(){
  "$LINK/bin/node" -v >/dev/null || return 1
  [ "${#SERVICES[@]}" = 0 ] && return 0
  systemctl restart "${SERVICES[@]}" || return 1
  sleep 5
  systemctl is-active --quiet "${SERVICES[@]}"
}
swap "$NEW"
if works; then
  echo "新: $("$LINK/bin/node" -v)（再起動: ${SERVICES[*]:-なし}）"
  restart_user_units
else
  echo "起動に失敗したため、元に戻します" >&2
  swap "$OLD"
  [ "${#SERVICES[@]}" = 0 ] || systemctl restart "${SERVICES[@]}"
  exit 1
fi
# end

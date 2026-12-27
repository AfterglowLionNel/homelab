#!/bin/bash
# update-node-runtime.sh を、偽の curl と systemctl で試す。ネットワークにも実際のサービスにも触れない。
set -euo pipefail
script="$(cd "$(dirname "$0")/../.." && pwd)/ops/guest/update-node-runtime.sh"
root=$(mktemp -d); trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin" "$root/www"
failures=0
check() {   # check <名前> <期待> <実際>
  if [ "$2" = "$3" ]; then echo "OK  $1"; else echo "NG  $1: 期待 $2、実際 $3"; failures=$((failures + 1)); fi
}

make_node() {   # make_node <フォルダー> <バージョン>
  mkdir -p "$1/bin"; printf '#!/bin/sh\necho %s\n' "$2" > "$1/bin/node"; chmod +x "$1/bin/node"
}
# 配布物の代わり。中の node は、バージョンを表示するだけ
make_node "$root/www/node-v24.10.1-linux-x64" v24.10.1
tar -C "$root/www" -cJf "$root/www/node-v24.10.1-linux-x64.tar.xz" node-v24.10.1-linux-x64
(cd "$root/www" && sha256sum node-v24.10.1-linux-x64.tar.xz > SHASUMS256.txt)

cat > "$root/bin/curl" <<SH
#!/bin/sh
cp "$root/www/\$(basename "\$2")" .
SH
cat > "$root/bin/systemctl" <<SH
#!/bin/sh
echo "\$*" >> "$root/systemctl.log"
[ "\$1" != is-active ] || [ ! -e "$root/service-broken" ] || [ "\$("$root/opt/node/bin/node")" != v24.10.1 ]
SH
printf '#!/bin/sh\n' > "$root/bin/sleep"
chmod +x "$root/bin/"*

reset() { rm -rf "$root/opt" "$root/systemctl.log" "$root/service-broken"; make_node "$root/opt/node-v24.9.0" v24.9.0; ln -s "$root/opt/node-v24.9.0" "$root/opt/node"; }
run() {
  local rc=0
  PATH="$root/bin:$PATH" VERSION=v24.10.1 LINK="$root/opt/node" OWNER="$(id -un):$(id -gn)" SERVICE="${1-app.service}" \
    bash "$script" > "$root/out.log" 2>&1 || rc=$?
  echo $rc
}
version() { "$root/opt/node/bin/node"; }

reset
check "入れ替えに成功する" 0 "$(run)"
check "新しいバージョンになる" v24.10.1 "$(version)"
check "サービスを再起動する" 1 "$(grep -c '^restart app.service$' "$root/systemctl.log")"

reset; touch "$root/service-broken"
check "サービスが起動しなければ失敗にする" 1 "$(run)"
check "サービスが起動しなければ元のバージョンに戻す" v24.9.0 "$(version)"
check "元のバージョンでサービスを再起動する" 2 "$(grep -c '^restart app.service$' "$root/systemctl.log")"

reset; mv "$root/www/SHASUMS256.txt" "$root/www/good"
printf '%064d  node-v24.10.1-linux-x64.tar.xz\n' 0 > "$root/www/SHASUMS256.txt"
check "sha256 が違えば失敗にする" 1 "$(run)"
check "sha256 が違えば何も変えない" v24.9.0 "$(version)"
mv "$root/www/good" "$root/www/SHASUMS256.txt"

reset; rm "$root/opt/node"; make_node "$root/opt/node" v24.8.0
check "LINK がフォルダーでも入れ替える" 0 "$(run '')"
check "元のフォルダーを残す" v24.8.0 "$("$root/opt/node.bak-v24.8.0/bin/node")"

if [ "$failures" = 0 ]; then echo "すべて成功"; else cat "$root/out.log"; exit 1; fi

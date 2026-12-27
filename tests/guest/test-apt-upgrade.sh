#!/bin/bash
# VmUpdate.ps1 に埋め込んだ更新のスクリプトを取り出し、偽の apt-get と dpkg で試す。実際のパッケージには触れない。
set -euo pipefail
source="$(cd "$(dirname "$0")/../.." && pwd)/ops/lib/VmUpdate.ps1"
root=$(mktemp -d); trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin"
failures=0
check() {   # check <名前> <期待> <実際>
  if [ "$2" = "$3" ]; then echo "OK  $1"; else echo "NG  $1: 期待 $2、実際 $3"; failures=$((failures + 1)); fi
}

# <<'SH' から SH までが、VM の中で動く部分
sed -n "/<<'SH'\$/,/^SH\$/p" "$source" | sed '1d;$d' | sed "s#/run/#$root/#g; s#/var/log/#$root/#g; s/RUN_ID/test/g" > "$root/upgrade.sh"
check "埋め込みのスクリプトを取り出せる" 1 "$(grep -c 'full-upgrade;' "$root/upgrade.sh")"

# 呼び出しを順に記録し、fail ファイルにある名前は、書かれた回数だけ失敗させる
cat > "$root/bin/fake" <<SH
#!/bin/bash
name=\$(basename "\$0"); case "\$name \$*" in *full-upgrade*) name=upgrade ;; *" update") name=update ;; esac
echo "\$name \$*" >> "$root/calls"
left=\$(cat "$root/fail.\$name" 2>/dev/null || echo 0)
[ "\$left" -gt 0 ] || exit 0
echo \$((left - 1)) > "$root/fail.\$name"; exit 100
SH
chmod +x "$root/bin/fake"
for name in apt-get dpkg sleep; do ln -s fake "$root/bin/$name"; done

run() {   # run [<失敗させる名前>=<回数>...]  終了コードと、呼び出した順を返す
  rm -f "$root"/calls "$root"/fail.* "$root"/homelab-apt-upgrade.*
  local spec; for spec in "$@"; do echo "${spec#*=}" > "$root/fail.${spec%%=*}"; done
  PATH="$root/bin:$PATH" bash "$root/upgrade.sh"
  echo "$(cut -d' ' -f2 "$root/homelab-apt-upgrade.rc") $(cut -d' ' -f1 "$root/calls" | paste -sd,)"
}

check "更新する" "0 update,upgrade" "$(run)"
check "取得の失敗を検出する設定を付ける" 1 "$(grep -c '^update .*APT::Update::Error-Mode=any' "$root/calls")"
check "一時的に取得できなければ、やり直す" "0 update,sleep,update,upgrade" "$(run update=1)"
check "取得できない配布元があれば、更新しない" "100 update,sleep,update" "$(run update=2)"
check "更新が途中で止まったら、続きを設定してやり直す" "0 update,upgrade,dpkg,upgrade" "$(run upgrade=1)"
check "やり直しても失敗したら、失敗にする" "100 update,upgrade,dpkg,upgrade" "$(run upgrade=2)"

if [ "$failures" = 0 ]; then echo "すべて成功"; else cat "$root/upgrade.sh"; exit 1; fi

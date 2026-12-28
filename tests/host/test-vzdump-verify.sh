#!/bin/bash
# vzdump のフックを、作り物のバックアップで試す。Proxmox VE は要らない。
set -euo pipefail
hook="$(cd "$(dirname "$0")/../.." && pwd)/ops/host/vzdump-verify.sh"
root=$(mktemp -d -p /var/tmp); trap 'rm -rf "$root"' EXIT   # /tmp はメモリ上にあることがあり、iflag=direct で読めない
failures=0
check() {   # check <名前> <期待> <実際>
  if [ "$2" = "$3" ]; then echo "OK  $1"; else echo "NG  $1: 期待 $2、実際 $3"; failures=$((failures + 1)); fi
}
run() {   # run <段階> <ファイル>  終了コードと、残ったファイルの名前を返す
  local rc=0
  TARGET="$root/$2" bash "$hook" "$1" >"$root/output" 2>&1 || rc=$?
  echo "$rc $(cd "$root" && echo "$2"*)"
}

head -c 20000001 /dev/urandom | zstd -q -o "$root/good.vma.zst"
cp "$root/good.vma.zst" "$root/flipped.vma.zst"
byte=$(od -An -tu1 -j9000000 -N1 "$root/flipped.vma.zst" | tr -d ' ')
printf '%b' "\\x$(printf %x $((byte ^ 1)))" | dd of="$root/flipped.vma.zst" bs=1 seek=9000000 conv=notrunc status=none
head -c 12000000 "$root/good.vma.zst" > "$root/cut.vma.zst"
echo x > "$root/container.tar.zst"

check "正しいファイルは合格にする" "0 good.vma.zst" "$(run backup-end good.vma.zst)"
check "1ビットだけ違うファイルは、失敗にして名前を変える" "1 flipped.vma.zst.corrupt" "$(run backup-end flipped.vma.zst)"
check "ほかの段階では何もしない" "0 cut.vma.zst" "$(run backup-start cut.vma.zst)"
check "途中で切れたファイルは、失敗にして名前を変える" "1 cut.vma.zst.corrupt" "$(run backup-end cut.vma.zst)"
check "出力は ASCII だけにする" 0 "$(LC_ALL=C grep -c '[^ -~]' "$root/output" || true)"
check "VM 以外の形式は検査しない" "0 container.tar.zst" "$(run backup-end container.tar.zst)"
rc=0; env -u TARGET bash "$hook" job-start || rc=$?
check "TARGET のない段階でも失敗しない" 0 "$rc"

[ "$failures" = 0 ]

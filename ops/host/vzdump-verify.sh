#!/bin/bash
# vzdump のフック。取った直後のバックアップをディスクから読み直し、壊れていないことを確かめる。
#
# Proxmox VE のホストの /usr/local/sbin/vzdump-verify に置き（root:root 0755）、バックアップジョブの script に指定する。
# vzdump は、第1引数に段階の名前を渡し、環境変数 TARGET にファイルのパスを入れて呼ぶ。
#
# 壊れていたら、ファイル名の末尾に .corrupt を付けて 1 で終わる。
#   - 1 で終わると、その VM のバックアップは失敗として記録される。
#   - 名前を変えるのは、次の回から世代の数に入らないようにするため。
#     世代の整理はこの検査より先に動くので、壊れた回だけは、古い正しいファイルが1つ余分に消える。
set -euo pipefail

[ "${1:-}" = backup-end ] || exit 0

# Proxmox VE のタスクのログは日本語を文字化けさせるので、出力は ASCII だけにする
target=${TARGET:?TARGET is not set}
case "$target" in
  *.vma.zst) ;;
  *) echo "verify: skipped, not a .vma.zst: ${target##*/}"; exit 0 ;;
esac

# 書いた直後はメモリ上のキャッシュに残っている。iflag=direct で、キャッシュを使わずディスクから読む
sync -f "$target"
start=$SECONDS
if dd if="$target" iflag=direct bs=4M status=none | zstd -tq; then
  echo "verify: OK ${target##*/} ($((SECONDS - start)) s)"
else
  mv -- "$target" "$target.corrupt"
  echo "verify: FAILED, ${target##*/} is corrupt; renamed to ${target##*/}.corrupt" >&2
  exit 1
fi

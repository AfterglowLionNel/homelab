#Requires -Version 7.4
<#
.SYNOPSIS
    VM を1台ずつ vzdump で取得し、サーバーの外にある保存先へ移す。
.DESCRIPTION
    VM ごとに次の順で進める。途中で失敗したら、残りの VM には進まない。

      1. Proxmox VE 側の空き容量を確かめる
      2. VM を止めずに vzdump（snapshot、zstd）を作り、zstd -t と sha256 を取る
      3. 保存先（BackupRoot）へコピーし、sha256 が一致することを確かめる
      4. 一致したときだけ、Proxmox VE 側のファイルを消す
      5. 保存先には、新しい順に -Keep 世代だけ残す

    終了コード: 0 = 全台成功、1 = 失敗、3 = 時間切れ
.EXAMPLE
    ./Backup-HomelabVm.ps1 -VmId 201 -DryRun
.EXAMPLE
    ./Backup-HomelabVm.ps1 -VmId 201,202,203
#>
[CmdletBinding()]
param(
    # `pwsh -File`（タスクスケジューラーからの起動）は "201,202" を1つの文字列で渡し、配列にしない。
    # 文字列で受け取り、下の $ids でカンマを分ける。
    [Parameter(Mandatory)][string[]]$VmId,
    [int]$Keep = 3,
    # タスクの上限時間で止まるのは起動役の wscript.exe だけで、この処理は動き続ける。
    # タスクの上限（6時間）より前に、自分で終わる。
    [double]$MaxHours = 5.5,
    [switch]$DryRun,
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.psd1')
)

$ErrorActionPreference = 'Stop'
$InformationPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib/HomelabOps.ps1')
$config = Get-HomelabConfig $ConfigPath
$pve = $config.PveHost
$minFreeGiB = $config.BackupMinFreeGiB
$dest = Join-Path $config.BackupRoot 'vzdump'
[int[]]$ids = $VmId -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }

# 時間切れの見張り。ssh や scp が応答しなくなっていても終われるように、別のスレッドからプロセスごと終える。
$timeLimitSec = $MaxHours * 3600
$null = Start-ThreadJob { Start-Sleep -Seconds $using:timeLimitSec; [Environment]::Exit(3) }

New-Item -ItemType Directory -Force -Path $dest | Out-Null
$evidence = Start-HomelabChange -ChangeId 'BK-RUN' -Root $config.BackupRoot
$results = @()

try {
    foreach ($id in $ids) {
        Write-Information "=== VM $id"

        # 1. 対象の存在と空き容量
        $pre = Invoke-RemoteBash -HostAlias $pve -Script @"
set -eu
qm status $id
echo "FREE_GIB=`$(df -BG --output=avail /var/lib/vz | tail -1 | tr -dc 0-9)"
"@
        $free = [int]($pre | Select-String 'FREE_GIB=(\d+)').Matches[0].Groups[1].Value
        if ($free -lt $minFreeGiB) {
            throw "Proxmox VE の /var/lib/vz の空きが ${free}GiB です（下限 ${minFreeGiB}GiB）。取得を始めません。"
        }
        if ($DryRun) {
            Write-Information "  DryRun: vzdump $id --mode snapshot --compress zstd（空き ${free}GiB）"
            continue
        }

        # 2. 取得と検査
        $dump = Invoke-RemoteBash -HostAlias $pve -Script @"
set -eu
vzdump $id --mode snapshot --compress zstd --storage local --quiet 1
f=`$(ls -t /var/lib/vz/dump/vzdump-qemu-$id-*.vma.zst | head -1)
zstd -t "`$f"
echo "FILE=`$f"
echo "SHA=`$(sha256sum "`$f" | cut -d' ' -f1)"
"@
        $remoteFile = ($dump | Select-String '^FILE=(.+)$').Matches[0].Groups[1].Value
        $remoteSha = ($dump | Select-String '^SHA=(\w+)$').Matches[0].Groups[1].Value
        $name = Split-Path $remoteFile -Leaf

        # 3. コピーと照合。scp は Windows のドライブ文字をホスト名と誤解するため、移動して相対パスで渡す
        Push-Location $dest
        try {
            scp -q "${pve}:$remoteFile" "./$name"
            if ($LASTEXITCODE -ne 0) { throw "scp が失敗しました: $name" }
        } finally { Pop-Location }
        $localSha = (Get-FileHash -LiteralPath (Join-Path $dest $name) -Algorithm SHA256).Hash.ToLower()
        if ($localSha -ne $remoteSha) {
            throw "sha256 が一致しません: $name（Proxmox VE 側のファイルは残します）"
        }

        # 4. 一致したので、Proxmox VE 側を消す
        $remoteBase = $remoteFile -replace '\.vma\.zst$', ''   # vzdump のログの名前は <base>.log
        Invoke-RemoteBash -HostAlias $pve -Script "rm -f -- '$remoteFile' '${remoteFile}.notes' '${remoteBase}.log'" | Out-Null

        # 5. 世代の整理
        Get-ChildItem -LiteralPath $dest -Filter "vzdump-qemu-$id-*.vma.zst" |
            Sort-Object LastWriteTime -Descending |
            Select-Object -Skip $Keep |
            Remove-Item -Force

        $results += [pscustomobject]@{ VmId = $id; File = $name; Sha256 = $localSha }
        Write-Information "  OK: $name"
    }
} finally {
    if ($results) {
        $results | Export-Csv -LiteralPath (Join-Path $evidence 'results.csv') -NoTypeInformation -Encoding utf8
    }
    Stop-HomelabChange
}
$results

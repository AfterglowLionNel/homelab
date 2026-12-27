#Requires -Version 7.4
<#
.SYNOPSIS
    週に1回の更新作業。設定ファイルに書いた VM のうち、再起動が必要なものだけを更新する。
.DESCRIPTION
    日曜の朝、バックアップの後に実行する。

      1. 直近のバックアップが成功し、対象の VM の複製があることを確かめる。なければ何もしない
      2. apt の外で入れた Node.js を、同じ系列の最新のセキュリティ修正版と比べ、古ければ入れ替える
      3. 再起動待ちの VM を、Update-Vm.ps1 で更新して再起動する

    公開サイトを動かす VM は、作業の間だけメンテナンス表示にする。
    結果の要約と操作の記録は、BackupRoot の weekly-patch に残る。失敗したときの終了コードは 1。
.EXAMPLE
    ./Invoke-WeeklyPatch.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [int]$BackupMaxAgeHours = 26,
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.psd1')
)

$ErrorActionPreference = 'Stop'
$InformationPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib/HomelabOps.ps1')
. (Join-Path $PSScriptRoot 'lib/VmUpdate.ps1')
$config = Get-HomelabConfig $ConfigPath
$pve = $config.PveHost

$logDir = Join-Path $config.BackupRoot 'weekly-patch'
New-Item -ItemType Directory -Force $logDir | Out-Null
$stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
Start-Transcript -LiteralPath (Join-Path $logDir "$stamp.txt") | Out-Null
$summary = [System.Collections.Generic.List[string]]::new()

function Set-Maintenance([ValidateSet('on', 'off')][string]$Mode) {
    $command = "cd '$($config.AnsibleDir)' && runuser -u '$($config.AnsibleUser)' -- ansible-playbook playbooks/maintenance_$Mode.yml"
    $recap = ssh -o BatchMode=yes $pve "$command 2>&1 | grep -E ' : ok='" 2>&1 | Out-String
    if ($recap -notmatch 'unreachable=0' -or $recap -notmatch 'failed=0') {
        throw "メンテナンス表示の切り替え（$Mode）に失敗しました: $recap"
    }
}

function Get-SiteStatus {
    try { (Invoke-WebRequest -Uri $config.PublicSite -TimeoutSec 15 -SkipHttpErrorCheck).StatusCode } catch { '応答なし' }
}

function Get-BackupState {
    # 直近のバックアップの結果コードと、期間内に複製できた VM の番号
    $task = Get-ScheduledTask -TaskName $config.BackupTask
    $deadline = (Get-Date).AddHours(2)
    while ($task.State -eq 'Running' -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 60
        $task = Get-ScheduledTask -TaskName $config.BackupTask
    }
    $since = (Get-Date).AddHours(-$BackupMaxAgeHours)
    $copied = Get-ChildItem $config.BackupRoot -Directory -Filter 'BK-RUN_*' |
        Where-Object LastWriteTime -GT $since |
        ForEach-Object { Join-Path $_.FullName 'results.csv' } |
        Where-Object { Test-Path $_ } |
        ForEach-Object { (Import-Csv $_).VmId }
    [pscustomobject]@{
        ExitCode = ($task | Get-ScheduledTaskInfo).LastTaskResult
        VmIds    = @($copied | Sort-Object -Unique)
    }
}

function Update-NodeRuntime($Runtime, [hashtable]$Latest, [string]$Installer) {
    $label = "VM$($Runtime.VmId) $($Runtime.Link)"
    $current = (Invoke-GuestScript -HostAlias $pve -VmId $Runtime.VmId -Script "'$($Runtime.Link)/bin/node' -v").Out
    if ($current -notmatch '^v(\d+\.\d+\.\d+)$') { $summary.Add("${label}: バージョンを読めません（$current）"); return }
    $version = [version]$Matches[1]
    $target = $Latest[$version.Major]
    if (-not $target -or $version -ge $target) { $summary.Add("${label}: $current（最新）"); return }
    if ($DryRun) { $summary.Add("${label}: $current → v$target（DryRun）"); return }

    $exports = "export VERSION='v$target' LINK='$($Runtime.Link)' DEST='$($Runtime.Dest)' OWNER='$($Runtime.Owner)'" +
        " SERVICE='$($Runtime.Services -join ' ')' USER_UNITS='$($Runtime.UserUnits -join ' ')'"
    if ($Runtime.Maintenance) { Set-Maintenance on }
    try {
        $result = Invoke-GuestScript -HostAlias $pve -VmId $Runtime.VmId -Script "$exports`n$Installer" -TimeoutSec 600
        if ($result.Exit -eq 0) { $summary.Add("${label}: $current → v$target") }
        else { $summary.Add("${label}: v$target への入れ替えに失敗し、元に戻しました（$($result.Err)）") }
    } finally {
        if ($Runtime.Maintenance) { Set-Maintenance off; $summary.Add("  公開サイト: $(Get-SiteStatus)") }
    }
}

$failed = $false
try {
    # 1. バックアップの確認
    $backup = Get-BackupState
    $missing = @($config.PatchTargets | Where-Object { "$($_.VmId)" -notin $backup.VmIds } | ForEach-Object { $_.VmId })
    $summary.Add("バックアップ: 結果コード $($backup.ExitCode)、$BackupMaxAgeHours 時間以内の複製 $($backup.VmIds -join ',')")
    if ($backup.ExitCode -ne 0 -or $missing) {
        if (-not $DryRun) { throw '直近のバックアップを確認できないため、更新しません。' }
        $summary.Add('  （DryRun のため続けます。本番ではここで止まります）')
    }

    # 2. Node.js
    $latest = Get-LatestSecurityRelease (Invoke-RestMethod 'https://nodejs.org/dist/index.json')
    $installer = Get-Content -Raw (Join-Path $PSScriptRoot 'guest/update-node-runtime.sh')
    foreach ($runtime in $config.NodeRuntimes) { Update-NodeRuntime -Runtime $runtime -Latest $latest -Installer $installer }

    # 3. 再起動待ちの VM
    foreach ($target in $config.PatchTargets) {
        $label = "VM$($target.VmId)"
        $state = ConvertFrom-KeyValue (Invoke-GuestScript -HostAlias $pve -VmId $target.VmId -Script 'cat /var/lib/homelab/apt-status').Out
        if ($state['reboot'] -ne '1' -and $state['kernel_behind'] -ne '1') { $summary.Add("${label}: 再起動は不要"); continue }
        if ($DryRun) { $summary.Add("${label}: 再起動が必要（DryRun）"); continue }
        if ($target.Maintenance) { Set-Maintenance on }
        try {
            $done = & (Join-Path $PSScriptRoot 'Update-Vm.ps1') -VmId $target.VmId -SshTarget $target.SshTarget -Services $target.Services -ConfigPath $ConfigPath
            $summary.Add("${label}: カーネル $($done.KernelBefore) → $($done.KernelAfter)、失敗した unit $($done.FailedUnits)")
        } finally {
            if ($target.Maintenance) { Set-Maintenance off; $summary.Add("  公開サイト: $(Get-SiteStatus)") }
        }
    }
    $summary.Add('完了')
} catch {
    $summary.Add("中止: $($_.Exception.Message)")
    $failed = $true
} finally {
    $text = $summary -join "`n"
    Write-Information "`n===== 要約`n$text"
    $text | Set-Content -Encoding utf8 (Join-Path $logDir "$stamp.summary.txt")
    Stop-Transcript | Out-Null
}
if ($failed) { exit 1 }

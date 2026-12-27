#Requires -Version 7.4
<#
.SYNOPSIS
    VM を apt で更新して再起動し、サービスが戻ったことまで確かめる。
.DESCRIPTION
    次の順で進める。どこかで条件を満たさなければ、例外を出して止まる。

      1. 更新の前の状態（カーネル、boot_id、失敗した unit の数）を記録する
      2. apt の更新を、ゲストエージェントとは別の unit で実行する
      3. パッケージの設定がすべて終わり、新しいカーネルで起動できることを確かめる
      4. 再起動し、boot_id が変わるのを待つ
      5. カーネル、指定したサービス、失敗した unit の数を確かめる
.EXAMPLE
    ./Update-Vm.ps1 -VmId 202 -SshTarget apps -Services gateway,tailscaled
.OUTPUTS
    更新の前後のカーネルと、再起動後の状態をまとめたオブジェクト。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$VmId,
    # 空のときは、再起動から戻ったことの確認もゲストエージェントで行う
    [string]$SshTarget = '',
    [string[]]$Services = @('zabbix-agent2'),
    [int]$BootWaitSec = 300,
    [int]$UpgradeWaitSec = 1800,
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.psd1')
)

$ErrorActionPreference = 'Stop'
$InformationPreference = 'Continue'
. (Join-Path $PSScriptRoot 'lib/HomelabOps.ps1')
. (Join-Path $PSScriptRoot 'lib/VmUpdate.ps1')
$config = Get-HomelabConfig $ConfigPath
$guest = @{ HostAlias = $config.PveHost; VmId = $VmId }

function Get-GuestState([string]$Script) {
    ConvertFrom-KeyValue (Invoke-GuestScript @guest -Script $Script -Tries 6).Out
}

$common = @'
echo "kernel=$(uname -r)"
echo "boot=$(cat /proc/sys/kernel/random/boot_id)"
echo "failed=$(systemctl --failed --no-legend 2>/dev/null | wc -l)"
'@

Write-Information "=== VM $VmId"
$before = Get-GuestState $common
if (-not $before['boot']) { throw "VM $VmId の状態を読めません。" }
Write-Information "更新の前: カーネル $($before['kernel'])、失敗した unit $($before['failed'])"

$rc = Invoke-AptUpgrade @guest -WaitSec $UpgradeWaitSec
if ($rc -ne 0) {
    throw "VM $VmId の更新に失敗しました（apt の終了コード $rc）。VM の /var/log/homelab-apt-upgrade.log を確認してください。"
}

$check = Get-GuestState $script:PreRebootCheck
Write-Information "更新の後: 導入済みの最新カーネル $($check['newest'])、更新の残り $($check['upgradable'])、設定の途中 $($check['unconfigured'])"
$blockers = @(Get-RebootBlocker $check)
if ($blockers) { throw "VM $VmId は再起動しません: $($blockers -join '、')" }

Write-Information '再起動します。'
$null = ssh -o BatchMode=yes $config.PveHost "qm guest exec $VmId -- systemctl reboot" 2>&1
Wait-GuestReboot @guest -BootIdBefore $before['boot'] -SshTarget $SshTarget -WaitSec $BootWaitSec

# 起動の遅いサービスを、最大で約1分半待つ
$afterScript = $common + "`n" + (($Services | ForEach-Object { "echo `"service:$_=`$(systemctl is-active '$_' 2>&1)`"" }) -join "`n")
Start-Sleep -Seconds 15
for ($i = 1; $i -le 10; $i++) {
    $after = Get-GuestState $afterScript
    $problems = @(Get-PostRebootProblem -Before $before -After $after -NewestKernel $check['newest'] -Services $Services)
    if (-not $problems) { break }
    Start-Sleep -Seconds 8
}
if ($problems) { throw "VM $VmId の再起動の後に問題があります: $($problems -join '、')" }

Write-Information "再起動の後: カーネル $($after['kernel'])、失敗した unit $($after['failed'])、サービスはすべて active"
[pscustomobject]@{
    VmId         = $VmId
    KernelBefore = $before['kernel']
    KernelAfter  = $after['kernel']
    FailedUnits  = [int]$after['failed']
    Services     = $Services
}

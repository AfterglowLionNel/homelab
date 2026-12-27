# VmUpdate.ps1 - VM の更新に使う関数。HomelabOps.ps1 を読み込んだ後で dot-source する。
#
# 判定だけを行う関数（Get-RebootBlocker、Get-PostRebootProblem、Get-LatestSecurityRelease）は、
# サーバーに接続せずに試験できるように分けてある。試験は tests/powershell/ にある。

# 再起動の前に VM の中で実行する確認。読み取りだけ。
$script:PreRebootCheck = @'
export LC_ALL=C   # 日本語表示の VM でも、apt の出力を英語に固定して数える
newest=$(dpkg -l 'linux-image-[0-9]*' 2>/dev/null | awk '/^ii/{print $2}' | sed 's/linux-image-//' | sort -V | tail -1)
echo "newest=$newest"
echo "upgradable=$(apt list --upgradable 2>/dev/null | grep -c upgradable)"
echo "unconfigured=$(dpkg --audit | grep -c '^ ')"
[ -s "/boot/initrd.img-$newest" ] && grep -q "vmlinuz-$newest" /boot/grub/grub.cfg && echo "bootable=yes" || echo "bootable=no"
'@

function Get-RebootBlocker {
    # 再起動してはいけない理由を返す。何も返らなければ再起動してよい。
    # 確認の出力が空のときも、理由を返して止める。
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][hashtable]$State)
    if ($State['unconfigured'] -ne '0') {
        "設定が終わっていないパッケージがある（$($State['unconfigured'] ?? '件数を読めない')）"
    }
    if ($State['bootable'] -ne 'yes') {
        "新しいカーネル（$($State['newest'] ?? '不明')）の起動用イメージか GRUB の項目がない"
    }
}

function Get-PostRebootProblem {
    # 再起動の後に残っている問題を返す。何も返らなければ正常。
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][hashtable]$Before,
        [Parameter(Mandatory)][hashtable]$After,
        [Parameter(Mandatory)][string]$NewestKernel,
        [string[]]$Services = @()
    )
    if ($After['kernel'] -ne $NewestKernel) {
        "動いているカーネルが $($After['kernel'] ?? '不明')（導入済みの最新は $NewestKernel）"
    }
    $down = @($Services | Where-Object { $After["service:$_"] -ne 'active' })
    if ($down) { "起動していないサービス: $($down -join ', ')" }
    if ($null -eq $After['failed']) {
        '失敗した unit の数を読めない'
    } elseif ([int]$After['failed'] -gt [int]$Before['failed']) {
        "失敗した unit が増えた（$([int]$Before['failed']) → $($After['failed'])）"
    }
}

function Get-LatestSecurityRelease {
    # https://nodejs.org/dist/index.json の内容から、系列（22、24 など）ごとの最新のセキュリティ修正版を選ぶ。
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][object[]]$Index)
    $latest = @{}
    foreach ($release in $Index) {
        if (-not $release.security -or $release.version -notmatch '^v(\d+\.\d+\.\d+)$') { continue }
        $version = [version]$Matches[1]
        if (-not $latest.ContainsKey($version.Major) -or $version -gt $latest[$version.Major]) {
            $latest[$version.Major] = $version
        }
    }
    $latest
}

function Invoke-AptUpgrade {
    # VM のパッケージを更新し、apt の終了コードを返す。記録は VM の /var/log/homelab-apt-upgrade.log に残る。
    #
    # apt は、ゲストエージェントとは別の unit で動かす。更新の対象に qemu-guest-agent が入っていると、
    # 更新の途中でエージェントが再起動し、その子プロセスの apt も止められるため。
    # 経緯: docs/incidents/2026-12-27-patch-killed-itself.md
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][string]$HostAlias,
        [Parameter(Mandatory)][int]$VmId,
        [int]$WaitSec = 1800
    )
    $run = Get-Date -Format 'yyyyMMddHHmmss'
    $start = @'
cat > /run/homelab-apt-upgrade.RUN_ID.sh <<'SH'
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
# 取得できない配布元が1つでもあれば失敗にする。既定では警告だけで、終了コードは 0 になる
refresh() { apt-get -qq -o APT::Update::Error-Mode=any update; }
up() { apt-get -y -qq -o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confold full-upgrade; }
{
  echo "=== RUN_ID $(date '+%F %T %Z')"
  # 毎朝の自動更新と重なるとロックを取れないので、1分後に1回だけやり直す
  { refresh || { sleep 60; refresh; }; } && { up || { dpkg --force-confold --configure -a && up; }; }
  rc=$?; echo "終了コード: $rc"
} >> /var/log/homelab-apt-upgrade.log 2>&1
echo "RUN_ID $rc" > /run/homelab-apt-upgrade.rc
SH
systemd-run --quiet --collect --unit=homelab-apt-upgrade /bin/bash /run/homelab-apt-upgrade.RUN_ID.sh
'@ -replace 'RUN_ID', $run

    # 始めた直後にエージェントが再起動すると、開始の結果は返らない。始まったかどうかは、下のループで確かめる。
    try { $started = Invoke-GuestScript -HostAlias $HostAlias -VmId $VmId -Script $start } catch { $started = $null }
    if ($started -and $started.Exit -ne 0) { throw "VM $VmId の更新を始められません: $($started.Err)" }

    $poll = 'echo "rc=$(cat /run/homelab-apt-upgrade.rc 2>/dev/null)"; echo "unit=$(systemctl is-active homelab-apt-upgrade)"'
    $deadline = (Get-Date).AddSeconds($WaitSec)
    $idle = 0
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        try { $state = ConvertFrom-KeyValue (Invoke-GuestScript -HostAlias $HostAlias -VmId $VmId -Script $poll).Out } catch { continue }
        if ("$($state['rc'])" -match "^$run (\d+)$") { return [int]$Matches[1] }
        if ($state['unit'] -notin 'active', 'activating' -and ++$idle -ge 3) {
            throw "VM $VmId の更新が、終了コードを残さずに止まりました。VM の /var/log/homelab-apt-upgrade.log を確認してください。"
        }
    }
    throw "VM $VmId の更新が $WaitSec 秒以内に終わりません（apt は止めていません）。"
}

function Wait-GuestReboot {
    # boot_id は起動のたびに変わる。変わるまで待ち、起動したことを確かめる。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$HostAlias,
        [Parameter(Mandatory)][int]$VmId,
        [Parameter(Mandatory)][string]$BootIdBefore,
        [string]$SshTarget = '',
        [int]$WaitSec = 300
    )
    $query = 'cat /proc/sys/kernel/random/boot_id'
    $deadline = (Get-Date).AddSeconds($WaitSec)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 5
        if ($SshTarget) {
            $reply = ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 $SshTarget $query 2>&1 | Out-String
        } else {
            try { $reply = (Invoke-GuestScript -HostAlias $HostAlias -VmId $VmId -Script $query -TimeoutSec 10).Out } catch { $reply = '' }
        }
        if ($reply -match '(?m)^([0-9a-f]{8}-[0-9a-f-]{27})\s*$' -and $Matches[1] -ne $BootIdBefore) { return }
    }
    throw "VM $VmId が $WaitSec 秒以内に再起動から戻りません。Proxmox VE のコンソールで確認してください。"
}

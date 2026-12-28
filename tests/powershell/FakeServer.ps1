# Proxmox VE と VM の代わりをする ssh。試験の中で dot-source して使う。
# PowerShell は外部コマンドより関数を先に選ぶので、試験する側のスクリプトは変えずに済む。

function Reset-FakeServer {
    $global:Fake = @{
        Calls        = [System.Collections.Generic.List[string]]::new()   # ssh に渡されたコマンドとスクリプト
        # Running は、実行中と答える回数。Result が空なら、期間内に一度も動いていない
        Backup       = @{ Running = 0; Result = 'OK'; VmIds = @(201, 202) }
        NewBackup    = @{ Running = 0; Result = 'OK'; VmIds = @(201, 202) }   # その場で取った後の状態
        Boot         = 1                 # 再起動のたびに増える
        Kernel       = '6.8.0-151-generic'
        NewKernel    = '6.8.0-163-generic'
        AptExit      = 0
        Unconfigured = 0
        Bootable     = 'yes'
        ServiceAfter = 'active'          # 再起動した後のサービスの状態
        AgentSilent  = 0                 # この回数だけ、ゲストエージェントが応答しない
        SilentOnApt  = 0                 # 更新を始めた後に、応答しなくなる回数
        Run          = ''
    }
}

function ConvertTo-GuestReply([string]$Out, [int]$Exit = 0) {
    @{ exitcode = $Exit; exited = 1; 'out-data' = $Out } | ConvertTo-Json -Compress
}

function Get-FakeGuestReply([string]$Script) {
    if ($Script -match 'systemd-run .*homelab-apt-upgrade') {
        $global:Fake.Run = [regex]::Match($Script, 'homelab-apt-upgrade\.(\d+)\.sh').Groups[1].Value
        $global:Fake.AgentSilent = $global:Fake.SilentOnApt
        return ConvertTo-GuestReply ''
    }
    if ($Script -match 'homelab-apt-upgrade\.rc') {
        return ConvertTo-GuestReply "rc=$($global:Fake.Run) $($global:Fake.AptExit)`nunit=inactive"
    }
    if ($Script -match 'dpkg --audit') {
        return ConvertTo-GuestReply ("newest=$($global:Fake.NewKernel)`nupgradable=0`n" +
            "unconfigured=$($global:Fake.Unconfigured)`nbootable=$($global:Fake.Bootable)")
    }
    $bootId = '{0:d8}-0000-0000-0000-000000000000' -f $global:Fake.Boot
    if ($Script -match 'kernel=') {
        $state = "kernel=$($global:Fake.Kernel)`nboot=$bootId`nfailed=0"
        foreach ($m in [regex]::Matches($Script, 'service:([\w.@-]+)=')) {
            $state += "`nservice:$($m.Groups[1].Value)=$($global:Fake.ServiceAfter)"
        }
        return ConvertTo-GuestReply $state
    }
    ConvertTo-GuestReply $bootId
}

function Get-FakeBackupState {
    # 期間より前のファイルも1つ混ぜる
    $state = $global:Fake.Backup
    $tasks = @(
        if ($state.Running -gt 0) { $state.Running--; @{ upid = 'UPID:test'; starttime = 1000 } }
        elseif ($state.Result) { @{ upid = 'UPID:test'; starttime = 1000; endtime = 2000; status = $state.Result } }
    )
    $files = @(@{ vmid = 203; ctime = 500 }) + @($state.VmIds | ForEach-Object { @{ vmid = $_; ctime = 1500 } })
    @{ since = 1000; tasks = $tasks; files = $files } | ConvertTo-Json -Depth 4 -Compress
}

function ssh {
    $stdin = @($input) -join "`n"
    $command = $args[-1]
    $global:Fake.Calls.Add("$command`n$stdin")
    $global:LASTEXITCODE = 0
    if ($command -match 'systemctl reboot') {
        $global:Fake.Boot++
        $global:Fake.Kernel = $global:Fake.NewKernel
        return
    }
    if ($command -match 'qm guest exec') {
        if ($global:Fake.AgentSilent -gt 0) { $global:Fake.AgentSilent--; $global:LASTEXITCODE = 255; return 'QEMU guest agent is not running' }
        return Get-FakeGuestReply $stdin
    }
    if ($stdin -match 'systemd-run .* vzdump') { $global:Fake.Backup = $global:Fake.NewBackup; return }
    if ($stdin -match 'pvesh get') { return Get-FakeBackupState }
}

function Start-Sleep { }   # 待ち時間を飛ばす

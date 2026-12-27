# Proxmox VE と VM の代わりをする ssh / scp。試験の中で dot-source して使う。
# PowerShell は外部コマンドより関数を先に選ぶので、試験する側のスクリプトは変えずに済む。

function Reset-FakeServer {
    $global:Fake = @{
        Calls        = [System.Collections.Generic.List[string]]::new()   # ssh に渡されたコマンドとスクリプト
        FreeGiB      = 80
        Sha          = ''                # 空なら、scp で渡すファイルの本当の sha256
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
    if ($stdin -match 'FREE_GIB') { return 'status: running', "FREE_GIB=$($global:Fake.FreeGiB)" }
    if ($stdin -match 'vzdump (\d+)') {
        $id = $Matches[1]
        $sha = $global:Fake.Sha ? $global:Fake.Sha : (Get-FakeDumpHash $id)
        return "FILE=/var/lib/vz/dump/vzdump-qemu-$id-2026_12_27-04_00_00.vma.zst", "SHA=$sha"
    }
}

function Get-FakeDumpHash([string]$Id) {
    $bytes = [Text.Encoding]::UTF8.GetBytes("dump of $Id")
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLower()
}

function scp {
    $target = Join-Path $PWD $args[-1]
    $id = [regex]::Match($target, 'vzdump-qemu-(\d+)-').Groups[1].Value
    [IO.File]::WriteAllText($target, "dump of $id")
    $global:LASTEXITCODE = 0
}

function Start-Sleep { }   # 待ち時間を飛ばす

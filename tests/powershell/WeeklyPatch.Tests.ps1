BeforeAll {
    . "$PSScriptRoot/FakeServer.ps1"
    $script:WeeklyPatch = "$PSScriptRoot/../../ops/Invoke-WeeklyPatch.ps1"

    function Invoke-RestMethod { @([pscustomobject]@{ version = 'v24.24.0'; security = $true }) }   # 外部サイトの代わり

    function Invoke-Patch([hashtable]$Options = @{}) {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $config = Join-Path (New-Item -ItemType Directory $root) 'config.psd1'
        (Get-Content -Raw "$PSScriptRoot/../../ops/config.example.psd1") -replace 'C:\\homelab\\log', $root | Set-Content $config
        & $script:WeeklyPatch -ConfigPath $config @Options 6>$null
        [pscustomobject]@{
            Exit      = $LASTEXITCODE
            Summary   = Get-Content -Raw (Get-Item "$root/weekly-patch/*.summary.txt")
            GuestRuns = @($Fake.Calls -match 'qm guest exec').Count
            Backups   = @($Fake.Calls -match 'systemd-run .* vzdump')
        }
    }
}

Describe 'Invoke-WeeklyPatch.ps1' {
    BeforeEach { Reset-FakeServer; $global:LASTEXITCODE = 0 }

    It 'バックアップが成功していれば、取り直さずに更新へ進む' {
        $result = Invoke-Patch
        $result.Exit | Should -Be 0
        $result.Backups.Count | Should -Be 0
        $result.GuestRuns | Should -BeGreaterThan 0
        $result.Summary | Should -Match '最後の結果 OK、26 時間以内に取った VM 201,202'
    }

    It 'バックアップの実行中は、終わるまで待つ' {
        $Fake.Backup.Running = 3
        $result = Invoke-Patch
        $result.Exit | Should -Be 0
        @($Fake.Calls -match 'pvesh get').Count | Should -Be 4
    }

    It '<Name>、更新する VM のバックアップをその場で取ってから進む' -ForEach @(
        @{ Name = 'バックアップが一度も動いていなければ'; Backup = @{ Running = 0; Result = ''; VmIds = @() } }
        @{ Name = 'バックアップが失敗していたら'; Backup = @{ Running = 0; Result = 'job errors'; VmIds = @(201, 202) } }
        @{ Name = '更新する VM のファイルが1つでも欠けていたら'; Backup = @{ Running = 0; Result = 'OK'; VmIds = @(201) } }
    ) {
        $Fake.Backup = $Backup
        $result = Invoke-Patch
        $result.Exit | Should -Be 0
        $result.Backups.Count | Should -Be 1
        $result.Backups[0] | Should -Match 'vzdump 201 202 --storage hdd-backup --script /usr/local/sbin/vzdump-verify .*--remove 0'
        $result.GuestRuns | Should -BeGreaterThan 0
    }

    It 'その場で取っても確かめられなければ、どの VM も更新しない' {
        $Fake.Backup.Result = 'job errors'
        $Fake.NewBackup.Result = 'job errors'
        $result = Invoke-Patch
        $result.Exit | Should -Be 1
        $result.Summary | Should -Match '中止: 直近のバックアップを確認できない'
        $result.GuestRuns | Should -Be 0
    }

    It '-DryRun では、バックアップを取らない' {
        $Fake.Backup.Result = 'job errors'
        $result = Invoke-Patch @{ DryRun = $true }
        $result.Exit | Should -Be 0
        $result.Backups.Count | Should -Be 0
    }
}

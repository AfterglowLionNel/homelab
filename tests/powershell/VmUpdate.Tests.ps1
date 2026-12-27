BeforeAll {
    . "$PSScriptRoot/../../ops/lib/HomelabOps.ps1"
    . "$PSScriptRoot/../../ops/lib/VmUpdate.ps1"
    . "$PSScriptRoot/FakeServer.ps1"
}

Describe 'Get-RebootBlocker' {
    It '<Name>' -ForEach @(
        @{ Name = '問題がなければ何も返さない'; State = @{ unconfigured = '0'; bootable = 'yes' }; Count = 0 }
        @{ Name = '設定の途中のパッケージがある'; State = @{ unconfigured = '27'; bootable = 'yes' }; Count = 1 }
        @{ Name = '10 個のように 0 で終わる数も見逃さない'; State = @{ unconfigured = '10'; bootable = 'yes' }; Count = 1 }
        @{ Name = '新しいカーネルで起動できない'; State = @{ unconfigured = '0'; bootable = 'no' }; Count = 1 }
        @{ Name = '確認の出力が空'; State = @{}; Count = 2 }
    ) {
        @(Get-RebootBlocker $State).Count | Should -Be $Count
    }
}

Describe 'Get-PostRebootProblem' {
    It '<Name>' -ForEach @(
        @{ Name = '問題がなければ何も返さない'; After = @{ kernel = 'new'; failed = '0'; 'service:web' = 'active' }; Match = $null }
        @{ Name = '古いカーネルのまま'; After = @{ kernel = 'old'; failed = '0'; 'service:web' = 'active' }; Match = '*カーネル*' }
        @{ Name = 'サービスが止まっている'; After = @{ kernel = 'new'; failed = '0'; 'service:web' = 'inactive' }; Match = '*web*' }
        @{ Name = '失敗した unit が増えた'; After = @{ kernel = 'new'; failed = '1'; 'service:web' = 'active' }; Match = '*増えた*' }
        @{ Name = '失敗した unit の数を読めない'; After = @{ kernel = 'new'; 'service:web' = 'active' }; Match = '*読めない*' }
    ) {
        $problems = @(Get-PostRebootProblem -Before @{ failed = '0' } -After $After -NewestKernel 'new' -Services 'web')
        if ($Match) { $problems | Should -HaveCount 1; $problems[0] | Should -BeLike $Match }
        else { $problems | Should -BeNullOrEmpty }
    }
}

Describe 'Get-LatestSecurityRelease' {
    It '系列ごとに、番号がいちばん大きいセキュリティ修正版を選ぶ' {
        $latest = Get-LatestSecurityRelease @(
            [pscustomobject]@{ version = 'v24.9.0'; security = $true }
            [pscustomobject]@{ version = 'v24.10.1'; security = $true }
            [pscustomobject]@{ version = 'v24.11.0'; security = $false }
            [pscustomobject]@{ version = 'v22.23.5'; security = $true }
            [pscustomobject]@{ version = 'v26.0.0-rc.1'; security = $true }
        )
        $latest[24] | Should -Be ([version]'24.10.1')
        $latest[22] | Should -Be ([version]'22.23.5')
        $latest.ContainsKey(26) | Should -BeFalse
    }
}

Describe 'Update-Vm.ps1' {
    BeforeAll {
        $config = Join-Path $TestDrive 'config.psd1'
        Copy-Item "$PSScriptRoot/../../ops/config.example.psd1" $config
        function Invoke-Update { & "$PSScriptRoot/../../ops/Update-Vm.ps1" -VmId 201 -Services web, db -ConfigPath $config 6>$null }
        function Get-RebootCount { @($Fake.Calls -match 'systemctl reboot').Count }
    }
    BeforeEach { Reset-FakeServer }

    It '更新して再起動し、新しいカーネルで動いていることを返す' {
        $result = Invoke-Update
        $result.KernelBefore | Should -Be '6.8.0-151-generic'
        $result.KernelAfter | Should -Be '6.8.0-163-generic'
        Get-RebootCount | Should -Be 1
    }

    It '更新の途中でエージェントが応答しなくなっても、最後まで進む' {
        $Fake.SilentOnApt = 3
        (Invoke-Update).KernelAfter | Should -Be '6.8.0-163-generic'
    }

    It 'apt が失敗したら再起動しない' {
        $Fake.AptExit = 100
        { Invoke-Update } | Should -Throw '*終了コード 100*'
        Get-RebootCount | Should -Be 0
    }

    It '設定の途中のパッケージが残っていたら再起動しない' {
        $Fake.Unconfigured = 27
        { Invoke-Update } | Should -Throw '*再起動しません*27*'
        Get-RebootCount | Should -Be 0
    }

    It '再起動の後にサービスが起動しなければ例外にする' {
        $Fake.ServiceAfter = 'failed'
        { Invoke-Update } | Should -Throw '*起動していないサービス: web, db*'
        Get-RebootCount | Should -Be 1
    }
}

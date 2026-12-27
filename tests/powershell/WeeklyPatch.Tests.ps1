BeforeAll {
    . "$PSScriptRoot/FakeServer.ps1"
    $script:WeeklyPatch = "$PSScriptRoot/../../ops/Invoke-WeeklyPatch.ps1"

    # タスクスケジューラーと外部サイトの代わり
    function Get-ScheduledTask { [pscustomobject]@{ State = 'Ready' } }
    function Get-ScheduledTaskInfo { param([Parameter(ValueFromPipeline)]$Task) process { [pscustomobject]@{ LastTaskResult = $global:BackupExitCode } } }
    function Invoke-RestMethod { @([pscustomobject]@{ version = 'v24.24.0'; security = $true }) }

    function Invoke-Patch([string[]]$CopiedVmIds) {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $run = New-Item -ItemType Directory (Join-Path $root 'BK-RUN_2026-12-27_040000')
        $CopiedVmIds | ForEach-Object { [pscustomobject]@{ VmId = $_ } } | Export-Csv (Join-Path $run 'results.csv')
        $config = Join-Path $root 'config.psd1'
        (Get-Content -Raw "$PSScriptRoot/../../ops/config.example.psd1") -replace 'E:\\backup\\homelab', $root | Set-Content $config
        & $script:WeeklyPatch -ConfigPath $config 6>$null
        [pscustomobject]@{ Exit = $LASTEXITCODE; Summary = Get-Content -Raw (Get-Item "$root/weekly-patch/*.summary.txt") }
    }
}

Describe 'Invoke-WeeklyPatch.ps1' {
    BeforeEach { Reset-FakeServer; $global:LASTEXITCODE = 0; $global:BackupExitCode = 0 }

    It 'バックアップが失敗していたら、どの VM にも接続しない' {
        $global:BackupExitCode = 1
        $result = Invoke-Patch 201, 202
        $result.Exit | Should -Be 1
        $result.Summary | Should -Match '中止: 直近のバックアップを確認できない'
        $Fake.Calls.Count | Should -Be 0
    }

    It '更新する VM の複製が1つでも欠けていたら、更新しない' {
        $result = Invoke-Patch 201
        $result.Exit | Should -Be 1
        $Fake.Calls.Count | Should -Be 0
    }
}

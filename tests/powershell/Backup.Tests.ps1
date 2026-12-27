BeforeAll {
    . "$PSScriptRoot/FakeServer.ps1"
    $script:Backup = "$PSScriptRoot/../../ops/Backup-HomelabVm.ps1"

    function New-TestConfig {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $null = New-Item -ItemType Directory (Join-Path $root 'vzdump')
        $path = Join-Path $root 'config.psd1'
        "@{ PveHost = 'pve'; BackupRoot = '$root'; BackupMinFreeGiB = 45 }" | Set-Content $path
        [pscustomobject]@{ Path = $path; Root = $root; Dumps = Join-Path $root 'vzdump' }
    }
}

Describe 'Backup-HomelabVm.ps1' {
    BeforeEach { Reset-FakeServer; $test = New-TestConfig }

    It 'カンマ区切りの1つの文字列でも、VM ごとに分ける' {
        # pwsh -File は "201,202" を1つの文字列で渡す
        $result = & $Backup -VmId '201,202' -ConfigPath $test.Path 6>$null
        $result.VmId | Should -Be 201, 202
        (Import-Csv (Get-Item "$($test.Root)/BK-RUN_*/results.csv")).VmId | Should -Be '201', '202'
    }

    It 'sha256 が一致したら、Proxmox VE 側のファイルを消す' {
        $null = & $Backup -VmId 201 -ConfigPath $test.Path 6>$null
        @($Fake.Calls -match 'rm -f').Count | Should -Be 1
    }

    It 'sha256 が一致しなければ、Proxmox VE 側のファイルを残して止まる' {
        $Fake.Sha = '0' * 64
        { & $Backup -VmId 201, 202 -ConfigPath $test.Path 6>$null } | Should -Throw '*sha256 が一致しません*'
        @($Fake.Calls -match 'rm -f').Count | Should -Be 0
        @($Fake.Calls -match 'vzdump 202').Count | Should -Be 0
    }

    It '空き容量が足りなければ、取得を始めない' {
        $Fake.FreeGiB = 44
        { & $Backup -VmId 201 -ConfigPath $test.Path 6>$null } | Should -Throw '*44GiB*'
        @($Fake.Calls -match 'vzdump 201').Count | Should -Be 0
    }

    It '-DryRun では取得しない' {
        $null = & $Backup -VmId 201 -DryRun -ConfigPath $test.Path 6>$null
        @($Fake.Calls -match 'vzdump 201').Count | Should -Be 0
    }

    It '新しい順に3世代だけ残し、ほかの VM のファイルには触れない' {
        foreach ($day in 1..4) {
            $file = Join-Path $test.Dumps "vzdump-qemu-201-2026_11_0$day-04_00_00.vma.zst"
            Set-Content $file 'old'
            (Get-Item $file).LastWriteTime = [datetime]"2026-11-0$day"
        }
        Set-Content (Join-Path $test.Dumps 'vzdump-qemu-2010-2026_11_01-04_00_00.vma.zst') 'other'
        $null = & $Backup -VmId 201 -ConfigPath $test.Path 6>$null
        (Get-ChildItem $test.Dumps).Name | Sort-Object | Should -Be @(
            'vzdump-qemu-201-2026_11_03-04_00_00.vma.zst'
            'vzdump-qemu-201-2026_11_04-04_00_00.vma.zst'
            'vzdump-qemu-201-2026_12_27-04_00_00.vma.zst'
            'vzdump-qemu-2010-2026_11_01-04_00_00.vma.zst'
        )
    }
}

Describe 'run-hidden.js' -Skip:(-not $IsWindows) {
    It '起動したコマンドの終了コードを返す（<Expected>）' -ForEach @(
        @{ Command = '"{0}" -NoProfile -Command "exit 7"'; Expected = 7 }
        @{ Command = 'C:\no-such-command.exe'; Expected = 2 }
    ) {
        $launcher = Resolve-Path "$PSScriptRoot/../../ops/lib/run-hidden.js"
        $arguments = "//B //Nologo `"$launcher`" " + ($Command -f (Get-Process -Id $PID).Path)
        (Start-Process wscript.exe -ArgumentList $arguments -Wait -PassThru).ExitCode | Should -Be $Expected
    }
}

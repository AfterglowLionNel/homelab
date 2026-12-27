BeforeAll {
    . "$PSScriptRoot/../../ops/lib/HomelabOps.ps1"
    . "$PSScriptRoot/FakeServer.ps1"
}

Describe 'ConvertTo-BashInput' {
    It 'CR を取り除き、最後をコメント行にする' {
        ConvertTo-BashInput "echo a`r`nhead -20`r`n" | Should -BeExactly "echo a`nhead -20`n# end"
    }
}

Describe 'ConvertFrom-KeyValue' {
    It '「名前=値」の行だけを読み、値の中の = を残す' {
        $table = ConvertFrom-KeyValue "reboot=1`nsome warning`nservice:postgresql@16-main=active`nopts=a=b"
        $table.Count | Should -Be 3
        $table['reboot'] | Should -Be '1'
        $table['service:postgresql@16-main'] | Should -Be 'active'
        $table['opts'] | Should -Be 'a=b'
    }
}

Describe 'Invoke-GuestScript' {
    BeforeEach { Reset-FakeServer }

    It 'エージェントが応答しない間は、指定した回数まで問い合わせ直す' {
        $Fake.AgentSilent = 2
        (Invoke-GuestScript -HostAlias pve -VmId 201 -Script 'cat /proc/sys/kernel/random/boot_id' -Tries 3).Exit | Should -Be 0
        $Fake.Calls.Count | Should -Be 3
    }

    It '応答がないまま終わったら例外にする' {
        $Fake.AgentSilent = 5
        { Invoke-GuestScript -HostAlias pve -VmId 201 -Script 'true' -Tries 2 } | Should -Throw '*ゲストエージェント*not running*'
    }
}

Describe 'Find-SecretLike' {
    It '場所と種類を返し、値は返さない' {
        Set-Content (Join-Path $TestDrive 'log.txt') "ok`npassword: hunter2-example"
        $found = Find-SecretLike $TestDrive
        $found.Kind | Should -Be 'password-line'
        $found.Line | Should -Be 2
        ($found | Out-String) | Should -Not -Match 'hunter2'
    }
}

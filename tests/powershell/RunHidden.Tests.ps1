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

# HomelabOps.ps1 - 運用スクリプトの共通関数。dot-source して使う。
#
#   Get-HomelabConfig     環境に固有の値（config.psd1）を読む
#   Start-HomelabChange   作業の記録フォルダーを作り、操作の記録（Transcript）を始める
#   Stop-HomelabChange    操作の記録を終える
#   Invoke-RemoteBash     SSH 先で bash スクリプトを実行する
#   Invoke-GuestScript    VM の中の bash スクリプトを、ゲストエージェント経由で実行する
#   ConvertFrom-KeyValue  「名前=値」の行をハッシュテーブルにする
#   Find-SecretLike       記録を Git に入れる前に、秘密情報らしい文字列を探す
#
# SSH 先の unit ファイル、環境変数、プロセスの引数は出力しない。トークンが混じることがあるため。

Set-StrictMode -Version Latest

$script:HomelabEvidence = $null

function Get-HomelabConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "設定ファイルがありません: $Path（ops/config.example.psd1 を複製して作ってください）"
    }
    Import-PowerShellDataFile -LiteralPath $Path
}

function Start-HomelabChange {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ChangeId,
        [Parameter(Mandatory)][string]$Root
    )
    $dir = Join-Path $Root "${ChangeId}_$(Get-Date -Format 'yyyy-MM-dd_HHmmss')"
    New-Item -ItemType Directory -Path $dir -ErrorAction Stop | Out-Null
    Start-Transcript -LiteralPath (Join-Path $dir 'transcript.txt') -NoClobber | Out-Null
    $script:HomelabEvidence = $dir
    $dir
}

function Stop-HomelabChange {
    [CmdletBinding()]
    param()
    try { Stop-Transcript | Out-Null } catch { Write-Verbose "操作の記録は始まっていません: $_" }
    $script:HomelabEvidence = $null
}

function ConvertTo-BashInput([string]$Script) {
    # ヒアストリングは CRLF になることがある。bash は CR を文字として読むので、LF にそろえる。
    # PowerShell は外部コマンドへ渡す文字列の最後に CRLF を足す。最後の行に CR が残ると
    # 'head -20' が 'head -20\r' になって失敗するため、コメント行を最後に置く。
    ($Script -replace "`r`n", "`n").TrimEnd("`n") + "`n# end"
}

function Invoke-RemoteBash {
    # 例: Invoke-RemoteBash -HostAlias pve -Script 'qm list' -SaveAs 'qm-list.txt'
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$HostAlias,
        [Parameter(Mandatory)][string]$Script,
        [string]$SaveAs,
        [switch]$AllowFail
    )
    if ($SaveAs -and -not $script:HomelabEvidence) {
        throw 'SaveAs を使う前に Start-HomelabChange を実行してください。'
    }
    # 'bash -s' は標準入力からスクリプトを読むため、途中のコマンドが標準入力を読むと残りが欠ける。
    # 先に cat で全文を読み切ってから実行し、実行中の標準入力は空にする。
    $output = ConvertTo-BashInput $Script | ssh -o BatchMode=yes -o ConnectTimeout=10 $HostAlias 'bash -c "$(cat)"' 2>&1
    $code = $LASTEXITCODE
    if ($SaveAs) {
        $output | Out-File -LiteralPath (Join-Path $script:HomelabEvidence $SaveAs) -Encoding utf8
    }
    $output
    if ($code -ne 0 -and -not $AllowFail) {
        throw "ssh $HostAlias が失敗しました（終了コード $code）。"
    }
}

function Invoke-GuestScript {
    # Proxmox VE の qm guest exec で、VM の中の root として実行する。VM へ SSH できなくても使える。
    # エージェントが応答しない間は JSON が返らない。Tries は、繰り返しても結果が変わらない読み取りにだけ指定する。
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$HostAlias,
        [Parameter(Mandatory)][int]$VmId,
        [Parameter(Mandatory)][string]$Script,
        [int]$TimeoutSec = 60,
        [int]$Tries = 1
    )
    $body = ConvertTo-BashInput $Script
    $raw = ''
    for ($i = 1; $i -le $Tries; $i++) {
        if ($i -gt 1) { Start-Sleep -Seconds 5 }
        $raw = ($body | ssh -o BatchMode=yes $HostAlias "qm guest exec $VmId --pass-stdin 1 --timeout $TimeoutSec -- /bin/bash" 2>&1) -join "`n"
        try { $reply = $raw | ConvertFrom-Json -AsHashtable } catch { $reply = $null }
        if ($reply -is [hashtable] -and $reply.ContainsKey('exitcode')) {
            return [pscustomobject]@{
                Exit = [int]$reply['exitcode']
                Out  = "$($reply['out-data'])".Trim()
                Err  = "$($reply['err-data'])".Trim()
            }
        }
    }
    throw "VM $VmId のゲストエージェントから結果が返りません: $raw"
}

function ConvertFrom-KeyValue([string]$Text) {
    $table = @{}
    foreach ($line in $Text -split "`r?`n") {
        if ($line -match '^\s*([^=\s]+)=(.*)$') { $table[$Matches[1]] = $Matches[2].Trim() }
    }
    $table
}

function Find-SecretLike {
    # 見つかったときは、ファイル名と行番号と種類だけを返す。値そのものは表示しない。
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $patterns = [ordered]@{
        'private-key'   = '-----BEGIN [A-Z ]*PRIVATE KEY-----'
        'slack-webhook' = 'hooks\.slack\.com/services/'
        'tailscale-key' = 'tskey-[A-Za-z0-9-]+'
        'tunnel-token'  = '(?i)(tunnel[_-]?token|--token)\s*[=\s]\s*\S{20,}'
        'password-line' = '(?i)^\s*(password|passwd|secret|api[_-]?key)\s*[:=]\s*\S+'
        'cipassword'    = '^cipassword:'
    }
    foreach ($file in Get-ChildItem -LiteralPath $Path -Recurse -File) {
        foreach ($kind in $patterns.Keys) {
            foreach ($hit in Select-String -LiteralPath $file.FullName -Pattern $patterns[$kind]) {
                [pscustomobject]@{ File = $file.Name; Line = $hit.LineNumber; Kind = $kind }
            }
        }
    }
}

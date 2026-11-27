<#
.SYNOPSIS
    XSOverlay WebSocket API 疎通確認（Phase 3-1）
    通知を1件送るだけ。オーバーレイの作成・削除などは一切行いません。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\XsoProbe.ps1
    powershell -ExecutionPolicy Bypass -File .\XsoProbe.ps1 -Haptics
    powershell -ExecutionPolicy Bypass -File .\XsoProbe.ps1 -AudioPath "C:\Sounds\ding.ogg"
#>
[CmdletBinding()]
param(
    [int]$Port = 42070,
    [string]$ClientName = 'PcIdleGuard',
    [switch]$Haptics,          # 左右コントローラーを短く振動
    [string]$AudioPath = '',   # XSOverlay の PlayAudio で再生する .ogg
    [int]$ReceiveSeconds = 3   # 接続後に受信を待つ秒数
)

$ErrorActionPreference = 'Stop'

function New-XsoMessage {
    param([string]$Command, $Payload)
    $json = $null
    if ($null -ne $Payload) { $json = ($Payload | ConvertTo-Json -Compress) }
    $msg = [ordered]@{
        sender   = $ClientName
        target   = 'xsoverlay'
        command  = $Command
        jsonData = $json       # JSON を「文字列」として入れる
        rawData  = $null
    }
    return ($msg | ConvertTo-Json -Compress)
}

function Send-Xso {
    param($Ws, [string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $bytes)
    $Ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None).GetAwaiter().GetResult()
    Write-Host ('送信: ' + $Text)
}

$uri = New-Object System.Uri(('ws://localhost:{0}/?client={1}' -f $Port, $ClientName))
$ws = New-Object System.Net.WebSockets.ClientWebSocket

try {
    Write-Host ('接続中: ' + $uri.AbsoluteUri)
    $cts = New-Object System.Threading.CancellationTokenSource
    $cts.CancelAfter(5000)
    $ws.ConnectAsync($uri, $cts.Token).GetAwaiter().GetResult()
    Write-Host ('接続OK 状態=' + $ws.State)

    # 1) 通知（ドキュメント上のフィールド: title, content, timeout, volume, audioPath, sourceApp）
    $notif = @{
        title     = '<b>PC自動シャットダウン 疎通テスト</b>'
        content   = 'この通知が見えていれば、XSOverlay API との通信は成功です。'
        timeout   = 6
        volume    = 0.7
        audioPath = 'warning'
        sourceApp = $ClientName
    }
    Send-Xso $ws (New-XsoMessage 'SendNotification' $notif)

    # 2) 任意: 振動（duration はマイクロ秒）
    if ($Haptics) {
        Start-Sleep -Milliseconds 500
        Send-Xso $ws (New-XsoMessage 'PlayDeviceHaptics' @{ deviceId = 'leftcontroller'; duration = 200000 })
        Send-Xso $ws (New-XsoMessage 'PlayDeviceHaptics' @{ deviceId = 'rightcontroller'; duration = 200000 })
    }

    # 3) 任意: XSOverlay 側で音声再生（volume の既定は 0 なので必ず指定）
    if ($AudioPath -ne '') {
        Start-Sleep -Milliseconds 500
        Send-Xso $ws (New-XsoMessage 'PlayAudio' @{ audioPath = $AudioPath; volume = 0.8 })
    }

    # 4) XSOverlay からの返信があれば表示
    $deadline = (Get-Date).AddSeconds($ReceiveSeconds)
    $buf = New-Object byte[] 16384
    while ((Get-Date) -lt $deadline) {
        $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $buf)
        $task = $ws.ReceiveAsync($seg, [System.Threading.CancellationToken]::None)
        if ($task.Wait(500)) {
            $r = $task.Result
            if ($r.Count -gt 0) {
                Write-Host ('受信: ' + [System.Text.Encoding]::UTF8.GetString($buf, 0, $r.Count))
            }
            if ($r.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) { break }
        }
        else {
            break   # 受信待ちタイムアウト（返信なしで正常なことも多い）
        }
    }
    Write-Host '完了。'
}
catch {
    Write-Host ''
    Write-Host ('失敗: ' + $_.Exception.Message) -ForegroundColor Red
    Write-Host 'XSOverlay が起動していない、またはポートが違う可能性があります（XSOverlay 未起動でも他の機能は動く設計です）。'
    exit 1
}
finally {
    try { $ws.Abort(); $ws.Dispose() } catch { }
}

<#
.SYNOPSIS
    IdleMonitor を安全に停止します。

.DESCRIPTION
    1. （-Disable 指定時）自動起動タスクを無効化 … 次回ログオンでの起動を止める
    2. 停止要求を送って IdleMonitor に正常終了させる（これが通常の停止方法）
    3. 終了しなかった場合のみ、タスクの停止とプロセスの強制終了を行う
    4. シャットダウン実行中（カウントダウン中）だった場合は shutdown /a で取り消す
    5. 状態ファイルを Stopped にする

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Stop-IdleGuard.ps1            # 今回だけ停止
    powershell -ExecutionPolicy Bypass -File .\Stop-IdleGuard.ps1 -Disable   # 自動起動も止める
#>
[CmdletBinding()]
param(
    [string]$TaskName = 'PcIdleGuard',
    [switch]$Disable
)

$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($scriptDir) -and $MyInvocation.MyCommand.Path) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if ([string]::IsNullOrWhiteSpace($scriptDir)) { $scriptDir = (Get-Location).Path }
$statePath = Join-Path $scriptDir 'state.json'

function Get-MonitorProcesses {
    return @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -match 'IdleMonitor\.ps1' -and $_.ProcessId -ne $PID })
}

# 停止前に、カウントダウン中だったかを控えておく
$wasShuttingDown = $false
try {
    if (Test-Path -LiteralPath $statePath) {
        $st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($st.state -eq 'ShuttingDown' -and $st.armed) { $wasShuttingDown = $true }
    }
}
catch { }

if ($Disable) {
    try {
        Disable-ScheduledTask -TaskName $TaskName -ErrorAction Stop | Out-Null
        Write-Host 'タスクを無効化しました（次回ログオンから自動起動しません）。'
    }
    catch { Write-Host ('タスクを無効化できませんでした: ' + $_.Exception.Message) }
}

# --- 2) 停止要求（正常終了） ---
$stopped = $false
try {
    $ev = [System.Threading.EventWaitHandle]::OpenExisting('Local\PcIdleGuard.Stop')
    [void]$ev.Set()
    $ev.Dispose()
    Write-Host '停止要求を送信しました。終了を待っています...'
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Seconds 1
        if ((Get-MonitorProcesses).Count -eq 0) { $stopped = $true; break }
    }
    if ($stopped) { Write-Host 'IdleMonitor が正常に終了しました。' }
    else { Write-Host '10 秒待っても終了しませんでした。強制停止に切り替えます。' }
}
catch {
    if ((Get-MonitorProcesses).Count -eq 0) {
        Write-Host 'IdleMonitor は動いていません。'
        $stopped = $true
    }
    else {
        Write-Host '停止要求を送れませんでした。強制停止に切り替えます。'
    }
}

# --- 3) 強制停止（フォールバック） ---
if (-not $stopped) {
    try {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction Stop
        Write-Host 'タスクを停止しました。'
    }
    catch { Write-Host ('タスクの停止: ' + $_.Exception.Message) }

    Start-Sleep -Seconds 2
    foreach ($p in (Get-MonitorProcesses)) {
        try {
            Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
            Write-Host ('プロセスを終了しました (PID {0})' -f $p.ProcessId)
        }
        catch { Write-Host ('終了できませんでした (PID {0}): {1}' -f $p.ProcessId, $_.Exception.Message) }
    }
}

# --- 4) カウントダウン中だった場合の取り消し ---
if ($wasShuttingDown) {
    Write-Host 'シャットダウンのカウントダウン中でした。shutdown /a で取り消します。'
    try {
        $r = Start-Process -FilePath 'shutdown.exe' -ArgumentList '/a' -Wait -PassThru -WindowStyle Hidden
        Write-Host ('shutdown /a 終了コード: ' + $r.ExitCode + '（1116 は「進行中のシャットダウンなし」で、取り消し済みの場合に出ます）')
    }
    catch { Write-Host ('shutdown /a に失敗: ' + $_.Exception.Message) }
}

# --- 5) 状態ファイル ---
try {
    $obj = [ordered]@{ state = 'Stopped'; remainingSeconds = 0; armed = $false; updated = (Get-Date).ToString('o') }
    ($obj | ConvertTo-Json -Compress) | Set-Content -LiteralPath $statePath -Encoding UTF8
}
catch { }

Write-Host '完了。'

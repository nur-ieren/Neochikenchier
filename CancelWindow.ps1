<#
.SYNOPSIS
    シャットダウン・キャンセルウィンドウ（XSOverlay でウィンドウキャプチャして使う想定）

.DESCRIPTION
    * 大きなキャンセルボタンと、状態・残り時間を表示します。
    * ボタンを押すと IdleMonitor.ps1 にキャンセル（アイドルのリセット）を通知します。
    * 状態は IdleMonitor.ps1 が書き出す state.json を読んで表示します。
    * このウィンドウを最小化するとキャプチャできなくなる場合があります。最小化しないでください。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\CancelWindow.ps1
#>
[CmdletBinding()]
param(
    [switch]$TopMost   # 常に最前面に表示（他のウィンドウに隠れたくない場合）
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# 二重起動防止
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\PcIdleGuard.CancelWindow', [ref]$created)
if (-not $created) {
    Write-Host 'キャンセルウィンドウは既に起動しています。'
    exit 1
}

$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($scriptDir) -and $MyInvocation.MyCommand.Path) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if ([string]::IsNullOrWhiteSpace($scriptDir)) { $scriptDir = (Get-Location).Path }
$script:StatePath = Join-Path $scriptDir 'state.json'
$script:flashUntil = [DateTime]::MinValue

function Send-Cancel {
    try {
        $ev = [System.Threading.EventWaitHandle]::OpenExisting('Local\PcIdleGuard.Cancel')
        [void]$ev.Set()
        $ev.Dispose()
        return $true
    }
    catch { return $false }
}

# ---- UI ----
$form = New-Object System.Windows.Forms.Form
$form.Text = 'PcIdleGuard キャンセル'
$form.ClientSize = New-Object System.Drawing.Size(640, 420)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.TopMost = [bool]$TopMost

$tbl = New-Object System.Windows.Forms.TableLayoutPanel
$tbl.Dock = 'Fill'
$tbl.ColumnCount = 1
$tbl.RowCount = 3
[void]$tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 18)))
[void]$tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 24)))
[void]$tbl.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 58)))

$script:lblState = New-Object System.Windows.Forms.Label
$script:lblState.Dock = 'Fill'
$script:lblState.TextAlign = 'MiddleCenter'
$script:lblState.Font = New-Object System.Drawing.Font('Yu Gothic UI', 18, [System.Drawing.FontStyle]::Bold)
$script:lblState.Text = '...'

$script:lblRemain = New-Object System.Windows.Forms.Label
$script:lblRemain.Dock = 'Fill'
$script:lblRemain.TextAlign = 'MiddleCenter'
$script:lblRemain.Font = New-Object System.Drawing.Font('Consolas', 44, [System.Drawing.FontStyle]::Bold)
$script:lblRemain.Text = '--:--'

$script:btn = New-Object System.Windows.Forms.Button
$script:btn.Dock = 'Fill'
$script:btn.Margin = New-Object System.Windows.Forms.Padding(12)
$script:btn.Font = New-Object System.Drawing.Font('Yu Gothic UI', 30, [System.Drawing.FontStyle]::Bold)
$script:btn.Text = "シャットダウンを`r`nキャンセル"
$script:btn.BackColor = [System.Drawing.Color]::FromArgb(255, 99, 71)
$script:btn.ForeColor = [System.Drawing.Color]::White
$script:btn.FlatStyle = 'Flat'

$tbl.Controls.Add($script:lblState, 0, 0)
$tbl.Controls.Add($script:lblRemain, 0, 1)
$tbl.Controls.Add($script:btn, 0, 2)
$form.Controls.Add($tbl)

$script:btn.Add_Click({
        if (Send-Cancel) {
            $script:lblState.Text = 'キャンセルを送信しました'
            $script:flashUntil = (Get-Date).AddSeconds(3)
        }
        else {
            $script:lblState.Text = '監視プログラムに届きません'
            $script:flashUntil = (Get-Date).AddSeconds(3)
        }
    })

function Update-View {
    if ((Get-Date) -lt $script:flashUntil) { return }
    $stateText = '監視プログラム未起動'
    $remainText = '--:--'
    $color = [System.Drawing.Color]::Gray
    try {
        if (Test-Path -LiteralPath $script:StatePath) {
            $s = Get-Content -LiteralPath $script:StatePath -Raw -ErrorAction Stop | ConvertFrom-Json
            $age = ((Get-Date) - [DateTime]$s.updated).TotalSeconds
            $active = ($s.state -eq 'Warning' -or $s.state -eq 'ShuttingDown')
            if ($active -and $age -gt 10) {
                $stateText = '監視プログラムの応答なし'
                $color = [System.Drawing.Color]::DarkOrange
            }
            else {
                switch ($s.state) {
                    'Watching'            { $stateText = '監視中'; $color = [System.Drawing.Color]::DarkGreen }
                    'MonitorOff'          { $stateText = 'モニターOFF中'; $color = [System.Drawing.Color]::DarkGreen }
                    'Warning'             { $stateText = 'シャットダウン警告中'; $color = [System.Drawing.Color]::Firebrick }
                    'ShuttingDown'        { $stateText = 'シャットダウン実行中！'; $color = [System.Drawing.Color]::Red }
                    'TestShutdownReached' { $stateText = '[テスト] 条件に到達'; $color = [System.Drawing.Color]::DarkOrange }
                    'ShutdownStalled'     { $stateText = 'シャットダウン停止（要確認）'; $color = [System.Drawing.Color]::DarkOrange }
                    'Stopped'             { $stateText = '監視停止中'; $color = [System.Drawing.Color]::Gray }
                    default               { $stateText = [string]$s.state }
                }
                if ($active) {
                    $sec = [Math]::Max(0, [int]$s.remainingSeconds)
                    $remainText = '{0:00}:{1:00}' -f [Math]::Floor($sec / 60), ($sec % 60)
                }
            }
        }
    }
    catch {
        # 書き込み中の読み取り競合など。次回の更新で回復する
        return
    }
    $script:lblState.Text = $stateText
    $script:lblState.ForeColor = $color
    $script:lblRemain.Text = $remainText
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ Update-View })

try {
    Update-View
    $timer.Start()
    [void]$form.ShowDialog()
}
finally {
    $timer.Stop()
    $timer.Dispose()
    $form.Dispose()
    try { $mutex.ReleaseMutex(); $mutex.Dispose() } catch { }
}

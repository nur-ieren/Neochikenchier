<#
.SYNOPSIS
    XSOverlay のウィンドウキャプチャが「ウィンドウの出し入れ」にどう反応するかを調べる実験用スクリプト

.DESCRIPTION
    小さなテスト窓を、一定間隔で 表示 <-> 非表示 に切り替えます（方式は -Mode で選択）。
    最初の StartVisibleSeconds 秒は表示したままなので、その間に XSOverlay でキャプチャしてください。
    表示のたびに番号が増えるので、オーバーレイが「更新されている」ことも分かります。

    -Mode Hide      : Form.Hide() / Show()
    -Mode Minimize  : 最小化 / 元に戻す
    -Mode Opacity   : 不透明度 0 / 1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\OverlayVisibilityTest.ps1 -Mode Hide
#>
[CmdletBinding()]
param(
    [ValidateSet('Hide', 'Minimize', 'Opacity')]
    [string]$Mode = 'Hide',
    [int]$StartVisibleSeconds = 45,
    [int]$IntervalSeconds = 10
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:form = New-Object System.Windows.Forms.Form
$script:form.Text = 'PcIdleGuard テスト窓'
$script:form.ClientSize = New-Object System.Drawing.Size(520, 300)
$script:form.StartPosition = 'CenterScreen'
$script:form.FormBorderStyle = 'FixedSingle'
$script:form.MaximizeBox = $false

$script:lbl = New-Object System.Windows.Forms.Label
$script:lbl.Dock = 'Fill'
$script:lbl.TextAlign = 'MiddleCenter'
$script:lbl.Font = New-Object System.Drawing.Font('Yu Gothic UI', 28, [System.Drawing.FontStyle]::Bold)
$script:lbl.BackColor = [System.Drawing.Color]::FromArgb(255, 99, 71)
$script:lbl.ForeColor = [System.Drawing.Color]::White
$script:form.Controls.Add($script:lbl)

$script:visible = $true
$script:count = 1
$script:phaseLength = $StartVisibleSeconds
$script:phaseElapsed = 0

function Set-Hidden {
    switch ($Mode) {
        'Hide'     { $script:form.Hide() }
        'Minimize' { $script:form.WindowState = 'Minimized' }
        'Opacity'  { $script:form.Opacity = 0.0 }
    }
}
function Set-Shown {
    switch ($Mode) {
        'Hide'     { $script:form.Show() }
        'Minimize' { $script:form.WindowState = 'Normal' }
        'Opacity'  { $script:form.Opacity = 1.0 }
    }
}
function Update-Label {
    $remain = $script:phaseLength - $script:phaseElapsed
    $script:lbl.Text = ("表示中 #{0}`r`n(あと {1} 秒で隠れる)" -f $script:count, $remain)
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({
        $script:phaseElapsed++
        if ($script:phaseElapsed -ge $script:phaseLength) {
            $script:phaseElapsed = 0
            $script:phaseLength = $IntervalSeconds
            if ($script:visible) {
                Set-Hidden
                $script:visible = $false
                Write-Host ('{0:HH:mm:ss} 非表示にしました（{1}）' -f (Get-Date), $Mode)
            }
            else {
                $script:count++
                Update-Label
                Set-Shown
                $script:visible = $true
                Write-Host ('{0:HH:mm:ss} 再表示しました #{1}' -f (Get-Date), $script:count)
            }
        }
        if ($script:visible) { Update-Label }
    })

Write-Host ('モード: {0} / 最初の {1} 秒は表示したまま、その後 {2} 秒ごとに切り替えます。Ctrl+C で終了。' -f $Mode, $StartVisibleSeconds, $IntervalSeconds)
Update-Label
$timer.Start()
[System.Windows.Forms.Application]::Run($script:form)
$timer.Stop()

<#
.SYNOPSIS
    IdleMonitor.ps1 を「ログオン時に非表示で自動起動」するタスクを登録／削除します。

.DESCRIPTION
    * ログオンしたユーザーのセッションで動かします（GetLastInputInfo はセッション単位のため必須）。
    * 実行時間の上限なし。自動再起動はしません（プロセスを終了すると、そのまま止まります）。
    * 停止するには Stop-IdleGuard.ps1 を使ってください。
    * 既定ではシャットダウンはテストモードのままです。
      本番モードにするには -EnableShutdown を付けて登録し、さらに
      スクリプトと同じフォルダに空ファイル shutdown.enabled を置く必要があります（二重ロック）。
    * 登録に失敗する場合は「管理者として実行」した PowerShell で試してください。

.EXAMPLE
    # 登録（テストモードのまま）
    powershell -ExecutionPolicy Bypass -File .\Install-AutoStart.ps1

.EXAMPLE
    # 削除
    powershell -ExecutionPolicy Bypass -File .\Install-AutoStart.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [string]$TaskName = 'PcIdleGuard',
    [switch]$EnableShutdown,    # タスクの引数に -EnableShutdown を含める（shutdown.enabled も別途必要）
    [switch]$Uninstall,
    [ValidateRange(0, 600)]
    [int]$DelaySeconds = 30     # ログオン後、起動までの待ち時間
)

$ErrorActionPreference = 'Stop'

if ($Uninstall) {
    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host ('タスク "{0}" を削除しました。' -f $TaskName)
    }
    catch {
        Write-Host ('削除できませんでした（未登録、または権限不足）: ' + $_.Exception.Message)
        exit 1
    }
    return
}

$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($scriptDir) -and $MyInvocation.MyCommand.Path) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if ([string]::IsNullOrWhiteSpace($scriptDir)) { $scriptDir = (Get-Location).Path }

$monitor = Join-Path $scriptDir 'IdleMonitor.ps1'
if (-not (Test-Path -LiteralPath $monitor)) {
    Write-Host ('IdleMonitor.ps1 が見つかりません: ' + $monitor)
    exit 1
}

$argText = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $monitor
if ($EnableShutdown) { $argText += ' -EnableShutdown' }

$user = '{0}\{1}' -f $env:USERDOMAIN, $env:USERNAME

try {
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argText -WorkingDirectory $scriptDir
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $trigger.Delay = ('PT{0}S' -f $DelaySeconds)
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -MultipleInstances IgnoreNew

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings `
        -Description 'PC idle guard: monitor off / warning / guarded shutdown' -Force | Out-Null
}
catch {
    Write-Host ('登録に失敗しました: ' + $_.Exception.Message)
    Write-Host '管理者として実行した PowerShell で、もう一度試してください。'
    exit 1
}

Write-Host ('タスク "{0}" を登録しました。（ユーザー: {1} / ログオン {2} 秒後に起動）' -f $TaskName, $user, $DelaySeconds)
if ($EnableShutdown) {
    Write-Host '*** -EnableShutdown 付きで登録しました。shutdown.enabled がある場合、本番のシャットダウンが有効になります。***'
}
else {
    Write-Host 'シャットダウンはテストモードのままです（ログに [TEST] が出るだけ）。'
}
Write-Host ''
Write-Host '今すぐ起動して試す:   Start-ScheduledTask -TaskName ' $TaskName
Write-Host '停止:                 .\Stop-IdleGuard.ps1'
Write-Host '削除:                 .\Install-AutoStart.ps1 -Uninstall'

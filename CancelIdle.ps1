# CancelIdle.ps1 - 実行中の IdleMonitor.ps1 にキャンセル（アイドルリセット）を通知する
# Phase 3 の「VR内キャンセルボタン」は、最終的にこれと同じ通知を送る想定です。
# 使い方: powershell -ExecutionPolicy Bypass -File .\CancelIdle.ps1
try {
    $ev = [System.Threading.EventWaitHandle]::OpenExisting('Local\PcIdleGuard.Cancel')
    [void]$ev.Set()
    $ev.Dispose()
    Write-Host 'キャンセルを通知しました。'
}
catch {
    Write-Host 'IdleMonitor が起動していないか、同じログオンセッションにありません。'
    exit 1
}

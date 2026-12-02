# IdleCulprit.ps1 - 入力を送り続けているプロセスの切り分け
# 候補プロセスを1グループずつ（確認のうえ）停止し、アイドル時間が戻るかを判定します。
# 停止したアプリは、アプリを起動し直せば元に戻ります。
# 使い方: powershell -ExecutionPolicy Bypass -File .\IdleCulprit.ps1
#
# 注意: Enterキーを押した直後は「入力あり」になるので、押したら 5 秒ほど
#       キーボード・マウスに触れずに待ってください（画面に表示が出ます）。

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Culprit {
  public static class N {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("kernel32.dll")] static extern uint GetTickCount();
    public static long IdleMs() {
      LASTINPUTINFO i = new LASTINPUTINFO();
      i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
      if (!GetLastInputInfo(ref i)) return -1;
      return (long)unchecked(GetTickCount() - i.dwTime);
    }
  }
}
'@

# 名前 = 表示名, procs = Get-Process 上のプロセス名
$groups = @(
    @{ name = 'OpenTabletDriver';   procs = @('OpenTabletDriver.Daemon', 'OpenTabletDriver.UX.Wpf') },
    @{ name = 'Virtual Desktop';    procs = @('VirtualDesktop.Streamer', 'VirtualDesktop.Service') },
    @{ name = 'リモートデスクトップ(remoting_host)'; procs = @('remoting_host', 'remoting_network') },
    @{ name = 'Logicool G HUB';     procs = @('lghub_agent', 'lghub_system_tray', 'lghub_updater') },
    @{ name = 'Glorious Core';      procs = @('Glorious Core') },
    @{ name = 'Steam';              procs = @('steam', 'steamwebhelper') },
    @{ name = 'PowerToys';          procs = @('PowerToys', 'PowerToys.AdvancedPaste', 'PowerToys.AlwaysOnTop', 'PowerToys.ColorPickerUI', 'PowerToys.Peek.UI', 'PowerToys.PowerOCR', 'PowerToys.QuickAccess') },
    @{ name = 'BlueStacks';         procs = @('BlueStacksServices') },
    @{ name = 'Switchbar';          procs = @('Switchbar') }
)

function Wait-AndMeasure {
    Write-Host '  >>> 5秒間、何も操作しないでください... <<<'
    Start-Sleep -Seconds 5
    return [Culprit.N]::IdleMs()
}

Write-Host '=== 基準測定 ==='
Read-Host 'Enterを押して開始（押したら5秒操作しない）' | Out-Null
$base = Wait-AndMeasure
Write-Host ('  idleMs = {0}' -f $base)
if ($base -ge 4000) {
    Write-Host '既にアイドル時間が正常に増えています（入力の送信元は今は止まっています）。'
    return
}

foreach ($g in $groups) {
    $running = @()
    foreach ($p in $g.procs) {
        $found = Get-Process -Name $p -ErrorAction SilentlyContinue
        if ($found) { $running += $p }
    }
    if ($running.Count -eq 0) { continue }

    Write-Host ''
    Write-Host ('=== {0} を停止して確認 ===' -f $g.name)
    Write-Host ('  対象: ' + ($running -join ', '))
    $ans = Read-Host '  停止してテストしますか？ (y=停止 / n=スキップ / q=終了)'
    if ($ans -eq 'q') { break }
    if ($ans -ne 'y') { continue }

    foreach ($p in $running) {
        try { Stop-Process -Name $p -Force -ErrorAction Stop }
        catch { Write-Host ('  停止失敗: {0} ({1})' -f $p, $_.Exception.Message) }
    }

    $idle = Wait-AndMeasure
    Write-Host ('  idleMs = {0}' -f $idle)
    if ($idle -ge 4000) {
        Write-Host ''
        Write-Host ('★ 原因候補: {0}  （停止後にアイドル時間が正常に増えました）' -f $g.name) -ForegroundColor Yellow
        break
    }
    else {
        Write-Host '  変化なし。このグループは原因ではなさそうです。'
    }
}
Write-Host ''
Write-Host '終了しました。停止したアプリは必要に応じて起動し直してください。'

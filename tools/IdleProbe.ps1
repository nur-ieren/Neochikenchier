# IdleProbe.ps1 - GetLastInputInfo diagnostic (does nothing but print)
# Usage: powershell -ExecutionPolicy Bypass -File .\IdleProbe.ps1 [-Seconds 60]
param([int]$Seconds = 60)

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Probe {
  public static class N {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [StructLayout(LayoutKind.Sequential)]
    struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("kernel32.dll")] static extern uint GetTickCount();
    public static long IdleMs() {
      LASTINPUTINFO i = new LASTINPUTINFO();
      i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
      if (!GetLastInputInfo(ref i)) return -1;
      return (long)unchecked(GetTickCount() - i.dwTime);
    }
    public static string Cursor() {
      POINT p; if (!GetCursorPos(out p)) return "?";
      return p.X + "," + p.Y;
    }
  }
}
'@

Write-Host "Hands OFF keyboard and mouse. Sampling every 1s for $Seconds s..."
for ($i = 0; $i -lt $Seconds; $i++) {
    Start-Sleep -Seconds 1
    '{0:HH:mm:ss}  idleMs={1,7}  cursor={2}' -f (Get-Date), [Probe.N]::IdleMs(), [Probe.N]::Cursor()
}

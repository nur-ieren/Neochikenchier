<#
.SYNOPSIS
    警告音を「通常音量 → 最終カウントダウン音量」の順に鳴らして、音量調整が効くか確認します。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\tools\SoundTest.ps1
    powershell -ExecutionPolicy Bypass -File .\tools\SoundTest.ps1 -Volume 0.5 -FinalVolume 0.9
#>
[CmdletBinding()]
param(
    [string]$Path = (Join-Path $env:WINDIR 'Media\Alarm01.wav'),
    [double]$Volume = 0.67,
    [double]$FinalVolume = 1.0,
    [int]$WaitSeconds = 5     # 1回ごとの待ち時間（音が最後まで鳴る長さ以上に）
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Path)) { Write-Host ('音声ファイルが見つかりません: ' + $Path); exit 1 }

Add-Type -AssemblyName PresentationCore
$player = New-Object System.Windows.Media.MediaPlayer
$player.Open((New-Object System.Uri($Path)))

Write-Host ('1) 通常音量 {0:P0}' -f $Volume)
$player.Volume = $Volume
$player.Play()
Start-Sleep -Seconds $WaitSeconds

Write-Host ('2) 最終カウントダウン音量 {0:P0}' -f $FinalVolume)
$player.Stop()
$player.Volume = $FinalVolume
$player.Position = [TimeSpan]::Zero
$player.Play()
Start-Sleep -Seconds $WaitSeconds

$player.Stop()
$player.Close()
Write-Host '完了。2) の方が明らかに大きく聞こえれば OK です。'
